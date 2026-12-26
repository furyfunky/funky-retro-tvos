import Combine
import SwiftUI
import UIKit

/// RetroCoreBridge serializes all libretro calls internally via its emulation thread & locks.
extension RetroCoreBridge: @unchecked Sendable {}

/// Non-isolated ObjC delegate proxy so high-frequency 60fps video frames & rumble callbacks
/// never hop unnecessarily through MainActor.
private final class CoreDelegateProxy: NSObject, RetroCoreDelegate {
    weak var metalView: RetroMetalView?
    var onBoot: ((Bool) -> Void)?
    var onFail: ((String) -> Void)?

    func retroCoreDidRenderFrameBGRA(
        _ bgraData: UnsafePointer<UInt8>,
        width: UInt32,
        height: UInt32,
        aspectRatio: Float,
        rotation: UInt32
    ) {
        metalView?.updateFrame(
            bgraData: bgraData,
            width: Int(width),
            height: Int(height),
            aspectRatio: aspectRatio,
            rotation: rotation
        )
    }

    func retroCoreDidBoot(usesHWRender: Bool) {
        onBoot?(usesHWRender)
    }

    func retroCoreDidFail(message: String) {
        onFail?(message)
    }

    func retroCoreRumble(port: UInt32, strong: UInt16, weak: UInt16) {
        RetroInputManager.shared.setRumble(port: port, strong: strong, weak: weak)
    }
}

enum EmulatorPhase: Equatable {
    case loading
    case playing
    case savingAndExiting
    case failed(String)
    case lostLock
    case exitSaveFailed(String)
}

enum SlotPanelMode: Equatable {
    case save
    case load
}

@MainActor
final class EmulatorSessionViewModel: ObservableObject {
    let request: GameLaunchRequest
    let hostVC = EmulatorHostViewController()
    let bridge = RetroCoreBridge()
    private let delegateProxy = CoreDelegateProxy()

    @Published var phase: EmulatorPhase = .loading
    @Published var progressLabel: String = "Đang đọc thông tin game từ NAS…"
    @Published var progressFraction: Double? = nil
    @Published var menuOpen = false
    @Published var slotPanelMode: SlotPanelMode? = nil
    @Published var slotMeta: [String: RetroStateMeta] = [:]
    @Published var loadingSlots = false

    @Published var filterMode: RetroVideoFilter = ServerConfig.shared.defaultFilter
    @Published var aspectMode: RetroAspectMode = ServerConfig.shared.defaultAspect
    @Published var fastForward: Double = 1.0
    @Published var coreFPS: Double = 0
    @Published var diskCount: Int = 0
    @Published var currentDisk: Int = 0
    @Published var toastText: String?

    // Pokémon takeover & older-state confirmations
    @Published var takeoverPromptText: String?
    private var takeoverContinuation: CheckedContinuation<Bool, Never>?
    @Published var pendingOlderSlot: (slot: String, updatedAt: String?)?

    private var launchInfo: RetroLaunchInfo?
    private var coreSpec: CoreSpec?
    private var saveSync: GameSaveSyncProtocol?
    private var statesAllowed = true
    private var frozenShotJPEG: Data?

    private var prepareTask: Task<Void, Never>?
    private var tickerTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var lastAutoStateAt = Date()
    private var lastHeartbeatAt = Date()
    private var onFinishedExit: (() -> Void)?

    var remotePlayable: Bool { !CoreCatalog.needsGamepad(request.sys) }
    var slots: SaveSlots { saveSync?.slots ?? SaveSlots.appleTV }

    var saveStatusDescription: String {
        guard let s = saveSync else { return "" }
        if s.readOnly {
            return "Save trong game (SRAM): Không ghi đè save trên NAS (khác kích thước)."
        }
        if let err = s.lastError {
            return "Save trong game: Chưa lên NAS (\(err)) · sẽ tự thử lại."
        }
        if let at = s.lastUploadAt {
            let iso = ISO8601DateFormatter().string(from: at)
            return "Save trong game đã đồng bộ lên NAS \(RetroFormat.relativeTime(iso))."
        }
        if s.usingLocalStateFallback {
            return "Save trong game tự đồng bộ lên NAS · Save state đang lưu tạm trên Apple TV."
        }
        return "Save trong game tự động đồng bộ lên NAS mỗi khi bạn lưu."
    }

    init(request: GameLaunchRequest) {
        self.request = request
        delegateProxy.metalView = hostVC.metalView
        delegateProxy.onBoot = { [weak self] usesHW in
            Task { @MainActor in self?.handleCoreBooted(usesHW: usesHW) }
        }
        delegateProxy.onFail = { [weak self] msg in
            Task { @MainActor in self?.handleCoreFailed(msg) }
        }
        bridge.delegate = delegateProxy
    }

    func start(onExit: @escaping () -> Void) {
        self.onFinishedExit = onExit
        UIApplication.shared.isIdleTimerDisabled = true
        prepareTask = Task {
            await prepareAndBoot()
        }
    }

    func showToast(_ msg: String, seconds: Double = 2.6) {
        toastTask?.cancel()
        toastText = msg
        toastTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { toastText = nil }
        }
    }

    // MARK: - Prepare & Boot Pipeline

    private func prepareAndBoot() async {
        do {
            let launch: RetroLaunchInfo
            if request.isPokemonAnime {
                progressLabel = "Đang kết nối máy chủ Pokémon Anime…"
                guard let pkCfg = await RetroAPIClient.shared.fetchPokemonConfig() else {
                    phase = .failed("Không kết nối được máy chủ Pokémon Anime (\(ServerConfig.shared.activePokemonBase)).")
                    return
                }
                guard pkCfg.romAvailable == true else {
                    phase = .failed("Máy chủ Pokémon Anime chưa có file ROM.")
                    return
                }
                let sha = pkCfg.romSha1 ?? ""
                launch = RetroLaunchInfo(
                    sys: "gba",
                    title: pkCfg.gameName ?? request.title,
                    core: "mgba",
                    file: "Pokemon Anime Version.gba",
                    key: "pokemonfireredversion",
                    size: pkCfg.romSize,
                    romUrl: "\(ServerConfig.shared.activePokemonBase)/api/rom?v=\(sha)",
                    saveId: PokemonSaveSync.stateId,
                    states: true,
                    autoState: 180
                )
            } else {
                launch = try await RetroAPIClient.shared.fetchLaunch(sys: request.sys, idParam: request.idParam)
            }
            launchInfo = launch
            statesAllowed = launch.statesAllowed

            guard let spec = CoreCatalog.spec(forSystem: request.sys, webCore: launch.core) else {
                phase = .failed("Hệ máy này chưa có trình giả lập native trên Apple TV.")
                return
            }
            guard let coreBinPath = spec.bundledBinaryPath else {
                phase = .failed("Thiếu framework core \(spec.frameworkFolderName) trong bản cài đặt IPA.")
                return
            }
            coreSpec = spec
            if spec.usesHWRender {
                filterMode = .smooth
            }

            // BIOS & PPSSPP support files
            if let biosRel = launch.biosUrl, !biosRel.isEmpty {
                try await RomCacheManager.shared.ensureBIOS(biosRelURL: biosRel) { [weak self] msg in
                    Task { @MainActor in
                        self?.progressLabel = msg
                        self?.progressFraction = nil
                    }
                }
            }
            if spec.name == "ppsspp" {
                RomCacheManager.shared.ensurePPSSPPAssets { [weak self] msg in
                    Task { @MainActor in
                        self?.progressLabel = msg
                        self?.progressFraction = nil
                    }
                }
            }

            // Download / cache / unpack ROM
            let gameURL = try await RomCacheManager.shared.prepareROM(sys: request.sys, launch: launch, core: spec) { [weak self] label, done, total in
                Task { @MainActor in
                    if total > 0 {
                        self?.progressLabel = "\(label) (\(RetroFormat.fileSize(done)) / \(RetroFormat.fileSize(total)))"
                        self?.progressFraction = min(1.0, Double(done) / Double(total))
                    } else {
                        self?.progressLabel = label
                        self?.progressFraction = nil
                    }
                }
            }

            try Task.checkCancellation()

            // Fresh isolated save working directory for this game run
            let savesDir = RomCacheManager.shared.savesRoot
            let fm = FileManager.default
            try? fm.removeItem(at: savesDir)
            try fm.createDirectory(at: savesDir, withIntermediateDirectories: true)

            let syncObj: GameSaveSyncProtocol
            if request.isPokemonAnime {
                let ps = PokemonSaveSync(pokemonBase: ServerConfig.shared.activePokemonBase)
                progressLabel = "Đang giữ quyền chơi Pokémon Anime…"
                progressFraction = nil
                var claim = try await ps.claimLock(takeover: false)
                if claim.owner != true {
                    let who = claim.holder?.label?.isEmpty == false ? claim.holder!.label! : "thiết bị khác"
                    let sinceStr: String
                    if let ms = claim.holder?.since, ms > 0 {
                        let iso = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
                        sinceStr = " từ \(RetroFormat.relativeTime(iso))"
                    } else {
                        sinceStr = ""
                    }
                    let take = await askTakeover(message: "\(who) đang chơi game này\(sinceStr). Tiếp quản sẽ dừng máy kia và đồng bộ save chung tiếp từ Apple TV.")
                    if !take {
                        forceQuit()
                        return
                    }
                    claim = try await ps.claimLock(takeover: true)
                    if claim.owner != true {
                        phase = .failed("Không giữ được quyền chơi Pokémon Anime. Thử lại sau ít phút.")
                        return
                    }
                }
                syncObj = ps
            } else {
                let ownSav: URL? = (spec.name == "melonds")
                    ? savesDir.appendingPathComponent(gameURL.deletingPathExtension().lastPathComponent + ".sav")
                    : nil
                syncObj = RetroSaveSync(sys: request.sys, launch: launch, savesDir: savesDir, ownSaveFile: ownSav)
            }
            saveSync = syncObj

            progressLabel = "Đang lấy save từ NAS…"
            progressFraction = nil
            let initialSRAM = try await syncObj.pullInitialSRAM()
            if statesAllowed {
                _ = await syncObj.checkStateSlotSupport()
            }

            try Task.checkCancellation()

            progressLabel = "Đang khởi động \(spec.displayName)…"
            let safe = SafeModeWatchdog.isSafe(core: spec.name)
            let opts = spec.effectiveOptions(safeMode: safe)
            SafeModeWatchdog.markStarted(core: spec.name)

            hostVC.switchToHWRender(spec.usesHWRender)
            hostVC.applyVideoSettings(filter: filterMode, aspect: aspectMode)
            hostVC.view.layoutIfNeeded()

            bridge.start(
                corePath: coreBinPath,
                gamePath: gameURL.path,
                systemDirectory: RomCacheManager.shared.systemRoot.path,
                savesDirectory: savesDir.path,
                options: opts,
                initialSRAM: initialSRAM,
                glesView: spec.usesHWRender ? hostVC.glesView : nil
            )
        } catch is CancellationError {
            // Cancelled cleanly by user
        } catch {
            SafeModeWatchdog.markStopped()
            phase = .failed(error.localizedDescription)
        }
    }

    private func askTakeover(message: String) async -> Bool {
        await withCheckedContinuation { cont in
            self.takeoverContinuation = cont
            self.takeoverPromptText = message
        }
    }

    func resolveTakeover(_ accept: Bool) {
        takeoverPromptText = nil
        takeoverContinuation?.resume(returning: accept)
        takeoverContinuation = nil
    }

    private func handleCoreBooted(usesHW: Bool) {
        hostVC.switchToHWRender(usesHW)
        phase = .playing
        lastAutoStateAt = Date()
        lastHeartbeatAt = Date()

        RetroInputManager.shared.beginGameplay(bridge: bridge, systemId: request.sys) { [weak self] in
            Task { @MainActor in self?.openMenu() }
        }

        // Apply configured auto-cheats (e.g. Super Bomberman infinite lives)
        if ServerConfig.shared.cheatsEnabled {
            let codes = CheatsDatabase.codes(sys: request.sys, idParam: request.idParam)
            if !codes.isEmpty {
                Task.detached(priority: .userInitiated) { [bridge] in
                    bridge.resetCheats()
                    for (idx, code) in codes.enumerated() {
                        bridge.setCheat(index: UInt32(idx), enabled: true, code: code)
                    }
                }
            }
        }

        // Post-boot SRAM check, /api/played, disc count, and optional resume state
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, phase == .playing else { return }

            let sram: Data? = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .utility).async { [bridge] in
                    cont.resume(returning: bridge.serializeSRAM())
                }
            }
            if let warn = saveSync?.afterBoot(currentSRAM: sram) {
                showToast(warn, seconds: 7.0)
            }
            if let info = launchInfo {
                await saveSync?.notifyPlayed(
                    title: info.title,
                    launchQuery: "?sys=\(request.sys)&\(request.idParam)",
                    thumb: info.thumb
                )
            }

            let dCount = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .utility).async { [bridge] in
                    cont.resume(returning: bridge.availableDiskCount())
                }
            }
            diskCount = dCount
            if dCount > 1 {
                currentDisk = await withCheckedContinuation { cont in
                    DispatchQueue.global(qos: .utility).async { [bridge] in
                        cont.resume(returning: bridge.currentDiskIndex())
                    }
                }
            }

            // Optional resume save state
            if let slot = request.resumeSlot, statesAllowed, let sync = saveSync {
                try? await Task.sleep(nanoseconds: 550_000_000)
                do {
                    let stData = try await sync.getState(slot: slot)
                    let ok = await withCheckedContinuation { cont in
                        DispatchQueue.global(qos: .userInitiated).async { [bridge] in
                            cont.resume(returning: bridge.unserializeState(stData))
                        }
                    }
                    if ok, let pk = sync as? PokemonSaveSync {
                        let cur = await withCheckedContinuation { cont in
                            DispatchQueue.global(qos: .utility).async { [bridge] in
                                cont.resume(returning: bridge.serializeSRAM())
                            }
                        }
                        pk.afterStateLoad(currentSRAM: cur)
                    }
                    showToast(ok ? "Đã tải \(slots.label(for: slot))" : "Trạng thái này không tương thích với core hiện tại")
                } catch {
                    showToast("Không tải được trạng thái: \(error.localizedDescription)", seconds: 4.5)
                }
            }
        }

        startBackgroundTicker()
    }

    private func handleCoreFailed(_ message: String) {
        SafeModeWatchdog.markStopped()
        RetroInputManager.shared.endGameplay()
        phase = .failed(message)
    }

    // MARK: - 4-second Background Sync & Auto-Save Ticker

    private func startBackgroundTicker() {
        tickerTask?.cancel()
        tickerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if Task.isCancelled || phase != .playing { continue }

                coreFPS = bridge.currentFPS

                if let pk = saveSync as? PokemonSaveSync {
                    if Date().timeIntervalSince(lastHeartbeatAt) >= 30 {
                        lastHeartbeatAt = Date()
                        let stillOwner = await pk.heartbeat()
                        if !stillOwner {
                            bridge.setPaused(true)
                            RetroInputManager.shared.setGameplayPaused(true)
                            menuOpen = false
                            phase = .lostLock
                            return
                        }
                    }
                }

                if !menuOpen, let sync = saveSync {
                    let sram: Data? = sync.isBundled ? nil : await withCheckedContinuation { cont in
                        DispatchQueue.global(qos: .utility).async { [bridge] in
                            cont.resume(returning: bridge.serializeSRAM())
                        }
                    }
                    _ = await sync.pushSRAM(currentSRAM: sram, reason: "timer")

                    let autoEvery = Double(launchInfo?.autoStateInterval ?? 180)
                    if statesAllowed && Date().timeIntervalSince(lastAutoStateAt) >= autoEvery {
                        lastAutoStateAt = Date()
                        await performAutoState(quiet: true)
                    }
                }
            }
        }
    }

    private func performAutoState(quiet: Bool) async {
        guard let sync = saveSync, let coreName = coreSpec?.name else { return }
        let (stateData, jpeg): (Data?, Data?) = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async { [bridge] in
                let st = bridge.serializeState()
                let shot = bridge.captureScreenshotJPEG(maxWidth: 480, quality: 0.78)
                cont.resume(returning: (st, shot))
            }
        }
        guard let stateData else { return }
        do {
            try await sync.putState(slot: slots.auto, raw: stateData, coreName: coreName, jpeg: jpeg)
            if !quiet { showToast("Đã tự lưu trạng thái lên NAS") }
        } catch {
            // Silent auto-state failure; SRAM still synced
        }
    }

    // MARK: - Pause Menu & Controls

    func openMenu() {
        guard phase == .playing, !menuOpen else { return }
        bridge.setPaused(true)
        RetroInputManager.shared.setGameplayPaused(true)
        coreFPS = bridge.currentFPS

        // Capture screenshot right when pausing for crisp save-slot previews
        DispatchQueue.global(qos: .userInitiated).async { [weak self, bridge] in
            let shot = bridge.captureScreenshotJPEG(maxWidth: 480, quality: 0.8)
            Task { @MainActor in self?.frozenShotJPEG = shot }
        }
        menuOpen = true
    }

    func closeMenu() {
        slotPanelMode = nil
        menuOpen = false
        bridge.setPaused(false)
        RetroInputManager.shared.setGameplayPaused(false)
    }

    func tapRemoteButtonAfterMenu(_ button: RetroButtonID) {
        closeMenu()
        Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            bridge.setButton(button, pressed: true, forPort: 0)
            try? await Task.sleep(nanoseconds: 160_000_000)
            bridge.setButton(button, pressed: false, forPort: 0)
        }
    }

    func cycleFastForward() {
        if fastForward < 1.5 { fastForward = 2.0 }
        else if fastForward < 2.5 { fastForward = 3.0 }
        else { fastForward = 1.0 }
        bridge.fastForwardMultiplier = fastForward
    }

    func cycleFilter() {
        let all = RetroVideoFilter.allCases
        let next = all[(filterMode.rawValue + 1) % all.count]
        filterMode = next
        hostVC.applyVideoSettings(filter: filterMode, aspect: aspectMode)
    }

    func cycleAspect() {
        let all = RetroAspectMode.allCases
        let next = all[(aspectMode.rawValue + 1) % all.count]
        aspectMode = next
        hostVC.applyVideoSettings(filter: filterMode, aspect: aspectMode)
    }

    func swapToNextDisk() {
        guard diskCount > 1 else { return }
        let next = (currentDisk + 1) % diskCount
        Task {
            let ok = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async { [bridge] in
                    cont.resume(returning: bridge.changeDisk(index: next))
                }
            }
            if ok {
                currentDisk = next
                showToast("Đã đổi sang đĩa \(next + 1) / \(diskCount)")
                closeMenu()
            } else {
                showToast("Không đổi được đĩa")
            }
        }
    }

    func resetGame() {
        Task {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async { [bridge] in
                    bridge.resetGame()
                    cont.resume()
                }
            }
            showToast("Đã khởi động lại game")
            closeMenu()
        }
    }

    // MARK: - Save & Load State Slots

    func openSlots(mode: SlotPanelMode) {
        slotPanelMode = mode
        loadingSlots = true
        Task {
            slotMeta = await saveSync?.fetchStateMetadata() ?? [:]
            loadingSlots = false
        }
    }

    func saveToSlot(_ slot: String) {
        guard let sync = saveSync, let coreName = coreSpec?.name else { return }
        showToast("Đang lưu \(slots.label(for: slot)) lên NAS…", seconds: 15)
        let shot = frozenShotJPEG
        Task {
            let raw: Data? = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async { [bridge] in
                    cont.resume(returning: bridge.serializeState())
                }
            }
            guard let raw else {
                showToast("Core này không hỗ trợ xuất trạng thái.", seconds: 4)
                return
            }
            do {
                try await sync.putState(slot: slot, raw: raw, coreName: coreName, jpeg: shot)
                showToast("Đã lưu \(slots.label(for: slot)) lên NAS")
                closeMenu()
            } catch {
                showToast("Lưu thất bại: \(error.localizedDescription)", seconds: 5)
            }
        }
    }

    func loadFromSlot(_ slot: String, updatedAt: String?, confirmed: Bool = false) {
        guard let sync = saveSync else { return }
        if !confirmed, let pk = sync as? PokemonSaveSync, pk.isOlderThanShared(stateUpdatedAt: updatedAt) {
            pendingOlderSlot = (slot, updatedAt)
            return
        }
        showToast("Đang tải \(slots.label(for: slot))…", seconds: 15)
        Task {
            do {
                let raw = try await sync.getState(slot: slot)
                let ok = await withCheckedContinuation { cont in
                    DispatchQueue.global(qos: .userInitiated).async { [bridge] in
                        cont.resume(returning: bridge.unserializeState(raw))
                    }
                }
                if ok, let pk = sync as? PokemonSaveSync {
                    let sram = await withCheckedContinuation { cont in
                        DispatchQueue.global(qos: .utility).async { [bridge] in
                            cont.resume(returning: bridge.serializeSRAM())
                        }
                    }
                    pk.afterStateLoad(currentSRAM: sram)
                }
                showToast(ok ? "Đã tải \(slots.label(for: slot))" : "Trạng thái này không tương thích")
                closeMenu()
            } catch {
                showToast("Không tải được: \(error.localizedDescription)", seconds: 5)
            }
        }
    }

    // MARK: - Background Flush & Save & Quit

    func handleBackgrounded() {
        SafeModeWatchdog.markStopped()
        RetroInputManager.shared.stopAllRumble()
        guard phase == .playing, let sync = saveSync else { return }
        Task {
            let sram: Data? = sync.isBundled ? nil : await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .utility).async { [bridge] in
                    cont.resume(returning: bridge.serializeSRAM())
                }
            }
            _ = await sync.pushSRAM(currentSRAM: sram, reason: "background")
        }
    }

    func handleForegrounded() {
        if phase == .playing, let name = coreSpec?.name {
            SafeModeWatchdog.markStarted(core: name)
        }
    }

    func saveAndQuit() {
        guard phase != .savingAndExiting else { return }
        tickerTask?.cancel()
        menuOpen = false
        slotPanelMode = nil
        bridge.setPaused(true)
        RetroInputManager.shared.setGameplayPaused(true)
        phase = .savingAndExiting

        Task {
            var sramErr: String? = nil
            if let sync = saveSync {
                let sram: Data? = sync.isBundled ? nil : await withCheckedContinuation { cont in
                    DispatchQueue.global(qos: .userInitiated).async { [bridge] in
                        cont.resume(returning: bridge.serializeSRAM())
                    }
                }
                _ = await sync.pushSRAM(currentSRAM: sram, reason: "exit")
                if sync.dirty {
                    sramErr = sync.lastError ?? "Không thể kết nối NAS"
                }
                if statesAllowed, let coreName = coreSpec?.name {
                    let (st, shot): (Data?, Data?) = await withCheckedContinuation { cont in
                        DispatchQueue.global(qos: .userInitiated).async { [bridge] in
                            let s = bridge.serializeState()
                            let j = bridge.captureScreenshotJPEG(maxWidth: 480, quality: 0.78)
                            cont.resume(returning: (s, j))
                        }
                    }
                    if let st {
                        try? await sync.putState(slot: slots.auto, raw: st, coreName: coreName, jpeg: shot ?? frozenShotJPEG)
                    }
                }
            }

            if let sramErr {
                phase = .exitSaveFailed(sramErr)
            } else {
                forceQuit()
            }
        }
    }

    func forceQuit() {
        prepareTask?.cancel()
        tickerTask?.cancel()
        RetroInputManager.shared.endGameplay()
        UIApplication.shared.isIdleTimerDisabled = false

        let syncToClose = saveSync
        let bridgeToStop = bridge
        Task.detached(priority: .userInitiated) {
            await syncToClose?.closeSession()
            bridgeToStop.stopSync()
            await MainActor.run {
                SafeModeWatchdog.markStopped()
                self.onFinishedExit?()
            }
        }
    }
}

// MARK: - Fullscreen Emulator SwiftUI View

struct EmulatorScreenView: View {
    let request: GameLaunchRequest
    let onExit: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var inputManager: RetroInputManager
    @StateObject private var vm: EmulatorSessionViewModel

    init(request: GameLaunchRequest, onExit: @escaping () -> Void) {
        self.request = request
        self.onExit = onExit
        _vm = StateObject(wrappedValue: EmulatorSessionViewModel(request: request))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Native Metal + OpenGLES3 Host Canvas
            EmulatorCanvasRepresentable(
                controller: vm.hostVC,
                isGameplayFocused: vm.phase == .playing && !vm.menuOpen && vm.takeoverPromptText == nil,
                remotePlayable: vm.remotePlayable,
                filter: vm.filterMode,
                aspect: vm.aspectMode
            ) {
                vm.openMenu()
            }
            .ignoresSafeArea()

            // NDS Virtual Touch Pointer Indicator (when playing Nintendo DS)
            if vm.phase == .playing && !vm.menuOpen && inputManager.pointerActive {
                GeometryReader { geo in
                    Circle()
                        .strokeBorder(Color.white.opacity(0.85), lineWidth: 2.5)
                        .background(Circle().fill(FRTheme.cyan.opacity(0.35)))
                        .frame(width: 24, height: 24)
                        .position(
                            x: geo.size.width * inputManager.pointerNormalized.x,
                            y: geo.size.height * inputManager.pointerNormalized.y
                        )
                        .allowsHitTesting(false)
                }
                .ignoresSafeArea()
            }

            // Loading / Saving / Error overlays
            switch vm.phase {
            case .loading:
                loadingOverlay(title: request.title, showCancel: true)
            case .savingAndExiting:
                loadingOverlay(title: "Đang lưu tiến trình lên NAS…", showCancel: false)
            case .failed(let msg):
                errorOverlay(title: "Không mở được game", message: msg, allowRetrySave: false)
            case .lostLock:
                errorOverlay(
                    title: "Thiết bị khác đã tiếp quản game",
                    message: "Save chung Pokémon Anime hiện do thiết bị kia giữ. Apple TV đã tạm dừng và không ghi đè.",
                    allowRetrySave: false
                )
            case .exitSaveFailed(let err):
                errorOverlay(
                    title: "Chưa lưu được save lên NAS",
                    message: "\(err)\n\nKiểm tra lại kết nối Wi-Fi / NAS rồi bấm Thử lại để không mất tiến trình.",
                    allowRetrySave: true
                )
            case .playing:
                EmptyView()
            }

            // Liquid-Glass Pause Menu Overlay
            if vm.menuOpen {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()

                if let mode = vm.slotPanelMode {
                    slotGridOverlay(mode: mode)
                } else {
                    pauseMenuOverlay
                }
            }

            // Pokémon Takeover Dialog
            if let prompt = vm.takeoverPromptText {
                takeoverOverlay(prompt)
            }

            // Toast Pill
            if let toast = vm.toastText {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(FRTheme.textPrimary)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                            .background(
                                Capsule().fill(.ultraThinMaterial)
                                    .overlay(Capsule().fill(Color.black.opacity(0.65)))
                                    .overlay(Capsule().strokeBorder(FRTheme.borderStrong, lineWidth: 1))
                            )
                    }
                    .padding(.trailing, 48)
                    .padding(.bottom, 36)
                }
            }
        }
        .onExitCommand {
            if vm.slotPanelMode != nil {
                vm.slotPanelMode = nil
            } else if vm.menuOpen {
                vm.closeMenu()
            } else if vm.phase == .loading {
                vm.forceQuit()
            } else if vm.phase == .playing {
                if !RetroInputManager.shared.recentlyPressedGamepadFaceButton {
                    vm.openMenu()
                }
            }
        }
        .alert(
            "Trạng thái này cũ hơn save chung",
            isPresented: Binding(
                get: { vm.pendingOlderSlot != nil },
                set: { if !$0 { vm.pendingOlderSlot = nil } }
            )
        ) {
            Button("Vẫn tải") {
                if let p = vm.pendingOlderSlot {
                    vm.pendingOlderSlot = nil
                    vm.loadFromSlot(p.slot, updatedAt: p.updatedAt, confirmed: true)
                }
            }
            Button("Thôi", role: .cancel) { vm.pendingOlderSlot = nil }
        } message: {
            Text("Save chung Pokémon Anime được lưu mới hơn trạng thái này. Nếu tải rồi bấm Lưu trong game, tiến trình chung của cả nhà sẽ quay lại mốc cũ.")
        }
        .onChange(of: scenePhase) { _, next in
            if next == .background {
                vm.handleBackgrounded()
            } else if next == .active {
                vm.handleForegrounded()
            }
        }
        .onAppear {
            vm.start(onExit: onExit)
        }
    }

    // MARK: - Overlays

    private func loadingOverlay(title: String, showCancel: Bool) -> some View {
        VStack(spacing: 22) {
            Text(title)
                .font(.system(size: 32, weight: .heavy))
                .foregroundColor(FRTheme.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            Text(vm.progressLabel)
                .font(.system(size: 21))
                .foregroundColor(FRTheme.textSecondary)
                .multilineTextAlignment(.center)

            if let frac = vm.progressFraction {
                ProgressView(value: frac)
                    .progressViewStyle(.linear)
                    .tint(FRTheme.accent)
                    .frame(width: 560)
            } else {
                ProgressView()
                    .scaleEffect(1.3)
            }

            Text(vm.remotePlayable
                 ? "Tay cầm: Select + Start mở menu · Siri Remote: OK = A, Play/Pause = B, Menu/Back = mở menu"
                 : "Mở menu trong game: Select + Start (hoặc L3 + R3) trên tay cầm, hoặc Menu/Back trên Siri Remote")
                .font(.system(size: 17))
                .foregroundColor(FRTheme.textDim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 640)

            if showCancel {
                Button("Huỷ & quay lại") {
                    vm.forceQuit()
                }
                .buttonStyle(ArcadeGlassButtonStyle())
            }
        }
        .padding(44)
        .frame(maxWidth: 760)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 26, style: .continuous).fill(FRTheme.bgModal.opacity(0.92))
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(FRTheme.borderStrong, lineWidth: 1.5))
    }

    private func errorOverlay(title: String, message: String, allowRetrySave: Bool) -> some View {
        VStack(spacing: 22) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 50))
                .foregroundColor(FRTheme.danger)
            Text(title)
                .font(.system(size: 30, weight: .heavy))
                .foregroundColor(FRTheme.danger)
            Text(message)
                .font(.system(size: 20))
                .foregroundColor(FRTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 660)
            HStack(spacing: 16) {
                if allowRetrySave {
                    Button("Thử lưu lại") {
                        vm.phase = .playing
                        vm.saveAndQuit()
                    }
                    .buttonStyle(ArcadePrimaryButtonStyle())

                    Button("Thoát (bỏ phần chưa lưu)") {
                        vm.forceQuit()
                    }
                    .buttonStyle(ArcadeGlassButtonStyle(tint: FRTheme.danger))
                } else {
                    Button("Quay lại thư viện") {
                        vm.forceQuit()
                    }
                    .buttonStyle(ArcadePrimaryButtonStyle())
                }
            }
        }
        .padding(44)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(FRTheme.bgModal.opacity(0.96))
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(FRTheme.danger.opacity(0.5), lineWidth: 1.5))
        )
    }

    private func takeoverOverlay(_ text: String) -> some View {
        VStack(spacing: 22) {
            Text("Đang có người chơi Pokémon Anime")
                .font(.system(size: 30, weight: .heavy))
                .foregroundColor(FRTheme.accentWarm)
            Text(text)
                .font(.system(size: 20))
                .foregroundColor(FRTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 640)
            HStack(spacing: 18) {
                Button("Vẫn vào (tiếp quản)") {
                    vm.resolveTakeover(true)
                }
                .buttonStyle(ArcadePrimaryButtonStyle())

                Button("Thoát") {
                    vm.resolveTakeover(false)
                }
                .buttonStyle(ArcadeGlassButtonStyle())
            }
        }
        .padding(44)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(FRTheme.bgModal.opacity(0.96))
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(FRTheme.accentWarm.opacity(0.5), lineWidth: 1.5))
        )
    }

    // MARK: - Liquid-Glass Pause Menu

    private var pauseMenuOverlay: some View {
        HStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(request.title)
                        .font(.system(size: 28, weight: .heavy))
                        .foregroundColor(FRTheme.textPrimary)
                        .lineLimit(2)

                    if vm.coreFPS > 0 {
                        Text(String(format: "Tốc độ: %.1f fps · %@", vm.coreFPS, vm.fastForward > 1.1 ? "Tua \(Int(vm.fastForward))×" : "Chuẩn 1×"))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(FRTheme.cyan)
                    }

                    Button {
                        vm.closeMenu()
                    } label: {
                        HStack {
                            Image(systemName: "play.fill")
                            Text("Tiếp tục chơi")
                            Spacer()
                        }
                    }
                    .buttonStyle(ArcadePrimaryButtonStyle(fill: FRTheme.green, textColor: FRTheme.primaryInk))

                    if vm.remotePlayable {
                        HStack(spacing: 12) {
                            Button("Bấm Start") { vm.tapRemoteButtonAfterMenu(.start) }
                                .buttonStyle(ArcadeGlassButtonStyle(horizontalPadding: 18, verticalPadding: 13))
                            Button("Bấm Select") { vm.tapRemoteButtonAfterMenu(.select) }
                                .buttonStyle(ArcadeGlassButtonStyle(horizontalPadding: 18, verticalPadding: 13))
                        }
                    }

                    Button {
                        vm.openSlots(mode: .save)
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.down.fill")
                            Text("Lưu trạng thái vào ô…")
                            Spacer()
                        }
                    }
                    .buttonStyle(ArcadeGlassButtonStyle())

                    Button {
                        vm.openSlots(mode: .load)
                    } label: {
                        HStack {
                            Image(systemName: "folder.fill")
                            Text("Tải trạng thái…")
                            Spacer()
                        }
                    }
                    .buttonStyle(ArcadeGlassButtonStyle())

                    Button {
                        vm.cycleFastForward()
                    } label: {
                        HStack {
                            Image(systemName: "forward.fill")
                            Text("Tua nhanh: \(Int(vm.fastForward))×")
                            Spacer()
                        }
                    }
                    .buttonStyle(ArcadeGlassButtonStyle(isSelected: vm.fastForward > 1.1, accentFill: FRTheme.accent.opacity(0.4)))

                    Button {
                        vm.cycleFilter()
                    } label: {
                        HStack {
                            Image(systemName: "sparkles.tv")
                            Text("Bộ lọc hình: \(vm.filterMode.label)")
                            Spacer()
                        }
                    }
                    .buttonStyle(ArcadeGlassButtonStyle())

                    Button {
                        vm.cycleAspect()
                    } label: {
                        HStack {
                            Image(systemName: "aspectratio")
                            Text("Khung hình: \(vm.aspectMode.label)")
                            Spacer()
                        }
                    }
                    .buttonStyle(ArcadeGlassButtonStyle())

                    if vm.diskCount > 1 {
                        Button {
                            vm.swapToNextDisk()
                        } label: {
                            HStack {
                                Image(systemName: "opticaldisc.fill")
                                Text("Đổi sang đĩa \((vm.currentDisk + 1) % vm.diskCount + 1) / \(vm.diskCount)")
                                Spacer()
                            }
                        }
                        .buttonStyle(ArcadeGlassButtonStyle())
                    }

                    Button {
                        vm.resetGame()
                    } label: {
                        HStack {
                            Image(systemName: "arrow.counterclockwise")
                            Text("Khởi động lại game")
                            Spacer()
                        }
                    }
                    .buttonStyle(ArcadeGlassButtonStyle())

                    Button {
                        vm.saveAndQuit()
                    } label: {
                        HStack {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                            Text("Lưu & thoát về thư viện")
                            Spacer()
                        }
                    }
                    .buttonStyle(ArcadeGlassButtonStyle(tint: FRTheme.accentWarm))

                    Text(vm.saveStatusDescription)
                        .font(.system(size: 15))
                        .foregroundColor(FRTheme.textMuted)
                        .padding(.top, 6)
                }
                .padding(32)
            }
            .frame(width: 540)
            .frame(maxHeight: 920)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 28, style: .continuous).fill(FRTheme.bgModal.opacity(0.90))
                }
            )
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(FRTheme.borderStrong, lineWidth: 1.5))
            .padding(.leading, 64)

            Spacer()
        }
    }

    // MARK: - 5x2 Save / Load State Slot Grid

    private func slotGridOverlay(mode: SlotPanelMode) -> some View {
        let shownSlots: [String] = (mode == .save)
            ? vm.slots.manual
            : vm.slots.all.filter { vm.slotMeta[$0] != nil }

        return VStack(alignment: .leading, spacing: 22) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(mode == .save ? "Lưu trạng thái vào ô nào?" : "Tải trạng thái đã lưu")
                        .font(.system(size: 32, weight: .heavy))
                        .foregroundColor(FRTheme.textPrimary)
                    Text("Ô riêng Apple TV (atv-auto, atv1–9) · Đồng bộ NAS an toàn, không đụng ô Web/Android")
                        .font(.system(size: 17))
                        .foregroundColor(FRTheme.textMuted)
                }
                Spacer()
                Button("Quay lại menu") { vm.slotPanelMode = nil }
                    .buttonStyle(ArcadeGlassButtonStyle())
            }

            if vm.loadingSlots {
                HStack(spacing: 14) {
                    ProgressView()
                    Text("Đang đọc danh sách ô lưu từ NAS…").font(.system(size: 20)).foregroundColor(FRTheme.textMuted)
                }
                .padding(.vertical, 40)
            } else if shownSlots.isEmpty {
                Text("Chưa có ô lưu trạng thái nào cho game này trên Apple TV.")
                    .font(.system(size: 22))
                    .foregroundColor(FRTheme.textMuted)
                    .padding(.vertical, 40)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: 5), spacing: 18) {
                    ForEach(shownSlots, id: \.self) { slot in
                        let meta = vm.slotMeta[slot]
                        let shotURL: URL? = (meta?.shot == true && !vm.isUsingLocalFallback && !vm.saveSyncId.isEmpty)
                            ? RetroAPIClient.shared.stateShotURL(
                                sys: request.isPokemonAnime ? "gba" : request.sys,
                                saveId: vm.saveSyncId,
                                slot: slot,
                                updatedAt: meta?.updatedAt
                            )
                            : nil
                        Button {
                            if mode == .save {
                                vm.saveToSlot(slot)
                            } else {
                                vm.loadFromSlot(slot, updatedAt: meta?.updatedAt)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                RetroAsyncImage(url: shotURL, contentMode: .fill, bypassCache: true) {
                                    ZStack {
                                        FRTheme.cardFallback
                                        Image(systemName: meta != nil ? "photo" : "plus.square.dashed")
                                            .font(.system(size: 28))
                                            .foregroundColor(FRTheme.textDim)
                                    }
                                }
                                .frame(height: 120)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                Text(vm.slots.label(for: slot))
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundColor(FRTheme.textPrimary)
                                Text(meta != nil ? RetroFormat.relativeTime(meta?.updatedAt) : "Ô trống")
                                    .font(.system(size: 15))
                                    .foregroundColor(meta != nil ? FRTheme.green : FRTheme.textDim)
                            }
                            .padding(12)
                            .background(FRTheme.bgCard)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(ArcadeCardButtonStyle(cornerRadius: 14))
                    }
                }
            }
        }
        .padding(38)
        .frame(maxWidth: 1380)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(FRTheme.bgModal.opacity(0.94))
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(FRTheme.borderStrong, lineWidth: 1.5))
    }
}

private extension EmulatorSessionViewModel {
    var saveSyncId: String {
        if request.isPokemonAnime { return PokemonSaveSync.stateId }
        return launchInfo?.saveId ?? ""
    }

    var isUsingLocalFallback: Bool {
        saveSync?.usingLocalStateFallback ?? false
    }
}
