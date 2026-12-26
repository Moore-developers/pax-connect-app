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

/// Shared native menu & atomic group-assignment helper for Import Sheet and Batch Selection Bar.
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
      return nil
    case .remove(let gid):
      try await remove(routeIDs: Array(ids), groupID: gid, store: store)
      return nil
    case .existing(let id, let fallbackName):
      var next = store.groups
      guard let idx = next.firstIndex(where: { $0.id == id }) else { return nil }
      next[idx].members.formUnion(ids)
      try await store.saveGroups(next, expectedRevision: store.catalogRevision)
      return next[idx].name.isEmpty ? fallbackName : next[idx].name
    case .new(let rawName):
      let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return nil }
      var next = store.groups
      if let idx = next.firstIndex(where: { $0.name == name }) {
        next[idx].members.formUnion(ids)
      } else {
        next.append(.init(id: UUID().uuidString.lowercased(), name: name, members: ids))
      }
      try await store.saveGroups(next, expectedRevision: store.catalogRevision)
      return name
    }
  }

  static func toggle(routeID: String, groupID: String, store: RouteWorkbenchStore) async throws {
    guard !routeID.isEmpty else { return }
    var next = store.groups
    guard let idx = next.firstIndex(where: { $0.id == groupID }) else { return }
    if next[idx].members.contains(routeID) {
      next[idx].members.remove(routeID)
    } else {
      next[idx].members.insert(routeID)
    }
    try await store.saveGroups(next, expectedRevision: store.catalogRevision)
  }

  static func remove(routeIDs: [String], groupID: String, store: RouteWorkbenchStore) async throws {
    let ids = Set(routeIDs.filter { !$0.isEmpty })
    guard !ids.isEmpty else { return }
    var next = store.groups
    guard let idx = next.firstIndex(where: { $0.id == groupID }) else { return }
    next[idx].members.subtract(ids)
    try await store.saveGroups(next, expectedRevision: store.catalogRevision)
  }

  static func makeRowGroupSubmenu(
    routeID: String, anchor: NSView, store: RouteWorkbenchStore, context: PresentationContext
  ) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let proxy = GroupMenuProxy(
      onSelect: { target in
        if case .existing(let gid, _) = target {
          Task { @MainActor in try? await toggle(routeID: routeID, groupID: gid, store: store) }
        }
      },
      onNewGroup: {
        presentNewGroupPopover(from: anchor, store: store, context: context) { name in
          Task { @MainActor in
            _ = try? await assign(routeIDs: [routeID], target: .new(name: name), store: store)
          }
        }
      })
    objc_setAssociatedObject(menu, &GroupMenuProxy.assocKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    for group in store.groups {
      let item = NSMenuItem(
        title: group.name, action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
      item.target = proxy
      item.representedObject = GroupTargetBox(.existing(id: group.id, name: group.name))
      item.image = PaxRouteIcon.image("folder")
      item.preferVisibleImage()
      item.state = group.members.contains(routeID) ? .on : .off
      item.isEnabled = store.canManageGroups
      menu.addItem(item)
    }
    if !store.groups.isEmpty { menu.addItem(.separator()) }
    let create = NSMenuItem(
      title: context.text("action.routes.new_group") + "…",
      action: #selector(GroupMenuProxy.createNew), keyEquivalent: "")
    create.target = proxy
    create.image = PaxRouteIcon.image("folder.badge.plus")
    create.preferVisibleImage()
    create.isEnabled = store.canManageGroups
    menu.addItem(create)
    return menu
  }

  static func presentBatchMenu(
    from button: NSView, routeIDs: [String], activeGroupID: String?, store: RouteWorkbenchStore,
    context: PresentationContext, onDone: @escaping () -> Void
  ) {
    let idSet = Set(routeIDs.filter { !$0.isEmpty })
    guard !idSet.isEmpty else { return }
    let menu = NSMenu()
    menu.autoenablesItems = false
    let proxy = GroupMenuProxy(
      onSelect: { target in
        switch target {
        case .remove(let gid):
          Task { @MainActor in
            _ = try? await remove(routeIDs: Array(idSet), groupID: gid, store: store)
            onDone()
          }
        default:
          Task { @MainActor in
            _ = try? await assign(routeIDs: Array(idSet), target: target, store: store)
            onDone()
          }
        }
      },
      onNewGroup: {
        presentNewGroupPopover(from: button, store: store, context: context) { name in
          Task { @MainActor in
            _ = try? await assign(routeIDs: Array(idSet), target: .new(name: name), store: store)
            onDone()
          }
        }
      })
    objc_setAssociatedObject(menu, &GroupMenuProxy.assocKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

    let addHeading = NSMenuItem(
      title: context.text("action.routes.groups_add_to"), action: nil, keyEquivalent: "")
    addHeading.isEnabled = false
    menu.addItem(addHeading)
    for group in store.groups {
      let item = NSMenuItem(
        title: group.name, action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
      item.target = proxy
      item.representedObject = GroupTargetBox(.existing(id: group.id, name: group.name))
      item.image = PaxRouteIcon.image("folder")
      item.preferVisibleImage()
      menu.addItem(item)
    }
    let create = NSMenuItem(
      title: context.text("action.routes.new_group") + "…",
      action: #selector(GroupMenuProxy.createNew), keyEquivalent: "")
    create.target = proxy
    create.image = PaxRouteIcon.image("folder.badge.plus")
    create.preferVisibleImage()
    menu.addItem(create)

    let removable = store.groups.filter { !$0.members.isDisjoint(with: idSet) }
    if !removable.isEmpty {
      menu.addItem(.separator())
      let rmHeading = NSMenuItem(
        title: context.text("action.routes.groups_remove_from"), action: nil, keyEquivalent: "")
      rmHeading.isEnabled = false
      menu.addItem(rmHeading)
      if let activeGroupID, let current = removable.first(where: { $0.id == activeGroupID }) {
        let item = NSMenuItem(
          title: context.text("action.routes.groups_remove_current") + "（\(current.name)）",
          action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
        item.target = proxy
        item.representedObject = GroupTargetBox(.remove(id: current.id))
        item.image = PaxRouteIcon.image("folder.badge.minus")
        item.preferVisibleImage()
        menu.addItem(item)
      }
      for group in removable where group.id != activeGroupID {
        let item = NSMenuItem(
          title: group.name, action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
        item.target = proxy
        item.representedObject = GroupTargetBox(.remove(id: group.id))
        item.image = PaxRouteIcon.image("folder.badge.minus")
        item.preferVisibleImage()
        menu.addItem(item)
      }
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
    objc_setAssociatedObject(menu, &GroupMenuProxy.assocKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

    if includeDefault {
      let item = NSMenuItem(title: "默认", action: #selector(GroupMenuProxy.pick(_:)), keyEquivalent: "")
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
  init(onSelect: @escaping (RouteGroupTarget) -> Void, onNewGroup: @escaping () -> Void) {
    self.onSelect = onSelect
    self.onNewGroup = onNewGroup
  }
  @objc func pick(_ sender: NSMenuItem) {
    guard let box = sender.representedObject as? GroupTargetBox else { return }
    onSelect(box.target)
  }
  @objc func createNew() { onNewGroup() }
}
