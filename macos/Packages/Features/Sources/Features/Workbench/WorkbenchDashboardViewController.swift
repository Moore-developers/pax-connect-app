import AppKit
import Observation
import PaxCore
import PaxUI

/// 网络概览 v2。组件只收值与回调；真实数据按依赖区域更新，演示数据走 `refresh`。
@MainActor
public final class WorkbenchDashboardViewController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  let regionObserver = PaxVisibleRegionObserver()
  var detailTask: Task<Void, Never>?
  var pageVisible = false
  var refreshOnNextEntry = true
  private var analysisRowsTrimmedOffscreen = false
  let noticeHost = NSStackView()
  var telemetry: TelemetryStore?
  private var todayGeneration: UInt64 = 0
  private var todayEvidenceGeneration: UInt64 = 0
  private var todaySession: UInt64 = 0
  var todayValid: Bool {
    guard let telemetry else { return true }
    return todayGeneration == telemetry.trafficDataInvalidationGeneration
      && (!telemetry.connected || todaySession == telemetry.sessionGeneration)
      && (savedTodayPage.asOf.timeIntervalSince1970 == 0
        || Calendar.current.isDateInToday(savedTodayPage.asOf))
  }
  private var savedTodayPage = TrafficPage()
  var todayPage: TrafficPage {
    get {
      guard todayValid else { return TrafficPage() }
      guard let telemetry, telemetry.trafficInvalidationGeneration != todayEvidenceGeneration else {
        return savedTodayPage
      }
      if savedTodayPage.from.timeIntervalSince1970 > 0,
        !telemetry.logsInvalidated(since: savedTodayPage.history, from: savedTodayPage.from)
      {
        return savedTodayPage
      }
      return savedTodayPage.withoutLogEvidence
    }
    set {
      savedTodayPage = newValue
      todayGeneration = telemetry?.trafficDataInvalidationGeneration ?? 0
      todayEvidenceGeneration = telemetry?.trafficInvalidationGeneration ?? 0
      todaySession = telemetry?.sessionGeneration ?? 0
      todayLoaded = true
    }
  }
  var todayLoaded = false
  var onLog: ((String) -> Void)?
  var onShowLogs: (() -> Void)?
  var onShowAIUsage: (() -> Void)?
  var onShowRoutes: (() -> Void)?
  var onShowSettings: (() -> Void)?
  private let objectIcons: WorkbenchObjectIcons
  /// 「流量分析」与流量页共用同一列表定义和行模型，窗口固定为今日。
  let analysisList: RoutingTrafficList
  var analysisStore: RoutingWorkbenchStore { analysisList.store }
  let store: WorkbenchDemoStore?
  let liveRoutes: RoutesStore?
  let liveConnection: ConnectionStore?
  let sources: DashboardSources?
  let document = WorkbenchGrid()
  let tooltip: PaxChartTooltipCoordinator
  let routeCard: PaxCurrentRouteCard
  let uploadSpeedCard = PaxLiveSpeedCard(direction: .upload, identifier: "dashboard-upload-speed")
  let downloadSpeedCard = PaxLiveSpeedCard(
    direction: .download, identifier: "dashboard-download-speed")
  let totalTrafficCard = PaxTotalTrafficCard()
  let analysis: PaxTrafficAnalysisCard
  var speedTimer: Timer?
  var monthTask: Task<Void, Never>?
  let speedSampler = SystemPerformanceSampler()
  let changesCard = PaxActivityStrip(title: "最近变化", identifier: "dashboard-changes")
  let actionCard = PaxActionCard()
  /// 刷新策略的唯一入口（ticket 107）；nil 时只在进页读取一次（演示 / 无 daemon）。
  let pageRefresh: PaxRefresh?
  var telemetryGate = ""
  var calendarIdentity = DashboardCalendarIdentity()
  var calendarObservers: [NSObjectProtocol] = []
  var workspaceObserver: NSObjectProtocol?
  var fallbackTasks: [DashboardReadGroup: Task<Void, Never>] = [:]
  // Internal observer used by behavior tests; no production logging or counters.
  var onPresentRegion: ((String) -> Void)?
  var live = DashboardLiveState()
  var warmSnapshot: DashboardWarmSnapshot?
  public var hasWarmData: Bool { warmSnapshot != nil || telemetry?.dashboardDigest != nil }
  public func flushWarmCache() { DashboardWarmCache.shared.flushSync() }
  var onboardingActive = false
  var currentAction: DashboardInsightProjection.Action?
  let notice = PaxRouteText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  let mode = PaxTabs(["代理", "直连"], style: .mode)

  public init(
    store: WorkbenchDemoStore, tooltip: PaxChartTooltipCoordinator = PaxChartTooltipCoordinator(),
    objectIcons: WorkbenchObjectIcons = WorkbenchObjectIcons()
  ) {
    self.store = store
    liveRoutes = nil
    liveConnection = nil
    sources = nil
    pageRefresh = nil
    self.tooltip = tooltip
    self.objectIcons = objectIcons
    routeCard = PaxCurrentRouteCard(tooltip: tooltip)
    analysisList = RoutingTrafficList(
      store: RoutingWorkbenchStore(session: store, initialPeriod: .day), icons: objectIcons,
      tooltip: tooltip, style: .dashboard)
    analysis = Self.makeAnalysisCard()
    super.init(nibName: nil, bundle: nil)
  }
  public init(
    routes: RoutesStore, connection: ConnectionStore, telemetry: TelemetryStore? = nil,
    sources: DashboardSources? = nil, refresh: PaxRefresh? = nil,
    tooltip: PaxChartTooltipCoordinator = PaxChartTooltipCoordinator(),
    objectIcons: WorkbenchObjectIcons = WorkbenchObjectIcons()
  ) {
    store = nil
    self.telemetry = telemetry
    liveRoutes = routes
    liveConnection = connection
    self.sources = sources
    pageRefresh = refresh
    self.tooltip = tooltip
    self.objectIcons = objectIcons
    routeCard = PaxCurrentRouteCard(tooltip: tooltip)
    analysisList = RoutingTrafficList(
      store: telemetry.map { RoutingWorkbenchStore(telemetry: $0) }
        ?? RoutingWorkbenchStore(
          session: store, backendAvailable: false, initialPeriod: .day),
      icons: objectIcons, tooltip: tooltip, style: .dashboard)
    analysis = Self.makeAnalysisCard()
    super.init(nibName: nil, bundle: nil)
    if let telemetry { analysisList.store.bind(telemetry, connection) }
    analysisList.store.livePageLimit = PaxTheme.Dashboard.maximumRows
    analysisList.store.autoScheduleLive = false
    analysisList.collecting = { [weak connection] in connection?.proxyEnabled == true }
    if let snapshot = DashboardWarmCache.shared.loadIfToday(context: interfaceCopy.context) {
      warmSnapshot = snapshot
      if let route = snapshot.route { routeCard.apply(route) }
      if let activity = snapshot.activity {
        live.lastPresentedActivity = activity
        changesCard.apply(activity)
      }
    }
    // Synchronous first-frame hydration from local traffic.db (1–3 ms, 0 RPC, 0 cold-start flash).
    let now = Date()
    let cal = Calendar.current
    let startOfToday = cal.startOfDay(for: now)
    let startOfMonth = cal.date(from: cal.dateComponents([.year, .month], from: now))
      ?? now.addingTimeInterval(-30 * 86_400)
    let todayTotals = PaxTrafficReadStore.shared.queryWindowTotalsSync(
      from: startOfToday, to: now)
    if let todayTotals {
      live.directTodayTotals = todayTotals
      var page = TrafficPage()
      page.window = "today"
      page.from = startOfToday
      page.asOf = now
      page.upload = todayTotals.upload
      page.download = todayTotals.download
      page.connections = todayTotals.connections
      todayPage = page
    }
    let todayUp = todayTotals?.upload ?? 0
    let todayDown = todayTotals?.download ?? 0
    let todayProxied = (todayTotals?.proxyUpload ?? 0) &+ (todayTotals?.proxyDownload ?? 0)
    let todayDirect = (todayTotals?.directUpload ?? 0) &+ (todayTotals?.directDownload ?? 0)
    if let monthTotals = PaxTrafficReadStore.shared.queryWindowTotalsSync(
      from: startOfMonth, to: now)
    {
      live.monthTotals = (
        fetchedAt: now,
        upload: monthTotals.upload,
        download: monthTotals.download,
        proxied: monthTotals.proxyUpload &+ monthTotals.proxyDownload,
        direct: monthTotals.directUpload &+ monthTotals.directDownload,
        blocked: 0,
        baseTodayUp: todayUp,
        baseTodayDown: todayDown,
        baseTodayProxied: todayProxied,
        baseTodayDirect: todayDirect,
        baseTodayBlocked: 0
      )
    }
  }
  isolated deinit {
    speedTimer?.invalidate()
    monthTask?.cancel()
    for observer in calendarObservers { NotificationCenter.default.removeObserver(observer) }
    if let workspaceObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
    }
    for task in fallbackTasks.values { task.cancel() }
  }

  /// Explicitly stops timers, observers, and callbacks when the main window is torn down.
  public func teardownForWindowClose() {
    stopLiveSpeedTimer()
    monthTask?.cancel()
    monthTask = nil
    for observer in calendarObservers { NotificationCenter.default.removeObserver(observer) }
    calendarObservers.removeAll()
    if let workspaceObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
      self.workspaceObserver = nil
    }
    for task in fallbackTasks.values { task.cancel() }
    fallbackTasks.removeAll()
    onShowRoutes = nil
    onShowAIUsage = nil
    onShowSettings = nil
    onShowLogs = nil
    onLog = nil
  }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  public override func loadView() {
    let root = WorkbenchSurface()
    let scroll = WorkbenchScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    document.autoresizingMask = [.width]
    document.frame = NSRect(origin: .zero, size: PaxTheme.Layout.defaultWindow)
    scroll.documentView = document
    scroll.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
    ])
    view = root
    document.header = makeHeader()
    noticeHost.addArrangedSubview(notice)
    noticeHost.spacing = PaxTheme.Spacing.tight
    noticeHost.isHidden = telemetry == nil
    document.notice = noticeHost
    notice.isHidden = liveConnection == nil
    document.action = actionCard
    document.route = routeCard
    document.uploadSpeed = uploadSpeedCard
    document.downloadSpeed = downloadSpeedCard
    document.totalTraffic = totalTrafficCard
    document.analysis = analysis
    document.changes = changesCard
    document.install()
    mode.onSelect = { [weak self] index in
      guard let self else { return }
      if let connection = self.liveConnection {
        self.mode.selectedIndex = connection.proxyEnabled ? 0 : 1
        ProxyTransitionPresenter.request(
          from: self, connection: connection, enabled: index == 0)
        return
      }
      guard let store = self.store else { return }
      if (index == 0) != (store.isRunning || store.scenario == .starting) {
        store.perform(.toggleProxy)
      }
    }
    mode.setAccessibilityIdentifier("workbench-power")
    installAnalysis()
    installOverviewActions()
    bindRefresh()
    applyDashboardLanguage()
    if store == nil {
      observeLiveRegions()
      installCalendarNotifications()
    } else {
      observe()
    }
  }
  private func makeHeader() -> NSView {
    let header = PaxPageHeader(
      title: "",
      accessory: ProxyStatusAccessory(mode: mode, connection: liveConnection, presenter: self))
    interfaceCopy.bind(header, key: "navigation.overview") { $0.apply(title: $1) }
    interfaceCopy.onChange = { [weak self] in self?.applyDashboardLanguage() }
    return header
  }
  private func observe() {
    withObservationTracking {
      syncTelemetry()
      refresh()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observe() }
    }
  }
  private func refresh() {
    if telemetry == nil { tooltip.close() }
    guard let store else { return }
    mode.selectedIndex = store.isRunning || store.scenario == .starting ? 0 : 1
    mode.isEnabled = store.canOperate
    applyDemoOverview(store)
    renderAnalysis()
    document.needsLayout = true
  }
  func modeForConnection() {
    guard let connection = liveConnection else { return }
    let running = connection.status == .protected || connection.status == .degraded
    mode.selectedIndex = running || connection.status == .starting ? 0 : 1
    mode.isEnabled = connection.canToggleProxy
    mode.toolTip = connection.proxyMessage(context: interfaceCopy.context)
  }
  public override func viewWillDisappear() {
    // Keep last-known-good dashboard data warm while releasing heavy offscreen table cell trees.
    stopLiveSpeedTimer()
    monthTask?.cancel()
    for task in fallbackTasks.values { task.cancel() }
    fallbackTasks.removeAll()
    analysisStore.stopLive()
    pageVisible = false
    regionObserver.setVisible(false)
    pageRefresh?.pageDidDisappear(.dashboard)
    detailTask?.cancel()
    super.viewWillDisappear()
    tooltip.close()
    analysisList.closePopovers()
    if store == nil {
      analysisList.releaseOffscreenRows()
      analysisRowsTrimmedOffscreen = true
    }
  }
  public override func viewWillAppear() {
    super.viewWillAppear()
    pageVisible = true
    regionObserver.setVisible(telemetry?.windowVisible != false)
    reconcileCalendar()
    if analysisRowsTrimmedOffscreen {
      analysisRowsTrimmedOffscreen = false
      renderAnalysis()
    }
    pageRefresh?.pageDidAppear(.dashboard, refreshOnEntry: refreshOnNextEntry)
    refreshOnNextEntry = false
    syncTelemetry()
    startLiveSpeedTimer()
  }
  /// 筛选变化后立即重读，不等下一个推送。
  func restartTelemetry() {
    guard pageVisible else { return }
    requestRead(.analysis, restart: true)
  }
  func showSubscription() {
    guard store != nil else { return }
    let sheet = WorkbenchSheet(
      title: self.interfaceCopy.text("interface_detail.fa9d1a2012"),
      explanation: self.interfaceCopy.text("interface_detail.f46d59707d"))
    sheet.addAction(self.interfaceCopy.text("dashboard_value.add_route_action")) {
      [weak self, weak sheet] in
      self?.store?.perform(.addSampleRoute)
      sheet?.dismissSheet()
    }
    presentAsSheet(sheet)
  }
}
