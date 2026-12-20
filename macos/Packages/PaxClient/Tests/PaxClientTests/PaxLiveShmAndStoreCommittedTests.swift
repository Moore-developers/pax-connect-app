import Foundation
import Testing

@testable import PaxClient

@Suite("Stage 3 live.shm Seqlock & 16B StoreCommitted ABI")
struct PaxLiveShmAndStoreCommittedTests {
  @Test("engine.sock and pax-engine.sock bypass -frame.sock suffix")
  func engineSocketPassthrough() {
    #expect(
      PaxFrameClient.frameSocketPath(from: "/private/var/run/pax-engine.sock")
        == "/private/var/run/pax-engine.sock")
    #expect(
      PaxFrameClient.frameSocketPath(from: "/tmp/demo/run/engine.sock")
        == "/tmp/demo/run/engine.sock")
    #expect(
      PaxFrameClient.frameSocketPath(from: "/tmp/demo/run/paxd.sock")
        == "/tmp/demo/run/paxd-frame.sock")
  }

  @Test("16-byte big-endian StoreCommitted decode matches Go EncodeStoreCommitted")
  func decodeStoreCommitted() {
    let mask: UInt32 = PaxStoreDomainMask.traffic | PaxStoreDomainMask.logs
    let rev: UInt64 = 0x0102_0304_0506_0708
    var bytes = [UInt8](repeating: 0, count: 16)
    bytes[0] = UInt8((mask >> 24) & 0xff)
    bytes[1] = UInt8((mask >> 16) & 0xff)
    bytes[2] = UInt8((mask >> 8) & 0xff)
    bytes[3] = UInt8(mask & 0xff)
    for i in 0..<8 {
      bytes[8 + i] = UInt8((rev >> UInt64((7 - i) * 8)) & 0xff)
    }
    let decoded = PaxStoreDomainMask.decode(Data(bytes))
    #expect(decoded?.mask == mask)
    #expect(decoded?.revision == rev)
    #expect(PaxStoreDomainMask.decode(Data([1, 2, 3])) == nil)
  }

  @Test("PaxLiveShmReader reads Go-formatted 4KB Seqlock page zero-copy")
  func liveShmRoundTrip() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-shm-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let shmURL = dir.appendingPathComponent("live.shm")
    var page = Data(count: PaxLiveShmReader.pageSize)
    page.withUnsafeMutableBytes { raw in
      let base = raw.baseAddress!
      base.storeBytes(of: PaxLiveShmReader.magic.littleEndian, toByteOffset: 0, as: UInt64.self)
      base.storeBytes(of: UInt64(4).littleEndian, toByteOffset: 8, as: UInt64.self)  // even seq
      base.storeBytes(of: UInt64(1_760_000_000_123).littleEndian, toByteOffset: 16, as: UInt64.self)
      base.storeBytes(of: UInt32(2).littleEndian, toByteOffset: 24, as: UInt32.self)  // STARTED
      base.storeBytes(of: UInt32(1).littleEndian, toByteOffset: 28, as: UInt32.self)  // connsKnown
      base.storeBytes(of: UInt64(19).littleEndian, toByteOffset: 48, as: UInt64.self)  // activeConns
      base.storeBytes(of: UInt32(1).littleEndian, toByteOffset: 56, as: UInt32.self)  // 1 route
      base.storeBytes(of: UInt64(1024).littleEndian, toByteOffset: 64, as: UInt64.self)
      base.storeBytes(of: UInt64(8192).littleEndian, toByteOffset: 72, as: UInt64.self)
      base.storeBytes(of: UInt64(512).littleEndian, toByteOffset: 112, as: UInt64.self)
      base.storeBytes(of: UInt64(4096).littleEndian, toByteOffset: 120, as: UInt64.self)
      // Route slot 0 at offset 128
      base.storeBytes(of: UInt64(777).littleEndian, toByteOffset: 128 + 8, as: UInt64.self)
      base.storeBytes(of: UInt64(999).littleEndian, toByteOffset: 128 + 16, as: UInt64.self)
      base.storeBytes(of: UInt32(42).littleEndian, toByteOffset: 128 + 24, as: UInt32.self)
      let tag = Array("route-jp".utf8)
      for (idx, b) in tag.enumerated() {
        base.storeBytes(of: b, toByteOffset: 128 + 32 + idx, as: UInt8.self)
      }
    }
    try page.write(to: shmURL)

    let reader = PaxLiveShmReader(path: shmURL.path)
    defer { reader.close() }
    let snap = try #require(reader.read())
    #expect(snap.isRunning)
    #expect(snap.connsKnown)
    #expect(snap.activeConns == 19)
    #expect(snap.uploadTotal == 1024)
    #expect(snap.downloadTotal == 8192)
    #expect(snap.uploadBps == 512)
    #expect(snap.downloadBps == 4096)
    #expect(snap.routes.count == 1)
    #expect(snap.routes[0].tag == "route-jp")
    #expect(snap.routes[0].rttMs == 42)
  }
}
