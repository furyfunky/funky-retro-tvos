import SwiftUI

struct SideRailView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var inputManager: RetroInputManager
    @FocusState private var focusedTab: SidebarTab?
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Brand mark
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(FRTheme.brandGradient)
                        .frame(width: 52, height: 52)
                    Image(systemName: "arcade.stick.console.fill")
                        .font(.system(size: 25, weight: .bold))
                        .foregroundColor(FRTheme.primaryInk)
                }
                if isExpanded {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Funky Retro")
                            .font(.system(size: 25, weight: .heavy))
                            .foregroundColor(FRTheme.textPrimary)
                        Text("Apple TV 4K")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(FRTheme.accent)
                    }
                    .transition(.opacity.combined(with: .move(edge: .leading)))
                }
            }
            .padding(.horizontal, isExpanded ? 16 : 14)
            .padding(.top, 26)
            .padding(.bottom, 18)

            // Navigation items
            VStack(alignment: .leading, spacing: 10) {
                ForEach(SidebarTab.allCases) { tab in
                    RailTabButton(
                        tab: tab,
                        isSelected: appState.selectedTab == tab,
                        isExpanded: isExpanded
                    ) {
                        appState.selectedSystem = nil
                        appState.selectedTab = tab
                    }
                    .focused($focusedTab, equals: tab)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // Live status footer (NAS + Gamepads)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(appState.connectionError == nil ? FRTheme.green : FRTheme.danger)
                        .frame(width: 10, height: 10)
                    if isExpanded {
                        Text(appState.routeBadge)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(FRTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 10) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(inputManager.hasRealGamepad ? FRTheme.cyan : FRTheme.textDim)
                    if isExpanded {
                        Text(inputManager.hasRealGamepad ? "\(inputManager.connectedPads.count) tay cầm" : "Siri Remote")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(inputManager.hasRealGamepad ? FRTheme.cyan : FRTheme.textMuted)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, isExpanded ? 20 : 24)
            .padding(.bottom, 30)
        }
        .frame(width: isExpanded ? 286 : 92)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                FRTheme.bgRail.opacity(0.84)
            }
        )
        .overlay(alignment: .trailing) {
            Rectangle().fill(FRTheme.border).frame(width: 1)
        }
        .onChange(of: focusedTab) { _, newVal in
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                isExpanded = (newVal != nil)
            }
        }
    }
}

private struct RailTabButton: View {
    @Environment(\.isFocused) private var isFocused
    let tab: SidebarTab
    let isSelected: Bool
    let isExpanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: tab.icon)
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 32)
                if isExpanded {
                    Text(tab.title)
                        .font(.system(size: 22, weight: isSelected || isFocused ? .bold : .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .foregroundColor(
                isFocused ? FRTheme.primaryInk : (isSelected ? FRTheme.textPrimary : FRTheme.textMuted)
            )
            .padding(.horizontal, isExpanded ? 18 : 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: isExpanded ? .leading : .center)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        isFocused
                            ? Color.white
                            : (isSelected ? Color.white.opacity(0.13) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.white : (isSelected ? Color.white.opacity(0.22) : Color.clear),
                        lineWidth: isFocused ? 2 : 1
                    )
            )
            .scaleEffect(isFocused ? 1.03 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isFocused)
        }
        .buttonStyle(.plain)
    }
}
