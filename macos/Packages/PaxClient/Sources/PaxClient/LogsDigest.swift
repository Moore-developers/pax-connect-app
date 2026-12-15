import Foundation
import PaxProto
import zlib

public struct LogsDigestSlice: Sendable, Equatable {
  public var dimension: String
  public var objects: [HistoryObject]
  public var totalEvents: UInt64
  public var records: [LogRecord]
  public var recordTotal: UInt64
  public var nextCursor: String
  public var objectNextCursor: String

  public init(
    dimension: String = "",
    objects: [HistoryObject] = [],
    totalEvents: UInt64 = 0,
    records: [LogRecord] = [],
    recordTotal: UInt64 = 0,
    nextCursor: String = "",
    objectNextCursor: String = ""
  ) {
    self.dimension = dimension
    self.objects = objects
    self.totalEvents = totalEvents
    self.records = records
    self.recordTotal = recordTotal
    self.nextCursor = nextCursor
    self.objectNextCursor = objectNextCursor
  }

  init(_ v: Pax_V1_LogsDigestSlice) {
    self.init(
      dimension: v.dimension,
      objects: v.objects.map(HistoryObject.init),
      totalEvents: v.totalEvents,
      records: v.records.map(LogRecord.init),
      recordTotal: v.recordTotal,
      nextCursor: v.nextCursor,
      objectNextCursor: v.objectNextCursor
    )
  }
}

/// Stateless push-first materialized snapshot for LogsWorkbench default page 1.
/// Served directly from daemon's in-memory logsReadModel (0 SQLite reads, 0 read-token coupling).
public struct LogsDigest: Sendable, Equatable {
  public var epoch: UInt64
  public var asOf: Date
  public var from: Date
  public var hydrated: Bool
  public var logDeletionGeneration: UInt64
  public var summaryGeneration: String
  public var journalGeneration: String
  public var logsRevision: UInt64
  public var slices: [LogsDigestSlice]

  public init(
    epoch: UInt64 = 0,
    asOf: Date = Date(timeIntervalSince1970: 0),
    from: Date = Date(timeIntervalSince1970: 0),
    hydrated: Bool = false,
    logDeletionGeneration: UInt64 = 0,
    summaryGeneration: String = "",
    journalGeneration: String = "",
    logsRevision: UInt64 = 0,
    slices: [LogsDigestSlice] = []
  ) {
    self.epoch = epoch
    self.asOf = asOf
    self.from = from
    self.hydrated = hydrated
    self.logDeletionGeneration = logDeletionGeneration
    self.summaryGeneration = summaryGeneration
    self.journalGeneration = journalGeneration
    self.logsRevision = logsRevision
    self.slices = slices
  }

  init(_ v: Pax_V1_LogsDigest) {
    self.init(
      epoch: v.epoch,
      asOf: v.hasAsOf ? v.asOf.date : Date(timeIntervalSince1970: 0),
      from: v.hasFrom ? v.from.date : Date(timeIntervalSince1970: 0),
      hydrated: v.hydrated,
      logDeletionGeneration: v.logDeletionGeneration,
      summaryGeneration: v.summaryGeneration,
      journalGeneration: v.journalGeneration,
      logsRevision: v.logsRevision,
      slices: v.slices.map(LogsDigestSlice.init)
    )
  }

  public func slice(for dimension: String) -> LogsDigestSlice? {
    slices.first { $0.dimension == dimension }
  }
}

/// Zero-copy ~0.1ms mmap reader for `<PAX_DATA_DIR>/cache/logs.snap` (PAXLGS01 + CRC32).
public enum LogsSnapReader {
  private static let expectedMagic: UInt64 = 0x3130_5347_4C58_4150  // "PAXLGS01"
  private static let expectedVersion: UInt32 = 1
  private static let headerBytes = 20

  public static func defaultURL() -> URL? {
    if let custom = ProcessInfo.processInfo.environment["PAX_DATA_DIR"], !custom.isEmpty {
      return URL(fileURLWithPath: custom, isDirectory: true)
        .appendingPathComponent("cache", isDirectory: true)
        .appendingPathComponent("logs.snap", isDirectory: false)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Pax Connect", isDirectory: true)
      .appendingPathComponent("cache", isDirectory: true)
      .appendingPathComponent("logs.snap", isDirectory: false)
  }

  public static func load(from url: URL? = defaultURL()) -> LogsDigest? {
    guard let url,
      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
      data.count > headerBytes
    else { return nil }

    return data.withUnsafeBytes { raw -> LogsDigest? in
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

      let slice = Data(
        bytesNoCopy: UnsafeMutableRawPointer(mutating: payloadPtr), count: payloadLen,
        deallocator: .none)
      guard let pb = try? Pax_V1_LogsDigest(serializedBytes: slice) else { return nil }
      return LogsDigest(pb)
    }
  }
}
