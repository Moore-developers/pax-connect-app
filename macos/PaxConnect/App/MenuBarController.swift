import AppKit
import Features
import Foundation
import Observation
import PaxClient
import PaxCore
import UserNotifications

/// Single-process resident menu bar shell merged directly into `PaxConnect.app`.
///
/// Shares the sole `ConnectionStore` and `RoutesStore` with the on-demand main window,
/// eliminates cross-process menu-bar hops, and keeps idle CPU at 0.0% by only
/// polling `4KB live.shm` while proxy is ON, live speed is enabled, and the screen is awake.
@MainActor
final class MenuBarController: NSObject {
  private let store: ConnectionStore
  private let routesStore: RoutesStore
  private let speedPreferences: MenuBarSpeedPreferences
  private let languageContext: () -> PresentationContext
  private let onToggleProxy: () -> Void
  private let onOpenDestination: (WorkbenchWindowController.MenuDestination) -> Void
  private let onQuit: () -> Void

  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let renderer = MenuBarSpeedImageRenderer()
  var _updateOverlay: MenuBarUpdateOverlay?
  var updateObserverActive = false
  var boundUpdateStore: AppUpdateStore?
  var isStatusMenuOpen = false
  private var liveShmReader: PaxLiveShmReader?
  private var shmDisplayTimer: DispatchSourceTimer?
  private var consecutiveZeroTicks: Int = 0
  private var shmIdleParked = false
  private var appearanceObservation: NSKeyValueObservation?
  private var screenAsleep = false
  private var isTerminating = false
  private var renderedSpeedMode: Bool?
  private var uploadRate: UInt64 = 0
  private var downloadRate: UInt64 = 0
  private var stopped = false

  init(
    store: ConnectionStore,
    routesStore: RoutesStore,
    dataDirectory: String,
    speedPreferences: MenuBarSpeedPreferences = .shared,
    languageContext: @escaping () -> PresentationContext,
    onToggleProxy: @escaping () -> Void,
    onOpenDestination: @escaping (WorkbenchWindowController.MenuDestination) -> Void,
    onQuit: @escaping () -> Void
  ) {
    self.store = store
    self.routesStore = routesStore
    self.speedPreferences = speedPreferences
    self.languageContext = languageContext
    self.onToggleProxy = onToggleProxy
    self.onOpenDestination = onOpenDestination
    self.onQuit = onQuit
    self.liveShmReader = PaxLiveShmReader(dataDirectory: dataDirectory)
    super.init()
    configureStatusButton()
    installScreenSleepObservers()
    observeState()
  }

  private func ensureUpdateOverlay() -> MenuBarUpdateOverlay {
    if let existing = _updateOverlay { return existing }
    let created = MenuBarUpdateOverlay()
    _updateOverlay = created
    return created
  }

  func markTerminating() {
    isTerminating = true
    refreshStatusButton()
  }

  func stop() {
    stopped = true
    updateObserverActive = false
    boundUpdateStore = nil
    _updateOverlay?.closeAll()
    _updateOverlay = nil
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    appearanceObservation?.invalidate()
    appearanceObservation = nil
    stopShmDisplayTimer()
    liveShmReader?.close()
    liveShmReader = nil
    NSStatusBar.system.removeStatusItem(statusItem)
  }

  /// Binds `AppUpdateStore` so new versions trigger the non-activating menu-bar banner
  /// and 120fps confirmation/progress popover automatically.
  func bindUpdateStore(_ updateStore: AppUpdateStore) {
    guard !updateObserverActive else { return }
    updateObserverActive = true
    boundUpdateStore = updateStore
    observeUpdateStore(updateStore)
  }

  private func observeUpdateStore(_ updateStore: AppUpdateStore) {
    guard updateObserverActive, !stopped else { return }
    withObservationTracking {
      _ = updateStore.state
      _ = updateStore.dismissedPromptVersion
      _ = updateStore.snoozedPromptVersion
      _ = updateStore.dismissedReadyPromptVersion
      _ = languageContext()
    } onChange: { [weak self, weak updateStore] in
      Task { @MainActor [weak self, weak updateStore] in
        guard let self, let updateStore, self.updateObserverActive, !self.stopped else { return }
        self.observeUpdateStore(updateStore)
      }
    }
    let needsOverlay: Bool = {
      if _updateOverlay != nil { return true }
      switch updateStore.state {
      case .available, .downloading, .verifying, .readyToInstall:
        return true
      default:
        return false
      }
    }()
    if needsOverlay {
      ensureUpdateOverlay().sync(
        store: updateStore, statusButton: statusItem.button, context: languageContext())
    }
  }

  private func configureStatusButton() {
    statusItem.menu = nil
    guard let button = statusItem.button else { return }
    button.target = self
    button.action = #selector(openStatusMenu(_:))
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    button.imagePosition = .imageOnly
    button.setAccessibilityIdentifier("pax-status-item")
    appearanceObservation?.invalidate()
    appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) {
      [weak self] _, _ in
      Task { @MainActor [weak self] in
        self?.refreshStatusButton()
      }
    }
  }

  private func installScreenSleepObservers() {
    let nc = NSWorkspace.shared.notificationCenter
    nc.addObserver(
      self, selector: #selector(handleScreenSleep),
      name: NSWorkspace.screensDidSleepNotification, object: nil)
    nc.addObserver(
      self, selector: #selector(handleScreenWake),
      name: NSWorkspace.screensDidWakeNotification, object: nil)
  }

  @objc private func handleScreenSleep() {
    screenAsleep = true
    syncLiveShmDisplayLoop()
  }

  @objc private func handleScreenWake() {
    screenAsleep = false
    syncLiveShmDisplayLoop()
  }

  private func observeState() {
    guard !stopped else { return }
    withObservationTracking {
      _ = store.status
      _ = store.connection
      _ = store.proxyStarting
      _ = store.engineUpgrading
      _ = store.degradedReasons
      _ = store.currentPathCheck
      _ = speedPreferences.showLiveSpeed
      _ = languageContext()
      if !store.proxyEnabled {
        uploadRate = 0
        downloadRate = 0
      }
      refreshStatusButton()
      syncLiveShmDisplayLoop()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observeState()
      }
    }
  }

  private var hasProblem: Bool {
    let severeDegraded = store.degradedReasons.contains {
      !["protection_unverified", "tls_unverified"].contains($0.code)
    }
    return (store.status == .degraded && severeDegraded)
      || store.currentPathCheck.state == "failed"
  }

  private func statusSummary(strings: MenuBarStrings) -> String {
    if isTerminating { return strings.quitting }
    if store.engineUpgrading { return strings.enablingService }
    if hasProblem { return strings.connectionIssue }
    if store.proxyEnabled {
      if store.connection == .connected {
        let path = store.currentPathCheck
        if path.cause == "device_sleeping" { return strings.deviceSleeping }
        switch path.state {
        case "waiting_network":
          switch path.cause {
          case "captive_portal": return strings.captivePortal
          case "wifi_disconnected": return strings.wifiDisconnected
          default: return strings.networkDisconnected
          }
        case "checking":
          return path.cause == "network_recovering"
            ? strings.recoveringNetwork : strings.connecting
        case "passed":
          return strings.currentPathAvailable
        case "failed":
          return strings.currentPathFailed
        case "stale":
          return path.cause == "routing_changed"
            ? strings.currentPathAvailable : strings.recoveringNetwork
        default:
          return store.proxyStarting ? strings.connecting : strings.currentPathAvailable
        }
      }
      return strings.connecting
    }
    return strings.direct
  }

  private func refreshStatusButton() {
    guard let button = statusItem.button else { return }
    let active = store.proxyEnabled
    let showSpeed = speedPreferences.showLiveSpeed && active
    if renderedSpeedMode != showSpeed {
      renderedSpeedMode = showSpeed
      if !button.title.isEmpty { button.title = "" }
      if button.attributedTitle.length > 0 {
        button.attributedTitle = NSAttributedString(string: "")
      }
      statusItem.length =
        showSpeed ? MenuBarSpeedImageRenderer.speedStatusLength : NSStatusItem.squareLength
      button.imagePosition = .imageOnly
    }

    let bestAppearance = button.effectiveAppearance.bestMatch(
      from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
    let isDarkMenuBar = (bestAppearance == .darkAqua || bestAppearance == .vibrantDark)

    let snap = MenuBarSpeedImageRenderer.Snapshot(
      connected: active,
      problem: hasProblem,
      uploadBytesPerSec: uploadRate,
      downloadBytesPerSec: downloadRate,
      showSpeed: showSpeed,
      isDarkMenuBar: isDarkMenuBar
    )
    if let img = renderer.renderIfChanged(snap) {
      button.image = img
    }

    let strings = MenuBarStrings(context: languageContext())
    let baseTitle = "Pax Connect · " + statusSummary(strings: strings)
    let detail =
      showSpeed
      ? baseTitle + " · " + MenuBarSpeedFormatter.uploadLine(uploadRate) + " "
        + MenuBarSpeedFormatter.downloadLine(downloadRate)
      : baseTitle
    if button.toolTip != detail {
      button.toolTip = detail
      button.setAccessibilityLabel(detail)
    }
  }

  /// Re-maps `live.shm` after an engine restart and wakes the speed display if active.
  func reattachLiveShm() {
    liveShmReader?.reattach()
    wakeLiveSpeedFromEngine()
  }

  /// Called on the engine's 0-byte `DaemonMsgLiveTrafficWake` edge push when traffic resumes
  /// after an idle-parked 0 B/s period.
  func wakeLiveSpeedFromEngine() {
    guard !stopped, store.proxyEnabled, speedPreferences.showLiveSpeed, !screenAsleep else { return }
    consecutiveZeroTicks = 0
    shmIdleParked = false
    syncLiveShmDisplayLoop()
  }

  private func stopShmDisplayTimer() {
    shmDisplayTimer?.cancel()
    shmDisplayTimer = nil
  }

  private func syncLiveShmDisplayLoop() {
    let needLoop =
      !stopped && store.proxyEnabled && speedPreferences.showLiveSpeed && !screenAsleep
    if !needLoop {
      stopShmDisplayTimer()
      consecutiveZeroTicks = 0
      shmIdleParked = false
      return
    }
    if let snap = liveShmReader?.read() {
      if snap.uploadBps != uploadRate || snap.downloadBps != downloadRate {
        uploadRate = snap.uploadBps
        downloadRate = snap.downloadBps
        refreshStatusButton()
      }
      if snap.uploadBps > 0 || snap.downloadBps > 0 {
        consecutiveZeroTicks = 0
        shmIdleParked = false
      }
    }
    guard !shmIdleParked, shmDisplayTimer == nil else { return }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(200))
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        guard !self.stopped, self.store.proxyEnabled,
          self.speedPreferences.showLiveSpeed, !self.screenAsleep
        else {
          self.stopShmDisplayTimer()
          return
        }
        if let snap = self.liveShmReader?.read() {
          if snap.uploadBps != self.uploadRate || snap.downloadBps != self.downloadRate {
            self.uploadRate = snap.uploadBps
            self.downloadRate = snap.downloadBps
            self.refreshStatusButton()
          }
          if snap.uploadBps == 0 && snap.downloadBps == 0 {
            self.consecutiveZeroTicks += 1
            if self.consecutiveZeroTicks >= 2 {
              self.shmIdleParked = true
              self.stopShmDisplayTimer()
            }
          } else {
            self.consecutiveZeroTicks = 0
          }
        }
      }
    }
    shmDisplayTimer = timer
    timer.resume()
  }

  @objc private func openStatusMenu(_ sender: NSStatusBarButton) {
    if let overlay = _updateOverlay {
      if overlay.isPopoverShown {
        overlay.closeAll()
      } else {
        overlay.dismissBannerIfNeeded()
      }
    }
    shmIdleParked = false
    consecutiveZeroTicks = 0
    refreshStatusButton()
    syncLiveShmDisplayLoop()
    let menu = buildMenu()
    menu.appearance = NSAppearance(named: .aqua)
    isStatusMenuOpen = true
    defer { isStatusMenuOpen = false }
    menu.popUp(
      positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
  }

  private func buildMenu() -> NSMenu {
    let strings = MenuBarStrings(context: languageContext())
    let menu = NSMenu(title: "Pax Connect")
    menu.appearance = NSAppearance(named: .aqua)
    menu.autoenablesItems = false

    let active = store.proxyEnabled
    let busy = store.requesting || store.engineUpgrading

    let statusMenuItem = NSMenuItem(
      title: "Pax Connect · " + statusSummary(strings: strings),
      action: nil, keyEquivalent: "")
    statusMenuItem.isEnabled = false
    statusMenuItem.image = MenuBarSpeedImageRenderer.cloudIcon(
      isActive: active, needsAttention: hasProblem)
    menu.addItem(statusMenuItem)

    let toggleItem = NSMenuItem(
      title: active ? strings.disableProxy : strings.enableProxy,
      action: #selector(toggleProxy), keyEquivalent: "")
    toggleItem.target = self
    toggleItem.image = symbolIcon(active ? "pause.circle" : "play.circle")
    toggleItem.isEnabled =
      !isTerminating && !busy
      && (active || routesStore.routes.contains(where: { !$0.hidden }))
    menu.addItem(toggleItem)

    if let error = store.operationError, !active {
      let fbItem = NSMenuItem(
        title: ProductErrorPresentation.message(error, context: languageContext()),
        action: nil, keyEquivalent: "")
      fbItem.isEnabled = false
      menu.addItem(fbItem)
    }

    if hasProblem {
      let problemItem = NSMenuItem(
        title: strings.viewConnectionIssues,
        action: #selector(showProblems), keyEquivalent: "")
      problemItem.target = self
      problemItem.image = symbolIcon("exclamationmark.triangle")
      problemItem.isEnabled = !isTerminating
      menu.addItem(problemItem)
    }

    menu.addItem(.separator())

    let (selectedRow, recRows) = MenuBarRouteRows.build(
      routes: routesStore.routes,
      selectedRouteID: routesStore.selectedRoute?.id,
      canSelect: !isTerminating && !busy && store.canSelectRoute,
      strings: strings
    )
    if let selectedRow {
      menu.addItem(makeRouteMenuItem(selectedRow, strings: strings))
    }
    for row in recRows {
      menu.addItem(makeRouteMenuItem(row, strings: strings))
    }
    if selectedRow == nil && recRows.isEmpty {
      let emptyItem = NSMenuItem(title: strings.noAvailableRoutes, action: nil, keyEquivalent: "")
      emptyItem.isEnabled = false
      menu.addItem(emptyItem)
    }

    menu.addItem(.separator())

    if let updateItem = makeUpdateMenuItem() {
      menu.addItem(updateItem)
    }

    let openItem = NSMenuItem(
      title: strings.openPaxConnect, action: #selector(openMainWindow), keyEquivalent: "")
    openItem.target = self
    openItem.image = symbolIcon("macwindow")
    openItem.isEnabled = !isTerminating
    menu.addItem(openItem)

    let quitItem = NSMenuItem(
      title: active ? strings.disableProxyAndQuit : strings.quitPaxConnect,
      action: #selector(quitAll), keyEquivalent: "")
    quitItem.target = self
    quitItem.image = symbolIcon("power")
    quitItem.isEnabled = !isTerminating
    menu.addItem(quitItem)

    if #available(macOS 27.0, *) {
      for item in menu.items { item.preferredImageVisibility = .visible }
    }
    return menu
  }

  private func makeRouteMenuItem(
    _ row: MenuBarRouteRows.Row, strings: MenuBarStrings
  ) -> NSMenuItem {
    let item = NSMenuItem(title: "", action: #selector(selectRouteItem(_:)), keyEquivalent: "")
    item.target = self
    item.image = symbolIcon("network")
    item.attributedTitle = MenuBarRouteRows.makeAttributedTitle(
      name: row.route.name, latency: row.latency)
    item.state = row.checked ? .on : .off
    item.isEnabled = row.enabled && !isTerminating
    item.toolTip = row.route.name + "；" + row.detail
    item.setAccessibilityLabel(
      row.route.name
        + (row.checked ? strings.currentRouteA11ySeparator : "，")
        + row.latency)
    item.representedObject = row.route
    item.identifier = NSUserInterfaceItemIdentifier("menu-route-" + row.id)
    return item
  }

  private func symbolIcon(_ name: String) -> NSImage? {
    let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    img?.isTemplate = true
    return img
  }

  @objc private func toggleProxy() {
    guard !isTerminating else { return }
    onToggleProxy()
  }

  @objc private func selectRouteItem(_ sender: NSMenuItem) {
    guard !isTerminating, let route = sender.representedObject as? NodeProfile else { return }
    Task { await store.selectRoute(route.id) }
  }

  @objc private func openMainWindow() {
    guard !isTerminating else { return }
    onOpenDestination(.openMainWindow)
  }

  private func makeUpdateMenuItem() -> NSMenuItem? {
    guard let updateStore = boundUpdateStore else { return nil }
    let ctx = languageContext()
    let title: String
    let symbol: String
    switch updateStore.state {
    case .available(let feed):
      title = ctx.text("about.update.menu_available", ["version": feed.version])
      symbol = "arrow.down.circle.fill"
    case .failed(_, let feed?):
      title = ctx.text("about.update.menu_available", ["version": feed.version])
      symbol = "arrow.down.circle"
    case .downloading(let feed, let progress, _):
      let pct = Int((progress * 100).rounded())
      title = ctx.text(
        "about.update.menu_downloading", ["version": feed.version, "percent": "\(pct)"])
      symbol = "arrow.down.circle"
    case .verifying(let feed):
      title = ctx.text("about.update.menu_verifying", ["version": feed.version])
      symbol = "checkmark.shield"
    case .readyToInstall(let feed, _, _):
      title = ctx.text("about.update.menu_ready", ["version": feed.version])
      symbol = "arrow.triangle.2.circlepath.circle.fill"
    default:
      return nil
    }
    let item = NSMenuItem(title: title, action: #selector(openUpdatePopover), keyEquivalent: "")
    item.target = self
    item.image = symbolIcon(symbol)
    item.isEnabled = !isTerminating
    item.identifier = NSUserInterfaceItemIdentifier("menu-update-entry")
    return item
  }

  @objc private func openUpdatePopover() {
    guard !isTerminating, let updateStore = boundUpdateStore, let button = statusItem.button else {
      return
    }
    ensureUpdateOverlay().openConfirmationPopover(
      store: updateStore, statusButton: button, context: languageContext())
  }

  @objc private func showProblems() {
    guard !isTerminating else { return }
    onOpenDestination(.diagnostics)
  }

  @objc private func quitAll() {
    guard !isTerminating else { return }
    onQuit()
  }

  // MARK: - Engine UserAlert (402) Native Notification Relay

  private struct EngineUserAlertPayload: Decodable {
    let id: String
    let title: String
    let body: String
  }

  static func relayEngineUserAlert(_ payload: Data) {
    guard let alert = try? JSONDecoder().decode(EngineUserAlertPayload.self, from: payload),
      !alert.title.isEmpty,
      !alert.id.hasPrefix("pax.traffic.")
    else { return }
    let content = UNMutableNotificationContent()
    content.title = alert.title
    content.body = alert.body
    content.sound = .default
    let reqID = alert.id.isEmpty ? "pax-alert-\(UUID().uuidString)" : "pax-alert-\(alert.id)"
    let req = UNNotificationRequest(identifier: reqID, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(req) { _ in }
  }
}
