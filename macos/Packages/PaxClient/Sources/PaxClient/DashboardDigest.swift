import Foundation
import PaxProto
import zlib

/// Stateless push-first materialized snapshot for P01 Dashboard overview.
/// Served directly from daemon's in-memory read model (0 SQLite reads, 0 read-token coupling).
public struct DashboardDigest: Sendable, Equatable {
  public var epoch: UInt64
  public var dayKey: String
  public var asOf: Date
  public var hydrated: Bool
  public var topApplications: [TrafficRow]
  public var topDomains: [TrafficRow]
  public var topSystems: [TrafficRow]
  public var recentOperations: [ProductLog]
  public var recentProblems: [ProductLog]
  public var monthUploadBytes: UInt64
  public var monthDownloadBytes: UInt64
  public var monthProxiedBytes: UInt64
  public var monthDirectBytes: UInt64
  public var monthBlockedCount: UInt64
  public var monthKnown: Bool
  public var todayUploadBytes: UInt64
  public var todayDownloadBytes: UInt64
  public var todayProxiedBytes: UInt64
  public var todayDirectBytes: UInt64
  public var todayBlockedCount: UInt64
  public var activeConnections: UInt32
  public var todayKnown: Bool
  public var unknownSource: TrafficRow?
  public var dnsSummary: TrafficRow?
  public var totalApplications: UInt64
  public var totalDomains: UInt64
  public var totalSystems: UInt64
  public var systemUpload: UInt64
  public var systemDownload: UInt64
  public var otherProcessUpload: UInt64
  public var otherProcessDownload: UInt64
  public var otherProcessConnections: UInt64

  public init(
    epoch: UInt64 = 0,
    dayKey: String = "",
    asOf: Date = Date(timeIntervalSince1970: 0),
    hydrated: Bool = false,
    topApplications: [TrafficRow] = [],
    topDomains: [TrafficRow] = [],
    topSystems: [TrafficRow] = [],
    recentOperations: [ProductLog] = [],
    recentProblems: [ProductLog] = [],
    monthUploadBytes: UInt64 = 0,
    monthDownloadBytes: UInt64 = 0,
    monthProxiedBytes: UInt64 = 0,
    monthDirectBytes: UInt64 = 0,
    monthBlockedCount: UInt64 = 0,
    monthKnown: Bool = false,
    todayUploadBytes: UInt64 = 0,
    todayDownloadBytes: UInt64 = 0,
    todayProxiedBytes: UInt64 = 0,
    todayDirectBytes: UInt64 = 0,
    todayBlockedCount: UInt64 = 0,
    activeConnections: UInt32 = 0,
    todayKnown: Bool = false,
    unknownSource: TrafficRow? = nil,
    dnsSummary: TrafficRow? = nil,
    totalApplications: UInt64 = 0,
    totalDomains: UInt64 = 0,
    totalSystems: UInt64 = 0,
    systemUpload: UInt64 = 0,
    systemDownload: UInt64 = 0,
    otherProcessUpload: UInt64 = 0,
    otherProcessDownload: UInt64 = 0,
    otherProcessConnections: UInt64 = 0
  ) {
    self.epoch = epoch
    self.dayKey = dayKey
    self.asOf = asOf
    self.hydrated = hydrated
    self.topApplications = topApplications
    self.topDomains = topDomains
    self.topSystems = topSystems
    self.recentOperations = recentOperations
    self.recentProblems = recentProblems
    self.monthUploadBytes = monthUploadBytes
    self.monthDownloadBytes = monthDownloadBytes
    self.monthProxiedBytes = monthProxiedBytes
    self.monthDirectBytes = monthDirectBytes
    self.monthBlockedCount = monthBlockedCount
    self.monthKnown = monthKnown
    self.todayUploadBytes = todayUploadBytes
    self.todayDownloadBytes = todayDownloadBytes
    self.todayProxiedBytes = todayProxiedBytes
    self.todayDirectBytes = todayDirectBytes
    self.todayBlockedCount = todayBlockedCount
    self.activeConnections = activeConnections
    self.todayKnown = todayKnown
    self.unknownSource = unknownSource
    self.dnsSummary = dnsSummary
    self.totalApplications = totalApplications
    self.totalDomains = totalDomains
    self.totalSystems = totalSystems
    self.systemUpload = systemUpload
    self.systemDownload = systemDownload
    self.otherProcessUpload = otherProcessUpload
    self.otherProcessDownload = otherProcessDownload
    self.otherProcessConnections = otherProcessConnections
  }

  init(_ v: Pax_V1_DashboardDigest) {
    self.init(
      epoch: v.epoch,
      dayKey: v.dayKey,
      asOf: v.hasAsOf ? v.asOf.date : Date(timeIntervalSince1970: 0),
      hydrated: v.hydrated,
      topApplications: v.topApplications.map(TrafficRow.init),
      topDomains: v.topDomains.map(TrafficRow.init),
      topSystems: v.topSystems.map(TrafficRow.init),
      recentOperations: v.recentOperations.map(ProductLog.init(proto:)),
      recentProblems: v.recentProblems.map(ProductLog.init(proto:)),
      monthUploadBytes: v.monthUploadBytes,
      monthDownloadBytes: v.monthDownloadBytes,
      monthProxiedBytes: v.monthProxiedBytes,
      monthDirectBytes: v.monthDirectBytes,
      monthBlockedCount: v.monthBlockedCount,
      monthKnown: v.monthKnown,
      todayUploadBytes: v.todayUploadBytes,
      todayDownloadBytes: v.todayDownloadBytes,
      todayProxiedBytes: v.todayProxiedBytes,
      todayDirectBytes: v.todayDirectBytes,
      todayBlockedCount: v.todayBlockedCount,
      activeConnections: v.activeConnections,
      todayKnown: v.todayKnown,
      unknownSource: v.hasUnknownSource ? TrafficRow(v.unknownSource) : nil,
      dnsSummary: v.hasDnsSummary ? TrafficRow(v.dnsSummary) : nil,
      totalApplications: v.totalApplications,
      totalDomains: v.totalDomains,
      totalSystems: v.totalSystems,
      systemUpload: v.systemUpload,
      systemDownload: v.systemDownload,
      otherProcessUpload: v.otherProcessUpload,
      otherProcessDownload: v.otherProcessDownload,
      otherProcessConnections: v.otherProcessConnections
    )
  }
}

/// Zero-copy ~0.1ms mmap reader for `<PAX_DATA_DIR>/cache/dashboard.snap` (PAXDSP01 + CRC32).
public enum DashboardSnapReader {
  private static let expectedMagic: UInt64 = 0x3130_5053_4458_4150  // "PAXDSP01"
  private static let expectedVersion: UInt32 = 1
  private static let headerBytes = 20

  public static func defaultURL() -> URL? {
    if let custom = ProcessInfo.processInfo.environment["PAX_DATA_DIR"], !custom.isEmpty {
      return URL(fileURLWithPath: custom, isDirectory: true)
        .appendingPathComponent("cache", isDirectory: true)
        .appendingPathComponent("dashboard.snap", isDirectory: false)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Pax Connect", isDirectory: true)
      .appendingPathComponent("cache", isDirectory: true)
      .appendingPathComponent("dashboard.snap", isDirectory: false)
  }

  public static func loadToday(from url: URL? = defaultURL()) -> DashboardDigest? {
    guard let url,
      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
      data.count > headerBytes
    else { return nil }

    return data.withUnsafeBytes { raw -> DashboardDigest? in
      let magic = raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian
      let version = raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian
      let wantCRC = raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian
      let payloadLen = Int(raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian)
      guard magic == expectedMagic, version == expectedVersion,
        payloadLen > 0, payloadLen == data.count - headerBytes
      else { return nil }

      guard let base = raw.baseAddress else { return nil }
      let payloadPtr = base.advanced(by: headerBytes).assumingMemoryBound(to: UInt8.self)
      let actualCRC = UInt32(zlib.crc32(0, payloadPtr, uInt(payloadLen)))
      guard actualCRC == wantCRC else { return nil }

      let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: payloadPtr), count: payloadLen, deallocator: .none)
      guard let pb = try? Pax_V1_DashboardDigest(serializedBytes: slice) else { return nil }
      let digest = DashboardDigest(pb)
      guard digest.asOf.timeIntervalSince1970 == 0 || Calendar.current.isDateInToday(digest.asOf)
      else { return nil }
      return digest
    }
  }
}
