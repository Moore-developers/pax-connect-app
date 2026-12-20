import Foundation
import PaxClient
import SQLite3

extension PaxTrafficReadStore {
  /// Synchronous cold-start snapshot reader (2–4 ms, read-only WAL, 0 RPC) intended ONLY
  /// for first-frame hydration in `init` before `loadView()` draws pixel 1, eliminating
  /// the empty-frame flash on cold launch.
  public func queryTrafficPageSync(
    filter: TrafficFilter,
    history: HistoryState = .init(),
    calendar: Calendar = .current
  ) -> TrafficPage? {
    guard !PaxDataDirectory.directSQLiteDisabled, let dbPath else { return nil }
    guard filter.window != "minute" else { return nil }
    var db: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
    guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else {
      if let db { sqlite3_close_v2(db) }
      return nil
    }
    defer { sqlite3_close_v2(db) }
    _ = sqlite3_exec(
      db, "PRAGMA query_only=1; PRAGMA busy_timeout=100; PRAGMA cache_size=-1024; PRAGMA mmap_size=67108864;",
      nil, nil, nil)
    return Self.executeTrafficPageQuery(db: db, filter: filter, history: history, calendar: calendar)
  }

  /// Synchronous cold-start window totals reader (0.5–1.5 ms, read-only WAL, 0 RPC)
  /// for Dashboard Today & Month cards on first frame.
  public func queryWindowTotalsSync(from: Date, to: Date) -> PaxTrafficWindowTotals? {
    guard !PaxDataDirectory.directSQLiteDisabled, let dbPath else { return nil }
    let fromMs = Int64((from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let toMs = Int64((to.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard toMs > fromMs else { return nil }
    var db: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
    guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else {
      if let db { sqlite3_close_v2(db) }
      return nil
    }
    defer { sqlite3_close_v2(db) }
    _ = sqlite3_exec(
      db, "PRAGMA query_only=1; PRAGMA busy_timeout=100; PRAGMA cache_size=-1024; PRAGMA mmap_size=67108864;",
      nil, nil, nil)
    let preferDaily = (toMs - fromMs) >= 14 * 86_400_000
    let preferHourly = (toMs - fromMs) >= 24 * 3_600_000
    let table = Self.chooseRollupTable(db, preferHourly: preferHourly, preferDaily: preferDaily)
    let sql = """
      SELECT direction, COALESCE(SUM(up_bytes),0), COALESCE(SUM(down_bytes),0),
             COALESCE(SUM(new_conns),0), COALESCE(SUM(failures),0)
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
    while sqlite3_step(stmt) == SQLITE_ROW {
      let dir = PaxSQLiteColumn.string(stmt, 0)
      let u = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 1)))
      let d = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 2)))
      let c = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 3)))
      let f = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4)))
      up &+= u
      down &+= d
      conns &+= c
      fails &+= f
      if dir == "proxy" {
        proxyUp &+= u
        proxyDown &+= d
      } else if dir == "direct" {
        directUp &+= u
        directDown &+= d
      } else if dir == "blocked" {
        blocked &+= max(f, c)
      }
    }
    return PaxTrafficWindowTotals(
      upload: up, download: down,
      proxyUpload: proxyUp, proxyDownload: proxyDown,
      directUpload: directUp, directDownload: directDown,
      connections: conns, failures: fails, blockedCount: blocked)
  }
}
