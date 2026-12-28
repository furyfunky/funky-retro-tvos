import Foundation

// MARK: - Retro Arcade NAS API Models

struct RetroSystemsResponse: Decodable {
    let systems: [RetroSystem]
    let generatedAt: String?
}

struct RetroSystem: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let short: String
    let maker: String?
    let year: Int?
    let count: Int
    let unsupported: String?
    let arcade: Bool?
    let web: Bool?
    let core: String?

    var isArcade: Bool { arcade == true }
    var isWeb: Bool { web == true || id == "web" }
    var makerLabel: String { maker?.isEmpty == false ? maker! : "Retro" }
}

struct RetroGamesResponse: Decodable {
    let system: RetroSystem?
    let games: [RetroGame]
}

struct RetroSearchResponse: Decodable {
    let results: [RetroGame]
    let total: Int?
}

struct RetroGame: Codable, Identifiable, Hashable {
    let sys: String?
    let key: String
    let title: String
    let year: String?
    let region: String?
    let size: Int64?
    let f: String?
    let g: String?
    let thumb: Int?
    let variants: Int?
    let discs: Int?
    let played: String?
    let maker: String?
    let hidden: Int?
    let native: String?      // core of a family game that has a native build

    var id: String { "\(sys ?? "")|\(g ?? f ?? key)" }
    var hasThumb: Bool { (thumb ?? 0) == 1 }
    var isHidden: Bool { (hidden ?? 0) == 1 }

    func resolvedSys(_ fallback: String) -> String {
        if let s = sys, !s.isEmpty { return s }
        return fallback
    }

    var idParam: String {
        if let g, !g.isEmpty {
            return "g=\(URLQueryEncoder.encode(g))"
        }
        return "f=\(URLQueryEncoder.encode(f ?? ""))"
    }

    func favKey(sys fallbackSys: String) -> String {
        "\(resolvedSys(fallbackSys))|\(g ?? f ?? key)"
    }

    init(
        sys: String?,
        key: String,
        title: String,
        year: String? = nil,
        region: String? = nil,
        size: Int64? = nil,
        f: String? = nil,
        g: String? = nil,
        thumb: Int? = nil,
        variants: Int? = nil,
        discs: Int? = nil,
        played: String? = nil,
        maker: String? = nil,
        hidden: Int? = nil,
        native: String? = nil
    ) {
        self.sys = sys
        self.key = key
        self.title = title
        self.year = year
        self.region = region
        self.size = size
        self.f = f
        self.g = g
        self.thumb = thumb
        self.variants = variants
        self.discs = discs
        self.played = played
        self.maker = maker
        self.hidden = hidden
        self.native = native
    }

    enum CodingKeys: String, CodingKey {
        case sys, key, title, year, region, size, f, g, thumb, variants, discs, played, maker, hidden, native
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sys = try? c.decodeIfPresent(String.self, forKey: .sys)
        key = (try? c.decode(String.self, forKey: .key)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? key
        if let yStr = try? c.decodeIfPresent(String.self, forKey: .year) {
            year = yStr
        } else if let yInt = try? c.decodeIfPresent(Int.self, forKey: .year) {
            year = String(yInt)
        } else {
            year = nil
        }
        region = try? c.decodeIfPresent(String.self, forKey: .region)
        size = try? c.decodeIfPresent(Int64.self, forKey: .size)
        f = try? c.decodeIfPresent(String.self, forKey: .f)
        g = try? c.decodeIfPresent(String.self, forKey: .g)
        if let ti = try? c.decodeIfPresent(Int.self, forKey: .thumb) {
            thumb = ti
        } else if let tb = try? c.decodeIfPresent(Bool.self, forKey: .thumb) {
            thumb = tb ? 1 : 0
        } else {
            thumb = nil
        }
        variants = try? c.decodeIfPresent(Int.self, forKey: .variants)
        discs = try? c.decodeIfPresent(Int.self, forKey: .discs)
        played = try? c.decodeIfPresent(String.self, forKey: .played)
        maker = try? c.decodeIfPresent(String.self, forKey: .maker)
        hidden = try? c.decodeIfPresent(Int.self, forKey: .hidden)
        native = try? c.decodeIfPresent(String.self, forKey: .native)
    }
}

struct RetroRecentResponse: Decodable {
    let recent: [RetroRecent]
}

struct RetroRecent: Decodable, Identifiable, Hashable {
    let sys: String
    let id: String
    let title: String
    let launch: String?
    let thumb: String?
    let lastPlayed: String
    let autoAt: String?
    let tvAutoAt: String?
    let atvAutoAt: String?

    var parsedLaunchParams: (sys: String, idParam: String)? {
        guard let launch, !launch.isEmpty else { return nil }
        guard let comps = URLComponents(string: "http://x/\(launch)") else { return nil }
        let items = comps.queryItems ?? []
        let qSys = items.first(where: { $0.name == "sys" })?.value ?? sys
        if let gVal = items.first(where: { $0.name == "g" })?.value, !gVal.isEmpty {
            return (qSys, "g=\(URLQueryEncoder.encode(gVal))")
        }
        let fVal = items.first(where: { $0.name == "f" })?.value ?? id
        return (qSys, "f=\(URLQueryEncoder.encode(fVal))")
    }
}

struct RetroFavoritesResponse: Decodable {
    let items: [RetroFavoriteEntry]
}

struct RetroFavoriteEntry: Codable, Identifiable, Hashable {
    let k: String
    let sys: String
    let g: RetroGame

    var id: String { k }
}

struct RetroLaunchInfo: Decodable {
    let sys: String
    let title: String
    let year: String?
    let maker: String?
    let core: String?
    let file: String?
    let key: String?
    let region: String?
    let size: Int64?
    let romUrl: String?
    let biosUrl: String?
    let externalFiles: [String: String]?
    let saveId: String
    let sramId: String?
    let saveFolder: String?
    let saveMatch: String?
    let states: Bool?
    let autoState: Int?
    let variants: [RetroLaunchVariant]?
    let discs: [RetroLaunchDisc]?
    let thumb: String?
    let saves: RetroSavesSummary?

    var effectiveSramId: String { sramId?.isEmpty == false ? sramId! : saveId }
    var statesAllowed: Bool { states ?? true }
    var autoStateInterval: Int { max(60, autoState ?? 180) }

    enum CodingKeys: String, CodingKey {
        case sys, title, year, maker, core, file, key, region, size, romUrl, biosUrl
        case externalFiles, saveId, sramId, saveFolder, saveMatch, states, autoState
        case variants, discs, thumb, saves
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sys = (try? c.decode(String.self, forKey: .sys)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        if let yStr = try? c.decodeIfPresent(String.self, forKey: .year) {
            year = yStr
        } else if let yInt = try? c.decodeIfPresent(Int.self, forKey: .year) {
            year = String(yInt)
        } else {
            year = nil
        }
        maker = try? c.decodeIfPresent(String.self, forKey: .maker)
        core = try? c.decodeIfPresent(String.self, forKey: .core)
        file = try? c.decodeIfPresent(String.self, forKey: .file)
        key = try? c.decodeIfPresent(String.self, forKey: .key)
        region = try? c.decodeIfPresent(String.self, forKey: .region)
        size = try? c.decodeIfPresent(Int64.self, forKey: .size)
        romUrl = try? c.decodeIfPresent(String.self, forKey: .romUrl)
        biosUrl = try? c.decodeIfPresent(String.self, forKey: .biosUrl)
        externalFiles = try? c.decodeIfPresent([String: String].self, forKey: .externalFiles)
        saveId = (try? c.decode(String.self, forKey: .saveId)) ?? ""
        sramId = try? c.decodeIfPresent(String.self, forKey: .sramId)
        saveFolder = try? c.decodeIfPresent(String.self, forKey: .saveFolder)
        saveMatch = try? c.decodeIfPresent(String.self, forKey: .saveMatch)
        states = try? c.decodeIfPresent(Bool.self, forKey: .states)
        autoState = try? c.decodeIfPresent(Int.self, forKey: .autoState)
        variants = try? c.decodeIfPresent([RetroLaunchVariant].self, forKey: .variants)
        discs = try? c.decodeIfPresent([RetroLaunchDisc].self, forKey: .discs)
        thumb = try? c.decodeIfPresent(String.self, forKey: .thumb)
        saves = try? c.decodeIfPresent(RetroSavesSummary.self, forKey: .saves)
    }

    init(
        sys: String, title: String, core: String, file: String, key: String,
        size: Int64?, romUrl: String, saveId: String, states: Bool = true, autoState: Int = 180,
        thumb: String? = nil, saves: RetroSavesSummary? = nil
    ) {
        self.sys = sys; self.title = title; self.year = nil; self.maker = nil
        self.core = core; self.file = file; self.key = key; self.region = "VN"
        self.size = size; self.romUrl = romUrl; self.biosUrl = nil; self.externalFiles = nil
        self.saveId = saveId; self.sramId = saveId; self.saveFolder = nil; self.saveMatch = nil
        self.states = states; self.autoState = autoState; self.variants = nil; self.discs = nil
        self.thumb = thumb; self.saves = saves
    }
}

struct RetroLaunchVariant: Decodable, Hashable {
    let f: String
    let region: String?
    let tags: [String]?
    let disc: Int?

    var displayLabel: String {
        let parts = [region, tags?.joined(separator: " ")].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? f : parts.joined(separator: " · ")
    }
}

struct RetroLaunchDisc: Decodable, Hashable {
    let f: String
    let label: String?
}

struct RetroSavesSummary: Decodable {
    let states: [String: RetroStateMeta]
    let sram: RetroSramMeta?

    init(states: [String: RetroStateMeta] = [:], sram: RetroSramMeta? = nil) {
        self.states = states
        self.sram = sram
    }
}

struct RetroSramMeta: Decodable {
    let rev: Int?
    let size: Int?
    let hash: String?
    let updatedAt: String?
    let ext: String?
}

struct RetroStateMeta: Decodable {
    let slot: String?
    let size: Int?
    let rawSize: Int?
    let core: String?
    let updatedAt: String?
    let shot: Bool?
    let shotType: String?
}

// MARK: - Pokémon Anime Version Server Models

struct PokemonConfig: Decodable {
    let gameName: String?
    let romAvailable: Bool?
    let romSize: Int64?
    let romSha1: String?
    let save: PokemonSaveInfo?
    let sessionTtlMs: Int?
}

struct PokemonSaveInfo: Decodable {
    let exists: Bool?
    let size: Int?
    let sha1: String?
    let updatedAt: String?
}

struct PokemonSessionResponse: Decodable {
    let owner: Bool?
    let holder: PokemonSessionHolder?
}

struct PokemonSessionHolder: Decodable {
    let id: String?
    let label: String?
    let since: Int64?
}

// MARK: - Launch Request passed from UI -> Emulator

struct GameLaunchRequest: Identifiable, Hashable {
    let id = UUID()
    let sys: String
    let idParam: String
    let title: String
    let thumb: String?
    let resumeSlot: String?
    let isPokemonAnime: Bool
}

// MARK: - Formatting & URL Encoding Helpers

enum URLQueryEncoder {
    private static let allowed: CharacterSet = {
        var s = CharacterSet.alphanumerics
        s.insert(charactersIn: "-._~")
        return s
    }()

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

enum RetroFormat {
    private static let isoFormatterWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseISO(_ iso: String?) -> Date? {
        guard let iso, !iso.isEmpty else { return nil }
        return isoFormatterWithFrac.date(from: iso) ?? isoFormatter.date(from: iso)
    }

    static func relativeTime(_ iso: String?) -> String {
        guard let date = parseISO(iso) else { return "" }
        let diff = Date().timeIntervalSince(date)
        if diff < 60 { return "vừa xong" }
        if diff < 3600 { return "\(Int(diff / 60)) phút trước" }
        if diff < 86400 { return "\(Int(diff / 3600)) giờ trước" }
        if diff < 86400 * 7 { return "\(Int(diff / 86400)) ngày trước" }
        let df = DateFormatter()
        df.dateFormat = "dd/MM/yyyy"
        return df.string(from: date)
    }

    static func fileSize(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        let mb = kb / 1024.0
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024.0)
    }

    static func foldVietnamese(_ text: String) -> String {
        text.lowercased()
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
            .replacingOccurrences(of: "đ", with: "d")
    }
}
