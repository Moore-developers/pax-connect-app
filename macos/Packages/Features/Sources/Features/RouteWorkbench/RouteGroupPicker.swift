import AppKit
import PaxCore
import PaxUI

enum RouteGroupTarget: Equatable {
  case defaultGroup
  case existing(id: String, name: String)
  case new(name: String)

  var displayName: String {
    switch self {
    case .defaultGroup: return "默认"
    case .existing(_, let name), .new(let name): return name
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

    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
  }

  static func promptNewGroupName(from window: NSWindow, onCreate: @escaping (String) -> Void) {
    let alert = NSAlert()
    alert.messageText = "新建线路分组"
    alert.informativeText = "输入分组名称，确认后将自动归入该分组。"
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
    field.placeholderString = "例如：香港专线、测试节点"
    alert.accessoryView = field
    alert.addButton(withTitle: "确定")
    alert.addButton(withTitle: "取消")
    alert.window.initialFirstResponder = field
    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn else { return }
      let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      onCreate(trimmed)
    }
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
