import AppKit
import PaxCore
import PaxUI

/// High-performance virtualized Style-3 Savings Advisor view:
/// - Top 3 clean KPI cards
/// - Action filter chips + read-only Claude config status pill
/// - 2/3 left single-column virtualized `NSTableView` (O(1) cell reuse for 1000+ sessions!)
/// - 1/3 right sticky detail drawer with live-linked future fork chart
@MainActor final class AISessionAdvisorView: NSView, NSTableViewDataSource, NSTableViewDelegate {
  private enum TableRow {
    case section(title: String, count: Int, active: Bool, hint: String)
    case session(AISessionAdvisorItem)
  }

  let interfaceCopy: InterfaceCopyBindings
  private let demoMode: Bool
  private var period: AIUsagePeriod
  private var claudeConfig: AISessionClaudeConfig
  private var liveSnapshot: AISessionAdvisorSnapshot?
  private var activeFilter: AISessionAdvisorFilter = .all
  private var selectedID: String?
  private var visibleItems: [AISessionAdvisorItem] = []
  private var tableRows: [TableRow] = []
  private var rowIndexByID: [String: Int] = [:]
  private var isLoading = false
  private var loadingDelayTask: Task<Void, Never>?
  private var keyMonitor: Any?
  private var foregroundObserver: NSObjectProtocol?

  var onSelect: ((String) -> Void)?
  var onClaudeConfigChange: ((AISessionClaudeConfig) -> Void)?

  private let summaryView = AISessionAdvisorSummaryView()
  private let filterRow = NSStackView()
  private var filterChips: [AISessionAdvisorFilter: AIAdvisorFilterChip] = [:]
  private var claudeStatusPill: AIAdvisorClaudeStatusPill?
  private let emptyLabel = NSTextField(labelWithString: "")
  private let listScroll = NSScrollView()
  private let tableView = NSTableView()
  private let drawer = AISessionAdvisorDrawerView()
  private let mainSplit = NSView()

  init(
    period: AIUsagePeriod = .today,
    demoMode: Bool = true,
    interfaceCopy: InterfaceCopyBindings = InterfaceCopyBindings()
  ) {
    self.interfaceCopy = interfaceCopy
    self.demoMode = demoMode
    self.period = period
    self.claudeConfig = AISessionClaudeConfig.detectLocal()
    super.init(frame: .zero)
    setAccessibilityIdentifier("ai-session-advisor")
    setupLayout()
    if demoMode {
      refreshFull(resetHorizon: true)
    } else {
      isLoading = true
      emptyLabel.isHidden = true
      mainSplit.isHidden = true
      scheduleDeferredLoading()
    }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  isolated deinit {
    loadingDelayTask?.cancel()
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      cancelDeferredLoading()
      if let keyMonitor {
        NSEvent.removeMonitor(keyMonitor)
        self.keyMonitor = nil
      }
      if let foregroundObserver {
        NotificationCenter.default.removeObserver(foregroundObserver)
        self.foregroundObserver = nil
      }
      return
    }
    reloadLocalClaudeConfig()
    if keyMonitor == nil {
      keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, self.handleKeyEvent(event) else { return event }
        return nil
      }
    }
    if foregroundObserver == nil {
      foregroundObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.reloadLocalClaudeConfig() }
      }
    }
  }

  func reloadLocalClaudeConfig() {
    let latest = AISessionClaudeConfig.detectLocal()
    let changed =
      latest.mainTTLMinutes != claudeConfig.mainTTLMinutes
      || latest.status != claudeConfig.status
    claudeConfig = latest
    if changed {
      onClaudeConfigChange?(latest)
      refreshFull(resetHorizon: false)
    }
  }

  func apply(period: AIUsagePeriod) {
    guard self.period != period else { return }
    self.period = period
    if demoMode { refreshFull(resetHorizon: false) }
  }

  /// Fast-path O(1) update when only the selected session's detail arrived!
  func applyLive(
    snapshot: AISessionAdvisorSnapshot?, selectedID: String?, loading: Bool,
    detailOnly: Bool = false
  ) {
    isLoading = loading
    liveSnapshot = snapshot
    if let snapshot { claudeConfig = snapshot.claudeConfig }

    if detailOnly, let snapshot, let sid = selectedID ?? self.selectedID,
      let updatedItem = snapshot.items.first(where: { $0.id == sid }),
      let rowIdx = rowIndexByID[sid], rowIdx < tableRows.count
    {
      self.selectedID = sid
      tableRows[rowIdx] = .session(updatedItem)
      if let visIdx = visibleItems.firstIndex(where: { $0.id == sid }) {
        visibleItems[visIdx] = updatedItem
      }
      tableView.reloadData(
        forRowIndexes: IndexSet(integer: rowIdx), columnIndexes: IndexSet(integer: 0))
      let english = interfaceCopy.context.language == .english
      summaryView.apply(snapshot, english: english)
      rebuildFilters(snap: snapshot, english: english)
      drawer.apply(
        item: updatedItem, claudeConfig: claudeConfig, resetHorizon: false, english: english)
      return
    }

    if let selectedID { self.selectedID = selectedID }
    refreshFull(resetHorizon: false)
  }

  func invalidateLanguage() {
    refreshFull(resetHorizon: false)
  }

  private func setupLayout() {
    filterRow.orientation = .horizontal
    filterRow.alignment = .centerY
    filterRow.spacing = 8
    for filter in AISessionAdvisorFilter.allCases {
      let chip = AIAdvisorFilterChip(
        title: "\(filter.title(english: false)) 0", active: activeFilter == filter
      ) { [weak self] in
        self?.activeFilter = filter
        self?.refreshFull(resetHorizon: true)
      }
      filterChips[filter] = chip
      filterRow.addArrangedSubview(chip)
    }
    filterRow.addArrangedSubview(NSView())
    let pill = AIAdvisorClaudeStatusPill(config: claudeConfig, english: false)
    claudeStatusPill = pill
    filterRow.addArrangedSubview(pill)

    emptyLabel.font = PaxTheme.Typography.label(size: 13)
    emptyLabel.textColor = PaxTheme.Color.textSecondary
    emptyLabel.alignment = .center
    emptyLabel.isHidden = true

    // Configure virtualized NSTableView (renders only visible rows in O(1)!)
    let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session"))
    col.resizingMask = .autoresizingMask
    tableView.addTableColumn(col)
    tableView.headerView = nil
    tableView.backgroundColor = .clear
    tableView.intercellSpacing = .zero
    tableView.selectionHighlightStyle = .none
    tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    tableView.usesAutomaticRowHeights = false
    tableView.dataSource = self
    tableView.delegate = self
    tableView.target = self
    tableView.action = #selector(handleTableClick)

    listScroll.documentView = tableView
    listScroll.drawsBackground = false
    listScroll.hasVerticalScroller = true
    listScroll.autohidesScrollers = true
    listScroll.borderType = .noBorder

    listScroll.translatesAutoresizingMaskIntoConstraints = false
    drawer.translatesAutoresizingMaskIntoConstraints = false
    listScroll.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    drawer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    mainSplit.addSubview(listScroll)
    mainSplit.addSubview(drawer)

    let splitMinH = mainSplit.heightAnchor.constraint(greaterThanOrEqualToConstant: 560)
    let listBottomEq = listScroll.bottomAnchor.constraint(equalTo: mainSplit.bottomAnchor)
    let drawerBottomLeq = drawer.bottomAnchor.constraint(lessThanOrEqualTo: mainSplit.bottomAnchor)
    // Keep ratio/min width non-required so wide drawer content never amplifies mainSplit width by 3×.
    let drawerWidthRatio = drawer.widthAnchor.constraint(
      equalTo: mainSplit.widthAnchor, multiplier: 1.0 / 3.0, constant: -8)
    drawerWidthRatio.priority = .init(740)
    let drawerMaxW = drawer.widthAnchor.constraint(
      lessThanOrEqualTo: mainSplit.widthAnchor, multiplier: 0.42)
    let drawerMinW = drawer.widthAnchor.constraint(greaterThanOrEqualToConstant: 240)
    drawerMinW.priority = .init(250)

    summaryView.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    filterRow.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    filterRow.setClippingResistancePriority(.defaultLow, for: .horizontal)
    mainSplit.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    listScroll.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    drawer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

    NSLayoutConstraint.activate([
      splitMinH,
      listScroll.leadingAnchor.constraint(equalTo: mainSplit.leadingAnchor),
      listScroll.topAnchor.constraint(equalTo: mainSplit.topAnchor),
      listBottomEq,

      drawer.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 16),
      drawer.trailingAnchor.constraint(equalTo: mainSplit.trailingAnchor),
      drawer.topAnchor.constraint(equalTo: mainSplit.topAnchor),
      drawerBottomLeq,
      drawerWidthRatio,
      drawerMaxW,
      drawerMinW,
    ])

    let body = NSStackView(views: [summaryView, filterRow, emptyLabel, mainSplit])
    body.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    body.orientation = .vertical
    body.alignment = .leading
    body.spacing = 14
    body.translatesAutoresizingMaskIntoConstraints = false
    addSubview(body)

    setContentHuggingPriority(.init(1), for: .vertical)
    body.setContentHuggingPriority(.init(1), for: .vertical)
    mainSplit.setContentHuggingPriority(.init(1), for: .vertical)

    NSLayoutConstraint.activate([
      body.leadingAnchor.constraint(equalTo: leadingAnchor),
      body.trailingAnchor.constraint(equalTo: trailingAnchor),
      body.topAnchor.constraint(equalTo: topAnchor),
      body.bottomAnchor.constraint(equalTo: bottomAnchor),
      summaryView.widthAnchor.constraint(equalTo: body.widthAnchor),
      filterRow.widthAnchor.constraint(equalTo: body.widthAnchor),
      emptyLabel.widthAnchor.constraint(equalTo: body.widthAnchor),
      mainSplit.widthAnchor.constraint(equalTo: body.widthAnchor),
    ])
  }

  private func scheduleDeferredLoading() {
    guard loadingDelayTask == nil, emptyLabel.isHidden else { return }
    loadingDelayTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(120))
      guard let self, !Task.isCancelled else { return }
      self.loadingDelayTask = nil
      guard self.isLoading, self.liveSnapshot == nil || self.liveSnapshot?.items.isEmpty == true
      else { return }
      let english = self.interfaceCopy.context.language == .english
      self.renderLoadingOrEmpty(english ? "Loading session data…" : "正在读取会话数据…")
    }
  }

  private func cancelDeferredLoading() {
    loadingDelayTask?.cancel()
    loadingDelayTask = nil
  }

  private func renderLoadingOrEmpty(_ message: String) {
    emptyLabel.stringValue = message
    emptyLabel.isHidden = false
    mainSplit.isHidden = true
  }

  private func refreshFull(resetHorizon: Bool) {
    let english = interfaceCopy.context.language == .english
    let snap: AISessionAdvisorSnapshot
    if demoMode {
      snap = AISessionAdvisorFixture.snapshot(
        period: period, claudeConfig: claudeConfig, english: english)
    } else if let liveSnapshot {
      snap = liveSnapshot
    } else {
      rebuildFilters(snap: nil, english: english)
      if isLoading {
        mainSplit.isHidden = true
        scheduleDeferredLoading()
      } else {
        cancelDeferredLoading()
        renderLoadingOrEmpty(
          english ? "No sessions in this date range" : "当前时间范围内暂无会话数据")
      }
      return
    }

    if activeFilter == .claudeTTL, claudeConfig.isMainOneHour {
      activeFilter = .all
    }
    summaryView.apply(snap, english: english)
    rebuildFilters(snap: snap, english: english)

    if snap.items.isEmpty {
      if isLoading {
        mainSplit.isHidden = true
        scheduleDeferredLoading()
      } else {
        cancelDeferredLoading()
        renderLoadingOrEmpty(
          english ? "No sessions in this date range" : "当前时间范围内暂无会话数据")
      }
      return
    }
    cancelDeferredLoading()
    emptyLabel.isHidden = true
    mainSplit.isHidden = false

    let filtered = snap.items.filter { activeFilter == .all || $0.group == activeFilter }
    visibleItems = filtered
    if selectedID == nil || !filtered.contains(where: { $0.id == selectedID }) {
      selectedID = filtered.first?.id
    }

    // Build flat virtualized table row array
    var rows: [TableRow] = []
    var indexMap: [String: Int] = [:]
    let liveItems = snap.liveAvailable ? filtered.filter(\.live) : []
    let doneItems = snap.liveAvailable ? filtered.filter { !$0.live } : filtered

    if !liveItems.isEmpty {
      rows.append(
        .section(
          title: english ? "Active Sessions" : "进行中会话",
          count: liveItems.count, active: true,
          hint: english ? "Click a card to compare costs" : "点击卡片查看费用对比"))
      for item in liveItems {
        indexMap[item.id] = rows.count
        rows.append(.session(item))
      }
    }
    if !doneItems.isEmpty {
      let title =
        snap.liveAvailable
        ? (english ? "Completed Sessions" : "已结束会话")
        : (english ? "\(snap.periodLabel) Sessions" : "\(snap.periodLabel)会话")
      let hint =
        liveItems.isEmpty
        ? (english ? "Click a card to compare costs" : "点击卡片查看费用对比") : ""
      rows.append(.section(title: title, count: doneItems.count, active: false, hint: hint))
      for item in doneItems {
        indexMap[item.id] = rows.count
        rows.append(.session(item))
      }
    }

    tableRows = rows
    rowIndexByID = indexMap
    tableView.reloadData()

    if let chosen = filtered.first(where: { $0.id == selectedID }) ?? filtered.first {
      drawer.apply(
        item: chosen, claudeConfig: claudeConfig, resetHorizon: resetHorizon, english: english)
    }
  }

  /// Instant O(1) selection change: only reloads the 2 touched rows!
  private func selectSession(_ id: String) {
    guard selectedID != id else { return }
    let oldID = selectedID
    selectedID = id
    var dirty = IndexSet()
    if let oldID, let oldIdx = rowIndexByID[oldID] { dirty.insert(oldIdx) }
    if let newIdx = rowIndexByID[id] { dirty.insert(newIdx) }
    if !dirty.isEmpty {
      tableView.reloadData(forRowIndexes: dirty, columnIndexes: IndexSet(integer: 0))
    }
    if let item = visibleItems.first(where: { $0.id == id }) {
      drawer.apply(
        item: item, claudeConfig: claudeConfig, resetHorizon: true,
        english: interfaceCopy.context.language == .english)
    }
    onSelect?(id)
  }

  // MARK: - NSTableViewDataSource / Delegate

  @objc private func handleTableClick() {
    let row = tableView.clickedRow
    guard row >= 0, row < tableRows.count, case .session(let item) = tableRows[row] else { return }
    selectSession(item.id)
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
    guard row >= 0, row < tableRows.count else { return false }
    if case .session = tableRows[row] { return true }
    return false
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    let row = tableView.selectedRow
    guard row >= 0, row < tableRows.count, case .session(let item) = tableRows[row] else { return }
    selectSession(item.id)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { tableRows.count }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    switch tableRows[row] {
    case .section: 32
    case .session: 136
    }
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
    -> NSView?
  {
    switch tableRows[row] {
    case .section(let title, let count, let active, let hint):
      let cell =
        (tableView.makeView(withIdentifier: AISessionAdvisorSectionCell.reuseID, owner: self)
          as? AISessionAdvisorSectionCell)
        ?? {
          let c = AISessionAdvisorSectionCell()
          c.identifier = AISessionAdvisorSectionCell.reuseID
          return c
        }()
      cell.configure(title: title, count: count, active: active, hint: hint)
      return cell

    case .session(let item):
      let cell =
        (tableView.makeView(withIdentifier: AISessionAdvisorCardCell.reuseID, owner: self)
          as? AISessionAdvisorCardCell)
        ?? {
          let c = AISessionAdvisorCardCell()
          c.identifier = AISessionAdvisorCardCell.reuseID
          return c
        }()
      cell.configure(
        item: item, selected: item.id == selectedID,
        english: interfaceCopy.context.language == .english
      ) { [weak self] in
        self?.selectSession(item.id)
      }
      return cell
    }
  }

  private func rebuildFilters(snap: AISessionAdvisorSnapshot?, english: Bool) {
    let items = snap?.items ?? []
    var counts: [AISessionAdvisorFilter: Int] = [.all: items.count]
    for item in items { counts[item.group, default: 0] += 1 }
    for filter in AISessionAdvisorFilter.allCases {
      guard let chip = filterChips[filter] else { continue }
      let count = counts[filter] ?? 0
      let hidden = filter != .all && count == 0
      if chip.isHidden != hidden { chip.isHidden = hidden }
      if !hidden {
        chip.update(title: "\(filter.title(english: english)) \(count)", active: activeFilter == filter)
      }
    }
    claudeStatusPill?.update(config: claudeConfig, english: english)
  }

  private func handleKeyEvent(_ event: NSEvent) -> Bool {
    guard let window, event.window === window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor
    else { return false }
    if window.firstResponder is NSTextView { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.isDisjoint(with: [.command, .control, .option]) else { return false }
    guard visibleItems.count > 1 else { return false }
    let delta: Int
    switch event.keyCode {
    case 126: delta = -1
    case 125: delta = 1
    default: return false
    }
    let idx = visibleItems.firstIndex { $0.id == selectedID } ?? 0
    let next = (idx + delta + visibleItems.count) % visibleItems.count
    let nextID = visibleItems[next].id
    selectSession(nextID)
    if let rowIdx = rowIndexByID[nextID] {
      tableView.scrollRowToVisible(rowIdx)
    }
    return true
  }
}
