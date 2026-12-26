import AppKit

/// 实底内容卡片；内边距只由本视图应用一次，替换内容时释放旧约束。
public class PaxCard: NSView {
  public enum Style { case standard, routeUsage, routesSection, routesList, inset, currentRoute }
  public var clipsContent = false {
    didSet {
      guard clipsContent != oldValue else { return }
      let clipped = clipsContent || style == .routesList
      clipsToBounds = clipped
      layer?.masksToBounds = clipped
      needsLayout = true
    }
  }
  private let style: Style
  private var lastShadowBounds = NSRect.zero
  private let highlight = PaxInnerHighlight()
  private let topAccentLayer = CALayer()
  private let insets: NSEdgeInsets
  private var contentConstraints: [NSLayoutConstraint] = []
  /// Optional 3pt top semantic color bar (Style C inspection passport card).
  public var accentTopEdge: NSColor? {
    didSet {
      if accentTopEdge != nil { clipsContent = true }
      refreshSurface()
      needsLayout = true
    }
  }
  public var contentView: NSView? {
    didSet {
      NSLayoutConstraint.deactivate(contentConstraints)
      oldValue?.removeFromSuperview()
      contentConstraints = []
      guard let contentView else { return }
      addSubview(contentView)
      contentView.translatesAutoresizingMaskIntoConstraints = false
      contentConstraints = [
        contentView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
        contentView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
        contentView.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
        contentView.bottomAnchor.constraint(
          lessThanOrEqualTo: bottomAnchor, constant: -insets.bottom),
      ]
      NSLayoutConstraint.activate(contentConstraints)
    }
  }

  public init(
    insets: NSEdgeInsets? = nil,
    style: Style = .standard
  ) {
    self.style = style
    self.insets =
      insets
      ?? (style == .routesSection
        ? NSEdgeInsets(
          top: PaxTheme.Routes.sectionTop, left: PaxTheme.Routes.sectionInset,
          bottom: PaxTheme.Routes.sectionTop, right: PaxTheme.Routes.sectionInset)
        : NSEdgeInsets(
          top: PaxTheme.Spacing.card, left: PaxTheme.Spacing.card,
          bottom: PaxTheme.Spacing.card, right: PaxTheme.Spacing.card))
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerCurve = .continuous
    clipsToBounds = style == .routesList
    layer?.masksToBounds = style == .routesList
    addSubview(highlight)
    topAccentLayer.isHidden = true
    topAccentLayer.zPosition = 200
    layer?.addSublayer(topAccentLayer)
    refreshSurface()
  }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  private func refreshSurface() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let surface: NSColor
      let border: NSColor
      switch style {
      case .standard: (surface, border) = (PaxTheme.Color.card, PaxTheme.Color.cardBorder)
      case .routeUsage:
        (surface, border) = (PaxTheme.UsageReadout.surface, PaxTheme.UsageReadout.border)
      case .currentRoute:
        (surface, border) = (PaxTheme.CurrentRoute.surface, PaxTheme.CurrentRoute.line)
      case .inset: (surface, border) = (PaxTheme.Routes.canvas, PaxTheme.Routes.edge)
      case .routesSection, .routesList:
        (surface, border) = (PaxTheme.Routes.card, PaxTheme.Routes.edge)
      }
      layer?.backgroundColor = surface.cgColor
      layer?.borderColor = border.cgColor
      layer?.borderWidth =
        style == .inset
        ? 0
        : NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
          ? 1 : PaxTheme.Layout.cardBorder
      layer?.cornerRadius =
        style == .currentRoute
        ? PaxTheme.CurrentRoute.radius
        : style == .inset
          ? PaxTheme.Radius.control
          : style == .standard || style == .routeUsage
            ? PaxTheme.Radius.card
            : style == .routesList ? PaxTheme.Routes.tableRadius : PaxTheme.Routes.sectionRadius
      layer?.shadowColor = PaxTheme.Color.shadow.cgColor
      layer?.shadowOpacity = style == .inset ? 0 : Float(PaxTheme.Shadow.cardOpacity)
      layer?.shadowRadius = PaxTheme.Shadow.cardRadius
      layer?.shadowOffset = PaxTheme.Shadow.cardOffset
      if let accent = accentTopEdge {
        topAccentLayer.isHidden = false
        topAccentLayer.backgroundColor = accent.cgColor
      } else {
        topAccentLayer.isHidden = true
      }
    }
  }
  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshSurface()
  }
  public override func layout() {
    super.layout()
    highlight.isHidden = style == .routesList || style == .inset || style == .routeUsage
    if lastShadowBounds != bounds {
      lastShadowBounds = bounds
      let radius = layer?.cornerRadius ?? PaxTheme.Radius.card
      layer?.shadowPath = CGPath(
        roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
    if highlight.frame != bounds { highlight.frame = bounds }
    if accentTopEdge != nil {
      let h = PaxTheme.NetworkDiagnostics.passportAccentHeight
      let y = isFlipped ? 0 : bounds.height - h
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      topAccentLayer.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
      CATransaction.commit()
    }
  }
  public override func updateLayer() { refreshSurface() }
}
