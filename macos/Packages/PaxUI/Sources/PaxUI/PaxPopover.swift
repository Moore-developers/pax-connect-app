import AppKit
import QuartzCore

/// Unified 120fps AppKit popover host for Pax Connect.
///
/// Performance guarantees:
/// 1. Persistent single `NSViewController` (never swaps `contentViewController`, preventing
///    macOS 26/27 Liquid Glass compositor teardown/recreation on every open or state tick).
/// 2. O(1) `AnyHashable` fingerprint diffing — skips rebuilds when content is unchanged,
///    preventing mid-animation layout stutters during the 120fps spring open.
/// 3. Pre-warmable via `prepare(...)` before click so `show(...)` executes in < 1ms.
/// 4. Conditional `NSScrollView` — uses a single flat host view when content fits within
///    `maxHeight`, eliminating unnecessary `NSClipView`/`NSScroller` compositing layers.
@MainActor
public final class PaxPopover {
  public let popover = NSPopover()
  private let hostController = PaxPopoverHostController()
  private var lastFingerprint: AnyHashable?
  private var preparedSize: NSSize = .zero
  private var windowKeyObservers: [NSObjectProtocol] = []

  public var isShown: Bool { popover.isShown }
  public var delegate: (any NSPopoverDelegate)? {
    get { popover.delegate }
    set { popover.delegate = newValue }
  }

  public init(behavior: NSPopover.Behavior = .transient) {
    popover.behavior = behavior
    popover.contentViewController = hostController
  }

  /// Pre-warms or updates popover content only when `fingerprint` changes.
  /// Safe to call eagerly when a status badge/pill appears so the click frame does zero work.
  public func prepare(
    fingerprint: AnyHashable,
    width: CGFloat,
    maxHeight: CGFloat,
    insets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
    cardStyle: PaxCard.Style = .standard,
    build: () -> NSView
  ) {
    if lastFingerprint == fingerprint && preparedSize.width > 0 {
      return
    }
    lastFingerprint = fingerprint
    let content = build()
    let size = hostController.install(
      content: content, width: width, maxHeight: maxHeight, insets: insets, cardStyle: cardStyle)
    preparedSize = size
    popover.contentSize = size
  }

  /// Installs an arbitrary content view into the persistent host controller without
  /// swapping `contentViewController`, returning its measured fitting size.
  @discardableResult
  public func installContent(
    _ content: NSView,
    insets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
    maxHeight: CGFloat? = nil,
    cardStyle: PaxCard.Style = .standard
  ) -> NSSize {
    lastFingerprint = nil
    let size = hostController.installNatural(
      content: content, insets: insets, maxHeight: maxHeight, cardStyle: cardStyle)
    preparedSize = size
    popover.contentSize = size
    return size
  }

  /// Updates the popover size in-place (e.g. when switching segmented tabs inside the popover)
  /// without destroying or recreating the Liquid Glass backing window.
  public func resize(to size: NSSize) {
    let rounded = NSSize(width: ceil(size.width), height: ceil(size.height))
    preparedSize = rounded
    hostController.updateFrameSize(rounded)
    if popover.contentSize != rounded {
      popover.contentSize = rounded
    }
  }

  /// Presents the already-prepared popover with zero view creation on the click frame.
  /// Uses a 120Hz ProMotion GPU fade instead of AppKit's legacy NSPopover window animation
  /// (which can drop frames on macOS 26/27 Liquid Glass surfaces).
  public func show(
    relativeTo positioningRect: NSRect,
    of positioningView: NSView,
    preferredEdge: NSRectEdge = .minY,
    appearance: NSAppearance? = nil,
    glassTintColor: NSColor? = nil,
    activateForKeyPresentation: Bool = false,
    animated: Bool? = nil
  ) {
    guard !popover.isShown, positioningView.window != nil, preparedSize.width > 0 else { return }
    if activateForKeyPresentation {
      NSApp.activate(ignoringOtherApps: true)
    }
    if let appearance {
      popover.appearance = appearance
    }
    let shouldAnimate = animated ?? !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    // Disable legacy AppKit NSPopover window morphing (often drops frames at 120Hz);
    // drive a pure GPU 120fps Core Animation fade on the content layer instead.
    popover.animates = false
    if popover.contentSize != preparedSize {
      popover.contentSize = preparedSize
    }
    popover.show(relativeTo: positioningRect, of: positioningView, preferredEdge: preferredEdge)
    if let glassTintColor {
      applyPopoverGlassTint(glassTintColor)
      installInactiveLightGuard(tint: glassTintColor)
    }
    if activateForKeyPresentation {
      popover.contentViewController?.view.window?.makeKey()
    }
    if shouldAnimate {
      hostController.runProMotionFadeIn()
    }
  }

  /// Tints the native popover backing `NSGlassEffectView` (macOS 26+) in place so a
  /// light-mode popover over a dark wallpaper or desktop remains crisp and bright without
  /// stacking a second material layer (zero Glass-on-Glass).
  private func applyPopoverGlassTint(_ tint: NSColor) {
    guard let frameRoot = popover.contentViewController?.view.window?.contentView?.superview else {
      return
    }
    if let ve = frameRoot as? NSVisualEffectView {
      ve.state = .active
    }
    if #available(macOS 26.0, *) {
      Self.applyGlassTint(tint, in: frameRoot)
    }
  }

  /// On macOS 26/27 Liquid Glass, `NSGlassEffectView` suppresses `tintColor` whenever its
  /// host popover window resigns key (e.g. while an `.applicationDefined` download popover
  /// stays visible after the user switches to another app). Keep the active state 100% pure
  /// native glass and only apply a soft light fallback while inactive so text never fades
  /// into a dark desktop behind it.
  private func installInactiveLightGuard(tint: NSColor) {
    clearWindowKeyObservers()
    guard let win = popover.contentViewController?.view.window else { return }
    let nc = NotificationCenter.default
    let sync: @MainActor (Bool) -> Void = { [weak self] isActive in
      guard let self else { return }
      self.hostController.setInactiveLightBacking(isActive ? nil : tint)
    }
    sync(win.isKeyWindow || NSApp.isActive)
    let become = nc.addObserver(
      forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main
    ) { _ in
      Task { @MainActor in sync(true) }
    }
    let resign = nc.addObserver(
      forName: NSWindow.didResignKeyNotification, object: win, queue: .main
    ) { _ in
      Task { @MainActor in sync(false) }
    }
    let closeObs = nc.addObserver(
      forName: NSWindow.willCloseNotification, object: win, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        self?.hostController.setInactiveLightBacking(nil)
        self?.clearWindowKeyObservers()
      }
    }
    windowKeyObservers = [become, resign, closeObs]
  }

  private func clearWindowKeyObservers() {
    for obs in windowKeyObservers {
      NotificationCenter.default.removeObserver(obs)
    }
    windowKeyObservers.removeAll()
  }

  @available(macOS 26.0, *)
  private static func applyGlassTint(_ tint: NSColor, in view: NSView) {
    if let glass = view as? NSGlassEffectView {
      glass.tintColor = tint
      return
    }
    for sub in view.subviews {
      applyGlassTint(tint, in: sub)
    }
  }

  public var contentWindow: NSWindow? {
    popover.contentViewController?.view.window
  }

  public func close() {
    clearWindowKeyObservers()
    hostController.setInactiveLightBacking(nil)
    if popover.isShown {
      popover.close()
    }
    hostController.clearContainer()
    lastFingerprint = nil
  }

  public func invalidate() {
    lastFingerprint = nil
  }
}

@MainActor
private final class PaxPopoverHostController: NSViewController {
  private let container = NSView()
  private var activeConstraints: [NSLayoutConstraint] = []

  override func loadView() {
    container.wantsLayer = true
    view = container
  }

  func setInactiveLightBacking(_ tint: NSColor?) {
    container.wantsLayer = true
    if let tint {
      container.layer?.backgroundColor =
        tint.withAlphaComponent(0.92).cgColor
      container.layer?.cornerRadius = 16
      container.layer?.cornerCurve = .continuous
    } else {
      container.layer?.backgroundColor = nil
    }
  }

  func runProMotionFadeIn() {
    container.wantsLayer = true
    guard let layer = container.layer else { return }
    layer.removeAnimation(forKey: "paxPopoverFadeIn")
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0.0
    fade.toValue = 1.0
    fade.duration = 0.11
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    fade.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    layer.add(fade, forKey: "paxPopoverFadeIn")
  }

  func updateFrameSize(_ size: NSSize) {
    // Never overwrite container.frame.origin: once mounted in _NSPopoverFrame, AppKit
    // manages container.frame.origin (offset by the popover arrow/border gutter, ~14pt).
    if container.superview == nil {
      container.setFrameSize(size)
    }
    preferredContentSize = size
  }

  func clearContainer() {
    NSLayoutConstraint.deactivate(activeConstraints)
    activeConstraints.removeAll()
    for sub in container.subviews {
      sub.removeFromSuperview()
    }
  }

  func install(
    content: NSView,
    width: CGFloat,
    maxHeight: CGFloat,
    insets: NSEdgeInsets,
    cardStyle: PaxCard.Style
  ) -> NSSize {
    _ = view
    clearContainer()

    let innerWidth = max(1, width - insets.left - insets.right)
    pinContentDirectly(content: content, innerWidth: innerWidth, insets: insets, cardStyle: cardStyle)
    container.layoutSubtreeIfNeeded()
    let fitting = container.fittingSize
    let finalWidth = max(width, ceil(fitting.width))
    let contentHeight = ceil(fitting.height)
    let visibleHeight = min(contentHeight, maxHeight)

    if contentHeight > maxHeight + 1 {
      // Content exceeds maxHeight: re-host inside an NSScrollView with exact insets.
      clearContainer()
      let doc = NSView()
      doc.addSubview(content)
      content.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        content.widthAnchor.constraint(equalToConstant: innerWidth),
        content.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: insets.left),
        content.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -insets.right),
        content.topAnchor.constraint(equalTo: doc.topAnchor, constant: insets.top),
        content.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -insets.bottom),
      ])
      doc.frame = NSRect(x: 0, y: 0, width: finalWidth, height: contentHeight)
      doc.layoutSubtreeIfNeeded()

      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: finalWidth, height: visibleHeight))
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = doc
      container.addSubview(scroll)
      activeConstraints = [
        scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        scroll.topAnchor.constraint(equalTo: container.topAnchor),
        scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      ]
      NSLayoutConstraint.activate(activeConstraints)
      doc.scroll(NSPoint(x: 0, y: doc.isFlipped ? 0 : contentHeight))
    }

    let size = NSSize(width: finalWidth, height: visibleHeight)
    if container.superview == nil {
      container.setFrameSize(size)
    }
    container.layoutSubtreeIfNeeded()
    preferredContentSize = size
    return size
  }

  func installNatural(
    content: NSView,
    insets: NSEdgeInsets,
    maxHeight: CGFloat?,
    cardStyle: PaxCard.Style
  ) -> NSSize {
    _ = view
    clearContainer()

    pinContentDirectly(content: content, innerWidth: nil, insets: insets, cardStyle: cardStyle)
    // Reset any stale frame size left by a previously shown taller popover before measuring.
    if container.superview == nil {
      container.setFrameSize(.zero)
    }
    content.layoutSubtreeIfNeeded()
    let contentFit = content.fittingSize
    let finalWidth = ceil(contentFit.width + insets.left + insets.right)
    let contentHeight = ceil(contentFit.height + insets.top + insets.bottom)
    let visibleHeight = maxHeight.map { min(contentHeight, $0) } ?? contentHeight

    let size = NSSize(width: finalWidth, height: visibleHeight)
    if container.superview == nil {
      container.setFrameSize(size)
    }
    container.layoutSubtreeIfNeeded()
    preferredContentSize = size
    return size
  }

  private func pinContentDirectly(
    content: NSView,
    innerWidth: CGFloat?,
    insets: NSEdgeInsets,
    cardStyle: PaxCard.Style
  ) {
    if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
      let card = PaxCard(insets: insets, style: cardStyle)
      card.translatesAutoresizingMaskIntoConstraints = false
      content.translatesAutoresizingMaskIntoConstraints = false
      if let innerWidth {
        content.widthAnchor.constraint(equalToConstant: innerWidth).isActive = true
      }
      card.contentView = content
      container.addSubview(card)
      activeConstraints = [
        card.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        card.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        card.topAnchor.constraint(equalTo: container.topAnchor),
        card.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        card.heightAnchor.constraint(
          equalTo: content.heightAnchor, constant: insets.top + insets.bottom),
      ]
      NSLayoutConstraint.activate(activeConstraints)
      return
    }
    container.addSubview(content)
    content.translatesAutoresizingMaskIntoConstraints = false
    var constraints = [
      content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
      content.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -insets.right),
      content.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
      content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -insets.bottom),
    ]
    if let innerWidth {
      constraints.append(content.widthAnchor.constraint(equalToConstant: innerWidth))
    }
    activeConstraints = constraints
    NSLayoutConstraint.activate(activeConstraints)
  }
}
