import Foundation
import PaxClient
import SQLite3

extension PaxLogsReadStore {
  /// Queries the left-rail object directory (`application` / `domain` / `ip` / `system`)
  /// directly from `col_groups` + `col_identities` with zero gRPC round-trips.
  public func queryActivityObjects(
    filter: LogFilter,
    history: HistoryState = .init(),
    limit: Int = 100
  ) async -> HistoryObjectPage? {
    guard let reader else { return nil }
    let until = filter.until ?? Date()
    let from = filter.from ?? until.addingTimeInterval(-10_800)
    let fromNs = Self.toEpochNs(from)
    let untilNs = Self.toEpochNs(until)
    guard untilNs > fromNs, limit > 0 else { return nil }
    let offset = Self.parseOffsetCursor(filter.cursor)
    let levelCode = Self.levelInt(filter.level)
    let includeDNS = filter.includeDNS
    let dim = filter.dimension.isEmpty ? "domain" : filter.dimension
    let searchNeedle = filter.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let selectedID = filter.objectID == "all" ? "" : filter.objectID

    return (try? await reader.withDatabase { db in
      guard Self.tableExists(db, "col_groups") else { return nil }
      if dim == "domain" || dim == "ip" {
        return Self.queryDirectFieldObjects(
          db: db, column: dim == "domain" ? "primary_domain" : "ip",
          fromNs: fromNs, untilNs: untilNs, levelCode: levelCode, includeDNS: includeDNS,
          searchNeedle: searchNeedle, selectedID: selectedID,
          offset: offset, limit: limit, history: history
        )
      }
      if dim == "application" {
        return Self.queryDirectApplicationObjects(
          db: db, fromNs: fromNs, untilNs: untilNs, levelCode: levelCode, includeDNS: includeDNS,
          searchNeedle: searchNeedle, selectedID: selectedID,
          offset: offset, limit: limit, history: history
        )
      }
      if dim == "system" {
        return Self.queryDirectSystemObjects(
          db: db, fromNs: fromNs, untilNs: untilNs, levelCode: levelCode,
          searchNeedle: searchNeedle, selectedID: selectedID,
          offset: offset, limit: limit, history: history
        )
      }
      return nil
    }) ?? nil
  }

  /// Queries a paginated slice of `LogRecord` directly from `col_groups` + `col_identities`
  /// + `col_events`, supporting keyset cursor pagination and offset recovery.
  public func queryActivityPage(
    filter: LogFilter,
    history: HistoryState = .init()
  ) async -> HistoryLogPage? {
    guard let reader else { return nil }
    let until = filter.until ?? Date()
    let from = filter.from ?? until.addingTimeInterval(-10_800)
    let fromNs = Self.toEpochNs(from)
    let untilNs = Self.toEpochNs(until)
    guard untilNs > fromNs else { return nil }
    let limit = max(1, min(200, Int(filter.limit == 0 ? 100 : filter.limit)))
    let levelCode = Self.levelInt(filter.level)
    let scope = filter.scope.isEmpty ? (filter.dimension == "system" ? "system" : "access") : filter.scope
    let dim = filter.dimension.isEmpty ? "domain" : filter.dimension
    let targetObject = filter.objectID == "all" ? "" : filter.objectID
    let keyset = Self.parseKeysetCursor(filter.cursor)
    let recoveryOffset = Int(filter.recoveryOffset)

    return (try? await reader.withDatabase { db in
      guard Self.tableExists(db, "col_groups") else { return nil }
      var clauses = [
        "g.view = 'activity'",
        "g.last_ns > ?",
        "g.last_ns <= ?",
      ]
      if let levelCode { clauses.append("g.level = \(levelCode)") }
      if scope == "access" {
        clauses.append("g.flow_present = 1")
        if !filter.includeDNS {
          clauses.append("NOT(g.source_kind = 'dns' AND g.level = 1)")
        }
        if dim == "domain", !targetObject.isEmpty {
          clauses.append(targetObject == "unknown" ? "g.primary_domain = ''" : "g.primary_domain = ?")
        } else if dim == "ip", !targetObject.isEmpty {
          clauses.append(targetObject == "unknown" ? "g.ip = ''" : "g.ip = ?")
        }
      }
      let whereSQL = clauses.joined(separator: " AND ")
      let needsIdentityCheck = (scope == "access" && dim == "application") || scope == "system" || dim == "system"
      let needsSystemCat = (scope == "system" || dim == "system") && !targetObject.isEmpty
      let sysCatCol = needsSystemCat ? ", g.system_category" : ""
      let scanSQL: String
      if needsIdentityCheck {
        scanSQL = """
          SELECT g.group_key, g.last_ns, g.flow_present,
                 COALESCE(i.application_id, ''), COALESCE(i.application, ''),
                 COALESCE(i.process, ''), COALESCE(i.purpose, '')\(sysCatCol)
          FROM col_groups g
          LEFT JOIN col_identities i ON i.id = g.identity_id
          WHERE \(whereSQL)
          ORDER BY g.last_ns DESC, g.group_key DESC;
          """
      } else {
        scanSQL = """
          SELECT g.group_key, g.last_ns, g.flow_present
          FROM col_groups g
          WHERE \(whereSQL)
          ORDER BY g.last_ns DESC, g.group_key DESC;
          """
      }
      var scanStmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, scanSQL, -1, &scanStmt, nil) == SQLITE_OK, let scanStmt else {
        return nil
      }
      defer { sqlite3_finalize(scanStmt) }
      sqlite3_bind_int64(scanStmt, 1, fromNs)
      sqlite3_bind_int64(scanStmt, 2, untilNs)
      if scope == "access", (dim == "domain" || dim == "ip"), !targetObject.isEmpty,
        targetObject != "unknown"
      {
        sqlite3_bind_text(
          scanStmt, 3, targetObject, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      }

      var total: UInt64 = 0
      var pageKeys: [(key: String, lastNs: Int64)] = []
      pageKeys.reserveCapacity(limit + 1)
      var skippedOffset = 0
      var clsCache: [String: ClassifiedIdentity] = [:]

      while true {
        let rc = sqlite3_step(scanStmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }
        let flowPresent = PaxSQLiteColumn.int(scanStmt, 2) == 1

        if needsIdentityCheck {
          if flowPresent {
            let appID = PaxSQLiteColumn.string(scanStmt, 3)
            let appName = PaxSQLiteColumn.string(scanStmt, 4)
            let proc = PaxSQLiteColumn.string(scanStmt, 5)
            let purpose = PaxSQLiteColumn.string(scanStmt, 6)
            let cacheKey = "\(appID)\0\(proc)\0\(appName)\0\(purpose)"
            let cls: ClassifiedIdentity
            if let cached = clsCache[cacheKey] {
              cls = cached
            } else {
              let computed = Self.classifyTuple(
                appID: appID, appName: appName, proc: proc, purpose: purpose)
              clsCache[cacheKey] = computed
              cls = computed
            }
            if scope == "access" && dim == "application" {
              guard cls.category == .application else { continue }
              if !targetObject.isEmpty && cls.id != targetObject { continue }
            } else {
              guard cls.category == .system else { continue }
              if !targetObject.isEmpty && cls.systemObjectID != targetObject { continue }
            }
          } else if scope == "access" && dim == "application" {
            continue
          } else if needsSystemCat {
            let sysCat = PaxSQLiteColumn.string(scanStmt, 7)
            guard sysCat == targetObject else { continue }
          }
        }

        total += 1
        let lastNs = PaxSQLiteColumn.int64(scanStmt, 1)

        if let ks = keyset {
          if lastNs > ks.lastNs { continue }
          if lastNs == ks.lastNs {
            let gKey = PaxSQLiteColumn.string(scanStmt, 0)
            if gKey >= ks.key { continue }
            if pageKeys.count < limit + 1 { pageKeys.append((gKey, lastNs)) }
            continue
          }
        } else if recoveryOffset > 0 && skippedOffset < recoveryOffset {
          skippedOffset += 1
          continue
        }

        if pageKeys.count < limit + 1 {
          let gKey = PaxSQLiteColumn.string(scanStmt, 0)
          pageKeys.append((gKey, lastNs))
        }
      }

      let hasMore = pageKeys.count > limit
      if hasMore { pageKeys.removeLast() }
      let nextCursor: String
      if hasMore, let last = pageKeys.last {
        nextCursor = "direct:\(last.lastNs):\(last.key)"
      } else {
        nextCursor = ""
      }

      let records = Self.hydrateGroupRecords(db: db, keys: pageKeys.map(\.key), until: until)
      var page = HistoryLogPage()
      page.records = records
      page.total = total
      page.nextCursor = nextCursor
      page.readToken = "direct"
      page.asOf = until
      page.history = history
      return page
    }) ?? nil
  }

  private static func queryDirectFieldObjects(
    db: OpaquePointer, column: String,
    fromNs: Int64, untilNs: Int64, levelCode: Int?, includeDNS: Bool,
    searchNeedle: String, selectedID: String, offset: Int, limit: Int,
    history: HistoryState
  ) -> HistoryObjectPage? {
    var clauses = [
      "view = 'activity'",
      "last_ns > ?",
      "last_ns <= ?",
      "flow_present = 1",
    ]
    if let levelCode { clauses.append("level = \(levelCode)") }
    if !includeDNS { clauses.append("NOT(source_kind = 'dns' AND level = 1)") }
    let sql = """
      SELECT COALESCE(\(column), ''), COUNT(*)
      FROM col_groups
      WHERE \(clauses.joined(separator: " AND "))
      GROUP BY COALESCE(\(column), '');
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromNs)
    sqlite3_bind_int64(stmt, 2, untilNs)

    var all: [HistoryObject] = []
    var total: UInt64 = 0
    var unknown: UInt64 = 0
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_DONE { break }
      guard rc == SQLITE_ROW else { return nil }
      let val = PaxSQLiteColumn.string(stmt, 0)
      let cnt = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 1)))
      total += cnt
      if val.isEmpty {
        unknown += cnt
        continue
      }
      var obj = HistoryObject()
      obj.id = val
      obj.name = val
      obj.symbol = "app"
      obj.count = cnt
      all.append(obj)
    }
    return finishObjectPage(
      all: all, total: total, unknown: unknown,
      searchNeedle: searchNeedle, selectedID: selectedID,
      offset: offset, limit: limit, history: history
    )
  }

  private static func queryDirectApplicationObjects(
    db: OpaquePointer,
    fromNs: Int64, untilNs: Int64, levelCode: Int?, includeDNS: Bool,
    searchNeedle: String, selectedID: String, offset: Int, limit: Int,
    history: HistoryState
  ) -> HistoryObjectPage? {
    var clauses = [
      "g.view = 'activity'",
      "g.last_ns > ?",
      "g.last_ns <= ?",
      "g.flow_present = 1",
    ]
    if let levelCode { clauses.append("g.level = \(levelCode)") }
    if !includeDNS { clauses.append("NOT(g.source_kind = 'dns' AND g.level = 1)") }
    let sql = """
      SELECT COALESCE(i.application_id, ''), COALESCE(i.application, ''),
             COALESCE(i.process, ''), COUNT(*)
      FROM col_groups g
      JOIN col_identities i ON i.id = g.identity_id
      WHERE \(clauses.joined(separator: " AND "))
      GROUP BY i.application_id, i.application, i.process;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromNs)
    sqlite3_bind_int64(stmt, 2, untilNs)

    var merged: [String: HistoryObject] = [:]
    var total: UInt64 = 0
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_DONE { break }
      guard rc == SQLITE_ROW else { return nil }
      let appID = PaxSQLiteColumn.string(stmt, 0)
      let appName = PaxSQLiteColumn.string(stmt, 1)
      let proc = PaxSQLiteColumn.string(stmt, 2)
      let cnt = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 3)))
      let cls = classifyTuple(appID: appID, appName: appName, proc: proc, purpose: "")
      guard cls.category == .application else { continue }
      total += cnt
      if var prev = merged[cls.id] {
        prev.count += cnt
        merged[cls.id] = prev
      } else {
        var obj = HistoryObject()
        obj.id = cls.id
        obj.name = cls.name
        obj.symbol = "app"
        obj.count = cnt
        merged[cls.id] = obj
      }
    }
    return finishObjectPage(
      all: Array(merged.values), total: total, unknown: 0,
      searchNeedle: searchNeedle, selectedID: selectedID,
      offset: offset, limit: limit, history: history
    )
  }

  private static func queryDirectSystemObjects(
    db: OpaquePointer,
    fromNs: Int64, untilNs: Int64, levelCode: Int?,
    searchNeedle: String, selectedID: String, offset: Int, limit: Int,
    history: HistoryState
  ) -> HistoryObjectPage? {
    var clauses = [
      "g.view = 'activity'",
      "g.last_ns > ?",
      "g.last_ns <= ?",
    ]
    if let levelCode { clauses.append("g.level = \(levelCode)") }
    let sql = """
      SELECT g.flow_present,
             COALESCE(i.application_id, ''), COALESCE(i.application, ''),
             COALESCE(i.process, ''), COALESCE(i.purpose, ''),
             g.system_category, g.category_name, g.category_symbol, COUNT(*)
      FROM col_groups g
      LEFT JOIN col_identities i ON i.id = g.identity_id
      WHERE \(clauses.joined(separator: " AND "))
      GROUP BY g.flow_present, i.application_id, i.application, i.process, i.purpose,
               g.system_category, g.category_name, g.category_symbol;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, fromNs)
    sqlite3_bind_int64(stmt, 2, untilNs)

    var merged: [String: HistoryObject] = [:]
    var total: UInt64 = 0
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_DONE { break }
      guard rc == SQLITE_ROW else { return nil }
      let flowPresent = PaxSQLiteColumn.int(stmt, 0) == 1
      let cnt = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 8)))
      let objID: String
      let objName: String
      let objSymbol: String
      if flowPresent {
        let cls = classifyTuple(
          appID: PaxSQLiteColumn.string(stmt, 1),
          appName: PaxSQLiteColumn.string(stmt, 2),
          proc: PaxSQLiteColumn.string(stmt, 3),
          purpose: PaxSQLiteColumn.string(stmt, 4)
        )
        guard cls.category == .system else { continue }
        objID = cls.systemObjectID
        objName = cls.systemObjectName
        objSymbol = "gearshape"
      } else {
        objID = PaxSQLiteColumn.string(stmt, 5)
        let catName = PaxSQLiteColumn.string(stmt, 6)
        objName = catName.isEmpty ? "系统事件" : catName
        let catSym = PaxSQLiteColumn.string(stmt, 7)
        objSymbol = catSym.isEmpty ? "gearshape" : catSym
      }
      guard !objID.isEmpty else { continue }
      total += cnt
      if var prev = merged[objID] {
        prev.count += cnt
        merged[objID] = prev
      } else {
        var obj = HistoryObject()
        obj.id = objID
        obj.name = objName
        obj.symbol = objSymbol
        obj.count = cnt
        merged[objID] = obj
      }
    }
    return finishObjectPage(
      all: Array(merged.values), total: total, unknown: 0,
      searchNeedle: searchNeedle, selectedID: selectedID,
      offset: offset, limit: limit, history: history
    )
  }

  private static func finishObjectPage(
    all: [HistoryObject], total: UInt64, unknown: UInt64,
    searchNeedle: String, selectedID: String, offset: Int, limit: Int,
    history: HistoryState
  ) -> HistoryObjectPage {
    let chosen = selectedID.isEmpty ? nil : all.first(where: { $0.id == selectedID })
    let filtered =
      searchNeedle.isEmpty
      ? all
      : all.filter { $0.name.lowercased().contains(searchNeedle) }
    let sorted = filtered.map { ($0, $0.name.lowercased()) }.sorted { a, b in
      if a.0.count != b.0.count { return a.0.count > b.0.count }
      if a.1 != b.1 { return a.1.utf8.lexicographicallyPrecedes(b.1.utf8) }
      return a.0.id < b.0.id
    }.map(\.0)

    var page = HistoryObjectPage()
    page.selectedObject = chosen
    page.totalEvents = total
    page.unknownEvents = unknown
    page.readToken = "direct"
    page.history = history
    if offset < sorted.count {
      let end = min(sorted.count, offset + limit)
      page.items = Array(sorted[offset..<end])
      if end < sorted.count {
        page.nextCursor = "offset:\(end)"
      }
    }
    return page
  }
}
