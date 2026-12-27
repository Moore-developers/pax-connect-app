import AppKit

/// Small native buttons for dense tables, card actions, and anchored pickers.
/// Uses NSButton events and accessibility; no product state enters the component.
public final class PaxCompactButton: NSButton {
  public enum Style { case text, bordered, selected, primary }
  public var compactStyle: Style = .bordered {
    didSet {
      syncMaterialSurface()
      needsDisplay = true
      invalidateIntrinsicContentSize()
    }
  }
  public override var title: String {
    didSet {
      invalidateIntrinsicContentSize()
      invalidateEnclosingMaterialSurface()
      materialForeground?.needsDisplay = true
      needsDisplay = true
    }
  }
  public override var isEnabled: Bool {
    didSet {
      materialForeground?.needsDisplay = true
      needsDisplay = true
    }
  }
  /// Larger capsule shape (see `PaxCompactButton+Capsule`) for a page's own actions; the default
  /// compact rectangle stays for dense tables and anchored pickers.
  public var capsule = false {
    didSet {
      syncMaterialSurface()
      invalidateIntrinsicContentSize()
    }
  }
  /// Text-style buttons stay plain links even when their page asks for capsules.
  var usesCapsule: Bool { capsule && compactStyle != .text }
  /// Capsule height; compact columns (e.g. a table's action column) can ask for a smaller one.
  public var capsuleHeight: CGFloat = 40 {
    didSet {
      syncMaterialSurface()
      invalidateIntrinsicContentSize()
    }
  }
  /// Base colour of the capsule; nil follows the style (primary → blue, others → light).
  public var capsuleTone: CapsuleTone? {
    didSet {
      syncMaterialSurface()
      needsDisplay = true
    }
  }
  var materialSurface: PaxMaterialSurface?
  var materialForeground: NSView?
  var usesTier2Material: Bool {
    !isTransparent && !suppressesBackground && compactStyle != .text
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      && PaxMaterialTier.current != .sequoia15
  }
  public var leadingAligned = false
  public var destructive = false
  /// 嵌入 `PaxMaterialSurface` 时抑制自绘底色与边框，只保留清晰图标与文字。
  public var suppressesBackground = false {
    didSet {
      syncMaterialSurface()
      needsDisplay = true
    }
  }
  public var trailingGlyph: String? {
    didSet {
      materialForeground?.needsDisplay = true
      needsDisplay = true
    }
  }
  /// Optional symbol at the trailing edge, centered by its image bounds.
  public var trailingImage: NSImage? {
    didSet {
      materialForeground?.needsDisplay = true
      needsDisplay = true
      invalidateIntrinsicContentSize()
    }
  }
  public override init(frame: NSRect) {
    super.init(frame: frame)
    isBordered = false
    bezelStyle = .rounded
    font = PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyFont)
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  }
  public convenience init(
    _ title: String, style: Style = .bordered, target: AnyObject?, action: Selector?
  ) {
    self.init(frame: .zero)
    self.title = title
    compactStyle = style
    self.target = target
    self.action = action
    setAccessibilityLabel(title)
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  /// The button draws its whole frame; the rounded bezel's default insets would make layout size
  /// and drawn size differ (a 32pt constraint drew 35pt).
  public override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
  public override var intrinsicContentSize: NSSize {
    if usesCapsule { return capsuleSize }
    let attrs: [NSAttributedString.Key: Any] = [.font: font ?? PaxTheme.Typography.caption()]
    let width = ceil((title as NSString).size(withAttributes: attrs).width)
    return NSSize(
      width: width + PaxTheme.Spacing.regular + PaxTheme.Spacing.tight
        + trailingWidth(attrs)
        + (image == nil ? 0 : PaxTheme.Dashboard.iconGlyph + PaxTheme.Spacing.xs),
      height: PaxTheme.Control.compactHeight)
  }

  private func invalidateEnclosingMaterialSurface() {
    var cursor = superview
    while let view = cursor {
      if let surface = view as? PaxMaterialSurface {
        surface.invalidateIntrinsicContentSize()
        return
      }
      cursor = view.superview
    }
  }

  func trailingWidth(_ attrs: [NSAttributedString.Key: Any]) -> CGFloat {
    trailingImage.map { $0.size.width + PaxTheme.Spacing.tight }
      ?? trailingGlyph.map {
        ($0 as NSString).size(withAttributes: attrs).width + PaxTheme.Spacing.tight
      } ?? 0
  }

  public override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue, compactStyle != .text else { return }
      PaxMotion.animatePress(self, pressed: isHighlighted)
    }
  }
  public override func layout() {
    super.layout()
    syncMaterialSurface()
  }

  public override func draw(_ dirtyRect: NSRect) {
    if usesTier2Material {
      syncMaterialSurface()
      return
    }
    if usesCapsule, !isTransparent {
      drawCapsule()
      return
    }
    if isTransparent {
      if window?.firstResponder === self {
        PaxTheme.Routes.blue.setStroke()
        let path = NSBezierPath(
          roundedRect: bounds.insetBy(
            dx: PaxTheme.Control.focusRingInset, dy: PaxTheme.Control.focusRingInset),
          xRadius: PaxTheme.Radius.control,
          yRadius: PaxTheme.Radius.control)
        path.lineWidth = PaxTheme.Control.focusRingWidth
        path.stroke()
      }
      return
    }
    let rect = bounds.insetBy(
      dx: PaxTheme.Layout.cardBorder / 2, dy: PaxTheme.Layout.cardBorder / 2)
    let path = NSBezierPath(
      roundedRect: rect, xRadius: PaxTheme.Radius.control,
      yRadius: PaxTheme.Radius.control)
    if !suppressesBackground, compactStyle != .text {
      (compactStyle == .primary
        ? PaxTheme.Routes.blue
        : compactStyle == .selected ? PaxTheme.Routes.menuFill : PaxTheme.Color.control).setFill()
      path.fill()
      if compactStyle == .bordered {
        PaxTheme.Color.cardBorder.setStroke()
        path.lineWidth = PaxTheme.Layout.cardBorder
        path.stroke()
      }
    }
    if isHighlighted {
      PaxTheme.Color.text.withAlphaComponent(PaxTheme.Color.noticeFillOpacity).setFill()
      path.fill()
    }
    drawCompactForeground(in: bounds, onGlass: false)
  }

  func drawCompactForeground(in rect: NSRect, onGlass: Bool) {
    let color =
      !isEnabled
      ? PaxTheme.Color.textDisabled
      : compactStyle == .primary || (onGlass && compactStyle == .selected)
        ? PaxTheme.Color.selectedText
        : destructive
          ? PaxTheme.Color.error
          : compactStyle == .text || compactStyle == .selected
            ? PaxTheme.Routes.blue : PaxTheme.Color.text
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font ?? PaxTheme.Typography.caption(), .foregroundColor: color,
    ]
    let size = (title as NSString).size(withAttributes: attrs)
    let glyph = image == nil ? 0 : PaxTheme.Dashboard.iconGlyph + PaxTheme.Spacing.xs
    let tail = trailingWidth(attrs)
    let x =
      leadingAligned
      ? PaxTheme.Spacing.tight
      : max(PaxTheme.Spacing.xs, (rect.width - size.width - glyph - tail) / 2)
    if let image {
      image.draw(
        in: NSRect(
          x: x, y: (rect.height - PaxTheme.Dashboard.iconGlyph) / 2,
          width: PaxTheme.Dashboard.iconGlyph, height: PaxTheme.Dashboard.iconGlyph),
        from: .zero, operation: .sourceOver,
        fraction: isEnabled ? 1 : PaxTheme.Control.disabledOpacity,
        respectFlipped: true, hints: nil)
    }
    if let trailingImage {
      drawTrailingImage(
        trailingImage, color: color,
        rect: NSRect(
          x: rect.maxX - PaxTheme.Spacing.tight - trailingImage.size.width,
          y: rect.midY - trailingImage.size.height / 2,
          width: trailingImage.size.width, height: trailingImage.size.height))
    } else if let trailingGlyph {
      let glyphSize = (trailingGlyph as NSString).size(withAttributes: attrs)
      (trailingGlyph as NSString).draw(
        at: .init(
          x: rect.width - glyphSize.width - PaxTheme.Spacing.tight,
          y: (rect.height - glyphSize.height) / 2), withAttributes: attrs)
    }
    let textRect = NSRect(
      x: x + glyph, y: (rect.height - size.height) / 2,
      width: max(
        0,
        rect.width - x - glyph
          - (tail == 0 ? PaxTheme.Spacing.xs : tail + PaxTheme.Spacing.tight)),
      height: size.height)
    // A button title is one line; rectangle drawing can wrap dates at punctuation.
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: textRect).addClip()
    (title as NSString).draw(at: textRect.origin, withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
  }

  func drawTrailingImage(_ image: NSImage, color: NSColor, rect: NSRect) {
    let tinted =
      image.withSymbolConfiguration(.init(paletteColors: [color]))
      ?? (image.isTemplate ? PaxIcon.tinted(image, color: color) : image)
    tinted.draw(
      in: rect, from: .zero, operation: .sourceOver,
      fraction: isEnabled ? 1 : PaxTheme.Control.disabledOpacity,
      respectFlipped: true, hints: nil)
  }
}
