import Foundation
import PaxCore

extension LogsWorkbenchStore {
  struct TabCacheKey: Hashable {
    let dimension: Dimension
    let rangeIndex: Int
    let level: Level
    let includeDNS: Bool
    let query: String
    let selectedObject: String
  }

  struct TabSnapshot {
    let key: TabCacheKey
    let liveRecords: [LogRecord]
    let liveObjects: [ObjectRow]
    let liveTotal: UInt64
    let recordTotal: UInt64
    let eventCursor: String
    let objectCursor: String
    let readToken: String
    let directoryToken: String
    let directoryStart: Date?
    let directoryEnd: Date?
    let directoryHistory: HistoryState?
    let directoryOrder: [String]
    let rangeStart: Date?
    let rangeEnd: Date?
    let seenSnapshot: (history: HistoryState, from: Date?, session: UInt64)?
    let logsRevision: UInt64
    let invalidationGeneration: UInt64
    let sessionGeneration: UInt64
  }

  func currentTabCacheKey(dimension: Dimension? = nil, query: String? = nil, selectedObject: String? = nil) -> TabCacheKey {
    TabCacheKey(
      dimension: dimension ?? self.dimension,
      rangeIndex: rangeIndex,
      level: level,
      includeDNS: includeDNS,
      query: query ?? self.query,
      selectedObject: selectedObject ?? self.selectedObject
    )
  }

  func saveCurrentTabSnapshot() {
    guard let telemetry, initialized, !privacyInvalid, pageIndex == 0 else { return }
    let key = currentTabCacheKey()
    if tabCache[key] == nil && tabCache.count >= 12 {
      tabCache.removeAll(keepingCapacity: true)
    }
    tabCache[key] = TabSnapshot(
      key: key,
      liveRecords: liveRecords,
      liveObjects: liveObjects,
      liveTotal: liveTotal,
      recordTotal: recordTotal,
      eventCursor: eventCursor,
      objectCursor: objectCursor,
      readToken: readToken,
      directoryToken: directoryToken,
      directoryStart: directoryStart,
      directoryEnd: directoryEnd,
      directoryHistory: directoryHistory,
      directoryOrder: directoryOrder,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      seenSnapshot: seenSnapshot,
      logsRevision: telemetry.history.logsRevision,
      invalidationGeneration: telemetry.invalidationGeneration,
      sessionGeneration: telemetry.sessionGeneration
    )
  }

  /// Restores a cached TabSnapshot in <1ms (0 white flash).
  /// Returns `(hit, isExactRevision)`.
  func restoreTabSnapshot(for key: TabCacheKey) -> (hit: Bool, fresh: Bool) {
    guard let telemetry, !privacyInvalid, let snap = tabCache[key] else {
      return (false, false)
    }
    guard snap.invalidationGeneration == telemetry.invalidationGeneration,
      snap.sessionGeneration == telemetry.sessionGeneration
    else {
      tabCache.removeValue(forKey: key)
      return (false, false)
    }
    liveRecords = snap.liveRecords
    liveObjects = snap.liveObjects
    liveTotal = snap.liveTotal
    recordTotal = snap.recordTotal
    eventCursor = snap.eventCursor
    objectCursor = snap.objectCursor
    readToken = snap.readToken
    directoryToken = snap.directoryToken
    directoryStart = snap.directoryStart
    directoryEnd = snap.directoryEnd
    directoryHistory = snap.directoryHistory
    directoryOrder = snap.directoryOrder
    rangeStart = snap.rangeStart
    rangeEnd = snap.rangeEnd
    seenSnapshot = snap.seenSnapshot
    resetDirectoryOrder = false
    pageIndex = 0
    pageCursors = [""]
    perform(.select(nil))
    reading = false
    initialized = true
    liveMessage = ""
    return (true, snap.logsRevision == telemetry.history.logsRevision)
  }

  func clearTabCache() {
    prefetchTask?.cancel()
    prefetchTask = nil
    tabCache.removeAll()
  }

  /// Quietly prefetches the other 2 primary tabs (.application, .domain, .system) in the background
  /// so switching tabs hits tabCache in <1ms with 0 RPCs.
  func schedulePrefetchOtherTabs() {
    guard let telemetry, telemetry.available, telemetry.logSummaryAvailable, !privacyInvalid,
      pageIndex == 0, query.isEmpty
    else { return }
    prefetchTask?.cancel()
    let revision = telemetry.history.logsRevision
    let invGen = telemetry.invalidationGeneration
    let sessGen = telemetry.sessionGeneration
    let curRange = rangeIndex
    let curLevel = level
    let curDNS = includeDNS
    let usesViewsNow = usesViews
    let appPagesSupported = telemetry.applicationWorkbenchPageAvailable
    let curDim = dimension
    let targets: [(Dimension, Int)] =
      [.application, .domain, .system].filter { $0 != curDim }.map { ($0, curRange) }
      + [0, 1, 2].filter { $0 != curRange }.map { (curDim, $0) }

    prefetchTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(80))
      guard let self, !Task.isCancelled else { return }
      for (dim, targetRange) in targets {
        guard !Task.isCancelled, let tel = self.telemetry, tel.available,
          tel.invalidationGeneration == invGen, tel.sessionGeneration == sessGen,
          self.rangeIndex == curRange, self.level == curLevel, self.includeDNS == curDNS
        else { return }
        let memObj = self.rememberedObject(for: dim)
        let key = TabCacheKey(
          dimension: dim, rangeIndex: targetRange, level: curLevel,
          includeDNS: curDNS, query: "", selectedObject: memObj
        )
        if let existing = self.tabCache[key],
          existing.logsRevision == revision,
          existing.invalidationGeneration == invGen,
          existing.sessionGeneration == sessGen
        {
          continue
        }
        let until = Date()
        let from = until.addingTimeInterval(-[1800.0, 21600, 86400][min(2, max(0, targetRange))])
        var q = LogFilter()
        q.scope = dim == .system ? "system" : "access"
        q.includeDNS = curDNS
        if usesViewsNow { q.view = "activity" }
        q.dimension = ["domain", "application", "ip", "system"][dim.rawValue]
        q.from = from
        q.until = until
        q.objectID = memObj == "all" ? "" : memObj
        q.level = ["", "error", "warning", "info"][curLevel.rawValue]
        q.applicationWorkbenchPage = (dim == .application && usesViewsNow && appPagesSupported)
        let frozenQ = q
        do {
          async let dirReq = tel.objects(frozenQ, force: false)
          async let pageReq = tel.logs(frozenQ, force: false)
          let (directory, page) = try await (dirReq, pageReq)
          guard !Task.isCancelled,
            tel.invalidationGeneration == invGen, tel.sessionGeneration == sessGen,
            !tel.logsInvalidated(since: page.history, from: from)
          else { return }
          var objects = directory.items
          if let selected = directory.selectedObject,
            !objects.contains(where: { $0.id == selected.id })
          {
            objects.append(selected)
          }
          var rows = objects.map {
            ObjectRow(
              id: $0.id, title: $0.id == "unknown" ? dim.unknown : $0.name,
              count: Int($0.count), symbol: $0.symbol
            )
          }
          if dim != .system {
            rows = rows.map { ($0, $0.title.lowercased()) }.sorted { a, b in
              if a.0.count != b.0.count { return a.0.count > b.0.count }
              return a.1 == b.1 ? a.0.id < b.0.id : a.1.utf8.lexicographicallyPrecedes(b.1.utf8)
            }.map(\.0)
          }
          self.tabCache[key] = TabSnapshot(
            key: key,
            liveRecords: page.records,
            liveObjects: rows,
            liveTotal: directory.totalEvents,
            recordTotal: page.total,
            eventCursor: page.nextCursor,
            objectCursor: directory.nextCursor,
            readToken: page.readToken,
            directoryToken: directory.readToken,
            directoryStart: from,
            directoryEnd: until,
            directoryHistory: directory.history,
            directoryOrder: rows.map(\.id),
            rangeStart: from,
            rangeEnd: until,
            seenSnapshot: (page.history, from, sessGen),
            logsRevision: revision,
            invalidationGeneration: invGen,
            sessionGeneration: sessGen
          )
        } catch {
          // Prefetch is best-effort; ignore transient errors.
        }
      }
    }
  }
}
