import SwiftUI

struct FavoritesView: View {
    @EnvironmentObject private var appState: AppState

    private let gridColumns = [
        GridItem(.adaptive(minimum: 250, maximum: 290), spacing: 24)
    ]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Game Yêu Thích")
                        .font(.system(size: 42, weight: .heavy))
                        .foregroundColor(FRTheme.textPrimary)
                    Text("Danh sách dùng chung trực tiếp giữa Apple TV, trình duyệt Web, điện thoại & Android TV")
                        .font(.system(size: 20))
                        .foregroundColor(FRTheme.textMuted)
                }

                if let pk = appState.pokemonConfig {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Ghim đầu · Máy chủ riêng (Save chung cả nhà)", systemImage: "sparkles")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(FRTheme.accentWarm)
                        PokemonAnimeCard(config: pk, wide: true) {
                            appState.openPokemonAnime(resumeSlot: nil)
                        }
                    }
                }

                if appState.favorites.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "star.slash")
                            .font(.system(size: 48))
                            .foregroundColor(FRTheme.textDim)
                        Text("Chưa có game retro nào trong Yêu thích")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundColor(FRTheme.textMuted)
                        Text("Mở bất kỳ game nào và bấm ★ Yêu thích để lưu lên NAS.")
                            .font(.system(size: 19))
                            .foregroundColor(FRTheme.textDim)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 26) {
                        ForEach(appState.favorites) { fav in
                            let sys = fav.sys
                            let g = fav.g
                            let short = appState.systemShort(for: sys)
                            let thumbURL = g.hasThumb ? RetroAPIClient.shared.thumbURL(sys: sys, key: g.key) : nil

                            RetroGameCard(
                                title: g.title,
                                subtitle: [short, g.year, g.region].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                                imageURL: thumbURL,
                                badgeText: short,
                                badgeColor: Color(hex: CoreCatalog.accentHex(for: sys)),
                                width: 258,
                                imageHeight: 192,
                                sysAccent: Color(hex: CoreCatalog.accentHex(for: sys))
                            ) {
                                let thumbRel = g.hasThumb ? "thumb/\(sys)/\(URLQueryEncoder.encode(g.key))" : nil
                                appState.openGameDetail(sys: sys, idParam: g.idParam, title: g.title, thumb: thumbRel, game: g)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 48)
            .padding(.top, 34)
            .padding(.bottom, 72)
        }
    }
}
