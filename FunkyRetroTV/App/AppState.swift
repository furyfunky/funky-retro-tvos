import Combine
import Foundation
import SwiftUI
import TVServices

enum SidebarTab: String, CaseIterable, Identifiable {
    case home
    case systems
    case search
    case favorites
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Trang chủ"
        case .systems: return "Hệ máy"
        case .search: return "Tìm game"
        case .favorites: return "Yêu thích"
        case .settings: return "Cài đặt"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .systems: return "gamecontroller.fill"
        case .search: return "magnifyingglass"
        case .favorites: return "star.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct SelectedGamePresentation: Identifiable, Hashable {
    let id = UUID()
    let sys: String
    let idParam: String
    let title: String
    let thumb: String?
    let game: RetroGame?
}

/// Global observable application state coordinating NAS library data, navigation,
/// active game launch, Top Shelf deep links, and crash recovery alerts.
@MainActor
final class AppState: ObservableObject {
    @Published var selectedTab: SidebarTab = .home
    @Published var selectedSystem: RetroSystem?

    @Published var systems: [RetroSystem] = []
    @Published var recent: [RetroRecent] = []
    @Published var favorites: [RetroFavoriteEntry] = []
    @Published var pokemonConfig: PokemonConfig?

    @Published var isLoadingHome = false
    @Published var connectionError: String?
    @Published var routeBadge: String = "Đang kết nối NAS…"
    @Published var totalGamesCount: Int = 0

    @Published var detailPresentation: SelectedGamePresentation?
    @Published var activeLaunch: GameLaunchRequest?
    @Published var crashAlertMessage: String?
    @Published var toastMessage: String?

    private var toastTask: Task<Void, Never>?
    private var systemNames: [String: String] = [:]
    private var systemShorts: [String: String] = [:]

    func systemName(for id: String) -> String {
        systemNames[id] ?? id.uppercased()
    }

    func systemShort(for id: String) -> String {
        systemShorts[id] ?? id.uppercased()
    }

    func showToast(_ message: String, seconds: Double = 2.6) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    func checkPreviousCrash() {
        guard let report = SafeModeWatchdog.consumePreviousCrash() else { return }
        if !report.alreadySafe {
            crashAlertMessage = "Trình giả lập \(report.coreName) đã thoát đột ngột ở lần chơi trước. Lần tới app sẽ tự bật chế độ an toàn cho core này (save trên NAS vẫn nguyên vẹn). Bạn có thể đặt lại trong Cài đặt."
        } else {
            crashAlertMessage = "Trình giả lập \(report.coreName) vẫn gặp lỗi ở chế độ an toàn. Có thể game này chưa tương thích trên tvOS không JIT. Save trên NAS vẫn còn nguyên."
        }
    }

    /// Keys of the "web" shelf games playable here (native core in the bundle).
    private var familyGameKeys: Set<String> = []

    func loadAll() async {
        isLoadingHome = true
        connectionError = nil
        routeBadge = "Đang kết nối NAS…"

        _ = await RetroAPIClient.shared.updateRoute()

        do {
            let rawSystems = try await RetroAPIClient.shared.fetchSystems()
            for s in rawSystems {
                systemNames[s.id] = s.name
                systemShorts[s.id] = s.short
            }
            // The "web" shelf holds browser games too; here it counts only the ones with a native core.
            if CoreCatalog.isPlayable(sys: "web") {
                let family = (try? await RetroAPIClient.shared.fetchGames(sys: "web")) ?? []
                familyGameKeys = Set(family.map(\.key))
            }
            let playable = rawSystems.compactMap { s -> RetroSystem? in
                guard s.unsupported == nil, s.count > 0, CoreCatalog.isPlayable(sys: s.id) else { return nil }
                guard s.isWeb else { return s }
                guard !familyGameKeys.isEmpty else { return nil }
                return RetroSystem(id: s.id, name: s.name, short: s.short, maker: s.maker, year: s.year,
                                   count: familyGameKeys.count, unsupported: nil, arcade: s.arcade, web: s.web, core: s.core)
            }
            self.systems = playable
            self.totalGamesCount = playable.reduce(0) { $0 + $1.count }
            self.routeBadge = "NAS \(ServerConfig.shared.routeLabel)"
            self.connectionError = nil
        } catch {
            self.connectionError = error.localizedDescription
            self.routeBadge = "Mất kết nối NAS"
        }

        await refreshDynamicLists()
        isLoadingHome = false
    }

    func refreshDynamicLists() async {
        async let recentTask = try? RetroAPIClient.shared.fetchRecent(limit: 30)
        async let favTask = try? RetroAPIClient.shared.fetchFavorites()
        async let pkTask = RetroAPIClient.shared.fetchPokemonConfig()

        let (rec, favs, pk) = await (recentTask, favTask, pkTask)
        if let rec {
            self.recent = rec.filter { CoreCatalog.isPlayable(sys: $0.sys) && ($0.sys != "web" || familyGameKeys.contains($0.id)) }
        }
        if let favs {
            self.favorites = favs.filter { CoreCatalog.isPlayable(sys: $0.sys) && ($0.sys != "web" || familyGameKeys.contains($0.g.key)) }
        }
        self.pokemonConfig = pk

        // Notify tvOS HeadBoard so Top Shelf refreshes after playing
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    func openGameDetail(sys: String, idParam: String, title: String, thumb: String?, game: RetroGame? = nil) {
        detailPresentation = SelectedGamePresentation(sys: sys, idParam: idParam, title: title, thumb: thumb, game: game)
    }

    func openPokemonAnime(resumeSlot: String? = nil) {
        let title = pokemonConfig?.gameName ?? "Pokémon Anime Version"
        activeLaunch = GameLaunchRequest(
            sys: "gba",
            idParam: "pokemon-anime",
            title: title,
            thumb: "thumb/gba/pokemonfireredversion",
            resumeSlot: resumeSlot,
            isPokemonAnime: true
        )
    }

    func launchGame(_ request: GameLaunchRequest) {
        detailPresentation = nil
        activeLaunch = request
    }

    func finishGameSession() {
        activeLaunch = nil
        Task {
            await refreshDynamicLists()
        }
    }

    func toggleFavorite(game: RetroGame, sys: String) {
        Task {
            do {
                let added = try await RetroAPIClient.shared.toggleFavorite(game: game, sys: sys)
                showToast(added ? "★ Đã thêm \(game.title) vào Yêu thích" : "Đã bỏ \(game.title) khỏi Yêu thích")
                await refreshDynamicLists()
            } catch {
                showToast("Không lưu được Yêu thích: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Top Shelf Deep Link Handling (`funkyretro://game?...` / `funkyretro://play?...`)

    func handleDeepLink(_ url: URL) {
        guard url.scheme == "funkyretro",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return
        }
        let items = comps.queryItems ?? []
        let q: (String) -> String? = { name in items.first(where: { $0.name == name })?.value }

        if url.host == "pokemon" {
            openPokemonAnime()
            return
        }

        guard let sys = q("sys"), CoreCatalog.isPlayable(sys: sys) else { return }
        let title = q("title") ?? sys.uppercased()
        let thumb = q("thumb")
        let idParam: String
        if let g = q("g"), !g.isEmpty {
            idParam = "g=\(URLQueryEncoder.encode(g))"
        } else if let f = q("f"), !f.isEmpty {
            idParam = "f=\(URLQueryEncoder.encode(f))"
        } else {
            return
        }

        if url.host == "play" {
            let resume = q("resume")
            launchGame(GameLaunchRequest(sys: sys, idParam: idParam, title: title, thumb: thumb, resumeSlot: resume, isPokemonAnime: false))
        } else {
            openGameDetail(sys: sys, idParam: idParam, title: title, thumb: thumb)
        }
    }
}
