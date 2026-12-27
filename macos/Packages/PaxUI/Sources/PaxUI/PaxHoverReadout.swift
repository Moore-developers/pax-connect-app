import AppKit

/// Interactive readouts can change their fitting size when a detail is disclosed.
@MainActor public protocol PaxResizableReadout: AnyObject {
  var onReadoutResize: (() -> Void)? { get set }
}

/// A native popover backed by the shared 120fps `PaxPopover` host with hover dismissal.
@MainActor public final class PaxHoverReadout {
  private let host = PaxPopover(behavior: .applicationDefined)
  private var panel: NSPopover { host.popover }
  public var isShown: Bool { panel.isShown }
  private weak var owner: NSView?
  private var monitor: Any?
  private nonisolated(unsafe) var dismissObserver: NSObjectProtocol?
  private weak var scrollingWindow: NSWindow?

  private let cardStyle: PaxCard.Style
  private let interactive: Bool
  private let hoverDelay: TimeInterval
  private let warmSwitchDelay: TimeInterval
  private let animatePresentation: Bool
  private var keyboardPinned = false
  private var dismissal: Task<Void, Never>?
  private var pendingShow: Task<Void, Never>?
  private weak var pendingHost: NSView?
  private var lastClosedAt: TimeInterval = 0

  public init(
    interactive: Bool = false,
    cardStyle: PaxCard.Style = .standard,
    hoverDelay: TimeInterval = 0,
    warmSwitchDelay: TimeInterval = 0,
    animatePresentation: Bool = false
  ) {
    self.cardStyle = cardStyle
    self.interactive = interactive
    self.hoverDelay = max(0, hoverDelay)
    self.warmSwitchDelay = max(0, warmSwitchDelay)
    self.animatePresentation = animatePresentation
    panel.animates = false
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.scrollWheel, .mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown]
    ) { [weak self] event in
      guard let self else { return event }
      return self.receive(event)
    }
    dismissObserver = NotificationCenter.default.addObserver(
      forName: .paxDismissTransientOverlays, object: nil, queue: .main
    ) { [weak self] note in
      let targetWindow = note.object as? NSWindow
      MainActor.assumeIsolated {
        guard let self else { return }
        if targetWindow == nil || self.owner?.window === targetWindow
          || self.pendingHost?.window === targetWindow
        {
          self.close()
        }
      }
    }
  }
  isolated deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let dismissObserver { NotificationCenter.default.removeObserver(dismissObserver) }
  }
  public func close(from host: NSView? = nil) {
    if let host, pendingHost === host {
      pendingShow?.cancel()
      pendingShow = nil
      pendingHost = nil
    }
    if let host, owner !== host { return }
    pendingShow?.cancel()
    pendingShow = nil
    pendingHost = nil
    dismissal?.cancel()
    dismissal = nil
    if panel.isShown {
      lastClosedAt = ProcessInfo.processInfo.systemUptime
    }
    panel.close()
    keyboardPinned = false
    owner = nil
  }
  func isShowing(from host: NSView) -> Bool { panel.isShown && owner === host }
  func canShow(in window: NSWindow?) -> Bool {
    guard let window, window.isVisible, window.attachedSheet == nil else { return false }
    return window !== scrollingWindow
  }
  func enter(from targetHost: NSView, content: @escaping () -> NSView?) {
    guard canShow(in: targetHost.window),
      PaxTransientOverlayGuard.isAllowedToPresent(from: targetHost, requirePointerHit: true),
      !isShowing(from: targetHost)
    else { return }
    if pendingHost === targetHost && pendingShow != nil { return }
    pendingShow?.cancel()
    pendingShow = nil
    pendingHost = nil
    let isWarm =
      panel.isShown || (ProcessInfo.processInfo.systemUptime - lastClosedAt) < 0.35
    let delay = isWarm ? warmSwitchDelay : hoverDelay
    if delay <= 0 {
      if let view = content() { show(view, from: targetHost) }
      return
    }
    pendingHost = targetHost
    pendingShow = Task { @MainActor [weak self, weak targetHost] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self, let targetHost, self.pendingHost === targetHost else { return }
      self.pendingShow = nil
      self.pendingHost = nil
      guard self.canShow(in: targetHost.window),
        PaxTransientOverlayGuard.isAllowedToPresent(from: targetHost, requirePointerHit: true),
        !self.isShowing(from: targetHost)
      else { return }
      if let view = content() {
        self.show(view, from: targetHost)
      }
    }
  }
  func show(_ content: NSView, from targetHost: NSView) {
    guard let window = targetHost.window, window !== scrollingWindow,
      PaxTransientOverlayGuard.isAllowedToPresent(from: targetHost)
    else { return }
    if interactive, host.isShown, owner !== targetHost {
      if let panelWindow = host.contentWindow,
        panelWindow.frame.contains(NSEvent.mouseLocation)
      {
        return
      }
    }
    close()
    owner = targetHost
    let inset = PaxTheme.Spacing.card
    let insets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
    let size = host.installContent(content, insets: insets, cardStyle: cardStyle)
    let (anchor, edge) = placement(for: targetHost, in: window, size: size)
    if let resizable = content as? PaxResizableReadout {
      resizable.onReadoutResize = { [weak self, weak content] in
        guard let self, let content, self.host.isShown else { return }
        let fit = content.fittingSize
        let next = NSSize(width: fit.width + 2 * inset, height: fit.height + 2 * inset)
        self.host.resize(to: next)
      }
    }
    host.show(
      relativeTo: anchor, of: targetHost, preferredEdge: edge,
      appearance: targetHost.effectiveAppearance, animated: animatePresentation ? nil : false)
  }

  /// Place the popover so it stays clear of the pointer and hovered row whenever screen space allows.
  private func placement(for host: NSView, in window: NSWindow, size: NSSize) -> (
    NSRect, NSRectEdge
  ) {
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
    let hostScreen = window.convertToScreen(host.convert(host.bounds, to: nil))
    let margin = PaxTheme.HoverReadout.arrowMargin
    let gap = PaxTheme.HoverReadout.cursorGap
    if !interactive {
      let fitsBelow = hostScreen.minY - visible.minY >= size.height + margin
      let fitsAbove = visible.maxY - hostScreen.maxY >= size.height + margin
      let belowEdge: NSRectEdge = host.isFlipped ? .maxY : .minY
      let aboveEdge: NSRectEdge = host.isFlipped ? .minY : .maxY
      if fitsBelow { return (host.bounds, belowEdge) }
      if fitsAbove { return (host.bounds, aboveEdge) }
    }
    let neededWidth = size.width + margin
    let rightOfHost = visible.maxX - hostScreen.maxX
    let leftOfHost = hostScreen.minX - visible.minX
    if rightOfHost >= neededWidth { return (host.bounds, .maxX) }
    if leftOfHost >= neededWidth { return (host.bounds, .minX) }

    let mouse = NSEvent.mouseLocation
    guard hostScreen.contains(mouse) else {
      return (host.bounds, rightOfHost >= leftOfHost ? .maxX : .minX)
    }
    let rightOfMouse = visible.maxX - mouse.x
    let leftOfMouse = mouse.x - visible.minX
    let localMouse = host.convert(window.convertPoint(fromScreen: mouse), from: nil)
    let openRight =
      rightOfMouse >= neededWidth + gap
      || (leftOfMouse < neededWidth + gap && rightOfMouse >= leftOfMouse)
    if openRight {
      let x = min(
        max(host.bounds.minX, localMouse.x + gap), max(host.bounds.minX, host.bounds.maxX - 1))
      return (NSRect(x: x, y: host.bounds.minY, width: 1, height: host.bounds.height), .maxX)
    }
    let x = max(host.bounds.minX, min(host.bounds.maxX - 1, localMouse.x - gap))
    return (NSRect(x: x, y: host.bounds.minY, width: 1, height: host.bounds.height), .minX)
  }

  func leave(from host: NSView) {
    if pendingHost === host {
      pendingShow?.cancel()
      pendingShow = nil
      pendingHost = nil
    }
    guard owner === host else { return }
    if !interactive {
      close(from: host)
      return
    }
    deferClose()
  }
  private func deferClose() {
    guard dismissal == nil, !keyboardPinned else { return }
    dismissal = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(PaxTheme.HoverReadout.bridgeDelay)) } catch { return }
      guard let self else { return }
      if self.containsPointer {
        self.dismissal = nil
        return
      }
      self.close()
    }
  }
  private var containsPointer: Bool {
    let point = NSEvent.mouseLocation
    if panel.isShown, let window = panel.contentViewController?.view.window,
      window.frame.contains(point)
    {
      return true
    }
    guard let owner, let window = owner.window else { return false }
    return window.convertToScreen(owner.convert(owner.bounds, to: nil)).contains(point)
  }
  func focus() {
    guard interactive, let view = panel.contentViewController?.view else { return }
    keyboardPinned = true
    view.window?.makeKey()
    view.window?.selectNextKeyView(nil)
  }
  private func receive(_ event: NSEvent) -> NSEvent? {
    let inPanel = panel.isShown && event.window === panel.contentViewController?.view.window
    if interactive && inPanel && event.type != .keyDown { return event }
    switch event.type {
    case .scrollWheel:
      scrollingWindow = event.window
      close()
    case .mouseMoved:
      scrollingWindow = nil
      if interactive && panel.isShown {
        if containsPointer {
          dismissal?.cancel()
          dismissal = nil
        } else {
          deferClose()
        }
      }
    case .keyDown:
      if interactive {
        if event.keyCode == 53 && panel.isShown {
          close()
          return nil
        }
        return event
      }
      close()
    case .leftMouseDown, .rightMouseDown:
      scrollingWindow = nil
      if let owner, event.window === owner.window,
        owner.bounds.contains(owner.convert(event.locationInWindow, from: nil))
      {
        return event
      }
      close()
    default: break
    }
    return event
  }

}

/// Hover opens a styled readout; scroll/detach closes it. Mouse movement resumes after scrolling.
@MainActor public final class PaxHoverReadoutHost: NSView {
  public let child: NSView
  private let readout: PaxHoverReadout
  public var content: () -> NSView?
  public init(
    _ child: NSView, readout: PaxHoverReadout,
    content: @escaping () -> NSView?
  ) {
    self.child = child
    self.readout = readout
    self.content = content
    super.init(frame: .zero)
    child.translatesAutoresizingMaskIntoConstraints = false
    addSubview(child)
    NSLayoutConstraint.activate([
      child.leadingAnchor.constraint(equalTo: leadingAnchor),
      child.trailingAnchor.constraint(equalTo: trailingAnchor),
      child.topAnchor.constraint(equalTo: topAnchor),
      child.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override var intrinsicContentSize: NSSize { child.intrinsicContentSize }
  public override func mouseEntered(with event: NSEvent) {
    readout.enter(from: self, content: content)
  }
  public override func mouseMoved(with event: NSEvent) {
    readout.enter(from: self, content: content)
  }
  public override func mouseExited(with event: NSEvent) { readout.leave(from: self) }
  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { readout.close(from: self) }
  }
  public override func accessibilityPerformPress() -> Bool {
    guard let content = content() else { return false }
    readout.show(content, from: self)
    readout.focus()
    return true
  }
}
