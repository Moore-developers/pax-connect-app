import AppKit
import PaxCore
import PaxUI

enum RouteGroupTarget: Equatable {
  case defaultGroup
  case existing(id: String, name: String)
  case new(name: String)
  case remove(id: String)

  var displayName: String {
    switch self {
    case .defaultGroup: return "默认"
    case .existing(_, let name), .new(let name): return name
    case .remove: return ""
    }
  }
}

/// Shared native menu & atomic exclusive single-group assignment helper.
@MainActor
enum RouteGroupPicker {
  static func defaultTarget(for store: RouteWorkbenchStore) -> RouteGroupTarget {
    if let match = store.groups.first(where: { $0.id == store.selectedGroup }) {
      return .existing(id: match.id, name: match.name)
    }
    return .defaultGroup
  }

  @discardableResult
  static func assign(
    routeIDs: [String], target: RouteGroupTarget, store: RouteWorkbenchStore
  ) async throws -> String? {
    let ids = Set(routeIDs.filter { !$0.isEmpty })
    guard !ids.isEmpty else { return nil }
    switch target {
    case .defaultGroup:
      var next = store.groups
      for i in next.indices { next[i].members.subtract(ids) }
      guard next != store.groups else { return nil }
      try await store.saveGroups(next, expectedRevision: store.catalogRevision)
      return nil
    case .remove(let gid):
      try await remove(routeIDs: Array(ids), groupID: gid, store: store)
      return nil
    case .existing(let id, let fallbackName):
      var next = store.groups
      guard let idx = next.firstIndex(where: { $0.id == id }) else { return nil }
      for i in next.indices where i != idx { next[i].members.subtract(ids) }
      next[idx].members.formUnion(ids)
      guard next != store.groups else {
        return next[idx].name.isEmpty ? fallbackName : next[idx].name
      }
      try await store.saveGroups(next, expectedRevision: store.catalogRevision)
      return next[idx].name.isEmpty ? fallbackName : next[idx].name
    case .new(let rawName):
      let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return nil }
      var next = store.groups
      for i in next.indices { next[i].members.subtract(ids) }
      if let idx = next.firstIndex(where: { $0.name == name }) {
        next[idx].members.formUnion(ids)
      } else {
        next.append(.init(id: UUID().uuidString.lowercased(), name: name, members: ids))
      }
      try await store.saveGroups(next, expectedRevision: store.catalogRevision)
      return name
    }
  }

  static func remove(routeIDs: [String], groupID: String, store: RouteWorkbenchStore) async throws {
    let ids = Set(routeIDs.filter { !$0.isEmpty })
    guard !ids.isEmpty else { return }
    var next = store.groups
    guard let idx = next.firstIndex(where: { $0.id == groupID }) else { return }
    next[idx].members.subtract(ids)
    try await store.saveGroups(next, expectedRevision: store.catalogRevision)
  }

  private static func sourceCaption(
    for routeID: String, store: RouteWorkbenchStore, context: PresentationContext
  ) -> String {
    let isEN = context.language == .english
    guard let node = store.node(routeID) else {
      return isEN ? "Source: Local Routes" : "来源：本地线路"
    }
    if node.sourceID.isEmpty {
      let local = context.text("action.routes.local_routes")
      return isEN ? "Source: \(local)" : "来源：\(local)"
    }
    let subName = store.subscription("subscription:" + node.sourceID)?.name ?? node.group
    let resolved = subName.isEmpty ? (isEN ? "Subscription" : "订阅线路") : subName
    return isEN ? "Source: \(resolved)" : "来源：\(resolved)"
  }

  static func makeRowGroupSubmenu(
    routeID: String, anchor: NSView, store: RouteWorkbenchStore, context: PresentationContext,
    onManageGroups: (() -> Void)? = nil
  ) -> NSMenu {
    let isEN = context.language == .english
    let menu = NSMenu()
    menu.autoenablesItems = false
    let proxy = GroupMenuProxy(
      onSelect: { target in
        Task { @MainActor in
          _ = try? await assign(routeIDs: [routeID], target: target, store: store)
        }
      },
      onNewGroup: {
        presentNewGroupPopover(from: anchor, store: store, context: context) { name in
          Task { @MainActor in
            _ = try? await assign(routeIDs: [routeID], target: .new(name: name), store: store)
          }
        }
      },
      onManage: onManageGroups)
    objc_setAssociatedObject(
      menu, &GroupMenuProxy.assocKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

    // 1. Read-only source origin caption
    let originItem = NSMenuItem(
      title: sourceCaption(for: routeID, store: store, context: context),
      action: nil, keyEquivalent: "")
    originItem.isEnabled = false
    menu.addItem(originItem)
    menu.addItem(.separator())

    // 2. Ungrouped (restore default) — exclusive clear
    let hasCustomGroup = store.groups.contains { $0.members.contains(routeID) }
    let defaultItem = NSMenuItem(
      title: isEN ? "Ungrouped (Default)" : "未分组（恢复默认）",
      action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
    defaultItem.target = proxy
    defaultItem.representedObject = GroupTargetBox(.defaultGroup)
    defaultItem.image = PaxRouteIcon.image(hasCustomGroup ? "folder.badge.minus" : "tray")
    defaultItem.preferVisibleImage()
    defaultItem.state = hasCustomGroup ? .off : .on
    defaultItem.isEnabled = store.canManageGroups && hasCustomGroup
    menu.addItem(defaultItem)

    // 3. Exclusive custom groups
    if !store.groups.isEmpty {
      menu.addItem(.separator())
      for group in store.groups {
        let isMember = group.members.contains(routeID)
        let item = NSMenuItem(
          title: group.name, action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
        item.target = proxy
        item.representedObject = GroupTargetBox(.existing(id: group.id, name: group.name))
        item.image = PaxRouteIcon.image("folder")
        item.preferVisibleImage()
        item.state = isMember ? .on : .off
        item.isEnabled = store.canManageGroups && !isMember
        menu.addItem(item)
      }
    }

    // 4. Lifecycle actions: New Group + Manage Groups
    menu.addItem(.separator())
    let create = NSMenuItem(
      title: isEN ? "New Group & Move…" : "新建分组并移入…",
      action: #selector(GroupMenuProxy.createNew), keyEquivalent: "")
    create.target = proxy
    create.image = PaxRouteIcon.image("folder.badge.plus")
    create.preferVisibleImage()
    create.isEnabled = store.canManageGroups
    menu.addItem(create)

    if onManageGroups != nil {
      let manage = NSMenuItem(
        title: isEN ? "Manage Groups…" : "管理分组…",
        action: #selector(GroupMenuProxy.manage), keyEquivalent: "")
      manage.target = proxy
      manage.image = PaxRouteIcon.image("slider.horizontal.3")
      manage.preferVisibleImage()
      manage.isEnabled = store.canManageGroups
      menu.addItem(manage)
    }
    return menu
  }

  static func presentBatchMenu(
    from button: NSView, routeIDs: [String], activeGroupID: String?, store: RouteWorkbenchStore,
    context: PresentationContext, onManageGroups: (() -> Void)? = nil, onDone: @escaping () -> Void
  ) {
    let isEN = context.language == .english
    let idSet = Set(routeIDs.filter { !$0.isEmpty })
    guard !idSet.isEmpty else { return }
    let menu = NSMenu()
    menu.autoenablesItems = false
    let proxy = GroupMenuProxy(
      onSelect: { target in
        Task { @MainActor in
          _ = try? await assign(routeIDs: Array(idSet), target: target, store: store)
          onDone()
        }
      },
      onNewGroup: {
        presentNewGroupPopover(from: button, store: store, context: context) { name in
          Task { @MainActor in
            _ = try? await assign(routeIDs: Array(idSet), target: .new(name: name), store: store)
            onDone()
          }
        }
      },
      onManage: onManageGroups)
    objc_setAssociatedObject(
      menu, &GroupMenuProxy.assocKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

    let heading = NSMenuItem(
      title: isEN ? "Move Selected To" : "移动到分组", action: nil, keyEquivalent: "")
    heading.isEnabled = false
    menu.addItem(heading)

    let anyInCustomGroup = store.groups.contains { !$0.members.isDisjoint(with: idSet) }
    let defaultItem = NSMenuItem(
      title: isEN ? "Ungrouped (Default)" : "未分组（恢复默认）",
      action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
    defaultItem.target = proxy
    defaultItem.representedObject = GroupTargetBox(.defaultGroup)
    defaultItem.image = PaxRouteIcon.image("folder.badge.minus")
    defaultItem.preferVisibleImage()
    defaultItem.isEnabled = anyInCustomGroup
    menu.addItem(defaultItem)

    if !store.groups.isEmpty {
      menu.addItem(.separator())
      for group in store.groups {
        let item = NSMenuItem(
          title: group.name, action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
        item.target = proxy
        item.representedObject = GroupTargetBox(.existing(id: group.id, name: group.name))
        item.image = PaxRouteIcon.image("folder")
        item.preferVisibleImage()
        menu.addItem(item)
      }
    }

    menu.addItem(.separator())
    let create = NSMenuItem(
      title: isEN ? "New Group & Move…" : "新建分组并移入…",
      action: #selector(GroupMenuProxy.createNew), keyEquivalent: "")
    create.target = proxy
    create.image = PaxRouteIcon.image("folder.badge.plus")
    create.preferVisibleImage()
    menu.addItem(create)

    if onManageGroups != nil {
      let manage = NSMenuItem(
        title: isEN ? "Manage Groups…" : "管理分组…",
        action: #selector(GroupMenuProxy.manage), keyEquivalent: "")
      manage.target = proxy
      manage.image = PaxRouteIcon.image("slider.horizontal.3")
      manage.preferVisibleImage()
      menu.addItem(manage)
    }

    let y = button.isFlipped ? button.bounds.maxY + 2 : -2
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: button)
  }

  static func presentMenu(
    from button: NSView, store: RouteWorkbenchStore, selected: RouteGroupTarget?,
    includeDefault: Bool, onSelect: @escaping (RouteGroupTarget) -> Void,
    onNewGroup: @escaping () -> Void
  ) {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let proxy = GroupMenuProxy(onSelect: onSelect, onNewGroup: onNewGroup)
    objc_setAssociatedObject(
      menu, &GroupMenuProxy.assocKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

    if includeDefault {
      let item = NSMenuItem(
        title: "默认", action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
      item.target = proxy
      item.representedObject = GroupTargetBox(.defaultGroup)
      item.state = selected == .defaultGroup ? .on : .off
      menu.addItem(item)
    }
    if !store.groups.isEmpty {
      if includeDefault { menu.addItem(.separator()) }
      for group in store.groups {
        let target = RouteGroupTarget.existing(id: group.id, name: group.name)
        let item = NSMenuItem(
          title: group.name, action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
        item.target = proxy
        item.representedObject = GroupTargetBox(target)
        item.image = PaxRouteIcon.image("folder")
        item.preferVisibleImage()
        item.state = selected == target ? .on : .off
        menu.addItem(item)
      }
    }
    if case .new(let pendingName) = selected {
      menu.addItem(.separator())
      let item = NSMenuItem(
        title: "\(pendingName)（新建）", action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
      item.target = proxy
      item.representedObject = GroupTargetBox(.new(name: pendingName))
      item.image = PaxRouteIcon.image("folder.badge.plus")
      item.preferVisibleImage()
      item.state = .on
      menu.addItem(item)
    }
    if !menu.items.isEmpty { menu.addItem(.separator()) }
    let create = NSMenuItem(
      title: "新建分组…", action: #selector(GroupMenuProxy.createNew), keyEquivalent: "")
    create.target = proxy
    create.image = PaxRouteIcon.image("folder.badge.plus")
    create.preferVisibleImage()
    menu.addItem(create)

    let y = button.isFlipped ? button.bounds.maxY + 2 : -2
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: button)
  }

  private static var activePopover: NSPopover?
  static func presentNewGroupPopover(
    from anchor: NSView, store: RouteWorkbenchStore, context: PresentationContext = .chinese,
    onCreate: @escaping (String) -> Void
  ) {
    guard anchor.window != nil else { return }
    activePopover?.performClose(nil)
    let popover = NSPopover()
    let existing = Set(store.groups.map(\.name))
    let editor = RouteGroupNameController(mode: .create, context: context) { raw in
      let name = try RouteWorkbenchStore.validatedGroupName(raw, existing: existing)
      onCreate(name)
    } dismiss: { [weak popover] in
      popover?.performClose(nil)
      if activePopover === popover { activePopover = nil }
    }
    popover.contentViewController = editor
    popover.behavior = .transient
    popover.applyMotionPreference()
    activePopover = popover
    let rect = anchor.bounds
    let edge: NSRectEdge = anchor.bounds.height > 120 ? .minY : .maxY
    let showRect =
      anchor.bounds.height > 120
      ? NSRect(x: rect.midX - 1, y: rect.minY + 12, width: 2, height: 2) : rect
    popover.show(relativeTo: showRect, of: anchor, preferredEdge: edge)
  }
}

private final class GroupTargetBox: NSObject {
  let target: RouteGroupTarget
  init(_ target: RouteGroupTarget) { self.target = target }
}

@MainActor
private final class GroupMenuProxy: NSObject {
  nonisolated(unsafe) static var assocKey: UInt8 = 0
  let onSelect: (RouteGroupTarget) -> Void
  let onNewGroup: () -> Void
  let onManage: (() -> Void)?
  init(
    onSelect: @escaping (RouteGroupTarget) -> Void, onNewGroup: @escaping () -> Void,
    onManage: (() -> Void)? = nil
  ) {
    self.onSelect = onSelect
    self.onNewGroup = onNewGroup
    self.onManage = onManage
  }
  @objc func pick(_ sender: NSMenuItem) {
    guard let box = sender.representedObject as? GroupTargetBox else { return }
    onSelect(box.target)
  }
  @objc func createNew() { onNewGroup() }
  @objc func manage() { onManage?() }
}
