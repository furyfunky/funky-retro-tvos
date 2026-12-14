import Combine
import Foundation

enum RouteMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case lan = "lan"
    case tailscale = "tail"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Tự động (LAN → Tailscale)"
        case .lan: return "Chỉ LAN"
        case .tailscale: return "Chỉ Tailscale"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "Tự động"
        case .lan: return "Chỉ LAN"
        case .tailscale: return "Tailscale"
        }
    }
}

/// Persistent preferences & LAN/Tailscale server routing for Funky Retro Apple TV.
/// Public source ships only standard LAN defaults; optional Tailscale URLs can be injected at
/// build time via GitHub Secrets (`RETRO_SERVERS_JSON`, `POKEMON_SERVERS_JSON`) or entered in Settings.
final class ServerConfig: ObservableObject {
    static let shared = ServerConfig()

    static let defaultLanHost = "192.168.1.13"
    static let defaultRetroPort = 8130
    static let defaultPokemonLan = "http://192.168.1.24:4211"

    private let defaults = UserDefaults.standard

    @Published var nasHost: String {
        didSet { defaults.set(nasHost.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "nasHost") }
    }
    @Published var retroPort: Int {
        didSet { defaults.set(retroPort, forKey: "retroPort") }
    }
    @Published var nasTailHost: String {
        didSet { defaults.set(nasTailHost.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "nasTailHost") }
    }
    @Published var pokemonBase: String {
        didSet { defaults.set(Self.cleanURL(pokemonBase), forKey: "pokemonBase") }
    }
    @Published var pokemonTailBase: String {
        didSet { defaults.set(Self.cleanURL(pokemonTailBase), forKey: "pokemonTailBase") }
    }
    @Published var routeMode: RouteMode {
        didSet { defaults.set(routeMode.rawValue, forKey: "routeMode") }
    }
    @Published var activeRoute: String {
        didSet { defaults.set(activeRoute, forKey: "activeRoute") }
    }
    @Published var romCacheGB: Int {
        didSet { defaults.set(romCacheGB, forKey: "romCacheGB") }
    }
    @Published var defaultFilter: RetroVideoFilter {
        didSet { defaults.set(defaultFilter.rawValue, forKey: "defaultFilter") }
    }
    @Published var defaultAspect: RetroAspectMode {
        didSet { defaults.set(defaultAspect.rawValue, forKey: "defaultAspect") }
    }
    @Published var cheatsEnabled: Bool {
        didSet { defaults.set(cheatsEnabled, forKey: "cheatsEnabled") }
    }

    let deviceId: String

    private init() {
        let infoRetro = Bundle.main.infoDictionary?["RetroDefaultServers"] as? [String] ?? []
        let infoPokemon = Bundle.main.infoDictionary?["PokemonDefaultServers"] as? [String] ?? []

        // Parse Info.plist injected LAN & Tailscale candidates cleanly
        var plistLanHost = Self.defaultLanHost
        var plistLanPort = Self.defaultRetroPort
        var plistTailHost = ""
        for raw in infoRetro {
            if let u = URL(string: Self.ensureScheme(raw)), let h = u.host {
                if h.hasPrefix("100.") || h.contains(".ts.net") {
                    if plistTailHost.isEmpty { plistTailHost = h }
                } else {
                    plistLanHost = h
                    if let p = u.port { plistLanPort = p }
                }
            }
        }

        var plistPkLan = Self.defaultPokemonLan
        var plistPkTail = ""
        for raw in infoPokemon {
            let norm = Self.cleanURL(raw)
            if let u = URL(string: norm), let h = u.host {
                if h.hasPrefix("100.") || h.contains(".ts.net") {
                    if plistPkTail.isEmpty { plistPkTail = norm }
                } else {
                    plistPkLan = norm
                }
            }
        }

        self.nasHost = Self.nonEmpty(defaults.string(forKey: "nasHost")) ?? plistLanHost
        let storedPort = defaults.integer(forKey: "retroPort")
        self.retroPort = storedPort > 0 ? storedPort : plistLanPort
        self.nasTailHost = Self.nonEmpty(defaults.string(forKey: "nasTailHost")) ?? plistTailHost
        self.pokemonBase = Self.nonEmpty(defaults.string(forKey: "pokemonBase")) ?? plistPkLan
        self.pokemonTailBase = Self.nonEmpty(defaults.string(forKey: "pokemonTailBase")) ?? plistPkTail
        self.routeMode = RouteMode(rawValue: defaults.string(forKey: "routeMode") ?? "auto") ?? .auto
        self.activeRoute = defaults.string(forKey: "activeRoute") ?? "lan"

        let storedCache = defaults.integer(forKey: "romCacheGB")
        self.romCacheGB = storedCache > 0 ? storedCache : 6
        self.defaultFilter = RetroVideoFilter(rawValue: defaults.integer(forKey: "defaultFilter")) ?? .sharp
        self.defaultAspect = RetroAspectMode(rawValue: defaults.integer(forKey: "defaultAspect")) ?? .native
        if defaults.object(forKey: "cheatsEnabled") == nil {
            self.cheatsEnabled = true
        } else {
            self.cheatsEnabled = defaults.bool(forKey: "cheatsEnabled")
        }

        if let existing = defaults.string(forKey: "deviceId"), !existing.isEmpty {
            self.deviceId = existing
        } else {
            let fresh = "atv-" + String(UUID().uuidString.prefix(12)).lowercased()
            defaults.set(fresh, forKey: "deviceId")
            self.deviceId = fresh
        }
    }

    var isOnTailscale: Bool { activeRoute == "tail" }
    var routeLabel: String { isOnTailscale ? "qua Tailscale" : "qua LAN" }

    var lanRetroBase: String { "http://\(nasHost):\(retroPort)" }
    var tailRetroBase: String? {
        let h = nasTailHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return nil }
        return "http://\(h):\(retroPort)"
    }

    var activeRetroBase: String {
        if isOnTailscale, let tail = tailRetroBase { return tail }
        return lanRetroBase
    }

    var activePokemonBase: String {
        if isOnTailscale, !pokemonTailBase.isEmpty { return pokemonTailBase }
        return pokemonBase
    }

    func resetDefaults() {
        nasHost = Self.defaultLanHost
        retroPort = Self.defaultRetroPort
        pokemonBase = Self.defaultPokemonLan
        routeMode = .auto
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private static func ensureScheme(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return s }
        return "http://\(s)"
    }

    private static func cleanURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.isEmpty && !s.hasPrefix("http://") && !s.hasPrefix("https://") {
            s = "http://\(s)"
        }
        return s
    }
}
