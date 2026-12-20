import Foundation
import PaxClient
import SQLite3

extension PaxLogsReadStore {
  /// Point-reads full `HistoryLogDetail` directly from `col_groups`, `col_events`,
  /// `col_sections`, `col_fields`, `col_raw`, `col_answers`, and `diagnostics`.
  public func queryLogDetail(
    recordID: String = "",
    eventID: String = "",
    view: String = "activity"
  ) async -> HistoryLogDetail? {
    guard let reader else { return nil }
    guard !recordID.isEmpty || !eventID.isEmpty else { return nil }
    let now = Date()

    return (try? await reader.withDatabase { db in
      if !recordID.isEmpty, Self.tableExists(db, "col_groups") {
        if let detail = Self.queryGroupDetail(db: db, view: view, recordID: recordID, now: now) {
          return detail
        }
      }
      let targetEventID = !eventID.isEmpty ? eventID : recordID
      guard !targetEventID.isEmpty, Self.tableExists(db, "col_events") else { return nil }
      return Self.querySingleEventDetail(db: db, eventID: targetEventID)
    }) ?? nil
  }

  private static func queryGroupDetail(
    db: OpaquePointer, view: String, recordID: String, now: Date
  ) -> HistoryLogDetail? {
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
      WHERE g.view = ? AND g.group_key = ?
      LIMIT 1;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, view, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_text(stmt, 2, recordID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

    let record = buildLogRecord(stmt: stmt, db: db, until: now, includeSections: true)
    var detail = HistoryLogDetail()
    detail.record = record
    detail.flow = record.flow
    detail.totalEvents = record.eventCount
    var stubEvent = ProductLog(
      at: record.lastAt ?? now, level: record.level, message: record.title,
      operationID: "", snapshotVersion: 0)
    stubEvent.eventID = record.eventID
    stubEvent.recordID = record.recordID
    stubEvent.flow = record.flow
    stubEvent.connectionKey = record.flow?.key ?? ""
    stubEvent.routeID = record.flow?.routeID ?? ""
    stubEvent.routeName = record.flow?.routeName ?? ""
    stubEvent.direction = record.flow?.direction ?? ""
    detail.event = stubEvent

    // Load timeline events (up to 200) and raw lines (up to 8).
    let (timeline, rawLines, truncated, rawOmitted) = loadGroupTimelineAndRaw(
      db: db, recordID: recordID, fallbackEventID: record.eventID,
      flowKey: record.flow?.key ?? ""
    )
    detail.timeline = timeline
    detail.raw = rawLines
    detail.truncated = truncated
    detail.rawOmitted = rawOmitted
    return detail
  }

  private static func querySingleEventDetail(
    db: OpaquePointer, eventID: String
  ) -> HistoryLogDetail? {
    let sql = """
      SELECT
        e.event_id, e.at, e.at_ns, e.kind, e.title, e.level, e.source, e.result,
        e.operation_id, e.truncated, COALESCE(e.raw_omitted, ''),
        COALESCE(e.flow_present, 0), COALESCE(e.system_present, 0),
        COALESCE(e.system_type, ''), COALESCE(e.system_name, ''),
        COALESCE(e.system_result, ''), COALESCE(e.system_error, ''),
        COALESCE(e.category_key, ''), COALESCE(e.category_name, ''),
        COALESCE(e.category_symbol, ''), COALESCE(e.system_started_at, ''),
        COALESCE(e.sections_present, 0),
        COALESCE(i.flow_key, ''), COALESCE(i.application_id, ''),
        COALESCE(i.application, ''), COALESCE(i.process, ''),
        COALESCE(i.domain, ''), COALESCE(i.ip, ''), COALESCE(i.port, 0),
        COALESCE(i.transport, ''), COALESCE(i.route_id, ''),
        COALESCE(i.route_name, ''), COALESCE(i.direction, ''),
        COALESCE(i.rule, ''), COALESCE(i.rule_source, ''),
        COALESCE(e.upload, 0), COALESCE(e.download, 0)
      FROM col_events e
      LEFT JOIN col_identities i ON i.id = e.identity_id
      WHERE e.event_id = ?
      LIMIT 1;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, eventID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

    let atNs = PaxSQLiteColumn.int64(stmt, 2)
    let at = parseTimestamp(PaxSQLiteColumn.string(stmt, 1))
      ?? Date(timeIntervalSince1970: Double(atNs) / 1_000_000_000)
    var ev = ProductLog(
      at: at,
      level: logLevel(fromString: PaxSQLiteColumn.string(stmt, 5)),
      message: PaxSQLiteColumn.string(stmt, 4),
      operationID: PaxSQLiteColumn.string(stmt, 8),
      snapshotVersion: 0
    )
    ev.eventID = PaxSQLiteColumn.string(stmt, 0)
    ev.eventKind = PaxSQLiteColumn.string(stmt, 3)
    ev.source = PaxSQLiteColumn.string(stmt, 6)
    ev.result = PaxSQLiteColumn.string(stmt, 7)

    var flow: FlowFact?
    if PaxSQLiteColumn.int(stmt, 11) == 1 {
      var f = FlowFact()
      f.key = PaxSQLiteColumn.string(stmt, 22)
      f.applicationID = PaxSQLiteColumn.string(stmt, 23)
      f.application = PaxSQLiteColumn.string(stmt, 24)
      f.process = PaxSQLiteColumn.string(stmt, 25)
      f.domain = PaxSQLiteColumn.string(stmt, 26)
      f.ip = PaxSQLiteColumn.string(stmt, 27)
      f.port = UInt32(max(0, PaxSQLiteColumn.int64(stmt, 28)))
      f.transport = PaxSQLiteColumn.string(stmt, 29)
      f.routeID = PaxSQLiteColumn.string(stmt, 30)
      f.routeName = PaxSQLiteColumn.string(stmt, 31)
      let dir = PaxSQLiteColumn.string(stmt, 32)
      f.direction = dir.isEmpty ? "unknown" : dir
      f.rule = PaxSQLiteColumn.string(stmt, 33)
      f.ruleSource = PaxSQLiteColumn.string(stmt, 34)
      f.upload = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 35)))
      f.download = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 36)))
      flow = f
      ev.flow = f
      ev.connectionKey = f.key
      ev.routeID = f.routeID
      ev.routeName = f.routeName
      ev.direction = f.direction
    }
    if PaxSQLiteColumn.int(stmt, 12) == 1 {
      var se = SystemEvent()
      se.type = PaxSQLiteColumn.string(stmt, 13)
      se.name = PaxSQLiteColumn.string(stmt, 14)
      se.result = PaxSQLiteColumn.string(stmt, 15)
      se.errorCode = PaxSQLiteColumn.string(stmt, 16)
      se.category.key = PaxSQLiteColumn.string(stmt, 17)
      se.category.name = PaxSQLiteColumn.string(stmt, 18)
      se.category.symbol = PaxSQLiteColumn.string(stmt, 19)
      se.startedAt = parseTimestamp(PaxSQLiteColumn.string(stmt, 20))
      if PaxSQLiteColumn.int(stmt, 21) == 1 {
        se.sections = loadEventSections(db: db, eventID: ev.eventID)
      }
      ev.systemEvent = se
    }

    var raw = loadRawLines(db: db, eventID: ev.eventID, limit: 8)
    var truncated = PaxSQLiteColumn.int(stmt, 9) == 1
    if let flowKey = flow?.key, !flowKey.isEmpty {
      let diags = loadDiagnostics(db: db, flowKey: flowKey, limit: 8)
      for d in diags {
        if raw.count < 8 { raw.append(d) } else { truncated = true }
      }
    }

    var detail = HistoryLogDetail()
    detail.event = ev
    detail.flow = flow
    detail.raw = raw
    detail.truncated = truncated
    detail.rawOmitted = PaxSQLiteColumn.string(stmt, 10)
    detail.totalEvents = 1
    return detail
  }

  private static func loadGroupTimelineAndRaw(
    db: OpaquePointer, recordID: String, fallbackEventID: String, flowKey: String
  ) -> ([ProductLog], [String], Bool, String) {
    var timeline: [ProductLog] = []
    var raw: [String] = []
    var truncated = false
    var rawOmitted = ""

    if tableExists(db, "col_event_index") {
      let sql = """
        SELECT e.event_id, e.at, e.at_ns, e.kind, e.title, e.level, e.source, e.result,
               e.operation_id, e.truncated, COALESCE(e.raw_omitted, '')
        FROM col_event_index idx
        JOIN col_events e ON e.event_id = idx.event_id
        WHERE idx.activity = ?
        ORDER BY idx.at_ns ASC, idx.event_id ASC
        LIMIT 200;
        """
      var stmt: OpaquePointer?
      if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, recordID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        while sqlite3_step(stmt) == SQLITE_ROW {
          let evID = PaxSQLiteColumn.string(stmt, 0)
          let atNs = PaxSQLiteColumn.int64(stmt, 2)
          let at = parseTimestamp(PaxSQLiteColumn.string(stmt, 1))
            ?? Date(timeIntervalSince1970: Double(atNs) / 1_000_000_000)
          var ev = ProductLog(
            at: at,
            level: logLevel(fromString: PaxSQLiteColumn.string(stmt, 5)),
            message: PaxSQLiteColumn.string(stmt, 4),
            operationID: PaxSQLiteColumn.string(stmt, 8),
            snapshotVersion: 0
          )
          ev.eventID = evID
          ev.eventKind = PaxSQLiteColumn.string(stmt, 3)
          ev.source = PaxSQLiteColumn.string(stmt, 6)
          ev.result = PaxSQLiteColumn.string(stmt, 7)
          timeline.append(ev)

          if raw.count < 8 {
            let lines = loadRawLines(db: db, eventID: evID, limit: 8 - raw.count)
            raw.append(contentsOf: lines)
            if PaxSQLiteColumn.int(stmt, 9) == 1 { truncated = true }
            let omitted = PaxSQLiteColumn.string(stmt, 10)
            if !omitted.isEmpty { rawOmitted = omitted }
          }
        }
      }
    }

    if raw.isEmpty, !fallbackEventID.isEmpty {
      raw.append(contentsOf: loadRawLines(db: db, eventID: fallbackEventID, limit: 8))
    }
    if !flowKey.isEmpty {
      let diags = loadDiagnostics(db: db, flowKey: flowKey, limit: 16)
      for d in diags {
        if raw.count < 8 {
          raw.append(d)
        } else {
          truncated = true
        }
      }
    }
    return (timeline, raw, truncated, rawOmitted)
  }

  static func loadEventSections(db: OpaquePointer, eventID: String) -> [EventSection] {
    guard !eventID.isEmpty, tableExists(db, "col_sections") else { return [] }
    let secSQL = """
      SELECT ordinal, kind, title, fields_present
      FROM col_sections
      WHERE event_id = ?
      ORDER BY ordinal ASC;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, secSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, eventID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))

    var sections: [(ordinal: Int, section: EventSection, hasFields: Bool)] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      var sec = EventSection()
      let ord = PaxSQLiteColumn.int(stmt, 0)
      sec.kind = PaxSQLiteColumn.string(stmt, 1)
      sec.title = PaxSQLiteColumn.string(stmt, 2)
      let hasFields = PaxSQLiteColumn.int(stmt, 3) == 1
      sections.append((ord, sec, hasFields))
    }
    guard !sections.isEmpty else { return [] }

    if tableExists(db, "col_fields") {
      let fldSQL = """
        SELECT section_ordinal, label, value, before_value, after_value
        FROM col_fields
        WHERE event_id = ?
        ORDER BY section_ordinal ASC, ordinal ASC;
        """
      var fStmt: OpaquePointer?
      if sqlite3_prepare_v2(db, fldSQL, -1, &fStmt, nil) == SQLITE_OK, let fStmt {
        defer { sqlite3_finalize(fStmt) }
        sqlite3_bind_text(fStmt, 1, eventID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        var bySec: [Int: [EventField]] = [:]
        while sqlite3_step(fStmt) == SQLITE_ROW {
          let secOrd = PaxSQLiteColumn.int(fStmt, 0)
          var f = EventField()
          f.label = PaxSQLiteColumn.string(fStmt, 1)
          f.value = PaxSQLiteColumn.string(fStmt, 2)
          f.before = PaxSQLiteColumn.string(fStmt, 3)
          f.after = PaxSQLiteColumn.string(fStmt, 4)
          bySec[secOrd, default: []].append(f)
        }
        for i in sections.indices {
          sections[i].section.fields = bySec[sections[i].ordinal] ?? []
        }
      }
    }
    return sections.map(\.section)
  }

  static func loadRawLines(db: OpaquePointer, eventID: String, limit: Int) -> [String] {
    guard limit > 0, tableExists(db, "col_raw") else { return [] }
    let sql = "SELECT value FROM col_raw WHERE event_id = ? ORDER BY ordinal ASC LIMIT ?;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, eventID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_int64(stmt, 2, Int64(limit))
    var out: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      out.append(PaxSQLiteColumn.string(stmt, 0))
    }
    return out
  }

  static func loadAnswers(db: OpaquePointer, ownerKind: Int, ownerKey: String) -> [String] {
    guard tableExists(db, "col_answers") else { return [] }
    let sql = "SELECT value FROM col_answers WHERE owner_kind = ? AND owner_key = ? ORDER BY ordinal ASC;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, Int64(ownerKind))
    sqlite3_bind_text(stmt, 2, ownerKey, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    var out: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      out.append(PaxSQLiteColumn.string(stmt, 0))
    }
    return out
  }

  private static func loadDiagnostics(db: OpaquePointer, flowKey: String, limit: Int) -> [String] {
    guard limit > 0, tableExists(db, "diagnostics") else { return [] }
    let sql = "SELECT text FROM diagnostics WHERE flow_key = ? ORDER BY seq ASC LIMIT ?;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, flowKey, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_int64(stmt, 2, Int64(limit))
    var out: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      out.append(PaxSQLiteColumn.string(stmt, 0))
    }
    return out
  }
}
