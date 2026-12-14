import Foundation
import TVServices

private struct TSRecentResponse: Decodable {
    let recent: [TSRecentEntry]
}

private struct TSRecentEntry: Decodable {
    let sys: String
    let id: String
    let title: String
    let launch: String?
    let thumb: String?
    let lastPlayed: String?
    let atvAutoAt: String?
}

private struct TSFavResponse: Decodable {
    let items: [TSFavEntry]
}

private struct TSFavEntry: Decodable {
    let k: String
    let sys: String
    let g: TSFavGame
}

private struct TSFavGame: Decodable {
    let key: String
    let title: String
    let f: String?
    let g: String?
    let thumb: Int?
}

/// Apple TV Top Shelf provider showing "Tiếp tục chơi" & "Yêu thích" from NAS Retro Arcade.
final class ContentProvider: TVTopShelfContentProvider {
    private let lastServerKey = "funkyretro_topshelf_last_server_v1"

    private let unsupportedSystems: Set<String> = ["web", "dreamcast", "ps2"]

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.5
        cfg.timeoutIntervalForResource = 5.0
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        Task {
            let content = await buildContent()
            completionHandler(content)
        }
    }

    private func buildContent() async -> TVTopShelfContent? {
        guard let baseURL = await findReachableServer() else {
            return nil
        }

        async let recTask = fetchJSON(TSRecentResponse.self, url: "\(baseURL)/api/recent?n=16")
        async let favTask = fetchJSON(TSFavResponse.self, url: "\(baseURL)/api/favorites")
        let (recResp, favResp) = await (recTask, favTask)

        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []

        if let recents = recResp?.recent {
            let items: [TVTopShelfSectionedItem] = recents
                .filter { !unsupportedSystems.contains($0.sys) && ($0.launch?.isEmpty == false) }
                .prefix(12)
                .compactMap { makeRecentItem($0, baseURL: baseURL) }
            if !items.isEmpty {
                let col = TVTopShelfItemCollection(items: items)
                col.title = "Tiếp tục chơi"
                sections.append(col)
            }
        }

        if let favs = favResp?.items {
            let items: [TVTopShelfSectionedItem] = favs
                .filter { !unsupportedSystems.contains($0.sys) }
                .prefix(12)
                .compactMap { makeFavItem($0, baseURL: baseURL) }
            if !items.isEmpty {
                let col = TVTopShelfItemCollection(items: items)
                col.title = "Game Yêu Thích"
                sections.append(col)
            }
        }

        guard !sections.isEmpty else { return nil }
        return TVTopShelfSectionedContent(sections: sections)
    }

    private func makeRecentItem(_ entry: TSRecentEntry, baseURL: String) -> TVTopShelfSectionedItem? {
        guard let launch = entry.launch,
              let comps = URLComponents(string: "http://x/\(launch)") else { return nil }
        let qi = comps.queryItems ?? []
        let sys = qi.first(where: { $0.name == "sys" })?.value ?? entry.sys
        let fVal = qi.first(where: { $0.name == "f" })?.value
        let gVal = qi.first(where: { $0.name == "g" })?.value

        let item = TVTopShelfSectionedItem(identifier: "recent:\(sys):\(entry.id)")
        item.imageShape = .square
        item.title = entry.title

        if let thumb = entry.thumb, let url = resolveURL(thumb, baseURL: baseURL) {
            item.setImageURL(url, for: .screenScale1x)
            item.setImageURL(url, for: .screenScale2x)
        }

        if let detailURL = makeDeepLink(host: "game", sys: sys, f: fVal, g: gVal, title: entry.title, thumb: entry.thumb, resume: nil) {
            item.displayAction = TVTopShelfAction(url: detailURL)
        }
        let resumeSlot = entry.atvAutoAt != nil ? "atv-auto" : nil
        if let playURL = makeDeepLink(host: "play", sys: sys, f: fVal, g: gVal, title: entry.title, thumb: entry.thumb, resume: resumeSlot) {
            item.playAction = TVTopShelfAction(url: playURL)
        }
        return item
    }

    private func makeFavItem(_ entry: TSFavEntry, baseURL: String) -> TVTopShelfSectionedItem? {
        let item = TVTopShelfSectionedItem(identifier: "fav:\(entry.k)")
        item.imageShape = .square
        item.title = entry.g.title

        let thumbRel: String?
        if (entry.g.thumb ?? 0) == 1 {
            let encKey = encodeQuery(entry.g.key)
            thumbRel = "thumb/\(entry.sys)/\(encKey)"
            if let url = resolveURL(thumbRel!, baseURL: baseURL) {
                item.setImageURL(url, for: .screenScale1x)
                item.setImageURL(url, for: .screenScale2x)
            }
        } else {
            thumbRel = nil
        }

        if let detailURL = makeDeepLink(host: "game", sys: entry.sys, f: entry.g.f, g: entry.g.g, title: entry.g.title, thumb: thumbRel, resume: nil) {
            item.displayAction = TVTopShelfAction(url: detailURL)
        }
        if let playURL = makeDeepLink(host: "play", sys: entry.sys, f: entry.g.f, g: entry.g.g, title: entry.g.title, thumb: thumbRel, resume: nil) {
            item.playAction = TVTopShelfAction(url: playURL)
        }
        return item
    }

    private func makeDeepLink(host: String, sys: String, f: String?, g: String?, title: String, thumb: String?, resume: String?) -> URL? {
        var comps = URLComponents()
        comps.scheme = "funkyretro"
        comps.host = host
        var q: [URLQueryItem] = [
            URLQueryItem(name: "sys", value: sys),
            URLQueryItem(name: "title", value: title)
        ]
        if let g, !g.isEmpty { q.append(URLQueryItem(name: "g", value: g)) }
        else if let f, !f.isEmpty { q.append(URLQueryItem(name: "f", value: f)) }
        if let thumb, !thumb.isEmpty { q.append(URLQueryItem(name: "thumb", value: thumb)) }
        if let resume, !resume.isEmpty { q.append(URLQueryItem(name: "resume", value: resume)) }
        comps.queryItems = q
        return comps.url
    }

    private func findReachableServer() async -> String? {
        let candidates = serverCandidates()
        for base in candidates {
            guard let url = URL(string: "\(base)/api/systems") else { continue }
            if let (_, resp) = try? await session.data(from: url),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                UserDefaults.standard.set(base, forKey: lastServerKey)
                return base
            }
        }
        return nil
    }

    private func serverCandidates() -> [String] {
        var out: [String] = []
        if let last = UserDefaults.standard.string(forKey: lastServerKey), !last.isEmpty {
            out.append(normalize(last))
        }
        if let list = Bundle.main.infoDictionary?["RetroDefaultServers"] as? [String] {
            for raw in list {
                let n = normalize(raw)
                if !n.isEmpty && !out.contains(n) { out.append(n) }
            }
        }
        let fallback = "http://192.168.1.13:8130"
        if !out.contains(fallback) { out.append(fallback) }
        return out
    }

    private func fetchJSON<T: Decodable>(_ type: T.Type, url urlString: String) async -> T? {
        guard let url = URL(string: urlString),
              let (data, resp) = try? await session.data(from: url),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.isEmpty && !s.hasPrefix("http://") && !s.hasPrefix("https://") { s = "http://\(s)" }
        return s
    }

    private func resolveURL(_ rel: String, baseURL: String) -> URL? {
        if rel.hasPrefix("http://") || rel.hasPrefix("https://") { return URL(string: rel) }
        let trimmed = rel.hasPrefix("/") ? String(rel.dropFirst()) : rel
        return URL(string: "\(baseURL)/\(trimmed)")
    }

    private func encodeQuery(_ s: String) -> String {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: cs) ?? s
    }
}
