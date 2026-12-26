import Foundation
import PaxClient
import SQLite3

extension PaxAIUsageReadStore {
  private static let openSnapshotMaxAgeMs: Int64 = 5 * 60 * 1000

  /// Reads a pre-materialized `AISessionAnalysis` protobuf directly from `limit_snapshots_cache`
  /// via mmap SQLite (zero subprocess, zero pipe copy, < 1 ms). Returns `nil` on cache miss so
  /// callers transparently fall back to `pax-ai-helper --query-ai-analysis`.
  public func querySessionAnalysis(
    from: Date,
    to: Date,
    sessions: [AISessionKey] = [],
    comparison: Range<Date>? = nil,
    now: Date = Date(),
    calendar: Calendar = .current
  ) async -> AISessionAnalysis? {
    guard let reader, sessions.count <= 1 else { return nil }
    let fromMs = Int64(from.timeIntervalSince1970 * 1000)
    let toMs = Int64(to.timeIntervalSince1970 * 1000)
    guard fromMs > 0, toMs > fromMs else { return nil }
    let compFromMs = comparison.map { Int64($0.lowerBound.timeIntervalSince1970 * 1000) } ?? 0
    let compToMs = comparison.map { Int64($0.upperBound.timeIntervalSince1970 * 1000) } ?? 0
    let cli = sessions.first?.cli ?? ""
    let sid = sessions.first?.session ?? ""
    let cacheKey = "v1:\(fromMs):\(toMs):\(compFromMs):\(compToMs):\(cli):\(sid)"

    let nowMs = Int64(now.timeIntervalSince1970 * 1000)
    let retainedDate = calendar.date(byAdding: .day, value: -93, to: now) ?? now.addingTimeInterval(-93 * 86_400)
    let retainedDayMs = Int64(calendar.startOfDay(for: retainedDate).timeIntervalSince1970 * 1000)
    let todayStartMs = Int64(calendar.startOfDay(for: now).timeIntervalSince1970 * 1000)
    let isDetail = !sessions.isEmpty

    return (try? await reader.withDatabase { db in
      guard Self.schemaMatches(db), let state = Self.readMetaState(db) else { return nil }
      let sql = """
        SELECT revision,generation,retained_day,observed_ms,payload
        FROM limit_snapshots_cache
        WHERE cache_key=?;
        """
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_text(stmt, 1, cacheKey, -1, Self.sqliteTransient)
      guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

      let cachedRev = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 0)))
      let cachedGen = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 1)))
      let cachedRetained = PaxSQLiteColumn.int64(stmt, 2)
      let observedMs = PaxSQLiteColumn.int64(stmt, 3)

      guard cachedGen == state.generation, cachedRetained == retainedDayMs else { return nil }
      let isClosedHistory = !isDetail && toMs <= todayStartMs
      if !isClosedHistory {
        guard cachedRev == state.revision else { return nil }
        if !isDetail && toMs > nowMs && nowMs - observedMs > Self.openSnapshotMaxAgeMs {
          return nil
        }
      }

      guard let bytes = sqlite3_column_blob(stmt, 4) else { return nil }
      let length = Int(sqlite3_column_bytes(stmt, 4))
      guard length > 0 else { return nil }
      let data = Data(bytes: bytes, count: length)
      return try? AISessionAnalysis.decode(serializedBytes: data)
    }) ?? nil
  }

  /// Reads pre-computed 93-day lifetime `AISessionLimitRow`s for only the requested session keys
  /// directly from `limit_session_rollups` via mmap SQLite (< 0.1 ms for Today's sessions).
  /// Returns `nil` if the rollup watermark is stale or missing so callers fall back safely.
  public func querySessionRollups(
    keys: [AISessionKey],
    now: Date = Date(),
    calendar: Calendar = .current
  ) async -> AISessionAnalysis? {
    guard let reader else { return nil }
    let retainedDate = calendar.date(byAdding: .day, value: -93, to: now) ?? now.addingTimeInterval(-93 * 86_400)
    let retainedDayMs = Int64(calendar.startOfDay(for: retainedDate).timeIntervalSince1970 * 1000)

    return (try? await reader.withDatabase { db in
      guard Self.schemaMatches(db), let state = Self.readMetaState(db) else { return nil }
      let metaSQL = """
        SELECT
          (SELECT value FROM meta WHERE key='rollups_revision'),
          (SELECT value FROM meta WHERE key='rollups_generation'),
          (SELECT value FROM meta WHERE key='rollups_retained_day');
        """
      var mstmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, metaSQL, -1, &mstmt, nil) == SQLITE_OK, let mstmt else {
        return nil
      }
      defer { sqlite3_finalize(mstmt) }
      guard sqlite3_step(mstmt) == SQLITE_ROW else { return nil }
      let rollRev = UInt64(max(0, PaxSQLiteColumn.int64(mstmt, 0)))
      let rollGen = UInt64(max(0, PaxSQLiteColumn.int64(mstmt, 1)))
      let rollDay = PaxSQLiteColumn.int64(mstmt, 2)
      guard rollRev == state.revision, rollGen == state.generation, rollDay == retainedDayMs else {
        return nil
      }

      if keys.isEmpty {
        return AISessionAnalysis(
          rows: [], state: state, retainedFrom: retainedDate, limits: .rollups([]))
      }

      let rowSQL = "SELECT payload FROM limit_session_rollups WHERE cli=? AND session=?;"
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, rowSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
        return nil
      }
      defer { sqlite3_finalize(stmt) }

      var rows: [AISessionLimitRow] = []
      rows.reserveCapacity(keys.count)
      for key in keys {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        sqlite3_bind_text(stmt, 1, key.cli, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 2, key.session, -1, Self.sqliteTransient)
        if sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) {
          let length = Int(sqlite3_column_bytes(stmt, 0))
          if length > 0 {
            let data = Data(bytes: bytes, count: length)
            guard let row = try? AISessionLimitRow.decode(serializedBytes: data) else {
              return nil
            }
            rows.append(row)
          }
        }
      }
      return AISessionAnalysis(
        rows: [], state: state, retainedFrom: retainedDate, limits: .rollups(rows))
    }) ?? nil
  }

  private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
