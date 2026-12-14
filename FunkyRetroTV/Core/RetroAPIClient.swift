import Foundation

enum RetroAPIError: LocalizedError {
    case invalidURL(String)
    case httpStatus(Int, String)
    case emptyBody

    var errorDescription: String? {
        switch self {
        case .invalidURL(let s): return "URL không hợp lệ: \(s)"
        case .httpStatus(let code, let msg): return "Lỗi máy chủ HTTP \(code)\(msg.isEmpty ? "" : ": \(msg)")"
        case .emptyBody: return "Máy chủ không trả về dữ liệu."
        }
    }
}

/// Async/await HTTP client talking directly to `retro-hub/server.js` on NAS and Pokémon Anime server.
final class RetroAPIClient {
    static let shared = RetroAPIClient()

    private let session: URLSession
    private let probeSession: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 300
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)

        let pcfg = URLSessionConfiguration.ephemeral
        pcfg.timeoutIntervalForRequest = 2.8
        pcfg.timeoutIntervalForResource = 3.5
        pcfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.probeSession = URLSession(configuration: pcfg)
    }

    private var config: ServerConfig { ServerConfig.shared }
    var baseURL: String { config.activeRetroBase }

    // MARK: - Route Auto-Selection (LAN first, then Tailscale)

    @discardableResult
    func updateRoute() async -> String {
        let chosen: String
        switch config.routeMode {
        case .lan:
            chosen = "lan"
        case .tailscale:
            chosen = "tail"
        case .auto:
            if await probeJSON("\(config.lanRetroBase)/api/systems") {
                chosen = "lan"
            } else if let tail = config.tailRetroBase, await probeJSON("\(tail)/api/systems") {
                chosen = "tail"
            } else {
                chosen = "lan"
            }
        }
        await MainActor.run {
            if config.activeRoute != chosen {
                config.activeRoute = chosen
            }
        }
        return chosen
    }

    func probeJSON(_ urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        do {
            let (data, resp) = try await probeSession.data(from: url)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let first = data.first, (first == 0x7B || first == 0x5B) else {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    func pingStatus(_ urlString: String) async -> String {
        guard let url = URL(string: urlString) else { return "URL không hợp lệ" }
        let start = Date()
        do {
            let (_, resp) = try await probeSession.data(from: url)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if let http = resp as? HTTPURLResponse {
                if (200...299).contains(http.statusCode) {
                    return "OK (\(ms) ms)"
                }
                return "HTTP \(http.statusCode)"
            }
            return "OK (\(ms) ms)"
        } catch {
            return "Không kết nối được"
        }
    }

    // MARK: - URL Builders

    func resolveURL(_ rel: String) -> URL? {
        if rel.hasPrefix("http://") || rel.hasPrefix("https://") {
            return URL(string: rel)
        }
        let trimmed = rel.hasPrefix("/") ? String(rel.dropFirst()) : rel
        return URL(string: "\(baseURL)/\(trimmed)")
    }

    func thumbURL(sys: String, key: String) -> URL? {
        URL(string: "\(baseURL)/thumb/\(sys)/\(URLQueryEncoder.encode(key))")
    }

    func iconURL(sys: String) -> URL? {
        URL(string: "\(baseURL)/icons/\(sys).png")
    }

    func stateShotURL(sys: String, saveId: String, slot: String, updatedAt: String?) -> URL? {
        let t = URLQueryEncoder.encode(updatedAt ?? "")
        return URL(string: "\(baseURL)/api/state/\(sys)/\(URLQueryEncoder.encode(saveId))/\(slot)/shot?t=\(t)")
    }

    // MARK: - Library API

    func fetchSystems() async throws -> [RetroSystem] {
        let resp: RetroSystemsResponse = try await getJSON("\(baseURL)/api/systems")
        return resp.systems
    }

    func fetchGames(sys: String) async throws -> [RetroGame] {
        let resp: RetroGamesResponse = try await getJSON("\(baseURL)/api/games/\(sys)")
        return resp.games.filter { !$0.isHidden }
    }

    func search(query: String) async throws -> [RetroGame] {
        let q = URLQueryEncoder.encode(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let resp: RetroSearchResponse = try await getJSON("\(baseURL)/api/search?q=\(q)")
        return resp.results
    }

    func fetchRecent(limit: Int = 30) async throws -> [RetroRecent] {
        let resp: RetroRecentResponse = try await getJSON("\(baseURL)/api/recent?n=\(limit)")
        return resp.recent.filter { $0.launch?.isEmpty == false }
    }

    func fetchFavorites() async throws -> [RetroFavoriteEntry] {
        let resp: RetroFavoritesResponse = try await getJSON("\(baseURL)/api/favorites")
        return resp.items
    }

    func saveFavorites(_ items: [RetroFavoriteEntry]) async throws {
        struct Body: Encodable { let items: [RetroFavoriteEntry] }
        let payload = try JSONEncoder().encode(Body(items: items))
        _ = try await sendRequest("\(baseURL)/api/favorites", method: "PUT", body: payload, contentType: "application/json")
    }

    @discardableResult
    func toggleFavorite(game: RetroGame, sys: String) async throws -> Bool {
        let current = try await fetchFavorites()
        let targetKey = game.favKey(sys: sys)
        if current.contains(where: { $0.k == targetKey }) {
            let next = current.filter { $0.k != targetKey }
            try await saveFavorites(next)
            return false
        } else {
            let entry = RetroFavoriteEntry(
                k: targetKey,
                sys: sys,
                g: RetroGame(
                    sys: sys,
                    key: game.key,
                    title: game.title,
                    year: game.year,
                    region: game.region,
                    size: game.size,
                    f: game.f,
                    g: game.g,
                    thumb: game.hasThumb ? 1 : 0,
                    variants: game.variants,
                    discs: game.discs,
                    played: game.played,
                    maker: game.maker,
                    hidden: 0
                )
            )
            try await saveFavorites([entry] + current)
            return true
        }
    }

    func fetchLaunch(sys: String, idParam: String) async throws -> RetroLaunchInfo {
        try await getJSON("\(baseURL)/api/launch?sys=\(sys)&\(idParam)&client=atv")
    }

    func fetchSaves(sys: String, saveId: String, sramId: String? = nil) async throws -> RetroSavesSummary {
        let sramQuery = sramId.map { "?sram=\(URLQueryEncoder.encode($0))" } ?? ""
        return try await getJSON("\(baseURL)/api/saves/\(sys)/\(URLQueryEncoder.encode(saveId))\(sramQuery)")
    }

    func postPlayed(sys: String, saveId: String, title: String, launch: String, thumb: String?) async {
        struct PlayedPayload: Encodable {
            let sys: String
            let saveId: String
            let title: String
            let launch: String
            let thumb: String?
        }
        guard let body = try? JSONEncoder().encode(PlayedPayload(sys: sys, saveId: saveId, title: title, launch: launch, thumb: thumb)) else {
            return
        }
        _ = try? await sendRequest("\(baseURL)/api/played", method: "POST", body: body, contentType: "application/json")
    }

    // MARK: - Pokémon Anime Version Server

    func fetchPokemonConfig() async -> PokemonConfig? {
        let pkBase = config.activePokemonBase
        guard !pkBase.isEmpty else { return nil }
        return try? await getJSON("\(pkBase)/api/config", sessionOverride: probeSession)
    }

    // MARK: - Low-Level HTTP Helpers

    func getJSON<T: Decodable>(_ urlString: String, sessionOverride: URLSession? = nil) async throws -> T {
        guard let url = URL(string: urlString) else { throw RetroAPIError.invalidURL(urlString) }
        let (data, resp) = try await (sessionOverride ?? session).data(from: url)
        guard let http = resp as? HTTPURLResponse else { throw RetroAPIError.emptyBody }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw RetroAPIError.httpStatus(http.statusCode, text)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func getBytesWithHeaders(_ urlString: String, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: urlString) else { throw RetroAPIError.invalidURL(urlString) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw RetroAPIError.emptyBody }
        return (data, http)
    }

    func headStatus(_ urlString: String) async -> Int {
        guard let url = URL(string: urlString) else { return -1 }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        do {
            let (_, resp) = try await probeSession.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode ?? -1
        } catch {
            return -1
        }
    }

    @discardableResult
    func sendRequest(
        _ urlString: String,
        method: String,
        body: Data?,
        contentType: String? = nil,
        headers: [String: String] = [:]
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: urlString) else { throw RetroAPIError.invalidURL(urlString) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = body
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw RetroAPIError.emptyBody }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw RetroAPIError.httpStatus(http.statusCode, text)
        }
        return (data, http)
    }

    /// Streams a potentially large ROM/BIOS file directly to disk with live progress updates.
    func downloadFile(
        from urlString: String,
        to destination: URL,
        expectedSize: Int64 = -1,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        guard let url = URL(string: urlString) else { throw RetroAPIError.invalidURL(urlString) }
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let tmp = destination.appendingPathExtension("download")
        if fm.fileExists(atPath: tmp.path) { try? fm.removeItem(at: tmp) }

        let (bytes, resp) = try await session.bytes(from: url)
        guard let http = resp as? HTTPURLResponse else { throw RetroAPIError.emptyBody }
        guard (200...299).contains(http.statusCode) else {
            throw RetroAPIError.httpStatus(http.statusCode, "")
        }

        let total = http.expectedContentLength > 0 ? http.expectedContentLength : expectedSize
        fm.createFile(atPath: tmp.path, contents: nil)
        let fh = try FileHandle(forWritingTo: tmp)
        defer { try? fh.close() }

        var buffer = Data(capacity: 131_072)
        var received: Int64 = 0
        var lastReport = Date.distantPast

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try fh.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.12 {
                    lastReport = now
                    onProgress(received, total)
                }
            }
        }
        if !buffer.isEmpty {
            try fh.write(contentsOf: buffer)
            received += Int64(buffer.count)
        }
        onProgress(received, total)

        if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
        try fm.moveItem(at: tmp, to: destination)
    }
}
