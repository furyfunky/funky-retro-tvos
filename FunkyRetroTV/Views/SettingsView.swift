import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var config: ServerConfig
    @EnvironmentObject private var inputManager: RetroInputManager

    @State private var lanHostDraft: String = ""
    @State private var portDraft: String = ""
    @State private var tailHostDraft: String = ""
    @State private var pkLanDraft: String = ""
    @State private var pkTailDraft: String = ""

    @State private var cacheSizeText = "Đang tính…"
    @State private var diagLines: [String] = []
    @State private var isCheckingDiag = false

    @State private var swapABState = RetroInputManager.shared.swapAB
    @State private var rumbleState = RetroInputManager.shared.rumbleEnabled

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 34) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cài đặt & Kiểm tra máy")
                        .font(.system(size: 42, weight: .heavy))
                        .foregroundColor(FRTheme.textPrimary)
                    Text("Kết nối NAS LAN/Tailscale, bộ lọc hình ảnh 4K, tay cầm Bluetooth & bộ đệm ROM")
                        .font(.system(size: 20))
                        .foregroundColor(FRTheme.textMuted)
                }

                // 1. NAS & Tailscale
                settingsCard(title: "Máy chủ NAS & Tailscale", icon: "server.rack") {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("IP NAS (LAN)").font(.system(size: 16, weight: .semibold)).foregroundColor(FRTheme.textMuted)
                            TextField("192.168.1.13", text: $lanHostDraft).frame(width: 300)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Cổng Retro").font(.system(size: 16, weight: .semibold)).foregroundColor(FRTheme.textMuted)
                            TextField("8130", text: $portDraft).frame(width: 140)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("IP NAS Tailscale (khi ra ngoài)").font(.system(size: 16, weight: .semibold)).foregroundColor(FRTheme.textMuted)
                            TextField("100.x.x.x", text: $tailHostDraft).frame(width: 340)
                        }
                    }

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Pokémon Anime (LAN)").font(.system(size: 16, weight: .semibold)).foregroundColor(FRTheme.textMuted)
                            TextField("http://192.168.1.24:4211", text: $pkLanDraft).frame(width: 390)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Pokémon Anime (Tailscale)").font(.system(size: 16, weight: .semibold)).foregroundColor(FRTheme.textMuted)
                            TextField("http://100.x.x.x:4211", text: $pkTailDraft).frame(width: 390)
                        }
                    }

                    HStack(spacing: 12) {
                        Text("Chế độ đường truyền:").font(.system(size: 19, weight: .semibold)).foregroundColor(FRTheme.textSecondary)
                        ForEach(RouteMode.allCases) { mode in
                            Button(mode.shortLabel) {
                                config.routeMode = mode
                                appState.showToast("Đã chọn: \(mode.label)")
                                Task { await appState.loadAll(); await runDiagnostics() }
                            }
                            .buttonStyle(ArcadeChipButtonStyle(isSelected: config.routeMode == mode, activeColor: FRTheme.cyan))
                        }
                    }

                    HStack(spacing: 16) {
                        Button("Lưu & kiểm tra kết nối") {
                            saveNetworkFields()
                            Task { await appState.loadAll(); await runDiagnostics() }
                        }
                        .buttonStyle(ArcadePrimaryButtonStyle())

                        Button("Mặc định LAN (\(ServerConfig.defaultLanHost))") {
                            config.resetDefaults()
                            syncDrafts()
                            Task { await appState.loadAll(); await runDiagnostics() }
                        }
                        .buttonStyle(ArcadeGlassButtonStyle())
                    }
                }

                // 2. Video & Shaders
                settingsCard(title: "Hình ảnh 4K (Metal & OpenGL ES 3)", icon: "sparkles.tv") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Bộ lọc mặc định cho game 2D / Pixel Art").font(.system(size: 18, weight: .semibold)).foregroundColor(FRTheme.textSecondary)
                        HStack(spacing: 12) {
                            ForEach(RetroVideoFilter.allCases) { filter in
                                Button(filter.label) {
                                    config.defaultFilter = filter
                                }
                                .buttonStyle(ArcadeChipButtonStyle(isSelected: config.defaultFilter == filter, activeColor: FRTheme.accent))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Tỉ lệ khung hình mặc định").font(.system(size: 18, weight: .semibold)).foregroundColor(FRTheme.textSecondary)
                        HStack(spacing: 12) {
                            ForEach(RetroAspectMode.allCases) { mode in
                                Button(mode.label) {
                                    config.defaultAspect = mode
                                }
                                .buttonStyle(ArcadeChipButtonStyle(isSelected: config.defaultAspect == mode, activeColor: FRTheme.accent))
                            }
                        }
                    }
                }

                // 3. Controllers & Cheats
                settingsCard(title: "Tay cầm Bluetooth & Điều khiển", icon: "gamecontroller.fill") {
                    if inputManager.connectedPads.isEmpty {
                        Text("Chưa có tay cầm Bluetooth nào đang kết nối (đang dùng Siri Remote). Ghép PS5 DualSense, Xbox Wireless, Nintendo Switch Pro hoặc 8BitDo trong Cài đặt Apple TV › Điều khiển từ xa và thiết bị › Bluetooth.")
                            .font(.system(size: 18))
                            .foregroundColor(FRTheme.textMuted)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(inputManager.connectedPads) { pad in
                                HStack(spacing: 12) {
                                    Text("Người chơi \(pad.port + 1)")
                                        .font(.system(size: 17, weight: .bold))
                                        .foregroundColor(FRTheme.primaryInk)
                                        .padding(.horizontal, 12).padding(.vertical, 5)
                                        .background(Capsule().fill(FRTheme.cyan))
                                    Text(pad.name)
                                        .font(.system(size: 20, weight: .semibold))
                                        .foregroundColor(FRTheme.textPrimary)
                                    if pad.hasHaptics {
                                        Text("· Có rung Haptics")
                                            .font(.system(size: 17))
                                            .foregroundColor(FRTheme.green)
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 14) {
                        Button(swapABState ? "Bố cục nút: Đảo A ↔ B (Xbox)" : "Bố cục nút: Chuẩn Nintendo / SNES") {
                            swapABState.toggle()
                            RetroInputManager.shared.swapAB = swapABState
                        }
                        .buttonStyle(ArcadeGlassButtonStyle(isSelected: swapABState, accentFill: FRTheme.violet.opacity(0.45)))

                        Button(rumbleState ? "Rung tay cầm: BẬT" : "Rung tay cầm: TẮT") {
                            rumbleState.toggle()
                            RetroInputManager.shared.rumbleEnabled = rumbleState
                        }
                        .buttonStyle(ArcadeGlassButtonStyle(isSelected: rumbleState, accentFill: FRTheme.green.opacity(0.35)))

                        if inputManager.hasRealGamepad {
                            Button("Thử rung") {
                                inputManager.testRumble()
                            }
                            .buttonStyle(ArcadeGlassButtonStyle())
                        }
                    }

                    HStack(spacing: 14) {
                        Button(config.cheatsEnabled ? "Mã bất tử Super Bomberman: BẬT" : "Mã bất tử Super Bomberman: TẮT") {
                            config.cheatsEnabled.toggle()
                        }
                        .buttonStyle(ArcadeGlassButtonStyle(isSelected: config.cheatsEnabled, accentFill: FRTheme.accent.opacity(0.35)))
                    }

                    Text("Mở menu trong game: bấm cùng lúc Select + Start (hoặc L3 + R3 / nút Home) trên tay cầm, hoặc bấm nút Menu/Back trên Siri Remote.")
                        .font(.system(size: 17))
                        .foregroundColor(FRTheme.textDim)
                }

                // 4. ROM Cache & Safe Mode
                settingsCard(title: "Bộ đệm ROM tạm trên Apple TV", icon: "internaldrive.fill") {
                    Text(cacheSizeText)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(FRTheme.textSecondary)

                    HStack(spacing: 12) {
                        ForEach([2, 4, 6, 10], id: \.self) { gb in
                            Button("Tối đa \(gb) GB") {
                                config.romCacheGB = gb
                                refreshCacheInfo()
                            }
                            .buttonStyle(ArcadeChipButtonStyle(isSelected: config.romCacheGB == gb, activeColor: FRTheme.cyan))
                        }

                        Button("Xoá bộ đệm ROM") {
                            RomCacheManager.shared.clearRoms()
                            RetroImageCache.shared.clearMemory()
                            refreshCacheInfo()
                            appState.showToast("Đã dọn sạch bộ đệm ROM tạm")
                        }
                        .buttonStyle(ArcadeGlassButtonStyle(tint: FRTheme.danger))

                        Button("Tắt Safe Mode") {
                            SafeModeWatchdog.resetAll()
                            appState.showToast("Đã đặt lại cấu hình mặc định cho tất cả core")
                        }
                        .buttonStyle(ArcadeGlassButtonStyle())
                    }
                }

                // 5. Diagnostics
                settingsCard(title: "Chẩn đoán hệ thống & Kết nối", icon: "stethoscope") {
                    if isCheckingDiag {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Đang kiểm tra kết nối tới NAS & core…")
                                .font(.system(size: 19)).foregroundColor(FRTheme.textMuted)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(diagLines, id: \.self) { line in
                                Text(line)
                                    .font(.system(size: 18, design: .monospaced))
                                    .foregroundColor(FRTheme.textSecondary)
                            }
                        }
                    }
                    Button("Kiểm tra lại") {
                        Task { await runDiagnostics() }
                    }
                    .buttonStyle(ArcadeGlassButtonStyle())
                }
            }
            .padding(.horizontal, 48)
            .padding(.top, 34)
            .padding(.bottom, 72)
        }
        .onAppear {
            syncDrafts()
            refreshCacheInfo()
            Task { await runDiagnostics() }
        }
    }

    private func settingsCard<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(FRTheme.accent)
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(FRTheme.textPrimary)
            }
            content()
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(FRTheme.bgElevated)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FRTheme.border, lineWidth: 1))
        )
    }

    private func syncDrafts() {
        lanHostDraft = config.nasHost
        portDraft = String(config.retroPort)
        tailHostDraft = config.nasTailHost
        pkLanDraft = config.pokemonBase
        pkTailDraft = config.pokemonTailBase
    }

    private func saveNetworkFields() {
        if !lanHostDraft.trimmingCharacters(in: .whitespaces).isEmpty {
            config.nasHost = lanHostDraft
        }
        if let p = Int(portDraft.trimmingCharacters(in: .whitespaces)), p > 0 && p < 65536 {
            config.retroPort = p
        }
        config.nasTailHost = tailHostDraft
        if !pkLanDraft.trimmingCharacters(in: .whitespaces).isEmpty {
            config.pokemonBase = pkLanDraft
        }
        config.pokemonTailBase = pkTailDraft
        appState.showToast("Đã lưu địa chỉ máy chủ")
    }

    private func refreshCacheInfo() {
        let used = RomCacheManager.shared.currentSizeBytes()
        let free = RomCacheManager.shared.freeSpaceBytes()
        let usedStr = used > 0 ? RetroFormat.fileSize(used) : "0 MB"
        cacheSizeText = "Đang dùng \(usedStr) / tối đa \(config.romCacheGB) GB · Trống trên Apple TV: \(RetroFormat.fileSize(free))"
    }

    private func runDiagnostics() async {
        isCheckingDiag = true
        let cores = CoreCatalog.installedCoreCount()
        let lanPing = await RetroAPIClient.shared.pingStatus("\(config.lanRetroBase)/api/systems")
        let tailPing: String
        if let tail = config.tailRetroBase {
            tailPing = await RetroAPIClient.shared.pingStatus("\(tail)/api/systems")
        } else {
            tailPing = "Chưa cấu hình"
        }
        let pkPing = await RetroAPIClient.shared.pingStatus("\(config.activePokemonBase)/api/health")
        let atvSlotCode = await RetroAPIClient.shared.headStatus("\(config.activeRetroBase)/api/state/nes/probe/atv-auto")
        let atvSlotLabel = (atvSlotCode == 404 || atvSlotCode == 200) ? "Hỗ trợ sẵn trên NAS (atv-auto / atv1–9)" : "NAS bản cũ (HTTP \(atvSlotCode) · dùng bộ đệm cục bộ)"
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"

        diagLines = [
            "Phiên bản app : Funky Retro tvOS v\(ver) (\(build)) · ID \(config.deviceId)",
            "Core nhúng sẵn: \(cores.installed) / \(cores.total) libretro frameworks (arm64 tvOS)",
            "Đường đang nối: \(config.activeRetroBase) (\(config.routeLabel))",
            "NAS LAN       : \(config.lanRetroBase) → \(lanPing)",
            "NAS Tailscale : \(config.tailRetroBase ?? "—") → \(tailPing)",
            "Save State ATV: \(atvSlotLabel)",
            "Pokémon Anime : \(config.activePokemonBase) → \(pkPing)"
        ]
        isCheckingDiag = false
    }
}
