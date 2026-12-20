import Foundation
import SQLite3

public struct PaxTrafficWindowTotals: Equatable, Sendable {
  public let upload: UInt64
  public let download: UInt64
  public let proxyUpload: UInt64
  public let proxyDownload: UInt64
  public let directUpload: UInt64
  public let directDownload: UInt64
  public let connections: UInt64
  public let failures: UInt64
  public let blockedCount: UInt64

  public init(
    upload: UInt64, download: UInt64, proxyUpload: UInt64, proxyDownload: UInt64,
    directUpload: UInt64, directDownload: UInt64, connections: UInt64, failures: UInt64,
    blockedCount: UInt64 = 0
  ) {
    self.upload = upload
    self.download = download
    self.proxyUpload = proxyUpload
    self.proxyDownload = proxyDownload
    self.directUpload = directUpload
    self.directDownload = directDownload
    self.connections = connections
    self.failures = failures
    self.blockedCount = blockedCount
  }
}

public struct PaxTrafficRankedObject: Equatable, Sendable {
  public let object: String
  public let name: String
  public let sourceKind: String
  public let direction: String
  public let upload: UInt64
  public let download: UInt64
  public let connections: UInt64
}

/// Direct read-only SQLite WAL reader for `history/traffic.db` (Pax Connect 2.0 M2 Batch 3).
/// Uses `traffic_1h` rollups for multi-day windows and `traffic_5m` for sub-day windows,
/// serving dashboard totals and top rankings directly from macOS page cache with zero RPC.
public final class PaxTrafficReadStore: Sendable {
  public static let shared = PaxTrafficReadStore()

  let reader: PaxSQLiteReader?
  let dbPath: String?

  public init(databaseURL: URL? = PaxTrafficReadStore.defaultURL()) {
    if let databaseURL {
      self.reader = PaxSQLiteReader(path: databaseURL.path)
      self.dbPath = databaseURL.path
    } else {
      self.reader = nil
      self.dbPath = nil
    }
  }

  public static func defaultURL() -> URL? {
    PaxDataDirectory.rootURL()?
      .appendingPathComponent("history", isDirectory: true)
      .appendingPathComponent("traffic.db", isDirectory: false)
  }

  public func shrinkMemory() async {
    await reader?.shrinkMemory()
  }

  public func close() async {
    await reader?.close()
  }

  /// Queries aggregate upload/download/proxy/direct totals over `[from, to)`.
  public func queryWindowTotals(from: Date, to: Date) async -> PaxTrafficWindowTotals? {
    guard let reader else { return nil }
    let fromMs = Int64((from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let toMs = Int64((to.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard toMs > fromMs else { return nil }
    let preferHourly = (toMs - fromMs) >= 24 * 3_600_000

    return (try? await reader.withDatabase { db in
      let table = Self.chooseTable(db, preferHourly: preferHourly)
      let sql = """
        SELECT
          direction,
          COALESCE(SUM(up_bytes), 0),
          COALESCE(SUM(down_bytes), 0),
          COALESCE(SUM(new_conns), 0),
          COALESCE(SUM(failures), 0)
        FROM \(table)
        WHERE bucket_ms >= ? AND bucket_ms < ? AND dimension = 'route'
        GROUP BY direction;
        """
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_int64(stmt, 1, fromMs)
      sqlite3_bind_int64(stmt, 2, toMs)

      var up: UInt64 = 0
      var down: UInt64 = 0
      var proxyUp: UInt64 = 0
      var proxyDown: UInt64 = 0
      var directUp: UInt64 = 0
      var directDown: UInt64 = 0
      var conns: UInt64 = 0
      var fails: UInt64 = 0
      var blocked: UInt64 = 0

      while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }
        let dir = PaxSQLiteColumn.string(stmt, 0)
        let u = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 1)))
        let d = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 2)))
        let c = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 3)))
        let f = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4)))
        up += u
        down += d
        conns += c
        fails += f
        if dir == "proxy" {
          proxyUp += u
          proxyDown += d
        } else if dir == "direct" {
          directUp += u
          directDown += d
        } else if dir == "blocked" {
          blocked += max(f, c)
        }
      }
      return PaxTrafficWindowTotals(
        upload: up,
        download: down,
        proxyUpload: proxyUp,
        proxyDownload: proxyDown,
        directUpload: directUp,
        directDownload: directDown,
        connections: conns,
        failures: fails,
        blockedCount: blocked
      )
    }) ?? nil
  }

  /// Queries top ranked objects (`application`, `domain`, `route`) by total bytes.
  public func queryTopObjects(
    dimension: String,
    from: Date,
    to: Date,
    direction: String = "all",
    limit: Int = 20
  ) async -> [PaxTrafficRankedObject]? {
    guard let reader else { return nil }
    let fromMs = Int64((from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let toMs = Int64((to.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard toMs > fromMs, limit > 0 else { return nil }
    let preferHourly = (toMs - fromMs) >= 24 * 3_600_000
    let filterDirection = (direction == "proxy" || direction == "direct") ? direction : nil
    let reclassifyProcess = (dimension == "application" || dimension == "system")

    return (try? await reader.withDatabase { db in
      let table = Self.chooseTable(db, preferHourly: preferHourly)
      let dirClause = filterDirection != nil ? " AND direction = ?" : ""
      let dimClause =
        reclassifyProcess ? "dimension IN ('application', 'system')" : "dimension = ?"
      let limitClause = reclassifyProcess ? "" : " LIMIT ?"
      let sql = """
        SELECT
          object,
          MAX(name),
          MAX(source_kind),
          MAX(direction),
          COALESCE(SUM(up_bytes), 0) AS u,
          COALESCE(SUM(down_bytes), 0) AS d,
          COALESCE(SUM(new_conns), 0)
        FROM \(table)
        WHERE bucket_ms >= ? AND bucket_ms < ? AND \(dimClause)\(dirClause)
        GROUP BY object
        ORDER BY (u + d) DESC, object ASC\(limitClause);
        """
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_int64(stmt, 1, fromMs)
      sqlite3_bind_int64(stmt, 2, toMs)
      var nextIdx: Int32 = 3
      if !reclassifyProcess {
        sqlite3_bind_text(
          stmt, nextIdx, dimension, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        nextIdx += 1
      }
      if let filterDirection {
        sqlite3_bind_text(
          stmt, nextIdx, filterDirection, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        nextIdx += 1
      }
      if !reclassifyProcess {
        sqlite3_bind_int64(stmt, nextIdx, Int64(limit))
      }

      if !reclassifyProcess {
        var out: [PaxTrafficRankedObject] = []
        out.reserveCapacity(min(limit, 64))
        while true {
          let rc = sqlite3_step(stmt)
          if rc == SQLITE_DONE { break }
          guard rc == SQLITE_ROW else { return nil }
          out.append(
            PaxTrafficRankedObject(
              object: PaxSQLiteColumn.string(stmt, 0),
              name: PaxSQLiteColumn.string(stmt, 1),
              sourceKind: PaxSQLiteColumn.string(stmt, 2),
              direction: PaxSQLiteColumn.string(stmt, 3),
              upload: UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4))),
              download: UInt64(max(0, PaxSQLiteColumn.int64(stmt, 5))),
              connections: UInt64(max(0, PaxSQLiteColumn.int64(stmt, 6)))
            ))
        }
        return out
      }

      var merged: [String: PaxTrafficRankedObject] = [:]
      let wantCategory: PaxProcessClassifier.Category =
        dimension == "application" ? .application : .system
      while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }
        let rawObj = PaxSQLiteColumn.string(stmt, 0)
        let rawName = PaxSQLiteColumn.string(stmt, 1)
        let rawKind = PaxSQLiteColumn.string(stmt, 2)
        let dir = PaxSQLiteColumn.string(stmt, 3)
        let up = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4)))
        let down = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 5)))
        let conns = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 6)))

        let cls = PaxProcessClassifier.classify(
          objectID: rawObj, displayName: rawName, sourceKind: rawKind)
        guard cls.category == wantCategory else { continue }
        if let existing = merged[cls.id] {
          merged[cls.id] = PaxTrafficRankedObject(
            object: cls.id,
            name: existing.name.isEmpty ? cls.name : existing.name,
            sourceKind: cls.kind.rawValue,
            direction: existing.direction == dir ? dir : "mixed",
            upload: existing.upload + up,
            download: existing.download + down,
            connections: existing.connections + conns
          )
        } else {
          merged[cls.id] = PaxTrafficRankedObject(
            object: cls.id,
            name: cls.name,
            sourceKind: cls.kind.rawValue,
            direction: dir,
            upload: up,
            download: down,
            connections: conns
          )
        }
      }
      return Array(
        merged.values.sorted { lhs, rhs in
          let lTotal = lhs.upload + lhs.download
          let rTotal = rhs.upload + rhs.download
          return lTotal == rTotal ? lhs.object < rhs.object : lTotal > rTotal
        }.prefix(limit))
    }) ?? nil
  }

  private static func chooseTable(_ db: OpaquePointer, preferHourly: Bool) -> String {
    guard preferHourly else { return "traffic_5m" }
    var stmt: OpaquePointer?
    let sql = "SELECT 1 FROM sqlite_master WHERE type='table' AND name='traffic_1h' LIMIT 1;"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      return "traffic_5m"
    }
    defer { sqlite3_finalize(stmt) }
    return sqlite3_step(stmt) == SQLITE_ROW ? "traffic_1h" : "traffic_5m"
  }
}
