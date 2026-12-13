import AppKit
import Carbon.HIToolbox
import Features
import Observation
import PaxCore

/// Owns the single unified system status item for Pax Connect:
/// - Cloud icon reflects network proxy status (OFF / ON / problem).
/// - Optional trailing colored dot + context readout (`● 185k`) appears on demand or when pinned.
/// - Left and right click open the same native menu; global `⌥⇧W` toggles the session float.
@MainActor
final class MenuBarController: NSObject {
  private struct ContextBadge {
    let dotColor: NSColor
    let label: String
    let tooltip: String
    let accessibility: String
  }

  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let loadingMenu: NSMenu
  private let updateOverlay = MenuBarUpdateOverlay()
  private var updateObserverActive = false
  private var updateContextProvider: (@MainActor () -> PresentationContext)?
  private(set) var content: MenuBarMenuController?
  var onToggleContextFloat: (() -> Void)?

  private var baseImage: NSImage = MenuBarMenuController.loadingImage
  private var baseTitle: String = ""
  private var contextBadge: ContextBadge?
  private var hotKeyRef: EventHotKeyRef?
  private var eventHandlerRef: EventHandlerRef?
  private static weak var hotKeyReceiver: MenuBarController?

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
    registerGlobalHotKey()
  }

  func stop() {
    updateObserverActive = false
    updateOverlay.closeAll()
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
      hotKeyRef = nil
    }
    if let handler = eventHandlerRef {
      RemoveEventHandler(handler)
      eventHandlerRef = nil
    }
    if Self.hotKeyReceiver === self {
      Self.hotKeyReceiver = nil
    }
  }

  func attach(_ content: MenuBarMenuController) {
    self.content = content
    content.menu.appearance = NSAppearance(named: .aqua)
    content.onStatusChange = { [weak self] image, title in self?.update(image, title) }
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

  func applyContextMonitor(
    snapshot: AISessionMonitorSnapshot,
    recovery: AISessionMonitorRecovery?,
    mode: AISessionMonitorMenuBarMode,
    context: PresentationContext
  ) {
    let topRisk = snapshot.topRiskItem
    let shouldShow: Bool
    switch mode {
    case .hidden:
      shouldShow = false
    case .onDemand:
      shouldShow = recovery != nil || topRisk != nil
    case .always:
      shouldShow = recovery != nil || topRisk != nil || snapshot.latestItem != nil
    }

    if !shouldShow {
      contextBadge = nil
    } else if let rec = recovery {
      let tip = context.text(
        "ai_context_status.tooltip_compacted",
        ["contextK": String(rec.toContextK), "drop": String(rec.dropPercent)])
      contextBadge = ContextBadge(
        dotColor: .systemGreen, label: "\(rec.toContextK)k", tooltip: tip, accessibility: tip)
    } else if let risk = topRisk {
      let tip = context.text(
        "ai_context_status.tooltip_risk",
        [
          "project": risk.displayProject, "badge": risk.badge,
          "contextK": String(risk.contextK), "limitK": String(risk.limitK),
        ])
      contextBadge = ContextBadge(
        dotColor: risk.severity == .critical ? .systemRed : .systemOrange,
        label: "\(risk.contextK)k", tooltip: tip, accessibility: tip)
    } else if let latest = snapshot.latestItem {
      let tip = context.text(
        "ai_context_status.tooltip_healthy",
        [
          "project": latest.displayProject,
          "contextK": String(latest.contextK), "limitK": String(latest.limitK),
        ])
      contextBadge = ContextBadge(
        dotColor: .systemGreen, label: "\(latest.contextK)k", tooltip: tip, accessibility: tip)
    } else {
      contextBadge = nil
    }

    renderStatusButton()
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
    if let badge = contextBadge {
      item.length = NSStatusItem.variableLength
      button.imagePosition = .imageLeading
      let attr = NSMutableAttributedString(
        string: " ",
        attributes: [.font: NSFont.systemFont(ofSize: 4)])
      attr.append(
        NSAttributedString(
          string: "● ",
          attributes: [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
            .foregroundColor: badge.dotColor,
            .baselineOffset: 1.0,
          ]))
      attr.append(
        NSAttributedString(
          string: badge.label,
          attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
          ]))
      button.attributedTitle = attr
      button.toolTip = "\(baseTitle)\n\(badge.tooltip)"
      button.setAccessibilityLabel("\(baseTitle)，\(badge.accessibility)")
    } else {
      item.length = NSStatusItem.squareLength
      button.imagePosition = .imageOnly
      button.attributedTitle = NSAttributedString(string: "")
      button.title = ""
      button.toolTip = baseTitle
      button.setAccessibilityLabel(baseTitle)
    }
  }

  /// Registers Option+Shift+W globally without requiring Accessibility permissions.
  private func registerGlobalHotKey() {
    Self.hotKeyReceiver = self
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, _ in
        Task { @MainActor in
          MenuBarController.hotKeyReceiver?.onToggleContextFloat?()
        }
        return noErr
      },
      1, &spec, nil, &eventHandlerRef)
    guard status == noErr else { return }

    let hotKeyID = EventHotKeyID(signature: OSType(0x5041_5857), id: 1)  // 'PAXW'
    RegisterEventHotKey(
      UInt32(kVK_ANSI_W), UInt32(optionKey | shiftKey), hotKeyID,
      GetApplicationEventTarget(), 0, &hotKeyRef)
  }
}

extension AppDelegate {
  func setupContextMonitor() {
    guard contextPanel == nil else { return }
    let panel = AISessionContextPanelController(
      store: aiContextMonitorStore, english: languageContext.language == .english)
    panel.onOpenSessionAnalysis = { [weak self] key in
      self?.windowController?.openAISessions(selecting: key)
    }
    panel.onVisibilityChange = { [weak self] _ in
      self?.syncContextMonitorMenus()
    }
    contextPanel = panel
    menuBar?.onToggleContextFloat = { [weak self] in
      self?.contextPanel?.toggleExpanded()
    }

    trafficNotifications.openContextFloat = { [weak self] in
      self?.contextPanel?.showExpanded()
    }
    aiContextMonitorStore.onDeliverSystemNotification = { [weak self] trigger in
      Task { [weak self] in
        await self?.trafficNotifications.deliverContextAlert(trigger)
      }
    }
    refresh.bind(.aiContextMonitor) { [weak self] in
      self?.aiContextMonitorStore.refreshNow()
    }
    aiContextMonitorStore.onMonitorActiveChanged = { [weak self] active in
      guard let self else { return }
      if active {
        self.refresh.pageDidAppear(.aiContextMonitor)
      } else {
        self.refresh.pageDidDisappear(.aiContextMonitor)
      }
    }
    if aiContextMonitorStore.shouldMonitorDaemon {
      refresh.pageDidAppear(.aiContextMonitor)
    }

    contextObserveActive = true
    observeContextMonitorState()
    if debugSocket != nil {
      contextPanel?.showExpanded()
    }
  }

  private func observeContextMonitorState() {
    guard contextObserveActive else { return }
    withObservationTracking {
      _ = aiContextMonitorStore.snapshot
      _ = aiContextMonitorStore.recoveryNotice
      _ = aiContextMonitorStore.menuBarMode
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.contextObserveActive else { return }
        self.syncContextMonitorMenus()
        self.observeContextMonitorState()
      }
    }
    syncContextMonitorMenus()
  }

  func syncContextMonitorMenus() {
    let snap = aiContextMonitorStore.snapshot
    let rec = aiContextMonitorStore.recoveryNotice
    let visible = contextPanel?.isVisible ?? false
    menuBar?.applyContextMonitor(
      snapshot: snap, recovery: rec, mode: aiContextMonitorStore.menuBarMode,
      context: languageContext)
    menuBar?.content?.updateContextMonitor(
      snapshot: snap, recovery: rec, isFloatVisible: visible)
  }
}
