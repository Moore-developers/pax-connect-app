import Foundation
import PaxClient
import SQLite3

extension PaxTrafficReadStore {
  /// 活跃优先（120 秒内有活动）+ 按体量降序排序。
  static func sortActiveFirst(_ rows: [TrafficRow], activeCutoff: Date) -> [TrafficRow] {
    rows.sorted { a, b in
      let aLive = (a.lastActiveAt ?? .distantPast) >= activeCutoff
      let bLive = (b.lastActiveAt ?? .distantPast) >= activeCutoff
      if aLive != bLive { return aLive }
      let lTotal = a.upload &+ a.download
      let rTotal = b.upload &+ b.download
      if lTotal != rTotal { return lTotal > rTotal }
      if a.connections != b.connections { return a.connections > b.connections }
      let lActive = a.lastActiveAt ?? .distantPast
      let rActive = b.lastActiveAt ?? .distantPast
      if lActive != rActive { return lActive > rActive }
      return a.id < b.id
    }
  }

  /// 为不同维度补齐 DNS 解析汇总、未归属底层流量、以及域名关联应用摘要。
  static func hydrateTelemetryExtras(
    db: OpaquePointer, table: String, fromMs: Int64, untilMs: Int64,
    dimension: String, page: inout TrafficPage
  ) {
    if dimension == "system" {
      page.dnsSummary = loadDNSSummary(db: db, table: table, fromMs: fromMs, untilMs: untilMs)
    }
    if dimension == "application" || dimension == "anomaly" {
      page.unknownSource = loadUnknownSource(db: db, table: table, fromMs: fromMs, untilMs: untilMs)
    }
    if dimension == "domain", !page.items.isEmpty {
      hydrateDomainApplications(db: db, fromMs: fromMs, untilMs: untilMs, items: &page.items)
    }
  }

  /// 独立「异常」Tab 直查：汇总超时/高失败、高延迟与被策略阻断的对象。
  static func executeAnomalyPageQuery(
    db: OpaquePointer,
    filter: TrafficFilter,
    history: HistoryState,
    spec: PaxTrafficWindowSpec
  ) -> TrafficPage? {
    let fromMs = Int64((spec.from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let untilMs = Int64((spec.until.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard untilMs > fromMs else { return nil }

    let mode = filter.direction // "all" | "proxy" (超时失败) | "direct" (已阻断)
    let searchNeedle = filter.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let offset = Self.parseOffsetCursor(filter.cursor)
    let limit = max(1, min(200, Int(filter.limit == 0 ? 15 : filter.limit)))
    let table = Self.chooseRollupTable(
      db, preferHourly: spec.preferHourly, preferDaily: spec.preferDaily)
    let hasLastBucket = table == "traffic_1h" || table == "traffic_1d"
    let lastBucketExpr = hasLastBucket ? "last_bucket_ms" : "bucket_ms"

    let sql = """
      SELECT
        bucket_ms, dimension, object, route, direction,
        name, source_kind, route_name,
        up_bytes, down_bytes, new_conns, failures,
        latency_ms, latency_at_ms, max_latency_ms,
        latency_hist, \(lastBucketExpr)
      FROM \(table)
      WHERE bucket_ms >= ? AND bucket_ms < ?
        AND dimension IN ('application', 'system', 'domain');
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromMs)
    sqlite3_bind_int64(stmt, 2, untilMs)

    var accumulators: [String: ObjectAccumulator] = [:]
    var classifyCache: [String: PaxProcessClassifier.Result] = [:]

    while sqlite3_step(stmt) == SQLITE_ROW {
      let bucketMs = PaxSQLiteColumn.int64(stmt, 0)
      let rowDim = PaxSQLiteColumn.string(stmt, 1)
      let rawObj = PaxSQLiteColumn.string(stmt, 2)
      let routeID = PaxSQLiteColumn.string(stmt, 3)
      let dir = PaxSQLiteColumn.string(stmt, 4)
      let rawName = PaxSQLiteColumn.string(stmt, 5)
      let rawKind = PaxSQLiteColumn.string(stmt, 6)
      let routeName = PaxSQLiteColumn.string(stmt, 7)
      let up = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 8)))
      let down = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 9)))
      let conns = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 10)))
      let fails = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 11)))
      let latMs = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 12)))
      let latAtMs = PaxSQLiteColumn.int64(stmt, 13)
      let maxLatMs = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 14)))
      let histLen = Int(sqlite3_column_bytes(stmt, 15))
      let histPtr = histLen > 0 ? sqlite3_column_blob(stmt, 15) : nil
      let lastBucketMs = PaxSQLiteColumn.int64(stmt, 16)

      if rowDim == "domain" && rawObj == "target:ip-only" { continue }

      let key: String
      let effName: String
      let effKind: String
      if rowDim == "application" || rowDim == "system" {
        let cls: PaxProcessClassifier.Result
        if let cached = classifyCache[rawObj] {
          cls = cached
        } else {
          let computed = PaxProcessClassifier.classify(
            objectID: rawObj, displayName: rawName, sourceKind: rawKind)
          classifyCache[rawObj] = computed
          cls = computed
        }
        key = cls.id
        effName = cls.name
        effKind = cls.category == .system ? "system" : "application"
      } else {
        key = "domain:\(rawObj)"
        effName = rawName.isEmpty ? rawObj : rawName
        effKind = "domain"
      }

      if !searchNeedle.isEmpty {
        let matched =
          effName.lowercased().contains(searchNeedle)
          || rawObj.lowercased().contains(searchNeedle)
          || routeName.lowercased().contains(searchNeedle)
        if !matched { continue }
      }

      let activeMs = max(max(bucketMs, lastBucketMs), latAtMs)
      var acc = accumulators[key] ?? ObjectAccumulator(id: rawObj, name: effName, sourceKind: effKind)
      if effKind == "application" || effKind == "system" {
        acc = accumulators[key] ?? ObjectAccumulator(id: key, name: effName, sourceKind: effKind)
      }
      acc.addFast(
        bucketMs: bucketMs, rawDim: rowDim, rawObj: rawObj,
        routeID: routeID, routeName: routeName, direction: dir,
        up: up, down: down, conns: conns, fails: fails,
        latMs: latMs, latAtMs: latAtMs, maxLatMs: maxLatMs,
        activeMs: activeMs, histPtr: histPtr, histLen: histLen)
      accumulators[key] = acc
    }

    let built: [(key: String, row: TrafficRow, severity: Int, issueCount: UInt64)] = accumulators
      .compactMap { key, acc in
        let row = acc.buildRow()
        let nonBlockedFail =
          row.failedCount > row.blockedCount ? row.failedCount - row.blockedCount : 0
        let failRatio =
          row.connections > 0 ? Double(nonBlockedFail) / Double(row.connections) : 0
        let p50 = row.p50MS > 0 ? row.p50MS : row.latestLatencyMS
        let isDirect = (row.exits.first?.direction ?? row.direction) == "direct"
        let hasTimeoutIssue =
          (nonBlockedFail >= 5 && failRatio >= 0.25)
          || (p50 >= (isDirect ? 260 : 1800))
        let hasBlocked = row.blockedCount > 0

        let include: Bool
        switch mode {
        case "proxy": include = hasTimeoutIssue
        case "direct": include = hasBlocked
        default: include = hasTimeoutIssue || hasBlocked
        }
        guard include else { return nil }

        let severity: Int
        if nonBlockedFail >= 5 && failRatio >= 0.40 {
          severity = 3
        } else if hasBlocked && (row.upload &+ row.download) == 0 {
          severity = 3
        } else if hasTimeoutIssue {
          severity = 2
        } else {
          severity = 1
        }
        let issueCount = nonBlockedFail &+ row.blockedCount
        return (key, row, severity, issueCount)
      }

    let activeCutoff = spec.until.addingTimeInterval(-120)
    let sorted = built.sorted { a, b in
      let aLive = (a.row.lastActiveAt ?? .distantPast) >= activeCutoff
      let bLive = (b.row.lastActiveAt ?? .distantPast) >= activeCutoff
      if aLive != bLive { return aLive }
      if a.severity != b.severity { return a.severity > b.severity }
      if a.issueCount != b.issueCount { return a.issueCount > b.issueCount }
      let lt = a.row.upload &+ a.row.download
      let rt = b.row.upload &+ b.row.download
      if lt != rt { return lt > rt }
      return a.row.id < b.row.id
    }

    var page = TrafficPage()
    page.window = spec.window
    page.from = spec.from
    page.asOf = spec.until
    page.readToken = "direct"
    page.history = history
    page.totalRows = UInt64(sorted.count)
    page.upload = sorted.reduce(0) { $0 &+ $1.row.upload }
    page.download = sorted.reduce(0) { $0 &+ $1.row.download }
    page.connections = sorted.reduce(0) { $0 &+ $1.row.connections }

    if offset < sorted.count {
      let end = min(sorted.count, offset + limit)
      var slice = sorted[offset..<end].map(\.row)
      for idx in slice.indices {
        let key = sorted[offset + idx].key
        if let pk = accumulators[key]?.latestPK,
          let blob = Self.loadRuleBasisByPK(db: db, table: table, pk: pk)
        {
          let decoded = PaxRuleBasisDecoder.decode(blob, direction: pk.direction)
          slice[idx].bases = decoded.bases.sorted { $0.connections > $1.connections }
          slice[idx].latestMatch = decoded.latestMatch
        }
      }
      page.items = slice
      if end < sorted.count { page.nextCursor = "offset:\(end)" }
    }
    page.unknownSource = loadUnknownSource(db: db, table: table, fromMs: fromMs, untilMs: untilMs)
    return page
  }

  // MARK: - Helpers

  private static func loadDNSSummary(
    db: OpaquePointer, table: String, fromMs: Int64, untilMs: Int64
  ) -> TrafficRow? {
    let hasLastBucket = table == "traffic_1h" || table == "traffic_1d"
    let lastBucketExpr = hasLastBucket ? "last_bucket_ms" : "bucket_ms"
    let sql = """
      SELECT bucket_ms, route, route_name, direction,
             new_conns, failures, latency_ms, latency_at_ms, max_latency_ms,
             latency_hist, \(lastBucketExpr)
      FROM \(table)
      WHERE bucket_ms >= ? AND bucket_ms < ? AND dimension = 'dns';
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromMs)
    sqlite3_bind_int64(stmt, 2, untilMs)

    var acc = ObjectAccumulator(id: "dns", name: "系统 DNS 解析汇总", sourceKind: "dns")
    var found = false
    while sqlite3_step(stmt) == SQLITE_ROW {
      found = true
      let bucketMs = PaxSQLiteColumn.int64(stmt, 0)
      let routeID = PaxSQLiteColumn.string(stmt, 1)
      let routeName = PaxSQLiteColumn.string(stmt, 2)
      let dir = PaxSQLiteColumn.string(stmt, 3)
      let conns = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4)))
      let fails = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 5)))
      let latMs = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 6)))
      let latAtMs = PaxSQLiteColumn.int64(stmt, 7)
      let maxLatMs = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 8)))
      let histLen = Int(sqlite3_column_bytes(stmt, 9))
      let histPtr = histLen > 0 ? sqlite3_column_blob(stmt, 9) : nil
      let lastBucketMs = PaxSQLiteColumn.int64(stmt, 10)
      let activeMs = max(max(bucketMs, lastBucketMs), latAtMs)
      let effDir = dir == "proxy" ? "proxy" : "direct"
      let effRoute = routeName.isEmpty ? "Pax DNS" : routeName
      acc.addFast(
        bucketMs: bucketMs, rawDim: "dns", rawObj: "dns",
        routeID: routeID, routeName: effRoute, direction: effDir,
        up: 0, down: 0, conns: conns, fails: fails,
        latMs: latMs, latAtMs: latAtMs, maxLatMs: maxLatMs,
        activeMs: activeMs, histPtr: histPtr, histLen: histLen)
    }
    guard found, acc.connections > 0 else { return nil }
    var row = acc.buildRow()
    row.kind = "dns"
    row.bytesKnown = false
    row.sourceLabel = "mDNSResponder · FakeIP / DoH"
    row.basis = "FakeIP + 分流解析"
    if row.routeName.isEmpty { row.routeName = "Pax DNS" }
    return row
  }

  private static func loadUnknownSource(
    db: OpaquePointer, table: String, fromMs: Int64, untilMs: Int64
  ) -> TrafficRow? {
    let hasLastBucket = table == "traffic_1h" || table == "traffic_1d"
    let lastBucketExpr = hasLastBucket ? "last_bucket_ms" : "bucket_ms"
    let sql = """
      SELECT bucket_ms, route, route_name, direction,
             up_bytes, down_bytes, new_conns, failures, \(lastBucketExpr)
      FROM \(table)
      WHERE bucket_ms >= ? AND bucket_ms < ? AND dimension = 'unknown';
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromMs)
    sqlite3_bind_int64(stmt, 2, untilMs)

    var acc = ObjectAccumulator(id: "unknown", name: "未识别来源", sourceKind: "unknown")
    var found = false
    while sqlite3_step(stmt) == SQLITE_ROW {
      found = true
      let bucketMs = PaxSQLiteColumn.int64(stmt, 0)
      let routeID = PaxSQLiteColumn.string(stmt, 1)
      let routeName = PaxSQLiteColumn.string(stmt, 2)
      let dir = PaxSQLiteColumn.string(stmt, 3)
      let up = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4)))
      let down = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 5)))
      let conns = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 6)))
      let fails = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 7)))
      let lastBucketMs = PaxSQLiteColumn.int64(stmt, 8)
      acc.addFast(
        bucketMs: bucketMs, rawDim: "unknown", rawObj: "unknown",
        routeID: routeID, routeName: routeName, direction: dir,
        up: up, down: down, conns: conns, fails: fails,
        latMs: 0, latAtMs: 0, maxLatMs: 0,
        activeMs: max(bucketMs, lastBucketMs), histPtr: nil, histLen: 0)
    }
    guard found, acc.connections > 0 || (acc.upload &+ acc.download) > 0 else { return nil }
    return acc.buildRow()
  }

  /// 从 `app_domain_5m` 为可见域名行补齐访问应用摘要（如 `Antigravity 等 2 应用`）。
  private static func hydrateDomainApplications(
    db: OpaquePointer, fromMs: Int64, untilMs: Int64, items: inout [TrafficRow]
  ) {
    let targetIDs = items.map(\.objectID).filter { !$0.isEmpty }
    guard !targetIDs.isEmpty else { return }
    let placeholders = Array(repeating: "?", count: targetIDs.count).joined(separator: ",")
    let sql = """
      SELECT target_id, source_key, SUM(up_bytes + down_bytes) AS total_bytes
      FROM app_domain_5m
      WHERE bucket_ms >= ? AND bucket_ms < ? AND target_id IN (\(placeholders))
      GROUP BY target_id, source_key
      ORDER BY total_bytes DESC;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromMs)
    sqlite3_bind_int64(stmt, 2, untilMs)
    for (idx, tid) in targetIDs.enumerated() {
      sqlite3_bind_text(
        stmt, Int32(idx + 3), tid, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    var appsByTarget: [String: [String]] = [:]
    while sqlite3_step(stmt) == SQLITE_ROW {
      let target = PaxSQLiteColumn.string(stmt, 0)
      let rawKey = PaxSQLiteColumn.string(stmt, 1)
      let display = readableSourceAppName(rawKey)
      guard !display.isEmpty else { continue }
      var list = appsByTarget[target] ?? []
      if !list.contains(display) {
        list.append(display)
        appsByTarget[target] = list
      }
    }

    for idx in items.indices {
      guard let apps = appsByTarget[items[idx].objectID], !apps.isEmpty else { continue }
      if apps.count == 1 {
        items[idx].sourceLabel = apps[0]
      } else {
        items[idx].sourceLabel = "\(apps[0]) 等 \(apps.count) 应用"
      }
    }
  }

  private static func readableSourceAppName(_ rawKey: String) -> String {
    let stripped: String
    let hintKind: String
    if rawKey.hasPrefix("app:") {
      stripped = String(rawKey.dropFirst(4))
      hintKind = "app"
    } else if rawKey.hasPrefix("system:") {
      stripped = String(rawKey.dropFirst(7))
      hintKind = "system"
    } else {
      stripped = rawKey
      hintKind = ""
    }
    if stripped.isEmpty || stripped == "unknown" { return "" }
    let cls = PaxProcessClassifier.classify(
      objectID: stripped, displayName: "", sourceKind: hintKind)
    let name = cls.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalized: String
    if !name.isEmpty && !name.hasPrefix("com.") && !name.hasPrefix("process:") {
      normalized = name
    } else if let last = stripped.split(separator: "/").last, !last.isEmpty {
      let token = String(last)
      if token.contains("."), let tail = token.split(separator: ".").last {
        normalized = String(tail)
      } else {
        normalized = token
      }
    } else {
      normalized = name
    }
    switch normalized.lowercased() {
    case "xinwechat": return "WeChat"
    case "antigravity": return "Antigravity"
    default: return normalized
    }
  }
}
