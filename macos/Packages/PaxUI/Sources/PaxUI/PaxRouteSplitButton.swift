import AppKit

/// Unified Split Button for route checking: single outer material surface (zero Glass-on-Glass),
/// with an independent primary segment and right chevron menu segment separated by a 1pt hairline.
public final class PaxRouteSplitButton: NSView {
  public var onPrimaryAction: (() -> Void)?
  public var onMenuAction: ((NSView) -> Void)?

  public var primaryTitle: String {
    get { primaryButton.title }
    set {
      guard primaryButton.title != newValue else { return }
      primaryButton.title = newValue
      primaryButton.setAccessibilityLabel(newValue)
      invalidateIntrinsicContentSize()
      needsLayout = true
      needsDisplay = true
    }
  }

  public var primarySymbol: String? {
    didSet {
      guard oldValue != primarySymbol else { return }
      primaryButton.image = primarySymbol.flatMap {
        PaxRouteIcon.image($0, size: PaxTheme.Routes.metaFont)
      }
      invalidateIntrinsicContentSize()
      needsLayout = true
      needsDisplay = true
    }
  }

  public var isPrimaryEnabled: Bool {
    get { primaryButton.isEnabled }
    set {
      primaryButton.isEnabled = newValue
      needsDisplay = true
    }
  }

  public var isMenuEnabled: Bool {
    get { menuButton.isEnabled }
    set {
      menuButton.isEnabled = newValue
      needsDisplay = true
    }
  }

  public var isRunning: Bool = false {
    didSet {
      guard oldValue != isRunning else { return }
      primaryButton.isRunning = isRunning
      primaryButton.resetHover()
      menuButton.resetHover()
      needsDisplay = true
    }
  }

  public var menuAccessibilityLabel: String {
    get { menuButton.accessibilityLabel() ?? "" }
    set { menuButton.setAccessibilityLabel(newValue) }
  }

  public var primaryToolTip: String? {
    get { primaryButton.toolTip }
    set { primaryButton.toolTip = newValue }
  }

  public var menuToolTip: String? {
    get { menuButton.toolTip }
    set { menuButton.toolTip = newValue }
  }

  private let primaryButton: SegmentButton
  private let menuButton: SegmentButton
  private var glassSurface: PaxMaterialSurface?
  private let divider = NSView()
  private let menuWidth: CGFloat = 24
  private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?

  private var usesGlassMaterial: Bool {
    !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      && PaxMaterialTier.current != .sequoia15
  }

  public init(title: String, symbol: String? = nil) {
    primaryButton = SegmentButton(title: title, isMenu: false)
    menuButton = SegmentButton(title: "", isMenu: true)
    primarySymbol = symbol
    super.init(frame: .zero)
    wantsLayer = true
    setContentHuggingPriority(.required, for: .horizontal)
    setContentHuggingPriority(.required, for: .vertical)
    setContentCompressionResistancePriority(.required, for: .horizontal)

    primaryButton.image = symbol.flatMap { PaxRouteIcon.image($0, size: PaxTheme.Routes.metaFont) }
    primaryButton.target = self
    primaryButton.action = #selector(primaryClicked)
    primaryButton.setAccessibilityIdentifier("routes-check-primary")
    primaryButton.setAccessibilityLabel(title)

    menuButton.image = PaxRouteIcon.image("chevron.down", size: PaxTheme.Control.navigationIcon)
    menuButton.target = self
    menuButton.action = #selector(menuClicked)
    menuButton.setAccessibilityIdentifier("routes-check-menu")

    divider.wantsLayer = true
    divider.layer?.backgroundColor = PaxTheme.Routes.line.cgColor

    addSubview(primaryButton)
    addSubview(divider)
    addSubview(menuButton)
    syncMaterialSurface()

    accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.syncMaterialSurface()
        self?.needsDisplay = true
      }
    }
  }

  deinit {
    if let accessibilityObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
    }
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  public override var intrinsicContentSize: NSSize {
    let h = PaxTheme.Routes.controlHeight
    return NSSize(width: primaryButton.intrinsicContentSize.width + 1 + menuWidth, height: h)
  }

  public override func layout() {
    super.layout()
    syncMaterialSurface()
    let h = bounds.height
    let rightW = menuWidth
    let divX = max(0, bounds.width - rightW - 1)
    primaryButton.frame = NSRect(x: 0, y: 0, width: divX, height: h)
    divider.frame = NSRect(x: divX, y: 5, width: 1, height: max(0, h - 10))
    menuButton.frame = NSRect(x: divX + 1, y: 0, width: rightW, height: h)
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    divider.layer?.backgroundColor = PaxTheme.Routes.line.cgColor
    syncMaterialSurface()
    needsDisplay = true
  }

  private func syncMaterialSurface() {
    guard usesGlassMaterial else {
      glassSurface?.isHidden = true
      return
    }
    let c = PaxTheme.Routes.self
    let surface: PaxMaterialSurface
    if let existing = glassSurface {
      surface = existing
    } else {
      let created = PaxMaterialSurface(
        style: .regular,
        cornerRadius: c.controlRadius,
        interactive: true,
        role: .floatingControl)
      created.passesThroughHits = true
      addSubview(created, positioned: .below, relativeTo: primaryButton)
      glassSurface = created
      surface = created
    }
    surface.isHidden = false
    surface.frame = bounds
    surface.cornerRadius = c.controlRadius
    surface.tintColor = nil
  }

  public override func draw(_ dirtyRect: NSRect) {
    if usesGlassMaterial {
      syncMaterialSurface()
      return
    }
    let c = PaxTheme.Routes.self
    let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
    let shape = NSBezierPath(roundedRect: rect, xRadius: c.controlRadius, yRadius: c.controlRadius)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = PaxTheme.Color.shadow.withAlphaComponent(0.04)
    shadow.shadowBlurRadius = c.tagShadowBlur
    shadow.shadowOffset = PaxTheme.Shadow.cardOffset
    shadow.set()
    c.card.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: c.card, ending: c.canvas)?.draw(in: shape, angle: 90)
    c.line.setStroke()
    shape.lineWidth = PaxTheme.Layout.cardBorder
    shape.stroke()
  }

  @objc private func primaryClicked() {
    primaryButton.resetHover()
    menuButton.resetHover()
    onPrimaryAction?()
  }
  @objc private func menuClicked() {
    primaryButton.resetHover()
    menuButton.resetHover()
    onMenuAction?(self)
  }
}

private final class SegmentButton: NSButton {
  let isMenu: Bool
  var isRunning = false { didSet { needsDisplay = true } }
  private var hovered = false

  private var isPointerInside: Bool {
    guard hovered, let window, window.isKeyWindow else { return false }
    let pt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
    return bounds.contains(pt)
  }

  func resetHover() {
    if hovered {
      hovered = false
      needsDisplay = true
    }
  }

  init(title: String, isMenu: Bool) {
    self.isMenu = isMenu
    super.init(frame: .zero)
    self.title = title
    isBordered = false
    focusRingType = .none
    font = PaxTheme.Typography.label(size: PaxTheme.Routes.metaFont, weight: .medium)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  override var intrinsicContentSize: NSSize {
    let h = PaxTheme.Routes.controlHeight
    if isMenu { return NSSize(width: 24, height: h) }
    let f = font ?? PaxTheme.Typography.caption()
    let textW = ceil((title as NSString).size(withAttributes: [.font: f]).width)
    let glyphW = image == nil ? 0 : PaxTheme.Control.navigationIcon + PaxTheme.Spacing.xs
    return NSSize(width: textW + glyphW + PaxTheme.Routes.controlInset * 2, height: h)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
    if let window {
      hovered =
        window.isKeyWindow
        && bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    } else {
      hovered = false
    }
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsDisplay = true
  }

  override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      needsDisplay = true
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let c = PaxTheme.Routes.self
    let activeHover = isPointerInside
    if isEnabled && (activeHover || isHighlighted) {
      let fill = PaxTheme.Color.text.withAlphaComponent(isHighlighted ? 0.08 : 0.04)
      let path = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 2, dy: 2),
        xRadius: max(2, c.controlRadius - 2),
        yRadius: max(2, c.controlRadius - 2))
      fill.setFill()
      path.fill()
    }
    let alpha: CGFloat = isEnabled ? 1 : 0.45
    let fgColor: NSColor
    if isRunning && !isMenu && isEnabled {
      fgColor = activeHover || isHighlighted ? PaxTheme.Color.error : c.selectedBlue
    } else if activeHover || isHighlighted, isEnabled {
      fgColor = c.selectedBlue
    } else {
      fgColor = c.text
    }
    let tinted = fgColor.withAlphaComponent(alpha)
    if isMenu {
      let iconSize: CGFloat = 11
      if let img = image {
        PaxRouteDrawing.icon(
          img,
          in: NSRect(
            x: (bounds.width - iconSize) / 2,
            y: (bounds.height - iconSize) / 2,
            width: iconSize,
            height: iconSize),
          color: tinted)
      }
      return
    }
    let f = font ?? PaxTheme.Typography.caption()
    let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: tinted]
    let textSize = (title as NSString).size(withAttributes: attrs)
    let iconSize = PaxTheme.Control.navigationIcon
    let glyph = image == nil ? 0 : iconSize + PaxTheme.Spacing.xs
    let x = (bounds.width - textSize.width - glyph) / 2
    if let img = image {
      PaxRouteDrawing.icon(
        img,
        in: NSRect(
          x: x,
          y: (bounds.height - iconSize) / 2,
          width: iconSize,
          height: iconSize),
        color: tinted)
    }
    (title as NSString).draw(
      at: NSPoint(x: x + glyph, y: (bounds.height - textSize.height) / 2),
      withAttributes: attrs)
  }
}
