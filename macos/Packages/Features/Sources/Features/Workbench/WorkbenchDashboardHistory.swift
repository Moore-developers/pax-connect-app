import Foundation
import PaxCore

/// The five readers share visibility, never an interval or an in-flight barrier.
enum DashboardReadGroup: String, CaseIterable {
  case today, analysis, route, usage, activity
  var domains: Set<RefreshDomain> {
    switch self {
    case .today: [.trafficData]
    case .analysis: [.traffic]
    case .route: [.routeHistory]
    case .usage: [.aiUsage]
    case .activity: [.logs]
    }
  }
}

struct DashboardCalendarIdentity: Equatable {
  var day = Calendar.current.startOfDay(for: Date())
  var timeZone = Calendar.current.timeZone.identifier
}

extension WorkbenchDashboardViewController {
  var canReadDashboard: Bool {
    pageVisible && telemetry?.connected == true
      && telemetry?.isShown(.dashboard, focus: pageRefresh == nil) == true
      && (pageRefresh == nil
        || (pageRefresh?.windowVisible == true && pageRefresh?.connected == true))
  }
  func bindRefresh() {
    for group in DashboardReadGroup.allCases {
      pageRefresh?.bind(.dashboard, consumer: group.rawValue, domains: group.domains) {
        [weak self] in
        await self?.read(group)
      }
    }
  }
  func requestRead(_ group: DashboardReadGroup, restart: Bool = false) {
    if let pageRefresh {
      pageRefresh.request(.dashboard, consumer: group.rawValue, restart: restart)
    } else if canReadDashboard {
      if restart {
        fallbackTasks[group]?.cancel()
        fallbackTasks[group] = nil
      }
      guard fallbackTasks[group] == nil else { return }
      fallbackTasks[group] = Task { [weak self] in await self?.read(group) }
    }
  }
  func fetchTelemetry() {
    for group in DashboardReadGroup.allCases { requestRead(group) }
  }
  func reloadTelemetry() async {
    async let today: Void = read(.today)
    async let analysis: Void = read(.analysis)
    async let route: Void = read(.route)
    async let usage: Void = read(.usage)
    async let activity: Void = read(.activity)
    _ = await (today, analysis, route, usage, activity)
  }
  func syncTelemetry() {
    guard pageRefresh == nil, let telemetry else { return }
    guard canReadDashboard else {
      for task in fallbackTasks.values { task.cancel() }
      fallbackTasks.removeAll()
      telemetryGate = ""
      return
    }
    let gate = "\(telemetry.sessionGeneration):\(telemetry.capabilities.sorted())"
    guard gate != telemetryGate else { return }
    telemetryGate = gate
    fetchTelemetry()
  }
  func read(_ group: DashboardReadGroup) async {
    guard canReadDashboard, let telemetry else { return }
    reconcileCalendar()
    guard !Task.isCancelled else { return }
    let session = telemetry.sessionGeneration
    let date = calendarIdentity
    switch group {
    case .today:
      let facts = telemetry.trafficDataInvalidationGeneration
      let now = Date()
      let cal = Calendar.current
      let startOfMonth =
        cal.date(from: cal.dateComponents([.year, .month], from: now))
        ?? now.addingTimeInterval(-30 * 86_400)
      async let directTotalsTask = PaxTrafficReadStore.shared.queryWindowTotals(
        from: date.day, to: now)
      async let monthTotalsTask = PaxTrafficReadStore.shared.queryWindowTotals(
        from: startOfMonth, to: now)
      var query = TrafficFilter()
      query.until = now
      query.window = "today"
      query.dimension = "route"
      do {
        let page: TrafficPage
        if let direct = await PaxTrafficReadStore.shared.queryTrafficPage(
          filter: query, history: telemetry.history)
        {
          page = direct
        } else {
          guard telemetry.trafficAvailable else { return }
          query.dimension = "network"
          page = try await telemetry.traffic(query, force: true)
        }
        let directTotals = await directTotalsTask
        let directMonth = await monthTotalsTask
        guard accepts(session, date: date), facts == telemetry.trafficDataInvalidationGeneration
        else { return }
        if let directTotals {
          live.directTodayTotals = directTotals
          if let directMonth {
            let todayProxied = directTotals.proxyUpload &+ directTotals.proxyDownload
            let todayDirect = directTotals.directUpload &+ directTotals.directDownload
            live.monthTotals = (
              now,
              directMonth.upload,
              directMonth.download,
              directMonth.proxyUpload &+ directMonth.proxyDownload,
              directMonth.directUpload &+ directMonth.directDownload,
              directMonth.blockedCount,
              directTotals.upload,
              directTotals.download,
              todayProxied,
              todayDirect,
              directTotals.blockedCount
            )
          }
        }
        todayPage = page
        live.trafficFailed = false
        live.trafficTrendPage = nil
        live.trafficTrendFailed = false
        // 小时窗口跨午夜时补取昨天；大数仍来自今日查询，不混入昨天的累计。
        let hour = Calendar.current.dateInterval(of: .hour, for: query.until ?? Date())?.start
        if let hour,
          hour.addingTimeInterval(-Double(DashboardTrafficProjection.hourCount - 1) * 3600)
            < date.day
        {
          if let cached = live.cachedYesterday,
            cached.date == date, cached.session == session, cached.facts == facts
          {
            var trend = page
            trend.trend = cached.trend + page.trend
            live.trafficTrendPage = trend
          } else {
            // yesterday 与 today 均按午夜对齐；day 的滚动起点可能让5分钟桶跨整点偏移。
            query.window = "yesterday"
            do {
              let yesterday = try await telemetry.traffic(query, force: true)
              guard accepts(session, date: date), facts == telemetry.trafficDataInvalidationGeneration
              else { return }
              live.cachedYesterday = (date, session, facts, yesterday.trend)
              var trend = page
              trend.trend = yesterday.trend + page.trend
              live.trafficTrendPage = trend
            } catch {
              guard accepts(session, date: date), facts == telemetry.trafficDataInvalidationGeneration
              else { return }
              live.trafficTrendFailed = true
            }
          }
        }
      } catch {
        guard accepts(session, date: date), facts == telemetry.trafficDataInvalidationGeneration
        else { return }
        live.trafficFailed = true
      }
      applyTraffic()
    case .analysis:
      await analysisStore.reloadLive(force: true, automatic: true)
      guard accepts(session, date: date) else { return }
    case .route: await reloadTrend()
    case .usage: return
    case .activity:
      let invalidation = telemetry.invalidationGeneration
      async let problems: Void = reloadActivityView(
        "problems", session: session, date: date, invalidation: invalidation)
      async let operations: Void = reloadActivityView(
        "operations", session: session, date: date, invalidation: invalidation)
      await problems
      await operations
    }
  }
  func accepts(_ session: UInt64, date: DashboardCalendarIdentity? = nil) -> Bool {
    !Task.isCancelled && canReadDashboard && session == telemetry?.sessionGeneration
      && (date == nil || date == DashboardCalendarIdentity())
  }
  func reloadTrend(refresh: Bool = true) async {
    guard canReadDashboard, let sources, let routes = liveRoutes, let connection = liveConnection
    else { return }
    let running = connection.status == .protected || connection.status == .degraded
    guard let route = overviewRoute(routes: routes, connection: connection, running: running) else {
      return
    }
    let session = telemetry?.sessionGeneration ?? 0
    let items = try? await sources.autoLatency(route.id)
    if let items {
      let key = DashboardLiveState.trendCacheKey(id: route.id, revision: route.configRevision)
      if live.routeTrendCache.count >= 48 {
        live.routeTrendCache.removeAll(keepingCapacity: true)
      }
      live.routeTrendCache[key] = items
    }
    let currentRunning = connection.status == .protected || connection.status == .degraded
    guard accepts(session),
      let current = overviewRoute(routes: routes, connection: connection, running: currentRunning),
      current.id == route.id, current.configRevision == route.configRevision
    else { return }
    if let items { live.trendHistory = items }
    live.trendRouteID = route.id
    live.trendConfigRevision = route.configRevision
    live.trendFailed = items == nil
    if refresh { applyRoute(routes: routes, connection: connection, running: currentRunning) }
    prewarmRouteTrendsIfNeeded()
  }

  /// 低优先级后台把目录中其它候选线路的历史样本预先装入内存字典，任意切线 0.01ms 同步命中。
  func prewarmRouteTrendsIfNeeded() {
    guard let sources, let routes = liveRoutes else { return }
    guard live.prewarmedCatalogRevision != routes.catalogRevision else { return }
    live.prewarmedCatalogRevision = routes.catalogRevision
    let candidates = routes.routes.filter { !$0.hidden }.prefix(32)
    let missing = candidates.filter {
      live.routeTrendCache[DashboardLiveState.trendCacheKey(id: $0.id, revision: $0.configRevision)]
        == nil
    }
    guard !missing.isEmpty else { return }
    let session = telemetry?.sessionGeneration ?? 0
    Task(priority: .utility) { @MainActor [weak self] in
      for candidate in missing {
        guard let self, self.accepts(session) else { return }
        let key = DashboardLiveState.trendCacheKey(
          id: candidate.id, revision: candidate.configRevision)
        guard self.live.routeTrendCache[key] == nil else { continue }
        if let items = try? await sources.autoLatency(candidate.id) {
          self.live.routeTrendCache[key] = items
        }
      }
    }
  }
  private func reloadActivityView(
    _ view: String, session: UInt64, date: DashboardCalendarIdentity, invalidation: UInt64
  ) async {
    guard let telemetry else { return }
    let now = Date()
    let startHistory = telemetry.history
    // Channel B: direct read-only SQLite WAL query from logs.db (< 1 ms, 0 RPC).
    if let directItems = await PaxLogsReadStore.shared.queryProductLogs(
      view: view, from: date.day, until: now, limit: 20)
    {
      guard accepts(session, date: date),
        !telemetry.logsInvalidated(since: startHistory, from: date.day)
      else { return }
      live.activityInvalidation = telemetry.invalidationGeneration
      live.activityHistory = telemetry.history
      if view == "problems" {
        live.problems = directItems
        live.problemsLoaded = true
        live.problemsFailed = false
      } else {
        live.operations = directItems
        live.operationsLoaded = true
        live.operationsFailed = false
      }
      applyActivity(problems: view == "problems", operations: view == "operations")
      return
    }
    guard telemetry.available, telemetry.logViewsAvailable else { return }
    var query = LogFilter()
    query.view = view
    query.from = date.day
    query.until = now
    query.limit = 20
    do {
      let page = try await telemetry.logs(query, force: true)
      guard accepts(session, date: date),
        !telemetry.logsInvalidated(since: startHistory, from: date.day)
      else {
        return
      }
      live.activityInvalidation = telemetry.invalidationGeneration
      live.activityHistory = telemetry.history
      if view == "problems" {
        live.problems = page.items
        live.problemsLoaded = true
        live.problemsFailed = false
      } else {
        live.operations = page.items
        live.operationsLoaded = true
        live.operationsFailed = false
      }
    } catch {
      guard accepts(session, date: date),
        !telemetry.logsInvalidated(since: startHistory, from: date.day)
      else {
        return
      }
      if view == "problems" { live.problemsFailed = true } else { live.operationsFailed = true }
    }
    applyActivity(problems: view == "problems", operations: view == "operations")
  }
  func presentAnalysis() {
    onPresentRegion?("analysis")
    let oldHeight = analysis.preferredHeight
    renderAnalysis()
    if oldHeight != analysis.preferredHeight { document.needsLayout = true }
    let wasHidden = noticeHost.isHidden
    let err = analysisStore.liveError
    let suppressStaleToken =
      telemetry?.dashboardDigest != nil
      && (err.contains("已过期") || err.contains("expired"))
    let visibleError = suppressStaleToken ? "" : err
    notice.stringValue = visibleError
    notice.isHidden = visibleError.isEmpty
    noticeHost.isHidden = notice.isHidden
    if wasHidden != noticeHost.isHidden { document.needsLayout = true }
  }
}
