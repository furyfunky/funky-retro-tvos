import Foundation

/// Temporary LRU ROM & BIOS cache stored in tvOS `Caches/`.
/// All originals & saves live on the NAS, so tvOS cache purges never lose any user progress.
final class RomCacheManager {
    static let shared = RomCacheManager()

    private let fm = FileManager.default
    let cachesRoot: URL
    let romsRoot: URL
    let systemRoot: URL
    let savesRoot: URL
    let localStatesRoot: URL

    /// Preferred ROM extensions per system (matching retro-hub/lib/systems.js).
    private let preferredExts: [String: [String]] = [
        "nes": ["nes", "fds", "unf", "unif"],
        "snes": ["sfc", "smc", "swc", "fig", "bs"],
        "n64": ["z64", "n64", "v64"],
        "gb": ["gb", "gbc"],
        "gbc": ["gbc", "gb"],
        "gba": ["gba"],
        "nds": ["nds"],
        "genesis": ["md", "gen", "smd", "bin", "68k"],
        "sms": ["sms", "bin"],
        "gg": ["gg"],
        "sg1000": ["sg", "sc"],
        "pce": ["pce", "sgx"],
        "atari2600": ["a26", "bin"],
        "atari5200": ["a52", "bin"],
        "atari7800": ["a78", "bin"],
        "jaguar": ["jag", "j64", "rom", "abs", "cof"],
        "psx": ["cue", "pbp", "chd", "bin", "img", "iso"],
        "psp": ["iso", "cso", "pbp"]
    ]

    private init() {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        cachesRoot = base.appendingPathComponent("FunkyRetro", isDirectory: true)
        romsRoot = cachesRoot.appendingPathComponent("roms", isDirectory: true)
        systemRoot = cachesRoot.appendingPathComponent("system", isDirectory: true)
        savesRoot = cachesRoot.appendingPathComponent("saves", isDirectory: true)
        localStatesRoot = cachesRoot.appendingPathComponent("local-states", isDirectory: true)
        for dir in [romsRoot, systemRoot, savesRoot, localStatesRoot] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - BIOS & Core Support Assets

    func ensureBIOS(biosRelURL: String, onStatus: @escaping @Sendable (String) -> Void) async throws {
        let fileName = (biosRelURL as NSString).lastPathComponent
        let dest = systemRoot.appendingPathComponent(fileName, isDirectory: false)
        if fm.fileExists(atPath: dest.path) { return }

        onStatus("Đang tải BIOS \(fileName)…")
        let parent = (biosRelURL as NSString).deletingLastPathComponent
        let encodedPath = "\(parent)/\(URLQueryEncoder.encode(fileName))"
        guard let url = RetroAPIClient.shared.resolveURL(encodedPath) else { return }
        try await RetroAPIClient.shared.downloadFile(from: url.absoluteString, to: dest) { _, _ in }
    }

    /// Unpacks bundled `ppsspp-assets.zip` (flash0 fonts/shaders) into `Caches/system/PPSSPP/` once.
    func ensurePPSSPPAssets(onStatus: @escaping @Sendable (String) -> Void) {
        let ppssppDir = systemRoot.appendingPathComponent("PPSSPP", isDirectory: true)
        let stamp = ppssppDir.appendingPathComponent(".ready-v1")
        if fm.fileExists(atPath: stamp.path) { return }

        guard let zipURL = Bundle.main.url(forResource: "ppsspp-assets", withExtension: "zip") else {
            return
        }
        onStatus("Đang giải nén tài nguyên PPSSPP…")
        do {
            // Check whether archive already wraps files under "PPSSPP/" or directly
            let extracted = try ZipExtractor.extract(zipURL: zipURL, to: systemRoot, flatten: false)
            if !fm.fileExists(atPath: ppssppDir.path) && !extracted.isEmpty {
                // Fallback if zip did not contain top-level PPSSPP/ folder
                try? fm.createDirectory(at: ppssppDir, withIntermediateDirectories: true)
                _ = try? ZipExtractor.extract(zipURL: zipURL, to: ppssppDir, flatten: false)
            }
            try? fm.createDirectory(at: ppssppDir, withIntermediateDirectories: true)
            try? Data("ok".utf8).write(to: stamp)
        } catch {
            // Non-fatal: PPSSPP still boots most games with fallback fonts
        }
    }

    // MARK: - ROM Preparation

    func prepareROM(
        sys: String,
        launch: RetroLaunchInfo,
        core: CoreSpec,
        onProgress: @escaping @Sendable (String, Int64, Int64) -> Void
    ) async throws -> URL {
        guard let romRel = launch.romUrl, !romRel.isEmpty else {
            throw NSError(domain: "RomCache", code: 1, userInfo: [NSLocalizedDescriptionKey: "Thiếu đường dẫn ROM từ NAS."])
        }

        let keyHash = String(DataCodec.sha1Hex(Data("\(romRel)|\(launch.saveId)".utf8)).prefix(16))
        let gameDir = romsRoot
            .appendingPathComponent(sys, isDirectory: true)
            .appendingPathComponent(keyHash, isDirectory: true)
        let okMarker = gameDir.appendingPathComponent(".ok")

        // Cache hit?
        if let relPath = try? String(contentsOf: okMarker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !relPath.isEmpty {
            let cached = gameDir.appendingPathComponent(relPath)
            if fm.fileExists(atPath: cached.path) {
                let now = Date()
                try? fm.setAttributes([.modificationDate: now], ofItemAtPath: okMarker.path)
                try? fm.setAttributes([.modificationDate: now], ofItemAtPath: gameDir.path)
                return cached
            }
        }

        let romSize = max(0, launch.size ?? 0)
        let isZipped = (launch.file?.lowercased().hasSuffix(".zip") == true) && !core.keepZip
        let neededBytes = (isZipped ? romSize * 3 : romSize) + (64 << 20)
        try makeRoom(forBytes: neededBytes)

        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        let finalGameURL: URL

        if core.keepZip {
            // Arcade / Neo Geo: keep set ZIP intact + download BIOS & parent placeholder zips side by side
            let setName = (romRel as NSString).lastPathComponent
            let setURL = gameDir.appendingPathComponent(setName)
            guard let fullURL = RetroAPIClient.shared.resolveURL(romRel) else {
                throw RetroAPIError.invalidURL(romRel)
            }
            try await fetchIfNeeded(url: fullURL.absoluteString, to: setURL, expectedSize: -1, label: "Đang tải \(launch.title)", onProgress: onProgress)

            if let extFiles = launch.externalFiles {
                for (name, rel) in extFiles {
                    let cleanName = name.hasPrefix("/") ? String(name.dropFirst()) : name
                    let target = gameDir.appendingPathComponent(cleanName)
                    if let extURL = RetroAPIClient.shared.resolveURL(rel) {
                        try await fetchIfNeeded(url: extURL.absoluteString, to: target, expectedSize: -1, label: "Đang tải BIOS \(cleanName)", onProgress: onProgress)
                    }
                }
            }
            finalGameURL = setURL
        } else if let discs = launch.discs, !discs.isEmpty {
            // Multi-disc PS1: download & unpack every disc, then build .m3u playlist
            var discRelPaths: [String] = []
            for (idx, disc) in discs.enumerated() {
                let rawFile = gameDir.appendingPathComponent(disc.f)
                let discRelURL = "rom/\(sys)/\(URLQueryEncoder.encode(disc.f))"
                guard let fullURL = RetroAPIClient.shared.resolveURL(discRelURL) else { continue }
                try await fetchIfNeeded(
                    url: fullURL.absoluteString,
                    to: rawFile,
                    expectedSize: -1,
                    label: "Đang tải đĩa \(idx + 1)/\(discs.count)",
                    onProgress: onProgress
                )
                let unpacked = try unpackIfZip(sys: sys, rawFile: rawFile, parentDir: gameDir)
                let rel = unpacked.path.replacingOccurrences(of: gameDir.path + "/", with: "")
                discRelPaths.append(rel)
            }
            let m3u = gameDir.appendingPathComponent("\(launch.key ?? "game").m3u")
            try (discRelPaths.joined(separator: "\n") + "\n").write(to: m3u, atomically: true, encoding: .utf8)
            finalGameURL = m3u
        } else {
            let fileName = (launch.file?.isEmpty == false ? launch.file! : (romRel as NSString).lastPathComponent)
            let rawFile = gameDir.appendingPathComponent(fileName)
            guard let fullURL = RetroAPIClient.shared.resolveURL(romRel) else {
                throw RetroAPIError.invalidURL(romRel)
            }
            try await fetchIfNeeded(
                url: fullURL.absoluteString,
                to: rawFile,
                expectedSize: launch.size ?? -1,
                label: "Đang tải \(launch.title)",
                onProgress: onProgress
            )
            onProgress("Đang giải nén \(launch.title)…", -1, -1)
            finalGameURL = try unpackIfZip(sys: sys, rawFile: rawFile, parentDir: gameDir)
        }

        let relMarker = finalGameURL.path.replacingOccurrences(of: gameDir.path + "/", with: "")
        try relMarker.write(to: okMarker, atomically: true, encoding: .utf8)
        return finalGameURL
    }

    private func fetchIfNeeded(
        url: String,
        to dest: URL,
        expectedSize: Int64,
        label: String,
        onProgress: @escaping @Sendable (String, Int64, Int64) -> Void
    ) async throws {
        if fm.fileExists(atPath: dest.path) {
            let attrs = try? fm.attributesOfItem(atPath: dest.path)
            let existing = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            if expectedSize <= 0 || existing == expectedSize {
                return
            }
        }
        onProgress(label, 0, expectedSize)
        try await RetroAPIClient.shared.downloadFile(from: url, to: dest, expectedSize: expectedSize) { done, total in
            onProgress(label, done, total)
        }
    }

    private func unpackIfZip(sys: String, rawFile: URL, parentDir: URL) throws -> URL {
        guard rawFile.pathExtension.lowercased() == "zip" else { return rawFile }
        let outDir = parentDir.appendingPathComponent(rawFile.deletingPathExtension().lastPathComponent, isDirectory: true)
        let files = try ZipExtractor.extract(zipURL: rawFile, to: outDir, flatten: true)
        try? fm.removeItem(at: rawFile)

        let want = preferredExts[sys] ?? []
        var best: URL?
        var bestRank = Int.max
        var bestSize: Int64 = -1

        for f in files {
            let ext = f.pathExtension.lowercased()
            let rank = want.firstIndex(of: ext) ?? 100
            let sz = ((try? fm.attributesOfItem(atPath: f.path)[.size]) as? NSNumber)?.int64Value ?? 0
            if rank < bestRank || (rank == bestRank && sz > bestSize) {
                best = f
                bestRank = rank
                bestSize = sz
            }
        }
        guard let picked = best else {
            throw NSError(domain: "RomCache", code: 2, userInfo: [NSLocalizedDescriptionKey: "Không tìm thấy ROM bên trong \(rawFile.lastPathComponent)"])
        }
        return picked
    }

    // MARK: - Cache Size & LRU Eviction

    func currentSizeBytes() -> Int64 {
        directorySize(romsRoot)
    }

    func freeSpaceBytes() -> Int64 {
        let vals = try? romsRoot.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return Int64(vals?.volumeAvailableCapacity ?? 0)
    }

    func clearRoms() {
        try? fm.removeItem(at: romsRoot)
        try? fm.createDirectory(at: romsRoot, withIntermediateDirectories: true)
    }

    private func makeRoom(forBytes need: Int64) throws {
        let limit = Int64(ServerConfig.shared.romCacheGB) << 30
        let reserve: Int64 = 400 << 20

        var total = currentSizeBytes()
        if total + need <= limit && freeSpaceBytes() > need + reserve { return }

        // Gather all cached game folders sorted oldest-used first
        var entries: [(url: URL, date: Date, size: Int64)] = []
        if let sysDirs = try? fm.contentsOfDirectory(at: romsRoot, includingPropertiesForKeys: nil) {
            for sDir in sysDirs {
                if let gDirs = try? fm.contentsOfDirectory(at: sDir, includingPropertiesForKeys: [.contentModificationDateKey]) {
                    for gDir in gDirs {
                        let ok = gDir.appendingPathComponent(".ok")
                        let dt = ((try? fm.attributesOfItem(atPath: ok.path)[.modificationDate]) as? Date)
                            ?? ((try? fm.attributesOfItem(atPath: gDir.path)[.modificationDate]) as? Date)
                            ?? Date.distantPast
                        entries.append((gDir, dt, directorySize(gDir)))
                    }
                }
            }
        }
        entries.sort { $0.date < $1.date }

        for item in entries {
            if total + need <= limit && freeSpaceBytes() > need + reserve { break }
            try? fm.removeItem(at: item.url)
            total = max(0, total - item.size)
        }

        let avail = freeSpaceBytes()
        if avail < need + reserve {
            throw NSError(
                domain: "RomCache",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Apple TV không đủ chỗ trống cho game này (cần \(RetroFormat.fileSize(need)), còn \(RetroFormat.fileSize(max(0, avail - reserve))))."]
            )
        }
    }

    private func directorySize(_ dir: URL) -> Int64 {
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true {
                total += Int64(v.fileSize ?? 0)
            }
        }
        return total
    }
}
