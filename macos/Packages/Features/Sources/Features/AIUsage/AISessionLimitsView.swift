import AppKit
import PaxCore
import PaxUI

/// Equal-height v6 Master-Detail page: top 3 KPI cards, bottom collapsible Master List + Waterline Chart.
@MainActor final class AISessionLimitsView: NSView {
  let interfaceCopy: InterfaceCopyBindings
  var context: PresentationContext { interfaceCopy.context }

  private(set) var model: AISessionLimitsModel
  let options: AISessionOptions
  private var selection: String?
  private var listCollapsed = false
  private var listLoading = false
  private var trendLoading = false
  private var keyMonitor: Any?

  var onSelect: ((String?) -> Void)?
  var loadingStatus: NSTextField { list.loadingStatus }

  private let summary: AILimitSummaryStrip
  private let list: AILimitListCard
  private let trend: AILimitTrendCard
  private lazy var summarySlot = AILimitLoadingSlot(
    summary.view, placeholder: AILimitLoadingSlot.summary(context: context),
    height: AILimitKpiCard.height)
  private var trendLeadingExpanded: NSLayoutConstraint?
  private var trendLeadingCollapsed: NSLayoutConstraint?

  init(
    model: AISessionLimitsModel = AISessionLimitsFixture.model, options: AISessionOptions,
    interfaceCopy: InterfaceCopyBindings = InterfaceCopyBindings()
  ) {
    self.interfaceCopy = interfaceCopy
    self.model = model
    self.options = options

    summary = AILimitSummaryStrip(interfaceCopy: interfaceCopy)
    list = AILimitListCard(interfaceCopy: interfaceCopy)
    trend = AILimitTrendCard(
      options: options, readout: summary.readout, interfaceCopy: interfaceCopy)

    super.init(frame: .zero)
    setAccessibilityIdentifier("ai-session-limits")

    list.onSelect = { [weak self] id in self?.choose(id) }
    list.onCollapse = { [weak self] in self?.setCollapsed(true) }
    list.onFilterChange = { [weak self] in self?.refresh() }
    trend.onExpandList = { [weak self] in self?.setCollapsed(false) }
    trend.onStepSession = { [weak self] delta in self?.stepSelection(delta) }

    let mainRow = NSView()
    mainRow.setContentHuggingPriority(.init(1), for: .vertical)
    list.view.translatesAutoresizingMaskIntoConstraints = false
    trend.view.translatesAutoresizingMaskIntoConstraints = false
    mainRow.addSubview(list.view)
    mainRow.addSubview(trend.view)
    let expanded = trend.view.leadingAnchor.constraint(
      equalTo: list.view.trailingAnchor, constant: PaxTheme.Spacing.regular)
    let collapsed = trend.view.leadingAnchor.constraint(equalTo: mainRow.leadingAnchor)
    trendLeadingExpanded = expanded
    trendLeadingCollapsed = collapsed
    NSLayoutConstraint.activate([
      mainRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 360),
      list.view.leadingAnchor.constraint(equalTo: mainRow.leadingAnchor),
      list.view.topAnchor.constraint(equalTo: mainRow.topAnchor),
      list.view.bottomAnchor.constraint(equalTo: mainRow.bottomAnchor),
      list.view.widthAnchor.constraint(equalToConstant: AILimitListCard.panelWidth),
      expanded,
      trend.view.trailingAnchor.constraint(equalTo: mainRow.trailingAnchor),
      trend.view.topAnchor.constraint(equalTo: mainRow.topAnchor),
      trend.view.bottomAnchor.constraint(equalTo: mainRow.bottomAnchor),
    ])

    let body = AIUsageLayout.stack([summarySlot, mainRow])
    body.spacing = PaxTheme.Spacing.medium
    body.setContentHuggingPriority(.init(1), for: .vertical)
    body.translatesAutoresizingMaskIntoConstraints = false
    setContentHuggingPriority(.init(1), for: .vertical)
    addSubview(body)
    NSLayoutConstraint.activate([
      body.leadingAnchor.constraint(equalTo: leadingAnchor),
      body.trailingAnchor.constraint(equalTo: trailingAnchor),
      body.topAnchor.constraint(equalTo: topAnchor),
      body.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    if selection == nil, onSelect == nil {
      selection = model.all.lists.first?.rows.first?.sessionID
    }
    refresh()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  isolated deinit {
    let monitor = keyMonitor
    if let monitor { NSEvent.removeMonitor(monitor) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      if let keyMonitor {
        NSEvent.removeMonitor(keyMonitor)
        self.keyMonitor = nil
      }
      return
    }
    guard keyMonitor == nil else { return }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.handleKeyEvent(event) else { return event }
      return nil
    }
  }

  private func handleKeyEvent(_ event: NSEvent) -> Bool {
    guard let window, event.window === window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor
    else { return false }
    if window.firstResponder is NSTextView { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.isDisjoint(with: [.command, .control, .option]) else { return false }
    switch event.keyCode {
    case 126:
      stepSelection(-1)
      return true
    case 125:
      stepSelection(1)
      return true
    default:
      return false
    }
  }

  private func setCollapsed(_ collapsed: Bool) {
    guard listCollapsed != collapsed else { return }
    listCollapsed = collapsed
    list.view.isHidden = collapsed
    trendLeadingExpanded?.isActive = !collapsed
    trendLeadingCollapsed?.isActive = collapsed
    refresh()
  }

  private func choose(_ id: String?) {
    guard selection != id else { return }
    if let onSelect {
      onSelect(id)
    } else {
      selection = id
      refresh()
    }
  }

  private func stepSelection(_ delta: Int) {
    let rows = list.visibleRows
    guard rows.count > 1 else { return }
    let currentIndex = rows.firstIndex { $0.sessionID == selection } ?? 0
    let targetIndex = (currentIndex + delta + rows.count) % rows.count
    guard let nextID = rows[targetIndex].sessionID else { return }
    choose(nextID)
    list.scrollToSelected()
  }

  func resetListPosition() {
    list.resetScroll()
  }

  func invalidateLanguage() {
    list.invalidateLanguage()
    trend.invalidateLanguage()
    refresh()
  }

  func apply(model: AISessionLimitsModel, selection: String?) {
    self.model = model
    self.selection = selection
    refresh()
  }

  func setLoading(list listLoading: Bool, trend trendLoading: Bool) {
    self.listLoading = listLoading
    self.trendLoading = trendLoading
    summarySlot.setLoading(listLoading)
    list.setLoading(listLoading)
    trend.setLoading(listLoading || trendLoading)
  }

  func refresh() {
    let allRows = model.all.lists.first?.rows ?? []
    let detailScope = selection.flatMap { model.single[$0] }
    let selectedRow = selection.flatMap { id in allRows.first { $0.sessionID == id } }

    if !listLoading {
      summary.apply(
        all: model.all.summary, allRows: allRows, current: detailScope?.summary.current)
      list.apply(allRows: allRows, selectedID: selection)
    }
    trend.setListCollapsed(listCollapsed, totalCount: list.visibleRows.count)
    if !(listLoading || trendLoading) {
      trend.apply(
        row: selectedRow, trend: detailScope?.trend,
        subagents: detailScope?.summary.subagents ?? selectedRow?.subagents ?? 0)
    }
  }
}
