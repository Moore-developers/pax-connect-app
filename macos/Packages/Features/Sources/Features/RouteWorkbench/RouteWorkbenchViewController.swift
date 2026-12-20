import AppKit
import Observation
import PaxCore
import PaxUI

/// 当前原生线路页：只通过隔离目录 Store 发产品意图。
@MainActor
final class RouteWorkbenchViewController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  private var createButton: PaxRouteButton?
  var revealRouteID: String?
  private let certificateButton = PaxRouteButton(
    "处理证书异常", symbol: "exclamationmark.shield", style: .quiet)
  private var groupButton: PaxRouteButton?
  let store: RouteWorkbenchStore
  let tooltip: PaxChartTooltipCoordinator
  let table = PaxRouteTable()
  private var tableCard: PaxCard?
  var currentRecentIDs: Set<String> = []
  private var displayedGroup: String?
  private var displayedOrder: [String] = []
  private var orderingKey = ""
  var readingList = false
  private var isViewVisible = false
  private var hasAppeared = false
  private var observing = false
  var searchDebounceTask: Task<Void, Never>?
  private let tabs = PaxTabBar()
  let search = PaxRouteSearchField()
  private let resetSort = PaxRouteButton("默认排序", symbol: "arrow.uturn.backward", style: .quiet)
  private let notice = PaxRouteText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let tunNotice = PaxRouteText.label(
    "", font: PaxTheme.Typography.caption(), secondary: true)
  let batchBar = RouteBatchSelectionBar()
  let quotaBar = RouteSubscriptionQuotaBar()
  let foldTimedOutButton = PaxRouteButton("隐藏超时节点", symbol: "eye.slash", style: .quiet)
  var hideTimedOutNodes = UserDefaults.standard.bool(forKey: "pax.routes.hideTimedOut")
  let selectButton = PaxRouteButton("多选", symbol: "checklist", style: .quiet)
  var selectedTableIDs: Set<String> = []
  var batchSelectionMode = false
  private var lastRevealedImportID: UUID?
  private let empty = PaxEmptyState(
    symbol: "tray", title: "暂无线路", caption: "新增代理线路，或导入分享链接与订阅", identifier: "routes-empty")
  let refreshButton = PaxRouteButton("刷新订阅", symbol: "arrow.clockwise", style: .quiet)
  let testButton = PaxRouteButton("测试线路", symbol: "waveform.path.ecg")
  private let pathButton = PaxRouteButton("线路诊断", symbol: "network", style: .quiet)
  private let reconnectButton = PaxRouteButton(
    "重新连接", symbol: "arrow.clockwise.circle", style: .quiet)
  private let mode = PaxTabs(["代理", "直连"], style: .mode)
  let destructiveTitles = PaxMenuDestructiveTitles()
  convenience init(session: WorkbenchDemoStore, tooltip: PaxChartTooltipCoordinator) {
    self.init(store: RouteWorkbenchStore(session: session), tooltip: tooltip)
  }
  init(store: RouteWorkbenchStore, tooltip: PaxChartTooltipCoordinator) {
    self.store = store
    self.tooltip = tooltip
    super.init(nibName: nil, bundle: nil)
  }
  private func applyLanguage() {
    mode.apply(labels: [interfaceCopy.text("common.proxy"), interfaceCopy.text("common.direct")])
    let titles = [
      "", "routes.column.name", "routes.column.features", "routes.column.address",
      "routes.column.latency", "routes.column.speed", "routes.column.usage",
    ].map { $0.isEmpty ? "" : interfaceCopy.text($0) }
    let emptyText = interfaceCopy.text("common.no_data")
    table.applyColumnTitles(titles, emptyText: emptyText)
    tabs.applyMore(
      title: interfaceCopy.text("common.more"),
      accessibilityLabel: interfaceCopy.text("common.more_groups"))
    empty.apply(
      title: interfaceCopy.text("routes.empty_title"),
      caption: interfaceCopy.text("routes.empty_caption"))
    table.applyAccessibilityCopy(
      table: interfaceCopy.text("routes.table_ax"),
      latencyHelp: interfaceCopy.text("routes.latency_help"),
      speedHelp: interfaceCopy.text("routes.speed_help"))
    let isEN = interfaceCopy.context.language == .english
    selectButton.title =
      batchSelectionMode ? (isEN ? "Done" : "退出多选") : (isEN ? "Select" : "多选")
    foldTimedOutButton.title =
      hideTimedOutNodes
      ? (isEN ? "Show Timed Out" : "显示超时节点") : (isEN ? "Hide Timed Out" : "隐藏超时节点")
    render()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func loadView() {
    let surface = WorkbenchSurface()
    surface.surfaceColor = PaxTheme.Routes.canvas
    view = surface
    let header = PaxPageHeader(
      title: self.interfaceCopy.text("navigation.routes"),
      accessory: ProxyStatusAccessory(
        mode: mode, connection: store.connectionStore, presenter: self))
    interfaceCopy.bind(header, key: "navigation.routes") { $0.apply(title: $1) }
    mode.onSelect = { [weak self] index in
      guard let self else { return }
      self.mode.selectedIndex = self.store.isRunning || self.store.isStarting ? 0 : 1
      if let connection = self.store.connectionStore {
        ProxyTransitionPresenter.request(
          from: self, connection: connection, enabled: index == 0)
      } else {
        self.store.toggleProxy()
      }
    }
    mode.setAccessibilityIdentifier("routes-power")
    let manage = PaxRouteButton(
      self.interfaceCopy.text("routes.groups"), symbol: "slider.horizontal.3", style: .secondary,
      target: self,
      action: #selector(manageGroups))
    interfaceCopy.button(manage, key: "routes.groups")
    interfaceCopy.button(resetSort, key: "routes.reset_sort")
    interfaceCopy.button(pathButton, key: "routes.diagnostics")
    interfaceCopy.button(reconnectButton, key: "routes.reconnect")
    manage.setAccessibilityIdentifier("route-groups")
    manage.isEnabled = store.canManageGroups
    groupButton = manage
    if !store.canManageGroups {
      manage.toolTip = interfaceCopy.text("routes.group_unavailable")
    }
    certificateButton.target = self
    certificateButton.action = #selector(confirmCertificates)
    certificateButton.setAccessibilityIdentifier("tls-batch")
    let create = PaxRouteButton(
      self.interfaceCopy.text("routes.create"), symbol: "plus", style: .secondary, target: self,
      action: #selector(openAddRoute))
    interfaceCopy.button(create, key: "routes.create")
    create.setAccessibilityIdentifier("route-create")
    createButton = create
    let groupRow = NSStackView(views: [tabs, certificateButton, manage, create])
    groupRow.spacing = PaxTheme.Spacing.tight
    tabs.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    tabs.onSelect = { [weak self] id in self?.store.perform(.group(id)) }
    search.font = PaxTheme.Typography.caption()
    search.heightAnchor.constraint(equalToConstant: PaxTheme.Routes.controlHeight).isActive = true
    interfaceCopy.bind(search, key: "routes.search") { $0.placeholderString = $1 }
    interfaceCopy.onChange = { [weak self] in self?.applyLanguage() }
    search.focusRingType = .none
    search.target = self
    search.action = #selector(searchChanged)
    search.sendsSearchStringImmediately = true
    search.setAccessibilityIdentifier("route-search")
    table.usageContent = { [weak self] id in
      guard let self, let monitor = self.store.routes?.usageMonitor else { return nil }
      return RouteUsageReadoutView(
        monitor: monitor, id: id,
        name: self.store.node(id)?.name ?? id, context: self.interfaceCopy.context)
    }
    table.onScrollPosition = { [weak self] atTop in self?.readingList = !atTop }
    table.onSort = { [weak self] column, ascending in
      self?.store.sortByColumn(column, ascending: ascending)
    }
    table.onActivate = { [weak self] id in
      guard let self else { return }
      self.presentRouteModal(
        RouteDetailController(store: self.store, id: id, tooltip: self.tooltip))
    }
    table.onSelectionChange = { [weak self] ids in
      guard let self else { return }
      self.selectedTableIDs = ids
      self.updateBatchSelectionBar()
    }
    table.onDeleteSelection = { [weak self] in self?.confirmDeleteSelectedRoutes() }
    table.onEscapeSelection = { [weak self] in self?.exitBatchSelectionMode() }
    table.rowProvider = { [weak self] id in self?.makeRouteTableRow(id: id) }
    table.onRefreshSection = { [weak self] subID in
      self?.store.refreshSubscription(subID, viaRoute: false)
    }
    bindWorkbenchBanners()
    refreshButton.target = self
    refreshButton.action = #selector(refresh)
    refreshButton.showsDisclosure = true
    resetSort.target = self
    resetSort.action = #selector(resetSorting)
    resetSort.setAccessibilityIdentifier("routes-sort-reset")
    testButton.target = self
    testButton.action = #selector(testVisible)
    testButton.showsDisclosure = true
    pathButton.target = self
    pathButton.action = #selector(diagnoseTrafficPath)
    pathButton.setAccessibilityIdentifier("traffic-path-diagnostics")
    reconnectButton.target = self
    reconnectButton.action = #selector(reconnectProxy)
    reconnectButton.setAccessibilityIdentifier("routes-reconnect")
    selectButton.target = self
    selectButton.action = #selector(toggleBatchSelectionMode)
    selectButton.setAccessibilityIdentifier("routes-batch-select")
    foldTimedOutButton.target = self
    foldTimedOutButton.action = #selector(toggleHideTimedOutNodes)
    foldTimedOutButton.setAccessibilityIdentifier("routes-fold-timed-out")
    let tools = NSStackView(views: [
      search, resetSort, NSView(), selectButton, refreshButton, reconnectButton,
      pathButton, testButton, foldTimedOutButton,
    ])
    tools.alignment = .centerY
    tools.spacing = PaxTheme.Spacing.tight
    let searchWidth = search.widthAnchor.constraint(equalToConstant: PaxTheme.Routes.searchWidth)
    searchWidth.priority = .defaultLow
    searchWidth.isActive = true
    search.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let card = PaxCard(insets: NSEdgeInsets(), style: .routesList)
    card.contentView = table
    tableCard = card
    let list = NSView()
    list.setContentHuggingPriority(.defaultLow, for: .vertical)
    list.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    list.addSubview(card)
    list.addSubview(empty)
    card.translatesAutoresizingMaskIntoConstraints = false
    empty.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: list.leadingAnchor),
      card.trailingAnchor.constraint(equalTo: list.trailingAnchor),
      card.topAnchor.constraint(equalTo: list.topAnchor),
      card.bottomAnchor.constraint(equalTo: list.bottomAnchor),
      table.bottomAnchor.constraint(equalTo: card.bottomAnchor),
      empty.centerXAnchor.constraint(equalTo: list.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: list.centerYAnchor),
    ])
    let stack = NSStackView(views: [
      header, groupRow, tools, quotaBar, batchBar, tunNotice, list, notice,
    ])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = PaxTheme.Routes.toolsGap
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    for child in stack.arrangedSubviews {
      child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: view.leadingAnchor, constant: PaxTheme.Routes.pageInset),
      stack.trailingAnchor.constraint(
        equalTo: view.trailingAnchor, constant: -PaxTheme.Routes.pageInset),
      stack.topAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.topAnchor, constant: PaxTheme.Routes.pageTop),
      stack.bottomAnchor.constraint(
        equalTo: view.bottomAnchor, constant: -PaxTheme.Routes.pageInset),
      header.heightAnchor.constraint(equalToConstant: PaxTheme.Dashboard.pageHeader),
      list.heightAnchor.constraint(greaterThanOrEqualToConstant: PaxTheme.Routes.headerHeight),
    ])
    table.menuForRow = { [weak self] id in self?.menu(id) ?? NSMenu() }
    applyLanguage()
    observe()
  }
  override func viewDidAppear() {
    super.viewDidAppear()
    hasAppeared = true
    isViewVisible = true
    store.routes?.usageMonitor.setPageVisible(true)
    store.refresh?.pageDidAppear(.routes, refreshOnEntry: false)
    displayedOrder = []
    orderingKey = ""
    readingList = false
    if !observing {
      observe()
    } else {
      render()
    }
    table.showFirstRowIfNeeded()
  }
  override func viewDidDisappear() {
    super.viewDidDisappear()
    isViewVisible = false
    observing = false
    searchDebounceTask?.cancel()
    searchDebounceTask = nil
    store.routes?.usageMonitor.setPageVisible(false)
    store.refresh?.pageDidDisappear(.routes)
    table.closeUsageReadout()
    store.routes?.clearRecentImport()
  }
  func focusSearch() { view.window?.makeFirstResponder(search) }
  private func observe() {
    guard !hasAppeared || isViewVisible else {
      observing = false
      return
    }
    observing = true
    withObservationTracking {
      render()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, !self.hasAppeared || self.isViewVisible else {
          self?.observing = false
          return
        }
        self.observe()
      }
    }
  }
  func render() {
    // Explicitly subscribe to usage WAL overview, route-history auto-latency, and 1Hz PaxLiveHub
    // ticks so both latency (col 4) and today usage (col 6) update live across primary + rule routes.
    _ = store.routes?.usageMonitor.overview
    _ = store.routes?.usageMonitor.autoLatencyRevision
    if store.isRunning { _ = PaxLiveHub.shared.tickRevision }
    reconnectButton.isEnabled = store.connectionStore?.canReconnect == true
    reconnectButton.isHidden = store.connectionStore?.proxyEnabled != true
    pathButton.isEnabled =
      store.connectionStore?.trafficPathStore != nil
      && store.connectionStore?.connection == .connected
    table.setSortIndicator(column: store.sortColumn, ascending: store.sortAscending)
    resetSort.isEnabled = store.sort != .source
    let displayGroups = store.displayGroups
    let assignedIDs = Set(displayGroups.flatMap(\.members))
    var visibleNodeCount = 0
    var defaultMemberCount = 0
    for node in store.nodes where !node.hidden {
      visibleNodeCount += 1
      if node.sourceID.isEmpty && !assignedIDs.contains(node.id) {
        defaultMemberCount += 1
      }
    }
    tabs.apply(
      [
        .init(
          id: "all", title: interfaceCopy.text("common.all"),
          count: visibleNodeCount),
        .init(
          id: "default", title: interfaceCopy.text("common.default"),
          accessibilityLabel: interfaceCopy.text("routes.default_group_ax"),
          count: defaultMemberCount),
      ]
        + displayGroups.map {
          .init(
            id: $0.id, title: $0.name,
            symbol: $0.kind == .subscription ? "link" : nil,
            accessibilityLabel: interfaceCopy.text(
              $0.kind == .subscription ? "routes.subscription_group_ax" : "routes.custom_group_ax",
              ["name": $0.name, "count": $0.members.count.formatted()]), count: $0.members.count)
        },
      selected: store.selectedGroup)
    mode.selectedIndex = store.isRunning || store.isStarting ? 0 : 1
    mode.isEnabled = store.canToggleProxy
    let canAdd = store.canImport || store.canCreateProxy
    createButton?.isEnabled = canAdd
    createButton?.toolTip =
      canAdd ? nil : interfaceCopy.text("routes.create_unavailable")
    certificateButton.isHidden = store.certificateFailures.isEmpty
    certificateButton.title = interfaceCopy.text(
      "routes.certificate_count", count: store.certificateFailures.count)
    certificateButton.isEnabled = store.canConfirmCertificateFailures
    groupButton?.isEnabled = store.canManageGroups
    groupButton?.toolTip =
      store.canManageGroups ? nil : interfaceCopy.text("routes.group_unavailable")
    let recentBatch = store.routes?.recentImport
    let recentIDs = Set(recentBatch?.routeIDs ?? [])
    let key = "\(store.selectedGroup)|\(store.sort.rawValue)|\(search.stringValue)"
    let nodes = store.visible
    if !readingList || key != orderingKey {
      orderingKey = key
      displayedOrder = []
    }
    let positions = Dictionary(
      uniqueKeysWithValues: displayedOrder.enumerated().map { ($0.element, $0.offset) })
    let allOrdered = nodes.enumerated().sorted {
      (positions[$0.element.id] ?? displayedOrder.count + $0.offset)
        < (positions[$1.element.id] ?? displayedOrder.count + $1.offset)
    }.map(\.element)
    let isTimedOut: (NodeProfile) -> Bool = { n in
      guard let s = n.testSummary, !s.success else { return false }
      return !self.store.isCurrent(n.id) && !self.store.isSelected(n.id)
    }
    let timedOutCount = allOrdered.filter(isTimedOut).count
    let ordered = hideTimedOutNodes ? allOrdered.filter { !isTimedOut($0) } : allOrdered
    updateFoldTimedOutButton(timedOutCount: timedOutCount)
    quotaBar.apply(
      subscription: store.currentSubscription, timedOutCount: 0,
      hidingTimedOut: hideTimedOutNodes, context: interfaceCopy.context)
    displayedOrder = ordered.map(\.id)
    currentRecentIDs = recentIDs
    let useGrouped = store.selectedGroup == "all" && !ordered.isEmpty
    tableCard?.isHidden = ordered.isEmpty
    let groupChanged = displayedGroup != store.selectedGroup
    if useGrouped {
      let sections = buildVirtualGroupedSections(
        ordered: ordered, displayGroups: displayGroups)
      table.applyVirtualGrouped(sections, resetScroll: groupChanged)
    } else {
      table.applyVirtual(ids: displayedOrder, resetScroll: groupChanged)
    }
    displayedGroup = store.selectedGroup
    empty.isHidden = !ordered.isEmpty
    refreshButton.title = interfaceCopy.text(
      store.refreshing ? "routes.refreshing" : "routes.refresh")
    refreshButton.isEnabled = store.canRefreshSubscription(store.selectedGroup)
    refreshButton.toolTip =
      store.currentSubscription == nil
      ? interfaceCopy.text("routes.refresh_group_hint")
      : store.subscriptionStatus(store.selectedGroup, context: self.interfaceCopy.context)
    let running = nodes.reduce(0) { count, n in
      if store.isMeasuring(n.id) { return count + 1 }
      if !store.isLive {
        let p = store.rowInfo(n.id, context: interfaceCopy.context)
        if p.latency.running || p.speed.running { return count + 1 }
      }
      return count
    }
    testButton.title =
      running > 0
      ? interfaceCopy.text("routes.testing", count: running) : interfaceCopy.text("routes.test")
    testButton.isEnabled =
      store.hasDownload
      || (!nodes.isEmpty
        && (store.canManage
          || nodes.contains { store.canTest($0.id) || store.canDownload($0.id) }))
    tunNotice.stringValue =
      RouteExternalTUNNotice.text(
        store.connectionStore?.externalTUN, context: interfaceCopy.context) ?? ""
    tunNotice.isHidden = tunNotice.stringValue.isEmpty
    let visibleSet = Set(displayedOrder)
    selectedTableIDs = selectedTableIDs.intersection(visibleSet)
    updateBatchSelectionBar()
    if let batch = recentBatch, batch.id != lastRevealedImportID, let first = batch.routeIDs.first,
      visibleSet.contains(first)
    {
      lastRevealedImportID = batch.id
      table.reveal(first)
    }
    if let id = revealRouteID, visibleSet.contains(id) {
      table.reveal(id)
      revealRouteID = nil
    }
    notice.stringValue = [
      store.statusMessage, store.routes?.usageMonitor.error,
    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    notice.isHidden = notice.stringValue.isEmpty
  }
}
