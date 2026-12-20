import AppKit
import Features
import PaxCore
import PaxUI

/// 工作台窗口：生产模式使用 AppDelegate 注入的共享状态，演示模式使用独立离线工厂。
@MainActor
final class WorkbenchWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
  private var liveTelemetry: TelemetryStore?
  private var liveRefresh: PaxRefresh?
  private var liveAppUpdate: AppUpdateStore?
  private let store: WorkbenchDemoStore?
  let shell: WorkbenchShellViewController
  private let workbenchWindow: WorkbenchWindow
  private var workbenchRoot: NSViewController?
  private var occludedTrimTask: Task<Void, Never>?
  private var memoryPressureSource: DispatchSourceMemoryPressure?
  var onWindowShown: (@MainActor () -> Void)?
  var onWindowClosed: (@MainActor () -> Void)?

  convenience init(language: InterfaceLanguageStore? = nil) {
    #if DEBUG
      if let forced = ProcessInfo.processInfo.environment["PAX_DEMO_LANG"] {
        language?.choose(forced == "en" ? .english : .chinese)
      }
    #endif
    let demo = WorkbenchDemoStore()
    if let context = language?.context {
      demo.refreshPresentationLanguage(context)
    }
    self.init(shell: WorkbenchShellViewController(store: demo, language: language), store: demo)
  }
  convenience init(
    routes: RoutesStore, connection: ConnectionStore, telemetry: TelemetryStore? = nil,
    aiProfiles: AIProfilesStore? = nil, aiUsage: AIUsageDataStore? = nil,
    dashboardSources: DashboardSources? = nil, refresh: PaxRefresh? = nil,
    mcpAccess: MCPAccessActions? = nil, engineService: EngineServiceActions? = nil,
    language: InterfaceLanguageStore? = nil,
    trafficAlerts: TrafficAlertsStore? = nil, appUpdate: AppUpdateStore? = nil
  ) {
    telemetry?.setWindowVisible(true)
    telemetry?.setAppActive(NSApp.isActive)
    self.init(
      shell: WorkbenchShellViewController(
        routes: routes, connection: connection, telemetry: telemetry, aiProfiles: aiProfiles,
        aiUsage: aiUsage, dashboardSources: dashboardSources, refresh: refresh,
        mcpAccess: mcpAccess, engineService: engineService, language: language,
        trafficAlerts: trafficAlerts,
        appUpdate: appUpdate),
      store: nil)
    liveTelemetry = telemetry
    liveRefresh = refresh
    liveAppUpdate = appUpdate
  }
  private init(shell: WorkbenchShellViewController, store: WorkbenchDemoStore?) {
    self.shell = shell
    self.store = store
    let window = WorkbenchWindow(
      contentRect: NSRect(origin: .zero, size: PaxTheme.Layout.defaultWindow),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.title = "Pax Connect"
    window.backgroundColor = PaxTheme.Color.workspace
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.center()
    workbenchWindow = window
    super.init(window: window)
    window.delegate = self
    let root = NSViewController()
    root.view = NSView(frame: NSRect(origin: .zero, size: PaxTheme.Layout.defaultWindow))
    root.addChild(shell)
    shell.view.frame = root.view.bounds
    shell.view.autoresizingMask = [.width, .height]
    root.view.addSubview(shell.view)
    if let content = shell.splitViewItems.last?.viewController.view {
      let dragArea = WorkbenchTitlebarDragArea()
      window.extendedTitlebar = dragArea
      dragArea.translatesAutoresizingMaskIntoConstraints = false
      root.view.addSubview(dragArea)
      NSLayoutConstraint.activate([
        dragArea.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        dragArea.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
        dragArea.topAnchor.constraint(equalTo: root.view.topAnchor),
        dragArea.bottomAnchor.constraint(
          equalTo: root.view.safeAreaLayoutGuide.topAnchor, constant: PaxTheme.Spacing.pageTop),
      ])
    }
    workbenchRoot = root
    contentViewController = root
    window.fitToScreen()
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenParametersChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    let environment = ProcessInfo.processInfo.environment
    if let name = environment["PAX_DEMO_SCENARIO"],
      let preset = WorkbenchDemoStore.Scenario(rawValue: name)
    {
      store?.perform(.selectScenario(preset))
    }
    if environment["PAX_START_PAGE"] == "routes" || environment["PAX_DEMO_ROUTES"] == "1" {
      shell.showRoutes()
    }
    if environment["PAX_DEMO_GALLERY"] == "1" { shell.showComponents() }
    if environment["PAX_DEMO_LOGS"] == "1" { shell.showLogs() }
    if environment["PAX_DEMO_SETTINGS"] == "1" { shell.showSettings() }
    if environment["PAX_START_PAGE"] == "ai-usage" { shell.showAIUsage() }
    installMenu()
    installMemoryPressureObserver()
    shell.onPresentationChange = { [weak self] context in self?.applyLanguage(context) }
    if let context = shell.language?.context { applyLanguage(context) }
    #if DEBUG
      if let captureDir = environment["PAX_DEMO_CAPTURE_DIR"], !captureDir.isEmpty, store != nil {
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(600))
          await self?.shell.captureDemoScreenshots(to: captureDir)
        }
      }
    #endif
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  isolated deinit {
    occludedTrimTask?.cancel()
    memoryPressureSource?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  /// Explicitly detaches delegates, observers, and child view hierarchy before releasing
  /// the window controller so ARC frees the entire main window tree on close.
  func teardownForRelease() {
    occludedTrimTask?.cancel()
    occludedTrimTask = nil
    memoryPressureSource?.cancel()
    memoryPressureSource = nil
    NotificationCenter.default.removeObserver(self)
    onWindowShown = nil
    onWindowClosed = nil
    shell.teardownForWindowClose()
    workbenchWindow.delegate = nil
    workbenchWindow.extendedTitlebar = nil
    contentViewController = nil
    workbenchRoot = nil
  }

  private func installMemoryPressureObserver() {
    let source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .main)
    source.setEventHandler { [weak self] in
      Task { @MainActor [weak self] in
        self?.shell.trimTransientMemory()
        URLCache.shared.removeAllCachedResponses()
      }
    }
    source.resume()
    memoryPressureSource = source
  }

  private func setVisible(_ visible: Bool) {
    liveTelemetry?.setWindowVisible(visible)
    liveRefresh?.setWindowVisible(visible)
    if visible {
      occludedTrimTask?.cancel()
      occludedTrimTask = nil
      shell.ensureSelectedTabMaterialized()
    } else if occludedTrimTask == nil {
      // 窗口被遮挡或最小化超过 60 秒主动释放离屏页，无需等待系统内存报警。
      occludedTrimTask = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
        guard let self else { return }
        self.occludedTrimTask = nil
        self.shell.trimTransientMemory()
        URLCache.shared.removeAllCachedResponses()
      }
    }
  }
  override func showWindow(_ sender: Any?) {
    if NSApp.activationPolicy() != .regular {
      NSApp.setActivationPolicy(.regular)
    }
    super.showWindow(sender)
    NSApp.activate(ignoringOtherApps: true)
    onWindowShown?()
  }

  func windowDidBecomeKey(_ notification: Notification) { setVisible(true) }
  func windowDidMiniaturize(_ notification: Notification) { setVisible(false) }
  func windowDidDeminiaturize(_ notification: Notification) { setVisible(true) }
  func windowWillClose(_ notification: Notification) {
    setVisible(false)
    occludedTrimTask?.cancel()
    occludedTrimTask = nil
    shell.trimTransientMemory(includeActive: true)
    URLCache.shared.removeAllCachedResponses()
    // 关窗后从底部程序坞隐藏，仅留顶部菜单栏图标；重新打开窗口时自动切回 .regular。
    if NSApp.activationPolicy() != .accessory {
      NSApp.setActivationPolicy(.accessory)
    }
    onWindowClosed?()
  }
  /// 最小化、App 隐藏、被完全遮挡都会让窗口不可见，停止刷新并记脏。
  func windowDidChangeOcclusionState(_ notification: Notification) {
    setVisible(window?.occlusionState.contains(.visible) ?? false)
  }
  func windowDidChangeScreen(_ notification: Notification) { workbenchWindow.scheduleScreenFit() }
  func windowDidMove(_ notification: Notification) { workbenchWindow.scheduleScreenFit() }
  func windowDidResize(_ notification: Notification) { workbenchWindow.scheduleScreenFit() }
  func windowWillStartLiveResize(_ notification: Notification) {
    workbenchWindow.resumeNormalSizing()
  }
  func windowDidEndLiveResize(_ notification: Notification) { workbenchWindow.scheduleScreenFit() }
  func windowWillEnterFullScreen(_ notification: Notification) {
    workbenchWindow.prepareForFullScreen()
  }
  func windowDidEnterFullScreen(_ notification: Notification) {
    workbenchWindow.fullScreenTransitionFinished()
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    workbenchWindow.fullScreenTransitionFinished()
  }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    workbenchWindow.fullScreenTransitionFinished()
  }
  @objc private func screenParametersChanged() { workbenchWindow.scheduleScreenFit() }
  func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
    workbenchWindow.boundedResize(frameSize)
  }
  func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame: NSRect) -> NSRect {
    window.screen?.visibleFrame ?? defaultFrame
  }
  @objc private func showAbout() {
    window?.deminiaturize(nil)
    showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
    shell.showAbout()
  }
  @objc private func showGallery() { shell.showComponents() }
  @objc private func showGettingStarted() { shell.showGettingStarted() }
  @objc private func find() { shell.focusSearch() }
  // AppKit rewrites the title of undo: using the system language.
  @objc private func undoEdit() { NSApp.keyWindow?.firstResponder?.undoManager?.undo() }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(undoEdit) {
      return NSApp.keyWindow?.firstResponder?.undoManager?.canUndo == true
    }
    return true
  }
  @objc private func minimumSize() { workbenchWindow.resize(to: PaxTheme.Layout.minimumWindow) }
  @objc private func designSize() { workbenchWindow.resize(to: PaxTheme.Layout.defaultWindow) }
  var menuDemoStore: WorkbenchDemoStore? { store }
  var hasWarmDashboardData: Bool { shell.dashboard.hasWarmData }
  func flushWarmCache() { shell.dashboard.flushWarmCache() }
  func openTabName(_ tab: String) {
    switch tab {
    case "dashboard": openMenuDestination(.dashboard)
    case "routes": openMenuDestination(.routes)
    case "traffic": openMenuDestination(.traffic)
    case "ai-usage", "ai-sessions": openMenuDestination(.aiSessions)
    case "logs": openMenuDestination(.logs)
    case "settings": openMenuDestination(.settings)
    case "diagnostics": openMenuDestination(.diagnostics)
    default: openMenuDestination(.openMainWindow)
    }
  }

  enum MenuDestination {
    case openMainWindow, dashboard, routes, importRoutes, traffic, aiSessions, logs, settings,
      diagnostics, toggleProxy
  }

  func openMenuDestination(_ destination: MenuDestination) {
    guard let window else { return }
    window.deminiaturize(nil)
    showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
    guard window.attachedSheet == nil, !hasPresentedController(shell) else { return }
    switch destination {
    case .openMainWindow: break
    case .dashboard: shell.showDashboardPage()
    case .routes: shell.showRoutes()
    case .importRoutes: shell.showRouteImport()
    case .traffic: shell.showTrafficAnalysis()
    case .aiSessions: shell.showAISessions()
    case .logs: shell.showLogs()
    case .settings: shell.showSettings()
    case .diagnostics: shell.showConnectionDiagnostics()
    case .toggleProxy: shell.requestProxyFromMenu()
    }
  }
  func openAISessions(selecting key: AISessionKey? = nil) {
    guard let window else { return }
    window.deminiaturize(nil)
    showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
    guard window.attachedSheet == nil, !hasPresentedController(shell) else { return }
    shell.showAISessions(selecting: key)
  }
  private func hasPresentedController(_ controller: NSViewController) -> Bool {
    controller.presentedViewControllers?.isEmpty == false
      || controller.children.contains(where: hasPresentedController)
  }
  func showDashboard() {
    contentViewController = workbenchRoot
    workbenchWindow.fitToScreen()
  }
  func stopDemo() { store?.cancelPendingAction() }

  @objc private func previewScenario(_ sender: NSMenuItem) {
    store?.perform(.selectScenario(WorkbenchDemoStore.Scenario.allCases[sender.tag]))
  }
  private func installMenu() {
    let main = NSMenu()
    let appItem = NSMenuItem()
    main.addItem(appItem)
    let appMenu = NSMenu()
    appItem.title = "Pax Connect"
    appItem.submenu = appMenu
    let about = appMenu.addItem(
      withTitle: "关于 Pax Connect", action: #selector(showAbout), keyEquivalent: "")
    about.target = self
    if store == nil {
      let updateItem = appMenu.addItem(
        withTitle: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
      updateItem.target = self
    }
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: "退出 Pax Connect", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    let editItem = NSMenuItem()
    editItem.title = "编辑"
    main.addItem(editItem)
    let edit = NSMenu(title: "编辑")
    editItem.submenu = edit
    let undo = edit.addItem(withTitle: "撤销", action: #selector(undoEdit), keyEquivalent: "z")
    undo.target = self
    edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let viewItem = NSMenuItem()
    viewItem.title = "显示"
    main.addItem(viewItem)
    let menu = NSMenu(title: "显示")
    viewItem.submenu = menu
    let findItem = menu.addItem(withTitle: "搜索当前页面", action: #selector(find), keyEquivalent: "f")
    findItem.target = self
    if store != nil {
      let componentItem = menu.addItem(
        withTitle: "组件目录", action: #selector(showGallery), keyEquivalent: "2")
      componentItem.target = self
    }
    let minimum = menu.addItem(
      withTitle: "最小窗口 · 1000×680", action: #selector(minimumSize), keyEquivalent: "")
    minimum.target = self
    let design = menu.addItem(
      withTitle: "设计窗口 · 1280×860", action: #selector(designSize), keyEquivalent: "")
    design.target = self
    let helpItem = NSMenuItem(title: "帮助", action: nil, keyEquivalent: "")
    let help = NSMenu(title: "帮助")
    helpItem.submenu = help
    let start = help.addItem(
      withTitle: "开始使用", action: #selector(showGettingStarted), keyEquivalent: "")
    start.target = self
    main.addItem(helpItem)
    NSApp.helpMenu = help
    guard store != nil else {
      NSApp.mainMenu = main
      return
    }
    let previewItem = NSMenuItem(title: "预览", action: nil, keyEquivalent: "")
    main.addItem(previewItem)
    let previewMenu = NSMenu(title: "预览")
    previewItem.submenu = previewMenu
    for (index, value) in WorkbenchDemoStore.Scenario.allCases.enumerated() {
      let item = previewMenu.addItem(
        withTitle: "场景：" + value.rawValue, action: #selector(previewScenario(_:)), keyEquivalent: ""
      )
      item.tag = index
      item.target = self
    }
    previewMenu.addItem(.separator())
    for scene in WorkbenchShellViewController.routingPreviewScenes {
      let item = previewMenu.addItem(
        withTitle: "分流：" + scene, action: #selector(previewRouting(_:)), keyEquivalent: "")
      item.representedObject = scene
      item.target = self
    }
    for scene in WorkbenchShellViewController.logsPreviewScenes {
      let item = previewMenu.addItem(
        withTitle: "日志：" + scene, action: #selector(previewLogs(_:)), keyEquivalent: "")
      item.representedObject = scene
      item.target = self
    }
    NSApp.mainMenu = main
  }
  private func applyLanguage(_ context: PresentationContext) {
    guard let main = NSApp.mainMenu else { return }
    let keys: [Selector: String] = [
      #selector(showAbout): "app.about", #selector(checkForUpdates): "about.update.menu",
      #selector(NSApplication.terminate(_:)): "app.quit",
      #selector(undoEdit): "app.undo", #selector(NSText.cut(_:)): "app.cut",
      #selector(NSText.copy(_:)): "app.copy", #selector(NSText.paste(_:)): "app.paste",
      #selector(NSText.selectAll(_:)): "app.select_all", #selector(find): "app.search",
      #selector(showGallery): "app.components", #selector(minimumSize): "app.minimum_window",
      #selector(designSize): "app.design_window",
      #selector(showGettingStarted): "app.getting_started",
    ]
    for item in main.items {
      if item.submenu === NSApp.helpMenu { item.title = context.text("app.help") }
      if item.submenu?.items.contains(where: { $0.action == #selector(NSText.copy(_:)) }) == true {
        item.title = context.text("app.edit")
      }
      if item.submenu?.items.contains(where: { $0.action == #selector(find) }) == true {
        item.title = context.text("app.view")
      }
      item.submenu?.title = item.title
      for child in item.submenu?.items ?? [] {
        if let action = child.action, let key = keys[action] { child.title = context.text(key) }
      }
    }
  }
  @objc private func checkForUpdates() {
    showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
    shell.showAbout()
    liveAppUpdate?.checkNow()
  }
  @objc private func previewLogs(_ sender: NSMenuItem) {
    if let scene = sender.representedObject as? String { shell.previewLogs(scene) }
  }
  @objc private func previewRouting(_ sender: NSMenuItem) {
    if let scene = sender.representedObject as? String { shell.previewRouting(scene) }
  }
}
