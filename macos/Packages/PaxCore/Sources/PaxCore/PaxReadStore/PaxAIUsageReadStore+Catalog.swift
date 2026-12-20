import Foundation
import PaxClient
import SQLite3

extension PaxAIUsageReadStore {
  private struct CatalogPageCursor: Codable {
    let revision: UInt64
    let usageRevision: UInt64
    let offset: Int
    let cli: String
    let text: String
    let fromMs: Int64
    let toMs: Int64
  }

  /// Direct read-only SQLite WAL reader for `session_catalog` + `session_agents` (M1.3).
  public func querySessionCatalog(
    from: Date,
    to: Date,
    cli: String = "",
    query: String = "",
    pageToken: String = "",
    selected: AISessionKey? = nil,
    pageSize: Int = 100
  ) async -> AISessionCatalogPage? {
    guard let reader else { return nil }
    let fromMs = Int64((from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let toMs = Int64((to.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let limit = max(1, min(pageSize, 200))

    return (try? await reader.withDatabase { db in
      guard Self.schemaMatches(db) else { return nil }
      guard let state = Self.readMetaState(db) else { return nil }

      var offset = 0
      if !pageToken.isEmpty {
        guard let data = Data(base64Encoded: pageToken),
          let cursor = try? JSONDecoder().decode(CatalogPageCursor.self, from: data),
          cursor.revision == state.catalogRevision,
          cursor.usageRevision == state.revision,
          cursor.cli == cli,
          cursor.text == query,
          cursor.fromMs == fromMs,
          cursor.toMs == toMs,
          cursor.offset >= 0
        else {
          return AISessionCatalogPage(
            revision: state.catalogRevision,
            usageRevision: state.revision,
            ready: state.catalogReady,
            resetRequired: true)
        }
        offset = cursor.offset
      }

      // 1. Read session_catalog rows
      struct RawCatalogRow {
        let key: AISessionKey
        var title: String
        var titleSource: String
        var titleStatus: String
        var lastActivityMs: Int64
        var isChild: Bool
        var projectName: String
      }
      var catalog: [AISessionKey: RawCatalogRow] = [:]
      do {
        let sql = """
          SELECT cli,session,title,title_source,title_status,last_activity,is_child,project_name
          FROM session_catalog;
          """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        while true {
          let rc = sqlite3_step(stmt)
          if rc == SQLITE_DONE { break }
          guard rc == SQLITE_ROW else { return nil }
          let key = AISessionKey(
            cli: PaxSQLiteColumn.string(stmt, 0),
            session: PaxSQLiteColumn.string(stmt, 1))
          catalog[key] = RawCatalogRow(
            key: key,
            title: PaxSQLiteColumn.string(stmt, 2),
            titleSource: PaxSQLiteColumn.string(stmt, 3),
            titleStatus: PaxSQLiteColumn.string(stmt, 4),
            lastActivityMs: PaxSQLiteColumn.int64(stmt, 5),
            isChild: PaxSQLiteColumn.int64(stmt, 6) != 0,
            projectName: PaxSQLiteColumn.string(stmt, 7))
        }
      }

      // 2. Read child -> parent links from session_agents
      var parentOf: [AISessionKey: AISessionKey] = [:]
      do {
        let sql = "SELECT cli,session,agent,parent FROM session_agents;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
          defer { sqlite3_finalize(stmt) }
          while sqlite3_step(stmt) == SQLITE_ROW {
            let c = PaxSQLiteColumn.string(stmt, 0)
            let ownerSession = PaxSQLiteColumn.string(stmt, 1)
            let agentID = PaxSQLiteColumn.string(stmt, 2)
            let parentID = PaxSQLiteColumn.string(stmt, 3)
            let target = parentID.isEmpty ? ownerSession : parentID
            if !agentID.isEmpty && !target.isEmpty && agentID != target {
              parentOf[AISessionKey(cli: c, session: agentID)] = AISessionKey(
                cli: c, session: target)
            }
          }
        }
      }

      func scopes(of key: AISessionKey) -> [AISessionKey] {
        var result = [key]
        var seen: Set<AISessionKey> = [key]
        var cur = key
        while let parent = parentOf[cur], !seen.contains(parent) {
          seen.insert(parent)
          result.append(parent)
          cur = parent
        }
        return result
      }

      // 3. Determine included keys in [fromMs, toMs)
      var included: Set<AISessionKey> = []
      for (key, row) in catalog {
        if toMs == 0 || (row.lastActivityMs >= fromMs && row.lastActivityMs < toMs) {
          included.insert(key)
        }
      }
      if toMs > fromMs {
        let sql = "SELECT DISTINCT cli,session FROM requests WHERE at>=? AND at<?;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
          defer { sqlite3_finalize(stmt) }
          sqlite3_bind_int64(stmt, 1, fromMs)
          sqlite3_bind_int64(stmt, 2, toMs)
          while sqlite3_step(stmt) == SQLITE_ROW {
            let k = AISessionKey(
              cli: PaxSQLiteColumn.string(stmt, 0),
              session: PaxSQLiteColumn.string(stmt, 1))
            for scope in scopes(of: k) { included.insert(scope) }
          }
        }
      }

      // 4. Propagate max lastActivity up to parent scopes
      var maxActivity: [AISessionKey: Int64] = [:]
      for (key, row) in catalog {
        for scope in scopes(of: key) {
          maxActivity[scope] = max(maxActivity[scope] ?? 0, row.lastActivityMs)
        }
      }

      // 5. Filter & sort
      var counts: [String: Int] = [:]
      var selectedEntry: AISessionCatalogEntry?
      var filtered: [(entry: AISessionCatalogEntry, activityMs: Int64)] = []
      let lowerText = query.lowercased()

      for (key, row) in catalog {
        let linked = scopes(of: key).count > 1
        let unlinked = row.isChild && !linked
        let activityMs = max(row.lastActivityMs, maxActivity[key] ?? 0)
        let entry = AISessionCatalogEntry(
          key: key,
          title: row.title,
          titleSource: row.titleSource,
          titleStatus: row.titleStatus,
          projectName: row.projectName,
          lastActivity: Date(timeIntervalSince1970: Double(activityMs) / 1000),
          unlinkedChild: unlinked)
        if let selected, key == selected {
          selectedEntry = entry
        }
        if !included.contains(key) || linked { continue }
        counts[key.cli, default: 0] += 1
        if !cli.isEmpty && key.cli != cli { continue }
        if !lowerText.isEmpty
          && !row.title.lowercased().contains(lowerText)
          && !key.session.lowercased().contains(lowerText)
        {
          continue
        }
        filtered.append((entry, activityMs))
      }

      filtered.sort { a, b in
        if a.activityMs != b.activityMs { return a.activityMs > b.activityMs }
        if a.entry.key.cli != b.entry.key.cli { return a.entry.key.cli < b.entry.key.cli }
        return a.entry.key.session < b.entry.key.session
      }

      // 6. Source errors
      var sourceErrors: [String: String] = [:]
      do {
        let sql = "SELECT cli,error FROM session_catalog_status WHERE error<>'';"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
          defer { sqlite3_finalize(stmt) }
          while sqlite3_step(stmt) == SQLITE_ROW {
            sourceErrors[PaxSQLiteColumn.string(stmt, 0)] = PaxSQLiteColumn.string(stmt, 1)
          }
        }
      }

      let total = filtered.count
      let pageSlice: [AISessionCatalogEntry]
      let nextToken: String
      if offset >= total {
        pageSlice = []
        nextToken = ""
      } else {
        let end = min(total, offset + limit)
        pageSlice = filtered[offset..<end].map(\.entry)
        if end < total {
          let cursor = CatalogPageCursor(
            revision: state.catalogRevision,
            usageRevision: state.revision,
            offset: end,
            cli: cli,
            text: query,
            fromMs: fromMs,
            toMs: toMs)
          nextToken = (try? JSONEncoder().encode(cursor).base64EncodedString()) ?? ""
        } else {
          nextToken = ""
        }
      }

      return AISessionCatalogPage(
        items: pageSlice,
        selected: selectedEntry,
        counts: counts,
        sourceErrors: sourceErrors,
        revision: state.catalogRevision,
        usageRevision: state.revision,
        ready: state.catalogReady,
        total: total,
        nextPageToken: nextToken,
        resetRequired: false)
    }) ?? nil
  }
}
