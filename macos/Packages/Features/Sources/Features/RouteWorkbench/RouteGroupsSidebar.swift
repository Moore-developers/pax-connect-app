import AppKit
import Observation
import PaxCore
import PaxUI

/// Sidebar rendering, subscription bar, and member cell helpers for RouteGroupsController.
extension RouteGroupsController {
  func observeStore() {
    withObservationTracking {
      _ = store.nodes
      _ = store.subscriptionGroups
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.reconcileSelection()
        self.rebuildSourceChips()
        self.render()
        self.observeStore()
      }
    }
  }

  func reconcileSelection() {
    switch selection {
    case .custom(let id) where !working.contains(where: { $0.id == id }):
      selection =
        working.first.map { .custom($0.id) }
        ?? store.subscriptionGroups.first.map { .subscription($0.id) }
    case .subscription(let id) where !store.subscriptionGroups.contains(where: { $0.id == id }):
      selection =
        working.first.map { .custom($0.id) }
        ?? store.subscriptionGroups.first.map { .subscription($0.id) }
    case nil:
      selection =
        working.first.map { .custom($0.id) }
        ?? store.subscriptionGroups.first.map { .subscription($0.id) }
    default: break
    }
  }

  func rebuildSourceChips() {
    sourceChipsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for sub in store.subscriptionGroups {
      let chip = RouteGroupFilterChip(
        title: sub.name, target: self, action: #selector(toggleSourceChip(_:)))
      chip.identifier = .init(sub.id)
      chip.isActive = chipSourceID == sub.id
      sourceChipsStack.addArrangedSubview(chip)
    }
  }

  func groupCell(_ id: String) -> NSView? {
    guard let group = working.first(where: { $0.id == id }) else { return nil }
    let validIDs = Set(store.nodes.filter { !$0.hidden }.map(\.id))
    let row = RouteGroupSidebarRow()
    row.apply(
      name: group.name,
      count: group.members.intersection(validIDs).count,
      symbol: "folder",
      active: selection == .custom(id),
      drawsOwnHighlight: true)
    return row
  }

  func rebuildSubscriptionsList() {
    subscriptionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    let subs = store.subscriptionGroups
    let hasSubs = !subs.isEmpty
    subSectionDivider.isHidden = !hasSubs
    subSectionHeader.isHidden = !hasSubs
    subscriptionsScroll.isHidden = !hasSubs
    subCountLabel.stringValue = "\(subs.count)"
    for sub in subs {
      let row = RouteGroupSidebarRow()
      row.heightAnchor.constraint(equalToConstant: 36).isActive = true
      row.apply(
        name: sub.name,
        count: sub.members.count,
        symbol: "link",
        active: selection == .subscription(sub.id),
        drawsOwnHighlight: true,
        onSelect: { [weak self] in
          guard let self else { return }
          self.selection = .subscription(sub.id)
          self.render()
        },
        onContextMenu: { [weak self] anchor in
          guard let self else { return }
          SubscriptionRefreshMenu.present(
            store: self.store, groupID: sub.id, from: anchor,
            scope: .management(includeRename: true),
            context: self.interfaceCopy.context)
        })
      row.setAccessibilityIdentifier("group-sub-row-\(sub.id)")
      subscriptionsStack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: subscriptionsStack.widthAnchor).isActive = true
    }
  }

  func renderSidebar() {
    let hasCustom = !working.isEmpty
    customEmptyLabel.isHidden = hasCustom
    groupsTable.isHidden = !hasCustom
    groupsTableHeight?.constant = min(max(CGFloat(working.count) * 36, 36), 208)
    groupsTable.apply(
      rows: working.map { .init(id: $0.id, values: [$0.name]) },
      emptyMessage: interfaceCopy.text("action.routes.groups_custom_empty"),
      selectedID: nil)
    undo.isHidden = removed == nil
    rebuildSubscriptionsList()
  }

  func renderSubscriptionBar() {
    let isEN = interfaceCopy.context.language == .english
    if let subID = selectedSubscriptionID,
      let group = store.subscriptionGroups.first(where: { $0.id == subID })
    {
      subscriptionBar.isHidden = false
      let summary = store.subscription(subID)
      let displayName = summary?.name ?? group.name
      var parts: [String] = []
      if let host = summary?.host, !host.isEmpty, host != displayName {
        parts.append(host)
      }
      let quota = RouteSubscriptionQuotaBar.quotaSummary(
        for: summary, context: interfaceCopy.context
      ).text
      if !quota.isEmpty {
        parts.append(quota)
      } else {
        parts.append(isEN ? "\(group.members.count) routes" : "\(group.members.count) 条线路")
      }
      subscriptionBar.applySubscription(
        name: displayName,
        subtitle: parts.joined(separator: " · "),
        renameTitle: interfaceCopy.text("action.routes.groups_rename_short"),
        updateTitle: interfaceCopy.text("action.routes.groups_sub_update"),
        moreLabel: interfaceCopy.text("action.routes.groups_sub_more"),
        canRename: store.canRenameSubscriptions,
        canRefresh: store.canRefreshSubscription(subID))
    } else if let group = selectedCustomGroup {
      subscriptionBar.isHidden = false
      let validIDs = Set(store.nodes.filter { !$0.hidden }.map(\.id))
      let inCount = group.members.intersection(validIDs).count
      subscriptionBar.applyCustomGroup(
        name: group.name,
        subtitle: isEN ? "\(inCount) routes in group" : "已加入 \(inCount) 条线路",
        renameTitle: interfaceCopy.text("action.routes.groups_rename_short"),
        deleteTitle: interfaceCopy.text("action.routes.groups_delete_short"),
        canManage: store.canManageGroups)
    } else {
      subscriptionBar.isHidden = true
    }
  }

  func syncFilterLayout(isCustom: Bool) {
    guard lastFilterLayoutCustom != isCustom else { return }
    lastFilterLayoutCustom = isCustom
    for v in filterRow1.arrangedSubviews {
      filterRow1.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    for v in filterRow2.arrangedSubviews {
      filterRow2.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    if isCustom {
      for v: NSView in [search, memberFilterControl, selectAllButton] {
        filterRow1.addArrangedSubview(v)
      }
      for v: NSView in [chipReachable, chipIPv6, sourceChipsStack, filterSpacer, countLabel] {
        filterRow2.addArrangedSubview(v)
      }
      memberFilterControl.isHidden = false
      selectAllButton.isHidden = false
      sourceChipsStack.isHidden = false
      filterRow2.isHidden = false
    } else {
      for v: NSView in [search, chipReachable, chipIPv6, countLabel] {
        filterRow1.addArrangedSubview(v)
      }
      filterRow2.isHidden = true
    }
  }

  func renderMembers() {
    visibleIDs = filteredMemberIDs()
    let isEN = interfaceCopy.context.language == .english
    if let group = selectedCustomGroup {
      let validIDs = Set(store.nodes.filter { !$0.hidden }.map(\.id))
      let inGroupCount = group.members.intersection(validIDs).count
      let allChecked =
        !visibleIDs.isEmpty && visibleIDs.allSatisfy { group.members.contains($0) }
      selectAllButton.isEnabled = !visibleIDs.isEmpty && store.canManageGroups
      selectAllButton.title = interfaceCopy.text(
        allChecked ? "action.routes.groups_deselect_all" : "action.routes.groups_select_all")
      countLabel.stringValue =
        isEN
        ? "\(visibleIDs.count) shown · \(inGroupCount) in group"
        : "匹配 \(visibleIDs.count) · 组内 \(inGroupCount)"
      membersTable.apply(
        rows: visibleIDs.map { .init(id: $0, values: []) },
        emptyMessage: interfaceCopy.text("interface_detail.a058369d32"))
    } else if let subID = selectedSubscriptionID {
      let total = store.nodes.filter { !$0.hidden && "subscription:" + $0.sourceID == subID }.count
      countLabel.stringValue =
        isEN ? "\(visibleIDs.count) / \(total) shown" : "显示 \(visibleIDs.count) / \(total) 条"
      membersTable.apply(
        rows: visibleIDs.map { .init(id: $0, values: []) },
        emptyMessage: interfaceCopy.text("interface_detail.a058369d32"))
    } else {
      countLabel.stringValue = ""
      membersTable.apply(
        rows: [],
        emptyMessage: interfaceCopy.text("action.routes.groups_all_empty"))
    }
  }

  func resolvedLatency(
    for node: NodeProfile, info: RouteWorkbenchStore.Presentation,
    context: PresentationContext
  ) -> (text: String, color: NSColor, reachable: Bool, hasValue: Bool) {
    let isEN = context.language == .english
    let hasManual = info.latency.value != nil || info.latency.failure != nil || info.latency.running
    var text = hasManual ? info.latency.display(.latency, context: context) : ""
    var color = info.latency.latencyColor
    var reachable = node.testSummary?.success == true
    var hasValue = hasManual
    if !info.latency.running,
      let auto = store.routes?.usageMonitor.latestAutoLatency(
        for: node.id, configRevision: node.configRevision, network: store.physicalNetwork)
    {
      let manualAt = node.testSummary?.at ?? .distantPast
      if auto.at > manualAt || info.latency.value == nil {
        text =
          MeasurementFormatting.latency(auto.milliseconds)?.text
          ?? "\(Int(auto.milliseconds.rounded())) ms"
        switch MeasurementFormatting.latencyGrade(auto.milliseconds) {
        case .good: color = PaxTheme.Color.healthy
        case .moderate: color = PaxTheme.Color.warning
        case .slow: color = PaxTheme.Color.error
        case .unknown: color = PaxTheme.Color.textSecondary
        }
        reachable = true
        hasValue = true
      }
    }
    if !hasValue {
      return (isEN ? "Untested" : "未检测", PaxTheme.Routes.muted, false, false)
    }
    return (text, color, reachable, true)
  }

  func memberCell(_ id: String, column: Int) -> NSView? {
    guard let node = store.node(id) else { return nil }
    let ctx = interfaceCopy.context
    let info = store.info(id, context: ctx)
    let resolved = resolvedLatency(for: node, info: info, context: ctx)
    switch column {
    case 0:
      if let group = selectedCustomGroup {
        let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleCheck(_:)))
        check.imagePosition = .imageOnly
        check.identifier = .init(id)
        check.focusRingType = .none
        check.state = group.members.contains(id) ? .on : .off
        check.isEnabled = store.canManageGroups
        check.setAccessibilityLabel(interfaceCopy.text("interface_detail.fa2c54768f") + node.name)
        return RouteGroupCenteredView(check)
      }
      let dotColor: NSColor
      if resolved.reachable {
        dotColor = PaxTheme.DashboardColor.green
      } else if node.testSummary?.success == false {
        dotColor = PaxTheme.DashboardColor.red
      } else {
        dotColor = PaxTheme.Routes.muted.withAlphaComponent(0.45)
      }
      return RouteGroupStatusDot(color: dotColor)
    case 1:
      let subtitle: String
      if selectedSubscriptionID != nil {
        subtitle = [
          node.protocolName.uppercased(),
          node.transport.uppercased(),
          node.security.uppercased(),
        ].filter { !$0.isEmpty && $0 != "NONE" }.joined(separator: " · ")
      } else {
        subtitle =
          node.sourceID.isEmpty
          ? interfaceCopy.text("action.routes.local_routes")
          : (store.subscription("subscription:" + node.sourceID)?.name
            ?? interfaceCopy.text("action.routes.local_routes"))
      }
      return RouteGroupMemberNameCell(name: node.name, source: subtitle)
    case 2:
      let isEN = ctx.language == .english
      let text =
        info.exitLocation.map { ExitLocationPresentation.compactRegion($0, context: ctx) }
        ?? (isEN ? "Not fetched" : "未获取")
      let label = PaxText.label(
        text, font: PaxTheme.Typography.caption(), secondary: info.exitLocation == nil)
      label.lineBreakMode = .byTruncatingTail
      return label
    case 3:
      let label = PaxText.label(
        resolved.text,
        font: resolved.hasValue
          ? PaxTheme.Typography.metric(size: PaxTheme.Routes.metaFont)
          : PaxTheme.Typography.caption(),
        secondary: !resolved.hasValue)
      label.alignment = .center
      if resolved.hasValue { label.textColor = resolved.color }
      return label
    default:
      let isEN = ctx.language == .english
      let stack = NSStackView()
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = PaxTheme.Spacing.xs
      if info.cfIP != nil {
        stack.addArrangedSubview(PaxFeatureTag("CF", tone: .blue))
      }
      if info.chain != nil {
        stack.addArrangedSubview(
          PaxFeatureTag(interfaceCopy.text("action.routes.chain_proxy"), tone: .purple))
      }
      if node.security == "tls" && node.tlsPolicy?.mode == .skipVerify {
        stack.addArrangedSubview(
          PaxFeatureTag(isEN ? "Unverified TLS" : "未校验证书", tone: .amber))
      }
      for b in RouteDetailController.ipSupportBadges(for: node, isEN: isEN) {
        stack.addArrangedSubview(PaxFeatureTag(b.title, tone: b.tone))
      }
      let legacyHint = RouteDetailController.legacyDualStackHint(for: node, isEN: isEN)
      if stack.arrangedSubviews.isEmpty {
        let empty = PaxText.label("—", font: PaxTheme.Typography.caption(), secondary: true)
        empty.toolTip = legacyHint
        return empty
      }
      stack.toolTip = legacyHint
      return stack
    }
  }
}
