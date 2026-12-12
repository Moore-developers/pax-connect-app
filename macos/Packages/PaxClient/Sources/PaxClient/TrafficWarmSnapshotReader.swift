import Foundation
import PaxProto

/// 跨进程共享流量热快照（由 Go daemon `traffic_warm.go` 写入 `<PAX_DATA_DIR>/cache/traffic_warm.bin`）。
/// 打开 App 切到流量监控页时 ~80 μs 直接零拷贝读出今天的应用/域名/系统三维度首屏数据。
public struct TrafficWarmSnapshot: Sendable {
  public let logDeletionGeneration: UInt64
  public let dayStart: Date
  public let pages: [String: TrafficPage]

  public init(logDeletionGeneration: UInt64, dayStart: Date, pages: [String: TrafficPage]) {
    self.logDeletionGeneration = logDeletionGeneration
    self.dayStart = dayStart
    self.pages = pages
  }
}

public enum TrafficWarmSnapshotReader {
  private static let expectedMagic: UInt64 = 0x3130_5752_5458_4150  // "PAXTRW01"
  private static let expectedVersion: UInt32 = 1

  public static func defaultURL() -> URL? {
    if let custom = ProcessInfo.processInfo.environment["PAX_DATA_DIR"], !custom.isEmpty {
      return URL(fileURLWithPath: custom, isDirectory: true)
        .appendingPathComponent("cache", isDirectory: true)
        .appendingPathComponent("traffic_warm.bin", isDirectory: false)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Pax Connect", isDirectory: true)
      .appendingPathComponent("cache", isDirectory: true)
      .appendingPathComponent("traffic_warm.bin", isDirectory: false)
  }

  public static func loadToday(
    from url: URL? = defaultURL(), expectedGeneration: UInt64? = nil
  ) -> TrafficWarmSnapshot? {
    guard let url,
      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
      data.count >= 32
    else { return nil }

    return data.withUnsafeBytes { raw -> TrafficWarmSnapshot? in
      var offset = 0
      let magic = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
      offset += 8
      guard magic == expectedMagic else { return nil }

      let version = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
      offset += 4
      guard version == expectedVersion else { return nil }

      let generation = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
      offset += 8
      if let expectedGeneration, expectedGeneration != generation {
        return nil
      }

      let dayUnix = raw.loadUnaligned(fromByteOffset: offset, as: Int64.self).littleEndian
      offset += 8
      let dayStart = Date(timeIntervalSince1970: TimeInterval(dayUnix))
      guard Calendar.current.isDateInToday(dayStart) else { return nil }

      let count = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
      offset += 4
      guard count > 0, count <= 8 else { return nil }

      var pages: [String: TrafficPage] = [:]
      pages.reserveCapacity(count)
      for _ in 0..<count {
        guard offset + 2 <= data.count else { return nil }
        let dimLen = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian)
        offset += 2
        guard dimLen > 0, dimLen <= 64, offset + dimLen + 4 <= data.count else { return nil }
        let dimData = data.subdata(in: offset..<(offset + dimLen))
        offset += dimLen
        guard let dim = String(data: dimData, encoding: .utf8) else { return nil }

        let protoLen = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
        offset += 4
        guard protoLen > 0, protoLen <= 512 * 1024, offset + protoLen <= data.count else {
          return nil
        }
        let slice = data.subdata(in: offset..<(offset + protoLen))
        offset += protoLen
        guard let pbPage = try? Pax_V1_TrafficPage(serializedBytes: slice) else { continue }
        let page = TrafficPage(pbPage)
        if !page.items.isEmpty {
          pages[dim] = page
        }
      }
      guard !pages.isEmpty else { return nil }
      return TrafficWarmSnapshot(
        logDeletionGeneration: generation, dayStart: dayStart, pages: pages)
    }
  }
}
