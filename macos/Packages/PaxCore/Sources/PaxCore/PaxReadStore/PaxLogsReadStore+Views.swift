import Foundation
import PaxClient
import SQLite3

extension PaxLogsReadStore {
  /// Direct read-only WAL query for Dashboard `problems` and `operations` views (< 1 ms, 0 RPC).
  public func queryProductLogs(
    view: String, from: Date, until: Date, limit: Int = 20
  ) async -> [ProductLog]? {
    guard !PaxDataDirectory.directSQLiteDisabled, let reader else { return nil }
    guard view == "problems" || view == "operations" else { return nil }
    let fromNs = Self.toEpochNs(from)
    let untilNs = Self.toEpochNs(until)
    guard untilNs > fromNs else { return [] }
    let capped = max(1, min(100, limit))

    return (try? await reader.withDatabase { db -> [ProductLog]? in
      guard Self.tableExists(db, "col_groups") else { return nil }
      let sql = """
        SELECT group_key, event_id, first_at, last_at, last_ns, event_count, related,
               level, title, problem_id, category, record_kind, route_id, route_name,
               direction, code, domain, ip, app_id, app_name
        FROM col_groups
        WHERE view = ? AND last_ns > ? AND last_ns <= ?
        ORDER BY last_ns DESC, group_key DESC
        LIMIT ?;
        """
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      sqlite3_bind_text(stmt, 1, view, -1, transient)
      sqlite3_bind_int64(stmt, 2, fromNs)
      sqlite3_bind_int64(stmt, 3, untilNs)
      sqlite3_bind_int(stmt, 4, Int32(capped))

      var items: [ProductLog] = []
      items.reserveCapacity(capped)
      while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }
        let groupKey = PaxSQLiteColumn.string(stmt, 0)
        let eventID = PaxSQLiteColumn.string(stmt, 1)
        let firstAt = Self.parseTimestamp(PaxSQLiteColumn.string(stmt, 2))
        let lastNs = PaxSQLiteColumn.int64(stmt, 4)
        let lastAt =
          Self.parseTimestamp(PaxSQLiteColumn.string(stmt, 3))
          ?? Date(timeIntervalSince1970: Double(lastNs) / 1_000_000_000.0)
        let occ = UInt64(max(1, PaxSQLiteColumn.int64(stmt, 5)))
        let related = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 6)))
        let lvlInt = PaxSQLiteColumn.int64(stmt, 7)
        let level: LogLevel =
          lvlInt >= 3 ? .error : (lvlInt == 2 ? .warning : .info)
        let title = PaxSQLiteColumn.string(stmt, 8)
        var log = ProductLog(
          at: lastAt,
          level: level,
          message: title,
          operationID: eventID,
          snapshotVersion: 0)
        log.recordID = groupKey
        log.eventID = eventID
        log.firstAt = firstAt ?? lastAt
        log.lastAt = lastAt
        log.occurrences = occ
        log.relatedConnections = related
        log.problemID = PaxSQLiteColumn.string(stmt, 9)
        log.category = PaxSQLiteColumn.string(stmt, 10)
        log.eventKind = PaxSQLiteColumn.string(stmt, 11)
        log.routeID = PaxSQLiteColumn.string(stmt, 12)
        log.routeName = PaxSQLiteColumn.string(stmt, 13)
        log.direction = PaxSQLiteColumn.string(stmt, 14)
        log.result = PaxSQLiteColumn.string(stmt, 15)
        log.domain = PaxSQLiteColumn.string(stmt, 16)
        log.ip = PaxSQLiteColumn.string(stmt, 17)
        log.applicationID = PaxSQLiteColumn.string(stmt, 18)
        log.application = PaxSQLiteColumn.string(stmt, 19)
        items.append(log)
      }
      return items
    }) ?? nil
  }
}
