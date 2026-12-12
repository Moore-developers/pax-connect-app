import CryptoKit
import Foundation
import PaxCore
import Testing

struct IconAtlasPerformanceTests {
  private static func writeGoCompatibleAtlas(
    path: String, generation: UInt64, seed0: UInt64, seed1: UInt64,
    host: String, state: UInt32, expiresUnix: UInt32, bgraPixel: (UInt8, UInt8, UInt8, UInt8)
  ) throws {
    let headerBytes = 16384
    let tableSlots = 2048
    let slotBytes = 32
    let tableBytes = tableSlots * slotBytes
    let arenaSlots = 1024
    let pixelBytes = 64 * 64 * 4
    let tableOffset = headerBytes
    let arenaOffset = headerBytes + tableBytes
    let totalBytes = arenaOffset + arenaSlots * pixelBytes

    var buf = Data(count: totalBytes)
    buf.withUnsafeMutableBytes { raw in
      // Header
      raw.storeBytes(of: UInt64(0x314E_4F43_4958_4150).littleEndian, toByteOffset: 0, as: UInt64.self)
      raw.storeBytes(of: UInt32(4).littleEndian, toByteOffset: 8, as: UInt32.self)
      raw.storeBytes(of: UInt32(tableSlots).littleEndian, toByteOffset: 12, as: UInt32.self)
      raw.storeBytes(of: UInt32(arenaSlots).littleEndian, toByteOffset: 16, as: UInt32.self)
      raw.storeBytes(of: UInt32(pixelBytes).littleEndian, toByteOffset: 20, as: UInt32.self)
      raw.storeBytes(of: generation.littleEndian, toByteOffset: 24, as: UInt64.self)
      raw.storeBytes(of: seed0.littleEndian, toByteOffset: 32, as: UInt64.self)
      raw.storeBytes(of: seed1.littleEndian, toByteOffset: 40, as: UInt64.self)
      raw.storeBytes(of: UInt32(1).littleEndian, toByteOffset: 48, as: UInt32.self)

      // Compute keyed SHA-256 identical to Go atlas.go
      var hasher = SHA256()
      var s0 = seed0.littleEndian
      var s1 = seed1.littleEndian
      withUnsafeBytes(of: &s0) { hasher.update(bufferPointer: $0) }
      withUnsafeBytes(of: &s1) { hasher.update(bufferPointer: $0) }
      hasher.update(data: Data(host.utf8))
      let digest = hasher.finalize()
      let (keyHi, keyLo): (UInt64, UInt64) = digest.withUnsafeBytes { d in
        (
          d.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian,
          d.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian
        )
      }

      let idx = Int(keyHi & UInt64(tableSlots - 1))
      let off = tableOffset + idx * slotBytes
      raw.storeBytes(of: UInt32(2).littleEndian, toByteOffset: off + 0, as: UInt32.self)  // even seq
      raw.storeBytes(of: state.littleEndian, toByteOffset: off + 4, as: UInt32.self)
      raw.storeBytes(of: keyHi.littleEndian, toByteOffset: off + 8, as: UInt64.self)
      raw.storeBytes(of: keyLo.littleEndian, toByteOffset: off + 16, as: UInt64.self)
      raw.storeBytes(of: expiresUnix.littleEndian, toByteOffset: off + 24, as: UInt32.self)
      raw.storeBytes(of: UInt32(0).littleEndian, toByteOffset: off + 28, as: UInt32.self)

      // Fill arena slot 0 with BGRA8
      if state == 1 {
        for p in stride(from: 0, to: pixelBytes, by: 4) {
          raw.storeBytes(of: bgraPixel.0, toByteOffset: arenaOffset + p + 0, as: UInt8.self)
          raw.storeBytes(of: bgraPixel.1, toByteOffset: arenaOffset + p + 1, as: UInt8.self)
          raw.storeBytes(of: bgraPixel.2, toByteOffset: arenaOffset + p + 2, as: UInt8.self)
          raw.storeBytes(of: bgraPixel.3, toByteOffset: arenaOffset + p + 3, as: UInt8.self)
        }
      }
    }
    try buf.write(to: URL(fileURLWithPath: path))
  }

  @Test func siteIconAtlasReaderReadsGoLayoutAndRespectsPrivacyGeneration() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let path = dir.appendingPathComponent("site_icons.atlas").path
    let future = UInt32(Date().timeIntervalSince1970 + 3600)
    try Self.writeGoCompatibleAtlas(
      path: path, generation: 7, seed0: 0x1122_3344_5566_7788, seed1: 0x8877_6655_4433_2211,
      host: "github.com", state: 1, expiresUnix: future, bgraPixel: (240, 120, 20, 255)
    )

    let reader = SiteIconAtlasReader(path: path)
    // Exact match + case/trailing dot normalization
    switch reader.lookup(host: "GITHUB.COM.", generation: 7) {
    case .ready(let cg, _):
      #expect(cg.width == 64)
      #expect(cg.height == 64)
    default:
      Issue.record("Expected ready hit from mmap atlas")
    }

    // Privacy generation mismatch must immediately miss
    switch reader.lookup(host: "github.com", generation: 8) {
    case .miss:
      break
    default:
      Issue.record("Expected miss on privacy generation mismatch")
    }

    // Measure 2,000 mmap lookups to confirm sub-microsecond / microsecond scale
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      for _ in 0..<2000 {
        _ = reader.lookup(host: "github.com", generation: 7)
      }
    }
    let avgMicros = Double(elapsed.components.attoseconds) / 1e12 / 2000.0
      + Double(elapsed.components.seconds) * 1e6 / 2000.0
    #expect(avgMicros < 50.0, "Expected fast mmap lookup, got \(avgMicros) us/op")
  }

  @Test func appIconAtlasRoundTripAndMTimeInvalidation() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let path = dir.appendingPathComponent("app_icons.atlas").path
    let atlas = AppIconAtlas(path: path)
    let pixels = Data(repeating: 0xAA, count: 64 * 64 * 4)
    atlas.store(key: "com.apple.Safari\u{0}Safari", mtime: 123456, bgra64: pixels)

    let hit = atlas.lookup(key: "com.apple.Safari\u{0}Safari", expectedMTime: 123456)
    #expect(hit?.width == 64)
    #expect(hit?.height == 64)

    // Stale mtime must miss
    let stale = atlas.lookup(key: "com.apple.Safari\u{0}Safari", expectedMTime: 999999)
    #expect(stale == nil)
  }

  @Test func domainCanonicalizerMapsCDNsSubdomainsAndRejectsPlaceholders() {
    #expect(DomainIconCanonicalizer.canonicalDomain(for: "mat1.gtimg.com") == "qq.com")
    #expect(DomainIconCanonicalizer.canonicalDomain(for: "xx.qq.com") == "qq.com")
    #expect(DomainIconCanonicalizer.canonicalDomain(for: "smtcdns.com") == "qq.com")
    #expect(DomainIconCanonicalizer.canonicalDomain(for: "qpic.cn") == "qq.com")
    #expect(DomainIconCanonicalizer.canonicalDomain(for: "vscode-cdn.net") == "visualstudio.com")
    #expect(DomainIconCanonicalizer.canonicalDomain(for: "api.a7s.ai") == "a7s.ai")
    #expect(DomainIconCanonicalizer.canonicalDomain(for: "仅记录 IP（域名未识别）") == nil)
    #expect(DomainIconCanonicalizer.canonicalDomain(for: "127.0.0.1") == nil)
  }
}
