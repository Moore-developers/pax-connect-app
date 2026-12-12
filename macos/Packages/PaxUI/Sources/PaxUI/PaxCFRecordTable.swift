import AppKit

/// Stage-specific metrics, row actions and incremental updates share one virtualized native table.
public final class PaxCFRecordTable: NSView {
  public enum Action: Int, CaseIterable { case routeLatency, latency, download, both, location }
  public struct Row: Equatable {
    public let id: String
    public let values: [String]
    public let captions: [String]
    public let numbers: [Int: Double]
    public let failed: Bool
    public init(
      id: String, values: [String], captions: [String], numbers: [Int: Double], failed: Bool
    ) {
      self.id = id
      self.values = values
      self.captions = captions
      self.numbers = numbers
      self.failed = failed
    }
  }
  public var onSelection: ((Set<String>) -> Void)?
  public var onSelect: ((String) -> Void)?
  public var onSort: ((Int, Bool) -> Void)?
  public var onTest: ((String, Action) -> Void)?
  private var byID: [String: Row] = [:]
  private var ids: [String] = []
  private var configured = ""
  private var selected = ""
  private var emptyMessage = ""
  private var actionsEnabled = false
  private let table: PaxDataTable
  private let configuredTitle: String
  private let actionLabel: String
  private let actionTitles: [Action: String]
  public init(
    columnTitles: (
      ip: String, routeLatency: String, latency: String, download: String, location: String,
      actions: String
    ),
    configuredTitle: String, actionLabel: String, actionTitles: [Action: String]
  ) {
    self.configuredTitle = configuredTitle
    self.actionLabel = actionLabel
    self.actionTitles = actionTitles
    table = PaxDataTable(
      columns: [
        .init(
          columnTitles.ip, width: PaxTheme.Workbench.directionColumn, growth: 2,
          contentLayout: .fill),
        .init(
          columnTitles.routeLatency, width: PaxTheme.Routes.measurementColumn, numeric: true,
          sortable: true, contentLayout: .fill),
        .init(
          columnTitles.latency, width: PaxTheme.Routes.measurementColumn, numeric: true,
          sortable: true, contentLayout: .fill),
        .init(
          columnTitles.download, width: PaxTheme.Routes.measurementColumn, numeric: true,
          sortable: true, contentLayout: .fill),
        .init(
          columnTitles.location, width: PaxTheme.Workbench.directionColumn, sortable: false,
          contentLayout: .fill),
        .init(
          columnTitles.actions, width: PaxTheme.Routes.formLabelWidth, growth: 0,
          alignment: .center,
          sortable: false, contentLayout: .fill),
      ],
      metrics: .init(
        rowHeight: PaxTheme.Table.memberRow, headerHeight: PaxTheme.Table.compactHeader,
        selectionRail: true),
      selection: .multiple, scrollMode: .fixedHeader)
    super.init(frame: .zero)
    table.translatesAutoresizingMaskIntoConstraints = false
    addSubview(table)
    NSLayoutConstraint.activate([
      table.leadingAnchor.constraint(equalTo: leadingAnchor),
      table.trailingAnchor.constraint(equalTo: trailingAnchor),
      table.topAnchor.constraint(equalTo: topAnchor),
      table.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    table.setSortIndicator(column: 1)
    table.onSelect = { [weak self] id in if let id { self?.onSelect?(id) } }
    table.onSelection = { [weak self] ids in self?.onSelection?(ids) }
    table.onSort = { [weak self] column, ascending in self?.onSort?(column, ascending) }
    table.cellProvider = { [weak self] id, column in self?.cell(id, column) }
    table.cellUpdater = { [weak self] view, id, column in
      self?.update(view, id: id, column: column) ?? false
    }
    table.menuForRow = { [weak self] id in self?.menu(id) }
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public func setSort(column: Int, ascending: Bool) {
    table.setSortIndicator(column: column, ascending: ascending)
  }
  public func apply(
    _ rows: [Row], selected: String, configured: String, selectedIPs: Set<String> = [],
    empty: String, actionsEnabled: Bool = false
  ) {
    let values = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
    var changed = Set(rows.filter { byID[$0.id] != $0 }.map(\.id))
    if self.configured != configured { changed.formUnion([self.configured, configured]) }
    if self.actionsEnabled != actionsEnabled { changed.formUnion(values.keys) }
    let newIDs = rows.map(\.id)
    let dataChanged = newIDs != ids || !changed.isEmpty

    self.selected = selected
    emptyMessage = empty
    byID = values
    ids = newIDs
    self.configured = configured
    self.actionsEnabled = actionsEnabled
    table.apply(
      rows: rows.map { .init(id: $0.id, values: $0.values, numericValues: $0.numbers) },
      emptyMessage: empty, selectedID: selected, reloading: dataChanged ? changed : [],
      selectedIDs: selectedIPs.isEmpty ? Set([selected]) : selectedIPs,
      reusingVisibleCells: true)
  }
  private func cell(_ id: String, _ column: Int) -> NSView? {
    let view: NSView =
      column == 5
      ? CFActionCell(label: actionLabel)
      : (1...3).contains(column) ? PaxMetricCell() : CFTextCell(configuredTitle: configuredTitle)
    _ = update(view, id: id, column: column)
    return view
  }
  private func update(_ view: NSView, id: String, column: Int) -> Bool {
    guard let row = byID[id], row.values.indices.contains(column) else { return false }
    let caption = row.captions.indices.contains(column) ? row.captions[column] : "—"
    if let metric = view as? PaxMetricCell {
      metric.apply(value: row.values[column], caption: caption)
      return true
    }
    if let action = view as? CFActionCell {
      action.button.isEnabled = actionsEnabled
      action.openMenu = { [weak self, weak action] in
        guard let action, let menu = self?.menu(id) else { return }
        menu.popUp(
          positioning: nil, at: NSPoint(x: 0, y: action.button.bounds.maxY), in: action.button)
      }
      return true
    }
    guard let text = view as? CFTextCell else { return false }
    text.apply(
      value: row.values[column], caption: caption, configured: column == 0 && id == configured,
      failed: column == 0 && row.failed)
    return true
  }
  private func menu(_ id: String) -> NSMenu? {
    guard onTest != nil, byID[id] != nil else { return nil }
    let menu = NSMenu()
    menu.autoenablesItems = false
    for action in Action.allCases {
      guard let title = actionTitles[action] else { continue }
      let item = NSMenuItem(title: title, action: #selector(test(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = [id, String(action.rawValue)]
      item.isEnabled = actionsEnabled
      menu.addItem(item)
    }
    return menu
  }
  @objc private func test(_ item: NSMenuItem) {
    guard actionsEnabled, let values = item.representedObject as? [String], values.count == 2,
      byID[values[0]] != nil, let number = Int(values[1]), let action = Action(rawValue: number)
    else { return }
    onTest?(values[0], action)
  }
}

/// Flat zero-NSStackView native text cell using O(1) frame layout for 120fps scrolling.
private final class CFTextCell: NSView {
  private let value = PaxText.label("", font: PaxTheme.Typography.label(size: PaxTheme.Table.font))
  private let caption = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let configured: PaxFeatureTag
  override var isFlipped: Bool { true }
  init(configuredTitle: String) {
    configured = PaxFeatureTag(configuredTitle, style: .protocolLabel)
    super.init(frame: .zero)
    value.lineBreakMode = .byTruncatingTail
    value.maximumNumberOfLines = 1
    caption.lineBreakMode = .byTruncatingTail
    caption.maximumNumberOfLines = 1
    addSubview(value)
    addSubview(configured)
    addSubview(caption)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func layout() {
    super.layout()
    let w = bounds.width
    let vh: CGFloat = 17
    let ch: CGFloat = 13
    let gap = PaxTheme.Spacing.xs
    let hasCaption = !caption.isHidden
    let total = hasCaption ? vh + gap + ch : vh
    let top = max(0, floor((bounds.height - total) / 2))
    if configured.isHidden {
      value.frame = NSRect(x: 0, y: top, width: w, height: vh)
    } else {
      let tagSize = configured.intrinsicContentSize
      let tagW = min(tagSize.width, max(0, w * 0.45))
      let valW = max(0, min(value.intrinsicContentSize.width, w - tagW - gap))
      value.frame = NSRect(x: 0, y: top, width: valW, height: vh)
      let tagH = tagSize.height > 0 ? tagSize.height : vh
      configured.frame = NSRect(
        x: valW + gap, y: top + floor((vh - tagH) / 2), width: tagW, height: tagH)
    }
    if hasCaption {
      caption.frame = NSRect(x: 0, y: top + vh + gap, width: w, height: ch)
    }
  }
  func apply(value: String, caption: String, configured: Bool, failed: Bool) {
    if self.value.stringValue != value { self.value.stringValue = value }
    if self.caption.stringValue != caption { self.caption.stringValue = caption }
    self.caption.textColor = failed ? PaxTheme.Color.error : PaxTheme.Color.textSecondary
    let hideCaption = caption.isEmpty
    let hideConfigured = !configured
    if self.caption.isHidden != hideCaption || self.configured.isHidden != hideConfigured {
      self.caption.isHidden = hideCaption
      self.configured.isHidden = hideConfigured
      needsLayout = true
    } else if configured {
      needsLayout = true
    }
    toolTip = value + (hideCaption ? "" : " · " + caption)
  }
}

/// Flat zero-constraint action cell for 120fps scrolling.
private final class CFActionCell: NSView {
  let button = PaxRouteButton("", symbol: "ellipsis", style: .quiet)
  var openMenu: (() -> Void)?
  override var isFlipped: Bool { true }
  init(label: String) {
    super.init(frame: .zero)
    button.target = self
    button.action = #selector(showMenu)
    button.imagePosition = .imageOnly
    button.setAccessibilityLabel(label)
    addSubview(button)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func layout() {
    super.layout()
    let size = button.intrinsicContentSize
    let bw = min(bounds.width, max(24, size.width))
    let bh = min(bounds.height, max(24, size.height))
    button.frame = NSRect(
      x: floor((bounds.width - bw) / 2), y: floor((bounds.height - bh) / 2), width: bw, height: bh)
  }
  @objc private func showMenu() { openMenu?() }
}
