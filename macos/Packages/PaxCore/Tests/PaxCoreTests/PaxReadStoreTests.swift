import Foundation
import PaxClient
import SQLite3
import Testing

@testable import PaxCore

@Suite("PaxReadStore (M2 Direct SQLite WAL)")
struct PaxReadStoreTests {
  @Test("reads hourly/day buckets, summary, lastUsed, and notModified directly from ai_usage.db")
  func readsAIUsageDirectly() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-readstore-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("ai_usage.db")
    try seedAIUsageDB(at: dbURL, userVersion: 13)

    let store = PaxAIUsageReadStore(databaseURL: dbURL)
    let from = Date(timeIntervalSince1970: 1_765_843_200) // 2025-12-16 00:00:00 UTC
    let to = Date(timeIntervalSince1970: 1_765_929_600)   // 2025-12-17 00:00:00 UTC

    let hourPage = try #require(
      await store.queryBuckets(
        from: from, to: to, granularity: "hour", revision: nil, timeZone: TimeZone(secondsFromGMT: 0)!
      )
    )
    #expect(!hourPage.notModified)
    #expect(hourPage.state.revision == 42)
    #expect(hourPage.state.generation == 3)
    #expect(hourPage.state.catalogRevision == 7)
    #expect(hourPage.state.catalogReady)
    #expect(hourPage.buckets.count == 2)
    #expect(hourPage.buckets[0].client == .claude)
    #expect(hourPage.buckets[0].totals.count == 5)
    #expect(abs(hourPage.buckets[0].totals.cost - 1.25) < 0.0001)
    #expect(hourPage.lastUsed[.claude] == Date(timeIntervalSince1970: 1_765_850_123))

    // Revision match short-circuits with notModified = true.
    let cached = try #require(
      await store.queryBuckets(
        from: from, to: to, granularity: "hour", revision: 42, timeZone: TimeZone(secondsFromGMT: 0)!
      )
    )
    #expect(cached.notModified)
    #expect(cached.buckets.isEmpty)

    // Day granularity merges both hours into 1 bucket.
    let dayPage = try #require(
      await store.queryBuckets(
        from: from, to: to, granularity: "day", revision: nil, timeZone: TimeZone(secondsFromGMT: 0)!
      )
    )
    #expect(dayPage.buckets.count == 1)
    #expect(dayPage.buckets[0].totals.count == 8)
    #expect(abs(dayPage.buckets[0].totals.cost - 2.00) < 0.0001)

    // Summary aggregates lifetime totals.
    let summary = try #require(await store.querySummary())
    #expect(summary.buckets.count == 1)
    #expect(summary.buckets[0].totals.count == 8)
    #expect(summary.buckets[0].totals.input == 8000)

    await store.shrinkMemory()
  }

  @Test("returns nil on schema version mismatch so caller falls back to RPC")
  func schemaMismatchFallsBack() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-readstore-old-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("ai_usage.db")
    try seedAIUsageDB(at: dbURL, userVersion: 12)

    let store = PaxAIUsageReadStore(databaseURL: dbURL)
    let summary = await store.querySummary()
    #expect(summary == nil)
  }

  @Test("reads cold-start WAL ai_usage.db immediately when -shm and -wal sidecars are absent")
  func readsColdStartWALWithoutSidecars() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-cold-wal-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("ai_usage.db")
    try seedAIUsageDB(at: dbURL, userVersion: 13)
    try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
    try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")

    let store = PaxAIUsageReadStore(databaseURL: dbURL)
    let summary = try #require(await store.querySummary())
    #expect(!summary.buckets.isEmpty)
  }

  @Test("benchmarks direct read on local demo ai_usage.db when PAX_BENCH_DEMO_DB=1")
  func benchmarkRealDemoDB() async throws {
    guard ProcessInfo.processInfo.environment["PAX_BENCH_DEMO_DB"] == "1" else { return }
    let url = URL(fileURLWithPath: "/Users/seanmo/AI/develop/pax-connect/build/demo-data/ai_usage.db")
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let store = PaxAIUsageReadStore(databaseURL: url)
    // Warm handle once, then measure steady-state direct WAL reads.
    _ = await store.querySummary()
    let now = Date()
    let cal = Calendar.current
    let startOfToday = cal.startOfDay(for: now)
    let startOf7d = cal.date(byAdding: .day, value: -7, to: now)!
    let startOfMonth = cal.date(from: cal.dateComponents([.year, .month], from: now))!
    let startOfYear = cal.date(from: cal.dateComponents([.year], from: now))!

    func measure(_ label: String, _ block: () async -> AIUsageBucketPage?) async throws -> String {
      let s = ContinuousClock.now
      let page = try #require(await block())
      let d = s.duration(to: .now)
      return "\(label)=\(d)(\(page.buckets.count))"
    }

    let rSummary = try await measure("summary") { await store.querySummary() }
    let rToday = try await measure("today") {
      await store.queryBuckets(from: startOfToday, to: now, granularity: "hour", revision: nil)
    }
    let r7d = try await measure("7d") {
      await store.queryBuckets(from: startOf7d, to: now, granularity: "day", revision: nil)
    }
    let rMonth = try await measure("month") {
      await store.queryBuckets(from: startOfMonth, to: now, granularity: "day", revision: nil)
    }
    let rYear = try await measure("year") {
      await store.queryBuckets(from: startOfYear, to: now, granularity: "day", revision: nil)
    }
    print("M2_BENCH \(rSummary) \(rToday) \(r7d) \(rMonth) \(rYear)")
  }

  @Test("reads traffic totals and top objects directly from traffic.db")
  func readsTrafficDirectly() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-traffic-read-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("traffic.db")
    var db: OpaquePointer?
    #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
    let opened = try #require(db)
    defer { sqlite3_close_v2(opened) }
    let ddl = """
      PRAGMA journal_mode = WAL;
      CREATE TABLE traffic_5m(
        bucket_ms INTEGER NOT NULL, dimension TEXT NOT NULL, object TEXT NOT NULL,
        route TEXT NOT NULL, direction TEXT NOT NULL, name TEXT NOT NULL DEFAULT '',
        source_kind TEXT NOT NULL DEFAULT '', route_name TEXT NOT NULL DEFAULT '',
        up_bytes INTEGER NOT NULL DEFAULT 0, down_bytes INTEGER NOT NULL DEFAULT 0,
        new_conns INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(bucket_ms, dimension, object, route, direction)
      );
      INSERT INTO traffic_5m VALUES
        (1765846800000,'route','r1','r1','proxy','US','','US',1000,5000,10,1),
        (1765846800000,'route','direct','direct','direct','Direct','','Direct',200,800,3,0),
        (1765846800000,'application','app:safari','r1','proxy','Safari','app','US',1000,5000,10,1);
      """
    #expect(sqlite3_exec(opened, ddl, nil, nil, nil) == SQLITE_OK)

    let store = PaxTrafficReadStore(databaseURL: dbURL)
    let from = Date(timeIntervalSince1970: 1_765_843_200)
    let to = Date(timeIntervalSince1970: 1_765_860_000)
    let totals = try #require(await store.queryWindowTotals(from: from, to: to))
    #expect(totals.upload == 1200)
    #expect(totals.download == 5800)
    #expect(totals.proxyDownload == 5000)
    #expect(totals.directDownload == 800)
    #expect(totals.connections == 13)
    #expect(totals.failures == 1)

    let top = try #require(await store.queryTopObjects(dimension: "application", from: from, to: to, limit: 5))
    #expect(top.count == 1)
    #expect(top[0].name == "Safari")
    #expect(top[0].download == 5000)
    await store.shrinkMemory()
  }

  @Test("benchmarks direct traffic read on local 1.1GB demo traffic.db when PAX_BENCH_DEMO_DB=1")
  func benchmarkRealDemoTrafficDB() async throws {
    guard ProcessInfo.processInfo.environment["PAX_BENCH_DEMO_DB"] == "1" else { return }
    let url = URL(fileURLWithPath: "/Users/seanmo/AI/develop/pax-connect/build/demo-data/history/traffic.db")
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let store = PaxTrafficReadStore(databaseURL: url)
    let now = Date()
    let cal = Calendar.current
    let startOfToday = cal.startOfDay(for: now)
    let startOfMonth = cal.date(from: cal.dateComponents([.year, .month], from: now))!

    // Warm handle once.
    _ = await store.queryWindowTotals(from: startOfToday, to: now)

    let t0 = ContinuousClock.now
    let todayTotals = try #require(await store.queryWindowTotals(from: startOfToday, to: now))
    let dToday = t0.duration(to: .now)

    let t1 = ContinuousClock.now
    let monthTotals = try #require(await store.queryWindowTotals(from: startOfMonth, to: now))
    let dMonth = t1.duration(to: .now)

    let t2 = ContinuousClock.now
    let topApps = try #require(await store.queryTopObjects(dimension: "application", from: startOfMonth, to: now, limit: 15))
    let dTop = t2.duration(to: .now)

    print(
      "M2_TRAFFIC_BENCH today=\(dToday)(down=\(todayTotals.download)) month=\(dMonth)(down=\(monthTotals.download)) topAppsMonth=\(dTop)(count=\(topApps.count))"
    )
  }

  @Test("reads recent log events and object summaries directly from logs.db")
  func readsLogsDirectly() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-logs-read-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("logs.db")
    var db: OpaquePointer?
    #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
    let opened = try #require(db)
    defer { sqlite3_close_v2(opened) }
    let ddl = """
      PRAGMA journal_mode = WAL;
      CREATE TABLE col_identities(
        id INTEGER PRIMARY KEY, application TEXT, domain TEXT, direction TEXT, route_name TEXT
      );
      CREATE TABLE col_events(
        seq INTEGER, event_id TEXT PRIMARY KEY, at_ns INTEGER, kind TEXT, title TEXT,
        level TEXT, result TEXT, identity_id INTEGER, upload INTEGER, download INTEGER
      );
      CREATE INDEX col_events_at ON col_events(at_ns, event_id);
      INSERT INTO col_identities VALUES(1, 'Safari', 'apple.com', 'proxy', 'US');
      INSERT INTO col_events VALUES
        (1, 'ev1', 1765846800000000000, 'connection', 'connected', 'info', 'ok', 1, 100, 500),
        (2, 'ev2', 1765846860000000000, 'connection', 'closed', 'info', 'ok', 1, 200, 900);
      """
    #expect(sqlite3_exec(opened, ddl, nil, nil, nil) == SQLITE_OK)

    let store = PaxLogsReadStore(databaseURL: dbURL)
    let from = Date(timeIntervalSince1970: 1_765_843_200)
    let to = Date(timeIntervalSince1970: 1_765_850_000)

    let events = try #require(await store.queryRecentEvents(from: from, to: to, limit: 10))
    #expect(events.count == 2)
    #expect(events[0].eventID == "ev2")
    #expect(events[0].application == "Safari")
    #expect(events[0].download == 900)

    let objs = try #require(await store.queryRecentObjects(dimension: "application", from: from, to: to, limit: 10))
    #expect(objs.count == 1)
    #expect(objs[0].key == "Safari")
    #expect(objs[0].count == 2)
    #expect(objs[0].download == 1400)
    await store.shrinkMemory()
  }

  @Test("benchmarks direct logs read on local 154MB demo logs.db when PAX_BENCH_DEMO_DB=1")
  func benchmarkRealDemoLogsDB() async throws {
    guard ProcessInfo.processInfo.environment["PAX_BENCH_DEMO_DB"] == "1" else { return }
    let url = URL(fileURLWithPath: "/Users/seanmo/AI/develop/pax-connect/build/demo-data/history/logs.db")
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let store = PaxLogsReadStore(databaseURL: url)
    let now = Date()
    let threeHoursAgo = now.addingTimeInterval(-3 * 3600)

    _ = await store.queryRecentEvents(from: threeHoursAgo, to: now, limit: 50)
    let t0 = ContinuousClock.now
    let events = try #require(await store.queryRecentEvents(from: threeHoursAgo, to: now, limit: 50))
    let dEvents = t0.duration(to: .now)

    let t1 = ContinuousClock.now
    let apps = try #require(await store.queryRecentObjects(dimension: "application", from: threeHoursAgo, to: now, limit: 30))
    let dApps = t1.duration(to: .now)

    print("M2_LOGS_BENCH events50=\(dEvents)(count=\(events.count)) apps3h=\(dApps)(count=\(apps.count))")
  }

  private func seedAIUsageDB(at url: URL, userVersion: Int) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
      let db
    else {
      throw NSError(domain: "PaxReadStoreTests", code: 1)
    }
    defer { sqlite3_close_v2(db) }

    let ddl = """
      PRAGMA journal_mode = WAL;
      CREATE TABLE meta(key TEXT PRIMARY KEY, value INTEGER NOT NULL);
      INSERT INTO meta VALUES('revision', 42),('generation', 3),('catalog_revision', 7),('catalog_ready', 1);
      CREATE TABLE usage_hourly(
        hour INTEGER NOT NULL, cli TEXT NOT NULL, profile_id TEXT NOT NULL, model TEXT NOT NULL,
        profile_name TEXT NOT NULL, count INTEGER NOT NULL, success INTEGER NOT NULL,
        input INTEGER NOT NULL, read INTEGER NOT NULL, write INTEGER NOT NULL, output INTEGER NOT NULL,
        c0 INTEGER NOT NULL, c1 INTEGER NOT NULL, c2 INTEGER NOT NULL, c3 INTEGER NOT NULL,
        cost INTEGER NOT NULL, tps_sum REAL NOT NULL, elapsed_sum REAL NOT NULL,
        tps_count INTEGER NOT NULL, elapsed_count INTEGER NOT NULL,
        b0 INTEGER NOT NULL, b1 INTEGER NOT NULL, b2 INTEGER NOT NULL, b3 INTEGER NOT NULL,
        service_source TEXT NOT NULL DEFAULT '', unconfirmed_channel INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(hour,cli,profile_id,model,service_source)
      );
      CREATE TABLE requests(cli TEXT NOT NULL, request_key TEXT NOT NULL, at INTEGER NOT NULL, PRIMARY KEY(cli,request_key));
      INSERT INTO usage_hourly VALUES
        (1765846800000,'claude','p1','claude-sonnet-4','Work',5,5,5000,1000,500,2000,500000,100000,150000,500000,1250000,200.0,10.0,5,5,500000,100000,150000,500000,'',0),
        (1765850400000,'claude','p1','claude-sonnet-4','Work',3,3,3000,500,200,1000,300000,50000,100000,300000,750000,120.0,6.0,3,3,300000,50000,100000,300000,'',0);
      INSERT INTO requests VALUES('claude','r1',1765850123000);
      PRAGMA user_version = \(userVersion);
      """
    guard sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK else {
      let msg = String(cString: sqlite3_errmsg(db))
      throw NSError(domain: "PaxReadStoreTests", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
    }
  }

  @Test("TrafficConnectionGroup direct SQLite aggregation populates bytesState, exits, rules, results, and pagination")
  func trafficConnectionGroupsDirectAggregation() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-conn-groups-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let dbURL = dir.appendingPathComponent("logs.db")

    var db: OpaquePointer?
    guard sqlite3_open(dbURL.path, &db) == SQLITE_OK, let db else {
      throw NSError(domain: "PaxReadStoreTests", code: 10)
    }
    let nowNs = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
    let ddl = """
      CREATE TABLE col_identities(
        id INTEGER PRIMARY KEY, application_id TEXT, application TEXT, process TEXT,
        purpose TEXT, domain TEXT, ip TEXT, port INTEGER, transport TEXT,
        route_id TEXT, route_name TEXT, direction TEXT, rule TEXT, rule_source TEXT
      );
      CREATE TABLE col_connections(
        flow_key TEXT PRIMARY KEY, started_ns INTEGER, started_at TEXT, closed_at TEXT,
        observed_until TEXT, phase TEXT, response_known INTEGER, response_ms INTEGER,
        establishment_state TEXT, establishment_ms INTEGER, failure TEXT, evidence TEXT,
        upload INTEGER, download INTEGER, bytes_state TEXT, identity_id INTEGER
      );
      INSERT INTO col_identities VALUES
        (1,'com.ego.lite','ego lite','ego lite','','cloud.google.com','142.250.1.1',443,'tcp','r1','洛杉矶-CF','proxy','domain_suffix:google.com','ruleset'),
        (2,'com.ego.lite','ego lite','ego lite','','play.google.com','142.250.1.2',443,'tcp','r1','洛杉矶-CF','proxy','domain_suffix:google.com','ruleset');
      INSERT INTO col_connections VALUES
        ('f1',\(nowNs - 5_000_000_000),'','','','active',1,120,'',0,'','',4096,8192,'partial',1),
        ('f2',\(nowNs - 4_000_000_000),'','2026-12-18T22:48:00Z','','closed',1,95,'',0,'','',1024,2048,'complete',1),
        ('f3',\(nowNs - 3_000_000_000),'','','','closed',0,0,'',0,'dial_timeout','',512,0,'complete',2);
      """
    guard sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK else {
      let msg = String(cString: sqlite3_errmsg(db))
      sqlite3_close(db)
      throw NSError(domain: "PaxReadStoreTests", code: 11, userInfo: [NSLocalizedDescriptionKey: msg])
    }
    sqlite3_close(db)

    let store = PaxLogsReadStore(databaseURL: dbURL)
    let res = await store.queryConnectionsForTrafficDetail(
      dimension: "application", targetID: "com.ego.lite", direction: nil,
      from: Date().addingTimeInterval(-3600), until: Date().addingTimeInterval(60),
      search: "", exitFilter: "", ruleFilter: "",
      groupConnections: true, cursor: "", limit: 1
    )
    let unwrapped = try #require(res)
    #expect(unwrapped.totalGroupCount == 2)
    #expect(unwrapped.nextCursor == "1")
    #expect(unwrapped.groups.count == 1)
    let top = try #require(unwrapped.groups.first)
    #expect(top.target == "cloud.google.com")
    #expect(top.connections == 2)
    #expect(top.upload == 5120)
    #expect(top.download == 10240)
    #expect(top.bytesState == "partial")
    #expect(top.exits.first?.routeName == "洛杉矶-CF")
    #expect(top.exits.first?.direction == "proxy")
    #expect(top.rules.first?.rule == "domain_suffix:google.com")
    #expect(top.results.contains(where: { $0.state == "active" && $0.connections == 1 }))
    #expect(top.results.contains(where: { $0.state == "closed" && $0.connections == 1 }))
    #expect(top.addresses.first?.ip == "142.250.1.1")
    #expect(top.recentResponses.count == 2)
  }
}
