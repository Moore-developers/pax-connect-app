import Foundation
import PaxProto
import SwiftProtobuf
import Testing
import zlib

@testable import PaxClient

@Suite("LogsDigest 与 DashboardDigest 跨端映射及零拷贝快照")
struct LogsDigestSnapTests {
  @Test("LogsSnapReader CRC32 零拷贝往返及篡改拦截")
  func logsSnapRoundTripAndCorruption() throws {
    var proto = Pax_V1_LogsDigest()
    proto.epoch = 9
    proto.hydrated = true
    proto.logDeletionGeneration = 4
    proto.summaryGeneration = "sum-x"
    proto.journalGeneration = "jrn-x"
    proto.logsRevision = 99
    var slice = Pax_V1_LogsDigestSlice()
    slice.dimension = "application"
    slice.totalEvents = 320
    slice.recordTotal = 320
    slice.nextCursor = "digest-more"
    var obj = Pax_V1_LogObject()
    obj.id = "com.apple.Safari"
    obj.name = "Safari"
    obj.symbol = "app"
    obj.count = 120
    slice.objects = [obj]
    var rec = Pax_V1_LogRecord()
    rec.recordID = "rec-1"
    rec.eventID = "evt-1"
    rec.title = "connected"
    slice.records = [rec]
    proto.slices = [slice]

    let payload = try proto.serializedData()
    var fileData = Data()
    var magic = UInt64(0x3130_5347_4C58_4150).littleEndian
    var version = UInt32(1).littleEndian
    var crc = payload.withUnsafeBytes { raw in
      UInt32(zlib.crc32(0, raw.baseAddress?.assumingMemoryBound(to: UInt8.self), uInt(payload.count))).littleEndian
    }
    var len = UInt32(payload.count).littleEndian
    withUnsafeBytes(of: &magic) { fileData.append(contentsOf: $0) }
    withUnsafeBytes(of: &version) { fileData.append(contentsOf: $0) }
    withUnsafeBytes(of: &crc) { fileData.append(contentsOf: $0) }
    withUnsafeBytes(of: &len) { fileData.append(contentsOf: $0) }
    fileData.append(payload)

    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("logs-snap-\(UUID().uuidString).snap")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try fileData.write(to: tmp)

    let loaded = LogsSnapReader.load(from: tmp)
    #expect(loaded?.epoch == 9)
    #expect(loaded?.hydrated == true)
    #expect(loaded?.logsRevision == 99)
    #expect(loaded?.slice(for: "application")?.recordTotal == 320)
    #expect(loaded?.slice(for: "application")?.objects.first?.name == "Safari")
    #expect(loaded?.slice(for: "application")?.records.first?.recordID == "rec-1")

    var corrupted = fileData
    corrupted[corrupted.count - 1] ^= 0xff
    try corrupted.write(to: tmp)
    #expect(LogsSnapReader.load(from: tmp) == nil)
  }

  @Test("DashboardDigest 映射保留流量监控总数、未知来源、DNS摘要与小计")
  func dashboardDigestTrafficFieldsMapping() {
    var proto = Pax_V1_DashboardDigest()
    proto.epoch = 5
    proto.hydrated = true
    proto.totalApplications = 42
    proto.totalDomains = 430
    proto.totalSystems = 18
    proto.systemUpload = 11
    proto.systemDownload = 22
    proto.otherProcessUpload = 33
    proto.otherProcessDownload = 44
    proto.otherProcessConnections = 55
    var unknown = Pax_V1_TrafficRow()
    unknown.id = "unknown"
    unknown.name = "Unknown"
    proto.unknownSource = unknown
    var dns = Pax_V1_TrafficRow()
    dns.id = "dns"
    dns.name = "DNS"
    proto.dnsSummary = dns

    let digest = DashboardDigest(proto)
    #expect(digest.totalApplications == 42)
    #expect(digest.totalDomains == 430)
    #expect(digest.totalSystems == 18)
    #expect(digest.unknownSource?.id == "unknown")
    #expect(digest.dnsSummary?.id == "dns")
    #expect(digest.systemUpload == 11)
    #expect(digest.otherProcessConnections == 55)
  }

  @Test("WatchEvent.logsDigest 映射为 DaemonEvent.logsDigest")
  func watchEventLogsDigestMapping() {
    var digest = Pax_V1_LogsDigest()
    digest.epoch = 3
    digest.hydrated = true
    var event = Pax_V1_WatchEvent()
    event.payload = .logsDigest(digest)
    guard case .logsDigest(let mapped)? = DaemonEvent(proto: event) else {
      Issue.record("expected .logsDigest")
      return
    }
    #expect(mapped.epoch == 3)
    #expect(mapped.hydrated == true)
  }
}
