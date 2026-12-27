import AppKit

extension PaxTheme.Dashboard {
  static func readoutFont(size: CGFloat = 13, bold: Bool = false) -> NSFont {
    NSFont(name: bold ? "Menlo-Bold" : "Menlo-Regular", size: size)
      ?? .monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
  }
}

/// 卡片标题的统一白色图标座。Dashboard 与组件目录共享尺寸和颜色。
public final class PaxIconTile: NSView {
  private let image: NSImageView
  public init(_ symbol: String) {
    image = PaxIcon.view(symbol, size: PaxTheme.Dashboard.iconGlyph, weight: .light)
    super.init(frame: .zero)
    wantsLayer = true
    image.contentTintColor = PaxTheme.DashboardColor.icon
    addSubview(image)
    setAccessibilityElement(false)
  }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override func layout() {
    super.layout()
    image.frame = bounds.insetBy(
      dx: (bounds.width - PaxTheme.Dashboard.iconGlyph) / 2,
      dy: (bounds.height - PaxTheme.Dashboard.iconGlyph) / 2)
    layer?.backgroundColor = PaxTheme.Color.control.cgColor
    layer?.cornerRadius = PaxTheme.Dashboard.iconRadius
    layer?.borderWidth = PaxTheme.Layout.cardBorder
    layer?.borderColor = PaxTheme.DashboardColor.iconBorder.cgColor
  }
}

public final class PaxCardHeading: NSView {
  private let icon: PaxIconTile
  private let title: NSTextField
  private let detail: NSTextField
  public var titleFont: NSFont {
    get { title.font ?? PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyTitle) }
    set {
      title.font = newValue
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }
  public var text: String {
    get { title.stringValue }
    set {
      title.stringValue = newValue
      title.toolTip = newValue
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }
  public var trailing: String {
    get { detail.stringValue }
    set {
      detail.stringValue = newValue
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }
  public override var isFlipped: Bool { true }
  public override var intrinsicContentSize: NSSize {
    let d = PaxTheme.Dashboard.self
    let titleW =
      ceil((title.stringValue as NSString).size(withAttributes: [.font: titleFont]).width) + 6
    let detailW =
      detail.stringValue.isEmpty
      ? 0 : ceil(detail.intrinsicContentSize.width) + PaxTheme.Spacing.xs + d.titleGap
    return NSSize(width: d.icon + d.titleGap + titleW + detailW, height: d.icon)
  }
  public init(_ text: String, symbol: String, trailing: String = "") {
    icon = PaxIconTile(symbol)
    title = PaxText.label(
      text, font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyTitle, weight: .medium))
    detail = PaxText.label(
      trailing, font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.captionFont),
      secondary: true)
    super.init(frame: .zero)
    title.lineBreakMode = .byTruncatingTail
    for v in [icon, title, detail] { addSubview(v) }
  }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override func layout() {
    super.layout()
    let d = PaxTheme.Dashboard.self
    icon.frame = NSRect(x: 0, y: 0, width: d.icon, height: d.icon)
    let detailSize = detail.intrinsicContentSize
    let detailWidth = detail.stringValue.isEmpty ? 0 : ceil(detailSize.width) + PaxTheme.Spacing.xs
    let reserve = detailWidth > 0 ? detailWidth + d.titleGap : 0
    title.frame = NSRect(
      x: d.icon + d.titleGap, y: (d.icon - title.intrinsicContentSize.height) / 2,
      width: max(1, bounds.width - d.icon - d.titleGap - reserve),
      height: title.intrinsicContentSize.height)
    detail.frame = NSRect(
      x: bounds.width - detailWidth, y: (d.icon - detailSize.height) / 2,
      width: detailWidth, height: detailSize.height)
  }
}

/// 胶囊 / 小方标签；文字由调用方提供，不认识协议或分流模型。
public final class PaxTag: NSView {
  public enum Style { case capsule, subtle, proxy, direct, currentRoute }
  public var text: String {
    didSet {
      guard text != oldValue else { return }
      invalidateIntrinsicContentSize()
      needsDisplay = true
    }
  }
  public var font = PaxTheme.Typography.label(size: PaxTheme.Dashboard.captionFont) {
    didSet {
      guard font != oldValue else { return }
      invalidateIntrinsicContentSize()
      needsDisplay = true
    }
  }
  private let style: Style
  public init(_ text: String, style: Style = .capsule) {
    self.text = text
    self.style = style
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
  }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override var isFlipped: Bool { true }
  public override var intrinsicContentSize: NSSize {
    return NSSize(
      width: (text as NSString).size(withAttributes: [.font: font]).width + PaxTheme.RTT
        .badgePadding * 2, height: PaxTheme.Dashboard.tableBadgeHeight)
  }
  public override func draw(_ dirtyRect: NSRect) {
    let radius =
      (style == .capsule || style == .currentRoute)
      ? bounds.height / 2 : PaxTheme.RTT.badgeSmallRadius
    let path = NSBezierPath(
      roundedRect: bounds.insetBy(
        dx: PaxTheme.Layout.cardBorder / 2, dy: PaxTheme.Layout.cardBorder / 2), xRadius: radius,
      yRadius: radius)
    let fill: NSColor? =
      style == .currentRoute
      ? PaxTheme.CurrentRoute.greenFill
      : style == .subtle
        ? PaxTheme.Color.navigationHover
        : style == .proxy
          ? PaxTheme.DashboardColor.proxyFill
          : style == .direct ? PaxTheme.DashboardColor.directFill : nil
    if let fill {
      fill.setFill()
      path.fill()
    }
    if style == .capsule {
      PaxTheme.Color.cardBorder.setStroke()
      path.lineWidth = PaxTheme.Layout.cardBorder
      path.stroke()
    }
    let color =
      style == .currentRoute
      ? PaxTheme.CurrentRoute.ink
      : style == .proxy
        ? PaxTheme.DashboardColor.proxyText
        : style == .direct ? PaxTheme.DashboardColor.directText : PaxTheme.Color.textSecondary
    let size = (text as NSString).size(withAttributes: [.font: font])
    (text as NSString).draw(
      at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
      withAttributes: [.font: font, .foregroundColor: color])
    setAccessibilityLabel(text)
  }
}

/// 窗口内复用的轻量浮层气泡；单实例跨版本材质（26/27 Liquid Glass，15 原生 popover vibrancy），
/// 零子窗口操作与零子视图销毁，满足 120fps ProMotion 跟手。
@MainActor
private final class PaxOverlayTooltipView: NSView {
  private let surface = PaxMaterialSurface(
    style: .regular, cornerRadius: 10, interactive: false, role: .tooltip)
  let contentHost: NSView = {
    let view = FlippedHostView()
    return view
  }()
  private var lastShadowSize = NSSize.zero
  override var isFlipped: Bool { true }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    isHidden = true
    layer?.zPosition = 9999
    layer?.cornerRadius = 10
    layer?.cornerCurve = .continuous
    layer?.shadowOpacity = 0.16
    layer?.shadowRadius = 10
    layer?.shadowOffset = CGSize(width: 0, height: -3)
    surface.contentView = contentHost
    surface.translatesAutoresizingMaskIntoConstraints = false
    addSubview(surface)
    NSLayoutConstraint.activate([
      surface.leadingAnchor.constraint(equalTo: leadingAnchor),
      surface.trailingAnchor.constraint(equalTo: trailingAnchor),
      surface.topAnchor.constraint(equalTo: topAnchor),
      surface.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    setAccessibilityElement(false)
    refreshAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }
  func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.shadowColor = PaxTheme.Color.shadow.cgColor
    }
  }
  func updateShadowPathIfNeeded() {
    guard bounds.size != lastShadowSize else { return }
    lastShadowSize = bounds.size
    layer?.shadowPath = CGPath(
      roundedRect: bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)
  }
}

private final class FlippedHostView: NSView {
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 一个工作台会话共用一个窗口内浮层读数面板；owner限制旧图表不能关闭新图表的读数。
@MainActor
public final class PaxChartTooltipCoordinator {
  private let bubble = PaxOverlayTooltipView()
  private var labelPool: [NSTextField] = []
  private weak var owner: NSView?
  private var onDismiss: (() -> Void)?
  private var lastText = ""
  private var lastAnchor = NSRect.zero
  private var lastSize = NSSize.zero
  private var structuredContent: PaxChartStructuredReadout?
  private weak var scrollingWindow: NSWindow?
  private var inputMonitor: Any?
  private nonisolated(unsafe) var dismissObserver: NSObjectProtocol?
  public init() {
    inputMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.scrollWheel, .mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown]
    ) { [weak self] event in
      self?.handleInput(event)
      return event
    }
    dismissObserver = NotificationCenter.default.addObserver(
      forName: .paxDismissTransientOverlays, object: nil, queue: .main
    ) { [weak self] note in
      let targetWindow = note.object as? NSWindow
      MainActor.assumeIsolated {
        guard let self else { return }
        if targetWindow == nil || self.owner?.window === targetWindow
          || self.bubble.window === targetWindow
        {
          self.close()
        }
      }
    }
  }
  isolated deinit {
    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    if let dismissObserver { NotificationCenter.default.removeObserver(dismissObserver) }
  }

  /// Resume on deliberate pointer/keyboard input, not synthesized tracking-area entry.
  /// This also covers legacy wheels without gesture phases and trackpad momentum.
  private func handleInput(_ event: NSEvent) {
    guard let window = event.window else { return }
    if event.type == .scrollWheel {
      guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
      guard scrollingWindow !== window else { return }
      scrollingWindow = window
      if owner?.window === window {
        // Hide only the readout. Keep the owner and its selection/pin dismissal callback.
        bubble.isHidden = true
      }
    } else if scrollingWindow === window {
      scrollingWindow = nil
    }
  }

  func isShowing(from host: NSView) -> Bool { owner === host && !bubble.isHidden }

  func suppressesHover(in host: NSView) -> Bool {
    guard let scrollingWindow else { return false }
    return host.window === scrollingWindow
  }

  private func mountAndPosition(relativeTo anchor: NSRect, of host: NSView, size: NSSize) {
    guard let root = host.window?.contentView else { return }
    if bubble.superview !== root {
      bubble.removeFromSuperview()
      root.addSubview(bubble, positioned: .above, relativeTo: nil)
      bubble.refreshAppearance()
    }
    let anchorInRoot = host.convert(anchor, to: root)
    let margin: CGFloat = 8
    let gap: CGFloat = 6
    let bounds = root.bounds
    let rawX = anchorInRoot.midX - size.width / 2
    let x = max(bounds.minX + margin, min(bounds.maxX - margin - size.width, rawX))
    let y: CGFloat
    if root.isFlipped {
      let above = anchorInRoot.minY - size.height - gap
      let below = anchorInRoot.maxY + gap
      if above >= bounds.minY + margin {
        y = above
      } else {
        y = min(bounds.maxY - margin - size.height, below)
      }
    } else {
      let above = anchorInRoot.maxY + gap
      let below = anchorInRoot.minY - size.height - gap
      if above + size.height <= bounds.maxY - margin {
        y = above
      } else {
        y = max(bounds.minY + margin, below)
      }
    }
    let wasHidden = bubble.isHidden
    let oldPos = bubble.layer?.presentation()?.position ?? bubble.layer?.position
    let nextFrame = NSRect(origin: NSPoint(x: round(x), y: round(y)), size: size)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    bubble.frame = nextFrame
    bubble.updateShadowPathIfNeeded()
    bubble.isHidden = false
    bubble.layer?.opacity = 1
    CATransaction.commit()
    if let layer = bubble.layer {
      if wasHidden {
        PaxMotion.animateLayer(
          layer, keyPath: "opacity", from: Float(0), to: Float(1), preset: .snappy,
          key: "pax.tooltip.opacity")
        let cx = nextFrame.width / 2
        let cy = nextFrame.height / 2
        var fromT = CATransform3DMakeTranslation(cx, cy, 0)
        fromT = CATransform3DScale(fromT, 0.96, 0.96, 1)
        fromT = CATransform3DTranslate(fromT, -cx, -cy, 0)
        PaxMotion.animateLayer(
          layer, keyPath: "transform", from: fromT, to: CATransform3DIdentity, preset: .snappy,
          key: "pax.tooltip.scale")
      } else if let oldPos, oldPos != layer.position {
        PaxMotion.animateLayer(
          layer, keyPath: "position", from: oldPos, to: layer.position, preset: .glide,
          key: "pax.tooltip.glide")
      }
    }
  }

  func show(
    _ text: String, from host: NSView, anchor: NSRect? = nil, onDismiss: (() -> Void)? = nil
  ) {
    guard !suppressesHover(in: host),
      PaxTransientOverlayGuard.isAllowedToPresent(from: host)
    else { return }
    guard host.window != nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      close(from: host)
      return
    }
    let target = anchor ?? host.bounds
    if !bubble.isHidden && owner === host && lastText == text && structuredContent == nil {
      if lastAnchor != target {
        lastAnchor = target
        mountAndPosition(relativeTo: target, of: host, size: lastSize)
      }
      return
    }
    if owner !== host { close() }
    owner = host
    self.onDismiss = onDismiss
    lastText = text
    lastAnchor = target
    if let structured = structuredContent {
      structured.isHidden = true
      structuredContent = nil
    }
    let parts = text.components(separatedBy: " · ")
    while labelPool.count < parts.count {
      let label = PaxText.label(
        "",
        font: PaxTheme.Typography.label(
          size: PaxTheme.Dashboard.bodyFont, weight: labelPool.isEmpty ? .regular : .medium),
        secondary: labelPool.isEmpty)
      label.translatesAutoresizingMaskIntoConstraints = true
      bubble.contentHost.addSubview(label)
      labelPool.append(label)
    }
    let paddingX = PaxTheme.Spacing.medium
    let paddingY = PaxTheme.Spacing.tight
    let gap = PaxTheme.Spacing.xs
    var maxWidth: CGFloat = 0
    var totalHeight: CGFloat = 0
    var heights: [CGFloat] = []
    heights.reserveCapacity(parts.count)
    for (index, part) in parts.enumerated() {
      let label = labelPool[index]
      label.isHidden = false
      if label.stringValue != part { label.stringValue = part }
      let measured = label.intrinsicContentSize
      maxWidth = max(maxWidth, measured.width)
      heights.append(measured.height)
      totalHeight += measured.height
    }
    for index in parts.count..<labelPool.count {
      labelPool[index].isHidden = true
    }
    let size = NSSize(
      width: ceil(maxWidth + paddingX * 2),
      height: ceil(totalHeight + gap * CGFloat(max(0, parts.count - 1)) + paddingY * 2))
    lastSize = size
    var y = paddingY
    for (index, height) in heights.enumerated() {
      labelPool[index].frame = NSRect(
        x: paddingX, y: y, width: size.width - paddingX * 2, height: height)
      y += height + gap
    }
    mountAndPosition(relativeTo: target, of: host, size: size)
  }

  /// Structured H1 cards share the same single-overlay ownership and scroll suppression.
  func show(
    _ hover: PaxAnalysisChart.Hover, from host: NSView, anchor: NSRect,
    onDismiss: (() -> Void)? = nil
  ) {
    guard !suppressesHover(in: host),
      PaxTransientOverlayGuard.isAllowedToPresent(from: host)
    else { return }
    let text = hover.accessibilityText
    if !bubble.isHidden && owner === host && lastText == text && structuredContent != nil {
      if lastAnchor != anchor {
        lastAnchor = anchor
        mountAndPosition(relativeTo: anchor, of: host, size: lastSize)
      }
      return
    }
    if owner !== host { close() }
    owner = host
    self.onDismiss = onDismiss
    lastText = text
    lastAnchor = anchor
    for label in labelPool { label.isHidden = true }
    let card: PaxChartStructuredReadout
    if let existing = structuredContent {
      card = existing
      card.isHidden = false
    } else {
      card = PaxChartStructuredReadout()
      bubble.contentHost.addSubview(card)
      structuredContent = card
    }
    card.apply(hover)
    let size = card.frame.size
    lastSize = size
    card.frame = NSRect(origin: .zero, size: size)
    mountAndPosition(relativeTo: anchor, of: host, size: size)
  }
  func close(from host: NSView) {
    guard owner === host else { return }
    close()
  }
  public func close() {
    let dismiss = onDismiss
    onDismiss = nil
    owner = nil
    lastText = ""
    lastAnchor = .zero
    bubble.isHidden = true
    dismiss?()
  }
  var activeOwner: NSView? { owner }
  var readoutSize: NSSize { lastSize }
  var readoutAnchor: NSRect { lastAnchor }

}

/// 卡片内共享的行分隔层；空行不创建假记录，也不参与辅助访问。
final class PaxRowDividers: NSView {
  var positions: [CGFloat] = [] { didSet { if positions != oldValue { needsDisplay = true } } }
  var horizontalInset: CGFloat = 0 {
    didSet { if horizontalInset != oldValue { needsDisplay = true } }
  }
  var header: NSRect? { didSet { if header != oldValue { needsDisplay = true } } }
  private let lines = CAShapeLayer()
  private let headerFill = CAShapeLayer()
  private let headerEdge = CAShapeLayer()
  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.addSublayer(headerFill)
    layer?.addSublayer(lines)
    layer?.addSublayer(headerEdge)
    setAccessibilityElement(false)
  }
  convenience init() { self.init(frame: .zero) }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func layout() {
    super.layout()
    needsDisplay = true
  }
  override func updateLayer() {
    for shape in [lines, headerFill, headerEdge] { shape.frame = bounds }
    let path = CGMutablePath()
    for y in positions {
      path.move(to: CGPoint(x: horizontalInset, y: y))
      path.addLine(to: CGPoint(x: bounds.width - horizontalInset, y: y))
    }
    lines.path = path
    lines.fillColor = nil
    lines.strokeColor = PaxTheme.DashboardColor.divider.cgColor
    lines.lineWidth = PaxTheme.Layout.cardBorder
    if let header {
      headerFill.path = CGPath(rect: header, transform: nil)
      headerFill.fillColor = PaxTheme.Color.control.cgColor
      let edges = CGMutablePath()
      for y in [header.minY, header.maxY] {
        edges.move(to: CGPoint(x: header.minX, y: y))
        edges.addLine(to: CGPoint(x: header.maxX, y: y))
      }
      headerEdge.path = edges
      headerEdge.fillColor = nil
      headerEdge.strokeColor = PaxTheme.DashboardColor.tableEdge.cgColor
      headerEdge.lineWidth = PaxTheme.Layout.cardBorder
    } else {
      headerFill.path = nil
      headerEdge.path = nil
    }
  }
}
