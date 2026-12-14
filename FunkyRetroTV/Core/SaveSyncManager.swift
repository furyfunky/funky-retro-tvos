import Foundation
import UIKit

/// Apple TV save-state slot naming (`atv-auto`, `atv1`...`atv9`) so 64-bit arm64 tvOS states
/// never collide with 32-bit Web (`auto`, `1`...`9`) or Android TV (`tv-auto`, `tv1`...`tv9`) states.
struct SaveSlots {
    let auto: String
    let manual: [String]
    var all: [String] { [auto] + manual }

    static let appleTV = SaveSlots(auto: "atv-auto", manual: (1...9).map { "atv\($0)" })

    func label(for slot: String) -> String {
        if slot == auto || slot.hasSuffix("auto") { return "Tự lưu" }
        let num = slot.replacingOccurrences(of: "atv", with: "").replacingOccurrences(of: "tv", with: "")
        return "Ô \(num)"
    }
}

protocol GameSaveSyncProtocol: AnyObject {
    var saveId: String { get }
    var slots: SaveSlots { get }
    var isBundled: Bool { get }
    var readOnly: Bool { get }
    var dirty: Bool { get }
    var lastError: String? { get }
    var lastUploadAt: Date? { get }
    var usingLocalStateFallback: Bool { get }

    func pullInitialSRAM() async throws -> Data?
    func afterBoot(currentSRAM: Data?) -> String?
    @discardableResult func pushSRAM(currentSRAM: Data?, reason: String) async -> Bool
    func checkStateSlotSupport() async -> Bool
    func putState(slot: String, raw: Data, coreName: String, jpeg: Data?) async throws
    func getState(slot: String) async throws -> Data
    func fetchStateMetadata() async -> [String: RetroStateMeta]
    func notifyPlayed(title: String, launchQuery: String, thumb: String?) async
    func closeSession() async
}

// MARK: - Standard Retro Arcade NAS Save Sync (100% shared SRAM with Web / Phone / Android TV)

final class RetroSaveSync: GameSaveSyncProtocol {
    let sys: String
    let launch: RetroLaunchInfo
    let savesDir: URL
    let slots = SaveSlots.appleTV

    var saveId: String { launch.saveId }
    private var sramId: String { launch.effectiveSramId }
    private var saveFolder: String? { launch.saveFolder }
    private var saveMatch: String { launch.saveMatch ?? "" }
    private var ownSaveFile: URL?

    var isBundled: Bool { saveFolder != nil || ownSaveFile != nil }
    private(set) var readOnly = false
    private(set) var dirty = false
    private(set) var lastError: String?
    private(set) var lastUploadAt: Date?
    private(set) var usingLocalStateFallback = false

    private var rev: Int = 0
    private var lastHash: String?
    private var blankHash: String?
    private var serverBytes: Data?
    private var isPushing = false

    init(sys: String, launch: RetroLaunchInfo, savesDir: URL, ownSaveFile: URL? = nil) {
        self.sys = sys
        self.launch = launch
        self.savesDir = savesDir
        self.ownSaveFile = ownSaveFile
    }

    private var base: String { RetroAPIClient.shared.baseURL }
    private var pspSaveDataDir: URL { savesDir.appendingPathComponent("PSP/SAVEDATA", isDirectory: true) }

    func pullInitialSRAM() async throws -> Data? {
        guard launch.saves?.sram != nil else { return nil }
        let url = "\(base)/api/sram/\(sys)/\(URLQueryEncoder.encode(sramId))"
        let (body, resp) = try await RetroAPIClient.shared.getBytesWithHeaders(url)
        if resp.statusCode == 404 { return nil }
        guard (200...299).contains(resp.statusCode) else {
            throw RetroAPIError.httpStatus(resp.statusCode, "Không lấy được SRAM")
        }
        if let xrev = resp.value(forHTTPHeaderField: "X-Rev"), let parsed = Int(xrev) {
            rev = parsed
        } else {
            rev = launch.saves?.sram?.rev ?? 0
        }

        if saveFolder != nil {
            if let json = DataCodec.gzipDecompress(body) {
                try writePSPBundle(json)
                lastHash = DataCodec.sha1Hex(json)
            }
            return nil
        }

        if let own = ownSaveFile {
            try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: own, options: .atomic)
            lastHash = DataCodec.sha1Hex(body)
            return nil
        }

        serverBytes = body
        lastHash = DataCodec.sha1Hex(body)
        return body
    }

    func afterBoot(currentSRAM: Data?) -> String? {
        if saveFolder != nil {
            if lastHash == nil, let b = readPSPBundle() { blankHash = DataCodec.sha1Hex(b) }
            return nil
        }
        if ownSaveFile != nil {
            if lastHash == nil, let own = resolveOwnSaveFile(), let d = try? Data(contentsOf: own) {
                blankHash = DataCodec.sha1Hex(d)
            }
            return nil
        }
        guard let currentSRAM, !currentSRAM.isEmpty else { return nil }
        if let server = serverBytes, server.count != currentSRAM.count {
            readOnly = true
            return "Save trên NAS (\(server.count) B) khác kích thước với core Apple TV (\(currentSRAM.count) B): sẽ không ghi đè."
        }
        if serverBytes == nil {
            blankHash = DataCodec.sha1Hex(currentSRAM)
        }
        return nil
    }

    @discardableResult
    func pushSRAM(currentSRAM: Data?, reason: String) async -> Bool {
        if readOnly || isPushing { return false }
        isPushing = true
        defer { isPushing = false }
        let data: Data?
        if saveFolder != nil {
            data = readPSPBundle()
        } else if ownSaveFile != nil {
            data = resolveOwnSaveFile().flatMap { try? Data(contentsOf: $0) }
        } else {
            data = currentSRAM
        }
        guard let payload = data, !payload.isEmpty else { return false }

        let h = DataCodec.sha1Hex(payload)
        if h == lastHash { dirty = false; return false }
        if lastHash == nil && h == blankHash { return false }

        dirty = true
        do {
            let body: Data
            let extParam: String
            if saveFolder != nil {
                guard let gz = DataCodec.gzipCompress(payload) else { return false }
                body = gz
                extParam = "&ext=bundle"
            } else {
                body = payload
                extParam = ""
            }
            let url = "\(base)/api/sram/\(sys)/\(URLQueryEncoder.encode(sramId))?base=\(rev)\(extParam)&saveId=\(URLQueryEncoder.encode(saveId))&client=atv"
            let (respData, _) = try await RetroAPIClient.shared.sendRequest(url, method: "PUT", body: body, contentType: "application/octet-stream")
            if let meta = try? JSONDecoder().decode(RetroSramMeta.self, from: respData), let r = meta.rev {
                rev = r
            }
            lastHash = h
            dirty = false
            lastError = nil
            lastUploadAt = Date()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func checkStateSlotSupport() async -> Bool {
        let code = await RetroAPIClient.shared.headStatus("\(base)/api/state/\(sys)/\(URLQueryEncoder.encode(saveId))/\(slots.auto)")
        if code == 400 {
            usingLocalStateFallback = true
        }
        return true
    }

    func putState(slot: String, raw: Data, coreName: String, jpeg: Data?) async throws {
        let wrapped = RaStateContainer.wrap(raw)
        guard let gz = DataCodec.gzipCompress(wrapped) else {
            throw NSError(domain: "SaveSync", code: 1, userInfo: [NSLocalizedDescriptionKey: "Không nén được trạng thái."])
        }

        if usingLocalStateFallback {
            try saveLocalState(slot: slot, gz: gz, rawSize: wrapped.count, coreName: coreName, jpeg: jpeg)
            return
        }

        let url = "\(base)/api/state/\(sys)/\(URLQueryEncoder.encode(saveId))/\(slot)"
        let tag = URLQueryEncoder.encode("\(coreName)@atv")
        _ = try await RetroAPIClient.shared.sendRequest("\(url)?raw=\(wrapped.count)&core=\(tag)", method: "PUT", body: gz, contentType: "application/gzip")
        if let jpeg {
            _ = try? await RetroAPIClient.shared.sendRequest("\(url)/shot", method: "PUT", body: jpeg, contentType: "image/jpeg")
        }
    }

    func getState(slot: String) async throws -> Data {
        let gzData: Data
        if usingLocalStateFallback {
            let file = localSlotURL(slot: slot, ext: "gz")
            gzData = try Data(contentsOf: file)
        } else {
            let url = "\(base)/api/state/\(sys)/\(URLQueryEncoder.encode(saveId))/\(slot)"
            let (data, resp) = try await RetroAPIClient.shared.getBytesWithHeaders(url)
            guard (200...299).contains(resp.statusCode) else {
                throw RetroAPIError.httpStatus(resp.statusCode, "Không tải được ô lưu")
            }
            gzData = data
        }
        guard let raw = DataCodec.gzipDecompress(gzData) else {
            throw NSError(domain: "SaveSync", code: 2, userInfo: [NSLocalizedDescriptionKey: "File trạng thái gzip bị hỏng."])
        }
        return try RaStateContainer.extractMem(raw)
    }

    func fetchStateMetadata() async -> [String: RetroStateMeta] {
        if usingLocalStateFallback {
            return loadLocalStateMeta()
        }
        let summary = try? await RetroAPIClient.shared.fetchSaves(sys: sys, saveId: saveId, sramId: sramId)
        return summary?.states ?? [:]
    }

    func notifyPlayed(title: String, launchQuery: String, thumb: String?) async {
        await RetroAPIClient.shared.postPlayed(sys: sys, saveId: saveId, title: title, launch: launchQuery, thumb: thumb)
    }

    func closeSession() async {}

    // MARK: - melonDS own .sav helper

    private func resolveOwnSaveFile() -> URL? {
        guard let f = ownSaveFile else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: f.path) { return f }
        if let list = try? fm.contentsOfDirectory(at: savesDir, includingPropertiesForKeys: nil) {
            let savs = list.filter { $0.pathExtension.lowercased() == "sav" }
            if savs.count == 1 {
                ownSaveFile = savs[0]
                return savs[0]
            }
        }
        return nil
    }

    // MARK: - PSP SAVEDATA JSON Bundle (byte-compatible with EmulatorJS & Android TV)

    private struct PSPBundle: Codable {
        let v: Int
        let folder: String
        let files: [String: String]
    }

    private func writePSPBundle(_ jsonData: Data) throws {
        guard let bundle = try? JSONDecoder().decode(PSPBundle.self, from: jsonData) else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: pspSaveDataDir, withIntermediateDirectories: true)
        for (rel, b64) in bundle.files {
            let clean = rel.split(separator: "/").filter { $0 != ".." && $0 != "." }.joined(separator: "/")
            guard !clean.isEmpty, let bytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { continue }
            let target = pspSaveDataDir.appendingPathComponent(clean)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: target, options: .atomic)
        }
    }

    private func readPSPBundle() -> Data? {
        guard let folder = saveFolder else { return nil }
        let fm = FileManager.default
        guard fm.fileExists(atPath: pspSaveDataDir.path) else { return nil }
        var files: [String: String] = [:]

        func walk(_ dir: URL, isTop: Bool) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) else {
                return
            }
            for item in items {
                if isTop && !saveMatch.isEmpty && !item.lastPathComponent.hasPrefix(saveMatch) { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    walk(item, isTop: false)
                } else if let data = try? Data(contentsOf: item) {
                    let rel = item.path.replacingOccurrences(of: pspSaveDataDir.path + "/", with: "")
                    files[rel] = data.base64EncodedString()
                }
            }
        }
        walk(pspSaveDataDir, isTop: true)
        guard !files.isEmpty else { return nil }
        return try? JSONEncoder().encode(PSPBundle(v: 1, folder: folder, files: files))
    }

    // MARK: - Local fallback for older NAS without atv slots

    private func localGameDir() -> URL {
        let safe = String(DataCodec.sha1Hex(Data("\(sys)|\(saveId)".utf8)).prefix(20))
        return RomCacheManager.shared.localStatesRoot.appendingPathComponent(safe, isDirectory: true)
    }

    private func localSlotURL(slot: String, ext: String) -> URL {
        localGameDir().appendingPathComponent("state-\(slot).\(ext)")
    }

    private func saveLocalState(slot: String, gz: Data, rawSize: Int, coreName: String, jpeg: Data?) throws {
        let dir = localGameDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try gz.write(to: localSlotURL(slot: slot, ext: "gz"), options: .atomic)
        if let jpeg {
            try? jpeg.write(to: localSlotURL(slot: slot, ext: "jpg"), options: .atomic)
        }
        let iso = ISO8601DateFormatter().string(from: Date())
        let meta: [String: Any] = [
            "slot": slot, "size": gz.count, "rawSize": rawSize, "core": "\(coreName)@atv",
            "updatedAt": iso, "shot": jpeg != nil
        ]
        if let data = try? JSONSerialization.data(withJSONObject: meta) {
            try? data.write(to: localSlotURL(slot: slot, ext: "json"), options: .atomic)
        }
    }

    private func loadLocalStateMeta() -> [String: RetroStateMeta] {
        var out: [String: RetroStateMeta] = [:]
        for slot in slots.all {
            let url = localSlotURL(slot: slot, ext: "json")
            if let data = try? Data(contentsOf: url),
               let meta = try? JSONDecoder().decode(RetroStateMeta.self, from: data) {
                out[slot] = meta
            }
        }
        return out
    }
}

// MARK: - Pokémon Anime Version Save Sync (Play Lock + Heartbeat + Shared GBA Save)

final class PokemonSaveSync: GameSaveSyncProtocol {
    static let stateId = "pokemon-anime-tv"

    let pokemonBase: String
    let saveId = PokemonSaveSync.stateId
    let slots = SaveSlots.appleTV
    let isBundled = false

    private(set) var readOnly = false
    private(set) var dirty = false
    private(set) var lostLock = false
    private(set) var lastError: String?
    private(set) var lastUploadAt: Date?
    private(set) var sharedSavedAt: String?
    private(set) var usingLocalStateFallback = false

    private let sid = ServerConfig.shared.deviceId
    private let label = "Apple TV (\(UIDevice.current.model))"
    private var baseSha = ""
    private var lastHash: String?
    private var blankHash: String?
    private var holdHash: String?
    private var serverSize = -1

    init(pokemonBase: String) {
        self.pokemonBase = pokemonBase
    }

    private var stateBase: String {
        "\(RetroAPIClient.shared.baseURL)/api/state/gba/\(Self.stateId)"
    }

    func claimLock(takeover: Bool) async throws -> PokemonSessionResponse {
        var dict: [String: Any] = ["id": sid, "label": label]
        if takeover { dict["takeover"] = true }
        let body = try JSONSerialization.data(withJSONObject: dict)
        let (data, _) = try await RetroAPIClient.shared.sendRequest(
            "\(pokemonBase)/api/session",
            method: "POST",
            body: body,
            contentType: "application/json"
        )
        let resp = try JSONDecoder().decode(PokemonSessionResponse.self, from: data)
        if resp.owner != true, (lastUploadAt != nil || lastHash != nil) {
            lostLock = true
        }
        return resp
    }

    func heartbeat() async -> Bool {
        if lostLock { return false }
        do {
            let resp = try await claimLock(takeover: false)
            if resp.owner != true {
                lostLock = true
                readOnly = true
                lastError = "Thiết bị khác đã tiếp quản game"
                return false
            }
            return true
        } catch {
            return true // transient network hiccup; keep playing and retry next heartbeat
        }
    }

    func pullInitialSRAM() async throws -> Data? {
        let (data, resp) = try await RetroAPIClient.shared.getBytesWithHeaders(
            "\(pokemonBase)/api/save",
            headers: ["X-Session-Id": sid]
        )
        if resp.statusCode == 204 {
            baseSha = ""
            return nil
        }
        guard resp.statusCode == 200 else {
            throw RetroAPIError.httpStatus(resp.statusCode, "Không lấy được save chung Pokémon")
        }
        baseSha = resp.value(forHTTPHeaderField: "X-Save-Sha1") ?? DataCodec.sha1Hex(data)
        sharedSavedAt = resp.value(forHTTPHeaderField: "X-Save-Updated")
        lastHash = DataCodec.sha1Hex(data)
        serverSize = data.count
        return data
    }

    func afterBoot(currentSRAM: Data?) -> String? {
        guard let currentSRAM, !currentSRAM.isEmpty else { return nil }
        if serverSize > 0 && serverSize != currentSRAM.count {
            readOnly = true
            return "Save chung (\(serverSize) B) không khớp trình giả lập (\(currentSRAM.count) B): sẽ không ghi đè."
        }
        if serverSize < 0 {
            blankHash = DataCodec.sha1Hex(currentSRAM)
        }
        return nil
    }

    @discardableResult
    func pushSRAM(currentSRAM: Data?, reason: String) async -> Bool {
        if readOnly || lostLock { return false }
        guard let data = currentSRAM, !data.isEmpty else { return false }
        let h = DataCodec.sha1Hex(data)
        if h == lastHash { dirty = false; return false }
        if lastHash == nil && h == blankHash { return false }
        if let hold = holdHash {
            if h == hold { return false }
            holdHash = nil // player saved in-game after state load
        }
        dirty = true
        do {
            var req = URLRequest(url: URL(string: "\(pokemonBase)/api/save")!)
            req.httpMethod = "PUT"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.setValue(sid, forHTTPHeaderField: "X-Session-Id")
            req.setValue(baseSha, forHTTPHeaderField: "X-Save-Base")
            req.httpBody = data
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return false }
            switch http.statusCode {
            case 200:
                if let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] {
                    baseSha = (obj["sha1"] as? String) ?? h
                    if let upd = obj["updatedAt"] as? String, !upd.isEmpty { sharedSavedAt = upd }
                } else {
                    baseSha = h
                }
                lastHash = h
                dirty = false
                lastError = nil
                lastUploadAt = Date()
                return true
            case 409:
                lostLock = true; readOnly = true
                lastError = "Thiết bị khác đã tiếp quản game"
                return false
            case 412:
                readOnly = true
                lastError = "Save chung đã được thiết bị khác thay đổi"
                return false
            default:
                lastError = "HTTP \(http.statusCode)"
                return false
            }
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func afterStateLoad(currentSRAM: Data?) {
        holdHash = currentSRAM.map { DataCodec.sha1Hex($0) }
    }

    func isOlderThanShared(stateUpdatedAt: String?) -> Bool {
        guard let st = RetroFormat.parseISO(stateUpdatedAt),
              let sh = RetroFormat.parseISO(sharedSavedAt) else {
            return false
        }
        return st < sh
    }

    func checkStateSlotSupport() async -> Bool {
        let code = await RetroAPIClient.shared.headStatus("\(stateBase)/\(slots.auto)")
        if code == 400 { usingLocalStateFallback = true }
        return true
    }

    func putState(slot: String, raw: Data, coreName: String, jpeg: Data?) async throws {
        let wrapped = RaStateContainer.wrap(raw)
        guard let gz = DataCodec.gzipCompress(wrapped) else { return }
        let tag = URLQueryEncoder.encode("\(coreName)@pokemon-atv")
        _ = try await RetroAPIClient.shared.sendRequest("\(stateBase)/\(slot)?raw=\(wrapped.count)&core=\(tag)", method: "PUT", body: gz, contentType: "application/gzip")
        if let jpeg {
            _ = try? await RetroAPIClient.shared.sendRequest("\(stateBase)/\(slot)/shot", method: "PUT", body: jpeg, contentType: "image/jpeg")
        }
    }

    func getState(slot: String) async throws -> Data {
        let (gz, resp) = try await RetroAPIClient.shared.getBytesWithHeaders("\(stateBase)/\(slot)")
        guard (200...299).contains(resp.statusCode) else {
            throw RetroAPIError.httpStatus(resp.statusCode, "Không tải được trạng thái")
        }
        guard let raw = DataCodec.gzipDecompress(gz) else {
            throw NSError(domain: "PokemonSave", code: 1, userInfo: [NSLocalizedDescriptionKey: "File trạng thái gzip bị hỏng."])
        }
        return try RaStateContainer.extractMem(raw)
    }

    func fetchStateMetadata() async -> [String: RetroStateMeta] {
        let summary = try? await RetroAPIClient.shared.fetchSaves(sys: "gba", saveId: Self.stateId)
        return summary?.states ?? [:]
    }

    func notifyPlayed(title: String, launchQuery: String, thumb: String?) async {}

    func closeSession() async {
        _ = try? await RetroAPIClient.shared.sendRequest(
            "\(pokemonBase)/api/session?sid=\(URLQueryEncoder.encode(sid))",
            method: "DELETE",
            body: nil,
            headers: ["X-Session-Id": sid]
        )
    }
}
