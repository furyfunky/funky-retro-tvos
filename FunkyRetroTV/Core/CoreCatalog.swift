import Foundation

/// Specification for a bundled tvOS arm64 Libretro core framework.
struct CoreSpec {
    let name: String                    // logical libretro name (e.g. "snes9x", "mupen64plus_next")
    let frameworkBase: String           // bundle dir name without ".framework" (e.g. "snes9x.libretro")
    let displayName: String
    let options: [String: String]
    let safeOptions: [String: String]   // extra conservative options after a crash
    let defaultFilter: RetroVideoFilter
    let keepZip: Bool
    let usesHWRender: Bool

    var frameworkFolderName: String { "\(frameworkBase).framework" }
    var executableName: String { frameworkBase }

    /// Full path inside `FunkyRetro.app/Frameworks/<frameworkBase>.framework/<frameworkBase>`.
    var bundledBinaryPath: String? {
        guard let fwDir = Bundle.main.privateFrameworksURL else { return nil }
        let bin = fwDir
            .appendingPathComponent(frameworkFolderName, isDirectory: true)
            .appendingPathComponent(executableName, isDirectory: false)
        return FileManager.default.fileExists(atPath: bin.path) ? bin.path : nil
    }

    func effectiveOptions(safeMode: Bool) -> [String: String] {
        guard safeMode else { return options }
        var merged = options
        for (k, v) in safeOptions { merged[k] = v }
        return merged
    }
}

enum CoreCatalog {
    /// Systems playable comfortably with Siri Remote alone (D-pad + OK = A + Play/Pause = B).
    static let remotePlayableSystems: Set<String> = [
        "web", "nes", "gb", "gbc", "sms", "gg", "sg1000", "pce", "atari2600", "atari7800"
    ]

    // MARK: - Family Games

    /// Games of the NAS "web" shelf that come with their own native core. Such a core is a framework named
    /// `<core>.family.libretro.framework`, added to the bundle when the IPA is packaged; the NAS names the core per game
    /// (`native` in the list, `core` in the launch info), its data file is fetched like a ROM and its save is plain SRAM.
    static let familyCores: [String: CoreSpec] = {
        let suffix = ".family.libretro.framework"
        guard let dir = Bundle.main.privateFrameworksURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [:] }
        var out: [String: CoreSpec] = [:]
        for folder in names where folder.hasSuffix(suffix) {
            let core = String(folder.dropLast(suffix.count))
            out[core] = CoreSpec(
                name: core, frameworkBase: "\(core).family.libretro", displayName: "Game gia đình",
                options: [:], safeOptions: [:], defaultFilter: .smooth, keepZip: false, usesHWRender: true
            )
        }
        return out
    }()

    /// tvOS has no web view, so only games of the "web" shelf with a bundled native core can be played here.
    static func isPlayable(game: RetroGame, sys: String) -> Bool {
        guard isPlayable(sys: sys) else { return false }
        return sys != "web" || familyCores[game.native ?? ""] != nil
    }

    static func needsGamepad(_ sys: String) -> Bool {
        !remotePlayableSystems.contains(sys)
    }

    // MARK: - Non-JIT tvOS Safe Core Definitions (Apple TV 4K arm64)

    private static let n64 = CoreSpec(
        name: "mupen64plus_next",
        frameworkBase: "mupen64plus.next.libretro",
        displayName: "Nintendo 64 (Mupen64Plus-Next)",
        options: [
            "mupen64plus-cpucore": "cached_interpreter",
            "mupen64plus-rdp-plugin": "gliden64",
            "mupen64plus-rsp-plugin": "hle",
            "mupen64plus-43screensize": "640x480",
            "mupen64plus-BilinearMode": "standard",
            "mupen64plus-MultiSampling": "0",
            "mupen64plus-pak1": "memory",
            "mupen64plus-ThreadedRenderer": "False",
            "mupen64plus-HybridFilter": "False"
        ],
        safeOptions: [
            "mupen64plus-cpucore": "pure_interpreter",
            "mupen64plus-43screensize": "320x240"
        ],
        defaultFilter: .smooth,
        keepZip: false,
        usesHWRender: true
    )

    private static let psp = CoreSpec(
        name: "ppsspp",
        frameworkBase: "ppsspp.libretro",
        displayName: "PlayStation Portable (PPSSPP)",
        options: [
            "ppsspp_cpu_core": "IR Interpreter",
            "ppsspp_internal_resolution": "960x544",
            "ppsspp_fast_memory": "disabled",
            "ppsspp_button_preference": "Cross",
            "ppsspp_frameskip": "0",
            "ppsspp_auto_frameskip": "disabled",
            "ppsspp_ignore_bad_memory_access": "enabled"
        ],
        safeOptions: [
            "ppsspp_cpu_core": "Interpreter",
            "ppsspp_internal_resolution": "480x272",
            "ppsspp_fast_memory": "disabled"
        ],
        defaultFilter: .smooth,
        keepZip: false,
        usesHWRender: true
    )

    private static let psx = CoreSpec(
        name: "pcsx_rearmed",
        frameworkBase: "pcsx.rearmed.libretro",
        displayName: "PlayStation 1 (PCSX ReARMed)",
        options: [
            "pcsx_rearmed_drc": "disabled",
            "pcsx_rearmed_memcard2": "disabled",
            "pcsx_rearmed_neon_interlace_enable_v2": "disabled"
        ],
        safeOptions: [
            "pcsx_rearmed_drc": "disabled",
            "pcsx_rearmed_frameskip_type": "disabled"
        ],
        defaultFilter: .sharp,
        keepZip: false,
        usesHWRender: false
    )

    private static let nds = CoreSpec(
        name: "melonds",
        frameworkBase: "melonds.libretro",
        displayName: "Nintendo DS (melonDS)",
        options: [
            "melonds_threaded_renderer": "enabled",
            "melonds_touch_mode": "Joystick",
            "melonds_screen_layout": "Left/Right"
        ],
        safeOptions: [
            "melonds_threaded_renderer": "disabled"
        ],
        defaultFilter: .sharp,
        keepZip: false,
        usesHWRender: false
    )

    private static let bySystem: [String: CoreSpec] = [
        "nes": CoreSpec(
            name: "fceumm", frameworkBase: "fceumm.libretro", displayName: "NES (FCEUmm)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "snes": CoreSpec(
            name: "snes9x", frameworkBase: "snes9x.libretro", displayName: "Super Nintendo (Snes9x)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "n64": n64,
        "gb": CoreSpec(
            name: "gambatte", frameworkBase: "gambatte.libretro", displayName: "Game Boy (Gambatte)",
            options: ["gambatte_gb_colorization": "auto"], safeOptions: [:],
            defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "gbc": CoreSpec(
            name: "gambatte", frameworkBase: "gambatte.libretro", displayName: "Game Boy Color (Gambatte)",
            options: ["gambatte_gbc_color_correction": "GBC only"], safeOptions: [:],
            defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "gba": CoreSpec(
            name: "mgba", frameworkBase: "mgba.libretro", displayName: "Game Boy Advance (mGBA)",
            options: ["mgba_idle_optimization": "Remove Known"], safeOptions: [:],
            defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "nds": nds,
        "genesis": CoreSpec(
            name: "genesis_plus_gx", frameworkBase: "genesis.plus.gx.libretro", displayName: "Sega Genesis (Genesis Plus GX)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "sms": CoreSpec(
            name: "genesis_plus_gx", frameworkBase: "genesis.plus.gx.libretro", displayName: "Sega Master System",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "gg": CoreSpec(
            name: "genesis_plus_gx", frameworkBase: "genesis.plus.gx.libretro", displayName: "Sega Game Gear",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "sg1000": CoreSpec(
            name: "genesis_plus_gx", frameworkBase: "genesis.plus.gx.libretro", displayName: "Sega SG-1000",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "pce": CoreSpec(
            name: "mednafen_pce", frameworkBase: "mednafen.pce.libretro", displayName: "PC Engine (Beetle PCE)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "atari2600": CoreSpec(
            name: "stella2014", frameworkBase: "stella2014.libretro", displayName: "Atari 2600 (Stella 2014)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "atari5200": CoreSpec(
            name: "a5200", frameworkBase: "a5200.libretro", displayName: "Atari 5200",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "atari7800": CoreSpec(
            name: "prosystem", frameworkBase: "prosystem.libretro", displayName: "Atari 7800 (ProSystem)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "jaguar": CoreSpec(
            name: "virtualjaguar", frameworkBase: "virtualjaguar.libretro", displayName: "Atari Jaguar",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: false, usesHWRender: false
        ),
        "psx": psx,
        "psp": psp
    ]

    private static let arcadeCores: [String: CoreSpec] = [
        "fbneo": CoreSpec(
            name: "fbneo", frameworkBase: "fbneo.libretro", displayName: "Arcade (FBNeo)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: true, usesHWRender: false
        ),
        "mame2003_plus": CoreSpec(
            name: "mame2003_plus", frameworkBase: "mame2003.plus.libretro", displayName: "Arcade (MAME 2003-Plus)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: true, usesHWRender: false
        ),
        "fbalpha2012_cps1": CoreSpec(
            name: "fbalpha2012_cps1", frameworkBase: "fbalpha2012.cps1.libretro", displayName: "Arcade CPS-1 (FBA 2012)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: true, usesHWRender: false
        ),
        "fbalpha2012_cps2": CoreSpec(
            name: "fbalpha2012_cps2", frameworkBase: "fbalpha2012.cps2.libretro", displayName: "Arcade CPS-2 (FBA 2012)",
            options: [:], safeOptions: [:], defaultFilter: .sharp, keepZip: true, usesHWRender: false
        )
    ]

    static func isPlayable(sys: String) -> Bool {
        if sys == "web" { return !familyCores.isEmpty } // tvOS does not have WKWebView: native family games only
        return sys == "arcade" || sys == "neogeo" || bySystem[sys] != nil
    }

    static func spec(forSystem sys: String, webCore: String?) -> CoreSpec? {
        if sys == "web" { return webCore.flatMap { familyCores[$0] } }
        if sys == "arcade" || sys == "neogeo" {
            if let wc = webCore, let c = arcadeCores[wc] { return c }
            return arcadeCores["fbneo"]
        }
        return bySystem[sys]
    }

    /// Count how many unique libretro frameworks are embedded inside the app bundle.
    static func installedCoreCount() -> (installed: Int, total: Int) {
        var unique: [String: CoreSpec] = [:]
        for c in bySystem.values { unique[c.frameworkBase] = c }
        for c in arcadeCores.values { unique[c.frameworkBase] = c }
        let present = unique.values.filter { $0.bundledBinaryPath != nil }.count
        return (present, unique.count)
    }

    /// System accent color hex for badges and shelf icons.
    static func accentHex(for sys: String) -> UInt32 {
        switch sys {
        case "nes": return 0xE25B5B
        case "snes": return 0x9C7CE8
        case "n64": return 0x52C27A
        case "gb": return 0x9AB85D
        case "gbc": return 0xD9A84E
        case "gba": return 0x6C7EE8
        case "nds": return 0x6CC3E0
        case "genesis", "sms", "gg", "sg1000": return 0x4A90E2
        case "pce": return 0xE6844E
        case "psx": return 0x5A9DE8
        case "psp": return 0x4BC8C8
        case "neogeo": return 0xE8B949
        case "arcade": return 0xE8725A
        default: return 0xD49D5C
        }
    }
}

// MARK: - Crash Watchdog (Safe Mode)

enum SafeModeWatchdog {
    private static let runningKey = "retro_watchdog_running_core"
    private static let safeSetKey = "retro_watchdog_safe_cores"

    struct CrashReport {
        let coreName: String
        let alreadySafe: Bool
    }

    static func isSafe(core: String) -> Bool {
        let list = UserDefaults.standard.stringArray(forKey: safeSetKey) ?? []
        return list.contains(core)
    }

    static func markStarted(core: String) {
        UserDefaults.standard.set(core, forKey: runningKey)
        UserDefaults.standard.synchronize()
    }

    static func markStopped() {
        UserDefaults.standard.removeObject(forKey: runningKey)
        UserDefaults.standard.synchronize()
    }

    static func consumePreviousCrash() -> CrashReport? {
        guard let core = UserDefaults.standard.string(forKey: runningKey), !core.isEmpty else {
            return nil
        }
        UserDefaults.standard.removeObject(forKey: runningKey)
        let already = isSafe(core: core)
        if !already {
            var set = UserDefaults.standard.stringArray(forKey: safeSetKey) ?? []
            set.append(core)
            UserDefaults.standard.set(set, forKey: safeSetKey)
        }
        return CrashReport(coreName: core, alreadySafe: already)
    }

    static func resetAll() {
        UserDefaults.standard.removeObject(forKey: safeSetKey)
        UserDefaults.standard.removeObject(forKey: runningKey)
    }
}

// MARK: - Auto Cheats (parity with Funky Retro Android TV)

enum CheatsDatabase {
    private static let byGame: [String: [String]] = [
        // Super Bomberman (USA): never game over, still die normally (P1/P2 lives held at 9)
        "snes|Super Bomberman.zip": ["7E0D7D09", "7E0DBD09"]
    ]

    static func codes(sys: String, idParam: String) -> [String] {
        let raw = idParam.hasPrefix("f=") ? String(idParam.dropFirst(2)) : idParam
        let decoded = raw.removingPercentEncoding ?? raw
        return byGame["\(sys)|\(decoded)"] ?? []
    }
}
