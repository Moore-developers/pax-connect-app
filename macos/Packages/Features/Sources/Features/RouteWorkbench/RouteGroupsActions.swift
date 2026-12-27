import AppKit
import PaxCore
import PaxUI

/// Instant-save mutations, filtering, and sidebar actions for RouteGroupsController.
extension RouteGroupsController {
  func filteredMemberIDs() -> [String] {
    let ctx = interfaceCopy.context
    let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let nodes: [NodeProfile]
    switch selection {
    case .custom(let id):
      guard let group = working.first(where: { $0.id == id }) else { return [] }
      nodes = store.nodes.filter { node in
        guard !node.hidden else { return false }
        switch memberFilter {
        case .all: break
        case .included: guard group.members.contains(node.id) else { return false }
        case .excluded: guard !group.members.contains(node.id) else { return false }
        }
        if let chipSourceID, "subscription:" + node.sourceID != chipSourceID { return false }
        return true
      }
    case .subscription(let subID):
      nodes = store.nodes.filter { !$0.hidden && "subscription:" + $0.sourceID == subID }
    case nil:
      return []
    }
    return nodes.filter { node in
      let info = store.info(node.id, context: ctx)
      if chipOnlyReachable {
        let hasAuto =
          store.routes?.usageMonitor.latestAutoLatency(
            for: node.id, configRevision: node.configRevision, network: store.physicalNetwork)
          != nil
        if node.testSummary?.success != true && !hasAuto { return false }
      }
      if chipOnlyIPv6 && node.exitSummary?.ipv6Support != "supported" { return false }
      guard !query.isEmpty else { return true }
      let region = info.exitLocation.map { ExitLocationPresentation.region($0, context: ctx) } ?? ""
      let sourceName =
        node.sourceID.isEmpty
        ? interfaceCopy.text("action.routes.local_routes")
        : (store.subscription("subscription:" + node.sourceID)?.name ?? "")
      let ipv4 = node.exitSummary?.ipv4Support == "supported" ? "ipv4" : ""
      let ipv6 =
        node.exitSummary?.ipv6Support == "supported"
        ? "ipv6"
        : (node.exitSummary?.ipv6Support == "unsupported" ? "无 ipv6" : "")
      let cf = info.cfIP != nil ? "cf" : ""
      let chain = info.chain != nil ? "链式 chain" : ""
      let haystack = [
        node.name, node.protocolName, node.server, sourceName, region,
        node.exitSummary?.location?.countryCode ?? "", ipv4, ipv6, cf, chain,
      ].joined(separator: " ").lowercased()
      return haystack.contains(query)
    }.map(\.id)
  }

  func toggle(_ id: String) {
    guard case .custom(let groupID) = selection,
      let index = working.firstIndex(where: { $0.id == groupID })
    else { return }
    if working[index].members.contains(id) {
      working[index].members.remove(id)
    } else {
      for i in working.indices where i != index { working[i].members.remove(id) }
      working[index].members.insert(id)
    }
    renderMembers()
    renderSidebar()
    commitWorkingGroups()
  }

  @objc func toggleCheck(_ sender: NSButton) {
    if let id = sender.identifier?.rawValue { toggle(id) }
  }

  @objc func toggleAllFiltered() {
    guard case .custom(let groupID) = selection, !visibleIDs.isEmpty,
      let index = working.firstIndex(where: { $0.id == groupID })
    else { return }
    let targetSet = Set(visibleIDs)
    let allChecked = targetSet.isSubset(of: working[index].members)
    if allChecked {
      working[index].members.subtract(targetSet)
    } else {
      for i in working.indices where i != index { working[i].members.subtract(targetSet) }
      working[index].members.formUnion(targetSet)
    }
    renderMembers()
    renderSidebar()
    commitWorkingGroups()
  }

  @objc func searchChanged() { renderMembers() }

  @objc func filterSegmentChanged(_ sender: NSSegmentedControl) {
    memberFilter = MemberFilter(rawValue: sender.selectedSegment) ?? .all
    renderMembers()
  }

  @objc func toggleReachableChip() {
    chipOnlyReachable.toggle()
    render()
  }

  @objc func toggleIPv6Chip() {
    chipOnlyIPv6.toggle()
    render()
  }

  @objc func toggleSourceChip(_ sender: RouteGroupFilterChip) {
    let tapped = sender.identifier?.rawValue
    chipSourceID = (chipSourceID == tapped) ? nil : tapped
    render()
  }

  @objc func newGroup() { showNameEditor(groupID: nil) }

  func showNameEditor(groupID: String?, anchor: NSView? = nil) {
    guard newButton.window != nil else { return }
    namePopover?.performClose(nil)
    let current = groupID.flatMap { id in working.first { $0.id == id } }
    guard groupID == nil || current != nil else { return }
    let popover = NSPopover()
    let editor = RouteGroupNameController(
      mode: current.map { .rename($0.name) } ?? .create, context: interfaceCopy.context
    ) { [weak self] value in
      guard let self else { return }
      let name = try RouteWorkbenchStore.validatedGroupName(
        value, existing: Set(self.working.filter { $0.id != groupID }.map(\.name)))
      if let groupID {
        guard let index = self.working.firstIndex(where: { $0.id == groupID }) else {
          throw RouteWorkbenchStore.EditError(
            self.interfaceCopy.text("interface_detail.46c3b7cfa9"))
        }
        self.working[index].name = name
      } else {
        let id = UUID().uuidString.lowercased()
        self.working.append(.init(id: id, name: name, members: []))
        self.selection = .custom(id)
      }
      self.render()
      self.commitWorkingGroups()
    } dismiss: { [weak popover] in
      popover?.performClose(nil)
    }
    popover.contentViewController = editor
    popover.behavior = .transient
    popover.applyMotionPreference()
    popover.delegate = self
    namePopover = popover
    if let anchor, anchor.window != nil {
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    } else if let groupID, let rect = groupsTable.revealRow(groupID) {
      popover.show(relativeTo: rect, of: groupsTable, preferredEdge: .maxX)
    } else {
      popover.show(relativeTo: newButton.bounds, of: newButton, preferredEdge: .maxX)
    }
  }

  func showSubscriptionRenameEditor(subID: String, anchor: NSView) {
    guard anchor.window != nil, store.canRenameSubscriptions,
      let source = store.subscription(subID)
    else { return }
    namePopover?.performClose(nil)
    let popover = NSPopover()
    let editor = RouteGroupNameController(
      mode: .rename(source.name), context: interfaceCopy.context,
      titleOverride: interfaceCopy.text("action.routes.groups_rename_sub_title"),
      placeholderOverride: source.name,
      hintOverride: interfaceCopy.text("action.routes.groups_rename_sub_hint")
    ) { [weak self] value in
      guard let self else { return }
      let others = Set(self.store.subscriptionGroups.filter { $0.id != subID }.map(\.name))
      let validated = try RouteWorkbenchStore.validatedSubscriptionName(value, existing: others)
      self.pane.status.stringValue = self.interfaceCopy.text("action.routes.groups_saving")
      self.pane.status.textColor = PaxTheme.Routes.muted
      self.pane.status.isHidden = false
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          _ = try await self.store.renameSubscriptionGroup(
            subID, name: validated, expectedRevision: self.store.catalogRevision)
          self.pane.status.stringValue = self.interfaceCopy.text("action.routes.groups_saved")
          self.pane.status.textColor = PaxTheme.Routes.muted
          self.pane.status.isHidden = false
          self.rebuildSubscriptionsList()
          self.renderSubscriptionBar()
        } catch {
          self.showError(error)
        }
      }
    } dismiss: { [weak popover] in
      popover?.performClose(nil)
    }
    popover.contentViewController = editor
    popover.behavior = .transient
    popover.applyMotionPreference()
    popover.delegate = self
    namePopover = popover
    let edge: NSRectEdge = anchor === subscriptionBar.renameButton ? .maxY : .maxX
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
  }

  func move(_ id: String, to index: Int) {
    guard let old = working.firstIndex(where: { $0.id == id }), working.indices.contains(index)
    else { return }
    let group = working.remove(at: old)
    working.insert(group, at: index)
    renderSidebar()
    commitWorkingGroups()
  }

  func deleteGroup(id: String) {
    guard let index = working.firstIndex(where: { $0.id == id }) else { return }
    removed = (working[index], index)
    working.remove(at: index)
    if selection == .custom(id) {
      selection =
        working.first.map { .custom($0.id) }
        ?? store.subscriptionGroups.first.map { .subscription($0.id) }
    }
    render()
    commitWorkingGroups()
  }

  @objc func restoreGroup() {
    guard let (group, index) = removed else { return }
    working.insert(group, at: min(index, working.count))
    selection = .custom(group.id)
    removed = nil
    render()
    commitWorkingGroups()
  }

  func groupMenu(_ id: String) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.delegate = destructiveTitles
    guard let index = working.firstIndex(where: { $0.id == id }) else { return menu }
    for (title, command, symbol) in [
      (self.interfaceCopy.text("interface_detail.523be37de2"), "rename", "pencil"),
      (self.interfaceCopy.text("interface_detail.f853a70b12"), "up", "arrow.up"),
      (self.interfaceCopy.text("interface_detail.e75e8b4e5c"), "down", "arrow.down"),
      (self.interfaceCopy.text("interface_detail.7605c1d82e"), "delete", "trash"),
    ] {
      let item = NSMenuItem(title: title, action: #selector(groupAction(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = [id, command]
      item.image = PaxIcon.image(symbol)
      item.preferVisibleImage()
      item.isEnabled =
        (command == "delete" || command == "rename")
        || (command == "up" ? index > 0 : index < working.count - 1)
      if command == "delete" { destructiveTitles.mark(item) }
      menu.addItem(item)
    }
    return menu
  }

  @objc func groupAction(_ item: NSMenuItem) {
    guard let args = item.representedObject as? [String], args.count == 2,
      let index = working.firstIndex(where: { $0.id == args[0] })
    else { return }
    if args[1] == "rename" {
      showNameEditor(groupID: args[0])
    } else if args[1] == "delete" {
      deleteGroup(id: args[0])
    } else {
      move(args[0], to: index + (args[1] == "up" ? -1 : 1))
    }
  }

  /// Coalesced instant-save: serializes saves in a single loop so rapid ticks never race.
  func commitWorkingGroups() {
    if !store.isLive {
      do {
        try store.replaceGroups(working)
        pane.status.stringValue = interfaceCopy.text("action.routes.groups_saved")
        pane.status.textColor = PaxTheme.Routes.muted
        pane.status.isHidden = false
      } catch {
        showError(error)
      }
      return
    }
    if saving {
      pendingResave = true
      return
    }
    saving = true
    pendingResave = false
    pane.status.stringValue = interfaceCopy.text("action.routes.groups_saving")
    pane.status.textColor = PaxTheme.Routes.muted
    pane.status.isHidden = false
    saveTask = Task { @MainActor [weak self] in
      guard let self else { return }
      while true {
        let snapshot = self.working
        do {
          try await self.store.saveGroups(snapshot, expectedRevision: self.store.catalogRevision)
        } catch {
          do {
            try await self.store.saveGroups(snapshot, expectedRevision: self.store.catalogRevision)
          } catch {
            self.saving = false
            self.pendingResave = false
            self.showError(error)
            return
          }
        }
        if self.pendingResave {
          self.pendingResave = false
          continue
        }
        self.saving = false
        self.pane.status.stringValue = self.interfaceCopy.text("action.routes.groups_saved")
        self.pane.status.textColor = PaxTheme.Routes.muted
        self.pane.status.isHidden = false
        return
      }
    }
  }
}
