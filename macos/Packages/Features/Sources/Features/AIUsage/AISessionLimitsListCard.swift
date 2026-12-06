import AppKit
import PaxCore
import PaxUI

/// Left collapsible Master List panel of v6: header + count + collapse toggle, search,
/// 4-state filter tabs (All / Over / Rewrite / Normal), and virtualized NSTableView session cards.
@MainActor final class AILimitListCard: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  enum Filter: Int, CaseIterable {
    case all = 0
    case over = 1
    case rewrite = 2
    case normal = 3
  }

  static let panelWidth: CGFloat = 296
  private static let cellID = NSUserInterfaceItemIdentifier("ai-limit-session-row")
  private static let columnID = NSUserInterfaceItemIdentifier("session")
  let interfaceCopy: InterfaceCopyBindings
  var context: PresentationContext { interfaceCopy.context }

  let view: NSView
  let loadingStatus = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  var onSelect: ((String) -> Void)?
  var onCollapse: (() -> Void)?
  var onFilterChange: (() -> Void)?

  private(set) var visibleRows: [AILimitListRow] = []
  private var filter: Filter = .all
  private var selectedID: String?
  private var renderedIDs: [String] = []
  private var loading = false

  private let titleLabel: NSTextField
  private let countLabel = PaxText.label(
    "0", font: PaxTheme.Typography.label(size: 12.5), secondary: true)
  private let collapseButton: AILimitSidebarToggle
  private let search = PaxRouteSearchField()
  private let filterTabs: PaxTabs
  private let scroll = NSScrollView()
  private let table = NSTableView()
  private let emptyLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let card: PaxCard
  private let placeholder = AIUsageLayout.card(NSView())
  private var bodySlot: AILimitLoadingSlot

  init(interfaceCopy: InterfaceCopyBindings = InterfaceCopyBindings()) {
    self.interfaceCopy = interfaceCopy
    let context = interfaceCopy.context

    titleLabel = PaxText.label(
      context.text("session_limits.v6.list.title"),
      font: PaxTheme.Typography.label(size: 13.5, weight: .medium))
    collapseButton = AILimitSidebarToggle(
      tooltip: context.text("session_limits.v6.list.collapse"), target: nil, action: nil)
    collapseButton.setAccessibilityIdentifier("ai-session-list-collapse")

    filterTabs = PaxTabs(Self.filterLabels(context))
    filterTabs.setAccessibilityIdentifier("ai-session-list-filter")

    loadingStatus.stringValue = context.text("session_limits.c4de4ad42c")
    loadingStatus.isHidden = true
    loadingStatus.setAccessibilityIdentifier("ai-session-loading")

    search.placeholderString = context.text("session_limits.v6.list.search")
    search.setAccessibilityLabel(context.text("session_limits.v6.list.search"))
    search.setAccessibilityIdentifier("ai-session-list-search")
    search.sendsSearchStringImmediately = true

    let column = NSTableColumn(identifier: Self.columnID)
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.backgroundColor = .clear
    table.intercellSpacing = NSSize(width: 0, height: 2)
    table.rowHeight = 70
    table.usesAutomaticRowHeights = false
    table.selectionHighlightStyle = .none
    table.style = .plain
    table.focusRingType = .none
    table.allowsEmptySelection = true
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

    scroll.drawsBackground = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets(top: 2, left: 0, bottom: 6, right: 0)
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.setContentHuggingPriority(.init(1), for: .vertical)
    scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
    scroll.documentView = table

    let listContainer = NSView()
    listContainer.setContentHuggingPriority(.init(1), for: .vertical)
    listContainer.setContentCompressionResistancePriority(.init(1), for: .vertical)
    scroll.translatesAutoresizingMaskIntoConstraints = false
    emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    listContainer.addSubview(scroll)
    listContainer.addSubview(emptyLabel)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: listContainer.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor),
      emptyLabel.centerXAnchor.constraint(equalTo: listContainer.centerXAnchor),
      emptyLabel.topAnchor.constraint(equalTo: listContainer.topAnchor, constant: 24),
    ])

    let header = AIUsageLayout.stack(
      [titleLabel, countLabel, NSView(), collapseButton], vertical: false)
    header.spacing = 6
    let content = AIUsageLayout.stack([header, search, filterTabs, listContainer])
    content.spacing = 8
    search.heightAnchor.constraint(equalToConstant: PaxTheme.Control.filterHeight).isActive = true
    filterTabs.heightAnchor.constraint(equalToConstant: PaxTheme.Dashboard.tabHeight).isActive =
      true
    content.setContentHuggingPriority(.defaultLow, for: .vertical)

    let inset: CGFloat = 12
    card = PaxCard(insets: .init(top: inset, left: inset, bottom: inset, right: inset))
    card.contentView = content
    content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -inset).isActive = true

    bodySlot = AILimitLoadingSlot(card, placeholder: placeholder, height: 360, fillsHeight: true)
    view = bodySlot
    view.setAccessibilityIdentifier("ai-session-limits-list")

    super.init()
    table.dataSource = self
    table.delegate = self

    collapseButton.target = self
    collapseButton.action = #selector(collapseClicked)
    search.target = self
    search.action = #selector(searchChanged)
    filterTabs.onSelect = { [weak self] index in
      guard let self, let picked = Filter(rawValue: index) else { return }
      self.filter = picked
      self.onFilterChange?()
    }
  }

  private static func filterLabels(_ context: PresentationContext) -> [String] {
    [
      context.text("session_limits.v6.list.filter.all"),
      context.text("session_limits.v6.list.filter.over"),
      context.text("session_limits.v6.list.filter.rewrite"),
      context.text("session_limits.v6.list.filter.normal"),
    ]
  }

  func invalidateLanguage() {
    titleLabel.stringValue = context.text("session_limits.v6.list.title")
    let collapseTip = context.text("session_limits.v6.list.collapse")
    collapseButton.toolTip = collapseTip
    collapseButton.setAccessibilityLabel(collapseTip)
    loadingStatus.stringValue = context.text("session_limits.c4de4ad42c")
    search.placeholderString = context.text("session_limits.v6.list.search")
    search.setAccessibilityLabel(context.text("session_limits.v6.list.search"))
    filterTabs.apply(labels: Self.filterLabels(context))
    let range = table.rows(in: table.visibleRect)
    if range.length > 0 {
      for idx in range.location..<(range.location + range.length) {
        if let cell = table.view(atColumn: 0, row: idx, makeIfNecessary: false) as? AILimitRowView {
          cell.invalidateLanguage()
        }
      }
    }
    renderedIDs = []
  }

  func setLoading(_ loading: Bool) {
    self.loading = loading
    bodySlot.setLoading(loading)
    filterTabs.isEnabled = !loading
  }

  func resetScroll() {
    scroll.contentView.scroll(to: .zero)
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  /// Filter raw period session rows and update only visible NSTableView cells in O(1).
  func apply(allRows: [AILimitListRow], selectedID: String?) {
    self.selectedID = selectedID
    let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let matched = allRows.filter { row in
      let matchesFilter: Bool =
        switch filter {
        case .all: true
        case .over: row.status == .over
        case .rewrite: row.status == .rewrite
        case .normal: row.status == .normal
        }
      guard matchesFilter else { return false }
      guard !query.isEmpty else { return true }
      return row.title.localizedStandardContains(query)
        || row.model.localizedStandardContains(query)
        || (row.sessionID ?? row.id).localizedCaseInsensitiveContains(query)
    }
    visibleRows = matched
    countLabel.stringValue =
      matched.count == allRows.count ? "\(allRows.count)" : "\(matched.count)/\(allRows.count)"
    emptyLabel.stringValue = context.text("session_limits.v6.list.empty")
    emptyLabel.isHidden = !matched.isEmpty

    let desiredIDs = matched.map(\.id)
    if desiredIDs == renderedIDs {
      let range = table.rows(in: table.visibleRect)
      if range.length > 0 {
        for idx in range.location..<(range.location + range.length) where idx < matched.count {
          if let cell = table.view(atColumn: 0, row: idx, makeIfNecessary: false) as? AILimitRowView
          {
            configure(cell, at: idx)
          }
        }
      }
      return
    }
    renderedIDs = desiredIDs
    table.reloadData()
    resetScroll()
  }

  func scrollToSelected() {
    guard let selectedID,
      let idx = visibleRows.firstIndex(where: { $0.sessionID == selectedID })
    else { return }
    table.scrollRowToVisible(idx)
  }

  private func configure(_ cell: AILimitRowView, at idx: Int) {
    let row = visibleRows[idx]
    let isSel = row.sessionID == selectedID
    let nextSel = idx + 1 < visibleRows.count && visibleRows[idx + 1].sessionID == selectedID
    cell.apply(row, selected: isSel, showDivider: idx < visibleRows.count - 1 && !isSel && !nextSel)
  }

  // MARK: NSTableViewDataSource & NSTableViewDelegate

  func numberOfRows(in tableView: NSTableView) -> Int {
    visibleRows.count
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row idx: Int)
    -> NSView?
  {
    guard idx >= 0, idx < visibleRows.count else { return nil }
    let cell: AILimitRowView
    if let reused = tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? AILimitRowView {
      cell = reused
    } else {
      cell = AILimitRowView(row: visibleRows[idx], interfaceCopy: interfaceCopy)
      cell.identifier = Self.cellID
      cell.onSelect = { [weak self] id in self?.onSelect?(id) }
    }
    configure(cell, at: idx)
    return cell
  }

  @objc private func collapseClicked() { onCollapse?() }
  @objc private func searchChanged() { onFilterChange?() }
}
