import Foundation

// Standalone macOS QC unit tests for FunkyRetro's binary codecs (GZIP, RASTATE, ZIP STORED + DEFLATE).
// Compiled together with FunkyRetroTV/Core/ZipAndGzip.swift during CI before building the IPA.

func assertCheck(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("QC TEST FAILED: \(message)\n", stderr)
        exit(1)
    }
}

func runAllCodecTests() throws {
    print("Running FunkyRetro binary codec QC tests...")

    // 1. SHA-1 test vector ("abc")
    let sha = DataCodec.sha1Hex(Data("abc".utf8))
    assertCheck(sha == "a9993e364706816aba3e25717850c26c9cd0d89d", "SHA-1 mismatch: \(sha)")

    // 2. GZIP roundtrip (including large pseudo-random buffer)
    var sample = Data(capacity: 128 * 1024)
    for i in 0..<(128 * 1024) {
        sample.append(UInt8((i &* 31 &+ (i >> 5)) & 0xFF))
    }
    guard let gz = DataCodec.gzipCompress(sample) else {
        assertCheck(false, "gzipCompress returned nil"); return
    }
    assertCheck(gz.count >= 18 && gz[0] == 0x1F && gz[1] == 0x8B, "gzip header magic invalid")
    guard let gunz = DataCodec.gzipDecompress(gz) else {
        assertCheck(false, "gzipDecompress returned nil"); return
    }
    assertCheck(gunz == sample, "gzip roundtrip bytes mismatch")

    // 3. RASTATE wrap & extractMem (multiple alignment lengths 1..17 + large state)
    for len in [1, 3, 7, 8, 9, 15, 16, 17, 65537] {
        let raw = Data((0..<len).map { UInt8($0 & 0xFF) })
        let wrapped = RaStateContainer.wrap(raw)
        assertCheck(wrapped.prefix(8) == Data("RASTATE\u{01}".utf8), "RASTATE magic invalid")
        assertCheck(wrapped.count % 8 == 0, "RASTATE container not 8-byte aligned for len=\(len)")
        let extracted = try RaStateContainer.extractMem(wrapped)
        assertCheck(extracted == raw, "RASTATE roundtrip mismatch for len=\(len)")
    }

    // 4. Bare non-RASTATE passthrough
    let bare = Data([1, 2, 3, 4, 5, 6, 7, 8, 9])
    assertCheck(try RaStateContainer.extractMem(bare) == bare, "RASTATE bare passthrough failed")

    // 5. ZipExtractor test (using real system `zip` archive with both STORED and DEFLATE entries)
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("funkyretro-qc-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let srcDir = tmp.appendingPathComponent("src")
    try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
    var romBytes = Data(capacity: 256 * 1024)
    for i in 0..<(256 * 1024) {
        romBytes.append(UInt8((i &* 13 &+ 7) & 0xFF))
    }
    let romFile = srcDir.appendingPathComponent("Super Mario World.sfc")
    try romBytes.write(to: romFile)

    let zipURL = tmp.appendingPathComponent("test-deflate.zip")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    proc.currentDirectoryURL = srcDir
    proc.arguments = ["-q", zipURL.path, "Super Mario World.sfc"]
    try proc.run()
    proc.waitUntilExit()
    assertCheck(proc.terminationStatus == 0, "zip command failed")

    let outDir = tmp.appendingPathComponent("out-deflate")
    let extractedFiles = try ZipExtractor.extract(zipURL: zipURL, to: outDir, flatten: true)
    assertCheck(extractedFiles.count == 1, "Expected 1 extracted file, got \(extractedFiles.count)")
    let readBack = try Data(contentsOf: extractedFiles[0])
    assertCheck(readBack == romBytes, "DEFLATE ZIP extracted ROM bytes mismatch")

    // STORED (-0) test
    let zipStoredURL = tmp.appendingPathComponent("test-stored.zip")
    let proc0 = Process()
    proc0.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    proc0.currentDirectoryURL = srcDir
    proc0.arguments = ["-q", "-0", zipStoredURL.path, "Super Mario World.sfc"]
    try proc0.run()
    proc0.waitUntilExit()
    assertCheck(proc0.terminationStatus == 0, "zip -0 command failed")

    let outDir0 = tmp.appendingPathComponent("out-stored")
    let extracted0 = try ZipExtractor.extract(zipURL: zipStoredURL, to: outDir0, flatten: true)
    assertCheck(extracted0.count == 1, "Expected 1 STORED file, got \(extracted0.count)")
    let readBack0 = try Data(contentsOf: extracted0[0])
    assertCheck(readBack0 == romBytes, "STORED ZIP mismatch")

    print("ALL CODEC QC TESTS PASSED (SHA-1, GZIP, RASTATE, ZIP DEFLATE & STORED)!")
}

@main
struct QCCodecsRunner {
    static func main() {
        do {
            try runAllCodecTests()
        } catch {
            fputs("QC TEST EXCEPTION: \(error)\n", stderr)
            exit(1)
        }
    }
}
