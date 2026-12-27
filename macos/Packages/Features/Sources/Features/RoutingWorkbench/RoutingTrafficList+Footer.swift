import AppKit
import PaxCore
import PaxUI

extension RoutingTrafficList {
  static let loadMoreRowID = "load-more"
  static let endOfListRowID = "end-of-list"
  static let idleSectionRowID = "section-idle"
  static let unknownFooterRowID = "unknown-source-footer"

  func slots(
    activeIDs: [String], idleIDs: [String], hasMore: Bool, unknownSource: PaxCore.TrafficRow?,
    minimum: Int
  ) -> [PaxDataTable.Row] {
    var rows = activeIDs.map { PaxDataTable.Row(id: $0, values: []) }
    if !activeIDs.isEmpty && !idleIDs.isEmpty {
      rows.append(.init(id: Self.idleSectionRowID, values: []))
    }
    rows.append(contentsOf: idleIDs.map { PaxDataTable.Row(id: $0, values: []) })
    if hasMore {
      rows.append(.init(id: Self.loadMoreRowID, values: []))
    }
    if let unknownSource, (unknownSource.connections > 0 || (unknownSource.upload &+ unknownSource.download) > 0) {
      rows.append(.init(id: Self.unknownFooterRowID, values: []))
    }
    for index in rows.count..<max(rows.count, minimum) {
      rows.append(.init(id: "placeholder-\(index)", values: []))
    }
    return rows
  }

  func wireFooterRows(on table: PaxDataTable) {
    table.hasRowContent = { id in
      id == Self.loadMoreRowID || id == Self.endOfListRowID
        || id == Self.idleSectionRowID || id == Self.unknownFooterRowID
        || id.hasPrefix("placeholder-")
    }
    table.rowContent = { [weak self] id in
      guard let self else { return nil }
      if id == Self.loadMoreRowID { return self.makeLoadMoreRowView() }
      if id == Self.endOfListRowID { return self.makeEndOfListRowView() }
      if id == Self.idleSectionRowID { return self.makeIdleSectionBandView() }
      if id == Self.unknownFooterRowID { return self.makeUnknownFooterView() }
      if id.hasPrefix("placeholder-") { return NSView() }
      return nil
    }
    table.canSelectRow = { [weak self] id in
      guard let self else { return false }
      return !self.isSpecialRow(id)
    }
    table.onRowClick = { [weak self] id in
      guard let self else { return }
      if id == Self.loadMoreRowID {
        self.store.loadMoreLive()
      } else if id == Self.unknownFooterRowID, let unknownID = self.store.livePage.unknownSource?.id {
        self.onOpen?(unknownID)
      }
    }
  }

  func isSpecialRow(_ id: String) -> Bool {
    id == Self.loadMoreRowID || id == Self.endOfListRowID
      || id == Self.idleSectionRowID || id == Self.unknownFooterRowID
      || id.hasPrefix("placeholder-")
  }

  func syncFooterRowViews(loadingMore: Bool, rowCount: Int, idleCount: Int) {
    if let button = loadMoreButton {
      let title = context.text(
        loadingMore ? "traffic_details.loading_more" : "traffic_details.af90a08fec")
      button.isEnabled = !loadingMore
      button.attributedTitle = NSAttributedString(
        string: title,
        attributes: [
          .font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyFont, weight: .medium),
          .foregroundColor: loadingMore
            ? PaxTheme.Color.textSecondary : PaxTheme.Telemetry.proxyText,
        ])
      button.setAccessibilityLabel(title)
    }
    if let label = endOfListLabel {
      label.stringValue = context.text(
        "traffic_details.end_of_list", ["count": String(rowCount)])
    }
    if let band = idleSectionBandView {
      let (leading, trailing) = idleSectionCopy(idleCount: idleCount)
      band.update(leading: leading, trailing: trailing)
    }
    if let footer = unknownFooterView, let unknown = store.livePage.unknownSource {
      let (title, metrics, action) = unknownFooterCopy(unknown)
      footer.update(title: title, metrics: metrics, action: action)
    }
  }

  private func idleSectionCopy(idleCount: Int) -> (String, String) {
    let isEN = context.language == .english
    let leading =
      isEN
      ? "Recent Idle · \(idleCount) (sorted by volume)"
      : "近期静默活动 · \(idleCount) 项（按今日体量降序）"
    let trailing =
      isEN ? "Double-click for details" : "双击行查看详情"
    return (leading, trailing)
  }

  private func unknownFooterCopy(_ unknown: PaxCore.TrafficRow) -> (String, String, String) {
    let isEN = context.language == .english
    let title = isEN ? "Other system traffic" : "其他底层流量"
    let bytes = TrafficFormatting.bytes(unknown.upload &+ unknown.download)
    let metrics =
      unknown.connections > 0
      ? (isEN
        ? "\(unknown.connections.formatted()) conns · \(bytes)"
        : "\(unknown.connections.formatted()) 连接 · \(bytes)")
      : bytes
    let action = isEN ? "Details ›" : "查看明细 ›"
    return (title, metrics, action)
  }

  func makeIdleSectionBandView() -> NSView {
    let (leading, trailing) = idleSectionCopy(idleCount: renderedIdleCount)
    let view = TelemetrySectionBandView(leading: leading, trailing: trailing)
    idleSectionBandView = view
    return view
  }

  func makeUnknownFooterView() -> NSView {
    let unknown = store.livePage.unknownSource ?? PaxCore.TrafficRow()
    let (title, metrics, action) = unknownFooterCopy(unknown)
    let view = TelemetryUnknownFooterView(title: title, metrics: metrics, action: action)
    unknownFooterView = view
    return view
  }

  func makeLoadMoreRowView() -> NSView {
    let button = NSButton(
      title: "", target: self, action: #selector(loadMoreClicked))
    button.isBordered = false
    button.focusRingType = .none
    button.alignment = .center
    button.setAccessibilityIdentifier("routing-traffic-load-more")
    loadMoreButton = button
    syncFooterRowViews(
      loadingMore: store.liveLoading, rowCount: currentVisibleRowCount(),
      idleCount: renderedIdleCount)
    return button
  }

  func makeEndOfListRowView() -> NSView {
    let label = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
    label.alignment = .center
    label.setAccessibilityIdentifier("routing-traffic-end-of-list")
    endOfListLabel = label
    syncFooterRowViews(
      loadingMore: false, rowCount: currentVisibleRowCount(), idleCount: renderedIdleCount)
    return label
  }

  private func currentVisibleRowCount() -> Int {
    guard store.telemetry != nil else { return store.visibleRows.count }
    if store.dimension == .domain {
      return store.livePage.items.filter {
        $0.objectID != "target:ip-only" && DomainIconCanonicalizer.canonicalDomain(for: $0.name) != nil
      }.count
    }
    return store.livePage.items.count
  }

  @objc func loadMoreClicked() {
    store.loadMoreLive()
  }
}
