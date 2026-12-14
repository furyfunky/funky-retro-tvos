import CryptoKit
import Foundation

// MARK: - SHA-1 & GZIP (via zlib.h in bridging header)

enum DataCodec {
    static func sha1Hex(_ data: Data) -> String {
        let digest = Insecure.SHA1.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func gzipCompress(_ input: Data) -> Data? {
        guard !input.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            MAX_MEM_LEVEL,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data(capacity: max(64, input.count / 2))
        let chunkSize = 65536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = input.withUnsafeBytes { srcBuf in
            guard let srcPtr = srcBuf.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: srcPtr)
            stream.avail_in = uInt(input.count)

            var status: Int32 = Z_OK
            repeat {
                chunk.withUnsafeMutableBufferPointer { dstBuf in
                    stream.next_out = dstBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let base = dstBuf.baseAddress {
                        output.append(base, count: produced)
                    }
                }
            } while status == Z_OK
            return status == Z_STREAM_END
        }
        return ok ? output : nil
    }

    static func gzipDecompress(_ input: Data) -> Data? {
        guard !input.isEmpty else { return Data() }
        return inflateData(input, windowBits: MAX_WBITS + 32)
    }

    static func rawDeflateDecompress(_ input: Data, expectedSize: Int = 0) -> Data? {
        guard !input.isEmpty else { return Data() }
        return inflateData(input, windowBits: -MAX_WBITS, expectedSize: expectedSize)
    }

    private static func inflateData(_ input: Data, windowBits: Int32, expectedSize: Int = 0) -> Data? {
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            windowBits,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data(capacity: expectedSize > 0 ? expectedSize : input.count * 2)
        let chunkSize = 65536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = input.withUnsafeBytes { srcBuf in
            guard let srcPtr = srcBuf.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: srcPtr)
            stream.avail_in = uInt(input.count)

            var status: Int32 = Z_OK
            repeat {
                chunk.withUnsafeMutableBufferPointer { dstBuf in
                    stream.next_out = dstBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let base = dstBuf.baseAddress {
                        output.append(base, count: produced)
                    }
                }
            } while status == Z_OK
            return status == Z_STREAM_END
        }
        return ok ? output : nil
    }
}

// MARK: - RetroArch RASTATE Container (100% compatible with retro-hub & Android TV)

enum RaStateContainer {
    private static let magic = Data("RASTATE\u{01}".utf8)

    static func wrap(_ raw: Data) -> Data {
        let pad = (8 - (raw.count % 8)) % 8
        var out = Data(capacity: raw.count + 32)
        out.append(magic)
        out.append(contentsOf: "MEM ".utf8)
        out.append(le32(UInt32(raw.count)))
        out.append(raw)
        if pad > 0 {
            out.append(Data(repeating: 0, count: pad))
        }
        out.append(contentsOf: "END ".utf8)
        out.append(le32(0))
        return out
    }

    static func extractMem(_ data: Data) throws -> Data {
        guard data.count >= 16, data.prefix(8) == magic else {
            return data
        }
        var offset = 8
        while offset + 8 <= data.count {
            let tagData = data[offset..<(offset + 4)]
            let tag = String(decoding: tagData, as: UTF8.self)
            let len = Int(readLE32(data, at: offset + 4))
            if tag == "MEM " {
                guard offset + 8 + len <= data.count else {
                    throw NSError(domain: "RaState", code: 1, userInfo: [NSLocalizedDescriptionKey: "RASTATE MEM bị cắt cụt"])
                }
                return Data(data[(offset + 8)..<(offset + 8 + len)])
            }
            if tag == "END " { break }
            offset = (offset + 8 + len + 7) & ~7
        }
        throw NSError(domain: "RaState", code: 2, userInfo: [NSLocalizedDescriptionKey: "File trạng thái thiếu khối MEM"])
    }

    private static func le32(_ v: UInt32) -> Data {
        var x = v.littleEndian
        return Data(bytes: &x, count: 4)
    }

    private static func readLE32(_ data: Data, at i: Int) -> UInt32 {
        let b0 = UInt32(data[i])
        let b1 = UInt32(data[i + 1]) << 8
        let b2 = UInt32(data[i + 2]) << 16
        let b3 = UInt32(data[i + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}

// MARK: - Zero-Dependency ZIP Extractor (STORED + DEFLATE via zlib)

enum ZipExtractor {
    enum ZipError: LocalizedError {
        case invalidArchive
        case unsupportedCompression(UInt16)
        case decompressFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidArchive: return "File ZIP ROM không hợp lệ hoặc bị hỏng."
            case .unsupportedCompression(let m): return "Kiểu nén ZIP không hỗ trợ (method \(m))."
            case .decompressFailed(let name): return "Không giải nén được \(name)."
            }
        }
    }

    /// Extracts all regular files from a ZIP archive into `destinationDir`.
    /// When `flatten == true`, subdirectories are collapsed so entries cannot escape `destinationDir`.
    static func extract(zipURL: URL, to destinationDir: URL, flatten: Bool) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let data = try Data(contentsOf: zipURL, options: .mappedIfSafe)
        guard data.count >= 22 else { throw ZipError.invalidArchive }

        // Locate End of Central Directory (PK\x05\x06) scanning backwards from end
        let searchMin = max(0, data.count - 65557)
        var eocdOffset = -1
        var idx = data.count - 22
        while idx >= searchMin {
            if data[idx] == 0x50 && data[idx + 1] == 0x4B && data[idx + 2] == 0x05 && data[idx + 3] == 0x06 {
                eocdOffset = idx
                break
            }
            idx -= 1
        }
        guard eocdOffset >= 0 else { throw ZipError.invalidArchive }

        let entryCount = Int(readU16(data, at: eocdOffset + 10))
        let cdOffset = Int(readU32(data, at: eocdOffset + 16))
        guard cdOffset >= 0 && cdOffset < data.count else { throw ZipError.invalidArchive }

        var extracted: [URL] = []
        var pos = cdOffset

        for _ in 0..<entryCount {
            guard pos + 46 <= data.count,
                  data[pos] == 0x50, data[pos + 1] == 0x4B,
                  data[pos + 2] == 0x01, data[pos + 3] == 0x02 else {
                break
            }

            let method = readU16(data, at: pos + 10)
            let compSize = Int(readU32(data, at: pos + 20))
            let uncompSize = Int(readU32(data, at: pos + 24))
            let nameLen = Int(readU16(data, at: pos + 28))
            let extraLen = Int(readU16(data, at: pos + 30))
            let commentLen = Int(readU16(data, at: pos + 32))
            let localHeaderOffset = Int(readU32(data, at: pos + 42))

            guard pos + 46 + nameLen <= data.count else { break }
            let rawName = String(decoding: data[(pos + 46)..<(pos + 46 + nameLen)], as: UTF8.self)
            pos += 46 + nameLen + extraLen + commentLen

            if rawName.hasSuffix("/") { continue }

            let targetURL: URL
            if flatten {
                let leaf = (rawName as NSString).lastPathComponent
                if leaf.isEmpty || leaf.hasPrefix(".") { continue }
                targetURL = destinationDir.appendingPathComponent(leaf, isDirectory: false)
            } else {
                let cleanRel = rawName
                    .split(separator: "/")
                    .filter { $0 != ".." && $0 != "." && !$0.isEmpty }
                    .joined(separator: "/")
                if cleanRel.isEmpty { continue }
                targetURL = destinationDir.appendingPathComponent(cleanRel, isDirectory: false)
                try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            }

            guard localHeaderOffset + 30 <= data.count,
                  data[localHeaderOffset] == 0x50, data[localHeaderOffset + 1] == 0x4B,
                  data[localHeaderOffset + 2] == 0x03, data[localHeaderOffset + 3] == 0x04 else {
                throw ZipError.invalidArchive
            }

            let lNameLen = Int(readU16(data, at: localHeaderOffset + 26))
            let lExtraLen = Int(readU16(data, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + lNameLen + lExtraLen
            let payloadEnd = payloadStart + compSize
            guard payloadEnd <= data.count else { throw ZipError.invalidArchive }

            switch method {
            case 0:
                let slice = data[payloadStart..<payloadEnd]
                try slice.write(to: targetURL, options: .atomic)
            case 8:
                try streamInflate(from: data, start: payloadStart, length: compSize, to: targetURL, entryName: rawName)
            default:
                throw ZipError.unsupportedCompression(method)
            }

            extracted.append(targetURL)
        }

        return extracted
    }

    private static func streamInflate(from data: Data, start: Int, length: Int, to targetURL: URL, entryName: String) throws {
        let fm = FileManager.default
        let tmpURL = targetURL.appendingPathExtension("part")
        if fm.fileExists(atPath: tmpURL.path) { try? fm.removeItem(at: tmpURL) }
        fm.createFile(atPath: tmpURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: tmpURL)
        defer { try? fh.close() }

        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw ZipError.decompressFailed(entryName)
        }
        defer { inflateEnd(&stream) }

        let outChunkSize = 65536
        var outChunk = [UInt8](repeating: 0, count: outChunkSize)
        var status: Int32 = Z_OK

        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: Bytef.self).baseAddress else {
                throw ZipError.decompressFailed(entryName)
            }
            var remaining = length
            var cursor = start
            while remaining > 0 || status == Z_OK {
                let step = min(remaining, 1 << 20)
                stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: cursor))
                stream.avail_in = uInt(step)
                cursor += step
                remaining -= step

                repeat {
                    outChunk.withUnsafeMutableBufferPointer { dstBuf in
                        stream.next_out = dstBuf.baseAddress
                        stream.avail_out = uInt(outChunkSize)
                        status = inflate(&stream, Z_NO_FLUSH)
                    }
                    let produced = outChunkSize - Int(stream.avail_out)
                    if produced > 0 {
                        try fh.write(contentsOf: outChunk.prefix(produced))
                    }
                } while stream.avail_out == 0 && status == Z_OK

                if status == Z_STREAM_END { break }
                if status != Z_OK && status != Z_BUF_ERROR {
                    throw ZipError.decompressFailed(entryName)
                }
                if remaining == 0 && stream.avail_in == 0 && status != Z_STREAM_END {
                    break
                }
            }
        }

        if fm.fileExists(atPath: targetURL.path) { try? fm.removeItem(at: targetURL) }
        try fm.moveItem(at: tmpURL, to: targetURL)
    }

    private static func readU16(_ d: Data, at i: Int) -> UInt16 {
        UInt16(d[i]) | (UInt16(d[i + 1]) << 8)
    }

    private static func readU32(_ d: Data, at i: Int) -> UInt32 {
        UInt32(d[i]) | (UInt32(d[i + 1]) << 8) | (UInt32(d[i + 2]) << 16) | (UInt32(d[i + 3]) << 24)
    }
}
