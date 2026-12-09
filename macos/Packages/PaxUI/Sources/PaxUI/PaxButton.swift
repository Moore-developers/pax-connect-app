import AppKit

/// 工作台统一按钮：保留 NSButton 的键盘、动作与可访问性，按 macOS 版本自动适配材质档位：
/// - macOS 26/27（开启透明）：Tier 2 原生 `PaxMaterialSurface`（`NSGlassEffectView` + 27 交互折射），与 `PaxRouteButton` 视觉完全统一；
/// - macOS 15 Sequoia 或开启降低透明度：自动回落为高对比实底细描边样式。
public final class PaxButton: NSButton {
  public enum Style: Sendable { case prominent, secondary, ghost, material, materialProminent }
  public private(set) var style: Style
  private var hovered = false
  private var glassSurface: PaxMaterialSurface?
  private var glassForeground: PaxButtonForeground?
  private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?

  private var isProminent: Bool { style == .prominent || style == .materialProminent }
  private var isCapsuleShape: Bool { style == .material || style == .materialProminent }
  private var usesGlassMaterial: Bool {
    style != .ghost
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      && PaxMaterialTier.current != .sequoia15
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

  public init(_ style: Style, title: String, target: AnyObject? = nil, action: Selector? = nil) {
    self.style = style
    super.init(frame: .zero)
    focusRingType = .none
    isBordered = false
    bezelStyle = .rounded
    self.title = title
    self.target = target
    self.action = action
    font = PaxTheme.Typography.label(size: PaxTheme.Routes.bodyFont, weight: .medium)
    apply(style: style)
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

  public func apply(style: Style, title: String? = nil) {
    self.style = style
    if let title { self.title = title }
    isBordered = false
    setAccessibilityLabel(self.title)
    syncMaterialSurface()
    glassForeground?.needsDisplay = true
    needsDisplay = true
    invalidateIntrinsicContentSize()
  }

  public override var intrinsicContentSize: NSSize {
    let attrs: [NSAttributedString.Key: Any] = [.font: font ?? PaxTheme.Typography.label()]
    let textWidth = ceil((title as NSString).size(withAttributes: attrs).width)
    return NSSize(
      width: textWidth + PaxTheme.Routes.controlInset * 2 + 4,
      height: PaxTheme.Control.height)
  }

  public override func layout() {
    super.layout()
    syncMaterialSurface()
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
      needsDisplay = true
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
    let radius = isCapsuleShape ? max(1, bounds.height / 2) : PaxTheme.Routes.controlRadius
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
      let fg = PaxButtonForeground(owner: self)
      created.contentView = fg
      addSubview(created)
      glassSurface = created
      glassForeground = fg
      surface = created
    }
    surface.isHidden = false
    surface.frame = bounds
    surface.cornerRadius = radius
    surface.tintColor = (isProminent && isEnabled) ? PaxTheme.Routes.selectedBlue : nil
    glassForeground?.needsDisplay = true
  }

  fileprivate func drawForeground(in rect: NSRect) {
    let c = PaxTheme.Routes.self
    let baseColor: NSColor
    if isProminent {
      baseColor = isEnabled ? PaxTheme.Color.onSolid : PaxTheme.Color.textDisabled
    } else if hovered || isHighlighted, isEnabled {
      baseColor = c.selectedBlue
    } else {
      baseColor = isEnabled ? c.text : PaxTheme.Color.textDisabled
    }
    let alpha: CGFloat = isEnabled ? 1 : 0.65
    let labelFont = font ?? PaxTheme.Typography.label(size: c.bodyFont, weight: .medium)
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.lineBreakMode = .byTruncatingTail
    let attrs: [NSAttributedString.Key: Any] = [
      .font: labelFont,
      .foregroundColor: baseColor.withAlphaComponent(alpha),
      .paragraphStyle: paragraph,
    ]
    let textSize = (title as NSString).size(withAttributes: attrs)
    let textRect = NSRect(
      x: PaxTheme.Routes.controlInset,
      y: (rect.height - textSize.height) / 2,
      width: max(0, rect.width - PaxTheme.Routes.controlInset * 2),
      height: textSize.height)
    (title as NSString).draw(in: textRect, withAttributes: attrs)
  }

  public override func draw(_ dirtyRect: NSRect) {
    if usesGlassMaterial {
      syncMaterialSurface()
      return
    }
    let c = PaxTheme.Routes.self
    let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
    let radius = isCapsuleShape ? max(1, rect.height / 2) : c.controlRadius
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    if style != .ghost || hovered || isHighlighted {
      if isProminent {
        let fill = isEnabled ? c.selectedBlue : PaxTheme.Color.control
        fill.setFill()
        path.fill()
        if !isEnabled {
          c.line.setStroke()
          path.lineWidth = PaxTheme.Layout.cardBorder
          path.stroke()
        }
      } else {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = PaxTheme.Color.shadow.withAlphaComponent(0.04)
        shadow.shadowBlurRadius = c.tagShadowBlur
        shadow.shadowOffset = PaxTheme.Shadow.cardOffset
        shadow.set()
        c.card.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: c.card, ending: c.canvas)?.draw(in: path, angle: 90)
        c.line.setStroke()
        path.lineWidth = PaxTheme.Layout.cardBorder
        path.stroke()
      }
      if isHighlighted && isEnabled {
        PaxTheme.Color.text.withAlphaComponent(0.06).setFill()
        path.fill()
      }
    }
    drawForeground(in: bounds)
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    syncMaterialSurface()
    glassForeground?.needsDisplay = true
    needsDisplay = true
  }
}

private final class PaxButtonForeground: NSView {
  private weak var owner: PaxButton?
  init(owner: PaxButton) {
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
