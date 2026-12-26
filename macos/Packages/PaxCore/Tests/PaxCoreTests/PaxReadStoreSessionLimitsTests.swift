import Foundation
import PaxClient
import SQLite3
import Testing

@testable import PaxCore

@Suite("PaxAIUsageReadStore Session Limits Direct Cache")
struct PaxReadStoreSessionLimitsTests {
  @Test("reads materialized snapshots and rollups directly with exact revision/history guards")
  func readsSnapshotsAndRollupsDirectly() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-session-limits-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("ai_usage.db")
    let cal = Calendar.current
    let today = cal.startOfDay(for: Date(timeIntervalSince1970: 1_798_272_000))
    let now = today.addingTimeInterval(2 * 3600)
    let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
    let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
    let dayBefore = cal.date(byAdding: .day, value: -2, to: today)!
    let retainedDate = cal.date(byAdding: .day, value: -93, to: now)!
    let retainedDayMs = Int64(cal.startOfDay(for: retainedDate).timeIntervalSince1970 * 1000)

    let todayFromMs = Int64(today.timeIntervalSince1970 * 1000)
    let todayToMs = Int64(tomorrow.timeIntervalSince1970 * 1000)
    let yFromMs = Int64(yesterday.timeIntervalSince1970 * 1000)
    let yToMs = todayFromMs
    let dbFromMs = Int64(dayBefore.timeIntervalSince1970 * 1000)
    let nowMs = Int64(now.timeIntervalSince1970 * 1000)

    let row1 = encodeLimitRow(
      id: "s:antigravity:sess-1", cli: "antigravity", session: "sess-1", title: "Session One",
      model: "gemini-4-neon")
    let row2 = encodeLimitRow(
      id: "s:codex:sess-2", cli: "codex", session: "sess-2", title: "Session Two",
      model: "gpt-6.1-sol")
    let analysisToday = encodeAnalysis(
      revision: 10, generation: 2, retainedFromMs: retainedDayMs, primaryRows: [row1])
    let analysisYesterday = encodeAnalysis(
      revision: 10, generation: 2, retainedFromMs: retainedDayMs, primaryRows: [row2])

    let todayKey = "v1:\(todayFromMs):\(todayToMs):\(yFromMs):\(yToMs)::"
    let yKey = "v1:\(yFromMs):\(yToMs):\(dbFromMs):\(yFromMs)::"

    try seedCacheDB(
      at: dbURL, revision: 10, generation: 2, retainedDayMs: retainedDayMs,
      snapshots: [
        (todayKey, 10, 2, retainedDayMs, nowMs, todayFromMs, todayToMs, yFromMs, yToMs, "", "", analysisToday),
        (yKey, 10, 2, retainedDayMs, yToMs, yFromMs, yToMs, dbFromMs, yFromMs, "", "", analysisYesterday),
      ],
      rollups: [
        ("antigravity", "sess-1", row1),
        ("codex", "sess-2", row2),
      ])

    let store = PaxAIUsageReadStore(databaseURL: dbURL)

    // 1. Direct snapshot hit for Today (exact revision) and Yesterday (closed history).
    let gotToday = try #require(
      await store.querySessionAnalysis(
        from: today, to: tomorrow, sessions: [], comparison: yesterday..<today, now: now,
        calendar: cal))
    #expect(gotToday.state.revision == 10)
    #expect(gotToday.limits?.primary.count == 1)
    #expect(gotToday.limits?.primary[0].sessionID == "sess-1")

    let gotY = try #require(
      await store.querySessionAnalysis(
        from: yesterday, to: today, sessions: [], comparison: dayBefore..<yesterday, now: now,
        calendar: cal))
    #expect(gotY.limits?.primary.first?.sessionID == "sess-2")

    // 2. Direct per-session rollup lookup returns only requested keys.
    let rollups = try #require(
      await store.querySessionRollups(
        keys: [AISessionKey(cli: "antigravity", session: "sess-1")], now: now, calendar: cal))
    #expect(rollups.limits?.primary.count == 1)
    #expect(rollups.limits?.primary[0].title == "Session One")

    // 3. Bump revision to 11 (simulates new request today):
    //    - Today snapshot must miss (stale rev)
    //    - Closed Yesterday snapshot must STILL hit
    //    - Rollups must miss until rollups_revision catches up
    try execSQL(at: dbURL, "UPDATE meta SET value=11 WHERE key='revision';")
    let staleToday = await store.querySessionAnalysis(
      from: today, to: tomorrow, sessions: [], comparison: yesterday..<today, now: now,
      calendar: cal)
    #expect(staleToday == nil)

    let stillValidY = try #require(
      await store.querySessionAnalysis(
        from: yesterday, to: today, sessions: [], comparison: dayBefore..<yesterday, now: now,
        calendar: cal))
    #expect(stillValidY.limits?.primary.first?.sessionID == "sess-2")

    let staleRollups = await store.querySessionRollups(
      keys: [AISessionKey(cli: "antigravity", session: "sess-1")], now: now, calendar: cal)
    #expect(staleRollups == nil)

    // 4. Bump generation to 3 (reprice/rebuild): even closed Yesterday snapshot must miss.
    try execSQL(at: dbURL, "UPDATE meta SET value=3 WHERE key='generation';")
    let invalidatedY = await store.querySessionAnalysis(
      from: yesterday, to: today, sessions: [], comparison: dayBefore..<yesterday, now: now,
      calendar: cal)
    #expect(invalidatedY == nil)
  }

  // MARK: - Minimal Protobuf Wire Helpers

  private func varint(_ value: UInt64) -> Data {
    var v = value
    var out = Data()
    while true {
      var b = UInt8(v & 0x7f)
      v >>= 7
      if v != 0 { b |= 0x80 }
      out.append(b)
      if v == 0 { break }
    }
    return out
  }

  private func fieldVarint(_ field: UInt64, _ value: UInt64) -> Data {
    varint((field << 3) | 0) + varint(value)
  }

  private func fieldBytes(_ field: UInt64, _ payload: Data) -> Data {
    varint((field << 3) | 2) + varint(UInt64(payload.count)) + payload
  }

  private func fieldString(_ field: UInt64, _ s: String) -> Data {
    fieldBytes(field, Data(s.utf8))
  }

  private func encodeLimitRow(
    id: String, cli: String, session: String, title: String, model: String
  ) -> Data {
    fieldString(1, id) + fieldString(2, cli) + fieldString(3, session) + fieldString(4, title)
      + fieldString(5, model)
  }

  private func encodeAnalysis(
    revision: UInt64, generation: UInt64, retainedFromMs: Int64, primaryRows: [Data]
  ) -> Data {
    let state = fieldVarint(1, revision) + fieldVarint(5, generation)
    var limits = Data()
    for r in primaryRows {
      limits += fieldBytes(2, r)
    }
    return fieldBytes(2, state) + fieldVarint(5, UInt64(bitPattern: retainedFromMs))
      + fieldBytes(8, limits)
  }

  private func seedCacheDB(
    at url: URL,
    revision: Int64,
    generation: Int64,
    retainedDayMs: Int64,
    snapshots: [(String, Int64, Int64, Int64, Int64, Int64, Int64, Int64, Int64, String, String, Data)],
    rollups: [(String, String, Data)]
  ) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
      let db
    else { fatalError("sqlite open failed") }
    defer { sqlite3_close_v2(db) }

    let ddl = """
      PRAGMA journal_mode=WAL;
      PRAGMA user_version=13;
      CREATE TABLE meta(key TEXT PRIMARY KEY, value INTEGER NOT NULL);
      INSERT INTO meta VALUES
        ('revision', \(revision)),
        ('generation', \(generation)),
        ('catalog_revision', 1),
        ('catalog_ready', 1),
        ('rollups_revision', \(revision)),
        ('rollups_generation', \(generation)),
        ('rollups_retained_day', \(retainedDayMs));
      CREATE TABLE limit_snapshots_cache(
        cache_key TEXT PRIMARY KEY,
        revision INTEGER NOT NULL,
        generation INTEGER NOT NULL,
        retained_day INTEGER NOT NULL,
        observed_ms INTEGER NOT NULL,
        from_ms INTEGER NOT NULL,
        to_ms INTEGER NOT NULL,
        comp_from_ms INTEGER NOT NULL,
        comp_to_ms INTEGER NOT NULL,
        session_cli TEXT NOT NULL,
        session_id TEXT NOT NULL,
        payload BLOB NOT NULL
      );
      CREATE TABLE limit_session_rollups(
        cli TEXT NOT NULL,
        session TEXT NOT NULL,
        payload BLOB NOT NULL,
        PRIMARY KEY(cli, session)
      );
      """
    #expect(sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK)

    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    var sstmt: OpaquePointer?
    #expect(
      sqlite3_prepare_v2(
        db,
        "INSERT INTO limit_snapshots_cache VALUES(?,?,?,?,?,?,?,?,?,?,?,?);",
        -1, &sstmt, nil) == SQLITE_OK)
    defer { sqlite3_finalize(sstmt) }
    for s in snapshots {
      sqlite3_reset(sstmt)
      sqlite3_clear_bindings(sstmt)
      sqlite3_bind_text(sstmt, 1, s.0, -1, transient)
      sqlite3_bind_int64(sstmt, 2, s.1)
      sqlite3_bind_int64(sstmt, 3, s.2)
      sqlite3_bind_int64(sstmt, 4, s.3)
      sqlite3_bind_int64(sstmt, 5, s.4)
      sqlite3_bind_int64(sstmt, 6, s.5)
      sqlite3_bind_int64(sstmt, 7, s.6)
      sqlite3_bind_int64(sstmt, 8, s.7)
      sqlite3_bind_int64(sstmt, 9, s.8)
      sqlite3_bind_text(sstmt, 10, s.9, -1, transient)
      sqlite3_bind_text(sstmt, 11, s.10, -1, transient)
      s.11.withUnsafeBytes { ptr in
        sqlite3_bind_blob(sstmt, 12, ptr.baseAddress, Int32(s.11.count), transient)
      }
      #expect(sqlite3_step(sstmt) == SQLITE_DONE)
    }

    var rstmt: OpaquePointer?
    #expect(
      sqlite3_prepare_v2(
        db, "INSERT INTO limit_session_rollups VALUES(?,?,?);", -1, &rstmt, nil) == SQLITE_OK)
    defer { sqlite3_finalize(rstmt) }
    for r in rollups {
      sqlite3_reset(rstmt)
      sqlite3_clear_bindings(rstmt)
      sqlite3_bind_text(rstmt, 1, r.0, -1, transient)
      sqlite3_bind_text(rstmt, 2, r.1, -1, transient)
      r.2.withUnsafeBytes { ptr in
        sqlite3_bind_blob(rstmt, 3, ptr.baseAddress, Int32(r.2.count), transient)
      }
      #expect(sqlite3_step(rstmt) == SQLITE_DONE)
    }
  }

  private func execSQL(at url: URL, _ sql: String) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
      fatalError("sqlite open failed")
    }
    defer { sqlite3_close_v2(db) }
    #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
  }
}
