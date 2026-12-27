import AppKit
import Darwin
import PaxCore
import PaxUI

private final class QuickRouteMenuPayload: NSObject {
  enum Action {
    case setDestination(RoutingWorkbenchStore.Destination, String)
    case resetDefault
  }
  let rowID: String
  let displayName: String
  let method: RoutingWorkbenchStore.Method
  let target: String
  let action: Action

  init(
    rowID: String, displayName: String, method: RoutingWorkbenchStore.Method, target: String,
    action: Action
  ) {
    self.rowID = rowID
    self.displayName = displayName
    self.method = method
    self.target = target
    self.action = action
  }
}

extension RoutingTrafficList {
  func appendQuickRouteItems(to menu: NSMenu, rowID: String) {
    guard store.telemetry != nil, let fact = store.liveFact(id: rowID) else { return }
    guard fact.kind != "dns", fact.objectID != "unattributed", !fact.objectID.isEmpty else { return }

    let target = fact.objectID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !target.isEmpty else { return }
    let method = Self.inferredMethod(
      dimension: store.dimension, fact: fact, target: target, applications: store.applications)

    let isEN = context.language == .english
    let matches = matchingEditableRules(method: method, target: target)
    let priorityExisting = matches.first(where: { $0.packageID == "priority" })?.rule
    let activeDest = priorityExisting?.destination ?? matches.first(where: { $0.rule.enabled })?.rule.destination
    let matchSource = fact.latestMatch?.source ?? ""
    let hasRuleHint =
      !matches.isEmpty
      || matchSource.contains("优先")
      || matchSource.lowercased().contains("priority")
    let displayName = fact.name.isEmpty ? target : fact.name
    let lowerTarget = target.lowercased()
    let isCoreProcess =
      method == .process
      && (lowerTarget.contains("pax-engine")
        || lowerTarget.contains("pax-connectd")
        || lowerTarget.contains("pax-core"))

    menu.addItem(.separator())

    let shortName = displayName.count > 22 ? String(displayName.prefix(21)) + "…" : displayName
    let scopeTitle =
      isEN
      ? "For \(shortName) only (global route unchanged)"
      : "仅针对「\(shortName)」（不影响全局线路）"
    let headerItem = NSMenuItem(title: scopeTitle, action: nil, keyEquivalent: "")
    headerItem.isEnabled = false
    headerItem.attributedTitle = NSAttributedString(
      string: scopeTitle,
      attributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium),
        .foregroundColor: NSColor.secondaryLabelColor,
      ])
    menu.addItem(headerItem)

    let proxyTitle = isEN ? "Use Current Proxy" : "走当前代理"
    let directTitle = isEN ? "Direct" : "直连"
    let blockTitle = isEN ? "Block" : "阻断"

    let routes = sortedAvailableRoutes()
    if !routes.isEmpty {
      let subTitle = isEN ? "Pin to Route" : "固定走线路"
      let submenuItem = NSMenuItem(title: subTitle, action: nil, keyEquivalent: "")
      submenuItem.attributedTitle = Self.menuTitleWithIcon(
        subTitle, symbol: "point.3.connected.trianglepath.dotted")
      let submenu = NSMenu()
      for route in routes {
        let title: String
        if let ms = Self.routeLatencyMS(route) {
          title = "\(route.name) · \(ms) ms"
        } else {
          title = route.name
        }
        let checked = activeDest == .route(route.id)
        submenu.addItem(
          makeQuickRouteItem(
            title: title, symbol: "network", checked: checked,
            payload: .init(
              rowID: rowID, displayName: displayName, method: method, target: target,
              action: .setDestination(.route(route.id), route.name))))
      }
      submenuItem.submenu = submenu
      if case .route = activeDest { submenuItem.state = .on }
      menu.addItem(submenuItem)
    }

    menu.addItem(
      makeQuickRouteItem(
        title: proxyTitle, symbol: "globe", checked: activeDest == .global,
        payload: .init(
          rowID: rowID, displayName: displayName, method: method, target: target,
          action: .setDestination(.global, proxyTitle))))
    menu.addItem(
      makeQuickRouteItem(
        title: directTitle, symbol: "arrow.up.right", checked: activeDest == .direct,
        payload: .init(
          rowID: rowID, displayName: displayName, method: method, target: target,
          action: .setDestination(.direct, directTitle))))
    if !isCoreProcess {
      menu.addItem(
        makeQuickRouteItem(
          title: blockTitle, symbol: "nosign", checked: activeDest == .block,
          payload: .init(
            rowID: rowID, displayName: displayName, method: method, target: target,
            action: .setDestination(.block, blockTitle))))
    }

    if hasRuleHint {
      menu.addItem(.separator())
      menu.addItem(
        makeQuickRouteItem(
          title: isEN ? "Restore Default Routing" : "恢复默认分流",
          symbol: "arrow.clockwise", checked: false,
          payload: .init(
            rowID: rowID, displayName: displayName, method: method, target: target,
            action: .resetDefault)))
    }
  }

  private func makeQuickRouteItem(
    title: String, symbol: String, checked: Bool, payload: QuickRouteMenuPayload
  ) -> NSMenuItem {
    let item = NSMenuItem(
      title: title, action: #selector(RoutingTrafficList.applyQuickRouteMenuItem(_:)),
      keyEquivalent: "")
    item.attributedTitle = Self.menuTitleWithIcon(title, symbol: symbol)
    item.target = self
    item.representedObject = payload
    item.state = checked ? .on : .off
    return item
  }

  static func menuTitleWithIcon(_ title: String, symbol: String) -> NSAttributedString {
    let font = NSFont.menuFont(ofSize: 0)
    let out = NSMutableAttributedString()
    if let img = PaxRouteIcon.image(symbol, size: 13) ?? PaxIcon.image(symbol, size: 13) {
      let attachment = NSTextAttachment()
      attachment.image = img
      let yOffset = (font.capHeight - 13) / 2
      attachment.bounds = NSRect(x: 0, y: yOffset, width: 13, height: 13)
      out.append(NSAttributedString(attachment: attachment))
      out.append(NSAttributedString(string: "  ", attributes: [.font: font]))
    }
    out.append(NSAttributedString(string: title, attributes: [.font: font]))
    return out
  }

  private func matchingEditableRules(
    method: RoutingWorkbenchStore.Method, target: String
  ) -> [(packageID: String, rule: RoutingWorkbenchStore.Rule)] {
    var out: [(packageID: String, rule: RoutingWorkbenchStore.Rule)] = []
    for pack in store.packages where pack.kind == .priority || pack.kind == .local {
      for rule in pack.rules
      where rule.method == method && rule.target.caseInsensitiveCompare(target) == .orderedSame {
        out.append((pack.id, rule))
      }
    }
    return out
  }

  private func existingPriorityRule(
    method: RoutingWorkbenchStore.Method, target: String
  ) -> RoutingWorkbenchStore.Rule? {
    matchingEditableRules(method: method, target: target)
      .first(where: { $0.packageID == "priority" })?.rule
  }

  private func sortedAvailableRoutes() -> [NodeProfile] {
    let raw = availableRoutes?() ?? store.libraryRoutes
    return raw.filter { !$0.hidden }.sorted { (lhs: NodeProfile, rhs: NodeProfile) -> Bool in
      let lm = Self.routeLatencyMS(lhs) ?? UInt32.max
      let rm = Self.routeLatencyMS(rhs) ?? UInt32.max
      if lm != rm { return lm < rm }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
  }

  private static func routeLatencyMS(_ route: NodeProfile) -> UInt32? {
    guard let s = route.testSummary, s.success else { return nil }
    let ms = s.stableMS > 0 ? s.stableMS : s.durationMS
    return ms > 0 ? ms : nil
  }

  @objc func applyQuickRouteMenuItem(_ item: NSMenuItem) {
    guard let payload = item.representedObject as? QuickRouteMenuPayload,
      let telemetry = store.telemetry
    else { return }
    let isEN = context.language == .english
    quickRouteToken &+= 1
    let token = quickRouteToken
    let previousTask = quickRouteTask
    quickRouteTask = Task { @MainActor [weak self] in
      // 串行等待前一次规则写入完成，避免快速连点撞 revision 冲突
      await previousTask?.value
      guard let self, self.quickRouteToken == token else { return }
      do {
        if self.store.package("priority") == nil || self.store.libraryRevision == 0 {
          let snapshot = try await telemetry.routingLibrary()
          self.store.applyLibrary(snapshot)
        }
        guard self.quickRouteToken == token else { return }
        let shortName = payload.displayName
        switch payload.action {
        case .setDestination(let dest, let label):
          let saveAttempt: () async throws -> Void = {
            let existing = self.existingPriorityRule(method: payload.method, target: payload.target)
            let draft = RoutingWorkbenchStore.RuleDraft(
              id: existing?.id,
              packageID: "priority",
              method: payload.method,
              target: payload.target,
              destination: dest)
            try await self.store.saveLibrary(.rule(draft))
          }
          do {
            try await saveAttempt()
          } catch {
            // 遇到版本冲突时自动拉取最新快照重试 1 次
            let refreshed = try await telemetry.routingLibrary()
            self.store.applyLibrary(refreshed)
            try await saveAttempt()
          }
          guard self.quickRouteToken == token else { return }
          let dialog: RoutingQuickRoutePopover.Payload
          switch dest {
          case .block:
            dialog = .init(
              title: isEN ? "“\(shortName)” Blocked" : "「\(shortName)」新规则「阻断」已生效",
              summary: isEN
                ? "New connections will be blocked; other apps are unaffected."
                : "后续新连接将被拦截，其他应用不受影响。",
              pillLeft: isEN ? "Blocked" : "已阻断",
              pillRight: isEN ? "Right-click to reset" : "右键可恢复默认",
              tint: .systemRed,
              at: Date())
          case .direct:
            dialog = .init(
              title: isEN ? "“\(shortName)” Set to Direct" : "「\(shortName)」新规则「直连」已生效",
              summary: isEN
                ? "Traffic will connect directly without proxy; other apps are unaffected."
                : "之后会直接联网、不走代理，其他应用不受影响。",
              pillLeft: isEN ? "Direct Connection" : "直接联网",
              pillRight: isEN ? "Active" : "已生效",
              tint: .systemGreen,
              at: Date())
          case .global:
            dialog = .init(
              title: isEN
                ? "“\(shortName)” Set to Current Proxy"
                : "「\(shortName)」新规则「走当前代理」已生效",
              summary: isEN
                ? "Traffic will use proxy and follow your active primary route."
                : "之后会强制走代理，并跟随你当前选中的主线路。",
              pillLeft: isEN ? "Follow Current Route" : "跟随当前主线路",
              pillRight: isEN ? "Active" : "已生效",
              tint: .controlAccentColor,
              at: Date())
          default:
            dialog = .init(
              title: isEN ? "“\(shortName)” Pinned to Route" : "「\(shortName)」新规则「固定线路」已生效",
              summary: isEN
                ? "Always uses the route below, even if you switch your primary route."
                : "之后会固定走下方线路，切换主线路也不会影响它。",
              pillLeft: label,
              pillRight: isEN ? "Pinned" : "已锁定",
              tint: .controlAccentColor,
              at: Date())
          }
          self.activeTable.updateCells([payload.rowID: IndexSet(integersIn: self.activeColumns.indices)])
          RoutingQuickRoutePopover.shared.show(dialog, relativeTo: self.activeTable, isEnglish: isEN)
        case .resetDefault:
          let snapshot = try await telemetry.routingLibrary()
          self.store.applyLibrary(snapshot)
          let matches = self.matchingEditableRules(method: payload.method, target: payload.target)
          for entry in matches {
            try await self.store.deleteLibraryRule(
              packageID: entry.packageID, ruleID: entry.rule.id)
          }
          guard self.quickRouteToken == token else { return }
          self.activeTable.updateCells([payload.rowID: IndexSet(integersIn: self.activeColumns.indices)])
          RoutingQuickRoutePopover.shared.show(
            .init(
              title: isEN ? "“\(shortName)” Restored to Default" : "「\(shortName)」已恢复默认分流",
              summary: isEN
                ? "Custom override removed; now handled by automatic system routing."
                : "自定义规则已清除，现在按系统自动分流处理。",
              pillLeft: isEN ? "System Default Routing" : "系统默认分流",
              pillRight: isEN ? "Restored" : "已恢复",
              tint: .systemGreen,
              at: Date()),
            relativeTo: self.activeTable, isEnglish: isEN)
        }
      } catch {
        guard self.quickRouteToken == token else { return }
        let message = ProductErrorPresentation.display(error)
        RoutingQuickRoutePopover.shared.show(
          .init(
            title: isEN ? "Rule Update Failed" : "规则更新失败",
            summary: message,
            pillLeft: payload.displayName,
            pillRight: isEN ? "Failed" : "未生效",
            tint: .systemRed,
            at: Date()),
          relativeTo: self.activeTable, isEnglish: isEN)
        self.onQuickRouteFeedback?(message)
      }
    }
  }

  static func priorityDestinationBadge(
    for fact: TrafficRow, store: RoutingWorkbenchStore, context: PresentationContext
  ) -> (text: String, color: NSColor)? {
    guard fact.kind != "dns", fact.objectID != "unattributed" else { return nil }
    let target = fact.objectID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !target.isEmpty else { return nil }
    let method = inferredMethod(
      dimension: store.dimension, fact: fact, target: target, applications: store.applications)
    guard let pack = store.package("priority"),
      let rule = pack.rules.first(where: {
        $0.enabled && $0.method == method && $0.target.caseInsensitiveCompare(target) == .orderedSame
      })
    else { return nil }
    let isEN = context.language == .english
    switch rule.destination {
    case .route(let id):
      let name = store.libraryRoutes.first(where: { $0.id == id })?.name ?? id
      return (isEN ? "Pinned → \(name)" : "已指定 → \(name)", .controlAccentColor)
    case .direct:
      return (isEN ? "Rule: Direct" : "已设直连 · 新连接生效", .systemGreen)
    case .global:
      return (isEN ? "Rule: Current Proxy" : "已设当前代理 · 新连接生效", .controlAccentColor)
    case .block:
      return (isEN ? "Rule: Blocked" : "已设阻断 · 新连接拦截", .systemRed)
    case .followDefault:
      return nil
    }
  }

  private static func methodLabel(_ method: RoutingWorkbenchStore.Method, isEnglish: Bool) -> String
  {
    switch method {
    case .application: return isEnglish ? "App Rule" : "应用规则"
    case .domain, .domainSuffix: return isEnglish ? "Domain Rule" : "域名规则"
    case .ip, .cidr: return isEnglish ? "IP Rule" : "IP 规则"
    case .process: return isEnglish ? "Process Rule" : "进程规则"
    default: return isEnglish ? "Priority Rule" : "优先规则"
    }
  }

  /// 悬停快捷切规则入口（域名行一键「直连 / 代理」）。
  func applyInlineQuickRoute(rowID: String, destination: RoutingWorkbenchStore.Destination) {
    guard store.telemetry != nil, let fact = factForRow(rowID) else { return }
    let target = fact.objectID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !target.isEmpty, fact.kind != "dns", target != "unattributed" else { return }
    let method = Self.inferredMethod(
      dimension: store.dimension, fact: fact, target: target, applications: store.applications)
    let isEN = context.language == .english
    let destLabel: String =
      destination == .direct ? (isEN ? "Direct" : "直连") : (isEN ? "Proxy" : "代理")
    let payload = QuickRouteMenuPayload(
      rowID: rowID, displayName: fact.name.isEmpty ? target : fact.name,
      method: method, target: target, action: .setDestination(destination, destLabel))
    let synthetic = NSMenuItem()
    synthetic.representedObject = payload
    applyQuickRouteMenuItem(synthetic)
  }

  private static func inferredMethod(
    dimension: RoutingWorkbenchStore.Dimension,
    fact: TrafficRow,
    target: String,
    applications: [RoutingWorkbenchStore.Application]
  ) -> RoutingWorkbenchStore.Method {
    if isIPLiteral(target) { return .ip }
    switch dimension {
    case .domain:
      return .domainSuffix
    case .system:
      return .process
    case .application, .anomaly:
      if fact.sourceKind == "domain" || fact.kind == "domain" || looksLikeWebDomain(target) {
        return .domainSuffix
      }
      if fact.sourceKind == "system" { return .process }
      if applications.contains(where: { $0.id.caseInsensitiveCompare(target) == .orderedSame }) {
        return .application
      }
      return .application
    }
  }

  private static func looksLikeWebDomain(_ target: String) -> Bool {
    let lower = target.lowercased()
    let reverseDNSPrefixes = ["com.", "org.", "net.", "io.", "dev.", "app.", "cn.", "me.", "co.", "ai."]
    if reverseDNSPrefixes.contains(where: { lower.hasPrefix($0) }) {
      return false
    }
    let webTLDs = [
      ".com", ".net", ".org", ".io", ".cn", ".ai", ".dev", ".app", ".co", ".me", ".tv", ".gg",
      ".cc", ".xyz", ".cloud", ".google", ".edu", ".gov", ".info", ".top", ".site",
    ]
    return webTLDs.contains(where: { lower.hasSuffix($0) })
  }

  private static func isIPLiteral(_ value: String) -> Bool {
    var addr4 = in_addr()
    if inet_pton(AF_INET, value, &addr4) == 1 { return true }
    var addr6 = in6_addr()
    return inet_pton(AF_INET6, value, &addr6) == 1
  }
}
