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

  /// Flyweight 按需构造单行投影：仅对屏幕可见的 ~18 行调用，彻底消除全量格式化与堆分配。
  func makeRouteTableRow(id: String) -> PaxRouteTableRow? {
    guard let n = store.node(id) else { return nil }
    let context = interfaceCopy.context
    let p = store.rowInfo(id, context: context)
    let chain = p.chain
    let stale = p.staleCaptions(context: context)
    let cf =
      chain.flatMap {
        store.rowInfo($0.front, context: context).cfIP
          ?? store.rowInfo($0.final, context: context).cfIP
      } ?? p.cfIP
    let exitRegion =
      p.exitLocation.map { ExitLocationPresentation.region($0, context: context) } ?? ""
    let monitor = store.routes?.usageMonitor
    // Dual-layer latency (col 4):
    // 1. Primary line: strictly same-probe https204 benchmark (manual test or fresher 60s
    //    auto-probe from route-history.json covering primary + active rule-matched routes).
    // 2. Secondary caption: live real-connection response latency from traffic_5m (1.5s cadence).
    var latencyText = p.latency.display(.latency, context: context)
    var latencyColor = p.latency.latencyColor
    var latencyCaption = stale.latency
    if !p.latency.running,
      let auto = monitor?.latestAutoLatency(
        for: n.id, configRevision: n.configRevision, network: store.physicalNetwork)
    {
      let manualAt = n.testSummary?.at ?? .distantPast
      if auto.at > manualAt || p.latency.value == nil {
        if let formatted = MeasurementFormatting.latency(auto.milliseconds) {
          latencyText = formatted.text
        } else {
          latencyText = "\(Int(auto.milliseconds.rounded())) ms"
        }
        switch MeasurementFormatting.latencyGrade(auto.milliseconds) {
        case .good: latencyColor = PaxTheme.Color.healthy
        case .moderate: latencyColor = PaxTheme.Color.warning
        case .slow: latencyColor = PaxTheme.Color.error
        case .unknown: latencyColor = PaxTheme.Color.textSecondary
        }
      }
    }
    if store.isRunning, let liveMS = monitor?.recentRealLatency(for: n.id) {
      let prefix = context.language == .english ? "Live " : "实连 "
      latencyCaption = prefix + "\(liveMS) ms"
    }

    var row = PaxRouteTableRow(
      id: n.id, name: n.name,
      connection: ProxyRoutePresentation.connection(n),
      cf: cf == nil ? nil : "CF",
      chainLabel: chain == nil ? nil : interfaceCopy.text("action.routes.chain_proxy"),
      current: store.isCurrent(n.id), selected: store.isSelected(n.id),
      selectionLabel: store.isCurrent(n.id)
        ? interfaceCopy.text("routes.current")
        : store.isSelected(n.id) ? interfaceCopy.text("routes.selected") : "",
      certificateWarning: store.certificateWarning(n.id, context: context),
      address: p.exitIP ?? p.exitMessage ?? interfaceCopy.text("routes.not_available"),
      addressCaption: [exitRegion, stale.exit]
        .filter { !$0.isEmpty }
        .joined(separator: " · "),
      latency: latencyText,
      latencyCaption: latencyCaption,
      speed: p.speed.display(.speed, context: context),
      latencyColor: latencyColor)
    row.newlyImported = currentRecentIDs.contains(n.id)
    row.ipBadges = RouteDetailController.ipSupportBadges(
      for: n, isEN: context.language == .english)
    row.featureTooltip = RouteDetailController.legacyDualStackHint(
      for: n, isEN: context.language == .english)
    row.groupBadges = store.groups.filter { $0.members.contains(n.id) }.map(\.name)
    if let summary = monitor?.liveSummary(
      for: n.id, proxyRunning: store.isRunning, isPrimary: store.isCurrent(n.id))
    {
      row.uploadText = TrafficFormatting.bytes(summary.todayUpload)
      row.downloadText = TrafficFormatting.bytes(summary.todayDownload)
      row.upload = Double(summary.todayUpload)
      row.download = Double(summary.todayDownload)
      if summary.peakFraction >= 0.75 {
        let pct = summary.peakFraction.formatted(.percent.precision(.fractionLength(0)))
        row.usageWarningCritical = summary.peakFraction >= 1.0
        row.usageWarning = interfaceCopy.text(
          row.usageWarningCritical ? "route_progress.table_over" : "route_progress.table_warn",
          ["percent": pct])
      }
    } else if monitor == nil, let upMB = p.uploadMB, let downMB = p.downloadMB,
      upMB > 0 || downMB > 0
    {
      let upBytes = UInt64(max(0, upMB * 1_000_000))
      let downBytes = UInt64(max(0, downMB * 1_000_000))
      row.uploadText = TrafficFormatting.bytes(upBytes)
      row.downloadText = TrafficFormatting.bytes(downBytes)
      row.upload = Double(upBytes)
      row.download = Double(downBytes)
    }
    return row
  }

  /// 构造轻量分组 ID 清单（不分配任何 PaxRouteTableRow 或格式化字符串）。
  func buildVirtualGroupedSections(
    ordered: [NodeProfile], displayGroups: [RouteWorkbenchStore.Group]
  ) -> [PaxRouteTable.VirtualGroupedSection] {
    let context = interfaceCopy.context
    let isEN = context.language == .english
    var usedRowIDs = Set<String>()
    var groupedLocalIDs = Set<String>()
    var sections: [PaxRouteTable.VirtualGroupedSection] = []

    // 1. 自定义分组（多对多；节点若已出现在其他分组则使用 scoped ID 避免重复冲突）
    for group in displayGroups where group.kind != .subscription {
      let members = ordered.filter { group.members.contains($0.id) }
      guard !members.isEmpty else { continue }
      let rowIDs = members.map { node -> String in
        if node.sourceID.isEmpty { groupedLocalIDs.insert(node.id) }
        return usedRowIDs.insert(node.id).inserted
          ? node.id : PaxRouteTable.scopedRowID(section: "grp:\(group.id)", routeID: node.id)
      }
      let countText = isEN ? "\(rowIDs.count)" : "\(rowIDs.count) 条"
      sections.append(
        .init(
          header: .init(
            id: "grp:\(group.id)", title: group.name, symbol: "folder", countText: countText),
          rowIDs: rowIDs))
    }

    // 2. 订阅来源分组（完整保留配额条与刷新/管理入口）
    for group in displayGroups where group.kind == .subscription {
      let members = ordered.filter { group.members.contains($0.id) }
      guard !members.isEmpty else { continue }
      let rowIDs = members.map { node -> String in
        usedRowIDs.insert(node.id).inserted
          ? node.id : PaxRouteTable.scopedRowID(section: group.id, routeID: node.id)
      }
      let countText = isEN ? "\(rowIDs.count)" : "\(rowIDs.count) 条"
      let header: PaxRouteTable.SectionHeader
      if let sub = store.subscription(group.id) {
        let q = RouteSubscriptionQuotaBar.quotaSummary(for: sub, context: context)
        header = .init(
          id: group.id, title: group.name, symbol: "link", countText: countText,
          quotaText: q.text, showsBar: q.showsBar, barFraction: q.fraction, barTone: q.tone,
          showsRefresh: true, refreshTitle: isEN ? "Refresh" : "刷新",
          showsMenu: true,
          menuAccessibilityLabel: interfaceCopy.text("action.routes.subscription_more"))
      } else {
        header = .init(id: group.id, title: group.name, symbol: "link", countText: countText)
      }
      sections.append(.init(header: header, rowIDs: rowIDs))
    }

    // 3. 本地线路分组（仅展示未加入自定义分组的剩余本地线路）
    let remainingIDs = ordered.filter {
      $0.sourceID.isEmpty && !groupedLocalIDs.contains($0.id)
    }.map(\.id)
    if !remainingIDs.isEmpty {
      let countText = isEN ? "\(remainingIDs.count)" : "\(remainingIDs.count) 条"
      sections.append(
        .init(
          header: .init(
            id: "default", title: interfaceCopy.text("action.routes.local_routes"),
            symbol: "point.3.connected.trianglepath.dotted", countText: countText),
          rowIDs: remainingIDs))
    }

    return sections
  }
}
