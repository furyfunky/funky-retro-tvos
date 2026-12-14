import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var inputManager: RetroInputManager

    @State private var pokemonChoiceSheet = false
    @State private var pokemonAutoUpdatedAt: String?
    @State private var pokemonOlderWarning = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 36) {
                headerSection

                if let err = appState.connectionError {
                    errorBanner(err)
                }

                if !appState.recent.isEmpty {
                    recentRow
                }

                if appState.pokemonConfig != nil || !appState.favorites.isEmpty {
                    favoritesRow
                }

                if !appState.systems.isEmpty {
                    systemsRow
                } else if appState.isLoadingHome {
                    HStack(spacing: 16) {
                        ProgressView()
                        Text("Đang tải kho Retro Arcade từ NAS…")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundColor(FRTheme.textMuted)
                    }
                    .padding(.vertical, 40)
                }
            }
            .padding(.horizontal, 48)
            .padding(.top, 34)
            .padding(.bottom, 72)
        }
        .confirmationDialog(
            appState.pokemonConfig?.gameName ?? "Pokémon Anime Version",
            isPresented: $pokemonChoiceSheet,
            titleVisibility: .visible
        ) {
            Button("▶ Chơi từ save trong game (Save chung)") {
                appState.openPokemonAnime(resumeSlot: nil)
            }
            if let at = pokemonAutoUpdatedAt {
                Button("⟳ Tiếp tục bản tự lưu Apple TV (\(RetroFormat.relativeTime(at)))\(pokemonOlderWarning ? " · cũ hơn save chung" : "")") {
                    appState.openPokemonAnime(resumeSlot: SaveSlots.appleTV.auto)
                }
            }
            Button("Đóng", role: .cancel) {}
        } message: {
            if pokemonOlderWarning {
                Text("Lưu ý: Bản tự lưu trên Apple TV cũ hơn save chung gần nhất. Nếu tải lại rồi bấm Lưu trong game, tiến trình chung sẽ quay về mốc cũ.")
            } else {
                Text("Chọn cách vào game Pokémon Anime Version.")
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text("Funky Retro")
                        .font(.system(size: 46, weight: .heavy))
                        .foregroundColor(FRTheme.textPrimary)
                    if appState.totalGamesCount > 0 {
                        Text("\(appState.totalGamesCount.formatted()) game")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(FRTheme.accent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(FRTheme.accent.opacity(0.16)))
                    }
                }
                Text("Kho Retro Arcade của cả nhà · Lưu tiến trình trực tiếp trên NAS")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundColor(FRTheme.textMuted)
            }

            Spacer()

            HStack(spacing: 14) {
                Button {
                    Task { await appState.loadAll() }
                } label: {
                    Label("Tải lại", systemImage: "arrow.clockwise")
                }
                .buttonStyle(ArcadeGlassButtonStyle(horizontalPadding: 22, verticalPadding: 13))

                Button {
                    appState.selectedTab = .search
                } label: {
                    Label("Tìm nhanh", systemImage: "magnifyingglass")
                }
                .buttonStyle(ArcadeGlassButtonStyle(horizontalPadding: 22, verticalPadding: 13))
            }
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Không kết nối được NAS Retro Arcade", systemImage: "wifi.exclamationmark")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(FRTheme.danger)
            Text("\(message)\n\nKiểm tra NAS (\(ServerConfig.shared.lanRetroBase)) đang bật và Apple TV đang nối cùng mạng LAN nhà. Có thể đổi IP trong Cài đặt.")
                .font(.system(size: 19))
                .foregroundColor(FRTheme.textSecondary)
            HStack(spacing: 16) {
                Button("Thử kết nối lại") {
                    Task { await appState.loadAll() }
                }
                .buttonStyle(ArcadePrimaryButtonStyle())

                Button("Mở Cài đặt") {
                    appState.selectedTab = .settings
                }
                .buttonStyle(ArcadeGlassButtonStyle())
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(FRTheme.bgElevated)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FRTheme.danger.opacity(0.45), lineWidth: 1.5))
        )
    }

    // MARK: - Rows

    private var recentRow: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("Tiếp tục chơi", icon: "clock.arrow.circlepath", accent: FRTheme.cyan)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 24) {
                    ForEach(appState.recent) { item in
                        let short = appState.systemShort(for: item.sys)
                        let when = RetroFormat.relativeTime(item.lastPlayed)
                        let thumbURL = item.thumb.flatMap { RetroAPIClient.shared.resolveURL($0) }
                        let hasAtvAuto = item.atvAutoAt != nil
                        RetroGameCard(
                            title: item.title,
                            subtitle: "\(short) · \(when)",
                            imageURL: thumbURL,
                            badgeText: hasAtvAuto ? "⟳ Tiếp" : short,
                            badgeColor: hasAtvAuto ? FRTheme.green : Color(hex: CoreCatalog.accentHex(for: item.sys)),
                            width: 264,
                            imageHeight: 192,
                            sysAccent: Color(hex: CoreCatalog.accentHex(for: item.sys))
                        ) {
                            if let parsed = item.parsedLaunchParams {
                                appState.openGameDetail(
                                    sys: parsed.sys,
                                    idParam: parsed.idParam,
                                    title: item.title,
                                    thumb: item.thumb
                                )
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 6)
            }
        }
    }

    private var favoritesRow: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("Yêu thích & Pokémon Anime", icon: "star.fill", accent: FRTheme.accentWarm)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 24) {
                    if let pk = appState.pokemonConfig {
                        PokemonAnimeCard(config: pk, wide: false) {
                            checkAndOpenPokemon()
                        }
                    }

                    ForEach(appState.favorites) { fav in
                        let sys = fav.sys
                        let game = fav.g
                        let thumbURL = game.hasThumb ? RetroAPIClient.shared.thumbURL(sys: sys, key: game.key) : nil
                        RetroGameCard(
                            title: game.title,
                            subtitle: appState.systemShort(for: sys),
                            imageURL: thumbURL,
                            badgeText: "★",
                            badgeColor: FRTheme.accentWarm,
                            width: 246,
                            imageHeight: 184,
                            sysAccent: Color(hex: CoreCatalog.accentHex(for: sys))
                        ) {
                            let thumbRel = game.hasThumb ? "thumb/\(sys)/\(URLQueryEncoder.encode(game.key))" : nil
                            appState.openGameDetail(sys: sys, idParam: game.idParam, title: game.title, thumb: thumbRel, game: game)
                        }
                    }
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 6)
            }
        }
    }

    private var systemsRow: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                sectionTitle("Hệ máy Retro Arcade", icon: "gamecontroller.fill", accent: FRTheme.accent)
                Spacer()
                Button("Xem tất cả (\(appState.systems.count))") {
                    appState.selectedTab = .systems
                }
                .buttonStyle(ArcadeChipButtonStyle(isSelected: false))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 22) {
                    ForEach(appState.systems) { sys in
                        RetroSystemCard(system: sys) {
                            appState.selectedSystem = sys
                            appState.selectedTab = .systems
                        }
                    }
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 6)
            }
        }
    }

    private func sectionTitle(_ title: String, icon: String, accent: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(accent)
            Text(title)
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(FRTheme.textPrimary)
        }
    }

    private func checkAndOpenPokemon() {
        Task {
            let summary = try? await RetroAPIClient.shared.fetchSaves(sys: "gba", saveId: PokemonSaveSync.stateId)
            let auto = summary?.states[SaveSlots.appleTV.auto]
            if let at = auto?.updatedAt {
                pokemonAutoUpdatedAt = at
                if let sharedAt = appState.pokemonConfig?.save?.updatedAt,
                   let stDate = RetroFormat.parseISO(at),
                   let shDate = RetroFormat.parseISO(sharedAt) {
                    pokemonOlderWarning = stDate < shDate
                } else {
                    pokemonOlderWarning = false
                }
                pokemonChoiceSheet = true
            } else {
                appState.openPokemonAnime(resumeSlot: nil)
            }
        }
    }
}
