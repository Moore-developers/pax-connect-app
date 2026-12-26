import AppKit

/// 与线路最终稿一致的 NSButton；值样式共享给工具栏、测试和所有编辑浮层。
public final class PaxRouteButton: NSButton {
  public enum Style { case secondary, primary, quiet }
  public var style: Style {
    didSet {
      syncMaterialSurface()
      needsDisplay = true
    }
  }
  public override var title: String {
    didSet {
      setAccessibilityLabel(title)
      invalidateIntrinsicContentSize()
      glassForeground?.needsDisplay = true
      needsDisplay = true
    }
  }
  public override var isEnabled: Bool {
    didSet {
      guard isEnabled != oldValue else { return }
      syncMaterialSurface()
      glassForeground?.needsDisplay = true
      needsDisplay = true
    }
  }
  public var showsDisclosure = false {
    didSet {
      invalidateIntrinsicContentSize()
      glassForeground?.needsDisplay = true
      needsDisplay = true
    }
  }
  public var isCapsule = false {
    didSet {
      syncMaterialSurface()
      needsDisplay = true
    }
  }
  /// Shows activity before the title while keeping cancellation buttons enabled.
  public var isLoading = false {
    didSet {
      guard oldValue != isLoading else { return }
      activity.isHidden = !isLoading
      activity.isAnimating = isLoading
      invalidateIntrinsicContentSize()
      needsLayout = true
      glassForeground?.needsDisplay = true
      needsDisplay = true
    }
  }
  private let activity = PaxActivityIndicator(frame: .zero)
  private var hovered = false
  private var glassSurface: PaxMaterialSurface?
  private var glassForeground: PaxRouteButtonForeground?
  private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?
  private var usesGlassMaterial: Bool {
    style != .quiet
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      && PaxMaterialTier.current != .sequoia15
  }
  public init(
    _ title: String, symbol: String? = nil, style: Style = .secondary, target: AnyObject? = nil,
    action: Selector? = nil
  ) {
    self.style = style
    super.init(frame: .zero)
    self.title = title
    self.target = target
    self.action = action
    font = PaxTheme.Typography.label(size: PaxTheme.Routes.metaFont, weight: .medium)
    isBordered = false
    focusRingType = .none
    if let symbol {
      image = PaxRouteIcon.image(symbol, size: PaxTheme.Routes.metaFont)
      imagePosition = .imageLeading
    }
    setAccessibilityLabel(title)
    activity.isHidden = true
    addSubview(activity)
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
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override var intrinsicContentSize: NSSize {
    let height =
      controlSize == .small ? PaxTheme.Control.compactHeight : PaxTheme.Routes.controlHeight
    if imagePosition == .imageOnly { return NSSize(width: height, height: height) }
    let font = font ?? PaxTheme.Typography.caption()
    let width = (title as NSString).size(withAttributes: [.font: font]).width
    return NSSize(
      width: width
        + (image == nil && !isLoading ? 0 : PaxTheme.Control.navigationIcon + PaxTheme.Spacing.xs)
        + PaxTheme.Routes.controlInset * 2
        + (showsDisclosure ? PaxTheme.Control.navigationIcon + PaxTheme.Spacing.xs : 0),
      height: height)
  }
  public override func layout() {
    super.layout()
    syncMaterialSurface()
    guard isLoading else { return }
    let size = PaxTheme.Control.navigationIcon
    let textWidth = (title as NSString).size(
      withAttributes: [.font: font ?? PaxTheme.Typography.caption()]).width
    let disclosure = showsDisclosure ? size + PaxTheme.Spacing.xs : 0
    activity.frame = NSRect(
      x: (bounds.width - textWidth - size - PaxTheme.Spacing.xs - disclosure) / 2,
      y: (bounds.height - size) / 2, width: size, height: size)
    activity.tintColor = style == .primary ? PaxTheme.Color.onSolid : PaxTheme.Color.accent
  }
  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }
  public override func mouseEntered(with event: NSEvent) {
    hovered = true
    glassForeground?.needsDisplay = true
    needsDisplay = true
  }
  public override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      PaxMotion.animatePress(self, pressed: isHighlighted)
      glassForeground?.needsDisplay = true
    }
  }
  public override func mouseExited(with event: NSEvent) {
    hovered = false
    glassForeground?.needsDisplay = true
    needsDisplay = true
  }
  private func syncMaterialSurface() {
    guard usesGlassMaterial else {
      glassSurface?.isHidden = true
      return
    }
    let c = PaxTheme.Routes.self
    let radius = isCapsule ? max(1, bounds.height / 2) : c.controlRadius
    let surface: PaxMaterialSurface
    if let existing = glassSurface {
      surface = existing
    } else {
      let created = PaxMaterialSurface(
        style: .regular,
        cornerRadius: radius,
        interactive: true,
        role: .floatingControl)
      created.passesThroughHits = true
      let fg = PaxRouteButtonForeground(owner: self)
      created.contentView = fg
      addSubview(created, positioned: .below, relativeTo: activity)
      glassSurface = created
      glassForeground = fg
      surface = created
    }
    surface.isHidden = false
    surface.frame = bounds
    surface.cornerRadius = radius
    surface.tintColor = (style == .primary && isEnabled) ? c.selectedBlue : nil
    glassForeground?.needsDisplay = true
  }
  fileprivate func drawForeground(in rect: NSRect) {
    let c = PaxTheme.Routes.self
    let color: NSColor
    if style == .primary {
      color = isEnabled ? c.card : PaxTheme.Color.textDisabled
    } else if hovered || isHighlighted, isEnabled {
      color = c.selectedBlue
    } else {
      color = contentTintColor ?? c.text
    }
    let alpha: CGFloat = isEnabled ? 1 : (style == .primary ? 0.65 : 0.45)
    let font = font ?? PaxTheme.Typography.caption()
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: color.withAlphaComponent(alpha),
    ]
    let textSize = (title as NSString).size(withAttributes: attrs)
    let glyph =
      imagePosition == .imageOnly
      ? PaxTheme.Control.navigationIcon
      : image == nil && !isLoading ? 0 : PaxTheme.Control.navigationIcon + PaxTheme.Spacing.xs
    let textWidth = imagePosition == .imageOnly ? 0 : textSize.width
    let disclosure = showsDisclosure ? PaxTheme.Control.navigationIcon + PaxTheme.Spacing.xs : 0
    let x = (rect.width - textWidth - glyph - disclosure) / 2
    if let image, !isLoading {
      PaxRouteDrawing.icon(
        image,
        in: NSRect(
          x: x, y: (rect.height - PaxTheme.Control.navigationIcon) / 2,
          width: PaxTheme.Control.navigationIcon, height: PaxTheme.Control.navigationIcon),
        color: color.withAlphaComponent(alpha))
    }
    if showsDisclosure,
      let chevron = PaxRouteIcon.image("chevron.down", size: PaxTheme.Control.navigationIcon)
    {
      PaxRouteDrawing.icon(
        chevron,
        in: NSRect(
          x: x + textWidth + glyph + PaxTheme.Spacing.xs,
          y: (rect.height - PaxTheme.Control.navigationIcon) / 2,
          width: PaxTheme.Control.navigationIcon, height: PaxTheme.Control.navigationIcon),
        color: color.withAlphaComponent(alpha))
    }
    if imagePosition != .imageOnly {
      (title as NSString).draw(
        at: NSPoint(x: x + glyph, y: (rect.height - textSize.height) / 2), withAttributes: attrs)
    }
  }
  public override func draw(_ dirtyRect: NSRect) {
    if usesGlassMaterial {
      syncMaterialSurface()
      return
    }
    let c = PaxTheme.Routes.self
    let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
    let radius = isCapsule ? rect.height / 2 : c.controlRadius
    let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    if style != .quiet {
      if style == .primary {
        let fill = isEnabled ? c.selectedBlue : PaxTheme.Color.control
        if isEnabled {
          NSGraphicsContext.saveGraphicsState()
          let shadow = NSShadow()
          shadow.shadowColor = PaxTheme.Color.shadow.withAlphaComponent(0.04)
          shadow.shadowBlurRadius = c.tagShadowBlur
          shadow.shadowOffset = PaxTheme.Shadow.cardOffset
          shadow.set()
          fill.setFill()
          shape.fill()
          NSGraphicsContext.restoreGraphicsState()
        } else {
          fill.setFill()
          shape.fill()
          c.line.setStroke()
          shape.lineWidth = PaxTheme.Layout.cardBorder
          shape.stroke()
        }
      } else {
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
    }
    drawForeground(in: bounds)
  }
}

private final class PaxRouteButtonForeground: NSView {
  private weak var owner: PaxRouteButton?
  init(owner: PaxRouteButton) {
    self.owner = owner
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    owner?.drawForeground(in: bounds)
  }
}
