import Foundation
import PaxClient
import SQLite3

/// Direct read-only SQLite WAL reader for `ai_usage.db` (Pax Connect 2.0 M2 Batch 1).
/// Serves `AIUsageDataStore` summary and bucket queries directly from macOS page cache
/// with zero gRPC/protobuf/daemon round-trips; returns `nil` on any mismatch so callers
/// transparently fall back to RPC.
public final class PaxAIUsageReadStore: Sendable {
  public static let shared = PaxAIUsageReadStore()

  private static let expectedSchemaVersion: Int64 = 13
  let reader: PaxSQLiteReader?

  public init(databaseURL: URL? = PaxAIUsageReadStore.defaultURL()) {
    if let databaseURL {
      self.reader = PaxSQLiteReader(path: databaseURL.path)
    } else {
      self.reader = nil
    }
  }

  public static func defaultURL() -> URL? {
    PaxDataDirectory.rootURL()?.appendingPathComponent("ai_usage.db", isDirectory: false)
  }

  public func shrinkMemory() async {
    await reader?.shrinkMemory()
  }

  public func close() async {
    await reader?.close()
  }

  public func queryBuckets(
    from: Date,
    to: Date,
    granularity: String,
    revision: UInt64?,
    timeZone: TimeZone = .current
  ) async -> AIUsageBucketPage? {
    guard let reader else { return nil }
    let fromMs = Int64((from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let toMs = Int64((to.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard toMs > fromMs, granularity == "hour" || granularity == "day" else { return nil }

    return (try? await reader.withDatabase { db in
      guard Self.schemaMatches(db) else { return nil }
      guard let state = Self.readMetaState(db) else { return nil }
      if let revision, revision > 0, revision == state.revision {
        return AIUsageBucketPage(buckets: [], state: state, notModified: true, lastUsed: [:])
      }
      guard let buckets = Self.readBuckets(
        db, fromMs: fromMs, toMs: toMs, granularity: granularity, timeZone: timeZone)
      else { return nil }
      let lastUsed = Self.readLastUsed(db) ?? [:]
      return AIUsageBucketPage(
        buckets: buckets, state: state, notModified: false, lastUsed: lastUsed)
    }) ?? nil
  }

  public func querySummary() async -> AIUsageBucketPage? {
    guard let reader else { return nil }
    return (try? await reader.withDatabase { db in
      guard Self.schemaMatches(db) else { return nil }
      guard let state = Self.readMetaState(db) else { return nil }
      guard let buckets = Self.readSummaryBuckets(db) else { return nil }
      let lastUsed = Self.readLastUsed(db) ?? [:]
      return AIUsageBucketPage(
        buckets: buckets, state: state, notModified: false, lastUsed: lastUsed)
    }) ?? nil
  }

  // MARK: - SQLite Queries

  private struct BucketKey: Hashable {
    let atMs: Int64
    let cli: String
    let profileID: String
    let model: String
    let serviceSource: String
  }

  static func schemaMatches(_ db: OpaquePointer) -> Bool {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK,
      let stmt
    else { return false }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW else { return false }
    return sqlite3_column_int64(stmt, 0) == expectedSchemaVersion
  }

  static func readMetaState(_ db: OpaquePointer) -> AIUsageCollectionState? {
    let sql = """
      SELECT
        (SELECT value FROM meta WHERE key='revision'),
        (SELECT value FROM meta WHERE key='generation'),
        (SELECT value FROM meta WHERE key='catalog_revision'),
        (SELECT value FROM meta WHERE key='catalog_ready');
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
    var state = AIUsageCollectionState()
    state.revision = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 0)))
    state.generation = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 1)))
    state.catalogRevision = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 2)))
    state.catalogReady = PaxSQLiteColumn.int64(stmt, 3) != 0
    return state
  }

  private static func readBuckets(
    _ db: OpaquePointer,
    fromMs: Int64,
    toMs: Int64,
    granularity: String,
    timeZone: TimeZone
  ) -> [AIUsageBucket]? {
    let sql = """
      SELECT hour,cli,profile_id,model,profile_name,service_source,
             count,success,input,read,write,output,
             c0,c1,c2,c3,cost,tps_sum,elapsed_sum,tps_count,elapsed_count,
             b0,b1,b2,b3,unconfirmed_channel
      FROM usage_hourly
      WHERE hour>=? AND hour<?
      ORDER BY hour;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromMs)
    sqlite3_bind_int64(stmt, 2, toMs)

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone

    var grouped: [BucketKey: (profileName: String, totals: AIUsageTotals)] = [:]
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_DONE { break }
      guard rc == SQLITE_ROW else { return nil }

      var atMs = PaxSQLiteColumn.int64(stmt, 0)
      if granularity == "day" {
        let d = Date(timeIntervalSince1970: Double(atMs) / 1000)
        let start = calendar.startOfDay(for: d)
        atMs = Int64((start.timeIntervalSince1970 * 1000).rounded(.towardZero))
      }
      let cli = PaxSQLiteColumn.string(stmt, 1)
      let profileID = PaxSQLiteColumn.string(stmt, 2)
      let model = PaxSQLiteColumn.string(stmt, 3)
      let profileName = PaxSQLiteColumn.string(stmt, 4)
      let serviceSource = PaxSQLiteColumn.string(stmt, 5)
      let rowTotals = readTotals(stmt, offset: 6)

      let key = BucketKey(
        atMs: atMs, cli: cli, profileID: profileID, model: model, serviceSource: serviceSource)
      if var existing = grouped[key] {
        existing.profileName = profileName
        existing.totals.add(rowTotals)
        grouped[key] = existing
      } else {
        grouped[key] = (profileName: profileName, totals: rowTotals)
      }
    }

    return materializeSorted(grouped)
  }

  private static func readSummaryBuckets(_ db: OpaquePointer) -> [AIUsageBucket]? {
    let sql = """
      SELECT cli,profile_id,model,MAX(profile_name),service_source,
             SUM(count),SUM(success),SUM(input),SUM(read),SUM(write),SUM(output),
             SUM(c0),SUM(c1),SUM(c2),SUM(c3),SUM(cost),
             SUM(tps_sum),SUM(elapsed_sum),SUM(tps_count),SUM(elapsed_count),
             SUM(b0),SUM(b1),SUM(b2),SUM(b3),SUM(unconfirmed_channel)
      FROM usage_hourly
      GROUP BY cli,profile_id,model,service_source;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }

    var grouped: [BucketKey: (profileName: String, totals: AIUsageTotals)] = [:]
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_DONE { break }
      guard rc == SQLITE_ROW else { return nil }

      let cli = PaxSQLiteColumn.string(stmt, 0)
      let profileID = PaxSQLiteColumn.string(stmt, 1)
      let model = PaxSQLiteColumn.string(stmt, 2)
      let profileName = PaxSQLiteColumn.string(stmt, 3)
      let serviceSource = PaxSQLiteColumn.string(stmt, 4)
      let totals = readTotals(stmt, offset: 5)
      let key = BucketKey(
        atMs: 0, cli: cli, profileID: profileID, model: model, serviceSource: serviceSource)
      grouped[key] = (profileName: profileName, totals: totals)
    }

    return materializeSorted(grouped)
  }

  private static func readLastUsed(_ db: OpaquePointer) -> [AIClient: Date]? {
    var out: [AIClient: Date] = [:]
    let queries = [
      "SELECT cli, MAX(hour) FROM usage_hourly WHERE count > 0 GROUP BY cli;",
      "SELECT cli, MAX(at) FROM requests GROUP BY cli;",
    ]
    for sql in queries {
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }
        let cliCode = PaxSQLiteColumn.string(stmt, 0)
        let atMs = PaxSQLiteColumn.int64(stmt, 1)
        if let client = AIClient(code: cliCode), atMs > 0 {
          out[client] = Date(timeIntervalSince1970: Double(atMs) / 1000)
        }
      }
    }
    return out
  }

  private static func readTotals(_ stmt: OpaquePointer, offset: Int32) -> AIUsageTotals {
    var t = AIUsageTotals()
    t.count = PaxSQLiteColumn.int(stmt, offset + 0)
    t.success = PaxSQLiteColumn.int(stmt, offset + 1)
    t.input = PaxSQLiteColumn.int(stmt, offset + 2)
    t.read = PaxSQLiteColumn.int(stmt, offset + 3)
    t.write = PaxSQLiteColumn.int(stmt, offset + 4)
    t.output = PaxSQLiteColumn.int(stmt, offset + 5)
    t.costs = [
      Double(PaxSQLiteColumn.int64(stmt, offset + 6)) / 1_000_000,
      Double(PaxSQLiteColumn.int64(stmt, offset + 7)) / 1_000_000,
      Double(PaxSQLiteColumn.int64(stmt, offset + 8)) / 1_000_000,
      Double(PaxSQLiteColumn.int64(stmt, offset + 9)) / 1_000_000,
    ]
    t.cost = Double(PaxSQLiteColumn.int64(stmt, offset + 10)) / 1_000_000
    t.tpsSum = PaxSQLiteColumn.double(stmt, offset + 11)
    t.elapsedSum = PaxSQLiteColumn.double(stmt, offset + 12)
    t.tpsCount = PaxSQLiteColumn.int(stmt, offset + 13)
    t.elapsedCount = PaxSQLiteColumn.int(stmt, offset + 14)
    t.billedCosts = [
      Double(PaxSQLiteColumn.int64(stmt, offset + 15)) / 1_000_000,
      Double(PaxSQLiteColumn.int64(stmt, offset + 16)) / 1_000_000,
      Double(PaxSQLiteColumn.int64(stmt, offset + 17)) / 1_000_000,
      Double(PaxSQLiteColumn.int64(stmt, offset + 18)) / 1_000_000,
    ]
    t.unconfirmedChannel = PaxSQLiteColumn.int(stmt, offset + 19)
    return t
  }

  private static func materializeSorted(
    _ grouped: [BucketKey: (profileName: String, totals: AIUsageTotals)]
  ) -> [AIUsageBucket] {
    let keys = grouped.keys.sorted { lhs, rhs in
      if lhs.atMs != rhs.atMs { return lhs.atMs < rhs.atMs }
      let l = lhs.cli + lhs.profileID + lhs.model + lhs.serviceSource
      let r = rhs.cli + rhs.profileID + rhs.model + rhs.serviceSource
      return l < r
    }
    var out: [AIUsageBucket] = []
    out.reserveCapacity(keys.count)
    for key in keys {
      guard let client = AIClient(code: key.cli), let entry = grouped[key] else { continue }
      let source = AIServiceSource(rawValue: key.serviceSource) ?? .unknown
      out.append(
        AIUsageBucket(
          at: Date(timeIntervalSince1970: Double(key.atMs) / 1000),
          client: client,
          profileID: key.profileID,
          profileName: entry.profileName,
          modelID: key.model,
          totals: entry.totals,
          serviceSource: source
        ))
    }
    return out
  }
}
