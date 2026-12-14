import Combine
import CoreHaptics
import Foundation
import GameController

struct ConnectedPadInfo: Identifiable, Equatable {
    let id: ObjectIdentifier
    let port: Int
    let name: String
    let category: String
    let hasHaptics: Bool
}

/// Manages Bluetooth gamepads (up to 4 players), CoreHaptics rumble, NDS virtual touch pointer,
/// and Siri Remote input during gameplay.
final class RetroInputManager: ObservableObject {
    static let shared = RetroInputManager()

    @Published private(set) var connectedPads: [ConnectedPadInfo] = []
    @Published var pointerNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5) // For NDS touch indicator
    @Published var pointerActive: Bool = false

    private weak var bridge: RetroCoreBridge?
    private var activeSys: String = ""
    private var isGameplayActive = false
    private var onOpenMenu: (() -> Void)?

    // Controller -> Port (0...3)
    private var portByController: [ObjectIdentifier: Int] = [:]
    private var controllersByPort: [Int: GCController] = [:]
    private var hapticEngines: [ObjectIdentifier: CHHapticEngine] = [:]
    private var hapticPlayers: [ObjectIdentifier: CHHapticAdvancedPatternPlayer] = [:]

    // Track held buttons per port for menu combos & D-pad/stick merge
    private var dpadBits: [UInt8] = [0, 0, 0, 0]   // bit0=U,1=D,2=L,3=R
    private var stickBits: [UInt8] = [0, 0, 0, 0]
    private var comboTriggered = false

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

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidConnect(_:)),
            name: .GCControllerDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidDisconnect(_:)),
            name: .GCControllerDidDisconnect,
            object: nil
        )
        refreshControllers()
    }

    var hasRealGamepad: Bool { !connectedPads.isEmpty }

    func refreshControllers() {
        let all = GCController.controllers().filter { $0.extendedGamepad != nil }
        let liveIds = Set(all.map { ObjectIdentifier($0) })

        // Free disconnected ports
        for (cid, port) in portByController where !liveIds.contains(cid) {
            portByController.removeValue(forKey: cid)
            controllersByPort.removeValue(forKey: port)
            hapticEngines[cid]?.stop(completionHandler: nil)
            hapticEngines.removeValue(forKey: cid)
            hapticPlayers.removeValue(forKey: cid)
        }

        // Assign lowest free port to newly connected controllers
        for ctrl in all {
            let cid = ObjectIdentifier(ctrl)
            if portByController[cid] == nil {
                if let freePort = (0..<4).first(where: { controllersByPort[$0] == nil }) {
                    portByController[cid] = freePort
                    controllersByPort[freePort] = ctrl
                }
            }
            if isGameplayActive {
                attachGameplayHandlers(to: ctrl)
            }
        }

        let infos: [ConnectedPadInfo] = controllersByPort.keys.sorted().compactMap { port in
            guard let c = controllersByPort[port] else { return nil }
            return ConnectedPadInfo(
                id: ObjectIdentifier(c),
                port: port,
                name: c.vendorName ?? "Tay cầm Bluetooth",
                category: c.productCategory,
                hasHaptics: c.haptics != nil
            )
        }
        DispatchQueue.main.async {
            self.connectedPads = infos
        }
    }

    @objc private func controllerDidConnect(_ note: Notification) {
        refreshControllers()
    }

    @objc private func controllerDidDisconnect(_ note: Notification) {
        refreshControllers()
    }

    // MARK: - Gameplay Binding

    func beginGameplay(bridge: RetroCoreBridge, systemId: String, onOpenMenu: @escaping () -> Void) {
        self.bridge = bridge
        self.activeSys = systemId
        self.onOpenMenu = onOpenMenu
        self.isGameplayActive = true
        self.comboTriggered = false
        self.dpadBits = [0, 0, 0, 0]
        self.stickBits = [0, 0, 0, 0]
        self.rightStickVec = .zero
        self.pointerPressed = false
        self.pointerNormalized = CGPoint(x: 0.5, y: 0.5)
        self.pointerActive = (systemId == "nds")

        refreshControllers()
        for ctrl in controllersByPort.values {
            attachGameplayHandlers(to: ctrl)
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
            dpadBits = [0, 0, 0, 0]
            stickBits = [0, 0, 0, 0]
            detachGameplayHandlers()
        } else if isGameplayActive {
            for ctrl in controllersByPort.values {
                attachGameplayHandlers(to: ctrl)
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
        }
    }

    private func attachGameplayHandlers(to ctrl: GCController) {
        guard let gp = ctrl.extendedGamepad,
              let port = portByController[ObjectIdentifier(ctrl)] else { return }

        gp.buttonHome?.pressedChangedHandler = { [weak self] _, _, pressed in
            guard let self, pressed, self.isGameplayActive else { return }
            DispatchQueue.main.async { self.onOpenMenu?() }
        }

        gp.valueChangedHandler = { [weak self] gamepad, _ in
            self?.handleExtendedGamepadUpdate(gamepad, port: port)
        }
    }

    private func handleExtendedGamepadUpdate(_ gp: GCExtendedGamepad, port: Int) {
        guard let bridge, isGameplayActive else { return }
        let p = UInt32(port)

        // Check pause menu combos: Select+Start OR L3+R3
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

        // Face buttons (SNES physical layout: South=B, East=A, West=Y, North=X; swapAB reverses A/B)
        let swap = swapAB
        bridge.setButton(swap ? .a : .b, pressed: gp.buttonA.isPressed, forPort: p)
        bridge.setButton(swap ? .b : .a, pressed: gp.buttonB.isPressed, forPort: p)
        bridge.setButton(swap ? .x : .y, pressed: gp.buttonX.isPressed, forPort: p)
        bridge.setButton(swap ? .y : .x, pressed: gp.buttonY.isPressed, forPort: p)

        bridge.setButton(.l, pressed: gp.leftShoulder.isPressed, forPort: p)
        bridge.setButton(.r, pressed: gp.rightShoulder.isPressed, forPort: p)
        bridge.setButton(.l2, pressed: gp.leftTrigger.value > 0.25, forPort: p)
        bridge.setButton(.r2, pressed: gp.rightTrigger.value > 0.25, forPort: p)
        bridge.setButton(.l3, pressed: l3Down, forPort: p)
        bridge.setButton(.r3, pressed: r3Down, forPort: p)
        bridge.setButton(.start, pressed: startDown, forPort: p)
        bridge.setButton(.select, pressed: selectDown, forPort: p)

        // Analog sticks (Libretro Y-axis: +32767 = down, -32767 = up)
        let lx = gp.leftThumbstick.xAxis.value
        let ly = gp.leftThumbstick.yAxis.value
        let rx = gp.rightThumbstick.xAxis.value
        let ry = gp.rightThumbstick.yAxis.value

        bridge.setAnalog(x: scaleAxis(lx), y: scaleAxis(-ly), rightStick: false, forPort: p)
        bridge.setAnalog(x: scaleAxis(rx), y: scaleAxis(-ry), rightStick: true, forPort: p)

        // Merge D-pad + left stick for 2D / D-pad systems (and N64 C-buttons / menus)
        var dBits: UInt8 = 0
        if gp.dpad.up.isPressed { dBits |= 1 }
        if gp.dpad.down.isPressed { dBits |= 2 }
        if gp.dpad.left.isPressed { dBits |= 4 }
        if gp.dpad.right.isPressed { dBits |= 8 }
        dpadBits[port] = dBits

        var sBits: UInt8 = 0
        let mirrorStickToDpad = (activeSys != "n64" && activeSys != "psp")
        if mirrorStickToDpad {
            if ly > 0.45 { sBits |= 1 }
            if ly < -0.45 { sBits |= 2 }
            if lx < -0.45 { sBits |= 4 }
            if lx > 0.45 { sBits |= 8 }
        }
        stickBits[port] = sBits

        let merged = dBits | sBits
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
        // Libretro pointer coords: -0x7fff...+0x7fff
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
