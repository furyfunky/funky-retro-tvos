import SwiftUI

// MARK: - Box Art Game Card

struct RetroGameCard: View {
    let title: String
    let subtitle: String?
    let imageURL: URL?
    let badgeText: String?
    let badgeColor: Color
    var width: CGFloat = 250
    var imageHeight: CGFloat = 186
    var sysAccent: Color = FRTheme.accent
    let action: () -> Void

    init(
        title: String,
        subtitle: String?,
        imageURL: URL?,
        badgeText: String? = nil,
        badgeColor: Color = FRTheme.accent,
        width: CGFloat = 250,
        imageHeight: CGFloat = 186,
        sysAccent: Color = FRTheme.accent,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.imageURL = imageURL
        self.badgeText = badgeText
        self.badgeColor = badgeColor
        self.width = width
        self.imageHeight = imageHeight
        self.sysAccent = sysAccent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    FRTheme.cardFallback
                    RetroAsyncImage(url: imageURL, contentMode: .fit) {
                        VStack(spacing: 10) {
                            Image(systemName: "gamecontroller.fill")
                                .font(.system(size: 38, weight: .semibold))
                                .foregroundColor(sysAccent.opacity(0.65))
                            Text(title)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(FRTheme.textMuted)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .padding(.horizontal, 14)
                        }
                    }
                    .padding(10)

                    if let badge = badgeText, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(FRTheme.primaryInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule(style: .continuous).fill(badgeColor))
                            .padding(10)
                    }
                }
                .frame(width: width, height: imageHeight)
                .clipped()

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(FRTheme.textPrimary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(FRTheme.textMuted)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(width: width, alignment: .leading)
                .background(FRTheme.bgCard)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(ArcadeCardButtonStyle(cornerRadius: 16))
    }
}

// MARK: - Console / System Shelf Card

struct RetroSystemCard: View {
    let system: RetroSystem
    var width: CGFloat = 310
    var height: CGFloat = 190
    let action: () -> Void

    private var accent: Color { Color(hex: CoreCatalog.accentHex(for: system.id)) }
    private var needsPad: Bool { CoreCatalog.needsGamepad(system.id) }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [accent.opacity(0.24), FRTheme.bgCard, FRTheme.bgElevated],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top) {
                        RetroAsyncImage(url: RetroAPIClient.shared.iconURL(sys: system.id), contentMode: .fit) {
                            Text(system.short)
                                .font(.system(size: 26, weight: .heavy))
                                .foregroundColor(accent)
                        }
                        .frame(width: 72, height: 58, alignment: .leading)

                        Spacer()

                        if needsPad {
                            Label("Tay cầm", systemImage: "gamecontroller.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(FRTheme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                        } else {
                            Label("Remote", systemImage: "appletvremote.gen4.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(FRTheme.green)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(FRTheme.green.opacity(0.16)))
                        }
                    }

                    Spacer(minLength: 0)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(system.name)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(FRTheme.textPrimary)
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            Text("\(system.count) game")
                                .foregroundColor(accent)
                                .fontWeight(.bold)
                            Text("·")
                                .foregroundColor(FRTheme.textDim)
                            Text(system.makerLabel)
                                .foregroundColor(FRTheme.textMuted)
                            if let y = system.year, y > 0 {
                                Text("· \(String(y))")
                                    .foregroundColor(FRTheme.textDim)
                            }
                        }
                        .font(.system(size: 16))
                        .lineLimit(1)
                    }
                }
                .padding(20)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(ArcadeCardButtonStyle(cornerRadius: 18))
    }
}

// MARK: - Pokémon Anime Version Featured Card

struct PokemonAnimeCard: View {
    let config: PokemonConfig
    var wide: Bool = false
    let action: () -> Void

    var body: some View {
        let title = config.gameName ?? "Pokémon Anime Version"
        let savedStr = RetroFormat.relativeTime(config.save?.updatedAt)

        Button(action: action) {
            ZStack(alignment: .leading) {
                FRTheme.pokemonGradient.opacity(0.28)
                FRTheme.bgCard.opacity(0.75)

                HStack(spacing: 18) {
                    RetroAsyncImage(url: RetroAPIClient.shared.thumbURL(sys: "gba", key: "pokemonfireredversion"), contentMode: .fit) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 40, weight: .bold))
                            .foregroundColor(FRTheme.accentWarm)
                    }
                    .frame(width: wide ? 140 : 104, height: wide ? 140 : 104)
                    .background(Color.black.opacity(0.28))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("★ BẢN VIỆT HOÁ")
                                .font(.system(size: 13, weight: .heavy))
                                .foregroundColor(FRTheme.primaryInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(FRTheme.accentWarm))
                            Text("SAVE CHUNG")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(FRTheme.green)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(FRTheme.green.opacity(0.18)))
                        }
                        Text(title)
                            .font(.system(size: wide ? 26 : 21, weight: .heavy))
                            .foregroundColor(FRTheme.textPrimary)
                            .lineLimit(2)
                        Text(savedStr.isEmpty ? "GBA · Đồng bộ trực tiếp với MiniPC & Web" : "GBA · Save chung lưu \(savedStr)")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(FRTheme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(18)
            }
            .frame(width: wide ? 680 : 420, height: wide ? 180 : 254)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(ArcadeCardButtonStyle(cornerRadius: 18))
    }
}
