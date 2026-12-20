import Foundation
import PaxCore

extension LogsWorkbenchStore {
  convenience init(telemetry: TelemetryStore) {
    self.init(events: [], backendAvailable: false)
    self.telemetry = telemetry
    // Channel B single source of truth: logs.db WAL (via PaxStorageWatcher -> PaxLogsReadStore).
    // Do NOT dual-write ungrouped live observation pushes into liveObjects / liveRecords.
    seedFromDirectSQLite()
  }
  func stopQueries() {
    queryTask?.cancel()
    queryTask = nil
    requestGeneration &+= 1
    isLoading = false
    pageLoading = false
    requestedPageIndex = nil
    requestedObject = nil
  }
  func scheduleReload(
    directoryOnly: Bool = false, eventsOnly: Bool = false, delay: Bool = false, fresh: Bool = false,
    moreEvents: Bool = false, moreObjects: Bool = false, objectTarget: String? = nil,
    followsLatest: Bool = false, silent: Bool = false
  ) {
    queryTask?.cancel()
    requestGeneration &+= 1
    pageLoading = false
    requestedPageIndex = nil
    requestedObject = objectTarget
    let request = requestGeneration
    queryTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if request == self.requestGeneration { self.requestedObject = nil }
      }
      if delay { do { try await Task.sleep(for: .milliseconds(300)) } catch { return } }
      guard !Task.isCancelled, self.telemetry?.isShown(.logs, focus: false) == true else {
        return
      }
      await self.reload(
        moreEvents: moreEvents, moreObjects: moreObjects, directoryOnly: directoryOnly,
        eventsOnly: eventsOnly, fresh: fresh, request: objectTarget == nil ? nil : request,
        followsLatest: followsLatest, objectTarget: objectTarget, silent: silent)
    }
  }
  func revokeSnapshot() {
    guard privacyInvalid, let telemetry else { return }
    let identity = "\(telemetry.sessionGeneration):\(telemetry.invalidationGeneration)"
    guard revokedIdentity != identity else { return }
    revokedIdentity = identity
    invalidationRecovery = initialized
    liveMessage = ""
    clearTabCache()
    stopQueries()
    liveRecords = []
    liveObjects = []
    seenLiveRecordIDs.removeAll(keepingCapacity: true)
    liveTotal = 0
    recordTotal = 0
    eventCursor = ""
    objectCursor = ""
    readToken = ""
    directoryToken = ""
    // Keep opaque page offsets and the reading anchor, but never reuse revoked tokens.
    perform(.select(nil))
  }
  func updateSnapshotOnEntry(entering: Bool = false) async {
    let recovering = privacyInvalid
    revokeSnapshot()
    if entering {
      reading = false
      resetDirectoryOrder = true
      rangeStart = nil
      rangeEnd = nil
    }
    await reload(fresh: true, followsLatest: !entering && !recovering)
  }
  func resetRange() {
    let cached = restoreTabSnapshot(for: currentTabCacheKey())
    if cached.hit {
      schedulePrefetchOtherTabs()
      if cached.fresh { return }
      scheduleReload(fresh: false)
      return
    }
    rangeStart = nil
    rangeEnd = nil
    readToken = ""
    scheduleReload(fresh: true)
  }
  func filter() -> LogFilter {
    var q = LogFilter()
    q.scope = dimension == .system ? "system" : "access"
    q.includeDNS = includeDNS
    if usesViews { q.view = "activity" }
    q.dimension = ["domain", "application", "ip", "system"][dimension.rawValue]
    q.from = rangeStart
    q.until = rangeEnd
    q.objectID = selectedObject == "all" ? "" : selectedObject
    q.level = ["", "error", "warning", "info"][level.rawValue]
    return q
  }
  func reload(
    moreEvents: Bool = false, moreObjects: Bool = false, directoryOnly: Bool = false,
    eventsOnly: Bool = false, fresh: Bool = false, pageCursor: String? = nil,
    pageTarget: Int? = nil,
    request: UInt64? = nil, followsLatest: Bool = false, objectTarget: String? = nil,
    directoryFromPage: Bool = false, recoverPage: Bool = false, silent: Bool = false
  ) async {
    guard let telemetry else {
      setLiveMessage("logs_read.backend_update")
      return
    }
    let canDirectRead = !PaxDataDirectory.directSQLiteDisabled
    guard canDirectRead || (telemetry.available && telemetry.logSummaryAvailable) else {
      setLiveMessage("logs_read.backend_update")
      return
    }
    if let request, request != requestGeneration { return }
    if pageCursor == nil && !moreEvents && !moreObjects && !directoryOnly
      && !invalidationRecovery && objectTarget == nil
    {
      pageIndex = 0
      requestedPageIndex = 0
      pageCursors = [""]
    }
    if request == nil { requestGeneration &+= 1 }
    let generation = requestGeneration
    let trackLoading = !directoryFromPage && (!silent || !initialized)
    if trackLoading { isLoading = true }
    defer {
      if generation == requestGeneration && trackLoading {
        isLoading = false
        if Task.isCancelled {
          if request != nil { pageLoading = false }
          requestGeneration &+= 1
        }
      }
    }
    let session = telemetry.sessionGeneration
    let previousHistory = telemetry.history
    let latestRange = followsLatest || objectTarget != nil
    let until = latestRange ? Date() : rangeEnd ?? Date()
    let from =
      latestRange || rangeStart == nil
      ? until.addingTimeInterval(-10800.0) : rangeStart
    var base = filter()
    base.from = from
    base.until = until
    base.applicationWorkbenchPage = usesApplicationPages
    let targetObject = objectTarget ?? selectedObject
    base.objectID = targetObject == "all" ? "" : targetObject
    var q = base
    var directoryCommit: (() -> Void)?
    var nextReadToken = readToken
    var selectedDirectoryID: String?
    do {
      if let objectTarget, usesApplicationPages {
        let page = try await fetchLogs(base, force: true)
        guard !Task.isCancelled, generation == requestGeneration,
          session == telemetry.sessionGeneration,
          !telemetry.logsInvalidated(since: page.history, from: from)
        else { return }
        commitObjectSelection(objectTarget)
        acceptPage(page, filter: base, session: session)
        requestedObject = nil
        isLoading = false
        // Direct SQLite reads share the stateless "direct" token; skip the redundant
        // second directory reload that previously caused a two-stage object-switch flash.
        if page.readToken != "direct" {
          await reload(directoryOnly: true, request: generation, directoryFromPage: true)
        }
        return
      }
      // The directory response can be newer than the last Watch update.
      if let objectTarget, !directoryToken.isEmpty,
        (directoryHistory?.logsRevision ?? 0) >= previousHistory.logsRevision
      {
        var frozen = base
        frozen.from = directoryStart
        frozen.until = directoryEnd
        frozen.readToken = directoryToken
        do {
          let page = try await fetchLogs(frozen, force: true)
          guard !Task.isCancelled, generation == requestGeneration,
            session == telemetry.sessionGeneration, !privacyInvalid,
            !telemetry.logsInvalidated(since: page.history, from: frozen.from)
          else { return }
          commitObjectSelection(objectTarget)
          acceptPage(page, filter: frozen, session: session)
          return
        } catch {
          // A retained snapshot can expire or take longer to read as history changes.
          let code = (error as? ProductError)?.code
          guard
            code == "history_cursor_expired" || code == "history_expired"
              || (error as? ClientError) == .timeout
          else { throw error }
          guard !Task.isCancelled, generation == requestGeneration,
            session == telemetry.sessionGeneration, !privacyInvalid
          else { return }
        }
      }
      if moreEvents || moreObjects || eventsOnly { q.readToken = readToken }
      // Fast parallel path: on a cold full reload (tab switch / range change / initial open),
      // fire QueryLogObjects and QueryLogs concurrently over the multiplexed HTTP/2 channel.
      let canParallelize =
        !moreEvents && !moreObjects && !directoryOnly && !eventsOnly && pageCursor == nil
        && !invalidationRecovery && objectTarget == nil && q.readToken.isEmpty
      if canParallelize {
        var dirQ = base
        dirQ.search = query
        dirQ.cursor = ""
        let frozenDirQ = dirQ
        let pageQ = base
        async let dirReq = fetchObjects(frozenDirQ, force: fresh)
        async let pageReq = fetchLogs(pageQ, force: fresh)
        let (directory, page) = try await (dirReq, pageReq)
        guard !Task.isCancelled, generation == requestGeneration,
          session == telemetry.sessionGeneration,
          !telemetry.logsInvalidated(since: previousHistory, from: from),
          !telemetry.logsInvalidated(since: page.history, from: from),
          !followsLatest || !reading
        else { return }
        var objects = directory.items
        if query.isEmpty, let selected = directory.selectedObject,
          !objects.contains(where: { $0.id == selected.id })
        {
          objects.append(selected)
        }
        let rows = objects.map {
          ObjectRow(
            id: $0.id, title: $0.id == "unknown" ? dimension.unknown : $0.name,
            count: Int($0.count), symbol: $0.symbol
          )
        }
        var combined = rows
        if dimension != .system {
          combined = combined.map { ($0, $0.title.lowercased()) }.sorted { a, b in
            if a.0.count != b.0.count { return a.0.count > b.0.count }
            return a.1 == b.1 ? a.0.id < b.0.id : a.1.utf8.lexicographicallyPrecedes(b.1.utf8)
          }.map(\.0)
        }
        if !resetDirectoryOrder {
          let ranks = Dictionary(
            uniqueKeysWithValues: directoryOrder.enumerated().map { ($0.element, $0.offset) })
          combined = combined.enumerated().sorted {
            let left = ranks[$0.element.id] ?? (ranks.count + $0.offset)
            let right = ranks[$1.element.id] ?? (ranks.count + $1.offset)
            return left < right
          }.map(\.element)
        }
        self.restoreDirectorySelection(directory.selectedObject?.id)
        self.directoryToken = directory.readToken
        self.directoryStart = dirQ.from
        self.directoryEnd = dirQ.until
        self.directoryHistory = directory.history
        self.resetDirectoryOrder = false
        self.directoryOrder = combined.map(\.id)
        self.liveTotal = directory.totalEvents
        if self.liveObjects != combined { self.liveObjects = combined }
        self.objectCursor = directory.nextCursor
        acceptPage(page, filter: pageQ, session: session)
        saveCurrentTabSnapshot()
        schedulePrefetchOtherTabs()
        return
      }
      if !moreEvents && !eventsOnly {
        if directoryOnly && usesApplicationPages { q.readToken = readToken }
        if moreObjects {
          q.readToken = directoryToken
          q.from = directoryStart
          q.until = directoryEnd
        }
        q.search = query
        q.cursor = moreObjects ? objectCursor : ""
        let directory = try await fetchObjects(q, force: fresh || objectTarget != nil)
        guard !Task.isCancelled, generation == requestGeneration,
          session == telemetry.sessionGeneration,
          !telemetry.logsInvalidated(since: previousHistory, from: from),
          !followsLatest || !reading
        else { return }
        selectedDirectoryID = directory.selectedObject?.id
        if !directoryOnly && !moreObjects { nextReadToken = directory.readToken }
        var objects = directory.items
        if query.isEmpty, let selected = directory.selectedObject,
          !objects.contains(where: { $0.id == selected.id })
        {
          objects.append(selected)
        }
        let rows = objects.map {
          ObjectRow(
            id: $0.id, title: $0.id == "unknown" ? dimension.unknown : $0.name,
            count: Int($0.count), symbol: $0.symbol
          )
        }
        var combined: [ObjectRow]
        if moreObjects {
          var seen = Set<String>(minimumCapacity: liveObjects.count + rows.count)
          combined = []
          combined.reserveCapacity(liveObjects.count + rows.count)
          for row in liveObjects where seen.insert(row.id).inserted { combined.append(row) }
          for row in rows where seen.insert(row.id).inserted { combined.append(row) }
        } else {
          combined = rows
        }
        if dimension != .system {
          combined = combined.map { ($0, $0.title.lowercased()) }.sorted { a, b in
            if a.0.count != b.0.count { return a.0.count > b.0.count }
            return a.1 == b.1 ? a.0.id < b.0.id : a.1.utf8.lexicographicallyPrecedes(b.1.utf8)
          }.map(\.0)
        }
        if !resetDirectoryOrder {
          let ranks = Dictionary(
            uniqueKeysWithValues: directoryOrder.enumerated().map { ($0.element, $0.offset) })
          combined = combined.enumerated().sorted {
            let left = ranks[$0.element.id] ?? (ranks.count + $0.offset)
            let right = ranks[$1.element.id] ?? (ranks.count + $1.offset)
            return left < right
          }.map(\.element)
        }
        let directoryFrom = q.from
        let directoryUntil = q.until
        directoryCommit = {
          if !moreObjects {
            if objectTarget == nil && !directoryOnly {
              self.restoreDirectorySelection(directory.selectedObject?.id)
            }
            self.directoryToken = directory.readToken
            self.directoryStart = directoryFrom
            self.directoryEnd = directoryUntil
            self.directoryHistory = directory.history
          }
          self.resetDirectoryOrder = false
          self.directoryOrder = combined.map(\.id)
          self.liveTotal = directory.totalEvents
          if self.liveObjects != combined { self.liveObjects = combined }
          self.objectCursor = directory.nextCursor
        }
        if directoryOnly || moreObjects {
          directoryCommit?()
          // A directory-only query cannot make previously revoked records valid.
          return
        }
      }
      q = base
      q.readToken = nextReadToken
      if directoryCommit != nil && targetObject != "all" && selectedDirectoryID != targetObject {
        q.objectID = ""
      }
      q.cursor = pageCursor ?? (moreEvents ? eventCursor : "")
      let opensReplacementPage =
        usesApplicationPages && (recoverPage || invalidationRecovery && pageIndex > 0)
      if opensReplacementPage {
        q.readToken = ""
        q.cursor = ""
        q.recoveryOffset = UInt32(clamping: (pageTarget ?? pageIndex) * 100)
      }
      var page = try await fetchLogs(q, force: fresh || objectTarget != nil)
      var recoveredPage: Int?
      if opensReplacementPage {
        recoveredPage = min(Int(q.recoveryOffset) / 100, max(0, (Int(page.total) - 1) / 100))
      } else if objectTarget == nil, invalidationRecovery, pageIndex > 0, !usesApplicationPages {
        let target = min(pageIndex, max(0, (Int(page.total) - 1) / 100))
        if target > 0, pageCursors.indices.contains(target) {
          q.cursor = pageCursors[target]
          q.readToken = page.readToken
          page = try await fetchLogs(q, force: true)
        }
        recoveredPage = target
      }
      guard !Task.isCancelled, generation == requestGeneration,
        session == telemetry.sessionGeneration,
        !telemetry.logsInvalidated(since: previousHistory, from: from),
        !followsLatest || !reading
      else { return }
      directoryCommit?()
      if objectTarget != nil {
        commitObjectSelection(q.objectID.isEmpty ? "all" : q.objectID)
      } else if let target = recoveredPage ?? pageTarget {
        pageIndex = target
      }
      if opensReplacementPage {
        pageCursors = Array(repeating: "", count: pageIndex + 1)
      }
      acceptPage(page, filter: q, session: session)
      if opensReplacementPage || eventsOnly && directoryIsSyncing {
        isLoading = false
        pageLoading = false
        await reload(directoryOnly: true, request: generation, directoryFromPage: true)
      }

    } catch {
      if Task.isCancelled || error is CancellationError {
        return
      }
      guard generation == requestGeneration,
        session == telemetry.sessionGeneration
      else { return }
      if usesApplicationPages, eventsOnly, !recoverPage, !privacyInvalid,
        (error as? ProductError)?.code == "history_cursor_expired"
      {
        await reload(
          eventsOnly: true, pageCursor: "", pageTarget: pageTarget, request: generation,
          recoverPage: true)
        return
      }
      if directoryFromPage {
        setLiveMessage("logs_read.directory_failed", failure: ProductFailure(error))
        return
      }
      setLiveMessage(
        privacyInvalid || !initialized ? "logs_read.failed" : "logs_read.failed_retained",
        failure: ProductFailure(error))
    }
  }

  private func acceptPage(_ page: HistoryLogPage, filter: LogFilter, session: UInt64) {
    rangeStart = filter.from
    rangeEnd = filter.until
    requestedPageIndex = nil
    if liveRecords != page.records { liveRecords = page.records }
    recordTotal = page.total
    eventCursor = page.nextCursor
    readToken = page.readToken
    seenSnapshot = (page.history, filter.from, session)
    if invalidationRecovery { setLiveMessage("logs_read.recovered") } else { liveMessage = "" }
    invalidationRecovery = false
    initialized = true
    saveCurrentTabSnapshot()
    schedulePrefetchOtherTabs()
  }

  /// Direct SQLite WAL read (`PaxLogsReadStore`) with RPC fallback when local DB is unavailable.
  func fetchObjects(_ filter: LogFilter, force: Bool) async throws -> HistoryObjectPage {
    let history = telemetry?.history ?? HistoryState()
    if filter.view == "activity",
      let direct = await PaxLogsReadStore.shared.queryActivityObjects(
        filter: filter, history: history)
    {
      return direct
    }
    guard let telemetry, telemetry.available else { throw ClientError.unavailable }
    return try await telemetry.objects(filter, force: force)
  }

  /// Direct SQLite WAL read (`PaxLogsReadStore`) with RPC fallback when local DB is unavailable.
  func fetchLogs(_ filter: LogFilter, force: Bool) async throws -> HistoryLogPage {
    let history = telemetry?.history ?? HistoryState()
    if filter.view == "activity",
      let direct = await PaxLogsReadStore.shared.queryActivityPage(
        filter: filter, history: history)
    {
      return direct
    }
    guard let telemetry, telemetry.available else { throw ClientError.unavailable }
    return try await telemetry.logs(filter, force: force)
  }
}
