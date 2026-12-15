import AppKit

/// 线路目录的值投影；PaxUI 不解析协议、不测速、不持有运行状态。
public struct PaxRouteTableRow: Equatable {
  public let id: String
  public let name: String
  public let connection: String
  public let certificateWarning: String?
  public let cf: String?
  public let chainLabel: String?
  public let selected: Bool
  public let current: Bool
  public let selectionLabel: String
  public var emphasized: Bool { current || selected }
  public let address: String
  public let addressCaption: String
  public let latency: String
  public let latencyCaption: String
  public var uploadText = "—"
  public var downloadText = "—"
  public var upload: Double = 0
  public var download: Double = 0
  public var usageWarning: String? = nil
  public var usageWarningCritical: Bool = false
  public var newlyImported: Bool = false
  public let speed: String
  public let latencyColor: NSColor
  public init(
    id: String, name: String, connection: String, cf: String? = nil, chainLabel: String? = nil,
    current: Bool = false, selected: Bool = false, selectionLabel: String = "",
    certificateWarning: String? = nil,
    address: String = "未获取", addressCaption: String = "",
    latency: String = "—", latencyCaption: String = "",
    speed: String = "—",
    latencyColor: NSColor = PaxTheme.Color.text
  ) {
    self.id = id
    self.name = name
    self.connection = connection
    self.certificateWarning = certificateWarning
    self.cf = cf
    self.chainLabel = chainLabel
    self.current = current
    self.selected = selected
    self.selectionLabel = selectionLabel
    self.addressCaption = addressCaption
    self.address = address
    self.latency = latency
    self.latencyCaption = latencyCaption
    self.speed = speed
    self.latencyColor = latencyColor
  }
}

/// 线路专用值投影与单元格；表格布局和交互由 PaxDataTable 负责。
public final class PaxRouteTable: NSView {
  public var menuForRow: ((String) -> NSMenu)?
  public var onSort: ((Int, Bool) -> Void)?
  public var onActivate: ((String) -> Void)?
  public var onSelectionChange: ((Set<String>) -> Void)?
  public var onDeleteSelection: (() -> Void)?
  public var onEscapeSelection: (() -> Void)?
  public var onScrollPosition: ((Bool) -> Void)?
  public var selectedIDs: Set<String> { data.selectedRowIDs }
  public var toggleSelectionOnClick: Bool {
    get { data.toggleSelectionOnClick }
    set { data.toggleSelectionOnClick = newValue }
  }
  public func selectAllRows() { data.selectAllRows() }
  public func clearSelection() { data.clearSelection() }
  public var usageContent: ((String) -> NSView?)?
  private let usageReadout = PaxHoverReadout(interactive: true, cardStyle: .routeUsage)
  public func closeUsageReadout() { usageReadout.close() }
  public func canShowUsage(_ id: String) -> Bool {
    row(for: id).map { $0.upload > 0 || $0.download > 0 } ?? false
  }
  private func row(for id: String) -> PaxRouteTableRow? {
    guard let ordinal = rowIndexByID[id], rows.indices.contains(ordinal) else { return nil }
    return rows[ordinal]
  }
  private func usageView(_ id: String) -> NSView? {
    guard canShowUsage(id) else { return nil }
    return usageContent?(id)
  }
  public func showUsageReadout(_ id: String) {
    guard let content = usageView(id) else { return }
    usageReadout.show(content, from: self)
    usageReadout.focus()
  }
  private var rows: [PaxRouteTableRow] = []
  private let data: PaxDataTable
  private let embedded: Bool
  private var initialAppearance = true
  private var latencyHelp = "；延迟 ≤200 ms 绿色，200–500 ms 橙色，>500 ms 红色；历史与未知结果不分级。"
  private var speedHelp = "；正文平均下载速度，使用十进制字节率。"
  public init(embedded: Bool = false) {
    self.embedded = embedded
    let c = PaxTheme.Routes.self
    let titles = ["", "线路", "线路特性", "出口地址", "延迟", "下载速度", "今日流量"]
    let symbols: [String?] = [
      nil, "point.3.connected.trianglepath.dotted", "tag", "globe", "timer", "arrow.down",
      "arrow.up.arrow.down",
    ]
    let widths = [
      c.ordinalWidth, c.nameMinimum, c.featureWidth, c.valueWidth, c.valueWidth, c.valueWidth,
      PaxTheme.UsageReadout.trafficColumn,
    ]
    data = PaxDataTable(
      columns: titles.enumerated().map { index, title in
        .init(
          title, width: widths[index],
          growth: index < c.columnShares.count ? c.columnShares[index] : 0.20,
          alignment: index == 1 || index == 2 ? .left : .center,
          symbol: symbols[index], inset: index == 0 ? 0 : PaxTheme.Table.inset,
          sortable: index > 0 && index < 6)
      }, metrics: .init(rounded: false), selection: .multiple,
      scrollMode: embedded ? .page : .fixedHeader)
    super.init(frame: .zero)
    data.setTableIdentifier("routes-table")
    data.contextOnReturn = true
    data.onScrollPosition = { [weak self] in self?.onScrollPosition?($0) }
    data.onActivate = { [weak self] id in self?.onActivate?(id) }
    data.onSelection = { [weak self] ids in self?.onSelectionChange?(ids) }
    data.onDeleteSelection = { [weak self] in self?.onDeleteSelection?() }
    data.onEscapeSelection = { [weak self] in self?.onEscapeSelection?() }
    data.cellProvider = { [weak self] id, column in self?.cell(id: id, index: column) }
    data.cellUpdater = { [weak self] existing, id, column in
      guard let self, let ordinal = self.rowIndexByID[id], self.rows.indices.contains(ordinal)
      else { return false }
      let item = self.rows[ordinal]
      if column == 6 {
        guard let host = existing as? PaxHoverReadoutHost,
          host.accessibilityIdentifier() == "route-usage-" + id,
          self.canShowUsage(id),
          let transfer = host.subviews.first
        else { return false }
        host.setAccessibilityLabel(self.usageLabel(item))
        return PaxDataTable.updateContent(transfer, content: self.usageCell(item))
      }
      if let metric = existing as? PaxRouteValueCell {
        self.applyRouteValueCell(metric, item: item, ordinal: ordinal, column: column)
        return true
      }
      return false
    }
    data.rowAppearance = { [weak self] id in
      self?.row(for: id)?.emphasized == true ? .current : .normal
    }
    data.menuForRow = { [weak self] id in self?.menuForRow?(id) }
    data.onSort = { [weak self] column, ascending in self?.onSort?(column, ascending) }
    data.translatesAutoresizingMaskIntoConstraints = false
    addSubview(data)
    NSLayoutConstraint.activate([
      data.leadingAnchor.constraint(equalTo: leadingAnchor),
      data.trailingAnchor.constraint(equalTo: trailingAnchor),
      data.topAnchor.constraint(equalTo: topAnchor),
      data.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public func applyColumnTitles(_ titles: [String], emptyText: String) {
    for (index, title) in titles.enumerated() { data.setColumnTitle(title, at: index) }
    data.setEmptyText(emptyText)
  }
  public func applyAccessibilityCopy(table: String, latencyHelp: String, speedHelp: String) {
    data.setTableAccessibilityLabel(table)
    guard self.latencyHelp != latencyHelp || self.speedHelp != speedHelp else { return }
    self.latencyHelp = latencyHelp
    self.speedHelp = speedHelp
    data.refreshVisibleCopy()
  }
  public override var intrinsicContentSize: NSSize {
    embedded ? data.intrinsicContentSize : super.intrinsicContentSize
  }
  public func showFirstRowIfNeeded() {
    guard initialAppearance else { return }
    initialAppearance = false
    layoutSubtreeIfNeeded()
    data.revealFirstRow()
  }
  public func apply(_ rows: [PaxRouteTableRow], resetScroll: Bool = false) {
    guard self.rows != rows || resetScroll else { return }
    let previous = Dictionary(
      uniqueKeysWithValues: self.rows.enumerated().map { ($0.element.id, $0.offset) })
    var changed: Set<String> = []
    var usageChanges: [String: IndexSet] = [:]
    for (index, row) in rows.enumerated() {
      guard let oldIndex = previous[row.id], oldIndex == index else {
        changed.insert(row.id)
        continue
      }
      var old = self.rows[oldIndex]
      guard old != row else { continue }
      old.upload = row.upload
      old.download = row.download
      old.uploadText = row.uploadText
      old.downloadText = row.downloadText
      old.usageWarning = row.usageWarning
      old.usageWarningCritical = row.usageWarningCritical
      if old == row {
        usageChanges[row.id] = IndexSet(integer: 6)
      } else {
        changed.insert(row.id)
      }
    }
    self.rows = rows
    self.rowIndexByID = Dictionary(
      rows.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { _, latest in latest })
    data.apply(
      rows: rows.map { .init(id: $0.id, values: []) }, emptyMessage: "", reloading: changed,
      reusingVisibleCells: true)
    data.updateCells(usageChanges)
    if resetScroll {
      layoutSubtreeIfNeeded()
      data.scrollToTop()
    }
  }
  public func reveal(_ id: String) {
    data.apply(rows: rows.map { .init(id: $0.id, values: []) }, selectedID: id, reloading: [])
    _ = data.revealRow(id)
  }
  public func setSortIndicator(column: Int?, ascending: Bool = true) {
    data.setSortIndicator(column: column, ascending: ascending)
  }
  private var rowIndexByID: [String: Int] = [:]
  private func cell(id: String, index: Int) -> NSView? {
    guard let ordinal = rowIndexByID[id], ordinal < rows.count else { return nil }
    let item = rows[ordinal]
    let content: NSView
    if index == 6 {
      let transfer = usageCell(item)
      guard canShowUsage(id) else { return transfer }
      let reusable = PaxDataTable.reusableContent(transfer)
      let host = PaxHoverReadoutHost(reusable, readout: usageReadout) { [weak self] in
        self?.usageView(id)
      }
      host.setAccessibilityIdentifier("route-usage-" + id)
      host.setAccessibilityElement(true)
      host.setAccessibilityRole(.button)
      host.setAccessibilityLabel(usageLabel(item))
      return host
    } else if index == 1 {
      let title = PaxText.label(
        item.name,
        font: PaxTheme.Typography.label(
          size: PaxTheme.Routes.nameFont, weight: item.emphasized ? .semibold : .medium))
      title.lineBreakMode = .byTruncatingTail
      title.maximumNumberOfLines = 1
      title.textColor = item.emphasized ? PaxTheme.Routes.selectedBlue : PaxTheme.Routes.text
      let name = NSStackView(views: [title])
      name.spacing = PaxTheme.Spacing.xs
      if item.emphasized {
        name.insertArrangedSubview(
          PaxFeatureTag(item.selectionLabel, symbol: "checkmark", tone: .blue, style: .current),
          at: 0)
      }
      if item.newlyImported {
        name.addArrangedSubview(PaxFeatureTag("NEW", symbol: "sparkles", tone: .blue))
      }
      let meta = PaxText.label(
        item.connection, font: PaxTheme.Typography.caption(), secondary: true)
      let metaRow = NSStackView(views: [meta])
      metaRow.orientation = .horizontal
      metaRow.alignment = .centerY
      metaRow.spacing = PaxTheme.Spacing.xs
      if let warning = item.certificateWarning {
        metaRow.addArrangedSubview(
          PaxFeatureTag(warning, symbol: "exclamationmark.shield", tone: .warning))
      }
      meta.lineBreakMode = .byTruncatingTail
      meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let stack = NSStackView(views: [name, metaRow])
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = PaxTheme.Spacing.xs
      name.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      metaRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      content = stack
    } else if index == 2 {
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = PaxTheme.Spacing.xs
      if let cf = item.cf {
        stack.addArrangedSubview(PaxFeatureTag(cf, symbol: "cloud", tone: .blue))
      }
      if let chainLabel = item.chainLabel {
        stack.addArrangedSubview(PaxFeatureTag(chainLabel, symbol: "network", tone: .purple))
      }
      content = stack
    } else {
      let cell = PaxRouteValueCell()
      applyRouteValueCell(cell, item: item, ordinal: ordinal, column: index)
      content = cell
    }
    content.setAccessibilityLabel(
      [
        item.name, item.connection, item.certificateWarning ?? "", item.selectionLabel,
        item.latency, item.speed,
      ].filter {
        !$0.isEmpty
      }.joined(separator: " · "))
    return content
  }

  private func applyRouteValueCell(
    _ cell: PaxRouteValueCell, item: PaxRouteTableRow, ordinal: Int, column: Int
  ) {
    let text: String
    let caption: String
    let font: NSFont
    let color: NSColor
    let tip: String?
    switch column {
    case 0:
      text = String(ordinal + 1)
      caption = ""
      font = PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont)
      color = item.emphasized ? PaxTheme.Routes.selectedBlue : PaxTheme.Routes.muted
      tip = nil
    case 3:
      text = item.address
      caption = item.addressCaption
      font = caption.isEmpty
        ? PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont)
        : PaxTheme.Typography.tableValue
      color = PaxTheme.Routes.text
      tip = caption.isEmpty ? nil : text + " · " + caption
    case 4:
      text = item.latency
      caption = item.latencyCaption
      font = PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont)
      color = item.latencyColor
      tip = caption.isEmpty ? text + latencyHelp : text + " · " + caption
    default:
      text = item.speed
      caption = ""
      font = PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont)
      color = PaxTheme.Routes.text
      tip = text + speedHelp
    }
    cell.apply(text: text, caption: caption, font: font, color: color, toolTip: tip)
  }

  private func usageLabel(_ item: PaxRouteTableRow) -> String {
    let base = item.name + " · " + item.uploadText + " / " + item.downloadText
    guard let warning = item.usageWarning, !warning.isEmpty else { return base }
    return base + " · " + warning
  }

  private func usageCell(_ item: PaxRouteTableRow) -> NSView {
    let transfer = PaxTrafficCells.transfer(
      uploadText: item.uploadText,
      downloadText: item.downloadText, upload: item.upload, download: item.download,
      note: item.usageWarning, stacksWhenNarrow: true)
    let stack = NSStackView(views: [transfer])
    stack.orientation = .vertical
    stack.spacing = PaxTheme.Spacing.xs
    transfer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    transfer.heightAnchor.constraint(equalToConstant: PaxTheme.Table.row / 2).isActive = true
    if let warning = item.usageWarning {
      let label = PaxText.label(warning, font: PaxTheme.Typography.caption())
      label.textColor = item.usageWarningCritical ? PaxTheme.Color.error : PaxTheme.Color.warning
      stack.addArrangedSubview(label)
    }
    return stack
  }
}

/// Zero-constraint reusable value+caption cell for PaxRouteTable columns 0, 3, 4, 5.
private final class PaxRouteValueCell: NSView {
  private let value = PaxText.label("", font: PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont))
  private let caption = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    let vh = ceil(value.fittingSize.height)
    if caption.isHidden {
      return NSSize(width: NSView.noIntrinsicMetric, height: max(20, vh))
    }
    let ch = ceil(caption.fittingSize.height)
    return NSSize(width: NSView.noIntrinsicMetric, height: max(34, vh + PaxTheme.Spacing.xs + ch))
  }
  init() {
    super.init(frame: .zero)
    for label in [value, caption] {
      label.alignment = .center
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      addSubview(label)
    }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func layout() {
    super.layout()
    let w = bounds.width
    let vh = max(16, ceil(value.fittingSize.height))
    if caption.isHidden {
      value.frame = NSRect(x: 0, y: max(0, floor((bounds.height - vh) / 2)), width: w, height: vh)
    } else {
      let ch = max(13, ceil(caption.fittingSize.height))
      let gap = PaxTheme.Spacing.xs
      let total = vh + gap + ch
      let top = max(0, floor((bounds.height - total) / 2))
      value.frame = NSRect(x: 0, y: top, width: w, height: vh)
      caption.frame = NSRect(x: 0, y: top + vh + gap, width: w, height: ch)
    }
  }
  func apply(text: String, caption: String, font: NSFont, color: NSColor, toolTip: String?) {
    var metricsChanged = false
    if value.stringValue != text {
      value.stringValue = text
      metricsChanged = true
    }
    if value.font != font {
      value.font = font
      metricsChanged = true
    }
    if value.textColor != color { value.textColor = color }
    if self.caption.stringValue != caption {
      self.caption.stringValue = caption
      metricsChanged = true
    }
    let hideCaption = caption.isEmpty
    if self.caption.isHidden != hideCaption {
      self.caption.isHidden = hideCaption
      metricsChanged = true
    }
    if metricsChanged {
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
    self.toolTip = toolTip
  }
}
