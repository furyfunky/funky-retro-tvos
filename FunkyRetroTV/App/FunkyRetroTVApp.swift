import SwiftUI

@main
struct FunkyRetroTVApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var config = ServerConfig.shared
    @StateObject private var inputManager = RetroInputManager.shared

    var body: some Scene {
        WindowGroup {
            RootContainerView()
                .environmentObject(appState)
                .environmentObject(config)
                .environmentObject(inputManager)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    appState.handleDeepLink(url)
                }
                .task {
                    appState.checkPreviousCrash()
                    await appState.loadAll()
                }
        }
    }
}
