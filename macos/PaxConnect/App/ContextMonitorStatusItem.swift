import AppKit
import Carbon.HIToolbox
import Features
import Observation
import PaxCore

/// Independent menu-bar status item for session context monitoring.
/// Keeps the original Pax Connect cloud menu 100% intact for proxy and route switching.
@MainActor
final class ContextMonitorStatusItem: NSObject {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let context: () -> PresentationContext
  private let onToggleFloat: () -> Void
  private let onChangeMode: (AISessionMonitorMenuBarMode) -> Void
  private var currentMode: AISessionMonitorMenuBarMode = .onDemand
  private var hotKeyRef: EventHotKeyRef?
  private var eventHandlerRef: EventHandlerRef?
  private static weak var hotKeyReceiver: ContextMonitorStatusItem?

  init(
    context: @escaping () -> PresentationContext = { .chinese },
    onToggleFloat: @escaping () -> Void,
    onChangeMode: @escaping (AISessionMonitorMenuBarMode) -> Void
  ) {
    self.context = context
    self.onToggleFloat = onToggleFloat
    self.onChangeMode = onChangeMode
    super.init()
    item.isVisible = false
    if let button = item.button {
      button.target = self
      button.action = #selector(handleClick(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.setAccessibilityIdentifier("pax-context-status-item")
      button.toolTip = context().text("ai_context_status.tooltip_default")
    }
    registerGlobalHotKey()
  }

  func stop() {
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

  func apply(
    snapshot: AISessionMonitorSnapshot,
    recovery: AISessionMonitorRecovery?,
    mode: AISessionMonitorMenuBarMode,
    isPanelVisible: Bool
  ) {
    currentMode = mode
    let topRisk = snapshot.topRiskItem
    let hasAttention = recovery != nil || topRisk != nil
    let shouldShow: Bool
    switch mode {
    case .hidden:
      shouldShow = false
    case .onDemand:
      shouldShow = hasAttention || isPanelVisible
    case .always:
      shouldShow = snapshot.latestItem != nil || hasAttention || isPanelVisible
    }

    item.isVisible = shouldShow
    guard shouldShow, let button = item.button else { return }

    let ctx = context()
    let dotColor: NSColor
    let label: String
    if let rec = recovery {
      dotColor = NSColor.systemGreen
      label = "\(rec.toContextK)k"
      button.toolTip = ctx.text(
        "ai_context_status.tooltip_compacted",
        ["contextK": String(rec.toContextK), "drop": String(rec.dropPercent)])
    } else if let risk = topRisk {
      dotColor = risk.severity == .critical ? NSColor.systemRed : NSColor.systemOrange
      label = "\(risk.contextK)k"
      button.toolTip = ctx.text(
        "ai_context_status.tooltip_risk",
        [
          "project": risk.displayProject, "badge": risk.badge,
          "contextK": String(risk.contextK), "limitK": String(risk.limitK),
        ])
    } else if let latest = snapshot.latestItem {
      dotColor = NSColor.systemGreen
      label = "\(latest.contextK)k"
      button.toolTip = ctx.text(
        "ai_context_status.tooltip_healthy",
        [
          "project": latest.displayProject,
          "contextK": String(latest.contextK), "limitK": String(latest.limitK),
        ])
    } else {
      dotColor = NSColor.secondaryLabelColor
      label = ctx.text("ai_context_status.label_default")
      button.toolTip = ctx.text("ai_context_status.tooltip_default")
    }

    let attr = NSMutableAttributedString()
    attr.append(
      NSAttributedString(
        string: "● ",
        attributes: [
          .font: NSFont.systemFont(ofSize: 9, weight: .bold),
          .foregroundColor: dotColor,
          .baselineOffset: 1.0,
        ]))
    attr.append(
      NSAttributedString(
        string: label,
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
          .foregroundColor: NSColor.labelColor,
        ]))
    button.attributedTitle = attr
  }

  @objc private func handleClick(_ sender: NSStatusBarButton) {
    if NSApp.currentEvent?.type == .rightMouseUp {
      showModeMenu(from: sender)
      return
    }
    onToggleFloat()
  }

  private func showModeMenu(from button: NSStatusBarButton) {
    let ctx = context()
    let menu = NSMenu()
    let header = NSMenuItem(
      title: ctx.text("ai_context_status.menu_header"), action: nil, keyEquivalent: "")
    header.isEnabled = false
    menu.addItem(header)
    menu.addItem(.separator())

    let modes: [(AISessionMonitorMenuBarMode, String)] = [
      (.onDemand, ctx.text("ai_context_status.mode_on_demand")),
      (.always, ctx.text("ai_context_status.mode_always")),
      (.hidden, ctx.text("ai_context_status.mode_hidden")),
    ]
    for (mode, title) in modes {
      let item = NSMenuItem(title: title, action: #selector(selectMode(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = mode.rawValue
      item.state = mode == currentMode ? .on : .off
      menu.addItem(item)
    }
    menu.addItem(.separator())
    let open = NSMenuItem(
      title: ctx.text("ai_context_status.menu_open"), action: #selector(toggleFromMenu),
      keyEquivalent: "")
    open.target = self
    menu.addItem(open)

    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
  }

  @objc private func selectMode(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let mode = AISessionMonitorMenuBarMode(rawValue: raw)
    else { return }
    onChangeMode(mode)
  }

  @objc private func toggleFromMenu() {
    onToggleFloat()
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
          ContextMonitorStatusItem.hotKeyReceiver?.onToggleFloat()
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

    let statusItem = ContextMonitorStatusItem(
      context: { [weak self] in self?.languageContext ?? .chinese },
      onToggleFloat: { [weak self] in self?.contextPanel?.toggleExpanded() },
      onChangeMode: { [weak self] mode in
        self?.aiContextMonitorStore.menuBarMode = mode
        self?.syncContextMonitorMenus()
      })
    contextStatusItem = statusItem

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
    let visible = contextPanel?.isVisible ?? false
    contextStatusItem?.apply(
      snapshot: snap, recovery: aiContextMonitorStore.recoveryNotice,
      mode: aiContextMonitorStore.menuBarMode, isPanelVisible: visible)
    let needCount = snap.riskCount + snap.rewriteCount
    menuBar?.content?.updateContextMonitor(
      needAttentionCount: needCount, isFloatVisible: visible)
  }
}
