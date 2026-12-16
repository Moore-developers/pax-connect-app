import AppKit
import PaxCore
import PaxUI

/// PaxRefresh 驱动的读取结果；刷新失败只让对应卡显示失败，不阻塞其它卡。
struct DashboardLiveState {
  var trendRouteID = ""
  var trendHistory: [RouteHistorySample] = []
  var trendConfigRevision: UInt64 = 0
  /// L1 按 `(routeID|configRevision)` 索引的内存热缓存：切回已访问线路 0.01ms 同步直出完整曲线。
  var routeTrendCache: [String: [RouteHistorySample]] = [:]
  var prewarmedCatalogRevision: UInt64 = 0
  static func trendCacheKey(id: String, revision: UInt64) -> String { "\(id)|\(revision)" }
  var problemsFailed = false
  var operationsFailed = false
  var problemsLoaded = false
  var operationsLoaded = false
  var trendFailed = false
  var usageBuckets: [AIUsageBucket] = []
  var usageState: AIUsageCollectionState?
  var usageUpdated: Date?
  var usageLoaded = false
  var usageFailed = false
  var usageGeneration: UInt64?
  var usageSession: UInt64?
  var selectedUsageFilter = PaxUsageFilter.all
  var problems: [ProductLog] = []
  var operations: [ProductLog] = []
  var activityInvalidation: UInt64?
  var activityHistory: HistoryState?
  var trafficFailed = false
  var trafficTrendPage: TrafficPage?
  var trafficTrendFailed = false
  var cachedYesterday:
    (date: DashboardCalendarIdentity, session: UInt64, facts: UInt64, trend: [TrafficPoint])?
  var cachedHourly:
    (
      asOf: Date, trendCount: Int, hourStart: Date, language: InterfaceLanguage,
      samples: [PaxChartSample]
    )?
  var totalRange: PaxTotalTrafficRange = .today
  var totalFilter: PaxTotalTrafficFilter = .all
  var uploadSpeedHistory: [Double] = Array(repeating: 0, count: 24)
  var downloadSpeedHistory: [Double] = Array(repeating: 0, count: 24)
  var currentUploadBps: Double = 0
  var currentDownloadBps: Double = 0
  var peakUploadBps: Double = 0
  var peakDownloadBps: Double = 0
  var initialAnalysisRequested = false
  var initialActivityRequested = false
  var lastDigestActiveConnections: UInt32?
  var lastFastAnalysisAt: Date?
  var lastPresentedActivity: PaxInsightModel?
  var monthTotals:
    (
      fetchedAt: Date, upload: UInt64, download: UInt64, proxied: UInt64, direct: UInt64,
      blocked: UInt64, baseTodayUp: UInt64, baseTodayDown: UInt64, baseTodayProxied: UInt64,
      baseTodayDirect: UInt64, baseTodayBlocked: UInt64
    )?
}

extension WorkbenchDashboardViewController {
  func installOverviewActions() {
    routeCard.onSwitch = { [weak self] in self?.onShowRoutes?() }
    routeCard.onShieldTap = { [weak self] in
      guard let self, let connection = self.liveConnection,
        let diagnostics = connection.trafficPathStore
      else { return }
      self.presentWorkbenchModal(TrafficPathController(store: diagnostics, connection: connection))
    }
    routeCard.onEnableProxy = { [weak self] in
      guard let self else { return }
      if let connection = self.liveConnection {
        ProxyTransitionPresenter.request(from: self, connection: connection, enabled: true)
      } else if let store = self.store, !store.isRunning {
        store.perform(.toggleProxy)
      }
    }
    routeCard.onOpenSettings = { [weak self] in self?.onShowSettings?() }
    totalTrafficCard.onRangeChange = { [weak self] range in
      guard let self else { return }
      self.live.totalRange = range
      if range == .month { self.loadMonthTotalsIfNeeded() }
      self.applyTraffic()
    }
    totalTrafficCard.onFilterSelect = { [weak self] filter in
      guard let self else { return }
      self.live.totalFilter = filter
      let dir: RoutingWorkbenchStore.Direction
      switch filter {
      case .proxy: dir = .proxy
      case .direct: dir = .direct
      case .all, .blocked: dir = .all
      }
      self.changeAnalysis(.direction(dir))
      self.applyTraffic()
    }
    changesCard.onSelect = { [weak self] _ in self?.onShowLogs?() }
    actionCard.onPrimary = { [weak self] in self?.performAction(primary: true) }
    actionCard.onSecondary = { [weak self] in self?.performAction(primary: false) }
  }

  func syncTotalFilterFromAnalysis(_ direction: RoutingWorkbenchStore.Direction) {
    let mapped: PaxTotalTrafficFilter
    switch direction {
    case .all: mapped = .all
    case .proxy: mapped = .proxy
    case .direct: mapped = .direct
    default: mapped = .all
    }
    if live.totalFilter != mapped {
      live.totalFilter = mapped
      applyTraffic()
    }
  }

  func startLiveSpeedTimer() {
    guard speedTimer == nil else { return }
    tickLiveSpeed()
    let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.tickLiveSpeed()
      }
    }
    timer.tolerance = 0.15
    RunLoop.main.add(timer, forMode: .common)
    speedTimer = timer
  }

  func stopLiveSpeedTimer() {
    speedTimer?.invalidate()
    speedTimer = nil
  }

  func tickLiveSpeed() {
    guard pageVisible, telemetry?.windowVisible != false else { return }
    let running =
      liveConnection.map { $0.status == .protected || $0.status == .degraded }
      ?? (store?.isRunning == true)
    let upBps: Double
    let downBps: Double
    if running {
      // 单一权威 1s 物理出口网卡单调字节差分（~8 μs，排除回环与 utun 双计，杜绝 5s 旧桶死直线与双源横跳）
      let net = speedSampler.sampleNetworkThroughput()
      let rawUp = max(0, net.txBytesPerSec)
      let rawDn = max(0, net.rxBytesPerSec)
      let smoothUp = live.currentUploadBps > 0 ? (rawUp * 0.75 + live.currentUploadBps * 0.25) : rawUp
      let smoothDn =
        live.currentDownloadBps > 0 ? (rawDn * 0.75 + live.currentDownloadBps * 0.25) : rawDn
      upBps = smoothUp < 50 ? 0 : smoothUp
      downBps = smoothDn < 50 ? 0 : smoothDn
      live.peakUploadBps = max(live.peakUploadBps, upBps)
      live.peakDownloadBps = max(live.peakDownloadBps, downBps)
    } else {
      speedSampler.resetFastNetworkBaseline()
      upBps = 0
      downBps = 0
      live.peakUploadBps = 0
      live.peakDownloadBps = 0
    }
    live.currentUploadBps = upBps
    live.currentDownloadBps = downBps
    live.uploadSpeedHistory.append(upBps)
    if live.uploadSpeedHistory.count > 24 { live.uploadSpeedHistory.removeFirst() }
    live.downloadSpeedHistory.append(downBps)
    if live.downloadSpeedHistory.count > 24 { live.downloadSpeedHistory.removeFirst() }
    applyTraffic()
  }

  func applyLiveSpeedCards() {
    let c = interfaceCopy.context
    let running =
      liveConnection.map { $0.status == .protected || $0.status == .degraded }
      ?? (store?.isRunning == true)
    uploadSpeedCard.apply(
      DashboardTrafficProjection.speedCard(
        title: c.text("dashboard.upload"), currentBps: live.currentUploadBps,
        peakBps: live.peakUploadBps, history: live.uploadSpeedHistory, active: running,
        context: c))
    downloadSpeedCard.apply(
      DashboardTrafficProjection.speedCard(
        title: c.text("dashboard.download"), currentBps: live.currentDownloadBps,
        peakBps: live.peakDownloadBps, history: live.downloadSpeedHistory, active: running,
        context: c))
  }

  func loadMonthTotalsIfNeeded(deferred: Bool = false) {
    guard let telemetry, telemetry.trafficAvailable else { return }
    if telemetry.dashboardDigest?.monthKnown == true { return }
    let now = Date()
    if let cached = live.monthTotals, now.timeIntervalSince(cached.fetchedAt) < 30 { return }
    if deferred && monthTask != nil { return }
    monthTask?.cancel()
    monthTask = Task { [weak self] in
      if deferred {
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
      }
      guard let self else { return }
      var q = TrafficFilter()
      q.dimension = "network"
      q.window = "month"
      q.until = now
      q.limit = 200
      guard let page = try? await telemetry.traffic(q, force: true) else { return }
      var proxied: UInt64 = 0
      var direct: UInt64 = 0
      var blocked: UInt64 = 0
      for item in page.items {
        if item.direction == "blocked" || item.objectID == "blocked" {
          blocked += max(item.blockedCount, item.failedCount)
        } else if item.direction == "direct" || item.objectID == "direct" {
          direct += item.upload + item.download
        } else if item.direction == "proxy"
          || (!item.objectID.isEmpty && item.objectID != "unattributed")
        {
          proxied += item.upload + item.download
        }
      }
      let snap = self.liveConnection?.todayTraffic
      self.live.monthTotals = (
        now, page.upload, page.download, proxied, direct, blocked,
        snap?.uploadBytes ?? 0, snap?.downloadBytes ?? 0,
        snap?.proxiedBytes ?? 0, snap?.directBytes ?? 0, snap?.blockedCount ?? 0
      )
      if self.live.totalRange == .month { self.applyTraffic() }
    }
  }

  func performAction(primary: Bool) {
    guard let action = currentAction else { return }
    switch action {
    case .addRoute:
      if store != nil { showSubscription() } else { onShowRoutes?() }
    case .channelFailed:
      guard let connection = liveConnection else { return }
      if primary {
        if let diagnostics = connection.trafficPathStore {
          presentWorkbenchModal(TrafficPathController(store: diagnostics, connection: connection))
        } else {
          onShowRoutes?()
        }
      } else {
        Task { await connection.recheckCurrentPath() }
      }
    case .authorize:
      if let connection = liveConnection {
        ProxyTransitionPresenter.request(from: self, connection: connection, enabled: true)
      }
    }
  }

  func applyAction(_ requested: DashboardInsightProjection.Action?) {
    let action = onboardingActive && requested == .addRoute ? nil : requested
    guard currentAction != action else { return }
    onPresentRegion?("action")
    currentAction = action
    let wasVisible = document.showsAction
    document.showsAction = action != nil
    if wasVisible != document.showsAction { document.needsLayout = true }
    if let action {
      actionCard.apply(
        DashboardInsightProjection.actionModel(action, context: interfaceCopy.context))
    }
  }

  /// 当前线路：代理运行中取实际线路，否则取选定线路。
  func overviewRoute(routes: RoutesStore, connection: ConnectionStore, running: Bool)
    -> NodeProfile?
  {
    let id = running ? connection.currentRoute?.id : routes.selectedRouteID
    return routes.routes.first { $0.id == id && !$0.hidden }
  }

  func applyRoute(routes: RoutesStore, connection: ConnectionStore, running: Bool) {
    onPresentRegion?("route")
    let route = overviewRoute(routes: routes, connection: connection, running: running)
    if connection.connection != .connected, route == nil, let cached = warmSnapshot?.route {
      routeCard.apply(cached)
      return
    }
    let isEN = interfaceCopy.context.language == .english
    let badge =
      connection.connection != .connected
      ? interfaceCopy.text("dashboard.last_route")
      : running
        ? (route == nil
          ? interfaceCopy.text("dashboard.current_route")
          : (isEN ? "Connected · Live" : "已连接 · 实时监控"))
        : (isEN ? "Disconnected · Selected" : "未连接 · 上次选定")
    // 切换线路后旧线路的趋势立即撤下：历史只在 id 与配置版本都匹配时使用。
    let history =
      route.map {
        $0.id == live.trendRouteID && $0.configRevision == live.trendConfigRevision
          ? live.trendHistory : []
      } ?? []
    let exitInfo = route.flatMap { savedExit($0) }
    let liveConnCount: UInt64
    let liveConnKnown: Bool
    if let digest = telemetry?.dashboardDigest, digest.todayKnown, running {
      liveConnCount = max(connection.todayTraffic.activeConnections, UInt64(digest.activeConnections))
      liveConnKnown = true
    } else {
      liveConnCount = connection.todayTraffic.activeConnections
      liveConnKnown = connection.todayTraffic.activeConnectionsKnown
    }
    var routeModel = DashboardRouteProjection.card(
      route: route, badge: badge,
      exitIP: exitInfo?.ip,
      exitRegion: exitInfo?.region,
      exitRegionTooltip: exitInfo?.fullRegion, running: running, history: history,
      activeConnections: liveConnCount,
      activeConnectionsKnown: liveConnKnown,
      degradedCodes: Set(
        connection.degradedReasons.map(\.code) + [connection.degradedReason?.code].compactMap { $0 }
      ),
      pathCheckFailed: connection.currentPathCheck.state == "failed",
      context: interfaceCopy.context)
    if live.trendFailed, route != nil, routeModel.series.points.isEmpty {
      routeModel.trendEmpty = interfaceCopy.text("dashboard.latency_trend_failed")
    } else if live.trendFailed {
      routeModel.note += interfaceCopy.text("dashboard.trend_update_failed")
    }
    routeCard.apply(routeModel)
    if connection.connection == .connected, route != nil {
      warmSnapshot?.route = nil
      DashboardWarmCache.shared.recordRoute(routeModel, context: interfaceCopy.context)
    }
  }

  func applyActivity(problems: Bool = true, operations: Bool = true) {
    guard let connection = liveConnection else { return }
    let fresh =
      telemetry == nil
      || (live.activityHistory.map { !telemetry!.logsInvalidated(since: $0, from: calendarIdentity.day) }
        ?? (live.activityInvalidation == telemetry?.invalidationGeneration))
    let logsUnavailable =
      telemetry.map { $0.connected && !($0.available && $0.logViewsAvailable) } ?? false
    let activityReady = telemetry == nil || (fresh && live.activityInvalidation != nil)
    if problems { onPresentRegion?("problems") }
    if operations { onPresentRegion?("operations") }
    let issues = DashboardInsightProjection.attention(
      feedback: connection.feedback(context: interfaceCopy.context),
      problems: fresh ? live.problems : [], context: interfaceCopy.context)
    let events = DashboardInsightProjection.changes(
      operations: fresh ? live.operations : [], context: interfaceCopy.context)
    let failed = live.problemsFailed || live.operationsFailed || logsUnavailable
    if !live.operationsLoaded, !failed {
      if let cached = warmSnapshot?.activity {
        if live.lastPresentedActivity != cached {
          live.lastPresentedActivity = cached
          changesCard.apply(cached)
        }
        return
      }
      if live.lastPresentedActivity != nil { return }
      let silent = PaxInsightModel(items: [], emptyTitle: "", updateFailed: false)
      live.lastPresentedActivity = silent
      changesCard.apply(silent)
      return
    }
    let model = PaxInsightModel(
      items: issues.prefix(1) + events + issues.dropFirst(),
      emptyTitle: failed
        ? interfaceCopy.text("dashboard.operations_unavailable")
        : (activityReady && live.operationsLoaded
          ? interfaceCopy.text("dashboard.no_operations") : ""),
      updateFailed: failed)
    if live.lastPresentedActivity != model {
      live.lastPresentedActivity = model
      changesCard.apply(model)
    }
    if activityReady && live.operationsLoaded && !failed {
      warmSnapshot?.activity = nil
      DashboardWarmCache.shared.recordActivity(model, context: interfaceCopy.context)
    }
  }

  func applyLiveAction() {
    guard let connection = liveConnection, let routes = liveRoutes else { return }
    let channelFailed =
      connection.currentPathSupported && connection.proxyEnabled
      && connection.currentPathCheck.state == "failed"
    applyAction(
      DashboardInsightProjection.action(
        hasRoutes: routes.routes.contains { !$0.hidden }, channelFailed: channelFailed,
        needsAuthorization: connection.needsServiceAuthorization
          && !connection.authorizationSheetPresented))
  }

  /// 推送提供占比 / 时间，以及查询缺统计时的兜底；仍保留首次今日成功读取门槛。
  var todaySnapshot: TrafficSnapshot? {
    guard todayLoaded, todayValid, liveConnection?.connection == .connected,
      let snapshot = liveConnection?.todayTraffic,
      snapshot.asOf.map({ Calendar.current.isDateInToday($0) }) != false
    else { return nil }
    return snapshot
  }

  func applyTraffic() {
    onPresentRegion?("today")
    if live.monthTotals == nil { loadMonthTotalsIfNeeded(deferred: live.totalRange == .today) }
    let running =
      liveConnection.map { $0.status == .protected || $0.status == .degraded }
      ?? (store?.isRunning == true)
    let page = todayLoaded && todayValid ? todayPage : nil
    let snap = effectiveTodaySnapshot()
    let monthTuple = live.monthTotals.map { m -> (UInt64, UInt64, UInt64, UInt64, UInt64) in
      let dUp = (snap?.uploadBytes ?? 0) > m.baseTodayUp ? (snap?.uploadBytes ?? 0) - m.baseTodayUp : 0
      let dDn =
        (snap?.downloadBytes ?? 0) > m.baseTodayDown ? (snap?.downloadBytes ?? 0) - m.baseTodayDown : 0
      let dPr =
        (snap?.proxiedBytes ?? 0) > m.baseTodayProxied ? (snap?.proxiedBytes ?? 0) - m.baseTodayProxied : 0
      let dDi =
        (snap?.directBytes ?? 0) > m.baseTodayDirect ? (snap?.directBytes ?? 0) - m.baseTodayDirect : 0
      let dBl =
        (snap?.blockedCount ?? 0) > m.baseTodayBlocked ? (snap?.blockedCount ?? 0) - m.baseTodayBlocked : 0
      return (m.upload + dUp, m.download + dDn, m.proxied + dPr, m.direct + dDi, m.blocked + dBl)
    }
    let model = DashboardTrafficProjection.totalCard(
      snapshot: snap, todayPage: page, monthTotals: monthTuple,
      range: live.totalRange, activeFilter: live.totalFilter, proxyRunning: running,
      context: interfaceCopy.context)
    totalTrafficCard.apply(model)
    applyLiveSpeedCards()
  }

  func syncOverviewValidity() {
    guard let telemetry else { return }
    if let generation = live.usageGeneration,
      generation != (telemetry.aiUsage?.generation ?? 0)
        || (telemetry.connected && live.usageSession != telemetry.sessionGeneration)
    {
      live.usageBuckets = []
      live.usageState = telemetry.aiUsage
      live.usageUpdated = nil
      live.usageLoaded = false
      live.usageFailed = false
      live.usageGeneration = nil
    }
    if let prev = live.activityHistory,
      telemetry.logsInvalidated(since: prev, from: calendarIdentity.day)
    {
      live.problems = []
      live.operations = []
      live.activityInvalidation = nil
      live.activityHistory = nil
      live.problemsLoaded = false
      live.operationsLoaded = false
      live.problemsFailed = false
      live.operationsFailed = false
    } else if live.activityHistory == nil, let generation = live.activityInvalidation,
      generation != telemetry.invalidationGeneration
    {
      live.problems = []
      live.operations = []
      live.activityInvalidation = nil
      live.problemsLoaded = false
      live.operationsLoaded = false
      live.problemsFailed = false
      live.operationsFailed = false
    }
  }

  func applyUsage() {}

  /// 已保存的出口测量（与当前配置版本一致才用）；随 Snapshot 推送的线路目录实时取值。
  private func savedExit(_ route: NodeProfile) -> (ip: String?, region: String?, fullRegion: String?)? {
    guard
      let node = liveRoutes?.routes.first(where: {
        $0.id == route.id && $0.configRevision == route.configRevision
      })
    else { return nil }
    return DashboardRouteProjection.savedExit(node, context: interfaceCopy.context)
  }

}
