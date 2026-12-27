import AppKit

extension PaxDataTable.Metrics {
  /// Shared workbench table surface used by traffic and AI usage lists.
  public static func workbench(
    rowHeight: CGFloat = PaxTheme.Dashboard.rowHeight, rounded: Bool = false
  ) -> Self {
    .init(rowHeight: rowHeight, headerHeight: PaxTheme.Dashboard.tableHeader, rounded: rounded)
  }

  /// Style B Daylight Aero Telemetry table surface (58pt rows, cool-mist header, pure white active base).
  public static func telemetry(rounded: Bool = false) -> Self {
    .init(
      rowHeight: PaxTheme.Telemetry.rowHeight,
      headerHeight: PaxTheme.Telemetry.headerHeight,
      rounded: rounded,
      background: PaxTheme.Telemetry.activeRowFill,
      headerBackground: PaxTheme.Telemetry.subbarFill)
  }
}

// Public scrolling entry points share the table's single viewport.
extension PaxDataTable {
  /// 将指定行滚入可见区域，返回表格容器坐标下的行矩形供浮层定位。
  public func revealRow(_ id: String, select: Bool = false) -> NSRect? {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
    layoutSubtreeIfNeeded()
    if scrollMode == .fixedHeader {
      table.scrollRowToVisible(index)
    } else {
      scrollToVisible(convert(table.rect(ofRow: index), from: table))
    }
    if select { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
    return convert(table.rect(ofRow: index), from: table)
  }
  public func revealFirstRow() { if !rows.isEmpty { table.scrollRowToVisible(0) } }
  /// Returns IDs of currently materialized visible rows without instantiating offscreen rows.
  public func visibleRowIDs() -> [String] {
    var ids: [String] = []
    table.enumerateAvailableRowViews { _, row in
      if self.rows.indices.contains(row) { ids.append(self.rows[row].id) }
    }
    return ids
  }

  /// Syncs `rowAppearance` onto materialized row views in-place without reloading cells.
  public func refreshRowAppearances() {
    guard let rowAppearance else { return }
    table.enumerateAvailableRowViews { rowView, row in
      guard let paxRow = rowView as? PaxDataRowView, self.rows.indices.contains(row) else { return }
      let next = rowAppearance(self.rows[row].id)
      if paxRow.rowStyle != next { paxRow.rowStyle = next }
    }
  }
  /// Reset the viewport including the header, even when the table is empty.
  public func scrollToTop() {
    guard scrollMode == .fixedHeader else {
      scrollToVisible(NSRect(x: 0, y: 0, width: bounds.width, height: metrics.headerHeight))
      return
    }
    layoutSubtreeIfNeeded()
    let top = NSPoint(x: 0, y: -scroll.contentView.contentInsets.top)
    scroll.contentView.scroll(to: top)
    scroll.reflectScrolledClipView(scroll.contentView)
  }
}
