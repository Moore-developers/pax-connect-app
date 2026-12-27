import AppKit
import PaxCore
import PaxUI

extension RouteWorkbenchViewController {
  func menu(_ id: String) -> NSMenu {
    if selectedTableIDs.count >= 2 && selectedTableIDs.contains(id) {
      return multiSelectionMenu(Array(selectedTableIDs))
    }
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.delegate = destructiveTitles
    for (title, symbol, command) in [
      (
        store.isCurrent(id)
          ? self.interfaceCopy.text("routes.current")
          : store.isSelected(id)
            ? self.interfaceCopy.text("routes.selected")
            : self.interfaceCopy.text("interface_detail.805482461e"),
        "arrow.left.arrow.right", "use"
      ),
      (self.interfaceCopy.text("interface_detail.a748cc074f"), "info.circle", "details"),
      (self.interfaceCopy.text("routes.usage_view"), "arrow.up.arrow.down", "usage"),
      (
        store.isChecking(id)
          ? self.interfaceCopy.text("action.routes.stop_check")
          : self.interfaceCopy.text("action.routes.check_route"), "waveform.path.ecg", "test"
      ),
      (
        store.isDownloading(id)
          ? (store.isDownloadQueued(id)
            ? self.interfaceCopy.text("interface_detail.16c1f9b337")
            : self.interfaceCopy.text("interface_detail.4a372f90da"))
          : self.interfaceCopy.text("action.routes.speed_test"),
        "arrow.down", "speed"
      ),
      (self.interfaceCopy.text("interface_detail.9397f2ba6f"), "qrcode", "share"),
      (self.interfaceCopy.text("interface_detail.b2b5b9fafa"), "pencil", "edit"),
      (self.interfaceCopy.text("interface_detail.ea3ab3e97a"), "network", "chain"),
      (self.interfaceCopy.text("interface_detail.e7d3d4b526"), "trash", "remove"),
    ] {
      if command == "test" || command == "edit" { menu.addItem(.separator()) }
      let item = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: "")
      item.target = self
      item.image = PaxRouteIcon.image(symbol)
      item.preferVisibleImage()
      item.representedObject = [id, command]
      item.isEnabled =
        !(command == "use" && (store.isCurrent(id) || store.isSelected(id)))
        && !(command == "chain" && store.info(id, context: self.interfaceCopy.context).chain != nil)
        && !(command == "remove" && store.isCurrent(id))
      if command == "use" { item.isEnabled = item.isEnabled && store.canSelectRoute }
      if command == "usage" { item.isEnabled = table.canShowUsage(id) }
      if command == "edit" || command == "remove" {
        item.isEnabled = item.isEnabled && store.canEdit
      }
      if command == "speed" {
        item.isEnabled = store.isDownloading(id) || store.canDownload(id)
        if !store.isDownloading(id) {
          item.toolTip = self.interfaceCopy.text("action.routes.speed_test_hint")
        }
      }
      if command == "test" { item.isEnabled = store.isChecking(id) || store.canTest(id) }
      if !store.canManage && command != "test" && command != "use" && command != "details"
        && command != "edit"
        && command != "remove" && command != "speed" && command != "share"
        && command != "usage"
      {
        item.isEnabled = false
        item.toolTip = self.interfaceCopy.text("interface_detail.081d60fb80")
      }
      if command == "remove" { destructiveTitles.mark(item) }
      menu.addItem(item)
      if command == "usage" {
        let groupItem = NSMenuItem(
          title: self.interfaceCopy.text("action.routes.group"), action: nil, keyEquivalent: "")
        groupItem.image = PaxRouteIcon.image("folder")
        groupItem.preferVisibleImage()
        groupItem.isEnabled = store.canManageGroups
        groupItem.submenu = RouteGroupPicker.makeRowGroupSubmenu(
          routeID: id, anchor: table, store: store, context: interfaceCopy.context
        ) { [weak self] in
          self?.manageGroups()
        }
        menu.addItem(groupItem)
      }
    }
    return menu
  }
  @objc func menuAction(_ item: NSMenuItem) {
    guard let values = item.representedObject as? [String], values.count == 2 else { return }
    let id = values[0]
    switch values[1] {
    case "usage": table.showUsageReadout(id)
    case "use": store.perform(.use(id))
    case "test":
      if store.isChecking(id) {
        store.stopCheck(id)
      } else {
        store.perform(.test(id, .latency))
      }
    case "speed":
      if store.isDownloading(id) {
        store.stopDownload(id)
      } else {
        store.perform(.test(id, .speed))
      }
    case "details":
      presentRouteModal(
        RouteDetailController(store: store, id: id, editing: false, tooltip: tooltip))
    case "edit":
      if store.info(id, context: interfaceCopy.context).chain != nil {
        presentRouteModal(
          RouteChainController(store: store, editingID: id) { [weak self] in
            guard let self else { return }
            self.render()
            self.autoProbeNewRoute(id)
          })
      } else {
        presentRouteModal(
          RouteDetailController(store: store, id: id, editing: true, tooltip: tooltip))
      }
    case "share": shareRoute(id)
    case "chain":
      presentRouteModal(
        RouteChainController(store: store, finalID: id) { [weak self] createdID, activate in
          guard let self else { return }
          self.search.stringValue = ""
          self.readingList = false
          if !createdID.isEmpty {
            self.revealRouteID = createdID
            self.render()
            if activate && self.store.canSelectRoute {
              self.store.perform(.use(createdID))
            }
            self.autoProbeNewRoute(createdID)
          } else {
            self.render()
          }
        })
    case "remove":
      guard let window = view.window else { return }
      let alert = NSAlert()
      alert.messageText = self.interfaceCopy.text("interface_detail.4ab782b36d")
      alert.informativeText = self.interfaceCopy.text("interface_detail.77e28591dc")
      alert.addButton(withTitle: self.interfaceCopy.text("common.cancel"))
      alert.addButton(withTitle: self.interfaceCopy.text("ai_usage.delete"))
      alert.beginSheetModal(for: window) { [weak self] result in
        if result == .alertSecondButtonReturn { self?.store.perform(.remove(id)) }
      }
    default: break
    }
  }
  func bindWorkbenchBanners() {
    batchBar.onSelectAll = { [weak self] in
      self?.table.selectAllRows()
    }
    batchBar.onClear = { [weak self] in self?.exitBatchSelectionMode() }
    batchBar.onAssignGroup = { [weak self] anchor in self?.presentBatchGroupMenu(from: anchor) }
    batchBar.onTestSelected = { [weak self] in self?.testSelectedRoutes() }
    batchBar.onDeleteSelected = { [weak self] in self?.confirmDeleteSelectedRoutes() }
  }
  private func presentBatchGroupMenu(from anchor: NSView) {
    let ids = Array(selectedTableIDs)
    guard !ids.isEmpty, store.canManageGroups else { return }
    let activeGroupID =
      store.groups.contains(where: { $0.id == store.selectedGroup }) ? store.selectedGroup : nil
    RouteGroupPicker.presentBatchMenu(
      from: anchor, routeIDs: ids, activeGroupID: activeGroupID, store: store,
      context: interfaceCopy.context,
      onManageGroups: { [weak self] in self?.manageGroups() },
      onDone: { [weak self] in self?.exitBatchSelectionMode() })
  }
  func presentSubscriptionRefreshMenu(_ groupID: String, from anchor: NSView) {
    SubscriptionRefreshMenu.present(
      store: store, groupID: groupID, from: anchor, scope: .refreshChannels,
      context: interfaceCopy.context)
  }
  func presentSubscriptionManagementMenu(_ groupID: String, from anchor: NSView) {
    SubscriptionRefreshMenu.present(
      store: store, groupID: groupID, from: anchor, scope: .management(includeRename: true),
      context: interfaceCopy.context)
  }
  @objc func toggleBatchSelectionMode() {
    batchSelectionMode.toggle()
    table.toggleSelectionOnClick = batchSelectionMode
    if !batchSelectionMode {
      table.clearSelection()
      selectedTableIDs = []
    }
    updateBatchSelectionBar()
  }
  func exitBatchSelectionMode() {
    batchSelectionMode = false
    table.toggleSelectionOnClick = false
    table.clearSelection()
    selectedTableIDs = []
    updateBatchSelectionBar()
  }
  func updateBatchSelectionBar() {
    let deletable = selectedTableIDs.filter { !store.isCurrent($0) }
    let activeProtected = deletable.count < selectedTableIDs.count
    let isEN = interfaceCopy.context.language == .english
    selectButton.title =
      batchSelectionMode ? (isEN ? "Done" : "退出多选") : (isEN ? "Select" : "多选")
    batchBar.apply(
      batchMode: batchSelectionMode, selectedCount: selectedTableIDs.count,
      deletableCount: deletable.count, activeProtected: activeProtected, canDelete: store.canEdit,
      context: interfaceCopy.context)
  }
  private func multiSelectionMenu(_ ids: [String]) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.delegate = destructiveTitles
    let testItem = NSMenuItem(
      title: interfaceCopy.text(
        "action.routes.check_selected_count", ["count": "\(ids.count)"]),
      action: #selector(batchTestMenuAction), keyEquivalent: "")
    testItem.target = self
    testItem.image = PaxRouteIcon.image("waveform.path.ecg")
    testItem.preferVisibleImage()
    menu.addItem(testItem)
    menu.addItem(.separator())
    let deletableCount = ids.filter { !store.isCurrent($0) }.count
    let delItem = NSMenuItem(
      title: "删除所选 \(deletableCount) 条线路…", action: #selector(batchDeleteMenuAction),
      keyEquivalent: "")
    delItem.target = self
    delItem.image = PaxRouteIcon.image("trash")
    delItem.preferVisibleImage()
    delItem.isEnabled = store.canEdit && deletableCount > 0
    destructiveTitles.mark(delItem)
    menu.addItem(delItem)
    return menu
  }
  @objc private func batchTestMenuAction() { testSelectedRoutes() }
  @objc private func batchDeleteMenuAction() { confirmDeleteSelectedRoutes() }
  private func testSelectedRoutes() {
    let targets = store.visible.filter { selectedTableIDs.contains($0.id) }
    guard !targets.isEmpty else { return }
    store.performTest(targets, kind: .latency, forceRefresh: false)
  }
  func confirmDeleteSelectedRoutes() {
    let ids = Array(selectedTableIDs)
    guard !ids.isEmpty else { return }
    let deletable = ids.filter { !store.isCurrent($0) }
    guard !deletable.isEmpty else { return }
    let skipped = ids.count - deletable.count
    let detail =
      skipped > 0
      ? "将从目录删除 \(deletable.count) 条线路（\(skipped) 条当前使用中将自动跳过）。订阅来源线路会隐藏并可恢复。"
      : "将从目录删除 \(deletable.count) 条线路；订阅来源线路会隐藏并可恢复。"
    confirmBatchDelete(deletable, title: "删除所选 \(deletable.count) 条线路？", detail: detail)
  }
  private func confirmBatchDelete(_ ids: [String], title: String, detail: String) {
    guard let window = view.window else { return }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: self.interfaceCopy.text("common.cancel"))
    alert.addButton(withTitle: self.interfaceCopy.text("ai_usage.delete"))
    alert.beginSheetModal(for: window) { [weak self] result in
      guard result == .alertSecondButtonReturn, let self else { return }
      Task { @MainActor in
        do {
          _ = try await self.store.routes?.deleteRoutes(ids)
          self.table.clearSelection()
          self.selectedTableIDs = []
          self.updateBatchSelectionBar()
        } catch {
          // RoutesStore.deleteRoutes already records the user-facing error message.
        }
      }
    }
  }
  @objc func diagnoseTrafficPath() {
    guard let diagnostics = store.connectionStore?.trafficPathStore else { return }
    presentRouteModal(TrafficPathController(store: diagnostics, connection: store.connectionStore))
  }
  @objc func reconnectProxy() {
    guard let connection = store.connectionStore else { return }
    Task { await connection.reconnectProxy() }
  }
  @objc func openAddRoute() {
    if store.canImport {
      importRoutes()
    } else {
      createProxy()
    }
  }
  @objc func createProxy() {
    presentRouteModal(
      RouteProxyController(
        store: store,
        onSwitchToImport: store.canImport ? { [weak self] in self?.importRoutes() } : nil
      ) { [weak self] id in
        guard let self else { return }
        self.search.stringValue = ""
        self.readingList = false
        self.revealRouteID = id
        self.render()
        self.autoProbeNewRoute(id)
      })
  }
  private func autoProbeNewRoute(_ id: String) {
    guard let routes = store.routes else {
      store.perform(.test(id, .latency))
      return
    }
    Task { @MainActor [weak self] in
      guard let self else { return }
      if self.store.canTest(id), let route = self.store.node(id) {
        await routes.perform(.test(route))
      }
    }
  }
  @objc func searchChanged() {
    let query = search.stringValue
    searchDebounceTask?.cancel()
    if query.isEmpty {
      store.perform(.search(""))
      return
    }
    searchDebounceTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      self?.store.perform(.search(query))
    }
  }
  @objc func resetSorting() { store.perform(.sort(.source)) }
  @objc func refresh() {
    SubscriptionRefreshMenu.present(
      store: store, groupID: store.selectedGroup, from: refreshButton, scope: .all,
      context: self.interfaceCopy.context)
  }
  func updateCheckSplitButton(nodes: [NodeProfile]) {
    let hasLocalRunning =
      !store.isLive
      && nodes.contains { n in
        let p = store.rowInfo(n.id, context: interfaceCopy.context)
        return p.latency.running || p.speed.running
      }
    let isRunning = store.hasActiveChecks || hasLocalRunning
    testButton.isRunning = isRunning
    testButton.primaryTitle =
      isRunning
      ? interfaceCopy.text("action.routes.stop_check")
      : interfaceCopy.text("action.routes.check_routes")
    testButton.primarySymbol = isRunning ? "stop.fill" : "waveform.path.ecg"
    testButton.isPrimaryEnabled =
      isRunning
      || (!nodes.isEmpty
        && (store.canBatchTest || nodes.contains { store.canTest($0.id) }))
    testButton.isMenuEnabled = !nodes.isEmpty || store.hasDownload
    testButton.menuAccessibilityLabel = interfaceCopy.text("action.routes.more_check_actions")
  }
  func handlePrimaryCheckAction() {
    if testButton.isRunning {
      store.stopAllChecks()
    } else {
      store.performTest(store.visible, kind: .latency, forceRefresh: false)
    }
  }
  func presentCheckMenu(from anchor: NSView) {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let refreshItem = NSMenuItem(
      title: interfaceCopy.text("action.routes.refresh_routes"),
      action: #selector(refreshRoutesAction), keyEquivalent: "")
    refreshItem.target = self
    refreshItem.image = PaxRouteIcon.image("arrow.clockwise")
    refreshItem.preferVisibleImage()
    refreshItem.toolTip = interfaceCopy.text("action.routes.refresh_routes_hint")
    refreshItem.isEnabled =
      !store.visible.isEmpty && store.canBatchTest && !store.hasLatencyTests
    menu.addItem(refreshItem)

    let speedItem = NSMenuItem(
      title: store.hasDownload
        ? interfaceCopy.text("action.routes.stop_download")
        : interfaceCopy.text("action.routes.speed_test"),
      action: store.hasDownload ? #selector(stopDownloads) : #selector(speedTestVisibleAction),
      keyEquivalent: "")
    speedItem.target = self
    speedItem.image = PaxRouteIcon.image("arrow.down")
    speedItem.preferVisibleImage()
    speedItem.toolTip = interfaceCopy.text("action.routes.speed_test_hint")
    speedItem.isEnabled = store.hasDownload || (!store.visible.isEmpty && store.canBatchDownload)
    menu.addItem(speedItem)

    let y = anchor.isFlipped ? anchor.bounds.maxY + 2 : -2
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: anchor)
  }
  @objc private func refreshRoutesAction() {
    store.performTest(store.visible, kind: .latency, forceRefresh: true)
  }
  @objc private func speedTestVisibleAction() {
    store.performTest(store.visible, kind: .speed, forceRefresh: false)
  }

  @objc func stopExitQueries() { store.stopExitQueries() }
  @objc func stopTests() { store.stopTests() }
  @objc func stopDownloads() { store.stopDownload() }
  @objc func confirmCertificates() {
    presentRouteModal(RouteTLSBatchController(store: store))
  }
  func showImport(initialInput: String? = nil) { importRoutes(initialInput: initialInput) }
  @objc func importRoutes() { importRoutes(initialInput: nil) }
  private func importRoutes(initialInput: String?) {
    presentRouteModal(
      RouteImportController(
        store: store,
        initialInput: initialInput,
        onSwitchToManual: store.canCreateProxy ? { [weak self] in self?.createProxy() } : nil))
  }
  @objc func manageGroups() {
    guard store.canManageGroups else { return }
    presentRouteModal(RouteGroupsController(store: store))
  }
}
