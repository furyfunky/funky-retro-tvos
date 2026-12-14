import Combine
import Foundation

/// Persistent preferences for Funky Retro Apple TV (LAN-only home network).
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
    @Published var pokemonBase: String {
        didSet { defaults.set(Self.cleanURL(pokemonBase), forKey: "pokemonBase") }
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
        self.nasHost = Self.nonEmpty(defaults.string(forKey: "nasHost")) ?? Self.defaultLanHost
        let storedPort = defaults.integer(forKey: "retroPort")
        self.retroPort = storedPort > 0 ? storedPort : Self.defaultRetroPort
        self.pokemonBase = Self.nonEmpty(defaults.string(forKey: "pokemonBase")) ?? Self.defaultPokemonLan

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

    var routeLabel: String { "LAN (\(nasHost))" }
    var lanRetroBase: String { "http://\(nasHost):\(retroPort)" }
    var activeRetroBase: String { lanRetroBase }
    var activePokemonBase: String { pokemonBase }

    func resetDefaults() {
        nasHost = Self.defaultLanHost
        retroPort = Self.defaultRetroPort
        pokemonBase = Self.defaultPokemonLan
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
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
