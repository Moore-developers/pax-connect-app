import AppKit

/// 数据表只接收稳定 ID、显示值与单元格工厂；不读取业务 Store。
public final class PaxDataTable: NSView, NSTableViewDelegate {
  /// Only main page lists opt into an independently scrolling body.
  public enum ScrollMode { case page, fixedHeader }
  public let scrollMode: ScrollMode
  private var contentMinimum: NSLayoutConstraint?
  private var bodyHeight: CGFloat {
    rows.isEmpty
      ? (metrics.headerHeight > 0 ? metrics.rowHeight : 0)
      : rows.reduce(0) { $0 + (heightForRow?($1.id) ?? metrics.rowHeight) }
  }
  public override var isFlipped: Bool { true }
  public override var isHidden: Bool {
    didSet { if scrollMode == .page { contentMinimum?.isActive = !isHidden } }
  }
  public override var intrinsicContentSize: NSSize {
    scrollMode == .page
      ? NSSize(width: NSView.noIntrinsicMetric, height: metrics.headerHeight + bodyHeight)
      : super.intrinsicContentSize
  }
  public enum Selection { case none, browse, single, multiple }
  public enum RowAppearance { case normal, current, telemetryActive, telemetryIdle, telemetryBand }
  public enum ContentLayout { case centered, fill }
  public struct Metrics {
    public var rowHeight: CGFloat
    public var headerHeight: CGFloat
    public var rounded: Bool
    public var rowSeparators: Bool
    public var selectionRail: Bool
    public var alternateBackground: NSColor?
    public var background: NSColor
    public var headerTopBorder: Bool
    public var headerBackground: NSColor
    public var selectionInset: CGFloat
    public init(
      rowHeight: CGFloat = PaxTheme.Table.row, headerHeight: CGFloat = PaxTheme.Table.header,
      rounded: Bool = true, rowSeparators: Bool = true, selectionInset: CGFloat = 0,
      selectionRail: Bool = false, background: NSColor = PaxTheme.Table.fill,
      headerBackground: NSColor = PaxTheme.Table.headerFill, headerTopBorder: Bool = false,
      alternateBackground: NSColor? = nil
    ) {
      self.alternateBackground = alternateBackground
      self.rowHeight = rowHeight
      self.headerHeight = headerHeight
      self.rounded = rounded
      self.rowSeparators = rowSeparators
      self.selectionInset = selectionInset
      self.selectionRail = selectionRail
      self.background = background
      self.headerBackground = headerBackground
      self.headerTopBorder = headerTopBorder
    }
  }
  public struct Column {
    public internal(set) var title: String
    public internal(set) var width: CGFloat
    public let growth: CGFloat
    public let numeric: Bool
    public let alignment: NSTextAlignment
    public let symbol: String?
    public let inset: CGFloat
    public let sortable: Bool
    public let contentLayout: ContentLayout
    public let toolTip: String?
    public init(
      _ title: String, width: CGFloat, numeric: Bool = false, growth: CGFloat = 1,
      alignment: NSTextAlignment? = nil, symbol: String? = nil,
      inset: CGFloat = PaxTheme.Table.inset, sortable: Bool? = nil,
      contentLayout: ContentLayout = .centered, toolTip: String? = nil
    ) {
      self.toolTip = toolTip
      self.title = title
      self.width = width
      self.growth = growth
      self.numeric = numeric
      self.alignment = alignment ?? (numeric ? .right : .left)
      self.symbol = symbol
      self.inset = inset
      self.sortable = sortable ?? !numeric
      self.contentLayout = contentLayout
    }
  }
  public struct Row {
    public let id: String
    public let values: [String]
    public let subtitle: String
    public let numericValues: [Int: Double]
    public init(
      id: String, values: [String], subtitle: String = "", numericValues: [Int: Double] = [:]
    ) {
      self.id = id
      self.values = values
      self.subtitle = subtitle
      self.numericValues = numericValues
    }
  }
  public var canSelectRow: ((String) -> Bool)?
  public var onActivate: ((String) -> Void)?
  public var onDeleteSelection: (() -> Void)?
  public var onEscapeSelection: (() -> Void)?
  public var onSelection: ((Set<String>) -> Void)?
  public var onSelect: ((String?) -> Void)?
  public var onScrollPosition: ((Bool) -> Void)?
  public var onHoverChange: ((Bool) -> Void)?
  public internal(set) var isPointerInside = false
  public private(set) var applyCount = 0
  public private(set) var fullReloadCount = 0
  public private(set) var partialReloadCount = 0
  public var onRowClick: ((String) -> Void)?
  public var onMove: ((String, Int) -> Void)?
  public var canMoveRow: ((String) -> Bool)?
  /// 分组说明与列表结束提示可跨列呈现；普通数据行仍由 cellProvider 构建。
  public var hoverReadout: PaxHoverReadout?
  public var rowReadout: ((String) -> NSView?)?
  public var rowContent: ((String) -> NSView?)?
  public var hasRowContent: ((String) -> Bool)?
  public var heightForRow: ((String) -> CGFloat)?
  /// Updates an existing custom content view during native cell reuse.
  public var cellUpdater: ((NSView, String, Int) -> Bool)?
  public var cellProvider: ((String, Int) -> NSView?)?
  public var rowAppearance: ((String) -> RowAppearance)?
  public var menuForRow: ((String) -> NSMenu?)?
  /// An owning store may sort raw domain values while the table owns header feedback.
  public var onSort: ((Int, Bool) -> Void)?
  public var contextOnReturn = false
  var columns: [Column]
  let metrics: Metrics
  let selection: Selection
  var rows: [Row] = []
  let table = PaxNativeTable()
  let scroll = NSScrollView()
  private var source: PaxTableDataSource?
  var sortedColumn: Int?
  var ascending = true
  var applying = false
  private var initialScroll = true
  var userScrollToken: UInt64 = 0
  var hoverTrackingArea: NSTrackingArea?
  var revokedViewport: (ids: [String], origin: NSPoint, top: Int, offset: CGFloat)?
  let emptyLabel = PaxText.label("暂无数据", secondary: true)
  public var displayedRowCount: Int { rows.count }
  public init(
    columns: [Column], rows: [Row] = [], metrics: Metrics = .init(), selection: Selection = .single,
    scrollMode: ScrollMode = .page
  ) {
    self.scrollMode = scrollMode
    self.columns = columns
    self.metrics = metrics
    self.selection = selection
    super.init(frame: .zero)
    wantsLayer = true
    if metrics.rounded {
      layer?.cornerRadius = PaxTheme.Table.radius
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
    }
    table.allowsMultipleSelection = selection == .multiple
    table.style = .plain
    table.selectionHighlightStyle = .regular
    table.rowHeight = metrics.rowHeight
    table.intercellSpacing = .zero
    table.columnAutoresizingStyle = .noColumnAutoresizing
    table.backgroundColor = metrics.background
    table.focusRingType = .none
    table.cornerView = nil
    let header = PaxDataHeader()
    header.height = metrics.headerHeight
    header.fill = metrics.headerBackground
    header.topBorder = metrics.headerTopBorder
    table.headerView = metrics.headerHeight > 0 ? header : nil
    for (index, config) in columns.enumerated() {
      let column = NSTableColumn(identifier: .init(String(index)))
      column.minWidth = 0
      column.maxWidth = .greatestFiniteMagnitude
      column.width = config.width
      column.isEditable = false
      column.resizingMask = []
      column.headerCell = PaxDataHeaderCell(config)
      column.headerToolTip = config.toolTip ?? config.title
      table.addTableColumn(column)
    }
    let ds = PaxTableDataSource()
    ds.owner = self
    source = ds
    table.dataSource = ds
    table.delegate = self
    table.activate = { [weak self] in self?.activateRow() }
    table.onDelete = { [weak self] in self?.onDeleteSelection?() }
    table.onEscape = { [weak self] in self?.onEscapeSelection?() }
    table.context = { [weak self] index in
      guard let self, self.rows.indices.contains(index) else { return nil }
      return self.menuForRow?(self.rows[index].id)
    }
    table.registerForDraggedTypes([.init("app.pax.table-row")])
    table.setDraggingSourceOperationMask(.move, forLocal: true)
    table.target = self
    table.action = #selector(clickRow)
    table.doubleAction = #selector(doubleClickRow(_:))
    if scrollMode == .fixedHeader {
      scroll.documentView = table
      scroll.contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
        object: scroll.contentView)
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
      scroll.automaticallyAdjustsContentInsets = false
      scroll.translatesAutoresizingMaskIntoConstraints = false
      addSubview(scroll)
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        scroll.topAnchor.constraint(equalTo: topAnchor),
        scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    } else {
      addSubview(table)
      if let header = table.headerView { addSubview(header) }
      contentMinimum = heightAnchor.constraint(
        greaterThanOrEqualToConstant: metrics.headerHeight + metrics.rowHeight)
      contentMinimum?.isActive = true
      setContentHuggingPriority(.defaultHigh, for: .vertical)
    }
    emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(emptyLabel)
    emptyLabel.alignment = .center
    NSLayoutConstraint.activate([
      emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
      emptyLabel.centerYAnchor.constraint(
        equalTo: centerYAnchor, constant: metrics.headerHeight / 2),
      emptyLabel.widthAnchor.constraint(
        lessThanOrEqualTo: widthAnchor, constant: -PaxTheme.Spacing.medium * 2),
    ])
    table.setAccessibilityLabel("数据表")
    apply(rows: rows)
  }
  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else { return }
    (window?.effectiveAppearance ?? effectiveAppearance).performAsCurrentDrawingAppearance {
      table.backgroundColor = metrics.background
    }
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public func setTableIdentifier(_ identifier: String) {
    table.setAccessibilityIdentifier(identifier)
  }
  public func apply(
    rows: [Row], emptyMessage: String = "暂无数据", selectedID: String? = nil,
    reloading changedIDs: Set<String>? = nil, selectedIDs: Set<String>? = nil,
    reusingVisibleCells: Bool = false
  ) {
    apply(
      rows: rows, emptyMessage: emptyMessage, selectedID: selectedID, reloading: changedIDs,
      selectedIDs: selectedIDs, reusingVisibleCells: reusingVisibleCells, animateMoves: false)
  }
  public func apply(
    rows: [Row], emptyMessage: String = "暂无数据", selectedID: String? = nil,
    reloading changedIDs: Set<String>? = nil, selectedIDs: Set<String>? = nil,
    reusingVisibleCells: Bool = false, animateMoves: Bool
  ) {
    applyCount += 1
    let oldIDs = Set(
      table.selectedRowIndexes.compactMap {
        self.rows.indices.contains($0) ? self.rows[$0].id : nil
      })
    let oldSelected =
      table.selectedRow >= 0 && self.rows.indices.contains(table.selectedRow)
      ? self.rows[table.selectedRow].id : nil
    applying = true
    defer { applying = false }
    let previousIDs = self.rows.map(\.id)
    let viewport = captureViewport(nextRows: rows, previousIDs: previousIDs)
    let scrollToken = userScrollToken
    self.rows = rows
    sortRows()
    let structureChanged = previousIDs != self.rows.map(\.id)
    if changedIDs == nil {
      fullReloadCount += 1
      table.reloadData()
    } else if structureChanged {
      let oldCount = previousIDs.count
      let newCount = self.rows.count
      let nextRowIDs = self.rows.map(\.id)
      let customRowChanged: Bool = {
        guard rowContent != nil else { return false }
        if let hasRowContent {
          for id in previousIDs where hasRowContent(id) { return true }
          for id in nextRowIDs where hasRowContent(id) { return true }
        }
        let shared = min(oldCount, newCount)
        let normalID = NSUserInterfaceItemIdentifier("pax-row")
        for i in 0..<shared where previousIDs[i] != nextRowIDs[i] {
          if let rowView = table.rowView(atRow: i, makeIfNecessary: false),
            rowView.identifier != normalID
          {
            return true
          }
        }
        return false
      }()
      if animateMoves && oldCount > 0 && newCount > 0 {
        partialReloadCount += 1
        let pin = scrollMode == .fixedHeader && viewport.revokedAnchorID == nil ? viewport.origin : nil
        applyIdentityDiff(
          from: previousIDs, to: nextRowIDs, animated: window != nil,
          pinOrigin: pin, userScrollToken: scrollToken)
      } else if reusingVisibleCells && !customRowChanged && oldCount > 0 && newCount > 0 {
        if oldCount != newCount {
          table.beginUpdates()
          if newCount < oldCount {
            table.removeRows(at: IndexSet(integersIn: newCount..<oldCount), withAnimation: [])
          } else {
            table.insertRows(at: IndexSet(integersIn: oldCount..<newCount), withAnimation: [])
          }
          table.endUpdates()
        }
        let surviving = IndexSet(integersIn: 0..<min(oldCount, newCount))
        partialReloadCount += 1
        let reload = updateVisibleCells(in: surviving)
        if !reload.isEmpty {
          table.reloadData(
            forRowIndexes: reload, columnIndexes: IndexSet(integersIn: 0..<columns.count))
        }
      } else {
        fullReloadCount += 1
        table.reloadData()
      }
    } else {
      let survivingChanges = (changedIDs ?? []).intersection(Set(previousIDs))
      if !survivingChanges.isEmpty {
        if let hasRowContent, survivingChanges.contains(where: hasRowContent) {
          fullReloadCount += 1
          table.reloadData()
        } else {
          let indices = IndexSet(
            self.rows.indices.filter { survivingChanges.contains(self.rows[$0].id) })
          partialReloadCount += 1
          let reload =
            reusingVisibleCells ? updateVisibleCells(in: indices) : indices
          if !reload.isEmpty {
            // AppKit invalidates offscreen cells lazily; never force their view creation.
            table.reloadData(
              forRowIndexes: reload, columnIndexes: IndexSet(integersIn: 0..<columns.count))
          }
        }
      }
    }
    let id = selectedID ?? oldSelected
    if selection == .multiple {
      let selected = selectedIDs ?? (oldIDs.isEmpty ? Set([selectedID].compactMap { $0 }) : oldIDs)
      table.selectRowIndexes(
        IndexSet(self.rows.indices.filter { selected.contains(self.rows[$0].id) }),
        byExtendingSelection: false)
    } else if let id, let index = self.rows.firstIndex(where: { $0.id == id }), selection != .none {
      table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    } else {
      table.deselectAll(nil)
    }
    emptyLabel.stringValue = emptyMessage
    emptyLabel.isHidden = !rows.isEmpty || emptyMessage.isEmpty
    if scrollMode == .fixedHeader, changedIDs != nil {
      restoreViewport(viewport, structureChanged: structureChanged)
    }
    if scrollMode == .page {
      contentMinimum?.constant = metrics.headerHeight + bodyHeight
      invalidateIntrinsicContentSize()
    }
    if !rows.isEmpty { revokedViewport = nil }
    needsLayout = true
  }
  /// Reuse materialized cells in either scroll mode; offscreen unmaterialized rows are skipped.
  /// Returns row indexes that need a full-row reload (e.g. custom `rowContent` rows);
  /// single-column mismatches are reloaded only for those specific columns.
  private func updateVisibleCells(in changed: IndexSet) -> IndexSet {
    guard let cellUpdater else { return changed }
    var fullRowReload = IndexSet()
    table.enumerateAvailableRowViews { _, row in
      guard changed.contains(row), self.rows.indices.contains(row) else { return }
      if self.rowContent?(self.rows[row].id) != nil {
        fullRowReload.insert(row)
        return
      }
      var failedColumns = IndexSet()
      for column in self.columns.indices {
        if !self.updateMaterializedCell(
          row: row, nativeColumn: column, column: column, using: cellUpdater)
        {
          failedColumns.insert(column)
        }
      }
      if !failedColumns.isEmpty {
        self.table.reloadData(
          forRowIndexes: IndexSet(integer: row), columnIndexes: failedColumns)
      }
    }
    return fullRowReload
  }

  @objc private func scrolled() {
    if !applying, revokedViewport == nil {
      userScrollToken &+= 1
      PaxDataRowView.clearHover(in: table, animated: true)
      onScrollPosition?(
        scroll.contentView.bounds.origin.y + scroll.contentView.contentInsets.top <= 1)
    }
  }
  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    installPointerTracking()
  }
  public override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    setPointerInside(true)
  }
  public override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    PaxDataRowView.clearHover(in: table, animated: true)
    setPointerInside(false)
  }
  /// Prepare the bounded rows of an embedded page table when its data arrives,
  /// rather than creating their content on the first scrolling display deadline.
  /// Full scrolling lists retain NSTableView's normal visible-row virtualization.
  public func preparePageRows() {
    guard scrollMode == .page else { return }
    for row in rows.indices {
      for column in columns.indices {
        _ = table.view(atColumn: column, row: row, makeIfNecessary: true)
      }
    }
  }

  public override func layout() {
    super.layout()
    if scrollMode == .page {
      table.frame = NSRect(
        x: 0, y: metrics.headerHeight, width: bounds.width,
        height: max(bodyHeight, bounds.height - metrics.headerHeight))
      table.headerView?.frame = NSRect(
        x: 0, y: 0, width: bounds.width, height: metrics.headerHeight)
    }
    let available = scrollMode == .fixedHeader ? scroll.contentSize.width : bounds.width
    let base = columns.reduce(CGFloat(0)) { $0 + $1.width }
    let growth = columns.reduce(CGFloat(0)) { $0 + $1.growth }
    let extra = max(0, available - base)
    var headerDirty = false
    for (index, column) in table.tableColumns.enumerated() {
      let width = columns[index].width + (growth > 0 ? extra * columns[index].growth / growth : 0)
      if column.width != width {
        column.width = width
        headerDirty = true
      }
    }
    let totalWidth = max(available, table.tableColumns.reduce(CGFloat(0)) { $0 + $1.width })
    if scrollMode == .page {
      if table.frame.width != totalWidth {
        table.frame.size.width = totalWidth
        headerDirty = true
      }
      let nextHeader = NSRect(x: 0, y: 0, width: totalWidth, height: metrics.headerHeight)
      if table.headerView?.frame != nextHeader {
        table.headerView?.frame = nextHeader
        headerDirty = true
      }
    } else {
      table.headerView?.frame.size.height = metrics.headerHeight
      scroll.tile()
      // Native insertions can add rows to the empty viewport's minimum height.
      let height = max(bodyHeight, scroll.contentSize.height)
      if table.frame.width != totalWidth || table.frame.height != height {
        table.setFrameSize(NSSize(width: totalWidth, height: height))
        headerDirty = true
      }
      if let header = table.headerView,
        header.frame.width != totalWidth || header.frame.height != metrics.headerHeight
      {
        header.setFrameSize(NSSize(width: totalWidth, height: metrics.headerHeight))
        headerDirty = true
      }
    }
    if headerDirty { table.headerView?.needsDisplay = true }
    if scrollMode == .fixedHeader, initialScroll, window != nil, !rows.isEmpty,
      scroll.contentSize.height > 0
    {
      initialScroll = false
      Task { @MainActor [weak self] in
        await Task.yield()
        guard let self, self.window != nil else { return }
        self.layoutSubtreeIfNeeded()
        self.scroll.contentView.scroll(to: .zero)
        self.scroll.reflectScrolledClipView(self.scroll.contentView)
        self.table.scrollRowToVisible(0)
      }
    }
  }
  /// Keyboard/context actions open the same optional row readout as pointer hover.
  public func presentReadout(for id: String) {
    guard let index = rows.firstIndex(where: { $0.id == id }),
      let row = table.rowView(atRow: index, makeIfNecessary: false) as? PaxDataRowView
    else { return }
    hoverReadout?.close()
    row.showReadout(focus: true)
  }
  public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
    -> NSView?
  {
    makeCell(tableColumn: tableColumn, row: row)
  }
  private func makeCell(tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard rows.indices.contains(row),
      let index = tableColumn.flatMap({ Int($0.identifier.rawValue) }),
      columns.indices.contains(index)
    else { return nil }
    let item = rows[row]
    if hasRowContent?(item.id) == true {
      return nil
    }
    if let rowView = table.rowView(atRow: row, makeIfNecessary: false) as? PaxDataRowView,
      rowView.hasCustomContent
    {
      return nil
    }
    let config = columns[index]
    let identifier = NSUserInterfaceItemIdentifier("pax-column-\(index)")
    let cell =
      (table.makeView(withIdentifier: identifier, owner: self) as? PaxReusableTableCell)
      ?? PaxReusableTableCell()
    cell.identifier = identifier
    if let existing = cell.subviews.first, cellUpdater?(existing, item.id, index) == true {
      cell.needsLayout = true
      return cell
    }
    for view in cell.subviews { view.removeFromSuperview() }
    cell.textField = nil
    let content: NSView
    if let custom = cellProvider?(item.id, index) {
      content = custom
    } else {
      let value = item.values.indices.contains(index) ? item.values[index] : "—"
      let label = PaxText.label(
        value,
        font: config.numeric
          ? PaxTheme.Typography.metric(size: PaxTheme.Table.font)
          : PaxTheme.Typography.label(size: PaxTheme.Table.font))
      label.textColor = PaxTheme.Table.text
      label.alignment = config.alignment
      label.lineBreakMode = .byTruncatingTail
      cell.textField = label
      if index == 0 && !item.subtitle.isEmpty {
        let sub = PaxText.label(item.subtitle, font: PaxTheme.Typography.caption(), secondary: true)
        sub.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [label, sub])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = PaxTheme.Spacing.xs
        label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        content = stack
      } else {
        content = label
      }
    }
    content.translatesAutoresizingMaskIntoConstraints = true
    content.autoresizingMask = []
    cell.contentInset = config.inset
    cell.fillHeight = config.contentLayout == .fill && cell.textField == nil
    cell.maxRowHeight = metrics.rowHeight
    cell.addSubview(content)
    cell.needsLayout = true
    return cell
  }
  public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
    selection != .none && rows.indices.contains(row) && canSelectRow?(rows[row].id) != false
  }
  public func tableViewSelectionDidChange(_ notification: Notification) {
    guard !applying else { return }
    let row = table.selectedRow
    onSelect?(rows.indices.contains(row) ? rows[row].id : nil)
    onSelection?(
      Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }))
  }
  public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let customContent = rows.indices.contains(row) ? rowContent?(rows[row].id) : nil
    let view: PaxDataRowView
    if customContent == nil {
      let rowID = NSUserInterfaceItemIdentifier("pax-row")
      view =
        (tableView.makeView(withIdentifier: rowID, owner: self) as? PaxDataRowView)
        ?? PaxDataRowView()
      view.identifier = rowID
    } else {
      view = PaxDataRowView()
    }
    view.rowStyle = rows.indices.contains(row) ? (rowAppearance?(rows[row].id) ?? .normal) : .normal
    view.highlightsSelection = selection == .single || selection == .multiple
    view.rowSeparators = metrics.rowSeparators
    view.selectionInset = metrics.selectionInset
    view.selectionRail = metrics.selectionRail
    view.fill = metrics.background
    view.alternateFill = metrics.alternateBackground
    view.table = table
    if rows.indices.contains(row), let readout = hoverReadout {
      view.readout = readout
      view.readoutContent = { [weak self, weak view] in
        guard let self, let view else { return nil }
        let index = self.table.row(for: view)
        guard self.rows.indices.contains(index) else { return nil }
        return self.rowReadout?(self.rows[index].id)
      }
    }
    if let content = customContent {
      view.hasCustomContent = true
      content.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(content)
      view.setAccessibilityChildren([content])
      NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(
          equalTo: view.leadingAnchor, constant: PaxTheme.Table.inset),
        content.trailingAnchor.constraint(
          equalTo: view.trailingAnchor, constant: -PaxTheme.Table.inset),
        content.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      ])
    }
    return view
  }
  public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    guard rows.indices.contains(row) else { return metrics.rowHeight }
    return heightForRow?(rows[row].id) ?? metrics.rowHeight
  }
  public func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
    guard let index = Int(tableColumn.identifier.rawValue), columns[index].sortable else { return }
    ascending = sortedColumn == index ? !ascending : true
    sortedColumn = index
    if let onSort {
      onSort(index, ascending)
      return
    }
    setSortIndicator(column: index, ascending: ascending)
    apply(rows: rows)
  }
  private func sortRows() {
    guard onSort == nil, let column = sortedColumn else { return }
    rows.sort { left, right in
      if columns[column].numeric {
        let l = left.numericValues[column]
        let r = right.numericValues[column]
        if l == nil || r == nil { return l != nil && r == nil }
        if let l, let r, l != r { return ascending ? l < r : l > r }
        return left.id < right.id
      }
      let l = left.values.indices.contains(column) ? left.values[column] : ""
      let r = right.values.indices.contains(column) ? right.values[column] : ""
      let result = l.localizedStandardCompare(r)
      return result == .orderedSame
        ? left.id < right.id
        : ascending ? result == .orderedAscending : result == .orderedDescending
    }
  }
  @objc private func doubleClickRow(_ sender: NSTableView) {
    let row = rows.indices.contains(sender.clickedRow) ? sender.clickedRow : sender.selectedRow
    guard rows.indices.contains(row) else { return }
    onActivate?(rows[row].id)
  }
  @objc private func clickRow() {
    if rows.indices.contains(table.clickedRow) { onRowClick?(rows[table.clickedRow].id) }
  }
  public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int)
    -> NSPasteboardWriting?
  {
    guard onMove != nil, rows.indices.contains(row), canMoveRow?(rows[row].id) != false else {
      return nil
    }
    let item = NSPasteboardItem()
    item.setString(rows[row].id, forType: .init("app.pax.table-row"))
    return item
  }
  public func tableView(
    _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
    proposedDropOperation operation: NSTableView.DropOperation
  ) -> NSDragOperation {
    guard onMove != nil, info.draggingSource as? NSTableView === table,
      let id = info.draggingPasteboard.string(forType: .init("app.pax.table-row")),
      canMoveRow?(id) != false
    else { return [] }
    table.setDropRow(row, dropOperation: .above)
    return .move
  }
  public func tableView(
    _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
    dropOperation: NSTableView.DropOperation
  ) -> Bool {
    guard let onMove, let id = info.draggingPasteboard.string(forType: .init("app.pax.table-row")),
      let old = rows.firstIndex(where: { $0.id == id }), canMoveRow?(id) != false
    else { return false }
    onMove(id, min(rows.count - 1, max(0, row > old ? row - 1 : row)))
    return true
  }
  @objc private func activateRow() {
    guard rows.indices.contains(table.selectedRow) else { return }
    if contextOnReturn, let menu = table.context?(table.selectedRow) {
      table.present(menu, row: table.selectedRow)
    } else {
      onActivate?(rows[table.selectedRow].id)
    }
  }
}

@MainActor
private final class PaxTableDataSource: NSObject, NSTableViewDataSource {
  weak var owner: PaxDataTable?
  func numberOfRows(in tableView: NSTableView) -> Int {
    owner?.rows.count ?? 0
  }
  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int)
    -> NSPasteboardWriting?
  { owner?.tableView(tableView, pasteboardWriterForRow: row) }
  func tableView(
    _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
    proposedDropOperation operation: NSTableView.DropOperation
  ) -> NSDragOperation {
    owner?.tableView(
      tableView, validateDrop: info, proposedRow: row, proposedDropOperation: operation) ?? []
  }
  func tableView(
    _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
    dropOperation: NSTableView.DropOperation
  ) -> Bool {
    owner?.tableView(tableView, acceptDrop: info, row: row, dropOperation: dropOperation) ?? false
  }
}
private final class PaxReusableTableCell: NSTableCellView {
  var contentInset: CGFloat = 0
  var fillHeight = false
  var maxRowHeight: CGFloat = 0

  override func layout() {
    super.layout()
    guard let content = subviews.first else { return }
    let w = max(0, bounds.width - contentInset * 2)
    let availH = bounds.height
    let h: CGFloat
    if fillHeight {
      h = availH
    } else {
      let intrinsic = content.intrinsicContentSize.height
      let measured = intrinsic != NSView.noIntrinsicMetric ? intrinsic : content.fittingSize.height
      let cap = maxRowHeight > 0 ? min(availH, maxRowHeight) : availH
      h = measured > 0 ? min(cap, measured) : availH
    }
    let y = floor((availH - h) * 0.5)
    content.frame = NSRect(x: contentInset, y: y, width: w, height: h)
  }
}
