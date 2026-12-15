import AppKit
import PaxCore
import PaxUI

private final class FlippedGroupDocumentView: NSView {
  override var isFlipped: Bool { true }
}

/// 线路页「全部」Tab 的分组卡片流：每个订阅来源、自定义分组、本地默认线路各自一张独立圆角 `PaxCard`。
@MainActor
final class RouteGroupedCardsView: NSView {
  struct Section {
    let id: String
    let title: String
    let symbol: String
    let count: Int
    let subscription: SubscriptionSummary?
    let rows: [PaxRouteTableRow]
  }

  var menuForRow: ((String) -> NSMenu)?
  var onSort: ((Int, Bool) -> Void)?
  var onActivate: ((String) -> Void)?
  var onSelectionChange: ((Set<String>) -> Void)?
  var onDeleteSelection: (() -> Void)?
  var onEscapeSelection: (() -> Void)?
  var usageContent: ((String) -> NSView?)?
  var onRefreshSubscription: ((String) -> Void)?

  var toggleSelectionOnClick = false {
    didSet {
      for holder in holders.values { holder.table.toggleSelectionOnClick = toggleSelectionOnClick }
    }
  }

  @MainActor
  private final class CardHolder {
    let id: String
    let card: PaxCard
    let iconView = NSImageView()
    let titleLabel = PaxText.label("", font: NSFont.systemFont(ofSize: 13.5, weight: .semibold))
    let countLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
    let barTrack = NSView()
    let barFill = NSView()
    let quotaLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
    let refreshBtn = PaxRouteButton("刷新", symbol: "arrow.clockwise", style: .quiet)
    let table = PaxRouteTable(embedded: true)
    var tableHeight: NSLayoutConstraint?
    var barFillWidth: NSLayoutConstraint?
    var onRefresh: (() -> Void)?

    init(id: String) {
      self.id = id
      card = PaxCard(insets: NSEdgeInsets(), style: .routesList)
      barTrack.wantsLayer = true
      barTrack.layer?.cornerRadius = 2.5
      barTrack.layer?.backgroundColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.18).cgColor
      barTrack.translatesAutoresizingMaskIntoConstraints = false
      barFill.wantsLayer = true
      barFill.layer?.cornerRadius = 2.5
      barFill.translatesAutoresizingMaskIntoConstraints = false
      barTrack.addSubview(barFill)
      let fw = barFill.widthAnchor.constraint(equalToConstant: 0)
      barFillWidth = fw
      NSLayoutConstraint.activate([
        barTrack.widthAnchor.constraint(equalToConstant: 56),
        barTrack.heightAnchor.constraint(equalToConstant: 5),
        barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
        barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
        barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
        fw,
      ])

      iconView.translatesAutoresizingMaskIntoConstraints = false
      iconView.contentTintColor = .secondaryLabelColor
      quotaLabel.lineBreakMode = .byTruncatingTail
      refreshBtn.target = self
      refreshBtn.action = #selector(refreshClicked)

      let leftGroup = NSStackView(views: [iconView, titleLabel, countLabel])
      leftGroup.orientation = .horizontal
      leftGroup.alignment = .centerY
      leftGroup.spacing = 6

      let rightGroup = NSStackView(views: [barTrack, quotaLabel, refreshBtn])
      rightGroup.orientation = .horizontal
      rightGroup.alignment = .centerY
      rightGroup.spacing = 8

      let headerRow = NSStackView(views: [leftGroup, NSView(), rightGroup])
      headerRow.orientation = .horizontal
      headerRow.alignment = .centerY
      headerRow.spacing = 10
      headerRow.translatesAutoresizingMaskIntoConstraints = false

      let headerHost = NSView()
      headerHost.translatesAutoresizingMaskIntoConstraints = false
      headerHost.addSubview(headerRow)

      let sep = NSBox()
      sep.boxType = .separator
      sep.translatesAutoresizingMaskIntoConstraints = false

      table.translatesAutoresizingMaskIntoConstraints = false
      let th = table.heightAnchor.constraint(equalToConstant: PaxTheme.Routes.headerHeight + PaxTheme.Routes.rowHeight)
      tableHeight = th

      let container = NSStackView(views: [headerHost, sep, table])
      container.orientation = .vertical
      container.alignment = .leading
      container.spacing = 0
      container.translatesAutoresizingMaskIntoConstraints = false

      NSLayoutConstraint.activate([
        headerHost.heightAnchor.constraint(equalToConstant: 50),
        headerRow.centerYAnchor.constraint(equalTo: headerHost.centerYAnchor),
        headerRow.leadingAnchor.constraint(equalTo: headerHost.leadingAnchor, constant: 14),
        headerRow.trailingAnchor.constraint(equalTo: headerHost.trailingAnchor, constant: -14),
        headerHost.widthAnchor.constraint(equalTo: container.widthAnchor),
        sep.widthAnchor.constraint(equalTo: container.widthAnchor),
        table.widthAnchor.constraint(equalTo: container.widthAnchor),
        th,
      ])
      card.contentView = container
    }

    @objc private func refreshClicked() { onRefresh?() }
  }

  private let scrollView = NSScrollView()
  private let docView = FlippedGroupDocumentView()
  private let stack = NSStackView()
  private var holders: [String: CardHolder] = [:]
  private var orderedIDs: [String] = []
  private var columnTitles: [String] = []
  private var emptyText = ""
  private var tableAx = ""
  private var latencyHelp = ""
  private var speedHelp = ""
  private var sortColumn: Int?
  private var sortAscending = true
  private var selectionBySection: [String: Set<String>] = [:]

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.translatesAutoresizingMaskIntoConstraints = false

    docView.translatesAutoresizingMaskIntoConstraints = false
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    docView.addSubview(stack)
    scrollView.documentView = docView
    addSubview(scrollView)

    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
      docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
      docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
      docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
      stack.topAnchor.constraint(equalTo: docView.topAnchor),
      stack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -8),
      stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func closeUsageReadout() {
    for holder in holders.values { holder.table.closeUsageReadout() }
  }

  func selectAllRows() {
    for holder in holders.values { holder.table.selectAllRows() }
  }

  func clearSelection() {
    selectionBySection.removeAll()
    for holder in holders.values { holder.table.clearSelection() }
  }

  func applyColumnTitles(_ titles: [String], emptyText: String) {
    columnTitles = titles
    self.emptyText = emptyText
    for holder in holders.values { holder.table.applyColumnTitles(titles, emptyText: emptyText) }
  }

  func applyAccessibilityCopy(table: String, latencyHelp: String, speedHelp: String) {
    tableAx = table
    self.latencyHelp = latencyHelp
    self.speedHelp = speedHelp
    for holder in holders.values {
      holder.table.applyAccessibilityCopy(table: table, latencyHelp: latencyHelp, speedHelp: speedHelp)
    }
  }

  func setSortIndicator(column: Int?, ascending: Bool) {
    sortColumn = column
    sortAscending = ascending
    for holder in holders.values { holder.table.setSortIndicator(column: column, ascending: ascending) }
  }

  func apply(_ sections: [Section], context: PresentationContext) {
    let isEN = context.language == .english
    let nextIDs = sections.map(\.id)
    let nextSet = Set(nextIDs)
    for id in Array(holders.keys) where !nextSet.contains(id) {
      if let removed = holders.removeValue(forKey: id) {
        stack.removeArrangedSubview(removed.card)
        removed.card.removeFromSuperview()
      }
      selectionBySection.removeValue(forKey: id)
    }

    if nextIDs != orderedIDs {
      for view in stack.arrangedSubviews {
        stack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      for sec in sections {
        let holder = holderFor(sec.id)
        stack.addArrangedSubview(holder.card)
        holder.card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }
      orderedIDs = nextIDs
    }

    for sec in sections {
      let holder = holderFor(sec.id)
      holder.iconView.image = PaxRouteIcon.image(sec.symbol, size: 13)
      holder.titleLabel.stringValue = sec.title
      holder.countLabel.stringValue = isEN ? "\(sec.count)" : "\(sec.count) 条"

      if let sub = sec.subscription {
        let q = RouteSubscriptionQuotaBar.quotaSummary(for: sub, context: context)
        holder.quotaLabel.stringValue = q.text
        holder.quotaLabel.isHidden = q.text.isEmpty
        holder.barTrack.isHidden = !q.showsBar
        holder.barFill.layer?.backgroundColor = q.tone.cgColor
        holder.barFillWidth?.constant = max(q.fraction > 0 ? 3 : 0, round(56 * CGFloat(q.fraction)))
        holder.refreshBtn.isHidden = false
        holder.refreshBtn.title = isEN ? "Refresh" : "刷新"
        holder.onRefresh = { [weak self] in self?.onRefreshSubscription?(sec.id) }
      } else {
        holder.quotaLabel.isHidden = true
        holder.barTrack.isHidden = true
        holder.refreshBtn.isHidden = true
        holder.onRefresh = nil
      }

      holder.table.apply(sec.rows, resetScroll: false)
      let rowCount = max(1, sec.rows.count)
      holder.tableHeight?.constant =
        PaxTheme.Routes.headerHeight + CGFloat(rowCount) * PaxTheme.Routes.rowHeight
    }
  }

  private func holderFor(_ id: String) -> CardHolder {
    if let existing = holders[id] { return existing }
    let holder = CardHolder(id: id)
    holder.table.toggleSelectionOnClick = toggleSelectionOnClick
    if !columnTitles.isEmpty {
      holder.table.applyColumnTitles(columnTitles, emptyText: emptyText)
    }
    if !tableAx.isEmpty {
      holder.table.applyAccessibilityCopy(
        table: tableAx, latencyHelp: latencyHelp, speedHelp: speedHelp)
    }
    holder.table.setSortIndicator(column: sortColumn, ascending: sortAscending)
    holder.table.menuForRow = { [weak self] rowID in self?.menuForRow?(rowID) ?? NSMenu() }
    holder.table.onSort = { [weak self] col, asc in self?.onSort?(col, asc) }
    holder.table.onActivate = { [weak self] rowID in self?.onActivate?(rowID) }
    holder.table.usageContent = { [weak self] rowID in self?.usageContent?(rowID) }
    holder.table.onDeleteSelection = { [weak self] in self?.onDeleteSelection?() }
    holder.table.onEscapeSelection = { [weak self] in self?.onEscapeSelection?() }
    holder.table.onSelectionChange = { [weak self] ids in
      guard let self else { return }
      self.selectionBySection[id] = ids
      let merged = self.selectionBySection.values.reduce(into: Set<String>()) { $0.formUnion($1) }
      self.onSelectionChange?(merged)
    }
    holders[id] = holder
    return holder
  }
}
