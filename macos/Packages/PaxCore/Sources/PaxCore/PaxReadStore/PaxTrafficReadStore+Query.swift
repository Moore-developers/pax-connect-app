import Foundation
import PaxClient
import SQLite3

extension PaxTrafficReadStore {
  /// Full direct SQLite WAL query serving `RoutingWorkbench` across `3h` / `24h` / `today`
  /// / `yesterday` / `7d` / `week` / `30d` / `month` windows with trend bucketing,
  /// `latency_hist` P50/P95 computation, `rule_basis` decoding, search, and pagination.
  public func queryTrafficPage(
    filter: TrafficFilter,
    history: HistoryState = .init(),
    logsStore: PaxLogsReadStore = .shared,
    calendar: Calendar = .current
  ) async -> TrafficPage? {
    guard let reader else { return nil }
    guard filter.window != "minute" else { return nil }
    guard var page = (try? await reader.withDatabase { db in
      Self.executeTrafficPageQuery(db: db, filter: filter, history: history, calendar: calendar)
    }) ?? nil else { return nil }
    await Self.hydrateRecentResponsesFromLogs(
      page: &page, dimension: filter.dimension, direction: filter.direction, logsStore: logsStore)
    return page
  }

  static func executeTrafficPageQuery(
    db: OpaquePointer,
    filter: TrafficFilter,
    history: HistoryState = .init(),
    calendar: Calendar = .current
  ) -> TrafficPage? {
    let spec = PaxTrafficWindowSpec.resolve(
      window: filter.window, until: filter.until, calendar: calendar)
    let fromMs = Int64((spec.from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let untilMs = Int64((spec.until.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard untilMs > fromMs else { return nil }

    let dimension = filter.dimension.isEmpty ? "application" : filter.dimension
    if dimension == "anomaly" {
      return executeAnomalyPageQuery(db: db, filter: filter, history: history, spec: spec)
    }
    let directionFilter =
      (filter.direction == "proxy" || filter.direction == "direct") ? filter.direction : nil
    let searchNeedle = filter.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let offset = Self.parseOffsetCursor(filter.cursor)
    let limit = max(1, min(200, Int(filter.limit == 0 ? 15 : filter.limit)))
    let reclassifyProcess = (dimension == "application" || dimension == "system")

    let table = Self.chooseRollupTable(
      db, preferHourly: spec.preferHourly, preferDaily: spec.preferDaily)
    let hasLastBucket = table == "traffic_1h" || table == "traffic_1d"
      let dimClause =
        reclassifyProcess ? "dimension IN ('application', 'system')" : "dimension = ?"
      let dirClause = directionFilter != nil ? " AND direction = ?" : ""
      let lastBucketExpr = hasLastBucket ? "last_bucket_ms" : "bucket_ms"

      let searchColExpr = searchNeedle.isEmpty ? "''" : "search"
      let sql = """
        SELECT
          bucket_ms, dimension, object, route, direction,
          name, source_kind, route_name,
          up_bytes, down_bytes, new_conns, failures,
          latency_ms, latency_at_ms, max_latency_ms,
          latency_hist, \(searchColExpr), \(lastBucketExpr)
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
      }
      if let directionFilter {
        sqlite3_bind_text(
          stmt, bindIdx, directionFilter, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      }

      var accumulators: [String: ObjectAccumulator] = [:]
      var trendBuckets: [Int64: (up: UInt64, down: UInt64)] = [:]
      var classifyCache: [String: PaxProcessClassifier.Result] = [:]
      var systemUpload: UInt64 = 0
      var systemDownload: UInt64 = 0
      let stepMs = spec.stepSeconds * 1000
      let wantCategory: PaxProcessClassifier.Category =
        dimension == "application" ? .application : .system

      while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }

        let bucketMs = PaxSQLiteColumn.int64(stmt, 0)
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
        let searchCol = searchNeedle.isEmpty ? "" : PaxSQLiteColumn.string(stmt, 16)
        let lastBucketMs = PaxSQLiteColumn.int64(stmt, 17)

        let effObjID: String
        let effName: String
        let effKind: String
        if reclassifyProcess {
          let cls: PaxProcessClassifier.Result
          if let cached = classifyCache[rawObj] {
            cls = cached
          } else {
            let computed = PaxProcessClassifier.classify(
              objectID: rawObj, displayName: rawName, sourceKind: rawKind)
            classifyCache[rawObj] = computed
            cls = computed
          }
          if cls.category != wantCategory {
            if dimension == "application" && cls.category == .system {
              systemUpload &+= up
              systemDownload &+= down
            }
            continue
          }
          effObjID = cls.id
          effName = cls.name
          effKind = cls.kind.rawValue
        } else {
          effObjID = rawObj
          effName = rawName.isEmpty ? rawObj : rawName
          effKind = rawKind
        }

        if !searchNeedle.isEmpty {
          let matched =
            effName.lowercased().contains(searchNeedle)
            || effObjID.lowercased().contains(searchNeedle)
            || routeName.lowercased().contains(searchNeedle)
            || searchCol.lowercased().contains(searchNeedle)
          if !matched { continue }
        }

        // Accumulate window-wide trend bin.
        let binStart = fromMs + ((max(bucketMs, fromMs) - fromMs) / stepMs) * stepMs
        var tb = trendBuckets[binStart] ?? (0, 0)
        tb.up &+= up
        tb.down &+= down
        trendBuckets[binStart] = tb

        let activeMs = max(max(bucketMs, lastBucketMs), latAtMs)
        let rowDim = PaxSQLiteColumn.string(stmt, 1)
        var acc = accumulators[effObjID] ?? ObjectAccumulator(
          id: effObjID, name: effName, sourceKind: effKind)
        acc.addFast(
          bucketMs: bucketMs, rawDim: rowDim, rawObj: rawObj,
          routeID: routeID, routeName: routeName, direction: dir,
          up: up, down: down, conns: conns, fails: fails,
          latMs: latMs, latAtMs: latAtMs, maxLatMs: maxLatMs,
          activeMs: activeMs, histPtr: histPtr, histLen: histLen
        )
        accumulators[effObjID] = acc
      }

      let activeCutoff = spec.until.addingTimeInterval(-120)
      let allRows = Self.sortActiveFirst(accumulators.values.map { $0.buildRow() }, activeCutoff: activeCutoff)

      var page = TrafficPage()
      page.window = spec.window
      page.from = spec.from
      page.asOf = spec.until
      page.readToken = "direct"
      page.history = history
      page.totalRows = UInt64(allRows.count)
      page.upload = allRows.reduce(0) { $0 &+ $1.upload }
      page.download = allRows.reduce(0) { $0 &+ $1.download }
      page.connections = allRows.reduce(0) { $0 &+ $1.connections }
      page.systemUpload = systemUpload
      page.systemDownload = systemDownload
      page.trend = Self.buildTrendPoints(
        buckets: trendBuckets, fromMs: fromMs, untilMs: untilMs, stepMs: stepMs)

      if offset < allRows.count {
        let end = min(allRows.count, offset + limit)
        var slice = Array(allRows[offset..<end])
        // Hydrate latest rule_basis via O(1) PRIMARY KEY point lookup for returned rows only.
        for idx in slice.indices {
          let rowID = slice[idx].id
          if let pk = accumulators[rowID]?.latestPK,
            let blob = Self.loadRuleBasisByPK(db: db, table: table, pk: pk)
          {
            let decoded = PaxRuleBasisDecoder.decode(blob, direction: pk.direction)
            slice[idx].bases = decoded.bases.sorted { $0.connections > $1.connections }
            slice[idx].latestMatch = decoded.latestMatch
          }
        }
        page.items = slice
        if end < allRows.count {
          page.nextCursor = "offset:\(end)"
        }
      }
      Self.hydrateTelemetryExtras(
        db: db, table: table, fromMs: fromMs, untilMs: untilMs, dimension: dimension, page: &page)
      return page
  }
}

// MARK: - Internal Rollup Accumulators & Helpers

extension PaxTrafficReadStore {
  struct ObjectAccumulator {
    let id: String
    var name: String
    var sourceKind: String
    var upload: UInt64 = 0
    var download: UInt64 = 0
    var connections: UInt64 = 0
    var failures: UInt64 = 0
    var blocked: UInt64 = 0
    var maxLatencyMS: UInt64 = 0
    var latestLatencyMS: UInt64 = 0
    var latestLatencyAtMs: Int64 = 0
    var lastActiveMs: Int64 = 0
    var histogram = PaxLogHistogram32()
    var bucketLatencies: [(atMs: Int64, ms: UInt64)] = []
    var exits: [String: TrafficExit] = [:]
    struct RowPK {
      let bucketMs: Int64
      let dimension: String
      let object: String
      let route: String
      let direction: String
    }

    var latestBasisAtMs: Int64 = -1
    var latestBasisDir = ""
    var latestBasisBlob: Data? = nil
    var latestPK: RowPK? = nil

    mutating func addFast(
      bucketMs: Int64, rawDim: String, rawObj: String,
      routeID: String, routeName: String, direction: String,
      up: UInt64, down: UInt64, conns: UInt64, fails: UInt64,
      latMs: UInt64, latAtMs: Int64, maxLatMs: UInt64, activeMs: Int64,
      histPtr: UnsafeRawPointer?, histLen: Int
    ) {
      upload &+= up
      download &+= down
      connections &+= conns
      failures &+= fails
      if direction == "blocked" {
        blocked &+= fails > 0 ? fails : conns
      }
      if maxLatMs > maxLatencyMS { maxLatencyMS = maxLatMs }
      if latAtMs > 0 && latAtMs >= latestLatencyAtMs {
        latestLatencyAtMs = latAtMs
        latestLatencyMS = latMs
      }
      if latMs > 0 {
        let ts = latAtMs > 0 ? latAtMs : bucketMs
        bucketLatencies.append((atMs: ts, ms: latMs))
      }
      if activeMs >= lastActiveMs {
        lastActiveMs = activeMs
        latestPK = RowPK(
          bucketMs: bucketMs, dimension: rawDim, object: rawObj,
          route: routeID, direction: direction)
      }
      if let histPtr, histLen > 0 {
        histogram.mergeSQLiteBlob(histPtr, count: histLen)
      }
      let exitKey = "\(routeID)\0\(direction)"
      if var ex = exits[exitKey] {
        ex.upload &+= up
        ex.download &+= down
        ex.connections &+= conns
        if ex.routeName.isEmpty && !routeName.isEmpty { ex.routeName = routeName }
        exits[exitKey] = ex
      } else {
        var ex = TrafficExit()
        ex.routeID = routeID
        ex.routeName = routeName
        ex.direction = direction
        ex.upload = up
        ex.download = down
        ex.connections = conns
        exits[exitKey] = ex
      }
    }

    mutating func add(
      routeID: String, routeName: String, direction: String,
      up: UInt64, down: UInt64, conns: UInt64, fails: UInt64,
      latMs: UInt64, latAtMs: Int64, maxLatMs: UInt64, activeMs: Int64,
      histData: Data?, basisData: Data?
    ) {
      upload &+= up
      download &+= down
      connections &+= conns
      failures &+= fails
      if direction == "blocked" {
        blocked &+= fails > 0 ? fails : conns
      }
      if maxLatMs > maxLatencyMS { maxLatencyMS = maxLatMs }
      if latAtMs > 0 && latAtMs >= latestLatencyAtMs {
        latestLatencyAtMs = latAtMs
        latestLatencyMS = latMs
      }
      if latMs > 0 {
        let ts = latAtMs > 0 ? latAtMs : activeMs
        bucketLatencies.append((atMs: ts, ms: latMs))
      }
      if activeMs > lastActiveMs { lastActiveMs = activeMs }

      if let histData, !histData.isEmpty {
        histogram.merge(PaxLogHistogram32.decode(histData))
      }
      if let basisData, !basisData.isEmpty, activeMs >= latestBasisAtMs {
        latestBasisAtMs = activeMs
        latestBasisDir = direction
        latestBasisBlob = basisData
      }

      let exitKey = "\(routeID)\0\(direction)"
      if var ex = exits[exitKey] {
        ex.upload &+= up
        ex.download &+= down
        ex.connections &+= conns
        if ex.routeName.isEmpty && !routeName.isEmpty { ex.routeName = routeName }
        exits[exitKey] = ex
      } else {
        var ex = TrafficExit()
        ex.routeID = routeID
        ex.routeName = routeName
        ex.direction = direction
        ex.upload = up
        ex.download = down
        ex.connections = conns
        exits[exitKey] = ex
      }
    }

    func buildRow() -> PaxCore.TrafficRow {
      var row = PaxCore.TrafficRow()
      row.id = id
      row.objectID = id
      row.name = name.isEmpty ? id : name
      row.sourceKind = sourceKind
      row.upload = upload
      row.download = download
      row.connections = connections
      row.failedCount = failures
      row.blockedCount = blocked

      let sortedExits = exits.values.sorted { a, b in
        let l = a.upload &+ a.download
        let r = b.upload &+ b.download
        return l == r ? a.connections > b.connections : l > r
      }
      row.exits = sortedExits
      let distinctDirs = Set(sortedExits.map(\.direction).filter { !$0.isEmpty })
      if distinctDirs.count == 1, let only = distinctDirs.first {
        row.direction = only
      } else if distinctDirs.count > 1 {
        row.direction = "mixed"
      } else {
        row.direction = "unknown"
      }
      if let primary = sortedExits.first {
        row.routeID = primary.routeID
        row.routeName = primary.routeName
      }

      let validCount = histogram.count
      row.validLatencyCount = validCount
      row.latencyAggregated = validCount > 0
      if validCount > 0 {
        let cap = max(maxLatencyMS, latestLatencyMS)
        row.p50MS = histogram.quantile(percentile: 50, maximum: cap)
        row.p95MS = histogram.quantile(percentile: 95, maximum: cap)
        row.slowestLatencyMS = cap
        row.slowestMS = cap
        row.latencyKnown = true
        row.establishmentKnown = true
      } else if maxLatencyMS > 0 || latestLatencyAtMs > 0 {
        row.slowestLatencyMS = max(maxLatencyMS, latestLatencyMS)
        row.slowestMS = row.slowestLatencyMS
        row.latencyKnown = true
      }
      if latestLatencyAtMs > 0 {
        row.latestLatencyMS = latestLatencyMS
        row.latestLatencyAt = Date(timeIntervalSince1970: Double(latestLatencyAtMs) / 1000)
      }
      if !bucketLatencies.isEmpty {
        let sorted = bucketLatencies.sorted { $0.atMs < $1.atMs }.suffix(20)
        row.recentResponses = sorted.enumerated().map { idx, sample in
          TrafficResponsePoint(
            connectionKey: "bucket:\(id):\(sample.atMs):\(idx)",
            startedAt: Date(timeIntervalSince1970: Double(sample.atMs) / 1000.0),
            milliseconds: sample.ms)
        }
        row.recentResponsesState = "ready"
        if row.latestLatencyMS == 0, let last = sorted.last {
          row.latestLatencyMS = last.ms
          row.latestLatencyAt = Date(timeIntervalSince1970: Double(last.atMs) / 1000.0)
          row.latencyKnown = true
        }
      } else {
        row.recentResponsesState = "ready"
      }
      if lastActiveMs > 0 {
        row.lastActiveAt = Date(timeIntervalSince1970: Double(lastActiveMs) / 1000)
      }

      if let blob = latestBasisBlob {
        let decoded = PaxRuleBasisDecoder.decode(blob, direction: latestBasisDir)
        row.bases = decoded.bases.sorted { $0.connections > $1.connections }
        row.latestMatch = decoded.latestMatch
      }
      return row
    }
  }

  static func loadRuleBasisByPK(
    db: OpaquePointer, table: String, pk: ObjectAccumulator.RowPK
  ) -> Data? {
    let sql = """
      SELECT rule_basis FROM \(table)
      WHERE bucket_ms = ? AND dimension = ? AND object = ? AND route = ? AND direction = ?
      LIMIT 1;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, pk.bucketMs)
    sqlite3_bind_text(stmt, 2, pk.dimension, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_text(stmt, 3, pk.object, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_text(stmt, 4, pk.route, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_text(stmt, 5, pk.direction, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
    return blobData(stmt, 0)
  }

  static func parseOffsetCursor(_ cursor: String) -> Int {
    guard cursor.hasPrefix("offset:"), let n = Int(cursor.dropFirst(7)), n >= 0 else { return 0 }
    return n
  }

  static func blobData(_ stmt: OpaquePointer, _ index: Int32) -> Data? {
    let byteCount = sqlite3_column_bytes(stmt, index)
    guard byteCount > 0, let ptr = sqlite3_column_blob(stmt, index) else { return nil }
    return Data(bytes: ptr, count: Int(byteCount))
  }

  static func chooseRollupTable(
    _ db: OpaquePointer, preferHourly: Bool, preferDaily: Bool = false
  ) -> String {
    func exists(_ name: String) -> Bool {
      var stmt: OpaquePointer?
      let sql = "SELECT 1 FROM sqlite_master WHERE type='table' AND name='\(name)' LIMIT 1;"
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
      defer { sqlite3_finalize(stmt) }
      return sqlite3_step(stmt) == SQLITE_ROW
    }
    if preferDaily && exists("traffic_1d") { return "traffic_1d" }
    if preferHourly && exists("traffic_1h") { return "traffic_1h" }
    return "traffic_5m"
  }

  static func buildTrendPoints(
    buckets: [Int64: (up: UInt64, down: UInt64)],
    fromMs: Int64, untilMs: Int64, stepMs: Int64
  ) -> [TrafficPoint] {
    guard stepMs > 0, untilMs > fromMs else { return [] }
    let totalSlots = Int(min(400, (untilMs - fromMs + stepMs - 1) / stepMs))
    var points: [TrafficPoint] = []
    points.reserveCapacity(totalSlots)
    for i in 0..<totalSlots {
      let slotMs = fromMs + Int64(i) * stepMs
      var pt = TrafficPoint()
      pt.at = Date(timeIntervalSince1970: Double(slotMs) / 1000)
      pt.seconds = UInt32(stepMs / 1000)
      if let v = buckets[slotMs] {
        pt.upload = v.up
        pt.download = v.down
      }
      if slotMs + stepMs > untilMs {
        pt.partial = true
      }
      points.append(pt)
    }
    return points
  }
}
