import Foundation
import PaxClient
import SQLite3

extension PaxLogsReadStore {
  struct TrafficConnectionsResult: Sendable {
    let items: [FlowFact]
    let groups: [TrafficConnectionGroup]
    let totalGroupCount: UInt64
    let nextCursor: String
    let recentResponses: [TrafficResponsePoint]
    let totalMatched: UInt64
    let successful: UInt64
    let failed: UInt64
    let unmeasurable: UInt64
  }

  /// Queries `col_connections` + `col_identities` directly from `logs.db` with SQL `identity_id`
  /// pushdown and full `TrafficConnectionGroup` aggregation (bytesState, exits, rules, results,
  /// recentResponses, sources, addresses, and cursor pagination).
  func queryConnectionsForTrafficDetail(
    dimension: String, targetID: String, direction: String?,
    relatedID: String = "",
    from: Date, until: Date,
    search: String, exitFilter: String, ruleFilter: String,
    groupConnections: Bool, cursor: String = "", limit: Int
  ) async -> TrafficConnectionsResult? {
    guard let reader else { return nil }
    let fromNs = Self.toEpochNs(from)
    let untilNs = Self.toEpochNs(until)
    let searchNeedle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let offset = max(0, Int(cursor) ?? 0)

    return (try? await reader.withDatabase { db in
      guard Self.tableExists(db, "col_connections"), Self.tableExists(db, "col_identities") else {
        return nil
      }
      let matchingIdentities = Self.loadMatchingIdentities(
        db: db, dimension: dimension, targetID: targetID, direction: direction,
        relatedID: relatedID, exitFilter: exitFilter, ruleFilter: ruleFilter,
        searchNeedle: searchNeedle)
      if matchingIdentities.isEmpty {
        return TrafficConnectionsResult(
          items: [], groups: [], totalGroupCount: 0, nextCursor: "",
          recentResponses: [], totalMatched: 0, successful: 0, failed: 0, unmeasurable: 0)
      }

      let idList = matchingIdentities.keys.sorted().map(String.init).joined(separator: ",")
      let sql = """
        SELECT
          c.flow_key, c.started_ns, c.started_at, c.closed_at, c.observed_until,
          COALESCE(c.phase, ''), COALESCE(c.response_known, 0), COALESCE(c.response_ms, 0),
          COALESCE(c.establishment_state, ''), COALESCE(c.establishment_ms, 0),
          COALESCE(c.failure, ''), COALESCE(c.evidence, ''),
          COALESCE(c.upload, 0), COALESCE(c.download, 0),
          COALESCE(c.bytes_state, ''), c.identity_id
        FROM col_connections c
        WHERE c.identity_id IN (\(idList)) AND c.started_ns >= ? AND c.started_ns <= ?
        ORDER BY c.started_ns DESC
        LIMIT 10000;
        """
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_int64(stmt, 1, fromNs)
      sqlite3_bind_int64(stmt, 2, untilNs)

      var matched: [FlowFact] = []
      var responses: [TrafficResponsePoint] = []
      var total: UInt64 = 0
      var successful: UInt64 = 0
      var failed: UInt64 = 0
      var unmeasurable: UInt64 = 0
      var accumulators: [String: ConnectionGroupAccumulator] = [:]

      while sqlite3_step(stmt) == SQLITE_ROW {
        let idRef = PaxSQLiteColumn.int64(stmt, 15)
        guard let ident = matchingIdentities[idRef] else { continue }

        total += 1
        var f = FlowFact()
        f.key = PaxSQLiteColumn.string(stmt, 0)
        let startedNs = PaxSQLiteColumn.int64(stmt, 1)
        f.startedAt = Self.parseTimestamp(PaxSQLiteColumn.string(stmt, 2))
          ?? Date(timeIntervalSince1970: Double(startedNs) / 1_000_000_000)
        f.closedAt = Self.parseTimestamp(PaxSQLiteColumn.string(stmt, 3))
        f.observedUntil = Self.parseTimestamp(PaxSQLiteColumn.string(stmt, 4))
        f.phase = PaxSQLiteColumn.string(stmt, 5)
        f.responseKnown = PaxSQLiteColumn.int(stmt, 6) == 1
        f.responseMS = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 7)))
        f.establishmentState = PaxSQLiteColumn.string(stmt, 8)
        f.establishmentMS = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 9)))
        f.failure = PaxSQLiteColumn.string(stmt, 10)
        f.evidence = PaxSQLiteColumn.string(stmt, 11)
        f.upload = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 12)))
        f.download = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 13)))
        let rawBytesState = PaxSQLiteColumn.string(stmt, 14)

        f.applicationID = ident.applicationID
        f.application = ident.application
        f.process = ident.process
        f.domain = ident.domain
        f.ip = ident.ip
        f.port = ident.port
        f.transport = ident.transport
        f.routeID = ident.routeID
        f.routeName = ident.routeName
        f.direction = ident.direction.isEmpty ? "unknown" : ident.direction
        f.rule = ident.rule
        f.ruleSource = ident.ruleSource

        if !f.failure.isEmpty {
          failed += 1
        } else if f.responseKnown {
          successful += 1
          if responses.count < 40 {
            responses.append(
              TrafficResponsePoint(
                connectionKey: f.key, startedAt: f.startedAt, milliseconds: f.responseMS))
          }
        } else {
          unmeasurable += 1
        }

        if matched.count < limit {
          matched.append(f)
        }

        if groupConnections {
          let target: String
          let kind: String
          if dimension == "domain" || dimension == "ip" {
            target = ident.classifiedID.isEmpty ? ident.application : ident.classifiedID
            kind = ident.classifiedKind
          } else {
            target = !ident.domain.isEmpty ? ident.domain : (!ident.ip.isEmpty ? ident.ip : "unknown")
            kind = !ident.domain.isEmpty ? "domain" : (!ident.ip.isEmpty ? "ip" : "unknown")
          }
          var acc = accumulators[target] ?? ConnectionGroupAccumulator(id: target, target: target, kind: kind)
          acc.add(flow: f, bytesState: rawBytesState, sourceKind: ident.classifiedKind)
          accumulators[target] = acc
        }
      }

      let allGroups = accumulators.values.map { $0.build() }.sorted { a, b in
        if a.connections != b.connections { return a.connections > b.connections }
        let l = a.upload &+ a.download
        let r = b.upload &+ b.download
        if l != r { return l > r }
        return a.lastAt > b.lastAt
      }
      let sliceStart = min(offset, allGroups.count)
      let sliceEnd = min(sliceStart + limit, allGroups.count)
      let pageGroups = Array(allGroups[sliceStart..<sliceEnd])
      let nextCursor = sliceEnd < allGroups.count ? String(sliceEnd) : ""

      return TrafficConnectionsResult(
        items: matched,
        groups: pageGroups,
        totalGroupCount: UInt64(allGroups.count),
        nextCursor: nextCursor,
        recentResponses: responses.reversed(),
        totalMatched: total,
        successful: successful,
        failed: failed,
        unmeasurable: unmeasurable
      )
    }) ?? nil
  }

  private struct MatchedIdentity: Sendable {
    let applicationID: String
    let application: String
    let process: String
    let domain: String
    let ip: String
    let port: UInt32
    let transport: String
    let routeID: String
    let routeName: String
    let direction: String
    let rule: String
    let ruleSource: String
    let classifiedID: String
    let classifiedKind: String
  }

  private static func loadMatchingIdentities(
    db: OpaquePointer, dimension: String, targetID: String, direction: String?,
    relatedID: String, exitFilter: String, ruleFilter: String, searchNeedle: String
  ) -> [Int64: MatchedIdentity] {
    let sql = """
      SELECT
        id, COALESCE(application_id, ''), COALESCE(application, ''), COALESCE(process, ''),
        COALESCE(purpose, ''), COALESCE(domain, ''), COALESCE(ip, ''), COALESCE(port, 0),
        COALESCE(transport, ''), COALESCE(route_id, ''), COALESCE(route_name, ''),
        COALESCE(direction, ''), COALESCE(rule, ''), COALESCE(rule_source, '')
      FROM col_identities;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
    defer { sqlite3_finalize(stmt) }
    var out: [Int64: MatchedIdentity] = [:]
    let wantCat: PaxProcessClassifier.Category =
      dimension == "application" ? .application : .system

    while sqlite3_step(stmt) == SQLITE_ROW {
      let id = PaxSQLiteColumn.int64(stmt, 0)
      let appID = PaxSQLiteColumn.string(stmt, 1)
      let app = PaxSQLiteColumn.string(stmt, 2)
      let proc = PaxSQLiteColumn.string(stmt, 3)
      let purpose = PaxSQLiteColumn.string(stmt, 4)
      let domain = PaxSQLiteColumn.string(stmt, 5)
      let ip = PaxSQLiteColumn.string(stmt, 6)
      let port = UInt32(max(0, PaxSQLiteColumn.int64(stmt, 7)))
      let transport = PaxSQLiteColumn.string(stmt, 8)
      let routeID = PaxSQLiteColumn.string(stmt, 9)
      let routeName = PaxSQLiteColumn.string(stmt, 10)
      let dir = PaxSQLiteColumn.string(stmt, 11)
      let rule = PaxSQLiteColumn.string(stmt, 12)
      let ruleSource = PaxSQLiteColumn.string(stmt, 13)

      if let direction, dir != direction { continue }
      let cls = Self.classifyTuple(appID: appID, appName: app, proc: proc, purpose: purpose)
      if dimension == "domain" {
        guard domain == targetID || domain.hasSuffix("." + targetID) else { continue }
        if !relatedID.isEmpty && cls.id != relatedID { continue }
      } else if dimension == "ip" {
        guard ip == targetID else { continue }
        if !relatedID.isEmpty && cls.id != relatedID { continue }
      } else if dimension == "application" || dimension == "system" {
        guard cls.category == wantCat && cls.id == targetID else { continue }
        if !relatedID.isEmpty && domain != relatedID && ip != relatedID { continue }
      }
      if !exitFilter.isEmpty && routeName != exitFilter && routeID != exitFilter { continue }
      if !ruleFilter.isEmpty && rule != ruleFilter { continue }
      if !searchNeedle.isEmpty {
        let hit =
          domain.lowercased().contains(searchNeedle)
          || ip.lowercased().contains(searchNeedle)
          || routeName.lowercased().contains(searchNeedle)
          || rule.lowercased().contains(searchNeedle)
        if !hit { continue }
      }

      out[id] = MatchedIdentity(
        applicationID: appID, application: app, process: proc, domain: domain, ip: ip,
        port: port, transport: transport, routeID: routeID, routeName: routeName,
        direction: dir, rule: rule, ruleSource: ruleSource,
        classifiedID: cls.id, classifiedKind: cls.category == .application ? "application" : "system")
    }
    return out
  }
}

private struct ConnectionGroupAccumulator {
  struct ExitKey: Hashable { let direction: String; let routeID: String; let routeName: String }
  struct RuleKey: Hashable { let rule: String; let source: String; let direction: String; let routeName: String }
  struct SourceKey: Hashable { let appID: String; let app: String; let process: String; let kind: String }
  struct AddrKey: Hashable { let ip: String; let port: UInt32; let transport: String }
  struct ResultKey: Hashable { let state: String; let failure: String }

  let id: String
  let target: String
  let kind: String
  var connections: UInt64 = 0
  var upload: UInt64 = 0
  var download: UInt64 = 0
  var lastAt = Date(timeIntervalSince1970: 0)
  var validLatencyCount: UInt64 = 0
  var sawKnownBytes = false
  var sawPartialOrUnknownBytes = false
  var exits: [ExitKey: (conns: UInt64, up: UInt64, down: UInt64)] = [:]
  var rules: [RuleKey: UInt64] = [:]
  var sources: [SourceKey: UInt64] = [:]
  var addresses: [AddrKey: UInt64] = [:]
  var results: [ResultKey: UInt64] = [:]
  var recentResponses: [TrafficResponsePoint] = []

  mutating func add(flow f: FlowFact, bytesState rawState: String, sourceKind: String) {
    connections += 1
    upload &+= f.upload
    download &+= f.download
    if f.startedAt > lastAt { lastAt = f.startedAt }

    let normalizedBytes = rawState.lowercased()
    let hasBytes =
      normalizedBytes == "complete" || normalizedBytes == "final" || normalizedBytes == "partial"
      || f.upload > 0 || f.download > 0
    if hasBytes {
      sawKnownBytes = true
      if normalizedBytes == "partial" || (normalizedBytes != "complete" && normalizedBytes != "final" && f.closedAt == nil) {
        sawPartialOrUnknownBytes = true
      }
    } else {
      sawPartialOrUnknownBytes = true
    }

    if f.direction != "unknown" || !f.routeName.isEmpty || !f.routeID.isEmpty {
      let ek = ExitKey(direction: f.direction, routeID: f.routeID, routeName: f.routeName)
      var ev = exits[ek] ?? (0, 0, 0)
      ev.conns += 1
      ev.up &+= f.upload
      ev.down &+= f.download
      exits[ek] = ev
    }

    if !f.rule.isEmpty || !f.ruleSource.isEmpty {
      let rk = RuleKey(
        rule: f.rule, source: f.ruleSource, direction: f.direction, routeName: f.routeName)
      rules[rk, default: 0] += 1
    }

    let sk = SourceKey(
      appID: f.applicationID, app: f.application, process: f.process, kind: sourceKind)
    if !sk.appID.isEmpty || !sk.app.isEmpty || !sk.process.isEmpty {
      sources[sk, default: 0] += 1
    }

    if !f.ip.isEmpty {
      let ak = AddrKey(ip: f.ip, port: f.port, transport: f.transport)
      addresses[ak, default: 0] += 1
    }

    let phaseLower = f.phase.lowercased()
    let state: String
    if !f.failure.isEmpty {
      state = "failed"
    } else if f.closedAt == nil
      && ["active", "connecting", "open", "established", "running"].contains(phaseLower)
    {
      state = "active"
    } else if f.closedAt != nil || phaseLower == "closed" || phaseLower == "completed" {
      state = "closed"
    } else {
      state = "unknown"
    }
    results[ResultKey(state: state, failure: f.failure), default: 0] += 1

    if f.responseKnown {
      validLatencyCount += 1
      if recentResponses.count < 20 {
        recentResponses.append(
          TrafficResponsePoint(
            connectionKey: f.key, startedAt: f.startedAt, milliseconds: f.responseMS))
      }
    }
  }

  func build() -> TrafficConnectionGroup {
    var g = TrafficConnectionGroup()
    g.id = id
    g.target = target
    g.kind = kind
    g.connections = connections
    g.upload = upload
    g.download = download
    g.bytesState = !sawKnownBytes ? "unknown" : (sawPartialOrUnknownBytes ? "partial" : "complete")
    g.lastAt = lastAt
    g.validLatencyCount = validLatencyCount
    g.exits = exits.map { key, val in
      var e = TrafficExit()
      e.direction = key.direction
      e.routeID = key.routeID
      e.routeName = key.routeName
      e.connections = val.conns
      e.upload = val.up
      e.download = val.down
      return e
    }.sorted { l, r in
      let lb = l.upload &+ l.download
      let rb = r.upload &+ r.download
      return lb == rb ? l.connections > r.connections : lb > rb
    }
    g.rules = rules.map { key, count in
      var b = TrafficBasis()
      b.rule = key.rule
      b.source = key.source
      b.direction = key.direction
      b.routeName = key.routeName
      b.connections = count
      return b
    }.sorted { $0.connections > $1.connections }
    g.sources = sources.map { key, count in
      var s = TrafficConnectionSource()
      s.applicationID = key.appID
      s.application = key.app
      s.process = key.process
      s.kind = key.kind
      s.connections = count
      return s
    }.sorted { $0.connections > $1.connections }
    g.addresses = addresses.map { key, count in
      var a = TrafficConnectionAddress()
      a.ip = key.ip
      a.port = key.port
      a.transport = key.transport
      a.connections = count
      return a
    }.sorted { $0.connections > $1.connections }
    g.results = results.map { key, count in
      var r = TrafficConnectionResult()
      r.state = key.state
      r.failure = key.failure
      r.connections = count
      return r
    }.sorted { $0.connections > $1.connections }
    g.recentResponses = recentResponses.reversed()
    return g
  }
}
