import Foundation
import SQLite3

public struct PaxLogEventRow: Equatable, Sendable {
  public let eventID: String
  public let sequence: UInt64
  public let at: Date
  public let kind: String
  public let title: String
  public let level: String
  public let result: String
  public let application: String
  public let domain: String
  public let direction: String
  public let routeName: String
  public let upload: UInt64
  public let download: UInt64
}

public struct PaxLogObjectSummary: Equatable, Sendable {
  public let id: String
  public let key: String
  public let count: Int
  public let upload: UInt64
  public let download: UInt64
  public let latestAt: Date

  public init(
    id: String? = nil, key: String, count: Int, upload: UInt64, download: UInt64, latestAt: Date
  ) {
    self.id = id ?? key
    self.key = key
    self.count = count
    self.upload = upload
    self.download = download
    self.latestAt = latestAt
  }
}

/// Direct read-only SQLite WAL reader for `history/logs.db` (Pax Connect 2.0 M2 Batch 4A).
/// Reads recent 3h retained events and object summaries directly from `col_events` and
/// `col_identities` using covering index `col_events_at` with zero gRPC round-trips.
public final class PaxLogsReadStore: Sendable {
  public static let shared = PaxLogsReadStore()

  let reader: PaxSQLiteReader?

  public init(databaseURL: URL? = PaxLogsReadStore.defaultURL()) {
    if let databaseURL {
      self.reader = PaxSQLiteReader(path: databaseURL.path)
    } else {
      self.reader = nil
    }
  }

  public static func defaultURL() -> URL? {
    PaxDataDirectory.rootURL()?
      .appendingPathComponent("history", isDirectory: true)
      .appendingPathComponent("logs.db", isDirectory: false)
  }

  public func shrinkMemory() async {
    await reader?.shrinkMemory()
  }

  public func close() async {
    await reader?.close()
  }

  /// Queries recent log events in `[from, to)` ordered newest-first, optionally filtered
  /// by `dimension` (`application` / `domain` / `system`) and canonical `objectID`.
  public func queryRecentEvents(
    from: Date,
    to: Date,
    dimension: String? = nil,
    objectID: String? = nil,
    limit: Int = 50
  ) async -> [PaxLogEventRow]? {
    guard let reader else { return nil }
    let fromNs = Int64((from.timeIntervalSince1970 * 1_000_000_000).rounded(.towardZero))
    let toNs = Int64((to.timeIntervalSince1970 * 1_000_000_000).rounded(.towardZero))
    guard toNs > fromNs, limit > 0 else { return nil }
    let hasObjectFilter =
      dimension != nil && objectID != nil && !(objectID ?? "").isEmpty && objectID != "all"
    let sqlLimit = hasObjectFilter ? max(limit * 8, 400) : limit

    return (try? await reader.withDatabase { db in
      let sql = """
        SELECT
          e.event_id, e.seq, e.at_ns, e.kind, e.title, e.level, e.result,
          COALESCE(i.application, ''), COALESCE(i.domain, ''),
          COALESCE(i.direction, ''), COALESCE(i.route_name, ''),
          COALESCE(e.upload, 0), COALESCE(e.download, 0),
          COALESCE(i.application_id, ''), COALESCE(i.process, '')
        FROM col_events e
        LEFT JOIN col_identities i ON i.id = e.identity_id
        WHERE e.at_ns >= ? AND e.at_ns < ?
        ORDER BY e.at_ns DESC, e.seq DESC
        LIMIT ?;
        """
      var stmt: OpaquePointer?
      var hasExtendedIdentity = true
      if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
        hasExtendedIdentity = false
        let fallbackSQL = """
          SELECT
            e.event_id, e.seq, e.at_ns, e.kind, e.title, e.level, e.result,
            COALESCE(i.application, ''), COALESCE(i.domain, ''),
            COALESCE(i.direction, ''), COALESCE(i.route_name, ''),
            COALESCE(e.upload, 0), COALESCE(e.download, 0)
          FROM col_events e
          LEFT JOIN col_identities i ON i.id = e.identity_id
          WHERE e.at_ns >= ? AND e.at_ns < ?
          ORDER BY e.at_ns DESC, e.seq DESC
          LIMIT ?;
          """
        stmt = nil
        guard sqlite3_prepare_v2(db, fallbackSQL, -1, &stmt, nil) == SQLITE_OK else { return nil }
      }
      guard let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_int64(stmt, 1, fromNs)
      sqlite3_bind_int64(stmt, 2, toNs)
      sqlite3_bind_int64(stmt, 3, Int64(sqlLimit))

      var out: [PaxLogEventRow] = []
      out.reserveCapacity(min(limit, 128))
      while out.count < limit {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }
        let appName = PaxSQLiteColumn.string(stmt, 7)
        let domain = PaxSQLiteColumn.string(stmt, 8)
        if hasObjectFilter, let dim = dimension, let target = objectID {
          if dim == "domain" {
            guard domain == target else { continue }
          } else if dim == "application" || dim == "system" {
            let appID = hasExtendedIdentity ? PaxSQLiteColumn.string(stmt, 13) : ""
            let proc = hasExtendedIdentity ? PaxSQLiteColumn.string(stmt, 14) : ""
            let effID = !appID.isEmpty ? appID : (!proc.isEmpty ? "process:" + proc : appName)
            let cls = PaxProcessClassifier.classify(
              objectID: effID, processPath: proc, displayName: appName)
            guard cls.id == target else { continue }
          }
        }
        let atNs = PaxSQLiteColumn.int64(stmt, 2)
        out.append(
          PaxLogEventRow(
            eventID: PaxSQLiteColumn.string(stmt, 0),
            sequence: UInt64(max(0, PaxSQLiteColumn.int64(stmt, 1))),
            at: Date(timeIntervalSince1970: Double(atNs) / 1_000_000_000),
            kind: PaxSQLiteColumn.string(stmt, 3),
            title: PaxSQLiteColumn.string(stmt, 4),
            level: PaxSQLiteColumn.string(stmt, 5),
            result: PaxSQLiteColumn.string(stmt, 6),
            application: appName,
            domain: domain,
            direction: PaxSQLiteColumn.string(stmt, 9),
            routeName: PaxSQLiteColumn.string(stmt, 10),
            upload: UInt64(max(0, PaxSQLiteColumn.int64(stmt, 11))),
            download: UInt64(max(0, PaxSQLiteColumn.int64(stmt, 12)))
          ))
      }
      return out
    }) ?? nil
  }

  /// Queries top active objects (`application`, `domain`, or `system`) over `[from, to)`
  /// using the unified 5-level `PaxProcessClassifier` so desktop apps, AI CLIs (codex/claude),
  /// and developer tools merge under `application` while `system` contains only macOS OS services.
  public func queryRecentObjects(
    dimension: String,
    from: Date,
    to: Date,
    limit: Int = 30
  ) async -> [PaxLogObjectSummary]? {
    guard let reader else { return nil }
    let fromNs = Int64((from.timeIntervalSince1970 * 1_000_000_000).rounded(.towardZero))
    let toNs = Int64((to.timeIntervalSince1970 * 1_000_000_000).rounded(.towardZero))
    guard toNs > fromNs, limit > 0 else { return nil }

    if dimension == "domain" {
      return (try? await reader.withDatabase { db in
        let sql = """
          SELECT
            i.domain AS obj_key,
            COUNT(*),
            COALESCE(SUM(e.upload), 0),
            COALESCE(SUM(e.download), 0),
            MAX(e.at_ns)
          FROM col_events e
          JOIN col_identities i ON i.id = e.identity_id
          WHERE e.at_ns >= ? AND e.at_ns < ? AND i.domain <> ''
          GROUP BY obj_key
          ORDER BY COUNT(*) DESC, obj_key ASC
          LIMIT ?;
          """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, fromNs)
        sqlite3_bind_int64(stmt, 2, toNs)
        sqlite3_bind_int64(stmt, 3, Int64(limit))
        var out: [PaxLogObjectSummary] = []
        while true {
          let rc = sqlite3_step(stmt)
          if rc == SQLITE_DONE { break }
          guard rc == SQLITE_ROW else { return nil }
          let key = PaxSQLiteColumn.string(stmt, 0)
          let maxNs = PaxSQLiteColumn.int64(stmt, 4)
          out.append(
            PaxLogObjectSummary(
              id: key, key: key,
              count: PaxSQLiteColumn.int(stmt, 1),
              upload: UInt64(max(0, PaxSQLiteColumn.int64(stmt, 2))),
              download: UInt64(max(0, PaxSQLiteColumn.int64(stmt, 3))),
              latestAt: Date(timeIntervalSince1970: Double(maxNs) / 1_000_000_000)
            ))
        }
        return out
      }) ?? nil
    }

    guard dimension == "application" || dimension == "system" else { return nil }
    let wantCategory: PaxProcessClassifier.Category =
      dimension == "application" ? .application : .system

    return (try? await reader.withDatabase { db in
      let sql = """
        SELECT
          COALESCE(i.application_id, ''),
          COALESCE(i.application, ''),
          COALESCE(i.process, ''),
          COUNT(*),
          COALESCE(SUM(e.upload), 0),
          COALESCE(SUM(e.download), 0),
          MAX(e.at_ns)
        FROM col_events e
        JOIN col_identities i ON i.id = e.identity_id
        WHERE e.at_ns >= ? AND e.at_ns < ?
        GROUP BY COALESCE(i.application_id, ''), COALESCE(i.application, ''), COALESCE(i.process, '');
        """
      var stmt: OpaquePointer?
      if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
        let fallbackSQL = """
          SELECT
            '',
            COALESCE(i.application, ''),
            '',
            COUNT(*),
            COALESCE(SUM(e.upload), 0),
            COALESCE(SUM(e.download), 0),
            MAX(e.at_ns)
          FROM col_events e
          JOIN col_identities i ON i.id = e.identity_id
          WHERE e.at_ns >= ? AND e.at_ns < ? AND COALESCE(i.application, '') <> ''
          GROUP BY COALESCE(i.application, '');
          """
        stmt = nil
        guard sqlite3_prepare_v2(db, fallbackSQL, -1, &stmt, nil) == SQLITE_OK else { return nil }
      }
      guard let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_int64(stmt, 1, fromNs)
      sqlite3_bind_int64(stmt, 2, toNs)

      var merged: [String: PaxLogObjectSummary] = [:]
      while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }
        let appID = PaxSQLiteColumn.string(stmt, 0)
        let appName = PaxSQLiteColumn.string(stmt, 1)
        let proc = PaxSQLiteColumn.string(stmt, 2)
        let count = PaxSQLiteColumn.int(stmt, 3)
        let up = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4)))
        let down = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 5)))
        let maxNs = PaxSQLiteColumn.int64(stmt, 6)
        let latest = Date(timeIntervalSince1970: Double(maxNs) / 1_000_000_000)

        let effectiveObjID = !appID.isEmpty ? appID : (!proc.isEmpty ? "process:" + proc : appName)
        guard !effectiveObjID.isEmpty else { continue }
        let cls = PaxProcessClassifier.classify(
          objectID: effectiveObjID, processPath: proc, displayName: appName)
        guard cls.category == wantCategory else { continue }
        if let prev = merged[cls.id] {
          merged[cls.id] = PaxLogObjectSummary(
            id: cls.id,
            key: prev.key.isEmpty ? cls.name : prev.key,
            count: prev.count + count,
            upload: prev.upload + up,
            download: prev.download + down,
            latestAt: max(prev.latestAt, latest)
          )
        } else {
          merged[cls.id] = PaxLogObjectSummary(
            id: cls.id, key: cls.name, count: count, upload: up, download: down, latestAt: latest)
        }
      }
      return Array(
        merged.values.sorted { lhs, rhs in
          lhs.count == rhs.count ? lhs.key < rhs.key : lhs.count > rhs.count
        }.prefix(limit))
    }) ?? nil
  }
}
