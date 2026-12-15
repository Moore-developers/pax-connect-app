import AppKit
import PaxCore
import PaxUI

extension RouteWorkbenchViewController {
  @objc func toggleHideTimedOutNodes() {
    hideTimedOutNodes.toggle()
    UserDefaults.standard.set(hideTimedOutNodes, forKey: "pax.routes.hideTimedOut")
    render()
  }

  func updateFoldTimedOutButton(timedOutCount: Int) {
    let isEN = interfaceCopy.context.language == .english
    foldTimedOutButton.isHidden = timedOutCount == 0
    guard timedOutCount > 0 else { return }
    foldTimedOutButton.title =
      hideTimedOutNodes
      ? (isEN ? "Show timed-out (\(timedOutCount))" : "显示超时节点（\(timedOutCount)）")
      : (isEN ? "Hide timed-out (\(timedOutCount))" : "隐藏超时节点（\(timedOutCount)）")
    foldTimedOutButton.image = PaxRouteIcon.image(
      hideTimedOutNodes ? "eye" : "eye.slash", size: 12)
    foldTimedOutButton.toolTip =
      isEN ? "Current and selected routes are never hidden." : "当前使用和已选中的线路不会被隐藏"
  }

  func wireGroupedCards() {
    groupedCards.usageContent = { [weak self] id in
      guard let self, let monitor = self.store.routes?.usageMonitor else { return nil }
      return RouteUsageReadoutView(
        monitor: monitor, id: id,
        name: self.store.node(id)?.name ?? id, context: self.interfaceCopy.context)
    }
    groupedCards.onSort = { [weak self] column, ascending in
      self?.store.sortByColumn(column, ascending: ascending)
    }
    groupedCards.onActivate = { [weak self] id in
      guard let self else { return }
      self.presentRouteModal(
        RouteDetailController(store: self.store, id: id, tooltip: self.tooltip))
    }
    groupedCards.onSelectionChange = { [weak self] ids in
      guard let self else { return }
      self.selectedTableIDs = ids
      self.updateBatchSelectionBar()
    }
    groupedCards.onDeleteSelection = { [weak self] in self?.confirmDeleteSelectedRoutes() }
    groupedCards.onEscapeSelection = { [weak self] in self?.exitBatchSelectionMode() }
    groupedCards.menuForRow = { [weak self] id in self?.menu(id) ?? NSMenu() }
    groupedCards.onRefreshSubscription = { [weak self] subID in
      self?.store.refreshSubscription(subID, viaRoute: false)
    }
  }

  func buildRouteTableRows(
    ordered: [NodeProfile], recentIDs: Set<String>
  ) -> [PaxRouteTableRow] {
    let infoByID = Dictionary(
      uniqueKeysWithValues: ordered.map { ($0.id, store.info($0.id, context: interfaceCopy.context)) }
    )
    return ordered.map { n in
      let p = infoByID[n.id] ?? store.info(n.id, context: self.interfaceCopy.context)
      let chain = p.chain
      let stale = p.staleCaptions(context: interfaceCopy.context)
      let cf =
        chain.flatMap {
          (infoByID[$0.front] ?? store.info($0.front, context: self.interfaceCopy.context)).cfIP
            ?? (infoByID[$0.final] ?? store.info($0.final, context: self.interfaceCopy.context))
              .cfIP
        } ?? p.cfIP
      var row = PaxRouteTableRow(
        id: n.id, name: n.name,
        connection: ProxyRoutePresentation.connection(n),
        cf: cf == nil ? nil : "CF",
        chainLabel: chain == nil ? nil : interfaceCopy.text("action.routes.chain_proxy"),
        current: store.isCurrent(n.id), selected: store.isSelected(n.id),
        selectionLabel: store.isCurrent(n.id)
          ? interfaceCopy.text("routes.current")
          : store.isSelected(n.id) ? interfaceCopy.text("routes.selected") : "",
        certificateWarning: store.certificateWarning(n.id, context: self.interfaceCopy.context),
        address: p.exitIP ?? p.exitMessage ?? interfaceCopy.text("routes.not_available"),
        addressCaption: [store.exitRegion(n.id, context: self.interfaceCopy.context), stale.exit]
          .filter { !$0.isEmpty }
          .joined(separator: " · "),
        latency: p.latency.display(.latency, context: interfaceCopy.context),
        latencyCaption: stale.latency,
        speed: p.speed.display(.speed, context: interfaceCopy.context),
        latencyColor: p.latency.latencyColor)
      row.newlyImported = recentIDs.contains(n.id)
      if let summary = store.routes?.usageMonitor.summary(n.id) {
        row.uploadText = TrafficFormatting.compactBytes(summary.todayUpload)
        row.downloadText = TrafficFormatting.compactBytes(summary.todayDownload)
        row.upload = Double(summary.todayUpload)
        row.download = Double(summary.todayDownload)
        if summary.peakFraction >= 0.75 {
          let pct = summary.peakFraction.formatted(.percent.precision(.fractionLength(0)))
          row.usageWarningCritical = summary.peakFraction >= 1.0
          row.usageWarning = interfaceCopy.text(
            row.usageWarningCritical ? "route_progress.table_over" : "route_progress.table_warn",
            ["percent": pct])
        }
      }
      return row
    }
  }

  func buildGroupedSections(
    ordered: [NodeProfile], rowByID: [String: PaxRouteTableRow]
  ) -> [RouteGroupedCardsView.Section] {
    let visibleByID = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0) })
    var assigned = Set<String>()
    var sections: [RouteGroupedCardsView.Section] = []

    // 1. 订阅来源卡片（每个订阅一张独立卡片，卡片头部直接展示配额/到期/自动刷新）
    for group in store.displayGroups where group.kind == .subscription {
      let memberRows = ordered.filter { group.members.contains($0.id) }.compactMap { rowByID[$0.id] }
      guard !memberRows.isEmpty else { continue }
      for r in memberRows { assigned.insert(r.id) }
      sections.append(
        .init(
          id: group.id,
          title: group.name,
          symbol: "link",
          count: memberRows.count,
          subscription: store.subscription(group.id),
          rows: memberRows))
    }

    // 2. 自定义分组卡片
    for group in store.displayGroups where group.kind != .subscription {
      let memberRows = ordered.filter { group.members.contains($0.id) }.compactMap { rowByID[$0.id] }
      guard !memberRows.isEmpty else { continue }
      for r in memberRows { assigned.insert(r.id) }
      sections.append(
        .init(
          id: "grp:\(group.id)",
          title: group.name,
          symbol: "folder",
          count: memberRows.count,
          subscription: nil,
          rows: memberRows))
    }

    // 3. 默认（本地手动 / 链式线路）卡片
    let remainingRows = ordered.filter { !assigned.contains($0.id) && visibleByID[$0.id] != nil }
      .compactMap { rowByID[$0.id] }
    if !remainingRows.isEmpty {
      let isEN = interfaceCopy.context.language == .english
      sections.append(
        .init(
          id: "default",
          title: isEN ? "Local Routes" : "默认线路",
          symbol: "point.3.connected.trianglepath.dotted",
          count: remainingRows.count,
          subscription: nil,
          rows: remainingRows))
    }

    return sections
  }
}
