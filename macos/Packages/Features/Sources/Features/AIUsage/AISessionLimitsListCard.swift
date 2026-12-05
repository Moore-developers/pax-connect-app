import AppKit
import PaxCore
import PaxUI

private final class AILimitFlippedDocument: NSView {
  override var isFlipped: Bool { true }
}

/// Left collapsible Master List panel of v6: header + count + collapse toggle, search,
/// 4-state filter tabs (All / Over / Rewrite / Normal), and independently scrollable session cards.
@MainActor final class AILimitListCard {
  enum Filter: Int, CaseIterable {
    case all = 0
    case over = 1
    case rewrite = 2
    case normal = 3
  }

  static let panelWidth: CGFloat = 296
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
  private var rowsByID: [String: AILimitRowView] = [:]
  private var renderedIDs: [String] = []
  private var loading = false

  private let titleLabel: NSTextField
  private let countLabel = PaxText.label(
    "0", font: PaxTheme.Typography.label(size: 12.5), secondary: true)
  private let collapseButton: AILimitSidebarToggle
  private let search = PaxRouteSearchField()
  private let filterTabs: PaxTabs
  private let scroll = NSScrollView()
  private let document = AILimitFlippedDocument()
  private let listStack = NSStackView()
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

    listStack.orientation = .vertical
    listStack.alignment = .leading
    listStack.spacing = 2
    listStack.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 6, right: 0)

    scroll.drawsBackground = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.setContentHuggingPriority(.init(1), for: .vertical)
    scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
    scroll.documentView = document
    document.translatesAutoresizingMaskIntoConstraints = false
    listStack.translatesAutoresizingMaskIntoConstraints = false
    emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(listStack)
    document.addSubview(emptyLabel)
    NSLayoutConstraint.activate([
      document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      listStack.topAnchor.constraint(equalTo: document.topAnchor),
      listStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
      listStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -10),
      listStack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
      emptyLabel.centerXAnchor.constraint(equalTo: scroll.contentView.centerXAnchor),
      emptyLabel.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
    ])

    let header = AIUsageLayout.stack(
      [titleLabel, countLabel, NSView(), collapseButton], vertical: false)
    header.spacing = 6
    let content = AIUsageLayout.stack([header, search, filterTabs, scroll])
    content.spacing = 8
    search.heightAnchor.constraint(equalToConstant: PaxTheme.Control.filterHeight).isActive = true
    filterTabs.heightAnchor.constraint(equalToConstant: PaxTheme.Dashboard.tabHeight).isActive =
      true
    content.setContentHuggingPriority(.defaultLow, for: .vertical)

    let inset: CGFloat = 12
    card = PaxCard(insets: .init(top: inset, left: inset, bottom: inset, right: inset))
    card.contentView = content
    card.heightAnchor.constraint(equalTo: content.heightAnchor, constant: inset * 2).isActive = true

    bodySlot = AILimitLoadingSlot(card, placeholder: placeholder, height: 472)
    view = bodySlot
    view.setAccessibilityIdentifier("ai-session-limits-list")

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
    for item in rowsByID.values { item.invalidateLanguage() }
    renderedIDs = []
  }

  func setLoading(_ loading: Bool) {
    self.loading = loading
    bodySlot.setLoading(loading)
    filterTabs.isEnabled = !loading
  }

  func resetScroll() {
    document.layoutSubtreeIfNeeded()
    scroll.contentView.scroll(to: .zero)
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  /// Filter raw period session rows and reconcile cards cleanly while preserving scroll offset.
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
      for (idx, row) in matched.enumerated() {
        let isSel = row.sessionID == selectedID
        let nextSel = idx + 1 < matched.count && matched[idx + 1].sessionID == selectedID
        rowsByID[row.id]?.apply(
          row, selected: isSel, showDivider: idx < matched.count - 1 && !isSel && !nextSel)
      }
      return
    }
    renderedIDs = desiredIDs
    var retained: [String: AILimitRowView] = [:]
    var desiredViews: [NSView] = []
    for (idx, row) in matched.enumerated() {
      let isSel = row.sessionID == selectedID
      let nextSel = idx + 1 < matched.count && matched[idx + 1].sessionID == selectedID
      let showDivider = idx < matched.count - 1 && !isSel && !nextSel
      let item: AILimitRowView
      if let existing = rowsByID[row.id] {
        item = existing
        item.apply(row, selected: isSel, showDivider: showDivider)
      } else {
        item = AILimitRowView(row: row, interfaceCopy: interfaceCopy)
        item.onSelect = { [weak self] id in self?.onSelect?(id) }
        item.apply(row, selected: isSel, showDivider: showDivider)
      }
      retained[row.id] = item
      desiredViews.append(item)
    }
    rowsByID = retained
    for existing in listStack.arrangedSubviews {
      listStack.removeArrangedSubview(existing)
      existing.removeFromSuperview()
    }
    for item in desiredViews {
      listStack.addArrangedSubview(item)
      item.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
    }
    Task { @MainActor [weak self] in
      self?.resetScroll()
    }
  }

  func scrollToSelected() {
    guard let selectedID,
      let item = rowsByID.values.first(where: { $0.row.sessionID == selectedID })
    else { return }
    document.layoutSubtreeIfNeeded()
    item.scrollToVisible(item.bounds)
  }

  @objc private func collapseClicked() { onCollapse?() }
  @objc private func searchChanged() { onFilterChange?() }
}
