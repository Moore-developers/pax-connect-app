import Foundation
import PaxClient
import SQLite3

extension PaxTrafficReadStore {
  /// Hydrates up to 20 recent per-connection response latency samples per returned traffic row
  /// directly from `logs.db` (`col_connections` + `col_identities`), matching Go's
  /// `traffic_recent_responses.go` semantics with < 1.5 ms overhead and zero RPC.
  static func hydrateRecentResponsesFromLogs(
    page: inout TrafficPage,
    dimension: String,
    direction: String,
    logsStore: PaxLogsReadStore = .shared
  ) async {
    guard !PaxDataDirectory.directSQLiteDisabled, !page.items.isEmpty,
      let logsReader = logsStore.reader
    else { return }
    let dim = dimension.isEmpty ? "application" : dimension
    guard dim == "application" || dim == "domain" || dim == "system" || dim == "ip" else {
      return
    }
    let wantedIDs = Set(page.items.map(\.id))
    let fromNs = Int64((page.from.timeIntervalSince1970 * 1_000_000_000).rounded(.towardZero))
    let untilNs = Int64((page.asOf.timeIntervalSince1970 * 1_000_000_000).rounded(.towardZero))
    guard untilNs > fromNs else { return }
    let dirFilter = (direction == "proxy" || direction == "direct") ? direction : nil
    let reclassifyProcess = (dim == "application" || dim == "system")
    let wantCategory: PaxProcessClassifier.Category = dim == "application" ? .application : .system

    let fetched: [String: [TrafficResponsePoint]]? =
      (try? await logsReader.withDatabase { db -> [String: [TrafficResponsePoint]]? in
        let dirClause = dirFilter != nil ? " AND i.direction = ?" : ""
        let sql = """
          SELECT c.flow_key, c.started_ns, c.response_ms,
                 i.application_id, i.application, i.process, i.domain, i.ip
          FROM col_connections c
          JOIN col_identities i ON i.id = c.identity_id
          WHERE c.started_ns > ? AND c.started_ns <= ?
            AND c.response_known = 1 AND c.response_ms > 0\(dirClause)
          ORDER BY c.started_ns DESC
          LIMIT 4000;
          """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
          return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, fromNs)
        sqlite3_bind_int64(stmt, 2, untilNs)
        if let dirFilter {
          sqlite3_bind_text(
            stmt, 3, dirFilter, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }

        var pointsByID: [String: [TrafficResponsePoint]] = Dictionary(
          minimumCapacity: wantedIDs.count)
        var fullCount = 0
        let targetTotal = wantedIDs.count
        var classCache: [String: PaxProcessClassifier.Result] = [:]

        while true {
          let rc = sqlite3_step(stmt)
          if rc == SQLITE_DONE { break }
          guard rc == SQLITE_ROW else { return nil }

          let rowID: String
          if reclassifyProcess {
            let appID = PaxSQLiteColumn.string(stmt, 3)
            let appName = PaxSQLiteColumn.string(stmt, 4)
            let process = PaxSQLiteColumn.string(stmt, 5)
            let rawObj =
              !appID.isEmpty ? appID : (!process.isEmpty ? "process:" + process : appName)
            guard !rawObj.isEmpty else { continue }
            let cacheKey = rawObj + "\0" + process + "\0" + appName
            let cls: PaxProcessClassifier.Result
            if let cached = classCache[cacheKey] {
              cls = cached
            } else {
              let computed = PaxProcessClassifier.classify(
                objectID: rawObj, processPath: process, displayName: appName)
              classCache[cacheKey] = computed
              cls = computed
            }
            guard cls.category == wantCategory else { continue }
            rowID = cls.id
          } else if dim == "domain" {
            let domain = PaxSQLiteColumn.string(stmt, 6)
            guard !domain.isEmpty else { continue }
            rowID = domain
          } else {
            let ip = PaxSQLiteColumn.string(stmt, 7)
            guard !ip.isEmpty else { continue }
            rowID = ip
          }

          guard wantedIDs.contains(rowID) else { continue }
          var arr = pointsByID[rowID] ?? []
          if arr.count >= 20 { continue }

          let flowKey = PaxSQLiteColumn.string(stmt, 0)
          let startedNs = PaxSQLiteColumn.int64(stmt, 1)
          let ms = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 2)))
          guard ms > 0 else { continue }
          arr.append(
            TrafficResponsePoint(
              connectionKey: flowKey,
              startedAt: Date(timeIntervalSince1970: Double(startedNs) / 1_000_000_000.0),
              milliseconds: ms))
          pointsByID[rowID] = arr
          if arr.count == 20 {
            fullCount += 1
            if fullCount >= targetTotal { break }
          }
        }
        return pointsByID
      }) ?? nil

    guard let fetched, !fetched.isEmpty else { return }
    for idx in page.items.indices {
      let id = page.items[idx].id
      if let descPoints = fetched[id], !descPoints.isEmpty {
        let ascPoints = Array(descPoints.reversed())
        page.items[idx].recentResponses = ascPoints
        page.items[idx].recentResponsesState = "ready"
        if let last = ascPoints.last {
          page.items[idx].latestLatencyMS = last.milliseconds
          page.items[idx].latestLatencyAt = last.startedAt
          page.items[idx].latencyKnown = true
        }
      }
    }
  }
}
