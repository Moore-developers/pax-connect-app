import Foundation
import PaxClient
import SQLite3

extension PaxLogsReadStore {
  struct ClassifiedIdentity {
    let category: PaxProcessClassifier.Category
    let kind: PaxProcessClassifier.Kind
    let id: String
    let name: String
    let systemObjectID: String
    let systemObjectName: String
  }

  static func tableExists(_ db: OpaquePointer, _ name: String) -> Bool {
    var stmt: OpaquePointer?
    let sql = "SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1;"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    return sqlite3_step(stmt) == SQLITE_ROW
  }

  static func toEpochNs(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1_000_000_000).rounded(.towardZero))
  }

  static func levelInt(_ level: String) -> Int? {
    switch level {
    case "info": 1
    case "warning": 2
    case "error": 3
    default: nil
    }
  }

  static func logLevel(fromInt value: Int) -> LogLevel {
    switch value {
    case 3: .error
    case 2: .warning
    default: .info
    }
  }

  static func logLevel(fromString value: String) -> LogLevel {
    switch value.lowercased() {
    case "error": .error
    case "warning", "warn": .warning
    default: .info
    }
  }

  static func parseOffsetCursor(_ cursor: String) -> Int {
    guard cursor.hasPrefix("offset:"), let n = Int(cursor.dropFirst(7)), n >= 0 else { return 0 }
    return n
  }

  static func parseKeysetCursor(_ cursor: String) -> (lastNs: Int64, key: String)? {
    guard cursor.hasPrefix("direct:") else { return nil }
    let rest = cursor.dropFirst(7)
    guard let sep = rest.firstIndex(of: ":") else { return nil }
    guard let ns = Int64(rest[..<sep]) else { return nil }
    let key = String(rest[rest.index(after: sep)...])
    return (ns, key)
  }

  static func parseTimestamp(_ raw: String) -> Date? {
    let bytes = Array(raw.utf8)
    guard bytes.count >= 20 else { return nil }
    func digits(_ start: Int, _ len: Int) -> Int? {
      var v = 0
      for i in start..<(start + len) {
        let c = bytes[i]
        guard c >= 48 && c <= 57 else { return nil }
        v = v * 10 + Int(c - 48)
      }
      return v
    }
    guard bytes[4] == 45, bytes[7] == 45, (bytes[10] == 84 || bytes[10] == 32),
      bytes[13] == 58, bytes[16] == 58,
      let year = digits(0, 4), let month = digits(5, 2), let day = digits(8, 2),
      let hour = digits(11, 2), let minute = digits(14, 2), let second = digits(17, 2)
    else { return nil }

    var pos = 19
    var frac: Double = 0
    if pos < bytes.count && bytes[pos] == 46 {
      pos += 1
      var scale = 0.1
      while pos < bytes.count && bytes[pos] >= 48 && bytes[pos] <= 57 {
        frac += Double(bytes[pos] - 48) * scale
        scale *= 0.1
        pos += 1
      }
    }
    var tzOffsetSeconds = 0
    if pos < bytes.count {
      if bytes[pos] == 90 || bytes[pos] == 122 {
        tzOffsetSeconds = 0
      } else if (bytes[pos] == 43 || bytes[pos] == 45), pos + 6 <= bytes.count,
        let tzH = digits(pos + 1, 2), let tzM = digits(pos + 4, 2)
      {
        let sign = bytes[pos] == 45 ? -1 : 1
        tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
      }
    }
    var t = tm()
    t.tm_year = Int32(year - 1900)
    t.tm_mon = Int32(month - 1)
    t.tm_mday = Int32(day)
    t.tm_hour = Int32(hour)
    t.tm_min = Int32(minute)
    t.tm_sec = Int32(second)
    let epoch = timegm(&t) - tzOffsetSeconds
    return Date(timeIntervalSince1970: Double(epoch) + frac)
  }

  static func classifyTuple(
    appID: String, appName: String, proc: String, purpose: String
  ) -> ClassifiedIdentity {
    let effID = !appID.isEmpty ? appID : (!proc.isEmpty ? "process:" + proc : appName)
    let cls = PaxProcessClassifier.classify(
      objectID: effID, processPath: proc, displayName: appName)
    let sysID: String
    let sysName: String
    if purpose == "dns" {
      sysID = "network/dns"
      sysName = "域名解析"
    } else if !proc.isEmpty {
      sysID = "network/process:" + proc
      sysName = !appName.isEmpty ? appName : cls.name
    } else if !appID.isEmpty {
      sysID = "network/" + appID
      sysName = !appName.isEmpty ? appName : cls.name
    } else {
      sysID = "network/unknown"
      sysName = "未识别进程"
    }
    return ClassifiedIdentity(
      category: cls.category, kind: cls.kind, id: cls.id, name: cls.name,
      systemObjectID: sysID, systemObjectName: sysName
    )
  }

  static func loadIdentityClassification(
    db: OpaquePointer, ids: Set<Int64>? = nil
  ) -> [Int64: ClassifiedIdentity] {
    if let ids, ids.isEmpty { return [:] }
    let whereClause: String
    if let ids {
      let idList = ids.map(String.init).joined(separator: ",")
      whereClause = " WHERE id IN (\(idList))"
    } else {
      whereClause = ""
    }
    let sql = """
      SELECT id, COALESCE(application_id, ''), COALESCE(application, ''),
             COALESCE(process, ''), COALESCE(purpose, '')
      FROM col_identities\(whereClause);
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
    defer { sqlite3_finalize(stmt) }
    var out: [Int64: ClassifiedIdentity] = [:]
    while sqlite3_step(stmt) == SQLITE_ROW {
      let id = PaxSQLiteColumn.int64(stmt, 0)
      let appID = PaxSQLiteColumn.string(stmt, 1)
      let appName = PaxSQLiteColumn.string(stmt, 2)
      let proc = PaxSQLiteColumn.string(stmt, 3)
      let purpose = PaxSQLiteColumn.string(stmt, 4)
      let effID = !appID.isEmpty ? appID : (!proc.isEmpty ? "process:" + proc : appName)
      let cls = PaxProcessClassifier.classify(
        objectID: effID, processPath: proc, displayName: appName)
      let sysID: String
      let sysName: String
      if purpose == "dns" {
        sysID = "network/dns"
        sysName = "域名解析"
      } else if !proc.isEmpty {
        sysID = "network/process:" + proc
        sysName = !appName.isEmpty ? appName : cls.name
      } else if !appID.isEmpty {
        sysID = "network/" + appID
        sysName = !appName.isEmpty ? appName : cls.name
      } else {
        sysID = "network/unknown"
        sysName = "未识别进程"
      }
      out[id] = ClassifiedIdentity(
        category: cls.category, kind: cls.kind, id: cls.id, name: cls.name,
        systemObjectID: sysID, systemObjectName: sysName
      )
    }
    return out
  }

  static func hydrateGroupRecords(
    db: OpaquePointer, keys: [String], until: Date
  ) -> [LogRecord] {
    guard !keys.isEmpty else { return [] }
    let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ",")
    let sql = """
      SELECT
        g.group_key, g.event_id, g.first_at, g.last_at, g.event_count, g.level, g.title,
        g.record_kind, g.category_name, g.category_symbol, g.system_category,
        g.flow_present, g.metrics_present, g.primary_domain, g.source_kind, g.source_label,
        g.source_evidence, g.phase, g.started_at, g.closed_at, g.observed_until,
        g.response_known, g.response_ms, g.state_unknown, g.establishment_state,
        g.establishment_ms, g.failure, g.evidence, g.dns_present, g.dns_type, g.dns_result,
        g.dns_answers_present, g.duration_ms, g.duration_state, g.upload, g.download,
        g.bytes_state, g.bytes_from, g.as_of, g.metrics_reason,
        COALESCE(i.flow_key, g.connection_key), COALESCE(i.application_id, g.app_id),
        COALESCE(i.application, g.app_name), COALESCE(i.process, ''),
        COALESCE(i.domain, g.domain), COALESCE(i.ip, g.ip), COALESCE(i.port, 0),
        COALESCE(i.transport, ''), COALESCE(i.route_id, g.route_id),
        COALESCE(i.route_name, g.route_name), COALESCE(i.direction, g.direction),
        COALESCE(i.rule, ''), COALESCE(i.rule_source, ''), COALESCE(i.purpose, ''),
        COALESCE(i.ip_source, ''), COALESCE(i.process_status, ''),
        COALESCE(e.source, ''), COALESCE(e.operation_from, ''), COALESCE(e.operation_to, ''),
        COALESCE(e.system_present, 0), COALESCE(e.system_type, ''), COALESCE(e.system_name, ''),
        COALESCE(e.system_result, ''), COALESCE(e.system_error, ''),
        COALESCE(e.category_key, ''), COALESCE(e.system_started_at, '')
      FROM col_groups g
      LEFT JOIN col_identities i ON i.id = g.identity_id
      LEFT JOIN col_events e ON e.event_id = g.event_id
      WHERE g.view = 'activity' AND g.group_key IN (\(placeholders));
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }
    for (idx, k) in keys.enumerated() {
      sqlite3_bind_text(stmt, Int32(idx + 1), k, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    var byKey: [String: LogRecord] = [:]
    byKey.reserveCapacity(keys.count)
    while sqlite3_step(stmt) == SQLITE_ROW {
      let rec = buildLogRecord(stmt: stmt, db: db, until: until, includeSections: false)
      byKey[rec.recordID] = rec
    }
    return keys.compactMap { byKey[$0] }
  }

  static func buildLogRecord(
    stmt: OpaquePointer, db: OpaquePointer, until: Date, includeSections: Bool
  ) -> LogRecord {
    var rec = LogRecord()
    rec.recordID = PaxSQLiteColumn.string(stmt, 0)
    rec.eventID = PaxSQLiteColumn.string(stmt, 1)
    rec.firstAt = parseTimestamp(PaxSQLiteColumn.string(stmt, 2))
    rec.lastAt = parseTimestamp(PaxSQLiteColumn.string(stmt, 3))
    rec.eventCount = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4)))
    rec.level = logLevel(fromInt: PaxSQLiteColumn.int(stmt, 5))
    rec.title = PaxSQLiteColumn.string(stmt, 6)
    rec.kind = PaxSQLiteColumn.string(stmt, 7)
    rec.categoryName = PaxSQLiteColumn.string(stmt, 8)
    rec.categorySymbol = PaxSQLiteColumn.string(stmt, 9)
    rec.systemCategory = PaxSQLiteColumn.string(stmt, 10)
    rec.source = PaxSQLiteColumn.string(stmt, 56)
    rec.operationFrom = PaxSQLiteColumn.string(stmt, 57)
    rec.operationTo = PaxSQLiteColumn.string(stmt, 58)
    rec.asOf = until

    let flowPresent = PaxSQLiteColumn.int(stmt, 11) == 1
    let metricsPresent = PaxSQLiteColumn.int(stmt, 12) == 1
    if flowPresent {
      var flow = FlowFact()
      flow.primaryDomain = PaxSQLiteColumn.string(stmt, 13)
      flow.sourceKind = PaxSQLiteColumn.string(stmt, 14)
      flow.sourceLabel = PaxSQLiteColumn.string(stmt, 15)
      flow.sourceEvidence = PaxSQLiteColumn.string(stmt, 16)
      flow.phase = PaxSQLiteColumn.string(stmt, 17)
      flow.startedAt = parseTimestamp(PaxSQLiteColumn.string(stmt, 18)) ?? Date(timeIntervalSince1970: 0)
      flow.closedAt = parseTimestamp(PaxSQLiteColumn.string(stmt, 19))
      flow.observedUntil = parseTimestamp(PaxSQLiteColumn.string(stmt, 20))
      flow.responseKnown = PaxSQLiteColumn.int(stmt, 21) == 1
      flow.responseMS = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 22)))
      flow.stateUnknown = PaxSQLiteColumn.int(stmt, 23) == 1
      flow.establishmentState = PaxSQLiteColumn.string(stmt, 24)
      flow.establishmentMS = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 25)))
      flow.failure = PaxSQLiteColumn.string(stmt, 26)
      flow.evidence = PaxSQLiteColumn.string(stmt, 27)
      if PaxSQLiteColumn.int(stmt, 28) == 1 {
        var dns = DNSFact()
        dns.queryType = PaxSQLiteColumn.string(stmt, 29)
        dns.result = PaxSQLiteColumn.string(stmt, 30)
        if PaxSQLiteColumn.int(stmt, 31) == 1 {
          dns.answers = loadAnswers(db: db, ownerKind: 2, ownerKey: "activity\0" + rec.recordID)
        }
        flow.dns = dns
      }
      flow.key = PaxSQLiteColumn.string(stmt, 40)
      flow.applicationID = PaxSQLiteColumn.string(stmt, 41)
      flow.application = PaxSQLiteColumn.string(stmt, 42)
      flow.process = PaxSQLiteColumn.string(stmt, 43)
      flow.domain = PaxSQLiteColumn.string(stmt, 44)
      flow.ip = PaxSQLiteColumn.string(stmt, 45)
      flow.port = UInt32(max(0, PaxSQLiteColumn.int64(stmt, 46)))
      flow.transport = PaxSQLiteColumn.string(stmt, 47)
      flow.routeID = PaxSQLiteColumn.string(stmt, 48)
      flow.routeName = PaxSQLiteColumn.string(stmt, 49)
      let dir = PaxSQLiteColumn.string(stmt, 50)
      flow.direction = dir.isEmpty ? "unknown" : dir
      flow.rule = PaxSQLiteColumn.string(stmt, 51)
      flow.ruleSource = PaxSQLiteColumn.string(stmt, 52)
      flow.purpose = PaxSQLiteColumn.string(stmt, 53)
      flow.ipSource = PaxSQLiteColumn.string(stmt, 54)
      flow.processStatus = PaxSQLiteColumn.string(stmt, 55)
      flow.upload = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 34)))
      flow.download = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 35)))
      rec.flow = flow

      // Match Go materializeRecord: replace raw col_groups category ("sing-box事件 · closed")
      // with the unified classified app/tool/system display name and symbol.
      let cls = classifyTuple(
        appID: flow.applicationID, appName: flow.application,
        proc: flow.process, purpose: flow.purpose)
      if cls.category == .application {
        rec.categoryName = cls.name
        rec.categorySymbol = cls.kind == .app ? "app" : "terminal"
      } else {
        rec.categoryName = cls.systemObjectName
        rec.categorySymbol = "gearshape"
      }
    }
    if metricsPresent {
      var m = ConnectionMetrics()
      m.durationMS = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 32)))
      let ds = PaxSQLiteColumn.string(stmt, 33)
      m.durationState = ds.isEmpty ? "unknown" : ds
      m.upload = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 34)))
      m.download = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 35)))
      let bs = PaxSQLiteColumn.string(stmt, 36)
      m.bytesState = bs.isEmpty ? "unknown" : bs
      m.bytesFrom = parseTimestamp(PaxSQLiteColumn.string(stmt, 37))
      m.asOf = parseTimestamp(PaxSQLiteColumn.string(stmt, 38))
      m.reason = PaxSQLiteColumn.string(stmt, 39)
      rec.metrics = m
    }
    if PaxSQLiteColumn.int(stmt, 59) == 1 {
      var se = SystemEvent()
      se.type = PaxSQLiteColumn.string(stmt, 60)
      se.name = PaxSQLiteColumn.string(stmt, 61)
      se.result = PaxSQLiteColumn.string(stmt, 62)
      se.errorCode = PaxSQLiteColumn.string(stmt, 63)
      se.category = EventCategory()
      se.category.key = PaxSQLiteColumn.string(stmt, 64)
      se.category.name = rec.categoryName
      se.category.symbol = rec.categorySymbol
      se.startedAt = parseTimestamp(PaxSQLiteColumn.string(stmt, 65))
      if includeSections {
        se.sections = loadEventSections(db: db, eventID: rec.eventID)
      }
      rec.systemEvent = se
    }
    return rec
  }
}
