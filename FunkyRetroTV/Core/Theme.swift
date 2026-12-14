import SwiftUI

enum FRTheme {
    // Low-glare obsidian living-room arcade palette harmonized with Apple TV+ & PlexFlix
    static let bg = Color(hex: 0x090B12)
    static let bgElevated = Color(hex: 0x121622)
    static let bgCard = Color(hex: 0x171C2B)
    static let bgModal = Color(hex: 0x101420)
    static let bgRail = Color(hex: 0x0C0F18)

    static let textPrimary = Color(hex: 0xF3F5FA)
    static let textSecondary = Color(hex: 0xC4CBD9)
    static let textMuted = Color(hex: 0x8B95A8)
    static let textDim = Color(hex: 0x5E677A)

    static let border = Color.white.opacity(0.09)
    static let borderStrong = Color.white.opacity(0.22)

    static let primaryFill = Color(hex: 0xEEF1F6)
    static let primaryInk = Color(hex: 0x090B12)

    // Warm Retro Sunset Coral-Amber + Electric Arcade Cyan + Mint Ready
    static let accent = Color(hex: 0xEE8B54)
    static let accentWarm = Color(hex: 0xF5B567)
    static let cyan = Color(hex: 0x5CC8FF)
    static let violet = Color(hex: 0xA287F4)
    static let green = Color(hex: 0x67CA9C)
    static let amber = Color(hex: 0xE5B25D)
    static let danger = Color(hex: 0xDF6B6B)

    static let brandGradient = LinearGradient(
        colors: [Color(hex: 0xE46358), Color(hex: 0xF08F57), Color(hex: 0xF5BE6B)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let pokemonGradient = LinearGradient(
        colors: [Color(hex: 0xD94B43), Color(hex: 0xEA9347), Color(hex: 0x4E8CD8)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardFallback = LinearGradient(
        colors: [Color(hex: 0x1C2233), Color(hex: 0x111521)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Focus-Aware Apple TV Button Styles

struct ArcadePrimaryButtonStyle: ButtonStyle {
    var fill: Color = FRTheme.primaryFill
    var textColor: Color = FRTheme.primaryInk
    var cornerRadius: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        ArcadePrimaryButtonBody(configuration: configuration, fill: fill, textColor: textColor, cornerRadius: cornerRadius)
    }
}

private struct ArcadePrimaryButtonBody: View {
    @Environment(\.isFocused) private var isFocused
    let configuration: ButtonStyle.Configuration
    let fill: Color
    let textColor: Color
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(.system(size: 24, weight: .bold))
            .foregroundColor(isFocused ? FRTheme.primaryInk : textColor)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .background(shape.fill(isFocused ? Color.white : fill.opacity(0.94)))
            .overlay(shape.strokeBorder(isFocused ? Color.white : Color.white.opacity(0.18), lineWidth: isFocused ? 2.5 : 1))
            .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.05 : 1.0))
            .contentShape(shape)
            .shadow(color: Color.black.opacity(isFocused ? 0.55 : 0.35), radius: isFocused ? 18 : 8, y: isFocused ? 8 : 4)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isFocused)
    }
}

struct ArcadeGlassButtonStyle: ButtonStyle {
    var tint: Color = FRTheme.textPrimary
    var isSelected: Bool = false
    var accentFill: Color? = nil
    var cornerRadius: CGFloat = 14
    var horizontalPadding: CGFloat = 24
    var verticalPadding: CGFloat = 15

    func makeBody(configuration: Configuration) -> some View {
        ArcadeGlassButtonBody(
            configuration: configuration,
            tint: tint,
            isSelected: isSelected,
            accentFill: accentFill,
            cornerRadius: cornerRadius,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding
        )
    }
}

private struct ArcadeGlassButtonBody: View {
    @Environment(\.isFocused) private var isFocused
    let configuration: ButtonStyle.Configuration
    let tint: Color
    let isSelected: Bool
    let accentFill: Color?
    let cornerRadius: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fg: Color = isFocused ? FRTheme.primaryInk : (isSelected ? .white : tint)
        let bg: AnyShapeStyle = isFocused
            ? AnyShapeStyle(Color.white)
            : (isSelected && accentFill != nil ? AnyShapeStyle(accentFill!) : AnyShapeStyle(.ultraThinMaterial))
        let overlayShade: Color = isFocused ? .clear : Color.black.opacity(isSelected ? 0.14 : 0.38)

        configuration.label
            .font(.system(size: 23, weight: .semibold))
            .foregroundColor(fg)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(ZStack { shape.fill(bg); shape.fill(overlayShade) })
            .overlay(shape.strokeBorder(isFocused ? Color.white : Color.white.opacity(isSelected ? 0.38 : 0.14), lineWidth: isFocused ? 2.5 : 1))
            .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.05 : 1.0))
            .contentShape(shape)
            .shadow(color: Color.black.opacity(isFocused ? 0.5 : 0.28), radius: isFocused ? 16 : 8, y: isFocused ? 7 : 3)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isFocused)
    }
}

struct ArcadeChipButtonStyle: ButtonStyle {
    var isSelected: Bool = false
    var activeColor: Color = FRTheme.accent

    func makeBody(configuration: Configuration) -> some View {
        ArcadeChipButtonBody(configuration: configuration, isSelected: isSelected, activeColor: activeColor)
    }
}

private struct ArcadeChipButtonBody: View {
    @Environment(\.isFocused) private var isFocused
    let configuration: ButtonStyle.Configuration
    let isSelected: Bool
    let activeColor: Color

    var body: some View {
        let shape = Capsule(style: .continuous)
        configuration.label
            .font(.system(size: 20, weight: isSelected || isFocused ? .bold : .semibold))
            .foregroundColor(isFocused ? FRTheme.primaryInk : (isSelected ? .white : FRTheme.textSecondary))
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(shape.fill(isFocused ? Color.white : (isSelected ? activeColor.opacity(0.28) : Color.white.opacity(0.07))))
            .overlay(shape.strokeBorder(isFocused ? Color.white : (isSelected ? activeColor.opacity(0.6) : Color.white.opacity(0.14)), lineWidth: isFocused ? 2.5 : 1))
            .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.06 : 1.0))
            .contentShape(shape)
            .animation(.spring(response: 0.2, dampingFraction: 0.8), value: isFocused)
    }
}

struct ArcadeCardButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 16
    var focusScale: CGFloat = 1.06

    func makeBody(configuration: Configuration) -> some View {
        ArcadeCardButtonBody(configuration: configuration, cornerRadius: cornerRadius, focusScale: focusScale)
    }
}

private struct ArcadeCardButtonBody: View {
    @Environment(\.isFocused) private var isFocused
    let configuration: ButtonStyle.Configuration
    let cornerRadius: CGFloat
    let focusScale: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .overlay(shape.strokeBorder(isFocused ? Color.white.opacity(0.95) : Color.white.opacity(0.08), lineWidth: isFocused ? 3.5 : 1))
            .scaleEffect(configuration.isPressed ? 0.97 : (isFocused ? focusScale : 1.0))
            .contentShape(shape)
            .shadow(color: Color.black.opacity(isFocused ? 0.72 : 0.35), radius: isFocused ? 26 : 10, y: isFocused ? 12 : 4)
            .zIndex(isFocused ? 12 : 0)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isFocused)
    }
}
