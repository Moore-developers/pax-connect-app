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
  public var ipBadges: [PaxRouteFeatureBadge] = []
  public var featureTooltip: String?
  public var groupBadges: [String] = []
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
  public struct SectionHeader: Equatable {
    public let id: String
    public let title: String
    public let symbol: String
    public let countText: String
    public let quotaText: String
    public let showsBar: Bool
    public let barFraction: Double
    public let barTone: NSColor
    public let showsRefresh: Bool
    public let refreshTitle: String
    public let showsMenu: Bool
    public let menuAccessibilityLabel: String
    public init(
      id: String, title: String, symbol: String, countText: String,
      quotaText: String = "", showsBar: Bool = false, barFraction: Double = 0,
      barTone: NSColor = PaxTheme.Color.healthy, showsRefresh: Bool = false,
      refreshTitle: String = "", showsMenu: Bool = false, menuAccessibilityLabel: String = ""
    ) {
      self.id = id
      self.title = title
      self.symbol = symbol
      self.countText = countText
      self.quotaText = quotaText
      self.showsBar = showsBar
      self.barFraction = barFraction
      self.barTone = barTone
      self.showsRefresh = showsRefresh
      self.refreshTitle = refreshTitle
      self.showsMenu = showsMenu
      self.menuAccessibilityLabel = menuAccessibilityLabel
    }
  }
  public struct GroupedSection: Equatable {
    public let header: SectionHeader
    public let rows: [PaxRouteTableRow]
    public init(header: SectionHeader, rows: [PaxRouteTableRow]) {
      self.header = header
      self.rows = rows
    }
  }

  static let sectionPrefix = "__pax_sec__:"
  public var rowProvider: ((String) -> PaxRouteTableRow?)?
  public var onRefreshSection: ((String, NSView) -> Void)?
  public var onSectionMenu: ((String, NSView) -> Void)?
  public var menuForRow: ((String) -> NSMenu)?
  public var onSort: ((Int, Bool) -> Void)?
  public var onActivate: ((String) -> Void)?
  public var onSelectionChange: ((Set<String>) -> Void)?
  public var onDeleteSelection: (() -> Void)?
  public var onEscapeSelection: (() -> Void)?
  public var onScrollPosition: ((Bool) -> Void)?
  public var selectedIDs: Set<String> {
    data.selectedRowIDs.filter { !$0.hasPrefix(Self.sectionPrefix) }
  }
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
  func row(for id: String) -> PaxRouteTableRow? {
    if virtualMode {
      if let cached = visibleRowCache[id] { return cached }
      if let provided = rowProvider?(Self.canonicalRouteID(id)) {
        visibleRowCache[id] = provided
        return provided
      }
      return nil
    }
    guard let ordinal = rowIndexByID[id], rows.indices.contains(ordinal) else { return nil }
    return rows[ordinal]
  }
  private func usageView(_ id: String) -> NSView? {
    let rid = Self.canonicalRouteID(id)
    guard canShowUsage(rid) else { return nil }
    return usageContent?(rid)
  }
  public func showUsageReadout(_ id: String) {
    guard let content = usageView(id) else { return }
    usageReadout.show(content, from: self)
    usageReadout.focus()
  }
  var rows: [PaxRouteTableRow] = []
  var virtualMode = false
  var virtualIDs: [String] = []
  var virtualSections: [VirtualGroupedSection] = []
  var visibleRowCache: [String: PaxRouteTableRow] = [:]
  var sectionHeadersByRowID: [String: SectionHeader] = [:]
  var displayOrdinalByRowID: [String: Int] = [:]
  var groupedSections: [GroupedSection] = []
  var isGroupedMode = false
  let data: PaxDataTable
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
    data.onActivate = { [weak self] id in
      guard !id.hasPrefix(Self.sectionPrefix) else { return }
      self?.onActivate?(Self.canonicalRouteID(id))
    }
    data.onSelection = { [weak self] ids in
      let filtered = ids.filter { !$0.hasPrefix(Self.sectionPrefix) }
      self?.onSelectionChange?(Set(filtered.map(Self.canonicalRouteID)))
    }
    data.onDeleteSelection = { [weak self] in self?.onDeleteSelection?() }
    data.onEscapeSelection = { [weak self] in self?.onEscapeSelection?() }
    data.canSelectRow = { id in !id.hasPrefix(Self.sectionPrefix) }
    data.hasRowContent = { id in id.hasPrefix(Self.sectionPrefix) }
    data.heightForRow = { id in
      id.hasPrefix(Self.sectionPrefix) ? 46 : PaxTheme.Routes.rowHeight
    }
    data.rowContent = { [weak self] id in
      guard let self, let header = self.sectionHeadersByRowID[id] else { return nil }
      let row = PaxRouteSectionHeaderRow()
      let secID = header.id
      row.apply(
        header,
        onRefresh: header.showsRefresh
          ? { [weak self] anchor in self?.onRefreshSection?(secID, anchor) } : nil,
        onMenu: header.showsMenu
          ? { [weak self] anchor in self?.onSectionMenu?(secID, anchor) } : nil)
      return row
    }
    data.cellProvider = { [weak self] id, column in self?.cell(id: id, index: column) }
    data.cellUpdater = { [weak self] existing, id, column in
      guard let self, let item = self.row(for: id) else { return false }
      let displayOrdinal = self.displayOrdinalByRowID[id] ?? self.rowIndexByID[id] ?? 0
      if column == 1, let nameCell = existing as? PaxRouteNameCell {
        nameCell.apply(item)
        return true
      }
      if column == 2, let featureCell = existing as? PaxRouteFeatureCell {
        featureCell.apply(
          cf: item.cf, chainLabel: item.chainLabel, ipBadges: item.ipBadges,
          emptyTooltip: item.featureTooltip)
        return true
      }
      if column == 6 {
        if let usageCell = existing as? PaxRouteUsageCell, !self.canShowUsage(id) {
          usageCell.apply(item)
          return true
        }
        guard let host = existing as? PaxHoverReadoutHost,
          host.accessibilityIdentifier() == "route-usage-" + id,
          self.canShowUsage(id),
          let usageCell = host.subviews.first as? PaxRouteUsageCell
        else { return false }
        host.setAccessibilityLabel(self.usageLabel(item))
        usageCell.apply(item)
        return true
      }
      if let metric = existing as? PaxRouteValueCell {
        self.applyRouteValueCell(metric, item: item, ordinal: displayOrdinal, column: column)
        return true
      }
      return false
    }
    data.rowAppearance = { [weak self] id in
      self?.row(for: id)?.emphasized == true ? .current : .normal
    }
    data.menuForRow = { [weak self] id in
      guard !id.hasPrefix(Self.sectionPrefix) else { return nil }
      return self?.menuForRow?(Self.canonicalRouteID(id))
    }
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
    guard virtualMode || isGroupedMode || self.rows != rows || resetScroll else { return }
    let wasGrouped = isGroupedMode || virtualMode
    virtualMode = false
    virtualIDs = []
    virtualSections = []
    visibleRowCache = [:]
    isGroupedMode = false
    groupedSections = []
    sectionHeadersByRowID = [:]
    displayOrdinalByRowID = [:]
    let previous = Dictionary(
      uniqueKeysWithValues: self.rows.enumerated().map { ($0.element.id, $0.offset) })
    var changed: Set<String> = []
    var usageChanges: [String: IndexSet] = [:]
    for (index, row) in rows.enumerated() {
      guard !wasGrouped, let oldIndex = previous[row.id], oldIndex == index else {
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

  /// 在单张虚拟化 NSTableView 中按分组展示线路：仅实例化视口内可见行，彻底消除多表全量渲染。
  public func applyGrouped(_ sections: [GroupedSection], resetScroll: Bool = false) {
    guard !isGroupedMode || groupedSections != sections || resetScroll else { return }
    let previousHeaders = sectionHeadersByRowID
    let previousRowsByID = Dictionary(
      rows.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    let previousOrdinals = displayOrdinalByRowID

    var flatRows: [PaxRouteTableRow] = []
    var tableRows: [PaxDataTable.Row] = []
    var nextHeaders: [String: SectionHeader] = [:]
    var nextOrdinals: [String: Int] = [:]
    var changed: Set<String> = []
    var usageChanges: [String: IndexSet] = [:]

    for section in sections {
      let headerRowID = Self.sectionPrefix + section.header.id
      nextHeaders[headerRowID] = section.header
      tableRows.append(.init(id: headerRowID, values: []))
      if previousHeaders[headerRowID] != section.header {
        changed.insert(headerRowID)
      }
      for (localIdx, row) in section.rows.enumerated() {
        flatRows.append(row)
        tableRows.append(.init(id: row.id, values: []))
        nextOrdinals[row.id] = localIdx
        if let old = previousRowsByID[row.id], previousOrdinals[row.id] == localIdx {
          if old != row {
            var copy = old
            copy.upload = row.upload
            copy.download = row.download
            copy.uploadText = row.uploadText
            copy.downloadText = row.downloadText
            copy.usageWarning = row.usageWarning
            copy.usageWarningCritical = row.usageWarningCritical
            if copy == row {
              usageChanges[row.id] = IndexSet(integer: 6)
            } else {
              changed.insert(row.id)
            }
          }
        } else {
          changed.insert(row.id)
        }
      }
    }

    isGroupedMode = true
    groupedSections = sections
    sectionHeadersByRowID = nextHeaders
    displayOrdinalByRowID = nextOrdinals
    self.rows = flatRows
    self.rowIndexByID = Dictionary(
      flatRows.enumerated().map { ($0.element.id, $0.offset) },
      uniquingKeysWith: { _, latest in latest })
    data.apply(
      rows: tableRows, emptyMessage: "", reloading: changed, reusingVisibleCells: true)
    data.updateCells(usageChanges)
    if resetScroll {
      layoutSubtreeIfNeeded()
      data.scrollToTop()
    }
  }
  public func reveal(_ id: String) {
    if virtualMode {
      _ = data.revealRow(id, select: true)
      return
    }
    data.apply(rows: rows.map { .init(id: $0.id, values: []) }, selectedID: id, reloading: [])
    _ = data.revealRow(id)
  }
  public func setSortIndicator(column: Int?, ascending: Bool = true) {
    data.setSortIndicator(column: column, ascending: ascending)
  }
  var rowIndexByID: [String: Int] = [:]
  private func cell(id: String, index: Int) -> NSView? {
    guard let item = row(for: id) else { return nil }
    let ordinal = displayOrdinalByRowID[id] ?? rowIndexByID[id] ?? 0
    let content: NSView
    if index == 6 {
      let cell = PaxRouteUsageCell()
      cell.apply(item)
      let rid = Self.canonicalRouteID(id)
      guard canShowUsage(rid) else { return cell }
      let host = PaxHoverReadoutHost(cell, readout: usageReadout) { [weak self] in
        self?.usageView(rid)
      }
      host.setAccessibilityIdentifier("route-usage-" + rid)
      host.setAccessibilityElement(true)
      host.setAccessibilityRole(.button)
      host.setAccessibilityLabel(usageLabel(item))
      return host
    } else if index == 1 {
      let cell = PaxRouteNameCell()
      cell.apply(item)
      content = cell
    } else if index == 2 {
      let cell = PaxRouteFeatureCell()
      cell.apply(
        cf: item.cf, chainLabel: item.chainLabel, ipBadges: item.ipBadges,
        emptyTooltip: item.featureTooltip)
      content = cell
    } else {
      let cell = PaxRouteValueCell()
      let displayOrdinal = displayOrdinalByRowID[id] ?? ordinal
      applyRouteValueCell(cell, item: item, ordinal: displayOrdinal, column: index)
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
    cell.apply(
      rowID: item.id, text: text, caption: caption, font: font, color: color, toolTip: tip,
      animateLatency: column == 4)
  }

  private func usageLabel(_ item: PaxRouteTableRow) -> String {
    let base = item.name + " · " + item.uploadText + " / " + item.downloadText
    guard let warning = item.usageWarning, !warning.isEmpty else { return base }
    return base + " · " + warning
  }
}
