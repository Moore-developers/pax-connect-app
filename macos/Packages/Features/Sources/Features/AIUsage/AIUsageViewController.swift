import AppKit
import Observation
import PaxCore
import PaxUI

@MainActor
final class AIUsageViewController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  let store: AIUsageStore
  let actions = AIUsageActions()
  let content = NSStackView()
  var sessionContent: AISessionLiveLimitsView?
  private weak var demoSessionContent: AISessionAdvisorView?
  var logContent: AIUsageLogView?
  var refreshMeasuresOnly = false
  var contentRefreshers: [() -> Void] = []
  private var renderedPage: AIUsageStore.Page?
  var clientAnalysisContent: NSStackView?
  var trendAnalysisContent: NSStackView?
  var trendModelPicker: PaxRoutePicker?
  var trendModelWidth: NSLayoutConstraint?
  var trendMetaLabel: NSTextField?
  private let scroll = NSScrollView()
  private var sessionViewportHeight: NSLayoutConstraint?
  private let tabs = PaxTabBar(style: .detail)
  private let mode = PaxTabs(["代理", "直连"], style: .mode)
  private let session: WorkbenchDemoStore?
  private let connection: ConnectionStore?
  private let periods = PaxTabs(AIUsageViewController.selectablePeriods.map(\.rawValue))
  private let overviewMeasure = PaxTabs(["费用", "Token"])
  private lazy var dateButton = PaxCompactButton("", target: self, action: #selector(openDates))
  private var filterGroup: NSView?
  var selectedProfileClient: AIClient = AIClient.allCases.first { !$0.isUsageOnly } ?? .antigravity
  var profileDrawerOverlay: NSView?
  var profileDrawerController: AIProfileDrawerController?
  var profileToastView: NSView?
  var profileToastTask: Task<Void, Never>?
  var switchingProfileID: String?
  /// Shared by the overview and logs pages.
  static let selectablePeriods: [AIUsagePeriod] = [.today, .sevenDays, .month, .year]
  let tooltip: PaxChartTooltipCoordinator
  private var bindingPopoverOpen = false
  private var wasConnected = false
  private var configurationTask: Task<Void, Never>?
  private var foregroundObserver: NSObjectProtocol?
  private let pageRefresh: PaxRefresh?
  private var pageVisible = false
  private var shownPage: AIUsageStore.Page?
  private var needsRenderOnAppear = false
  private var renderedLabelLanguage: InterfaceLanguage?
  private var renderedTabsPage: AIUsageStore.Page?
  private var retainedPopover: NSPopover?
  private let overviewPopover = PaxPopover()
  init(
    store: AIUsageStore, tooltip: PaxChartTooltipCoordinator, session: WorkbenchDemoStore? = nil,
    connection: ConnectionStore? = nil, refresh: PaxRefresh? = nil
  ) {
    self.session = session
    self.connection = connection
    self.store = store
    self.tooltip = tooltip
    pageRefresh = refresh
    super.init(nibName: nil, bundle: nil)
    refresh?.bind(.aiOverview) { [weak self] in self?.store.data?.fetch(.overview) }
    refresh?.bind(.aiSessions) { [weak self] in self?.store.data?.sessions?.refresh() }
    refresh?.bind(.aiLogs) { [weak self] in self?.store.data?.fetch(.logs) }
    refresh?.bind(.aiProfiles) { [weak self] in self?.store.data?.fetch(.profiles) }
  }
  /// 概览、日志、Profile 各自是一个刷新页面：只读当前子页需要的数据，离开即停。
  private func syncRefreshPage() {
    let target = pageVisible ? store.page : nil
    guard target != shownPage else { return }
    if let old = shownPage { pageRefresh?.pageDidDisappear(Self.refreshPage(old)) }
    shownPage = target
    store.setUsagePart(target.flatMap(Self.part), fetchNow: pageRefresh == nil)
    store.data?.sessions?.setActive(target == .sessions, fetchNow: pageRefresh == nil)
    if let target { pageRefresh?.pageDidAppear(Self.refreshPage(target)) }
  }
  private static func refreshPage(_ page: AIUsageStore.Page) -> RefreshPage {
    switch page {
    case .sessions: .aiSessions
    case .overview: .aiOverview
    case .logs: .aiLogs
    case .profiles: .aiProfiles
    }
  }
  private static func part(_ page: AIUsageStore.Page) -> AIUsageDataStore.Part? {
    switch page {
    case .sessions: nil
    case .overview: .overview
    case .logs: .logs
    case .profiles: .profiles
    }
  }
  override func viewWillAppear() {
    super.viewWillAppear()
    pageVisible = true
    syncRefreshPage()
  }
  override func viewWillDisappear() {
    super.viewWillDisappear()
    pageVisible = false
    syncRefreshPage()
  }
  private func applyLanguage() {
    tabs.applyMore(
      title: interfaceCopy.text("common.more"),
      accessibilityLabel: interfaceCopy.text("common.more"))
    mode.apply(labels: [interfaceCopy.text("common.proxy"), interfaceCopy.text("common.direct")])
    periods.apply(
      labels: Self.selectablePeriods.map { $0.label(context: interfaceCopy.context) })
    overviewMeasure.apply(labels: [interfaceCopy.text("ai_usage.cost"), "Token"])
    logContent?.invalidateLanguage()
    sessionContent?.invalidateLanguage()
    demoSessionContent?.invalidateLanguage()
    render()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func loadView() {
    view = WorkbenchSurface()
    view.setAccessibilityIdentifier("ai-usage-page")
    let header = PaxPageHeader(
      title: self.interfaceCopy.text("navigation.usage"),
      accessory: ProxyStatusAccessory(mode: mode, connection: connection, presenter: self))
    interfaceCopy.bind(header, key: "navigation.usage") { $0.apply(title: $1) }
    interfaceCopy.onChange = { [weak self] in self?.applyLanguage() }
    mode.onSelect = { [weak self] index in
      guard let self else { return }
      if let connection = self.connection {
        self.mode.selectedIndex = connection.proxyEnabled ? 0 : 1
        ProxyTransitionPresenter.request(from: self, connection: connection, enabled: index == 0)
      } else if let session = self.session, (index == 0) != session.isRunning {
        session.perform(.toggleProxy)
      }
    }
    let filterGroup = PaxMaterialFilterGroup(views: [periods, dateButton])
    self.filterGroup = filterGroup
    overviewMeasure.selectedIndex = store.measureCost ? 0 : 1
    overviewMeasure.onSelect = { [weak self] index in
      guard let self else { return }
      let cost = index == 0
      guard self.store.measureCost != cost else { return }
      self.refreshMeasuresOnly = true
      self.store.perform(.measureCost(cost))
    }
    let trailingControls = AIUsageLayout.stack([overviewMeasure, filterGroup], vertical: false)
    let navigation = AIUsageLayout.stack([tabs, trailingControls], vertical: false)
    periods.onSelect = { [weak self] index in
      self?.store.perform(.period(Self.selectablePeriods[index]))
    }
    dateButton.image = PaxRouteIcon.image("calendar")
    dateButton.trailingImage = PaxIcon.image("chevron.down", size: PaxTheme.DateRange.chevronSize)
    dateButton.setAccessibilityLabel(self.interfaceCopy.text("action.usage.select_dates_ax"))
    dateButton.heightAnchor.constraint(equalToConstant: PaxTheme.Dashboard.tabHeight).isActive =
      true
    tabs.onSelect = { [weak self] id in
      guard let page = AIUsageStore.Page(rawValue: id) else { return }
      self?.store.perform(.page(page))
    }
    content.orientation = .vertical
    content.alignment = .leading
    content.spacing = PaxTheme.Spacing.roomy
    let document = WorkbenchDocument()
    scroll.documentView = document
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.automaticallyAdjustsContentInsets = false
    document.addSubview(content)
    for item in [header, navigation, scroll] {
      view.addSubview(item)
      item.translatesAutoresizingMaskIntoConstraints = false
    }
    document.translatesAutoresizingMaskIntoConstraints = false
    content.translatesAutoresizingMaskIntoConstraints = false
    let inset = PaxTheme.Spacing.page
    NSLayoutConstraint.activate([
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
      header.topAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.topAnchor, constant: PaxTheme.Spacing.pageTop),
      header.heightAnchor.constraint(equalToConstant: PaxTheme.Dashboard.pageHeader),
      navigation.leadingAnchor.constraint(equalTo: header.leadingAnchor),
      navigation.trailingAnchor.constraint(equalTo: header.trailingAnchor),
      navigation.topAnchor.constraint(
        equalTo: header.bottomAnchor, constant: PaxTheme.Spacing.medium),
      scroll.topAnchor.constraint(
        equalTo: navigation.bottomAnchor, constant: PaxTheme.Spacing.medium),
      scroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: header.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      content.leadingAnchor.constraint(equalTo: document.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
      content.topAnchor.constraint(equalTo: document.topAnchor),
      content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -inset),
    ])
    sessionViewportHeight = document.heightAnchor.constraint(
      greaterThanOrEqualTo: scroll.contentView.heightAnchor)
    observe()
  }
  override func viewDidAppear() {
    super.viewDidAppear()
    if needsRenderOnAppear {
      needsRenderOnAppear = false
      render()
    }
    refreshConfiguration()
    if foregroundObserver == nil {
      foregroundObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in Task { @MainActor in self?.refreshConfiguration() } }
    }
  }
  override func viewDidDisappear() {
    super.viewDidDisappear()
    configurationTask?.cancel()
    store.configuration.cancelRefresh()
    if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
    foregroundObserver = nil
  }
  func refreshConfiguration() {
    configurationTask?.cancel()
    store.configuration.cancelRefresh()
    configurationTask = Task { [weak self] in
      guard let self else { return }
      await store.configuration.refresh()
      await store.configuration.refreshMissingModels()
    }
  }
  private func observe() {
    syncRefreshPage()
    store.syncUsage()
    withObservationTracking {
      // Partial chart refreshes must retain observation of the rest of the page state.
      _ = (
        store.bindings, store.profiles, store.minimumCost, store.maximumCost,
        store.page, store.period,
        store.start, store.end, store.measureCost, store.trendFilter, store.profileMeasureCost,
        store.logClient,
        store.logProfileID, store.logModelID, store.logResult, store.configuration.loading,
        store.configuration.error, store.configuration.available,
        store.configuration.historySupported
      )
      _ = (
        store.data?.buckets, store.data?.lifetime, store.data?.logs, store.data?.state,
        store.data?.costRangeSupported, store.data?.antigravityModelsSupported,
        store.data?.error, store.data?.loading, store.data?.lastUsed,
        store.data?.bucketsLoaded, store.data?.lifetimeLoaded,
        store.data?.sessions?.current, store.data?.sessions?.detail,
        store.data?.sessions?.fullRetained, store.data?.sessions?.selected,
        store.data?.sessions?.error, store.data?.sessions?.loading,
        store.data?.sessions?.limitsSupported
      )
      _ = connection?.connection
      mode.selectedIndex = (connection?.proxyEnabled ?? session?.isRunning ?? false) ? 0 : 1
      mode.isEnabled = connection != nil || session != nil
      render()
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    let connected = connection?.connection == .connected
    if connected != wasConnected {
      wasConnected = connected
      if connected, view.window != nil {
        refreshConfiguration()
        if pageRefresh == nil { store.data?.retry() }
      }
    }
  }
  func add(_ item: NSView) {
    content.addArrangedSubview(item)
    item.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
  }
  private func render() {
    if view.window == nil { needsRenderOnAppear = true; return }
    let lang = interfaceCopy.context.language
    let langChanged = renderedLabelLanguage != lang
    if langChanged {
      renderedLabelLanguage = lang
      mode.apply(labels: [interfaceCopy.text("common.proxy"), interfaceCopy.text("common.direct")])
      periods.apply(labels: Self.selectablePeriods.map { $0.label(context: interfaceCopy.context) })
      overviewMeasure.apply(labels: [interfaceCopy.text("ai_usage.cost"), "Token"])
    }
    overviewMeasure.selectedIndex = store.measureCost ? 0 : 1
    overviewMeasure.isHidden = store.page != .overview

    if langChanged || renderedTabsPage != store.page {
      renderedTabsPage = store.page
      tabs.apply(
        zip(
          AIUsageStore.Page.allCases,
          ["ai_page.overview", "ai_page.sessions", "ai_page.profiles", "ai_page.logs"]
        ).map { .init(id: $0.0.rawValue, title: interfaceCopy.text($0.1)) },
        selected: store.page.rawValue)
    }
    periods.selectedIndex = Self.selectablePeriods.firstIndex(of: store.period) ?? -1
    dateButton.title = dateLabel()
    filterGroup?.isHidden = store.page == .profiles
    if renderedPage == store.page {
      for refresh in contentRefreshers { refresh() }
      logContent?.refresh()
      sessionContent?.refresh()
      demoSessionContent?.apply(period: store.period)
      return
    }
    renderedPage = store.page
    contentRefreshers = []
    logContent = nil
    sessionContent = nil
    demoSessionContent = nil
    refreshMeasuresOnly = false
    clientAnalysisContent = nil
    trendAnalysisContent = nil
    trendModelPicker = nil
    trendModelWidth = nil
    trendMetaLabel = nil
    actions.reset()
    for item in content.arrangedSubviews {
      content.removeArrangedSubview(item)
      item.removeFromSuperview()
    }
    periods.selectedIndex = Self.selectablePeriods.firstIndex(of: store.period) ?? -1
    dateButton.title = dateLabel()
    for item in statusItems() {
      add(item)
      // Keep status notices tightly grouped directly above the page body on every tab.
      content.setCustomSpacing(PaxTheme.Spacing.tight, after: item)
    }
    sessionViewportHeight?.isActive = store.page == .sessions
    switch store.page {
    case .sessions where store.preview:
      // Demo entry: Style-3 savings advisor on comprehensive 11-scenario demo data.
      let previewAdvisor = AISessionAdvisorView(
        period: store.period, demoMode: true, interfaceCopy: interfaceCopy)
      demoSessionContent = previewAdvisor
      add(previewAdvisor)
    case .sessions:
      let analysis = AISessionLiveLimitsView(store: store, interfaceCopy: interfaceCopy)
      sessionContent = analysis
      add(analysis)
    case .overview: renderOverview()
    case .profiles: renderProfiles()
    case .logs: renderLogs()
    }
    // A different subpage installs a new set of controls.
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.view.layoutSubtreeIfNeeded()
      self.scroll.contentView.scroll(to: .zero)
      self.scroll.reflectScrolledClipView(self.scroll.contentView)
      self.view.window?.recalculateKeyViewLoop()
    }
  }
  func show(_ kind: AIUsageDetailController.Kind, anchor: NSView? = nil) {
    if let anchor {
      let kindIndex: Int?
      switch kind {
      case .cost: kindIndex = 0
      case .tokens: kindIndex = 1
      case .requests: kindIndex = 2
      case .model, .request: kindIndex = nil
      }
      if let kindIndex {
        presentOverviewCardPopover(kind: kind, kindIndex: kindIndex, from: anchor)
        return
      }
      let controller = AIUsageDetailController(store: store, kind: kind)
      presentPopover(controller, from: anchor)
    } else {
      let controller = AIUsageDetailController(store: store, kind: kind)
      presentWorkbenchModal(controller)
    }
  }

  private func presentOverviewCardPopover(
    kind: AIUsageDetailController.Kind,
    kindIndex: Int,
    from anchor: NSView
  ) {
    let popoverWidth: CGFloat = 432
    let inset: CGFloat = PaxTheme.Spacing.card
    let innerWidth = popoverWidth - inset * 2
    let insets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
    let fingerprint = AIUsageOverviewPopoverView.Fingerprint(
      kind: kindIndex,
      intervalStart: store.interval.lowerBound.timeIntervalSinceReferenceDate,
      intervalEnd: store.interval.upperBound.timeIntervalSinceReferenceDate,
      requestCount: store.summary.count,
      totalTokens: store.summary.tokens,
      invalidation: store.data?.invalidationVersion ?? 0,
      locale: interfaceCopy.context.language.rawValue)

    if overviewPopover.isShown {
      overviewPopover.close()
    }
    overviewPopover.prepare(
      fingerprint: fingerprint,
      width: popoverWidth,
      maxHeight: 520,
      insets: insets
    ) { [weak self] in
      guard let self else { return NSView() }
      let content = AIUsageOverviewPopoverView(
        store: self.store, kind: kind, context: self.interfaceCopy.context, width: innerWidth)
      content.onResize = { [weak self, weak content] in
        guard let self, let content, self.overviewPopover.isShown else { return }
        let fit = content.fittingSize
        let next = NSSize(
          width: popoverWidth,
          height: min(520, ceil(fit.height) + inset * 2))
        self.overviewPopover.resize(to: next)
      }
      return content
    }
    overviewPopover.show(
      relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY,
      appearance: anchor.effectiveAppearance)
  }
  func presentBinding(_ client: AIClient, from anchor: NSView) {
    let controller = AIBindingController(store: store, client: client)
    bindingPopoverOpen = true
    controller.onDismiss = { [weak self] in
      guard let self else { return }
      bindingPopoverOpen = false
      Task { @MainActor [weak self] in self?.render() }
    }
    presentPopover(controller, from: anchor)
  }
  func presentPopover(_ controller: WorkbenchModalController, from anchor: NSView) {
    controller.interfaceCopy.apply(interfaceCopy.context)
    controller.loadViewIfNeeded()
    let width = controller.maximumPresentationWidth ?? AIBindingController.popoverWidth
    controller.view.setFrameSize(.init(width: width, height: 480))
    controller.view.layoutSubtreeIfNeeded()
    controller.preferredContentSize = .init(
      width: width, height: min(600, controller.pane.naturalHeight))
    controller.pane.onContentResize = { [weak controller] in
      guard let controller else { return }
      let height = min(600, controller.pane.naturalHeight)
      if abs(controller.preferredContentSize.height - height) > 1 {
        controller.preferredContentSize = .init(width: width, height: height)
      }
    }
    present(
      controller, asPopoverRelativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY,
      behavior: .transient)
  }
  private func dateLabel() -> String {
    let lower = store.interval.lowerBound
    let upper = store.interval.upperBound.addingTimeInterval(-1)
    return Calendar.current.isDate(lower, inSameDayAs: upper)
      ? AIUsageFormatting.date(lower)
      : AIUsageFormatting.date(lower) + " – " + AIUsageFormatting.date(upper)
  }
  @objc private func openDates() {
    let controller = AIUsageDateController(store: store, context: interfaceCopy.context)
    let popover = NSPopover()
    popover.behavior = .transient
    popover.applyMotionPreference()
    popover.contentViewController = controller
    controller.onApply = { [weak popover] in popover?.close() }
    retainedPopover = popover
    popover.show(relativeTo: dateButton.bounds, of: dateButton, preferredEdge: .maxY)
  }
}
