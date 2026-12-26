import AppKit
import PaxCore
import PaxUI

/// Both subscription entry points choose a transport explicitly; no implicit
/// fallback changes the user's requested network path.
@MainActor
final class SubscriptionRefreshMenu: NSObject, NSPopoverDelegate {
  enum Scope {
    /// Only transport selection items for updating the subscription.
    case refreshChannels
    /// Only source lifecycle actions (no refresh channel duplication).
    case management(includeRename: Bool)
    /// Combined menu used by the main toolbar button when a single subscription tab is active.
    case all
  }
  private static var activeRenamePopover: NSPopover?
  private static var activeRenameDelegate: SubscriptionRefreshMenu?
  private let context: PresentationContext
  private let store: RouteWorkbenchStore
  private let groupID: String
  private let destructiveTitles = PaxMenuDestructiveTitles()
  private weak var anchor: NSView?
  private init(store: RouteWorkbenchStore, groupID: String, context: PresentationContext) {
    self.context = context
    self.store = store
    self.groupID = groupID
  }
  static func present(
    store: RouteWorkbenchStore, groupID: String, from anchor: NSView,
    scope: Scope = .all,
    context: PresentationContext = .chinese
  ) {
    guard let source = store.subscription(groupID) else { return }
    let canRefresh = store.canRefreshSubscription(groupID)
    let handler = SubscriptionRefreshMenu(store: store, groupID: groupID, context: context)
    handler.anchor = anchor
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.delegate = handler.destructiveTitles

    let includesRefresh: Bool
    let includesManagement: Bool
    let includesRename: Bool
    switch scope {
    case .refreshChannels:
      includesRefresh = true
      includesManagement = false
      includesRename = false
    case .management(let rename):
      includesRefresh = false
      includesManagement = true
      includesRename = rename
    case .all:
      includesRefresh = true
      includesManagement = true
      includesRename = true
    }

    if includesRefresh {
      if source.hasRefreshChannel {
        let item = NSMenuItem(
          title: context.text("route_readouts.f9d4cf74c0"), action: #selector(handler.refreshSaved),
          keyEquivalent: "")
        item.target = handler
        item.isEnabled = canRefresh
        item.image = PaxRouteIcon.image("clock.arrow.circlepath")
        item.preferVisibleImage()
        menu.addItem(item)
      }
      for (title, via, symbol) in [
        (context.text("route_readouts.2f8a1b1d7e"), false, "network"),
        (context.text("route_readouts.83478cf49a"), true, "arrow.triangle.branch"),
      ] {
        let item = NSMenuItem(title: title, action: #selector(handler.refresh(_:)), keyEquivalent: "")
        item.target = handler
        item.representedObject = via
        item.isEnabled = canRefresh && (!via || store.canRefreshViaRoute)
        item.image = PaxRouteIcon.image(symbol)
        item.preferVisibleImage()
        item.toolTip =
          via
          ? (store.refreshRoute.map {
            context.text("route_readouts.3b0569f696") + $0.name
              + context.text("route_readouts.3eade19257")
          } ?? context.text("route_readouts.993baeda70"))
          : context.text("route_readouts.258a88f233")
        menu.addItem(item)
      }
    }

    if includesManagement {
      let hasRename = includesRename && store.canRenameSubscriptions
      let hasEdit = store.canEditSubscriptionSource
      let hasDelete = store.canDeleteSubscriptions
      if includesRefresh && (hasRename || hasEdit) {
        menu.addItem(.separator())
      }
      if hasRename {
        let rename = NSMenuItem(
          title: context.text("action.routes.rename_subscription"),
          action: #selector(handler.renameSubscription), keyEquivalent: "")
        rename.target = handler
        rename.image = PaxRouteIcon.image("pencil")
        rename.preferVisibleImage()
        menu.addItem(rename)
      }
      if hasEdit {
        let edit = NSMenuItem(
          title: context.text("action.routes.edit_subscription_source"),
          action: #selector(handler.editSource), keyEquivalent: "")
        edit.target = handler
        edit.image = PaxRouteIcon.image("link")
        edit.preferVisibleImage()
        menu.addItem(edit)
      }
      if hasDelete {
        if hasRename || hasEdit || includesRefresh {
          menu.addItem(.separator())
        }
        let remove = NSMenuItem(
          title: context.text("action.routes.delete_subscription"),
          action: #selector(handler.confirmDelete), keyEquivalent: "")
        remove.target = handler
        remove.image = PaxRouteIcon.image("trash")
        remove.preferVisibleImage()
        handler.destructiveTitles.mark(remove)
        menu.addItem(remove)
      }
    }
    guard !menu.items.isEmpty else { return }
    // popUp is synchronous; handler owns targets for the complete menu lifetime.
    let y = anchor.isFlipped ? anchor.bounds.maxY + 2 : -2
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: anchor)
    withExtendedLifetime(handler) {}
  }
  @objc private func renameSubscription() {
    guard let anchor, anchor.window != nil, let source = store.subscription(groupID),
      store.canRenameSubscriptions
    else { return }
    Self.presentRenamePopover(
      store: store, groupID: groupID, currentName: source.name, from: anchor, context: context)
  }

  static func presentRenamePopover(
    store: RouteWorkbenchStore, groupID: String, currentName: String,
    from anchor: NSView, preferredEdge: NSRectEdge = .maxY,
    context: PresentationContext = .chinese
  ) {
    guard anchor.window != nil, store.canRenameSubscriptions else { return }
    activeRenamePopover?.performClose(nil)
    let holder = SubscriptionRefreshMenu(store: store, groupID: groupID, context: context)
    holder.anchor = anchor
    let popover = NSPopover()
    let editor = RouteGroupNameController(
      mode: .rename(currentName), context: context,
      titleOverride: context.text("action.routes.groups_rename_sub_title"),
      placeholderOverride: currentName,
      hintOverride: context.text("action.routes.groups_rename_sub_hint")
    ) { raw in
      let others = Set(
        store.subscriptionGroups.filter { $0.id != groupID }.map(\.name))
      let validated = try RouteWorkbenchStore.validatedSubscriptionName(raw, existing: others)
      Task { @MainActor in
        _ = try? await store.renameSubscriptionGroup(
          groupID, name: validated, expectedRevision: store.catalogRevision)
      }
    } dismiss: { [weak popover] in
      popover?.performClose(nil)
    }
    popover.contentViewController = editor
    popover.behavior = .transient
    popover.applyMotionPreference()
    popover.delegate = holder
    activeRenamePopover = popover
    activeRenameDelegate = holder
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: preferredEdge)
  }

  func popoverDidClose(_ notification: Notification) {
    guard let closed = notification.object as? NSPopover, closed === Self.activeRenamePopover
    else { return }
    Self.activeRenamePopover = nil
    Self.activeRenameDelegate = nil
  }

  @objc private func confirmDelete() {
    guard let window = anchor?.window, let source = store.subscription(groupID),
      store.canDeleteSubscriptions
    else { return }
    let memberCount = store.nodes.filter { "subscription:" + $0.sourceID == groupID }.count
    let alert = NSAlert()
    alert.messageText = context.text(
      "interface_detail.298ee9dec4",
      ["arg0": source.name, "arg1": String(memberCount)])
    alert.informativeText = context.text("interface_detail.06b0ddc8ad")
    alert.addButton(withTitle: context.text("common.cancel"))
    alert.addButton(withTitle: context.text("interface_detail.fa1382e05a"))
    let store = store
    let groupID = groupID
    alert.beginSheetModal(for: window) { response in
      guard response == .alertSecondButtonReturn else { return }
      Task { @MainActor in
        _ = try? await store.deleteSubscriptionGroup(
          groupID, expectedRevision: store.catalogRevision)
      }
    }
  }
  @objc private func editSource() {
    guard let window = anchor?.window, let source = store.subscription(groupID) else { return }
    let isEN = context.language == .english
    let alert = NSAlert()
    alert.messageText = context.text("route_readouts.b1fdce5ca2")
    alert.informativeText = context.text("route_readouts.bac337b7a5")
    var views: [NSView] = []
    if !source.host.isEmpty {
      let currentLabel = PaxText.label(
        isEN
          ? "Current source: https://\(source.host)/••• (full URL hidden for security)"
          : "当前来源：https://\(source.host)/•••（出于安全不回显完整链接）",
        font: PaxTheme.Typography.caption(), secondary: true, wrapping: true)
      views.append(currentLabel)
    }
    let addrLabel = PaxText.label(
      isEN ? "New Subscription URL (leave blank to keep current)" : "新订阅地址（留空保留原地址）",
      font: PaxTheme.Typography.caption(), secondary: true)
    let address = NSTextField(string: "")
    address.bezelStyle = .roundedBezel
    address.usesSingleLineMode = true
    address.lineBreakMode = .byTruncatingTail
    address.placeholderString =
      isEN ? "Paste new https:// subscription URL…" : "粘贴新 https:// 订阅链接…"
    let agentLabel = PaxText.label(
      isEN ? "User-Agent" : "请求标识（User-Agent）",
      font: PaxTheme.Typography.caption(), secondary: true)
    let agent = NSTextField(string: source.userAgent)
    agent.bezelStyle = .roundedBezel
    agent.usesSingleLineMode = true
    agent.lineBreakMode = .byTruncatingTail
    agent.placeholderString =
      isEN
      ? "Default: Pax-Connect/0.1 (Clash.Meta; …)"
      : "留空使用默认：Pax-Connect/0.1 (Clash.Meta; …)"
    views.append(contentsOf: [addrLabel, address, agentLabel, agent])
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 5
    stack.setCustomSpacing(10, after: address)
    if views.count == 5 { stack.setCustomSpacing(10, after: views[0]) }
    stack.translatesAutoresizingMaskIntoConstraints = false
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 140))
    container.translatesAutoresizingMaskIntoConstraints = true
    container.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
      stack.widthAnchor.constraint(equalToConstant: 360),
      address.widthAnchor.constraint(equalTo: stack.widthAnchor),
      address.heightAnchor.constraint(equalToConstant: 24),
      agent.widthAnchor.constraint(equalTo: stack.widthAnchor),
      agent.heightAnchor.constraint(equalToConstant: 24),
    ])
    if views.count == 5 {
      views[0].widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    container.layoutSubtreeIfNeeded()
    let fitH = ceil(stack.fittingSize.height) + 4
    container.frame = NSRect(x: 0, y: 0, width: 360, height: fitH)
    alert.accessoryView = container
    alert.addButton(withTitle: context.text("route_readouts.8c7b5ed663"))
    alert.addButton(withTitle: context.text("route_readouts.2cd0f3be87"))
    let store = store
    let groupID = groupID
    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn else { return }
      store.replaceSubscription(
        groupID, address: address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
        agent: agent.stringValue)
    }
  }
  @objc private func refreshSaved() { store.refreshSavedSubscription(groupID) }
  @objc private func refresh(_ item: NSMenuItem) {
    store.refreshSubscription(groupID, viaRoute: item.representedObject as? Bool == true)
  }
}
