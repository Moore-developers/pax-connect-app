import AppKit
import Features
import OSLog
import PaxCore

private let startupLog = Logger(subsystem: "dev.moore.PaxConnect", category: "startup")

/// App 生命周期与依赖装配（architecture.md §10：App target 只做组装）。
///
/// 二进程单引擎架构：单 UI 进程（常驻菜单栏 + 按需创建/关窗销毁的主窗）直连单一 root `pax-engine`。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  lazy var commandConnection = DaemonConnection(
    socketPath: resolvedEngineSocketPath,
    expectedOwnerPID: nil,
    expectedFingerprint: nil,
    onStoreCommitted: { mask, _ in
      Task { @MainActor in
        PaxStorageWatcher.shared.notifyStoreCommitted(mask: mask)
      }
    },
    onUserAlert: { payload in
      Task { @MainActor in
        MenuBarController.relayEngineUserAlert(payload)
      }
    },
    onLiveTrafficWake: { [weak self] in
      Task { @MainActor [weak self] in
        self?.menuBarController?.wakeLiveSpeedFromEngine()
      }
    })
  lazy var aiProfilesStore = AIProfilesStore(helper: .shared)
  lazy var aiUsageStore = AIUsageDataStore(direct: .shared, helper: .shared)
  lazy var trafficAlertsStore = makeTrafficAlertsStore()
  lazy var trafficNotifications = TrafficAlertNotification(
    context: { [weak self] in self?.languageContext ?? .chinese },
    openRoutes: { [weak self] in self?.openMainWindow(destination: .routes) })
  lazy var updateDriver = AppUpdateDriver(
    connection: store,
    language: { [weak self] in self?.languageContext ?? .chinese },
    prepareForExit: { [weak self] keepBackgroundEngine in
      await self?.prepareForUpdateExit(keepBackgroundEngine: keepBackgroundEngine)
    }
  )
  lazy var appUpdateStore = updateDriver.makeStore()
  lazy var routesStore: RoutesStore = makeRoutesStore()
  private let diagnosticBrowser = DiagnosticBrowserOpener()
  private func makeRoutesStore() -> RoutesStore {
    let c = commandConnection
    let store = RoutesStore(
      preview: { try await c.previewRoutes($0, subscription: $1, sourceName: $2) },
      cancel: { try await c.cancelPreview($0) },
      cancelOperation: { try await c.cancelOperation($0) },
      editor: { try await c.routeEditor($0) },
      command: { intent in
        switch intent {
        case .select(let route): try await c.selectRoute(route)
        case .delete(let route): try await c.deleteRoute(route)
        case .deleteBatch(let ids, let r): try await c.deleteRoutes(ids, catalogRevision: r)
        case .save(let edit): try await c.saveRoute(edit)
        case .saveChain(let edit): try await c.saveChainRoute(edit)
        case .saveGroups(let edit): try await c.saveRouteGroups(edit)
        case .confirmTLSBatch(let routes): try await c.confirmTLSBatch(routes)
        case .automaticImport(let preview, let items):
          try await c.confirmPreview(preview, items: items, automatic: true)
        case .confirm(let preview, let items):
          try await c.confirmPreview(preview, items: items)
        case .restore(let route): try await c.restoreRoute(route)
        case .refresh(let source): try await c.refreshSubscription(source)
        case .refreshSaved(let source):
          try await c.refreshSubscription(source, useLastChannel: true)
        case .replaceSource(let source, let address, let agent):
          try await c.refreshSubscription(
            source, replacementURL: address, userAgent: agent, useLastChannel: true)
        case .refreshVia(let source, let route):
          try await c.refreshSubscription(source, via: route)
        case .deleteSubscription(let source, let revision):
          try await c.deleteSubscription(source, catalogRevision: revision)
        case .renameSubscription(let source, let name, let revision):
          try await c.renameSubscription(source, name: name, catalogRevision: revision)
        case .test(let route): try await c.testRoute(route)
        case .diagnose(let route): try await c.testRoute(route, diagnostic: true)
        case .queryExit(let route): try await c.testRoute(route, exit: true)
        case .queryExitBatch(let routes):
          try await c.testRoutes(routes, download: false, exit: true)
        case .download(let route): try await c.testRoute(route, download: true)
        case .testBatch(let routes, let download):
          try await c.testRoutes(routes, download: download)
        case .refreshRoutes(let routes):
          try await c.testRoutes(routes, download: false, forceRefresh: true)
        }
      }, history: { try await c.routeHistory($0, cursor: $1) },
      periodUsage: { try await c.routeUsage($0, window: $1) },
      directTrafficReader: .shared,
      usage: { try await c.routeUsage($0, cursor: $1, from: $2) },
      measurement: { try await c.measurement($0) })
    store.seedFromLocalDisk()
    return store
  }
  lazy var telemetry: TelemetryStore = makeTelemetry()
  private func makeTelemetry() -> TelemetryStore {
    let c = commandConnection
    return TelemetryStore(
      geoRules: { try await c.geoRules(search: $0, offset: $1) },
      routingLibrary: { try await c.routingLibrary() },
      routingProcesses: { try await c.routingProcesses() },
      mutateRoutingLibrary: { try await c.mutateRoutingLibrary($0) },
      routingRules: { try await c.routingRules() },
      icon: { try await c.objectIcon(host: $0, fetch: $1, generation: $2) },
      batchIcons: { try await c.batchObjectIcons(hosts: $0, fetch: $1, generation: $2) },
      recordDetail: { try await c.logRecordDetail($0) }, updates: { try await c.logUpdates($0) },
      logs: { try await c.queryLogs($0) }, objects: { try await c.queryLogObjects($0) },
      detail: { try await c.logDetail($0) }, traffic: { try await c.queryTraffic($0) },
      trafficDetail: { try await c.trafficDetail($0) },
      clear: { try await c.clearLogs($0, at: $1) },
      retention: { try await c.saveLogRetention($0, revision: $1, id: $2, at: $3) },
      engineMetrics: { try await c.queryEngineMetrics() })
  }
  /// 各页刷新策略的唯一入口：由 Watch 更新驱动，页面通过 `bind` / `pageDidAppear` 接入。
  lazy var refresh = PaxRefresh(connection: commandConnection, telemetry: telemetry)
  lazy var store: ConnectionStore = makeStore()
  private func makeStore() -> ConnectionStore {
    let connection = commandConnection
    let diagnosticBrowser = diagnosticBrowser
    let history =
      debugSocket == nil
      ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.map {
        NetworkDiagnosticHistory(
          url: $0.appendingPathComponent("Pax Connect/diagnostics/latest-network.json"))
      } : nil
    return ConnectionStore(
      logCapacity: 20, daemonVersion: nil,
      proxyCommand: { enabled in try await connection.setProxyEnabled(enabled) },
      tlsCommand: { request in try await connection.updateRouteTLS(request) },
      routesStore: routesStore,
      trafficPathStore: TrafficPathStore(
        network: NetworkDiagnosticStore(
          currentEnvironment: EnvironmentDiagnosticStore(
            history: history,
            request: { try await connection.inspectEnvironment(action: $0, sessionID: $1) },
            openBrowser: { await diagnosticBrowser.open($0) },
            scanClaudeKeychain: { ClaudeKeychainScanner.scan() },
            browserPresentation: { [weak self] in
              self?.language?.context.browserPresentation()
            },
            requestWithPresentation: {
              try await connection.inspectEnvironment(action: $0, sessionID: $1, presentation: $2)
            }),
          history: history,
          readProgress: { try await connection.networkDiagnosticProgress(operationID: $0) },
          run: { try await connection.diagnoseNetwork(mode: $0, operationID: $1) }),
        load: { try await connection.trafficPathDiagnostics() },
        recheck: { try await connection.trafficPathDiagnostics(recheck: true) }),
      reconnectCommand: { try await connection.reconnectProxy() },
      currentPathCommand: { try await connection.recheckCurrentPath($0) })
  }
  lazy var powerForwarder = makePowerForwarder()
  private func makePowerForwarder() -> PowerEventForwarder {
    PowerEventForwarder(
      status: { [weak self] failed in self?.store.setPowerForwardingFailed(failed) },
      send: { [weak self] sleeping, sequence in
        guard let self else { return }
        try await self.commandConnection.notifyPowerEvent(sleeping: sleeping, sequence: sequence)
      })
  }
  @objc private func willSleep(_ notification: Notification) {
    powerForwarder.notify(sleeping: true)
  }
  @objc private func didWake(_ notification: Notification) {
    powerForwarder.notify(sleeping: false)
  }
  var resolvedEngineSocketPath: String {
    if let debugSocket { return debugSocket }
    let customDataDir = ProcessInfo.processInfo.environment["PAX_DATA_DIR"] ?? ""
    if !customDataDir.isEmpty {
      let rootSock = EngineDaemonInstaller.isolatedRootSocketPath(dataDir: customDataDir)
      if EngineDaemonInstaller.isSocketAvailable(at: rootSock) { return rootSock }
      return unprivilegedEngineSocketPath
    }
    if EngineDaemonInstaller.isSocketAvailable() {
      return EngineDaemonInstaller.engineSocketPath
    }
    return unprivilegedEngineSocketPath
  }
  var unprivilegedEngineSocketPath: String {
    EngineDaemonInstaller.unprivilegedSocketPath(dataDir: resolvedDataDirectory)
  }
  var unprivilegedEngineProcess: Process?
  lazy var coreAuthorization = makeCoreAuthorization()
  var authorizationController: AppSessionAuthorizationController?
  var authorizationTask: Task<Void, Never>?
  var paxdSocket = ""
  var startupTask: Task<Void, Never>?
  var terminationTask: Task<Void, Never>?
  var readyForImmediateTermination = false
  var debugSocket: String? {
    let socket = ProcessInfo.processInfo.environment["PAX_SOCKET"] ?? ""
    return socket.isEmpty ? nil : socket
  }
  let launchArgs = QuietHandoffLaunchArgs.parse()
  var menuBarController: MenuBarController?
  var windowDrainTask: Task<Void, Never>?
  var quietHandoffTask: Task<Void, Never>?
  var quietHandoffInFlight = false
  var hasMaterializedMainWindow = false
  var languageContext: PresentationContext { language?.context ?? .chinese }
  var language: InterfaceLanguageStore?
  var windowController: WorkbenchWindowController?
  var workbenchWindow: WorkbenchWindowController?
  /// Demo and external sockets are explicit development entry points.
  var usesWorkbench: Bool { ProcessInfo.processInfo.environment["PAX_MODE"] == "demo" }
  let launchStarted = ContinuousClock.now
  var initialWindowRevealed = false
  var revealWindowTask: Task<Void, Never>?
  var connectionGeneration: UInt64 = 0
  var connectionTask: Task<Void, Never>?
  var stableBackendTask: Task<Void, Never>?
  var automaticBackendRecoveryAvailable = true
  var hasEverConnectedBackend = false
  var currentAttemptReachedReady = false
  var consecutiveRootConnectFailures = 0
  var rootDaemonRepairRequired = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    if maybeRunSelfUpdateE2EHook() { return }
    do {
      #if DEBUG
        let demoLang = ProcessInfo.processInfo.environment["PAX_DEMO_LANG"]
        let initialLanguage: InterfaceLanguage =
          demoLang == "en" ? .english
          : demoLang == "zh" ? .chinese
          : InterfaceLanguageStore.resolvedInitialLanguage()
        let catalog = try LanguageCatalog.bundledFast(initialLanguage: initialLanguage)
        let directory = try FileManager.default.url(
          for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        .appendingPathComponent("Pax Connect/LanguagePacks", isDirectory: true)
        let repository = LanguagePackRepository(directory: directory, catalog: catalog)
        let defaults: UserDefaults =
          demoLang != nil
          ? (UserDefaults(suiteName: "dev.moore.PaxConnect.demo.lang.\(UUID().uuidString)") ?? .standard)
          : .standard
        let language = InterfaceLanguageStore(
          catalog: catalog, repository: repository, defaults: defaults)
        if let demoLang {
          language.choose(demoLang == "en" ? .english : .chinese)
        }
      #else
        let initialLanguage = InterfaceLanguageStore.resolvedInitialLanguage()
        let catalog = try LanguageCatalog.bundledFast(initialLanguage: initialLanguage)
        let directory = try FileManager.default.url(
          for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        .appendingPathComponent("Pax Connect/LanguagePacks", isDirectory: true)
        let repository = LanguagePackRepository(directory: directory, catalog: catalog)
        let language = InterfaceLanguageStore(catalog: catalog, repository: repository)
      #endif
      self.language = language
      Task { await language.loadInstalled() }
      finishLaunching()
    } catch {
      let alert = NSAlert()
      alert.messageText = "语言资源无法读取 / Language resources unavailable"
      alert.informativeText = error.localizedDescription
      alert.runModal()
      NSApp.terminate(nil)
    }
  }
  private func finishLaunching() {
    if usesWorkbench {
      let window = WorkbenchWindowController(language: language)
      workbenchWindow = window
      window.showWindow(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }
    let notifications = NSWorkspace.shared.notificationCenter
    notifications.addObserver(
      self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil
    )
    notifications.addObserver(
      self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
    store.requestBackendRecovery = { [weak self] in self?.recoverBackend() }
    if debugSocket == nil {
      store.requestAuthorization = { [weak self] in self?.authorizeCore() }
      if !launchArgs.menuBarOnly {
        Task.detached(priority: .background) {
          try? await Task.sleep(for: .seconds(2))
          await MCPInstaller.refresh()
        }
      }
    }
    menuBarController = MenuBarController(
      store: store,
      routesStore: routesStore,
      dataDirectory: resolvedDataDirectory,
      languageContext: { [weak self] in self?.languageContext ?? .chinese },
      onToggleProxy: { [weak self] in self?.toggleProxyFromMenu() },
      onOpenDestination: { [weak self] dest in self?.openMainWindow(destination: dest) },
      onQuit: { NSApp.terminate(nil) })
    if debugSocket == nil {
      menuBarController?.bindUpdateStore(appUpdateStore)
    }

    // Ensure UNUserNotificationCenter delegate is registered before backend events arrive.
    _ = trafficNotifications
    // Kick off single-engine connection concurrently with AppKit window layout & paint
    // (deferred until GO during unprivileged quiet handoff so engine-unpriv.sock never collides).
    if !launchArgs.deferUnprivileged {
      recoverBackend()
    }

    if launchArgs.menuBarOnly {
      // Quiet menubar-only resident mode: never materialize the main window or UI/GPU frameworks
      // until the user explicitly opens Pax Connect.
      initialWindowRevealed = true
      completeIncomingQuietHandoffIfNeeded()
      return
    }

    prepareLiveWindow()
    if windowController?.hasWarmDashboardData == true {
      revealInitialWindowIfNeeded(reason: "warm_snapshot")
    } else {
      // Zero-Flash Gate (M4): hold window until first-frame data lands, capped at 250ms.
      revealWindowTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        self?.revealInitialWindowIfNeeded(reason: "deadline_250ms")
      }
    }
  }

  func prepareLiveWindow() {
    guard windowController == nil else { return }
    cancelQuietHandoff()
    hasMaterializedMainWindow = true
    windowDrainTask?.cancel()
    windowDrainTask = nil
    let mcpAccess = debugSocket == nil ? MCPInstaller.accessActions() : nil
    let engineService: EngineServiceActions? =
      debugSocket == nil
      ? EngineDaemonInstaller.settingsActions(
        commandConnection: commandConnection,
        onAfterChange: { [weak self] in self?.recoverBackend() })
      : nil
    let window = WorkbenchWindowController(
      routes: routesStore, connection: store, telemetry: telemetry,
      aiProfiles: aiProfilesStore,
      aiUsage: aiUsageStore, dashboardSources: DashboardSources(connection: commandConnection),
      refresh: refresh, mcpAccess: mcpAccess, engineService: engineService, language: language,
      trafficAlerts: trafficAlertsStore,
      appUpdate: debugSocket == nil ? appUpdateStore : nil)
    windowController = window
    window.onWindowClosed = { [weak self] in self?.handleMainWindowClosed() }
  }

  func revealInitialWindowIfNeeded(reason: String) {
    guard !initialWindowRevealed else { return }
    prepareLiveWindow()
    initialWindowRevealed = true
    revealWindowTask?.cancel()
    revealWindowTask = nil
    windowController?.showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
    let elapsed = launchStarted.duration(to: .now)
    let ms =
      elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
    startupLog.notice(
      "startup_window_revealed reason=\(reason, privacy: .public) elapsed_ms=\(ms, privacy: .public)"
    )
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    language?.updateSystemLanguage()
    Task { [weak self] in
      guard let self else { return }
      if let allowed = await self.trafficNotifications.permission() {
        self.trafficAlertsStore.setNotificationPermission(allowed)
      }
    }
    if windowController != nil && !usesWorkbench { telemetry.setAppActive(true) }
  }
  func applicationDidResignActive(_ notification: Notification) {
    if windowController != nil && !usesWorkbench { telemetry.setAppActive(false) }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if usesWorkbench {
      if !flag { workbenchWindow?.showWindow(nil) }
      return true
    }
    if !flag { openMainWindow(destination: .openMainWindow) }
    return true
  }

  /// 关掉主窗口不退出 App：单 UI 进程保留常驻菜单栏与后台连接，主窗对象树已彻底销毁。
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func applicationWillTerminate(_ notification: Notification) {
    cancelQuietHandoff()
    windowDrainTask?.cancel()
    revealWindowTask?.cancel()
    windowController?.flushWarmCache()
    diagnosticBrowser.stopPreservingFocus()
    workbenchWindow?.stopDemo()
    stableBackendTask?.cancel()
    startupTask?.cancel()
    connectionGeneration &+= 1
    connectionTask?.cancel()
    menuBarController?.stop()
    stopUnprivilegedEngineAsync()
  }
}
