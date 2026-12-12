import AppKit
import PaxCore
import PaxUI

extension RoutingTrafficList {
  static let loadMoreRowID = "load-more"
  static let endOfListRowID = "end-of-list"

  func slots(_ ids: [String], hasMore: Bool, minimum: Int) -> [PaxDataTable.Row] {
    var rows = ids.map { PaxDataTable.Row(id: $0, values: []) }
    if hasMore {
      rows.append(.init(id: Self.loadMoreRowID, values: []))
    }
    for index in rows.count..<max(rows.count, minimum) {
      rows.append(.init(id: "placeholder-\(index)", values: []))
    }
    return rows
  }

  func wireFooterRows(on table: PaxDataTable) {
    table.rowContent = { [weak self] id in
      guard let self else { return nil }
      if id == Self.loadMoreRowID { return self.makeLoadMoreRowView() }
      if id == Self.endOfListRowID { return self.makeEndOfListRowView() }
      return nil
    }
    table.canSelectRow = { [weak self] id in
      guard let self else { return false }
      return !self.isSpecialRow(id)
    }
    table.onRowClick = { [weak self] id in
      if id == Self.loadMoreRowID { self?.store.loadMoreLive() }
    }
  }

  func isSpecialRow(_ id: String) -> Bool {
    id == Self.loadMoreRowID || id == Self.endOfListRowID || id.hasPrefix("placeholder-")
  }

  func syncFooterRowViews(loadingMore: Bool, rowCount: Int) {
    if let button = loadMoreButton {
      let title = context.text(
        loadingMore ? "traffic_details.loading_more" : "traffic_details.af90a08fec")
      button.isEnabled = !loadingMore
      button.attributedTitle = NSAttributedString(
        string: title,
        attributes: [
          .font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyFont, weight: .medium),
          .foregroundColor: loadingMore
            ? PaxTheme.Color.textSecondary : NSColor.controlAccentColor,
        ])
      button.setAccessibilityLabel(title)
    }
    if let label = endOfListLabel {
      label.stringValue = context.text(
        "traffic_details.end_of_list", ["count": String(rowCount)])
    }
  }

  func makeLoadMoreRowView() -> NSView {
    let button = NSButton(
      title: "", target: self, action: #selector(loadMoreClicked))
    button.isBordered = false
    button.focusRingType = .none
    button.alignment = .center
    button.setAccessibilityIdentifier("routing-traffic-load-more")
    loadMoreButton = button
    syncFooterRowViews(loadingMore: store.liveLoading, rowCount: currentVisibleRowCount())
    return button
  }

  func makeEndOfListRowView() -> NSView {
    let label = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
    label.alignment = .center
    label.setAccessibilityIdentifier("routing-traffic-end-of-list")
    endOfListLabel = label
    syncFooterRowViews(loadingMore: false, rowCount: currentVisibleRowCount())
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
