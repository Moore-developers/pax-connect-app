import AppKit
import Observation
import PaxCore
import PaxUI

/// The same native menu is used for every status-item activation.
@MainActor
public final class MenuBarMenuController: NSObject, NSMenuDelegate {
  public enum Destination {
    case openMainWindow, dashboard, routes, importRoutes, traffic, aiSessions, toggleContextFloat,
      logs, settings, diagnostics, toggleProxy
  }
  public let menu = NSMenu(title: "Pax Connect")
  public static var loadingImage: NSImage { PaxMenuBarIcon.image(isActive: false) }
  public var onStatusChange: ((NSImage, String) -> Void)? { didSet { update() } }
  public var isTerminating = false { didSet { update() } }
  private let language: InterfaceLanguageStore?
  private var frozenContext = PresentationContext.chinese
  private var context: PresentationContext {
    session.isOpen ? frozenContext : language?.context ?? .chinese
  }
  let session: MenuBarSession
  private let navigate: (Destination) -> Void
  private let quit: () -> Void
  private let selectedItem = NSMenuItem()
  private let emptyRoutesItem = NSMenuItem()
  private var routeItems: [NSMenuItem] = []
  private let statusItem = NSMenuItem()
  private let toggleItem = NSMenuItem()
  private let feedbackItem = NSMenuItem()
  private let problemItem = NSMenuItem()
  private let contextFloatItem = NSMenuItem()
  private let quitItem = NSMenuItem()
  private var contextSnapshot: AISessionMonitorSnapshot = .empty
  private var contextRecovery: AISessionMonitorRecovery?
  private var contextFloatVisible = false

  public init(
    routes: RoutesStore, connection: ConnectionStore,
    language: InterfaceLanguageStore? = nil,
    onNavigate: @escaping (Destination) -> Void, onQuit: @escaping () -> Void
  ) {
    self.language = language
    menu.appearance = NSAppearance(named: .aqua)
    session = MenuBarSession(routes: routes, connection: connection)
    navigate = onNavigate
    quit = onQuit
    super.init()
    configure()
  }
  public init(
    demo: WorkbenchDemoStore,
    language: InterfaceLanguageStore? = nil,
    onNavigate: @escaping (Destination) -> Void, onQuit: @escaping () -> Void
  ) {
    self.language = language
    session = MenuBarSession(routes: demo.catalog, connection: demo.connection, demo: demo)
    navigate = onNavigate
    quit = onQuit
    super.init()
    configure()
  }
  private func configure() {
    menu.autoenablesItems = false
    menu.delegate = self
    session.onChange = { [weak self] in self?.update() }
    build()
    update()
    observeLanguage()
  }
  private func observeLanguage() {
    withObservationTracking {
      _ = language?.context
      if !session.isOpen { update() }
    } onChange: { [weak self] in
      Task { @MainActor in self?.observeLanguage() }
    }
  }
  public func menuWillOpen(_ menu: NSMenu) {
    frozenContext = language?.context ?? .chinese
    session.context = frozenContext
    session.open()
    build()
    update()
  }
  public func updateContextMonitor(
    snapshot: AISessionMonitorSnapshot,
    recovery: AISessionMonitorRecovery?,
    isFloatVisible: Bool
  ) {
    contextSnapshot = snapshot
    contextRecovery = recovery
    contextFloatVisible = isFloatVisible
    updateContextFloatItem()
  }
  public func menuDidClose(_ menu: NSMenu) { session.close() }
  private func build() {
    menu.removeAllItems()
    routeItems = []
    statusItem.isEnabled = false
    menu.addItem(statusItem)
    configure(toggleItem, title: "", action: #selector(toggle))
    menu.addItem(toggleItem)
    feedbackItem.isEnabled = false
    menu.addItem(feedbackItem)
    configure(
      problemItem, title: context.text("network_controls.99430bb999"),
      action: #selector(showProblems))
    problemItem.image = icon("exclamationmark.triangle")
    menu.addItem(problemItem)
    menu.addItem(.separator())
    selectedItem.target = self
    selectedItem.action = #selector(selectRoute(_:))
    menu.addItem(selectedItem)
    emptyRoutesItem.isEnabled = false
    menu.addItem(emptyRoutesItem)
    for row in session.recommendationRows { addRoute(row) }
    menu.addItem(.separator())
    configure(contextFloatItem, title: "", action: #selector(openPage(_:)))
    contextFloatItem.representedObject = Destination.toggleContextFloat
    contextFloatItem.image = icon("sidebar.squares.right")
    contextFloatItem.keyEquivalent = "w"
    contextFloatItem.keyEquivalentModifierMask = [.option, .shift]
    updateContextFloatItem()
    menu.addItem(contextFloatItem)
    menu.addItem(.separator())
    add(context.text("app.open_main_window"), .openMainWindow, symbol: "macwindow")
    configure(quitItem, title: "", action: #selector(terminate))
    quitItem.image = icon("power")
    menu.addItem(quitItem)
    if #available(macOS 27.0, *) {
      for item in menu.items { item.preferredImageVisibility = .visible }
    }
  }
  private func configure(_ item: NSMenuItem, title: String, action: Selector) {
    item.title = title
    item.target = self
    item.action = action
  }
  private func add(_ title: String, _ destination: Destination, symbol: String) {
    let item = NSMenuItem(title: title, action: #selector(openPage(_:)), keyEquivalent: "")
    item.target = self
    item.representedObject = destination
    item.image = icon(symbol)
    menu.addItem(item)
  }
  private func icon(_ symbol: String) -> NSImage? {
    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    image?.isTemplate = true
    return image
  }
  private func addRoute(_ row: MenuBarSession.Row) {
    let item = NSMenuItem(title: "", action: #selector(selectRoute(_:)), keyEquivalent: "")
    item.target = self
    item.representedObject = row.id
    item.identifier = NSUserInterfaceItemIdentifier("menu-route-" + row.id)
    item.image = icon("network")
    routeItems.append(item)
    menu.addItem(item)
  }
  private func update() {
    session.context = context
    onStatusChange?(session.statusImage, "Pax Connect · " + session.status)
    statusItem.title =
      "Pax Connect · "
      + (isTerminating ? context.text("network_controls.0ae60dd37b") : session.status)
    statusItem.image = session.statusImage
    toggleItem.image = icon(session.connection.proxyEnabled ? "pause.circle" : "play.circle")
    toggleItem.title =
      session.connection.proxyEnabled
      ? context.text("network_controls.4c3933d49f") : context.text("network_controls.7cca04973e")
    toggleItem.isEnabled = session.canToggle && !isTerminating
    feedbackItem.title = session.feedback ?? ""
    feedbackItem.isHidden = session.feedback == nil
    problemItem.isHidden = !session.hasProblem
    problemItem.isEnabled = !isTerminating
    quitItem.title =
      session.connection.proxyEnabled
      ? context.text("network_controls.4f5458731a") : context.text("network_controls.a553ab0600")
    quitItem.isEnabled = !isTerminating
    for item in menu.items where item.action == #selector(openPage(_:)) {
      item.isEnabled = !isTerminating
    }
    updateContextFloatItem()
    emptyRoutesItem.title = context.text("network_controls.f79a978d6b")
    emptyRoutesItem.isHidden = session.selectedRow != nil || !session.recommendationRows.isEmpty
    if let selected = session.selectedRow {
      selectedItem.isHidden = false
      updateRoute(selectedItem, row: selected)
    } else {
      selectedItem.isHidden = true
    }
    for (index, item) in routeItems.enumerated() where index < session.recommendationRows.count {
      updateRoute(item, row: session.recommendationRows[index])
    }
  }
  private func updateRoute(_ item: NSMenuItem, row: MenuBarSession.Row) {
    item.image = icon("network")
    let name =
      row.route.name.count > PaxTheme.MenuBar.maximumNameCharacters
      ? String(row.route.name.prefix(PaxTheme.MenuBar.maximumNameCharacters - 1)) + "…"
      : row.route.name
    item.title = name + "\t" + row.latency
    let paragraph = NSMutableParagraphStyle()
    paragraph.tabStops = [
      NSTextTab(textAlignment: .right, location: PaxTheme.MenuBar.latencyTabStop)
    ]
    let title = NSMutableAttributedString(
      string: item.title, attributes: [.paragraphStyle: paragraph])
    title.addAttribute(
      .font, value: PaxTheme.MenuBar.latencyFont,
      range: (item.title as NSString).range(of: row.latency, options: .backwards))
    item.attributedTitle = title
    item.state = row.checked ? .on : .off
    item.isEnabled = row.enabled && !isTerminating
    item.toolTip = row.route.name + "；" + row.detail
    item.setAccessibilityLabel(
      row.route.name + (row.checked ? context.text("network_controls.acfd7e498c") : "，")
        + row.latency)
    item.representedObject = row.id
  }
  private func updateContextFloatItem() {
    let english = context.language == .english
    if let rec = contextRecovery {
      contextFloatItem.title =
        english
        ? "Session Context · Compacted to \(rec.toContextK)k (-\(rec.dropPercent)%)"
        : "会话上下文 · 已压缩至 \(rec.toContextK)k（省 \(rec.dropPercent)%）"
      contextFloatItem.toolTip = context.text(
        "ai_context_status.tooltip_compacted",
        ["contextK": String(rec.toContextK), "drop": String(rec.dropPercent)])
    } else if let risk = contextSnapshot.topRiskItem {
      let needCount = max(1, contextSnapshot.riskCount + contextSnapshot.rewriteCount)
      if english {
        let detail = needCount > 1 ? "\(needCount) alerts" : "Action needed"
        contextFloatItem.title = "Session Context · \(risk.contextK)k (\(detail))"
      } else {
        let detail = needCount > 1 ? "\(needCount) 项预警" : "需处理"
        contextFloatItem.title = "会话上下文 · \(risk.contextK)k（\(detail)）"
      }
      contextFloatItem.toolTip = context.text(
        "ai_context_status.tooltip_risk",
        [
          "project": risk.displayProject, "badge": risk.badge,
          "contextK": String(risk.contextK), "limitK": String(risk.limitK),
        ])
    } else if let latest = contextSnapshot.latestItem {
      contextFloatItem.title =
        english
        ? "Session Context · \(latest.contextK)k (Healthy)"
        : "会话上下文 · \(latest.contextK)k（正常）"
      contextFloatItem.toolTip = context.text(
        "ai_context_status.tooltip_healthy",
        [
          "project": latest.displayProject,
          "contextK": String(latest.contextK), "limitK": String(latest.limitK),
        ])
    } else {
      contextFloatItem.title = english ? "Session Context Panel" : "会话上下文浮窗"
      contextFloatItem.toolTip = context.text("ai_context_status.tooltip_default")
    }
    contextFloatItem.state = contextFloatVisible ? .on : .off
    contextFloatItem.isEnabled = !isTerminating
  }
  @objc private func selectRoute(_ sender: NSMenuItem) {
    guard !isTerminating, let id = sender.representedObject as? String else { return }
    session.select(id)
  }
  @objc private func openPage(_ sender: NSMenuItem) {
    guard !isTerminating, let destination = sender.representedObject as? Destination else { return }
    navigate(destination)
  }
  @objc private func toggle() {
    guard !isTerminating else { return }
    if let demo = session.demo { demo.perform(.toggleProxy) } else { navigate(.toggleProxy) }
  }
  @objc private func showProblems() { if !isTerminating { navigate(.diagnostics) } }
  @objc private func terminate() { if !isTerminating { quit() } }
}
