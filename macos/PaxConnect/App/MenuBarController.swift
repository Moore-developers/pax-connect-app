import AppKit
import Features
import Observation
import PaxCore

/// Owns the single unified system status item for Pax Connect:
/// - Cloud icon reflects network proxy status (OFF / ON / problem).
/// - Left and right click open the same native menu.
@MainActor
final class MenuBarController: NSObject {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let loadingMenu: NSMenu
  private let updateOverlay = MenuBarUpdateOverlay()
  private let failoverOverlay = MenuBarFailoverOverlay()
  private var updateObserverActive = false
  private var failoverObserverActive = false
  #if DEBUG
    private var debugFailoverObserver: NSObjectProtocol?
  #endif
  private var updateContextProvider: (@MainActor () -> PresentationContext)?
  private(set) var content: MenuBarMenuController?

  private var baseImage: NSImage = MenuBarMenuController.loadingImage
  private var baseTitle: String = ""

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
    }
    update(MenuBarMenuController.loadingImage, context.text("app.menubar_starting"))
  }

  func stop() {
    updateObserverActive = false
    failoverObserverActive = false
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
    baseImage = image
    baseTitle = title
    renderStatusButton()
  }

  private func renderStatusButton() {
    guard let button = item.button else { return }
    button.image = baseImage
    item.length = NSStatusItem.squareLength
    button.imagePosition = .imageOnly
    button.attributedTitle = NSAttributedString(string: "")
    button.title = ""
    button.toolTip = baseTitle
    button.setAccessibilityLabel(baseTitle)
  }
}
