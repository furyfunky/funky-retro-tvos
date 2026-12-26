import SwiftUI

struct GameDetailView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var inputManager: RetroInputManager

    let presentation: SelectedGamePresentation
    let onDismiss: () -> Void

    @State private var currentIdParam: String = ""
    @State private var launchInfo: RetroLaunchInfo?
    @State private var isLoading = true
    @State private var errorMsg: String?
    @State private var showSlotPicker = false
    @State private var showNoPadWarning = false
    @State private var pendingResumeSlot: String?

    private let slots = SaveSlots.appleTV

    private var isFavorited: Bool {
        guard let g = presentation.game else { return false }
        let k = g.favKey(sys: presentation.sys)
        return appState.favorites.contains(where: { $0.k == k })
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.78)
                .ignoresSafeArea()

            if showSlotPicker, let info = launchInfo {
                slotPickerPanel(info: info)
            } else {
                mainDetailPanel
            }
        }
        .onExitCommand {
            if showSlotPicker {
                showSlotPicker = false
            } else {
                onDismiss()
            }
        }
        .alert("Chưa nhận thấy tay cầm Bluetooth", isPresented: $showNoPadWarning) {
            Button("Quét lại tay cầm") {
                inputManager.startDiscovery()
                inputManager.refreshControllers()
                if inputManager.hasRealGamepad {
                    startGameNow(resumeSlot: pendingResumeSlot)
                }
            }
            Button("Vẫn mở game") {
                startGameNow(resumeSlot: pendingResumeSlot)
            }
            Button("Đóng", role: .cancel) {}
        } message: {
            Text("Hệ máy \(appState.systemName(for: presentation.sys)) cần tay cầm Bluetooth. Nếu anh dùng 8BitDo Micro, hãy gạt công tắc đáy sang chế độ S (Switch) và ghép lại trong Cài đặt Apple TV › Bluetooth, hoặc xem mục Cài đặt › Tay cầm trong app.")
        }
        .task {
            inputManager.refreshControllers()
            currentIdParam = presentation.idParam
            await loadLaunchInfo()
        }
    }

    private var mainDetailPanel: some View {
        let thumbPath = launchInfo?.thumb ?? presentation.thumb
        let thumbURL = thumbPath.flatMap { RetroAPIClient.shared.resolveURL($0) }
        let accent = Color(hex: CoreCatalog.accentHex(for: presentation.sys))

        return HStack(alignment: .top, spacing: 44) {
            // Left: Box Art
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(FRTheme.cardFallback)
                RetroAsyncImage(url: thumbURL, contentMode: .fit) {
                    VStack(spacing: 12) {
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: 64))
                            .foregroundColor(accent.opacity(0.6))
                        Text(appState.systemShort(for: presentation.sys))
                            .font(.system(size: 24, weight: .heavy))
                            .foregroundColor(accent)
                    }
                }
                .padding(18)
            }
            .frame(width: 360, height: 360)
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FRTheme.borderStrong, lineWidth: 1))

            // Right: Info & Actions
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Text(appState.systemName(for: presentation.sys))
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(FRTheme.primaryInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(accent))

                    if let padName = inputManager.primaryPadSummary {
                        Label("Đã nối: \(padName)", systemImage: "gamecontroller.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(FRTheme.green)
                    } else if CoreCatalog.needsGamepad(presentation.sys) {
                        Label("Cần tay cầm Bluetooth", systemImage: "gamecontroller.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(FRTheme.amber)
                    } else {
                        Label("Tay cầm / Siri Remote", systemImage: "appletvremote.gen4.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(FRTheme.green)
                    }
                }

                Text(launchInfo?.title ?? presentation.title)
                    .font(.system(size: 36, weight: .heavy))
                    .foregroundColor(FRTheme.textPrimary)
                    .lineLimit(2)

                if isLoading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Đang đọc thông tin & save từ NAS…")
                            .font(.system(size: 20))
                            .foregroundColor(FRTheme.textMuted)
                    }
                } else if let errorMsg {
                    Text("Không đọc được game: \(errorMsg)")
                        .font(.system(size: 20))
                        .foregroundColor(FRTheme.danger)
                    HStack(spacing: 14) {
                        Button("Thử lại") { Task { await loadLaunchInfo() } }
                            .buttonStyle(ArcadePrimaryButtonStyle())
                        Button("Đóng") { onDismiss() }
                            .buttonStyle(ArcadeGlassButtonStyle())
                    }
                } else if let info = launchInfo {
                    metadataLines(info: info)
                    actionButtons(info: info)
                }
            }
            .frame(width: 680, alignment: .leading)
        }
        .padding(44)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(FRTheme.bgModal.opacity(0.92))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(FRTheme.borderStrong, lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.65), radius: 40, y: 18)
    }

    @ViewBuilder
    private func metadataLines(info: RetroLaunchInfo) -> some View {
        let metaParts = [
            info.year,
            info.maker,
            info.region,
            RetroFormat.fileSize(info.size),
            info.discs.map { "\($0.count) đĩa" }
        ].compactMap { $0 }.filter { !$0.isEmpty }

        VStack(alignment: .leading, spacing: 8) {
            if !metaParts.isEmpty {
                Text(metaParts.joined(separator: " · "))
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(FRTheme.textSecondary)
            }
            if let sramAt = info.saves?.sram?.updatedAt {
                Label("Save trong game (SRAM) trên NAS: \(RetroFormat.relativeTime(sramAt)) · Dùng chung mọi máy", systemImage: "externaldrive.badge.checkmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(FRTheme.green)
            }
            if let core = CoreCatalog.spec(forSystem: info.sys, webCore: info.core) {
                Text("Trình giả lập: \(core.displayName)\(core.usesHWRender ? " · OpenGL ES 3.0" : " · Metal 4K")")
                    .font(.system(size: 17))
                    .foregroundColor(FRTheme.textDim)
            }
        }
    }

    @ViewBuilder
    private func actionButtons(info: RetroLaunchInfo) -> some View {
        let states = info.saves?.states ?? [:]
        let autoMeta = states[slots.auto]
        let manualSlots = slots.manual.filter { states[$0] != nil }

        VStack(alignment: .leading, spacing: 14) {
            if let autoMeta, info.statesAllowed {
                Button {
                    attemptPlay(resumeSlot: slots.auto)
                } label: {
                    HStack {
                        Image(systemName: "play.circle.fill")
                        Text("Tiếp tục  (Tự lưu \(RetroFormat.relativeTime(autoMeta.updatedAt)))")
                        Spacer()
                    }
                }
                .buttonStyle(ArcadePrimaryButtonStyle(fill: FRTheme.green, textColor: FRTheme.primaryInk))
            }

            Button {
                attemptPlay(resumeSlot: nil)
            } label: {
                HStack {
                    Image(systemName: "play.fill")
                    Text(autoMeta != nil ? "Chơi từ đầu  (giữ nguyên save trong game)" : "Chơi ngay")
                    Spacer()
                }
            }
            .buttonStyle(autoMeta != nil ? AnyButtonStyle(ArcadeGlassButtonStyle()) : AnyButtonStyle(ArcadePrimaryButtonStyle()))

            HStack(spacing: 14) {
                if !manualSlots.isEmpty && info.statesAllowed {
                    Button {
                        showSlotPicker = true
                    } label: {
                        Label("Tải ô lưu (\(manualSlots.count))", systemImage: "folder.fill")
                    }
                    .buttonStyle(ArcadeGlassButtonStyle())
                }

                if let variants = info.variants, variants.count > 1, (info.discs?.isEmpty ?? true) {
                    let curIdx = variants.firstIndex(where: { $0.f == info.file }) ?? 0
                    let curVar = variants[curIdx]
                    Button {
                        let next = variants[(curIdx + 1) % variants.count]
                        currentIdParam = "f=\(URLQueryEncoder.encode(next.f))"
                        Task { await loadLaunchInfo() }
                    } label: {
                        Label("Bản \(curIdx + 1)/\(variants.count): \(curVar.displayLabel)", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(ArcadeGlassButtonStyle())
                }
            }

            HStack(spacing: 14) {
                if let g = presentation.game {
                    Button {
                        appState.toggleFavorite(game: g, sys: presentation.sys)
                    } label: {
                        Label(isFavorited ? "Bỏ Yêu thích" : "Thêm Yêu thích", systemImage: isFavorited ? "star.fill" : "star")
                    }
                    .buttonStyle(ArcadeGlassButtonStyle(tint: isFavorited ? FRTheme.accentWarm : FRTheme.textPrimary))
                }

                Button("Đóng") { onDismiss() }
                    .buttonStyle(ArcadeGlassButtonStyle(tint: FRTheme.textMuted))
            }
        }
        .padding(.top, 6)
    }

    private func slotPickerPanel(info: RetroLaunchInfo) -> some View {
        let states = info.saves?.states ?? [:]
        let available = slots.all.filter { states[$0] != nil }

        return VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("Chọn ô lưu trạng thái (Apple TV)")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(FRTheme.textPrimary)
                Spacer()
                Button("Quay lại") { showSlotPicker = false }
                    .buttonStyle(ArcadeGlassButtonStyle())
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 300), spacing: 20)], spacing: 20) {
                ForEach(available, id: \.self) { slot in
                    if let meta = states[slot] {
                        let shotURL = (meta.shot == true)
                            ? RetroAPIClient.shared.stateShotURL(sys: info.sys, saveId: info.saveId, slot: slot, updatedAt: meta.updatedAt)
                            : nil
                        Button {
                            showSlotPicker = false
                            attemptPlay(resumeSlot: slot)
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                RetroAsyncImage(url: shotURL, contentMode: .fill) {
                                    ZStack {
                                        FRTheme.cardFallback
                                        Image(systemName: "photo")
                                            .font(.system(size: 32))
                                            .foregroundColor(FRTheme.textDim)
                                    }
                                }
                                .frame(height: 148)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                Text(slots.label(for: slot))
                                    .font(.system(size: 21, weight: .bold))
                                    .foregroundColor(FRTheme.textPrimary)
                                Text(RetroFormat.relativeTime(meta.updatedAt))
                                    .font(.system(size: 16))
                                    .foregroundColor(FRTheme.textMuted)
                            }
                            .padding(14)
                            .background(FRTheme.bgCard)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(ArcadeCardButtonStyle(cornerRadius: 16))
                    }
                }
            }
        }
        .padding(40)
        .frame(maxWidth: 1200)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(FRTheme.bgModal.opacity(0.94))
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(FRTheme.borderStrong, lineWidth: 1.5))
    }

    private func loadLaunchInfo() async {
        isLoading = true
        errorMsg = nil
        do {
            launchInfo = try await RetroAPIClient.shared.fetchLaunch(sys: presentation.sys, idParam: currentIdParam)
        } catch {
            errorMsg = error.localizedDescription
        }
        isLoading = false
    }

    private func attemptPlay(resumeSlot: String?) {
        inputManager.refreshControllers()
        if CoreCatalog.needsGamepad(presentation.sys) && !inputManager.hasRealGamepad {
            pendingResumeSlot = resumeSlot
            showNoPadWarning = true
            return
        }
        startGameNow(resumeSlot: resumeSlot)
    }

    private func startGameNow(resumeSlot: String?) {
        let req = GameLaunchRequest(
            sys: presentation.sys,
            idParam: currentIdParam,
            title: launchInfo?.title ?? presentation.title,
            thumb: launchInfo?.thumb ?? presentation.thumb,
            resumeSlot: resumeSlot,
            isPokemonAnime: false
        )
        appState.launchGame(req)
    }
}

/// Type-erased ButtonStyle helper for clean conditional styling in SwiftUI.
struct AnyButtonStyle: ButtonStyle {
    private let _makeBody: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) {
        _makeBody = { cfg in AnyView(style.makeBody(configuration: cfg)) }
    }
    func makeBody(configuration: Configuration) -> some View {
        _makeBody(configuration)
    }
}
