import Foundation
import PaxClient
import SQLite3

extension PaxTrafficReadStore {
  /// Direct SQLite WAL drill-down for a single traffic object: reads object summary & trend
  /// from `traffic.db`, related targets from `app_domain_5m`, and recent connection facts
  /// from `logs.db` (`col_connections` + `col_identities`).
  public func queryTrafficDetail(
    query: TrafficDetailQuery,
    logsStore: PaxLogsReadStore = .shared,
    history: HistoryState = .init(),
    calendar: Calendar = .current
  ) async -> TrafficDetail? {
    guard let reader else { return nil }
    guard !query.rowID.isEmpty else { return nil }
    // DNS group drill-down uses specialized col_traffic_dns_v2 logic; keep fallback for DNS rows.
    guard query.dnsGroupID.isEmpty, query.rowID != "dns" else { return nil }

    let fallback = query.fallbackQuery ?? TrafficFilter()
    guard fallback.window != "minute" else { return nil }
    let spec = PaxTrafficWindowSpec.resolve(
      window: fallback.window, until: fallback.until, calendar: calendar)
    let fromMs = Int64((spec.from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let untilMs = Int64((spec.until.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard untilMs > fromMs else { return nil }

    let dimension = fallback.dimension.isEmpty ? "application" : fallback.dimension
    let directionFilter =
      (fallback.direction == "proxy" || fallback.direction == "direct") ? fallback.direction : nil
    let targetID = query.rowID
    let reclassifyProcess = (dimension == "application" || dimension == "system")
    let wantCategory: PaxProcessClassifier.Category =
      dimension == "application" ? .application : .system

    // Step 1: Read object summary, trend, exits, bases, latency histogram, and app_domain_5m from traffic.db.
    struct TrafficPart: Sendable {
      let summary: PaxCore.TrafficRow
      let trend: [TrafficPoint]
      let related: [TrafficRelated]
      let rawSourceKeys: Set<String>
    }

    let trafficPart: TrafficPart? =
      (try? await reader.withDatabase { db in
        let table = Self.chooseRollupTable(db, preferHourly: spec.preferHourly)
        let hasLastBucket = table == "traffic_1h" || table == "traffic_1d"
        let lastBucketExpr = hasLastBucket ? "last_bucket_ms" : "bucket_ms"
        let dimClause =
          reclassifyProcess
          ? "dimension IN ('application', 'system')"
          : "dimension = ? AND object = ?"
        let dirClause = directionFilter != nil ? " AND direction = ?" : ""

        let sql = """
          SELECT
            bucket_ms, object, route, direction, name, source_kind, route_name,
            up_bytes, down_bytes, new_conns, failures,
            latency_ms, latency_at_ms, max_latency_ms,
            latency_hist, rule_basis, \(lastBucketExpr)
          FROM \(table)
          WHERE bucket_ms >= ? AND bucket_ms < ? AND \(dimClause)\(dirClause);
          """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, fromMs)
        sqlite3_bind_int64(stmt, 2, untilMs)
        var bindIdx: Int32 = 3
        if !reclassifyProcess {
          sqlite3_bind_text(
            stmt, bindIdx, dimension, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
          bindIdx += 1
          sqlite3_bind_text(
            stmt, bindIdx, targetID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
          bindIdx += 1
        }
        if let directionFilter {
          sqlite3_bind_text(
            stmt, bindIdx, directionFilter, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }

        var acc: ObjectAccumulator?
        var trendBuckets: [Int64: (up: UInt64, down: UInt64)] = [:]
        var rawKeys = Set<String>()
        let stepMs = spec.stepSeconds * 1000

        while true {
          let rc = sqlite3_step(stmt)
          if rc == SQLITE_DONE { break }
          guard rc == SQLITE_ROW else { return nil }

          let bucketMs = PaxSQLiteColumn.int64(stmt, 0)
          let rawObj = PaxSQLiteColumn.string(stmt, 1)
          let routeID = PaxSQLiteColumn.string(stmt, 2)
          let dir = PaxSQLiteColumn.string(stmt, 3)
          let rawName = PaxSQLiteColumn.string(stmt, 4)
          let rawKind = PaxSQLiteColumn.string(stmt, 5)
          let routeName = PaxSQLiteColumn.string(stmt, 6)
          let up = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 7)))
          let down = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 8)))
          let conns = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 9)))
          let fails = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 10)))
          let latMs = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 11)))
          let latAtMs = PaxSQLiteColumn.int64(stmt, 12)
          let maxLatMs = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 13)))
          let histData = Self.blobData(stmt, 14)
          let basisData = Self.blobData(stmt, 15)
          let lastBucketMs = PaxSQLiteColumn.int64(stmt, 16)

          let effName: String
          let effKind: String
          if reclassifyProcess {
            let cls = PaxProcessClassifier.classify(
              objectID: rawObj, displayName: rawName, sourceKind: rawKind)
            guard cls.category == wantCategory && cls.id == targetID else { continue }
            effName = cls.name
            effKind = cls.kind.rawValue
          } else {
            effName = rawName.isEmpty ? rawObj : rawName
            effKind = rawKind
          }

          rawKeys.insert(rawObj)
          let binStart = fromMs + ((max(bucketMs, fromMs) - fromMs) / stepMs) * stepMs
          var tb = trendBuckets[binStart] ?? (0, 0)
          tb.up &+= up
          tb.down &+= down
          trendBuckets[binStart] = tb

          let activeMs = max(max(bucketMs, lastBucketMs), latAtMs)
          var cur = acc ?? ObjectAccumulator(id: targetID, name: effName, sourceKind: effKind)
          cur.add(
            routeID: routeID, routeName: routeName, direction: dir,
            up: up, down: down, conns: conns, fails: fails,
            latMs: latMs, latAtMs: latAtMs, maxLatMs: maxLatMs,
            activeMs: activeMs, histData: histData, basisData: basisData
          )
          acc = cur
        }

        guard let finalAcc = acc else { return nil }
        let related = Self.queryAppDomainRelated(
          db: db, dimension: dimension, targetID: targetID, rawSourceKeys: rawKeys,
          fromMs: fromMs, untilMs: untilMs)
        let trend = Self.buildTrendPoints(
          buckets: trendBuckets, fromMs: fromMs, untilMs: untilMs, stepMs: stepMs)
        return TrafficPart(
          summary: finalAcc.buildRow(), trend: trend, related: related, rawSourceKeys: rawKeys)
      }) ?? nil

    guard let trafficPart else { return nil }

    // Step 2: Read recent connections from logs.db (`col_connections` + `col_identities`).
    let connLimit = max(1, min(200, Int(query.limit == 0 ? 20 : query.limit)))
    let connResult = await logsStore.queryConnectionsForTrafficDetail(
      dimension: dimension, targetID: targetID, direction: directionFilter,
      relatedID: query.relatedID,
      from: spec.from, until: spec.until,
      search: query.connectionSearch, exitFilter: query.connectionExit,
      ruleFilter: query.connectionRule, groupConnections: query.groupConnections,
      cursor: query.cursor, limit: connLimit
    )

    var detail = TrafficDetail()
    detail.window = spec.window
    detail.from = spec.from
    detail.asOf = spec.until
    detail.readToken = "direct"
    detail.history = history
    detail.summary = trafficPart.summary
    detail.trend = trafficPart.trend
    detail.related = trafficPart.related
    detail.basis = trafficPart.summary.bases
    detail.connectionExits = trafficPart.summary.exits
    detail.connectionRules = trafficPart.summary.bases

    if let connResult {
      detail.items = connResult.items
      detail.connectionGroups = connResult.groups
      detail.targetGroupTotal = connResult.totalGroupCount
      detail.nextCursor = connResult.nextCursor
      detail.retainedConnectionCount = connResult.totalMatched
      detail.filteredConnectionCount = connResult.totalMatched
      detail.recentResponses = connResult.recentResponses
      detail.recentResponsesState = connResult.recentResponses.isEmpty ? "empty" : "ready"
      detail.summary.recentResponses = Array(connResult.recentResponses.suffix(20))
      detail.summary.recentResponsesState = detail.recentResponsesState
      detail.successful = connResult.successful
      detail.failed = connResult.failed
      detail.unmeasurable = connResult.unmeasurable
    } else {
      detail.aggregateOnly = true
    }
    return detail
  }

  private static func queryAppDomainRelated(
    db: OpaquePointer, dimension: String, targetID: String, rawSourceKeys: Set<String>,
    fromMs: Int64, untilMs: Int64
  ) -> [TrafficRelated] {
    var checkStmt: OpaquePointer?
    guard
      sqlite3_prepare_v2(
        db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='app_domain_5m' LIMIT 1;",
        -1, &checkStmt, nil) == SQLITE_OK,
      let checkStmt
    else { return [] }
    let exists = sqlite3_step(checkStmt) == SQLITE_ROW
    sqlite3_finalize(checkStmt)
    guard exists else { return [] }

    if dimension == "domain" {
      let sql = """
        SELECT source_key, COALESCE(SUM(down_bytes), 0), COUNT(*)
        FROM app_domain_5m
        WHERE bucket_ms >= ? AND bucket_ms < ? AND target_id = ?
        GROUP BY source_key
        ORDER BY SUM(down_bytes) DESC
        LIMIT 30;
        """
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_int64(stmt, 1, fromMs)
      sqlite3_bind_int64(stmt, 2, untilMs)
      sqlite3_bind_text(stmt, 3, targetID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      var out: [TrafficRelated] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        let key = PaxSQLiteColumn.string(stmt, 0)
        let cls = PaxProcessClassifier.classify(objectID: key)
        var rel = TrafficRelated()
        rel.id = cls.id
        rel.name = cls.name
        rel.download = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 1)))
        rel.connections = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 2)))
        out.append(rel)
      }
      return out
    }

    guard !rawSourceKeys.isEmpty else { return [] }
    let keys = Array(rawSourceKeys)
    let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ",")
    let sql = """
      SELECT target_id, MAX(target_name), COALESCE(SUM(down_bytes), 0), COUNT(*)
      FROM app_domain_5m
      WHERE bucket_ms >= ? AND bucket_ms < ? AND source_key IN (\(placeholders))
      GROUP BY target_id
      ORDER BY SUM(down_bytes) DESC
      LIMIT 30;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromMs)
    sqlite3_bind_int64(stmt, 2, untilMs)
    for (idx, k) in keys.enumerated() {
      sqlite3_bind_text(stmt, Int32(idx + 3), k, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    var out: [TrafficRelated] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      let tid = PaxSQLiteColumn.string(stmt, 0)
      let tname = PaxSQLiteColumn.string(stmt, 1)
      var rel = TrafficRelated()
      rel.id = tid
      rel.name = tname.isEmpty ? tid : tname
      rel.download = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 2)))
      rel.connections = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 3)))
      out.append(rel)
    }
    return out
  }
}

