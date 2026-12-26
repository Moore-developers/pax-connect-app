import AppKit
import PaxCore
import PaxUI

/// Dual-section route groups organizer (Custom Groups + Subscriptions) with instant save.
@MainActor
final class RouteGroupsController: RouteModalController, NSPopoverDelegate {
  override var localizedTitleKey: String? { "action.routes.groups_title" }
  override var localizedSubtitleKey: String? { "action.routes.groups_subtitle" }
  override var maximumPresentationWidth: CGFloat? { 920 }

  enum MemberFilter: Int { case all = 0, included = 1, excluded = 2 }
  enum SidebarSelection: Equatable {
    case custom(String)
    case subscription(String)
  }

  let store: RouteWorkbenchStore
  var working: [RouteWorkbenchStore.Group]
  var selection: SidebarSelection?
  var removed: (RouteWorkbenchStore.Group, Int)?
  var saving = false
  var pendingResave = false
  var saveTask: Task<Void, Never>?
  var memberFilter: MemberFilter = .all
  var chipOnlyReachable = false
  var chipOnlyIPv6 = false
  var chipSourceID: String?
  var visibleIDs: [String] = []

  let search = PaxRouteSearchField()
  let memberFilterControl = NSSegmentedControl()
  let selectAllButton = PaxRouteButton("全选当前", style: .quiet)
  let chipReachable = RouteGroupFilterChip(title: "仅可用", target: nil, action: nil)
  let chipIPv6 = RouteGroupFilterChip(title: "支持 IPv6", target: nil, action: nil)
  let sourceChipsStack = NSStackView()
  let countLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  let filterRow1 = NSStackView()
  let filterRow2 = NSStackView()
  let filterSpacer = NSView()
  var lastFilterLayoutCustom: Bool?
  let subscriptionBar = RouteGroupsSubscriptionBar()
  let customEmptyLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  let subSectionDivider = RouteGroupsDivider(orientation: .horizontal, color: { PaxTheme.Routes.line })
  let subSectionHeader = NSStackView()
  let subCountLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  let subscriptionsStack = NSStackView()
  let subscriptionsScroll = NSScrollView()
  var groupsTableHeight: NSLayoutConstraint?

  lazy var undo = PaxRouteButton(
    self.interfaceCopy.text("rules_ui.undo_deletion"), symbol: "arrow.uturn.backward", style: .quiet)
  lazy var newButton = PaxRouteButton(
    self.interfaceCopy.text("action.routes.new_group"), symbol: "plus", style: .secondary)
  var namePopover: NSPopover?
  let destructiveTitles = PaxMenuDestructiveTitles()

  lazy var groupsTable = PaxDataTable(
    columns: [.init(self.interfaceCopy.text("action.routes.group"), width: 0, sortable: false)],
    metrics: .init(
      rowHeight: 36, headerHeight: 0, rounded: false, rowSeparators: false,
      selectionInset: 4, background: .clear, headerBackground: .clear),
    selection: .browse, scrollMode: .fixedHeader)

  lazy var membersTable = PaxDataTable(
    columns: [
      .init("", width: 38, growth: 0, inset: 0, sortable: false),
      .init(
        self.interfaceCopy.text("routes.column.name"), width: 170, growth: 2.2,
        symbol: "point.3.connected.trianglepath.dotted", sortable: false),
      .init(
        self.interfaceCopy.text("action.routes.groups_column_region"), width: 120, growth: 1.3,
        symbol: "globe", sortable: false),
      .init(
        self.interfaceCopy.text("action.routes.groups_column_latency"), width: 76, growth: 0.7,
        alignment: .center, symbol: "timer", sortable: false),
      .init(
        self.interfaceCopy.text("rules_ui.features"), width: 128, growth: 1.1,
        symbol: "tag", sortable: false),
    ],
    metrics: .init(
      rowHeight: PaxTheme.Table.memberRow, headerHeight: PaxTheme.Table.compactHeader,
      rounded: false, background: PaxTheme.Routes.card,
      headerBackground: PaxTheme.Color.workspace),
    selection: .browse, scrollMode: .fixedHeader)

  var selectedCustomGroup: RouteWorkbenchStore.Group? {
    guard case .custom(let id) = selection else { return nil }
    return working.first { $0.id == id }
  }

  var selectedSubscriptionID: String? {
    guard case .subscription(let id) = selection else { return nil }
    return store.subscriptionGroups.contains(where: { $0.id == id }) ? id : nil
  }

  init(store: RouteWorkbenchStore) {
    self.store = store
    self.working = store.groups
    self.selection =
      store.groups.first.map { .custom($0.id) }
      ?? store.subscriptionGroups.first.map { .subscription($0.id) }
    super.init(
      title: "管理分组", subtitle: "一条线路可加入多个分组，所有改动自动保存。",
      size: NSSize(width: 920, height: 560), symbol: "folder")
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    super.loadView()
    newButton.controlSize = .small
    newButton.target = self
    newButton.action = #selector(newGroup)
    newButton.setAccessibilityLabel(self.interfaceCopy.text("action.routes.new_group"))
    newButton.setAccessibilityIdentifier("group-new")
    undo.controlSize = .small
    undo.target = self
    undo.action = #selector(restoreGroup)

    let sidebarPanel = buildSidebarPanel()
    let editorPanel = buildEditorPanel()
    let splitDivider = RouteGroupsDivider(orientation: .vertical)

    let splitFrame = RouteGroupsBorderedSurface(
      radius: 10, borderWidth: 1,
      surface: { PaxTheme.Routes.card },
      border: { PaxTheme.Routes.edge })
    for child in [sidebarPanel, splitDivider, editorPanel] {
      child.translatesAutoresizingMaskIntoConstraints = false
      splitFrame.addSubview(child)
    }
    NSLayoutConstraint.activate([
      sidebarPanel.leadingAnchor.constraint(equalTo: splitFrame.leadingAnchor),
      sidebarPanel.topAnchor.constraint(equalTo: splitFrame.topAnchor),
      sidebarPanel.bottomAnchor.constraint(equalTo: splitFrame.bottomAnchor),
      sidebarPanel.widthAnchor.constraint(equalToConstant: 244),
      splitDivider.leadingAnchor.constraint(equalTo: sidebarPanel.trailingAnchor),
      splitDivider.topAnchor.constraint(equalTo: splitFrame.topAnchor),
      splitDivider.bottomAnchor.constraint(equalTo: splitFrame.bottomAnchor),
      editorPanel.leadingAnchor.constraint(equalTo: splitDivider.trailingAnchor),
      editorPanel.trailingAnchor.constraint(equalTo: splitFrame.trailingAnchor),
      editorPanel.topAnchor.constraint(equalTo: splitFrame.topAnchor),
      editorPanel.bottomAnchor.constraint(equalTo: splitFrame.bottomAnchor),
      splitFrame.heightAnchor.constraint(equalToConstant: 420),
    ])
    pane.add(splitFrame)

    let footerDivider = RouteGroupsDivider(orientation: .horizontal)
    pane.addSubview(footerDivider)
    NSLayoutConstraint.activate([
      footerDivider.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
      footerDivider.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
      footerDivider.bottomAnchor.constraint(equalTo: pane.bodyScroll.bottomAnchor),
    ])

    wireCallbacks()

    pane.status.stringValue = self.interfaceCopy.text("action.routes.groups_saved")
    pane.status.isHidden = false
    pane.setActions([
      button(self.interfaceCopy.text("action.routes.done"), #selector(close), primary: true)
    ])
    rebuildSourceChips()
    render()
    observeStore()
  }

  private func buildSidebarPanel() -> NSView {
    let panel = RouteGroupsBorderedSurface(
      radius: 0, borderWidth: 0,
      surface: { PaxTheme.Color.workspace },
      border: { .clear })

    let customTitle = PaxText.label(
      interfaceCopy.text("action.routes.groups_custom_section"),
      font: PaxTheme.Typography.label(size: 11.5, weight: .semibold), secondary: true)
    let customHeader = NSStackView(views: [customTitle, NSView(), newButton])
    customHeader.alignment = .centerY
    customHeader.heightAnchor.constraint(equalToConstant: 26).isActive = true

    customEmptyLabel.stringValue = interfaceCopy.text("action.routes.groups_custom_empty")
    customEmptyLabel.maximumNumberOfLines = 2
    customEmptyLabel.lineBreakMode = .byWordWrapping

    let tableHeight = groupsTable.heightAnchor.constraint(equalToConstant: 36)
    tableHeight.isActive = true
    groupsTableHeight = tableHeight

    let subTitle = PaxText.label(
      interfaceCopy.text("action.routes.groups_subscription_section"),
      font: PaxTheme.Typography.label(size: 11.5, weight: .semibold), secondary: true)
    subSectionHeader.addArrangedSubview(subTitle)
    subSectionHeader.addArrangedSubview(NSView())
    subSectionHeader.addArrangedSubview(subCountLabel)
    subSectionHeader.alignment = .centerY
    subSectionHeader.heightAnchor.constraint(equalToConstant: 22).isActive = true

    subscriptionsStack.orientation = .vertical
    subscriptionsStack.alignment = .leading
    subscriptionsStack.spacing = 2
    let subsDoc = FlippedSidebarDocument()
    subsDoc.translatesAutoresizingMaskIntoConstraints = false
    subscriptionsStack.translatesAutoresizingMaskIntoConstraints = false
    subsDoc.addSubview(subscriptionsStack)
    NSLayoutConstraint.activate([
      subscriptionsStack.leadingAnchor.constraint(equalTo: subsDoc.leadingAnchor),
      subscriptionsStack.trailingAnchor.constraint(equalTo: subsDoc.trailingAnchor),
      subscriptionsStack.topAnchor.constraint(equalTo: subsDoc.topAnchor),
      subscriptionsStack.bottomAnchor.constraint(equalTo: subsDoc.bottomAnchor),
    ])
    subscriptionsScroll.drawsBackground = false
    subscriptionsScroll.hasVerticalScroller = true
    subscriptionsScroll.autohidesScrollers = true
    subscriptionsScroll.documentView = subsDoc
    subsDoc.widthAnchor.constraint(equalTo: subscriptionsScroll.contentView.widthAnchor).isActive = true

    let stack = NSStackView(views: [
      customHeader, customEmptyLabel, groupsTable, undo,
      subSectionDivider, subSectionHeader, subscriptionsScroll,
    ])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.setCustomSpacing(10, after: groupsTable)
    stack.setCustomSpacing(10, after: subSectionDivider)
    stack.translatesAutoresizingMaskIntoConstraints = false
    for child in stack.arrangedSubviews {
      child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    panel.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -10),
      stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -10),
    ])
    return panel
  }

  private func buildEditorPanel() -> NSView {
    let panel = NSView()
    search.placeholderString = interfaceCopy.text("action.routes.groups_search_placeholder")
    search.setAccessibilityLabel(interfaceCopy.text("action.routes.groups_search_placeholder"))
    search.sendsSearchStringImmediately = true
    search.target = self
    search.action = #selector(searchChanged)
    search.setAccessibilityIdentifier("group-search")
    search.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    memberFilterControl.segmentCount = 3
    memberFilterControl.segmentStyle = .rounded
    memberFilterControl.setLabel(interfaceCopy.text("action.routes.groups_filter_all"), forSegment: 0)
    memberFilterControl.setLabel(interfaceCopy.text("action.routes.groups_filter_in"), forSegment: 1)
    memberFilterControl.setLabel(interfaceCopy.text("action.routes.groups_filter_out"), forSegment: 2)
    memberFilterControl.selectedSegment = 0
    memberFilterControl.target = self
    memberFilterControl.action = #selector(filterSegmentChanged(_:))
    memberFilterControl.setContentHuggingPriority(.required, for: .horizontal)

    selectAllButton.controlSize = .small
    selectAllButton.target = self
    selectAllButton.action = #selector(toggleAllFiltered)
    selectAllButton.setContentHuggingPriority(.required, for: .horizontal)
    selectAllButton.setAccessibilityIdentifier("group-select-all")

    filterRow1.alignment = .centerY
    filterRow1.spacing = PaxTheme.Spacing.tight
    search.setContentHuggingPriority(.defaultLow, for: .horizontal)

    chipReachable.title = interfaceCopy.text("action.routes.groups_chip_ok")
    chipReachable.target = self
    chipReachable.action = #selector(toggleReachableChip)
    chipIPv6.title = interfaceCopy.text("action.routes.groups_chip_ipv6")
    chipIPv6.target = self
    chipIPv6.action = #selector(toggleIPv6Chip)
    sourceChipsStack.orientation = .horizontal
    sourceChipsStack.spacing = PaxTheme.Spacing.xs
    countLabel.alignment = .right
    countLabel.setContentHuggingPriority(.required, for: .horizontal)
    countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    filterRow2.alignment = .centerY
    filterRow2.spacing = PaxTheme.Spacing.xs

    let tableCard = RouteGroupsBorderedSurface(
      radius: 10, borderWidth: 1,
      surface: { PaxTheme.Routes.card },
      border: { PaxTheme.Routes.edge })
    membersTable.translatesAutoresizingMaskIntoConstraints = false
    tableCard.addSubview(membersTable)
    NSLayoutConstraint.activate([
      membersTable.leadingAnchor.constraint(equalTo: tableCard.leadingAnchor),
      membersTable.trailingAnchor.constraint(equalTo: tableCard.trailingAnchor),
      membersTable.topAnchor.constraint(equalTo: tableCard.topAnchor),
      membersTable.bottomAnchor.constraint(equalTo: tableCard.bottomAnchor),
    ])

    let editor = NSStackView(views: [subscriptionBar, filterRow1, filterRow2, tableCard])
    editor.orientation = .vertical
    editor.alignment = .leading
    editor.spacing = 10
    editor.translatesAutoresizingMaskIntoConstraints = false
    for child in editor.arrangedSubviews {
      child.widthAnchor.constraint(equalTo: editor.widthAnchor).isActive = true
    }
    panel.addSubview(editor)
    NSLayoutConstraint.activate([
      editor.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
      editor.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -14),
      editor.topAnchor.constraint(equalTo: panel.topAnchor, constant: 12),
      editor.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -12),
    ])
    return panel
  }

  private func wireCallbacks() {
    subscriptionBar.onRename = { [weak self] in
      guard let self else { return }
      if let group = self.selectedCustomGroup {
        self.showNameEditor(groupID: group.id, anchor: self.subscriptionBar.renameButton)
      } else if let subID = self.selectedSubscriptionID {
        self.showSubscriptionRenameEditor(subID: subID, anchor: self.subscriptionBar.renameButton)
      }
    }
    subscriptionBar.onUpdate = { [weak self] anchor in
      guard let self, let subID = self.selectedSubscriptionID else { return }
      SubscriptionRefreshMenu.present(
        store: self.store, groupID: subID, from: anchor,
        scope: .refreshChannels, context: self.interfaceCopy.context)
    }
    subscriptionBar.onDelete = { [weak self] in
      guard let self, let group = self.selectedCustomGroup else { return }
      self.deleteGroup(id: group.id)
    }
    subscriptionBar.onMore = { [weak self] anchor in
      guard let self, let subID = self.selectedSubscriptionID else { return }
      SubscriptionRefreshMenu.present(
        store: self.store, groupID: subID, from: anchor,
        scope: .management(includeRename: false), context: self.interfaceCopy.context)
    }

    groupsTable.cellProvider = { [weak self] id, _ in self?.groupCell(id) }
    groupsTable.onRowClick = { [weak self] id in
      guard let self else { return }
      self.selection = .custom(id)
      self.render()
    }
    groupsTable.onSelect = { [weak self] id in
      guard let self, let id else { return }
      self.selection = .custom(id)
      self.render()
    }
    groupsTable.canMoveRow = { [weak self] id in
      self?.working.contains(where: { $0.id == id }) == true
    }
    groupsTable.onMove = { [weak self] id, index in
      self?.move(id, to: max(0, index))
    }
    groupsTable.menuForRow = { [weak self] id in self?.groupMenu(id) }

    membersTable.onActivate = { [weak self] id in self?.toggle(id) }
    membersTable.onRowClick = { [weak self] id in self?.toggle(id) }
    membersTable.cellProvider = { [weak self] id, column in self?.memberCell(id, column: column) }
  }

  func render() {
    renderSidebar()
    renderSubscriptionBar()
    let isCustom = selectedCustomGroup != nil
    let hasSelection = selection != nil
    syncFilterLayout(isCustom: isCustom)
    search.isEnabled = hasSelection
    chipReachable.isEnabled = hasSelection
    chipIPv6.isEnabled = hasSelection
    chipReachable.isActive = chipOnlyReachable
    chipIPv6.isActive = chipOnlyIPv6
    for v in sourceChipsStack.arrangedSubviews {
      guard let chip = v as? RouteGroupFilterChip else { continue }
      chip.isEnabled = isCustom
      chip.isActive = chipSourceID == chip.identifier?.rawValue
    }
    if !saving && selectedSubscriptionID != nil {
      pane.status.stringValue = interfaceCopy.text("action.routes.groups_sub_readonly_hint")
      pane.status.textColor = PaxTheme.Routes.muted
    } else if !saving {
      pane.status.stringValue = interfaceCopy.text("action.routes.groups_saved")
      pane.status.textColor = PaxTheme.Routes.muted
    }
    renderMembers()
  }

  func popoverDidClose(_ notification: Notification) {
    guard let closed = notification.object as? NSPopover, closed === namePopover else { return }
    namePopover = nil
    view.window?.makeFirstResponder(newButton)
  }

  override func cancelOperation(_ sender: Any?) {
    if namePopover?.isShown == true {
      namePopover?.performClose(sender)
    } else {
      super.cancelOperation(sender)
    }
  }

  override func close() {
    namePopover?.performClose(nil)
    super.close()
  }
}

private final class FlippedSidebarDocument: NSView { override var isFlipped: Bool { true } }
