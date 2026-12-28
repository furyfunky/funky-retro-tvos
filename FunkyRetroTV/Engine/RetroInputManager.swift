import Combine
import CoreHaptics
import Foundation
import GameController
import UIKit

struct ConnectedPadInfo: Identifiable, Equatable {
    let id: String
    let port: Int
    let name: String
    let category: String
    let profileKind: String
    let hasHaptics: Bool
    let isStickless: Bool
}

/// Manages Bluetooth gamepads (up to 4 players: PS5/Xbox/Switch/8BitDo Extended & Non-Extended
/// physicalInputProfile), GCKeyboard fallback (e.g. 8BitDo Micro K-mode), CoreHaptics rumble,
/// NDS virtual touch pointer, and Siri Remote input during gameplay.
final class RetroInputManager: ObservableObject {
    static let shared = RetroInputManager()

    @Published private(set) var connectedPads: [ConnectedPadInfo] = []
    @Published private(set) var hasKeyboardConnected: Bool = false
    @Published private(set) var rawDeviceDiagnostics: [String] = []
    @Published private(set) var lastTestedButton: String = ""

    @Published var pointerNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5) // For NDS touch indicator
    @Published var pointerActive: Bool = false

    private weak var bridge: RetroCoreBridge?
    private var activeSys: String = ""
    private var isGameplayActive = false
    private var isButtonTesterActive = false
    private var onOpenMenu: (() -> Void)?

    // Controller -> Port (0...3)
    private var portByController: [ObjectIdentifier: Int] = [:]
    private var controllersByPort: [Int: GCController] = [:]
    private var hapticEngines: [ObjectIdentifier: CHHapticEngine] = [:]
    private var hapticPlayers: [ObjectIdentifier: CHHapticAdvancedPatternPlayer] = [:]

    // Track held buttons per port for menu combos & synthetic tvOS Menu suppression
    private var comboTriggered = false
    private var lastFaceButtonPressAt: Date = .distantPast

    // NDS virtual pointer timer
    private var pointerTimer: Timer?
    private var rightStickVec: CGPoint = .zero
    private var pointerPressed = false

    var swapAB: Bool {
        get { UserDefaults.standard.bool(forKey: "retro_swap_ab") }
        set { UserDefaults.standard.set(newValue, forKey: "retro_swap_ab") }
    }

    var rumbleEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: "retro_rumble_enabled") == nil { return true }
            return UserDefaults.standard.bool(forKey: "retro_rumble_enabled")
        }
        set { UserDefaults.standard.set(newValue, forKey: "retro_rumble_enabled") }
    }

    var hasRealGamepad: Bool {
        !connectedPads.isEmpty || hasKeyboardConnected
    }

    var primaryPadSummary: String? {
        if let first = connectedPads.first {
            return connectedPads.count > 1 ? "\(first.name) (+\(connectedPads.count - 1))" : first.name
        }
        if hasKeyboardConnected {
            return "Bàn phím / 8BitDo (chế độ K)"
        }
        return nil
    }

    /// True right after a Bluetooth gamepad face button changed so we never mistake gamepad B for Siri Remote Menu.
    var recentlyPressedGamepadFaceButton: Bool {
        Date().timeIntervalSince(lastFaceButtonPressAt) < 0.35
    }

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleControllerChange), name: .GCControllerDidConnect, object: nil)
        nc.addObserver(self, selector: #selector(handleControllerChange), name: .GCControllerDidDisconnect, object: nil)
        nc.addObserver(self, selector: #selector(handleControllerChange), name: .GCControllerDidBecomeCurrent, object: nil)
        nc.addObserver(self, selector: #selector(handleControllerChange), name: .GCKeyboardDidConnect, object: nil)
        nc.addObserver(self, selector: #selector(handleControllerChange), name: .GCKeyboardDidDisconnect, object: nil)
        nc.addObserver(self, selector: #selector(handleAppBecameActive), name: UIApplication.didBecomeActiveNotification, object: nil)

        startDiscovery()
        refreshControllers()
    }

    func startDiscovery() {
        GCController.startWirelessControllerDiscovery { [weak self] in
            self?.refreshControllers()
        }
    }

    /// Classifies whether a `GCController` is a real game controller (including stickless 8BitDo Micro / Zero / Lite
    /// that may expose `physicalInputProfile` without `extendedGamepad`) vs an Apple Siri Remote.
    private func isRealGamepadController(_ ctrl: GCController) -> Bool {
        if ctrl.extendedGamepad != nil { return true }

        let vendor = (ctrl.vendorName ?? "").lowercased()
        let cat = ctrl.productCategory.lowercased()
        let profile = ctrl.physicalInputProfile
        let buttonCount = profile.buttons.count

        // Known Apple TV remotes expose only microGamepad with <= 4 buttons and Remote/Siri naming
        let looksLikeAppleRemote =
            (cat.contains("remote") || vendor.contains("remote") || vendor.contains("siri"))
            && ctrl.extendedGamepad == nil
            && profile.buttons[GCInputButtonX] == nil
            && profile.buttons[GCInputButtonY] == nil
            && profile.buttons[GCInputLeftShoulder] == nil

        if looksLikeAppleRemote { return false }

        // Any non-remote controller with action buttons / D-pad / axes is a real gamepad
        if buttonCount >= 2 || !profile.dpads.isEmpty || !profile.axes.isEmpty {
            return true
        }
        return false
    }

    private func isSticklessController(_ ctrl: GCController) -> Bool {
        let name = (ctrl.vendorName ?? "").lowercased()
        if name.contains("micro") || name.contains("zero") || name.contains("lite") || name.contains("nes30") || name.contains("m30") {
            return true
        }
        let dpads = ctrl.physicalInputProfile.dpads
        return dpads[GCInputLeftThumbstick] == nil && dpads[GCInputRightThumbstick] == nil
    }

    func refreshControllers() {
        let rawAll = GCController.controllers()
        let realPads = rawAll.filter { isRealGamepadController($0) }
        let liveIds = Set(realPads.map { ObjectIdentifier($0) })

        // Free disconnected ports
        for (cid, port) in portByController where !liveIds.contains(cid) {
            portByController.removeValue(forKey: cid)
            controllersByPort.removeValue(forKey: port)
            hapticEngines[cid]?.stop(completionHandler: nil)
            hapticEngines.removeValue(forKey: cid)
            hapticPlayers.removeValue(forKey: cid)
        }

        // Assign lowest free port to newly connected controllers
        for ctrl in realPads {
            let cid = ObjectIdentifier(ctrl)
            if portByController[cid] == nil {
                if let freePort = (0..<4).first(where: { controllersByPort[$0] == nil }) {
                    portByController[cid] = freePort
                    controllersByPort[freePort] = ctrl
                }
            }
            if isGameplayActive {
                attachGameplayHandlers(to: ctrl)
            } else if isButtonTesterActive {
                attachTesterHandlers(to: ctrl)
            }
        }

        let kbConnected = (GCKeyboard.coalesced != nil)
        if kbConnected && isGameplayActive {
            attachKeyboardHandler()
        }

        // Build clean pad summaries
        let infos: [ConnectedPadInfo] = controllersByPort.keys.sorted().compactMap { port in
            guard let c = controllersByPort[port] else { return nil }
            let kind: String
            if c.extendedGamepad != nil { kind = "Extended" }
            else if c.microGamepad != nil { kind = "Micro/Compact" }
            else { kind = "PhysicalProfile" }
            return ConnectedPadInfo(
                id: "\(ObjectIdentifier(c).hashValue)",
                port: port,
                name: c.vendorName ?? "Tay cầm Bluetooth",
                category: c.productCategory,
                profileKind: kind,
                hasHaptics: c.haptics != nil,
                isStickless: isSticklessController(c)
            )
        }

        // Build raw tvOS hardware diagnostics for Settings screen
        var diags: [String] = []
        if rawAll.isEmpty {
            diags.append("GCController.controllers(): trống (0 thiết bị)")
        } else {
            for (idx, c) in rawAll.enumerated() {
                let p = c.physicalInputProfile
                let tag = isRealGamepadController(c) ? "TAY CẦM" : "REMOTE"
                let ext = c.extendedGamepad != nil ? "ext" : "no-ext"
                let mic = c.microGamepad != nil ? "micro" : "no-micro"
                let hasStick = (p.dpads[GCInputLeftThumbstick] != nil || p.dpads[GCInputRightThumbstick] != nil)
                diags.append("[\(idx + 1)] \(tag): \(c.vendorName ?? "Unknown") (\(c.productCategory)) · \(ext)/\(mic) · \(p.buttons.count) nút, \(p.dpads.count) dpad\(hasStick ? ", analog" : "")")
            }
        }
        if let kb = GCKeyboard.coalesced {
            diags.append("[KB] GCKeyboard: \(kb.vendorName ?? "Bluetooth Keyboard") (\(kb.productCategory))")
        }

        DispatchQueue.main.async {
            self.connectedPads = infos
            self.hasKeyboardConnected = kbConnected
            self.rawDeviceDiagnostics = diags
        }
    }

    @objc private func handleControllerChange() {
        refreshControllers()
    }

    @objc private func handleAppBecameActive() {
        startDiscovery()
        refreshControllers()
    }

    // MARK: - Settings Button Tester

    func setButtonTesterActive(_ active: Bool) {
        isButtonTesterActive = active
        if active && !isGameplayActive {
            refreshControllers()
            for ctrl in controllersByPort.values {
                attachTesterHandlers(to: ctrl)
            }
            if let kb = GCKeyboard.coalesced?.keyboardInput {
                kb.keyChangedHandler = { [weak self] _, _, keyCode, pressed in
                    guard let self, pressed, self.isButtonTesterActive else { return }
                    DispatchQueue.main.async {
                        self.lastTestedButton = "Bàn phím (K-mode): keyCode \(keyCode.rawValue)"
                    }
                }
            }
        } else if !active && !isGameplayActive {
            detachGameplayHandlers()
        }
    }

    private func attachTesterHandlers(to ctrl: GCController) {
        let name = ctrl.vendorName ?? "Tay cầm"
        ctrl.physicalInputProfile.valueDidChangeHandler = { [weak self] _, element in
            guard let self, self.isButtonTesterActive, !self.isGameplayActive else { return }
            let label = element.localizedName ?? element.sfSymbolsName ?? "Input"
            if let btn = element as? GCControllerButtonInput, btn.isPressed {
                DispatchQueue.main.async { self.lastTestedButton = "\(name): \(label)" }
            } else if let pad = element as? GCControllerDirectionPad, (abs(pad.xAxis.value) > 0.4 || abs(pad.yAxis.value) > 0.4) {
                let dir = pad.yAxis.value > 0.4 ? "Lên" : (pad.yAxis.value < -0.4 ? "Xuống" : (pad.xAxis.value < -0.4 ? "Trái" : "Phải"))
                DispatchQueue.main.async { self.lastTestedButton = "\(name): \(label) (\(dir))" }
            }
        }
    }

    // MARK: - Gameplay Binding

    func beginGameplay(bridge: RetroCoreBridge, systemId: String, onOpenMenu: @escaping () -> Void) {
        self.bridge = bridge
        self.activeSys = systemId
        self.onOpenMenu = onOpenMenu
        self.isGameplayActive = true
        self.isButtonTesterActive = false
        self.comboTriggered = false
        self.rightStickVec = .zero
        self.pointerPressed = false
        self.pointerNormalized = CGPoint(x: 0.5, y: 0.5)
        self.pointerActive = (systemId == "nds")

        refreshControllers()
        for ctrl in controllersByPort.values {
            attachGameplayHandlers(to: ctrl)
        }
        if GCKeyboard.coalesced != nil {
            attachKeyboardHandler()
        }

        stopPointerTimer()
        if systemId == "nds" {
            pointerTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.stepNDSPointer()
            }
        }
    }

    func setGameplayPaused(_ paused: Bool) {
        if paused {
            bridge?.releaseAllInputs()
            stopAllRumble()
            comboTriggered = false
            detachGameplayHandlers()
        } else if isGameplayActive {
            refreshControllers()
            for ctrl in controllersByPort.values {
                attachGameplayHandlers(to: ctrl)
            }
            if GCKeyboard.coalesced != nil {
                attachKeyboardHandler()
            }
        }
    }

    func endGameplay() {
        isGameplayActive = false
        stopPointerTimer()
        stopAllRumble()
        detachGameplayHandlers()
        bridge?.releaseAllInputs()
        bridge = nil
        onOpenMenu = nil
        pointerActive = false
    }

    private func stopPointerTimer() {
        pointerTimer?.invalidate()
        pointerTimer = nil
    }

    private func detachGameplayHandlers() {
        for ctrl in GCController.controllers() {
            ctrl.extendedGamepad?.valueChangedHandler = nil
            ctrl.extendedGamepad?.buttonHome?.pressedChangedHandler = nil
            ctrl.physicalInputProfile.valueDidChangeHandler = nil
        }
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
    }

    private func attachGameplayHandlers(to ctrl: GCController) {
        guard let port = portByController[ObjectIdentifier(ctrl)] else { return }
        let stickless = isSticklessController(ctrl)

        if let gp = ctrl.extendedGamepad {
            gp.buttonHome?.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self, pressed, self.isGameplayActive else { return }
                DispatchQueue.main.async { self.onOpenMenu?() }
            }
            gp.valueChangedHandler = { [weak self] gamepad, _ in
                self?.handleExtendedGamepadUpdate(gamepad, port: port, stickless: stickless)
            }
        } else {
            // Fallback for compact / D-input / non-extended gamepads via GCPhysicalInputProfile
            ctrl.physicalInputProfile.valueDidChangeHandler = { [weak self] profile, _ in
                self?.handlePhysicalProfileUpdate(profile, port: port, stickless: stickless)
            }
        }
    }

    // MARK: - Extended Gamepad Handler (PS5 / Xbox / Switch / 8BitDo S-mode & Pro)

    /// Emulated systems map the face buttons by position (SNES layout). Family games print the button's letter in their
    /// hints instead, so on pads without Nintendo labels (Xbox, PlayStation, MFi) A has to stay A.
    private func facesSwapped(_ ctrl: GCController?) -> Bool {
        guard activeSys == "web", let ctrl else { return swapAB }
        let name = "\(ctrl.vendorName ?? "") \(ctrl.productCategory)".lowercased()
        let nintendoLabels = ["8bitdo", "nintendo", "switch", "joy-con", "pro controller", "snes"].contains { name.contains($0) }
        return swapAB != !nintendoLabels
    }

    private func handleExtendedGamepadUpdate(_ gp: GCExtendedGamepad, port: Int, stickless: Bool) {
        guard let bridge, isGameplayActive else { return }
        let p = UInt32(port)

        if gp.buttonA.isPressed || gp.buttonB.isPressed || gp.buttonX.isPressed || gp.buttonY.isPressed {
            lastFaceButtonPressAt = Date()
        }

        let startDown = gp.buttonMenu.isPressed
        let selectDown = gp.buttonOptions?.isPressed ?? false
        let l3Down = gp.leftThumbstickButton?.isPressed ?? false
        let r3Down = gp.rightThumbstickButton?.isPressed ?? false

        if (startDown && selectDown) || (l3Down && r3Down) {
            if !comboTriggered {
                comboTriggered = true
                bridge.releaseAllInputs()
                DispatchQueue.main.async { [weak self] in
                    self?.onOpenMenu?()
                }
            }
            return
        } else if !startDown && !selectDown && !l3Down && !r3Down {
            comboTriggered = false
        }

        let swap = facesSwapped(gp.controller)
        let r2Down = gp.rightTrigger.value > 0.25
        let l2Down = gp.leftTrigger.value > 0.25

        // On stickless controllers (8BitDo Micro) in N64: holding R2 turns face buttons into C-buttons!
        if stickless && activeSys == "n64" && r2Down {
            let cx: Float = (gp.buttonB.isPressed ? 1 : 0) - (gp.buttonX.isPressed ? 1 : 0)
            let cy: Float = (gp.buttonY.isPressed ? 1 : 0) - (gp.buttonA.isPressed ? 1 : 0)
            bridge.setAnalog(x: scaleAxis(cx), y: scaleAxis(-cy), rightStick: true, forPort: p)
            bridge.setButton(.a, pressed: false, forPort: p)
            bridge.setButton(.b, pressed: false, forPort: p)
            bridge.setButton(.x, pressed: false, forPort: p)
            bridge.setButton(.y, pressed: false, forPort: p)
        } else {
            // Face buttons (SNES physical layout: South=B, East=A, West=Y, North=X; swapAB reverses A/B)
            bridge.setButton(swap ? .a : .b, pressed: gp.buttonA.isPressed, forPort: p)
            bridge.setButton(swap ? .b : .a, pressed: gp.buttonB.isPressed, forPort: p)
            bridge.setButton(swap ? .x : .y, pressed: gp.buttonX.isPressed, forPort: p)
            bridge.setButton(swap ? .y : .x, pressed: gp.buttonY.isPressed, forPort: p)
        }

        bridge.setButton(.l, pressed: gp.leftShoulder.isPressed, forPort: p)
        bridge.setButton(.r, pressed: gp.rightShoulder.isPressed, forPort: p)
        bridge.setButton(.l2, pressed: l2Down, forPort: p)
        bridge.setButton(.r2, pressed: r2Down, forPort: p)
        bridge.setButton(.l3, pressed: l3Down, forPort: p)
        bridge.setButton(.r3, pressed: r3Down, forPort: p)
        bridge.setButton(.start, pressed: startDown, forPort: p)
        bridge.setButton(.select, pressed: selectDown, forPort: p)

        // Analog sticks (Libretro Y-axis: +32767 = down, -32767 = up)
        var lx = gp.leftThumbstick.xAxis.value
        var ly = gp.leftThumbstick.yAxis.value
        let rx = gp.rightThumbstick.xAxis.value
        let ry = gp.rightThumbstick.yAxis.value

        // On stickless controllers (8BitDo Micro) in N64 / PSP: mirror D-pad onto Left Analog Stick!
        if stickless && (activeSys == "n64" || activeSys == "psp") && abs(lx) < 0.1 && abs(ly) < 0.1 {
            lx = gp.dpad.xAxis.value
            ly = gp.dpad.yAxis.value
        }

        bridge.setAnalog(x: scaleAxis(lx), y: scaleAxis(-ly), rightStick: false, forPort: p)
        if !(stickless && activeSys == "n64" && r2Down) {
            bridge.setAnalog(x: scaleAxis(rx), y: scaleAxis(-ry), rightStick: true, forPort: p)
        }

        // Merge D-pad + left stick for 2D / D-pad systems (and stickless pads that emit on leftThumbstick)
        var merged: UInt8 = 0
        if gp.dpad.up.isPressed { merged |= 1 }
        if gp.dpad.down.isPressed { merged |= 2 }
        if gp.dpad.left.isPressed { merged |= 4 }
        if gp.dpad.right.isPressed { merged |= 8 }

        let mirrorStickToDpad = stickless || (activeSys != "n64" && activeSys != "psp")
        if mirrorStickToDpad {
            if ly > 0.45 { merged |= 1 }
            if ly < -0.45 { merged |= 2 }
            if lx < -0.45 { merged |= 4 }
            if lx > 0.45 { merged |= 8 }
        }

        bridge.setButton(.up, pressed: (merged & 1) != 0, forPort: p)
        bridge.setButton(.down, pressed: (merged & 2) != 0, forPort: p)
        bridge.setButton(.left, pressed: (merged & 4) != 0, forPort: p)
        bridge.setButton(.right, pressed: (merged & 8) != 0, forPort: p)

        // NDS touch pointer via right stick + R3/R2 on port 0
        if activeSys == "nds" && port == 0 {
            rightStickVec = CGPoint(x: abs(rx) > 0.15 ? CGFloat(rx) : 0, y: abs(ry) > 0.15 ? CGFloat(-ry) : 0)
            pointerPressed = r3Down || gp.rightTrigger.value > 0.45
        }
    }

    // MARK: - Generic GCPhysicalInputProfile Handler (for non-extended compact/8BitDo D-mode gamepads)

    private func handlePhysicalProfileUpdate(_ profile: GCPhysicalInputProfile, port: Int, stickless: Bool) {
        guard let bridge, isGameplayActive else { return }
        let p = UInt32(port)

        let btnA = profile.buttons[GCInputButtonA]?.isPressed ?? false
        let btnB = profile.buttons[GCInputButtonB]?.isPressed ?? false
        let btnX = profile.buttons[GCInputButtonX]?.isPressed ?? false
        let btnY = profile.buttons[GCInputButtonY]?.isPressed ?? false
        let l1 = profile.buttons[GCInputLeftShoulder]?.isPressed ?? false
        let r1 = profile.buttons[GCInputRightShoulder]?.isPressed ?? false
        let l2 = (profile.buttons[GCInputLeftTrigger]?.value ?? 0) > 0.25
        let r2 = (profile.buttons[GCInputRightTrigger]?.value ?? 0) > 0.25
        let startDown = profile.buttons[GCInputButtonMenu]?.isPressed ?? false
        let selectDown = profile.buttons[GCInputButtonOptions]?.isPressed ?? false
        let homeDown = profile.buttons[GCInputButtonHome]?.isPressed ?? false

        if btnA || btnB || btnX || btnY {
            lastFaceButtonPressAt = Date()
        }

        if homeDown || (startDown && selectDown) {
            if !comboTriggered {
                comboTriggered = true
                bridge.releaseAllInputs()
                DispatchQueue.main.async { [weak self] in
                    self?.onOpenMenu?()
                }
            }
            return
        } else if !startDown && !selectDown && !homeDown {
            comboTriggered = false
        }

        let swap = facesSwapped(profile.device as? GCController)
        bridge.setButton(swap ? .a : .b, pressed: btnA, forPort: p)
        bridge.setButton(swap ? .b : .a, pressed: btnB, forPort: p)
        bridge.setButton(swap ? .x : .y, pressed: btnX, forPort: p)
        bridge.setButton(swap ? .y : .x, pressed: btnY, forPort: p)
        bridge.setButton(.l, pressed: l1, forPort: p)
        bridge.setButton(.r, pressed: r1, forPort: p)
        bridge.setButton(.l2, pressed: l2, forPort: p)
        bridge.setButton(.r2, pressed: r2, forPort: p)
        bridge.setButton(.start, pressed: startDown, forPort: p)
        bridge.setButton(.select, pressed: selectDown, forPort: p)

        let dpad = profile.dpads[GCInputDirectionPad] ?? profile.dpads.values.first
        let lstick = profile.dpads[GCInputLeftThumbstick]
        let dx = dpad?.xAxis.value ?? 0
        let dy = dpad?.yAxis.value ?? 0
        let lx = lstick?.xAxis.value ?? 0
        let ly = lstick?.yAxis.value ?? 0

        let up = (dy > 0.45) || (ly > 0.45)
        let down = (dy < -0.45) || (ly < -0.45)
        let left = (dx < -0.45) || (lx < -0.45)
        let right = (dx > 0.45) || (lx > 0.45)

        bridge.setButton(.up, pressed: up, forPort: p)
        bridge.setButton(.down, pressed: down, forPort: p)
        bridge.setButton(.left, pressed: left, forPort: p)
        bridge.setButton(.right, pressed: right, forPort: p)

        let ax = abs(lx) > 0.1 ? lx : (stickless ? dx : 0)
        let ay = abs(ly) > 0.1 ? ly : (stickless ? dy : 0)
        bridge.setAnalog(x: scaleAxis(ax), y: scaleAxis(-ay), rightStick: false, forPort: p)
    }

    // MARK: - GCKeyboard Handler (Bluetooth keyboard / 8BitDo Micro K-mode)

    private func attachKeyboardHandler() {
        guard let kb = GCKeyboard.coalesced?.keyboardInput else { return }
        kb.keyChangedHandler = { [weak self] _, _, keyCode, pressed in
            guard let self, let bridge = self.bridge, self.isGameplayActive else { return }
            switch keyCode {
            case .upArrow, .keyW:       bridge.setButton(.up, pressed: pressed, forPort: 0)
            case .downArrow, .keyS:     bridge.setButton(.down, pressed: pressed, forPort: 0)
            case .leftArrow, .keyA:     bridge.setButton(.left, pressed: pressed, forPort: 0)
            case .rightArrow, .keyD:    bridge.setButton(.right, pressed: pressed, forPort: 0)
            case .keyZ, .keyK:          bridge.setButton(.b, pressed: pressed, forPort: 0)
            case .keyX, .keyL:          bridge.setButton(.a, pressed: pressed, forPort: 0)
            case .keyC, .keyJ:          bridge.setButton(.y, pressed: pressed, forPort: 0)
            case .keyV, .keyI:          bridge.setButton(.x, pressed: pressed, forPort: 0)
            case .keyQ, .keyU:          bridge.setButton(.l, pressed: pressed, forPort: 0)
            case .keyE, .keyO:          bridge.setButton(.r, pressed: pressed, forPort: 0)
            case .returnOrEnter:        bridge.setButton(.start, pressed: pressed, forPort: 0)
            case .rightShift, .tab:     bridge.setButton(.select, pressed: pressed, forPort: 0)
            case .escape:
                if pressed { DispatchQueue.main.async { self.onOpenMenu?() } }
            default:
                break
            }
        }
    }

    // MARK: - NDS Pointer & Helpers

    private func stepNDSPointer() {
        guard activeSys == "nds", let bridge else { return }
        if rightStickVec.x != 0 || rightStickVec.y != 0 {
            let speed: CGFloat = 0.015
            var nx = pointerNormalized.x + rightStickVec.x * speed
            var ny = pointerNormalized.y + rightStickVec.y * speed
            nx = min(max(nx, 0.0), 1.0)
            ny = min(max(ny, 0.0), 1.0)
            pointerNormalized = CGPoint(x: nx, y: ny)
        }
        let px = Int16(clamping: Int((pointerNormalized.x * 2.0 - 1.0) * 32767.0))
        let py = Int16(clamping: Int((pointerNormalized.y * 2.0 - 1.0) * 32767.0))
        bridge.setPointer(x: px, y: py, pressed: pointerPressed)
    }

    private func scaleAxis(_ value: Float) -> Int16 {
        let clamped = max(-1.0, min(1.0, value))
        if abs(clamped) < 0.08 { return 0 }
        return Int16(clamping: Int(clamped * 32767.0))
    }

    // MARK: - Siri Remote Mapping (for 2-button systems)

    func handleRemotePress(type: UIPress.PressType, down: Bool) -> Bool {
        guard let bridge, isGameplayActive else { return false }
        switch type {
        case .upArrow:
            bridge.setButton(.up, pressed: down, forPort: 0); return true
        case .downArrow:
            bridge.setButton(.down, pressed: down, forPort: 0); return true
        case .leftArrow:
            bridge.setButton(.left, pressed: down, forPort: 0); return true
        case .rightArrow:
            bridge.setButton(.right, pressed: down, forPort: 0); return true
        case .select:
            bridge.setButton(.a, pressed: down, forPort: 0); return true
        case .playPause:
            bridge.setButton(.b, pressed: down, forPort: 0); return true
        default:
            return false
        }
    }

    // MARK: - CoreHaptics Rumble

    func setRumble(port: UInt32, strong: UInt16, weak: UInt16) {
        guard rumbleEnabled else { return }
        let intensity = Float(max(strong, weak)) / 65535.0
        let sharpness: Float = strong >= weak ? 0.35 : 0.75

        DispatchQueue.main.async { [weak self] in
            guard let self, let ctrl = self.controllersByPort[Int(port)] else { return }
            self.applyHaptic(to: ctrl, intensity: intensity, sharpness: sharpness)
        }
    }

    func testRumble() {
        for ctrl in controllersByPort.values {
            applyHaptic(to: ctrl, intensity: 0.85, sharpness: 0.5, duration: 0.35)
        }
    }

    func stopAllRumble() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for player in self.hapticPlayers.values {
                try? player.stop(atTime: CHHapticTimeImmediate)
            }
            self.hapticPlayers.removeAll()
        }
    }

    private func applyHaptic(to ctrl: GCController, intensity: Float, sharpness: Float, duration: TimeInterval = 2.0) {
        let cid = ObjectIdentifier(ctrl)
        if intensity < 0.02 {
            try? hapticPlayers[cid]?.stop(atTime: CHHapticTimeImmediate)
            hapticPlayers.removeValue(forKey: cid)
            return
        }

        let engine: CHHapticEngine
        if let existing = hapticEngines[cid] {
            engine = existing
        } else if let created = ctrl.haptics?.createEngine(withLocality: .default) {
            try? created.start()
            hapticEngines[cid] = created
            engine = created
        } else {
            return
        }

        try? hapticPlayers[cid]?.stop(atTime: CHHapticTimeImmediate)
        let event = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1.0, max(0.05, intensity))),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
            ],
            relativeTime: 0,
            duration: duration
        )
        if let pattern = try? CHHapticPattern(events: [event], parameters: []),
           let player = try? engine.makeAdvancedPlayer(with: pattern) {
            hapticPlayers[cid] = player
            try? player.start(atTime: CHHapticTimeImmediate)
        }
    }
}
