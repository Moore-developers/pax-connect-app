import Foundation
import PaxCore

extension LogsWorkbenchStore {
  /// Stateless push-first hydration from daemon's in-memory `LogsDigest` (or `cache/logs.snap`).
  /// Populates all 3 primary dimensions (`应用 / 域名 / 系统`) in O(1) with 0 SQLite / QueryLogs RPCs.
  @discardableResult
  func applyLogsDigest(_ digest: LogsDigest) -> Bool {
    guard let telemetry, !privacyInvalid else { return false }
    if telemetry.connected {
      let h = telemetry.history
      let sameSummary = h.summaryGeneration.isEmpty || digest.summaryGeneration.isEmpty
        || h.summaryGeneration == digest.summaryGeneration
      let sameJournal = h.journalGeneration.isEmpty || digest.journalGeneration.isEmpty
        || h.journalGeneration == digest.journalGeneration
      let sameDeletion = h.logDeletionGeneration == 0
        || h.logDeletionGeneration == digest.logDeletionGeneration
        || (h.logRemovalBeforeMs > 0
          && Int64(digest.from.timeIntervalSince1970 * 1000) >= h.logRemovalBeforeMs)
      guard sameSummary, sameJournal, sameDeletion else {
        return false
      }
    }

    let invGen = telemetry.invalidationGeneration
    let sessGen = telemetry.sessionGeneration
    let history = telemetry.history
    let from = digest.from.timeIntervalSince1970 > 0
      ? digest.from
      : (digest.asOf.timeIntervalSince1970 > 0 ? digest.asOf : Date()).addingTimeInterval(-10800)
    let until = digest.asOf.timeIntervalSince1970 > 0 ? digest.asOf : Date()
    let revision = max(digest.logsRevision, history.logsRevision)

    let dims: [(String, Dimension)] = [
      ("application", .application),
      ("domain", .domain),
      ("system", .system),
    ]

    var appliedCurrent = false
    for (name, dim) in dims {
      guard let slice = digest.slice(for: name) else { continue }
      var rows = slice.objects.map {
        ObjectRow(
          id: $0.id,
          title: $0.id == "unknown" ? dim.unknown : $0.name,
          count: Int($0.count),
          symbol: $0.symbol
        )
      }
      if dim != .system {
        rows = rows.map { ($0, $0.title.lowercased()) }.sorted { a, b in
          if a.0.count != b.0.count { return a.0.count > b.0.count }
          return a.1 == b.1 ? a.0.id < b.0.id : a.1.utf8.lexicographicallyPrecedes(b.1.utf8)
        }.map(\.0)
      }
      let key = TabCacheKey(
        dimension: dim, rangeIndex: 0, level: .all,
        includeDNS: false, query: "", selectedObject: "all"
      )
      tabCache[key] = TabSnapshot(
        key: key,
        liveRecords: slice.records,
        liveObjects: rows,
        liveTotal: slice.totalEvents,
        recordTotal: slice.recordTotal,
        eventCursor: slice.nextCursor,
        objectCursor: slice.objectNextCursor,
        readToken: "",
        directoryToken: "",
        directoryStart: from,
        directoryEnd: until,
        directoryHistory: history,
        directoryOrder: rows.map(\.id),
        rangeStart: from,
        rangeEnd: until,
        seenSnapshot: (history, from, sessGen),
        logsRevision: revision,
        invalidationGeneration: invGen,
        sessionGeneration: sessGen
      )

      let isActiveDefaultPage =
        dimension == dim && rangeIndex == 0 && level == .all && !includeDNS
        && query.isEmpty && selectedObject == "all" && pageIndex == 0
        && !reading && requestedObject == nil && requestedPageIndex == nil
      if isActiveDefaultPage {
        rangeStart = from
        rangeEnd = until
        directoryStart = from
        directoryEnd = until
        directoryHistory = history
        directoryToken = ""
        readToken = ""
        resetDirectoryOrder = false
        directoryOrder = rows.map(\.id)
        liveTotal = slice.totalEvents
        if liveObjects != rows { liveObjects = rows }
        objectCursor = slice.objectNextCursor
        if liveRecords != slice.records { liveRecords = slice.records }
        recordTotal = slice.recordTotal
        eventCursor = slice.nextCursor
        seenSnapshot = (history, from, sessGen)
        liveMessage = ""
        invalidationRecovery = false
        initialized = true
        isLoading = false
        appliedCurrent = true
      }
    }
    return appliedCurrent || !digest.slices.isEmpty
  }

  /// True when the current view matches the default 30m page-1 slice served by `LogsDigest`.
  var isOnDefaultDigestSlice: Bool {
    rangeIndex == 0 && level == .all && !includeDNS && query.isEmpty
      && selectedObject == "all" && pageIndex == 0 && requestedObject == nil
      && dimension != .ip
  }

  /// Cold-start direct SQLite WAL hydration (`PaxLogsReadStore`, ~0.5ms, 0 RPC)
  /// replacing legacy `cache/logs.snap` disk persistence before Watch push arrives.
  func seedFromDirectSQLite() {
    guard !initialized, !privacyInvalid else { return }
    let now = Date()
    let from = now.addingTimeInterval(-10_800)
    let targetDim = dimension
    let dimName: String? =
      switch targetDim {
      case .application: "application"
      case .domain: "domain"
      case .system: "system"
      case .ip: nil
      }
    Task { @MainActor [weak self] in
      guard let dimName else { return }
      guard
        let objects = await PaxLogsReadStore.shared.queryRecentObjects(
          dimension: dimName, from: from, to: now, limit: 40),
        !objects.isEmpty
      else { return }
      guard let self, !self.initialized, !self.privacyInvalid else { return }
      let rows = objects.map {
        ObjectRow(
          id: $0.id, title: $0.key, count: $0.count,
          symbol: $0.id.hasPrefix("tool:") ? "terminal" : "")
      }
      self.rangeStart = from
      self.rangeEnd = now
      self.directoryStart = from
      self.directoryEnd = now
      self.directoryOrder = rows.map(\.id)
      if self.liveObjects != rows { self.liveObjects = rows }
      self.liveTotal = UInt64(objects.reduce(0) { $0 + $1.count })
    }
  }
}
