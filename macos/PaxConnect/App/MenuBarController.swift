import AppKit
import Features
import Observation
import PaxCore
import PaxUI

/// Owns the single unified system status item for Pax Connect:
/// - Cloud icon reflects network proxy status (OFF / ON / problem).
/// - Optional two-line live upload/download speed when proxy is ON.
/// - Left and right click open the same native menu.
@MainActor
final class MenuBarController: NSObject {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let loadingMenu: NSMenu
  private let updateOverlay = MenuBarUpdateOverlay()
  private let failoverOverlay = MenuBarFailoverOverlay()
  private var updateObserverActive = false
  private var failoverObserverActive = false
  private var speedObserverActive = false
  #if DEBUG
    private var debugFailoverObserver: NSObjectProtocol?
  #endif
  private var updateContextProvider: (@MainActor () -> PresentationContext)?
  private(set) var content: MenuBarMenuController?

  private var baseImage: NSImage = MenuBarMenuController.loadingImage
  private var baseTitle: String = ""
  private var speedDisplay: (upload: UInt64, download: UInt64)?
  private var renderedSpeedMode: Bool?
  private var renderedButtonImage: NSImage?
  private var renderedToolTip: String = ""
  private var renderedUploadLine: String = ""
  private var renderedDownloadLine: String = ""
  private var renderedUploadActive: Bool?
  private var renderedDownloadActive: Bool?

  init(context: PresentationContext = .chinese) {
    NSApp.appearance = NSAppearance(named: .aqua)
    let loading = NSMenu(title: "Pax Connect")
    loading.appearance = NSAppearance(named: .aqua)
    loading.addItem(withTitle: context.text("app.backend_starting"), action: nil, keyEquivalent: "")
      .isEnabled = false
    let quit = loading.addItem(
      withTitle: context.text("app.quit"), action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "")
    quit.target = NSApp
    loadingMenu = loading
    super.init()
    item.menu = nil
    if let button = item.button {
      button.target = self
      button.action = #selector(openStatusMenu(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.setAccessibilityIdentifier("pax-status-item")
      button.imagePosition = .imageOnly
    }
    update(MenuBarMenuController.loadingImage, context.text("app.menubar_starting"))
  }

  func stop() {
    updateObserverActive = false
    failoverObserverActive = false
    speedObserverActive = false
    #if DEBUG
      if let token = debugFailoverObserver {
        DistributedNotificationCenter.default().removeObserver(token)
        debugFailoverObserver = nil
      }
    #endif
    updateOverlay.closeAll()
    failoverOverlay.close()
  }

  func attach(_ content: MenuBarMenuController) {
    self.content = content
    content.menu.appearance = NSAppearance(named: .aqua)
    content.onStatusChange = { [weak self] image, title in self?.update(image, title) }
  }

  func bindFailoverConnection(
    _ connection: ConnectionStore, context: @escaping @MainActor () -> PresentationContext
  ) {
    guard !failoverObserverActive else { return }
    failoverObserverActive = true
    #if DEBUG
      debugFailoverObserver = DistributedNotificationCenter.default().addObserver(
        forName: Notification.Name("dev.moore.PaxConnect.debug.previewFailover"),
        object: nil, queue: .main
      ) { [weak self, weak connection] _ in
        Task { @MainActor [weak self, weak connection] in
          guard let self, let connection else { return }
          let visible = (connection.routesStore?.routes ?? []).filter { !$0.hidden }
          let from = connection.currentRoute ?? visible.first
          let to = visible.first(where: { $0.id != from?.id }) ?? from
          let fromID = from?.id ?? "demo-from"
          let fromName = from?.name ?? "洛杉矶-CF"
          let toID = to?.id ?? "demo-to"
          let toName = to?.name ?? "美国 AT&T · 主线"
          let ms = to?.testSummary.map { $0.stableMS > 0 ? $0.stableMS : $0.durationMS } ?? 156
          connection.injectDebugFailoverNotice(
            AutoFailoverNotice(
              id: "debug-failover-\(UUID().uuidString)",
              fromRouteID: fromID, fromRouteName: fromName,
              toRouteID: toID, toRouteName: toName,
              cause: "timeout", latencyMS: ms > 0 ? ms : 156,
              exhausted: false, at: Date()))
          self.failoverOverlay.sync(
            connection: connection, statusButton: self.item.button, context: context())
        }
      }
    #endif
    observeFailover(connection, context: context)
  }

  private func observeFailover(
    _ connection: ConnectionStore, context: @escaping @MainActor () -> PresentationContext
  ) {
    guard failoverObserverActive else { return }
    withObservationTracking {
      _ = connection.latestFailoverNotice
    } onChange: { [weak self, weak connection] in
      Task { @MainActor [weak self, weak connection] in
        guard let self, let connection, self.failoverObserverActive else { return }
        self.failoverOverlay.sync(
          connection: connection, statusButton: self.item.button, context: context())
        self.observeFailover(connection, context: context)
      }
    }
    failoverOverlay.sync(
      connection: connection, statusButton: item.button, context: context())
  }

  func bindUpdateStore(
    _ store: AppUpdateStore, context: @escaping @MainActor () -> PresentationContext
  ) {
    guard !updateObserverActive else { return }
    updateObserverActive = true
    updateContextProvider = context
    observeUpdateStore(store)
  }

  private func observeUpdateStore(_ store: AppUpdateStore) {
    guard updateObserverActive else { return }
    withObservationTracking {
      _ = store.state
      _ = store.dismissedPromptVersion
    } onChange: { [weak self, weak store] in
      Task { @MainActor [weak self, weak store] in
        guard let self, let store, self.updateObserverActive else { return }
        self.observeUpdateStore(store)
      }
    }
    let ctx = updateContextProvider?() ?? .chinese
    updateOverlay.sync(store: store, statusButton: item.button, context: ctx)
  }

  @objc private func openStatusMenu(_ sender: NSStatusBarButton) {
    let activeMenu = content?.menu ?? loadingMenu
    activeMenu.appearance = NSAppearance(named: .aqua)
    activeMenu.popUp(
      positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
  }

  func showMenuPreview(in view: NSView) {
    content?.menu.popUp(
      positioning: nil,
      at: NSPoint(x: view.bounds.midX, y: view.bounds.midY), in: view)
  }

  private func update(_ image: NSImage, _ title: String) {
    if image === baseImage && title == baseTitle && renderedSpeedMode != nil {
      return
    }
    baseImage = image
    baseTitle = title
    renderStatusButton()
  }

  func bindSpeed(
    connection: ConnectionStore, preferences: MenuBarSpeedPreferences = .shared
  ) {
    guard !speedObserverActive else { return }
    speedObserverActive = true
    observeSpeed(connection: connection, preferences: preferences)
  }

  private func observeSpeed(
    connection: ConnectionStore, preferences: MenuBarSpeedPreferences
  ) {
    guard speedObserverActive else { return }
    let next: (upload: UInt64, download: UInt64)? = withObservationTracking {
      let enabled = preferences.showLiveSpeed && connection.proxyEnabled
      let traffic = connection.todayTraffic
      return enabled ? (traffic.uploadBps, traffic.downloadBps) : nil
    } onChange: { [weak self, weak connection, weak preferences] in
      Task { @MainActor [weak self, weak connection, weak preferences] in
        guard let self, let connection, let preferences, self.speedObserverActive else { return }
        self.observeSpeed(connection: connection, preferences: preferences)
      }
    }
    applySpeedDisplay(next)
  }

  func bindDemoSpeed(
    demo: WorkbenchDemoStore, preferences: MenuBarSpeedPreferences = .shared
  ) {
    guard !speedObserverActive else { return }
    speedObserverActive = true
    observeDemoSpeed(demo: demo, preferences: preferences)
  }

  private func observeDemoSpeed(
    demo: WorkbenchDemoStore, preferences: MenuBarSpeedPreferences
  ) {
    guard speedObserverActive else { return }
    let next: (upload: UInt64, download: UInt64)? = withObservationTracking {
      let enabled = preferences.showLiveSpeed && demo.connection.proxyEnabled
      let traffic = demo.traffic
      return enabled ? (traffic.uploadBps, traffic.downloadBps) : nil
    } onChange: { [weak self, weak demo, weak preferences] in
      Task { @MainActor [weak self, weak demo, weak preferences] in
        guard let self, let demo, let preferences, self.speedObserverActive else { return }
        self.observeDemoSpeed(demo: demo, preferences: preferences)
      }
    }
    applySpeedDisplay(next)
  }

  private func applySpeedDisplay(_ next: (upload: UInt64, download: UInt64)?) {
    if speedDisplay?.upload == next?.upload && speedDisplay?.download == next?.download
      && (speedDisplay == nil) == (next == nil)
    {
      return
    }
    speedDisplay = next
    renderStatusButton()
  }

  private func renderStatusButton() {
    guard let button = item.button else { return }
    if let speed = speedDisplay {
      let upLine = MenuBarSpeedFormatter.uploadLine(speed.upload)
      let downLine = MenuBarSpeedFormatter.downloadLine(speed.download)
      let upActive = speed.upload > 0
      let downActive = speed.download > 0
      let modeChanged = renderedSpeedMode != true
      if modeChanged {
        renderedSpeedMode = true
        renderedButtonImage = nil
        if !button.title.isEmpty { button.title = "" }
        if button.attributedTitle.length > 0 { button.attributedTitle = NSAttributedString(string: "") }
        item.length = PaxTheme.MenuBar.speedStatusLength
        button.imagePosition = .imageOnly
      }
      if modeChanged || renderedButtonImage !== baseImage || upLine != renderedUploadLine
        || downLine != renderedDownloadLine || upActive != renderedUploadActive
        || downActive != renderedDownloadActive
      {
        renderedButtonImage = baseImage
        renderedUploadLine = upLine
        renderedDownloadLine = downLine
        renderedUploadActive = upActive
        renderedDownloadActive = downActive
        button.image = Self.makeSpeedImage(
          icon: baseImage, uploadText: upLine, downloadText: downLine,
          uploadActive: upActive, downloadActive: downActive,
          width: PaxTheme.MenuBar.speedStatusLength)
      }
      let detail = baseTitle + " · " + upLine + " " + downLine
      if detail != renderedToolTip {
        renderedToolTip = detail
        button.toolTip = detail
        button.setAccessibilityLabel(detail)
      }
    } else {
      let modeChanged = renderedSpeedMode != false
      if modeChanged {
        renderedSpeedMode = false
        if !button.title.isEmpty { button.title = "" }
        if button.attributedTitle.length > 0 { button.attributedTitle = NSAttributedString(string: "") }
        item.length = NSStatusItem.squareLength
        button.imagePosition = .imageOnly
      }
      if modeChanged || renderedButtonImage !== baseImage {
        renderedButtonImage = baseImage
        button.image = baseImage
      }
      if baseTitle != renderedToolTip {
        renderedToolTip = baseTitle
        button.toolTip = baseTitle
        button.setAccessibilityLabel(baseTitle)
      }
    }
  }
  /// Renders the cloud icon + two-line live speed directly into an NSImage so
  /// NSStatusBarButton has zero custom subviews and never triggers AppKit's
  /// multi-display `_redrawReplicantSnapshot` CPU software rendering loop.
  private static func makeSpeedImage(
    icon: NSImage, uploadText: String, downloadText: String,
    uploadActive: Bool, downloadActive: Bool, width: CGFloat
  ) -> NSImage {
    let size = NSSize(width: width, height: 22)
    let img = NSImage(size: size, flipped: false) { bounds in
      let iconRect = NSRect(x: 4, y: round((bounds.height - 18) * 0.5), width: 18, height: 18)
      icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)

      let textX: CGFloat = 26
      let textW = max(0, bounds.width - textX - 2)
      let blockY = round((bounds.height - 20) * 0.5)
      let para = NSMutableParagraphStyle()
      para.alignment = .left
      para.lineBreakMode = .byClipping

      let upAttrs: [NSAttributedString.Key: Any] = [
        .font: PaxTheme.MenuBar.speedFont,
        .foregroundColor: uploadActive ? NSColor.labelColor : NSColor.secondaryLabelColor,
        .paragraphStyle: para,
      ]
      let downAttrs: [NSAttributedString.Key: Any] = [
        .font: PaxTheme.MenuBar.speedFont,
        .foregroundColor: downloadActive ? NSColor.labelColor : NSColor.secondaryLabelColor,
        .paragraphStyle: para,
      ]
      (uploadText as NSString).draw(
        in: NSRect(x: textX, y: blockY + 10, width: textW, height: 10), withAttributes: upAttrs)
      (downloadText as NSString).draw(
        in: NSRect(x: textX, y: blockY, width: textW, height: 10), withAttributes: downAttrs)
      return true
    }
    img.isTemplate = false
    return img
  }
}
