import Foundation
import PaxClient
import SQLite3

extension PaxAIUsageReadStore {
  private static let logPageSize = 50

  /// Direct SQLite WAL query for AI usage request logs (`requests` table), avoiding
  /// any Go daemon round-trip or opening `ai_usage.db` in `pax-connectd`.
  public func queryLogs(
    from: Date,
    to: Date,
    filter: AIUsageFilter
  ) async -> AIUsageLogPage? {
    guard let reader else { return nil }
    let fromMs = Int64((from.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let toMs = Int64((to.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard toMs > fromMs else { return nil }

    return (try? await reader.withDatabase { db in
      guard Self.schemaMatches(db) else { return nil }
      guard let state = Self.readMetaState(db) else { return nil }
      if let expectedGen = filter.expectedGeneration, state.generation != expectedGen {
        return nil
      }
      if let expectedRev = filter.expectedRevision, state.revision != expectedRev {
        return nil
      }

      var whereParts = ["at >= ?", "at < ?"]
      var intBinds: [Int64] = [fromMs, toMs]
      var textBinds: [String] = []
      enum BindSlot {
        case int(Int)
        case text(Int)
      }
      var bindOrder: [BindSlot] = [.int(0), .int(1)]

      func appendText(_ clause: String, _ value: String) {
        let idx = textBinds.count
        textBinds.append(value)
        whereParts.append(clause)
        bindOrder.append(.text(idx))
      }
      func appendInt(_ clause: String, _ value: Int64) {
        let idx = intBinds.count
        intBinds.append(value)
        whereParts.append(clause)
        bindOrder.append(.int(idx))
      }

      if !filter.cli.isEmpty { appendText("cli = ?", filter.cli) }
      if !filter.profile.isEmpty { appendText("profile_id = ?", filter.profile) }
      if !filter.model.isEmpty { appendText("model = ?", filter.model) }
      if let minCost = filter.minOfficialCostMicro {
        appendInt("(c0 + c1 + c2 + c3) >= ?", minCost)
      }
      if let maxCost = filter.maxOfficialCostMicro {
        appendInt("(c0 + c1 + c2 + c3) <= ?", maxCost)
      }
      let trimmedQuery = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedQuery.isEmpty {
        let pattern = "%\(trimmedQuery.lowercased())%"
        whereParts.append(
          "(lower(model) LIKE ? OR lower(profile_name) LIKE ? OR lower(cli) LIKE ? OR lower(error) LIKE ?)"
        )
        for _ in 0..<4 {
          let idx = textBinds.count
          textBinds.append(pattern)
          bindOrder.append(.text(idx))
        }
      }

      let baseWhere = whereParts.joined(separator: " AND ")
      let countSQL = """
        SELECT
          COUNT(*),
          COALESCE(SUM(CASE WHEN succeeded <> 0 THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN succeeded = 0 THEN 1 ELSE 0 END), 0)
        FROM requests
        WHERE \(baseWhere);
        """

      let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      func bindSlots(_ stmt: OpaquePointer, slots: [BindSlot]) {
        for (i, slot) in slots.enumerated() {
          let col = Int32(i + 1)
          switch slot {
          case .int(let idx): sqlite3_bind_int64(stmt, col, intBinds[idx])
          case .text(let idx): sqlite3_bind_text(stmt, col, textBinds[idx], -1, transient)
          }
        }
      }

      var allCount = 0
      var okCount = 0
      var failCount = 0
      do {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, countSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
          return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindSlots(stmt, slots: bindOrder)
        if sqlite3_step(stmt) == SQLITE_ROW {
          allCount = PaxSQLiteColumn.int(stmt, 0)
          okCount = PaxSQLiteColumn.int(stmt, 1)
          failCount = PaxSQLiteColumn.int(stmt, 2)
        }
      }

      if let result = filter.result {
        appendInt("succeeded = ?", result ? 1 : 0)
      }
      let filteredWhere = whereParts.joined(separator: " AND ")

      var totals = AIUsageTotals()
      let totalsSQL = """
        SELECT
          COUNT(*),
          COALESCE(SUM(CASE WHEN succeeded <> 0 THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN succeeded = 0 THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(input), 0),
          COALESCE(SUM(read), 0),
          COALESCE(SUM(write), 0),
          COALESCE(SUM(output), 0),
          COALESCE(SUM(cost), 0),
          COALESCE(SUM(c0), 0),
          COALESCE(SUM(c1), 0),
          COALESCE(SUM(c2), 0),
          COALESCE(SUM(c3), 0)
        FROM requests
        WHERE \(filteredWhere);
        """
      do {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, totalsSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
          return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindSlots(stmt, slots: bindOrder)
        if sqlite3_step(stmt) == SQLITE_ROW {
          var t = AIUsageTotals()
          t.count = PaxSQLiteColumn.int(stmt, 0)
          t.success = PaxSQLiteColumn.int(stmt, 1)
          t.input = PaxSQLiteColumn.int(stmt, 3)
          t.read = PaxSQLiteColumn.int(stmt, 4)
          t.write = PaxSQLiteColumn.int(stmt, 5)
          t.output = PaxSQLiteColumn.int(stmt, 6)
          t.cost = Double(PaxSQLiteColumn.int64(stmt, 7)) / 1_000_000
          t.costs = [
            Double(PaxSQLiteColumn.int64(stmt, 8)) / 1_000_000,
            Double(PaxSQLiteColumn.int64(stmt, 9)) / 1_000_000,
            Double(PaxSQLiteColumn.int64(stmt, 10)) / 1_000_000,
            Double(PaxSQLiteColumn.int64(stmt, 11)) / 1_000_000,
          ]
          totals = t
        }
      }

      let offset = max(0, filter.page) * Self.logPageSize
      let pageSQL = """
        SELECT
          cli, request_key, at, profile_id, profile_name, model,
          streaming, succeeded, error, input, read, write, output,
          input_price, output_price, multiplier, tps, elapsed,
          cost, c0, c1, c2, c3
        FROM requests
        WHERE \(filteredWhere)
        ORDER BY at DESC, request_key DESC
        LIMIT ? OFFSET ?;
        """
      var rows: [AIUsageRequest] = []
      rows.reserveCapacity(Self.logPageSize)
      do {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, pageSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
          return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindSlots(stmt, slots: bindOrder)
        sqlite3_bind_int64(stmt, Int32(bindOrder.count + 1), Int64(Self.logPageSize))
        sqlite3_bind_int64(stmt, Int32(bindOrder.count + 2), Int64(offset))

        while true {
          let rc = sqlite3_step(stmt)
          if rc == SQLITE_DONE { break }
          guard rc == SQLITE_ROW else { return nil }
          let cliCode = PaxSQLiteColumn.string(stmt, 0)
          guard let client = AIClient(code: cliCode) else { continue }
          let reqKey = PaxSQLiteColumn.string(stmt, 1)
          let atMs = PaxSQLiteColumn.int64(stmt, 2)
          let errStr = PaxSQLiteColumn.string(stmt, 8)
          let inputPrice: Double? =
            sqlite3_column_type(stmt, 13) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 13)
          let outputPrice: Double? =
            sqlite3_column_type(stmt, 14) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 14)
          let tps: Double? =
            sqlite3_column_type(stmt, 16) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 16)
          let elapsed: Double? =
            sqlite3_column_type(stmt, 17) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 17)

          let req = AIUsageRequest(
            id: "\(cliCode):\(reqKey)",
            at: Date(timeIntervalSince1970: Double(atMs) / 1000),
            profileID: PaxSQLiteColumn.string(stmt, 3),
            profileName: PaxSQLiteColumn.string(stmt, 4),
            modelID: PaxSQLiteColumn.string(stmt, 5),
            client: client,
            succeeded: PaxSQLiteColumn.int64(stmt, 7) != 0,
            input: PaxSQLiteColumn.int(stmt, 9),
            read: PaxSQLiteColumn.int(stmt, 10),
            write: PaxSQLiteColumn.int(stmt, 11),
            output: PaxSQLiteColumn.int(stmt, 12),
            inputPrice: inputPrice,
            outputPrice: outputPrice,
            multiplier: sqlite3_column_double(stmt, 15),
            tps: tps,
            elapsed: elapsed,
            streaming: PaxSQLiteColumn.int64(stmt, 6) != 0,
            errorMessage: errStr.isEmpty ? nil : errStr
          )
          rows.append(req)
        }
      }

      return AIUsageLogPage(
        requests: rows,
        all: allCount,
        success: okCount,
        failed: failCount,
        totals: totals,
        state: state
      )
    }) ?? nil
  }
}
