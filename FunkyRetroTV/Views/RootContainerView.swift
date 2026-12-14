import SwiftUI

struct RootContainerView: View {
    @EnvironmentObject private var appState: AppState
    @State private var isRailExpanded = false

    var body: some View {
        ZStack {
            FRTheme.bg.ignoresSafeArea()

            HStack(spacing: 0) {
                SideRailView(isExpanded: $isRailExpanded)

                ZStack {
                    switch appState.selectedTab {
                    case .home:
                        HomeView()
                    case .systems:
                        SystemsView()
                    case .search:
                        SearchView()
                    case .favorites:
                        FavoritesView()
                    case .settings:
                        SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .blur(radius: appState.detailPresentation != nil ? 12 : 0)

            // Game Detail Sheet Overlay
            if let detail = appState.detailPresentation {
                GameDetailView(presentation: detail) {
                    appState.detailPresentation = nil
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(50)
            }

            // Floating Toast Pill
            if let toast = appState.toastMessage {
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
                                Capsule(style: .continuous)
                                    .fill(.ultraThinMaterial)
                                    .overlay(Capsule(style: .continuous).fill(FRTheme.bgModal.opacity(0.85)))
                                    .overlay(Capsule(style: .continuous).strokeBorder(FRTheme.borderStrong, lineWidth: 1))
                            )
                            .shadow(color: .black.opacity(0.55), radius: 20, y: 8)
                    }
                    .padding(.trailing, 48)
                    .padding(.bottom, 36)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .zIndex(100)
            }
        }
        .animation(.easeOut(duration: 0.2), value: appState.detailPresentation != nil)
        .animation(.easeOut(duration: 0.2), value: appState.toastMessage)
        .fullScreenCover(item: $appState.activeLaunch) { request in
            EmulatorScreenView(request: request) {
                appState.finishGameSession()
            }
        }
        .alert(
            "Trình giả lập vừa gặp lỗi ở phiên trước",
            isPresented: Binding(
                get: { appState.crashAlertMessage != nil },
                set: { if !$0 { appState.crashAlertMessage = nil } }
            )
        ) {
            Button("Đã hiểu", role: .cancel) { appState.crashAlertMessage = nil }
        } message: {
            Text(appState.crashAlertMessage ?? "")
        }
    }
}
