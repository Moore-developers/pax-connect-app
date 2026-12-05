import AppKit

/// Minimal Sentinel route quota readout: one normalized Peak Quota Load percentage,
/// one 75%/100% threshold ruler, and three plain-language window pills.
public final class PaxRouteAlertReadout: NSStackView {
  public enum Tone: Sendable { case healthy, warning, critical, neutral }

  public struct WindowPill {
    public let title, value, help: String
    public let tone: Tone
    public let active: Bool
    public init(title: String, value: String, tone: Tone, active: Bool, help: String) {
      self.title = title
      self.value = value
      self.tone = tone
      self.active = active
      self.help = help
    }
  }

  public struct Focus {
    public let percentage, badge, headline, detail, help: String
    public let fraction: Double
    public let tone: Tone
    public init(
      percentage: String, badge: String, headline: String, detail: String,
      fraction: Double, tone: Tone, help: String
    ) {
      self.percentage = percentage
      self.badge = badge
      self.headline = headline
      self.detail = detail
      self.fraction = fraction
      self.tone = tone
      self.help = help
    }
  }

  private typealias Theme = PaxTheme.UsageReadout
  public var onResize: (() -> Void)?

  public init() {
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = PaxTheme.Spacing.tight
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }

  public func apply(focus: Focus?, pills: [WindowPill], note: String) {
    for child in arrangedSubviews { child.removeFromSuperview() }
    if let focus {
      addFocus(focus)
      if !pills.isEmpty {
        addPillStrip(pills)
      }
      if !note.isEmpty { addLine(caption(note)) }
    } else if !note.isEmpty {
      addLine(caption(note))
    }
    onResize?()
  }

  private func addFocus(_ focus: Focus) {
    let pctLabel = PaxText.label(
      focus.percentage,
      font: PaxTheme.Typography.metric(size: Theme.mainNumber, weight: .semibold))
    pctLabel.textColor = Self.toneInk(focus.tone)

    let badgeView = StatusPillView(text: focus.badge, tone: focus.tone)
    let leftGroup = NSStackView(views: [pctLabel, badgeView])
    leftGroup.orientation = .horizontal
    leftGroup.alignment = .centerY
    leftGroup.spacing = PaxTheme.Spacing.tight

    let headline = PaxText.label(
      focus.headline, font: PaxTheme.Typography.label(size: PaxTheme.Table.font, weight: .medium))
    headline.alignment = .right
    headline.lineBreakMode = .byTruncatingTail
    headline.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let detail = PaxText.label(
      focus.detail, font: PaxTheme.Typography.metric(size: Theme.detailSize))
    detail.textColor = Theme.detailInk
    detail.alignment = .right
    detail.lineBreakMode = .byTruncatingTail

    let rightGroup = NSStackView(views: [headline, detail])
    rightGroup.orientation = .vertical
    rightGroup.alignment = .trailing
    rightGroup.spacing = PaxTheme.Spacing.xs / 2

    let hero = NSStackView(views: [leftGroup, NSView(), rightGroup])
    hero.orientation = .horizontal
    hero.alignment = .centerY
    hero.spacing = PaxTheme.Spacing.tight
    hero.toolTip = focus.help
    addLine(hero)

    let ruler = ThresholdRuler(fraction: focus.fraction, tone: focus.tone)
    addLine(ruler)
    setCustomSpacing(PaxTheme.Spacing.tight, after: ruler)
  }

  private func addPillStrip(_ pills: [WindowPill]) {
    let strip = NSStackView(views: pills.map { WindowPillView(pill: $0) })
    strip.orientation = .horizontal
    strip.distribution = .fillEqually
    strip.alignment = .centerY
    strip.spacing = PaxTheme.Spacing.xs * 1.5
    addLine(strip)
  }

  private func caption(_ text: String) -> NSTextField {
    let field = PaxText.label(
      text, font: PaxTheme.Typography.label(size: Theme.detailSize), wrapping: true)
    field.textColor = Theme.detailInk
    return field
  }

  private func addLine(_ view: NSView) {
    addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
  }

  static func toneInk(_ tone: Tone) -> NSColor {
    switch tone {
    case .healthy: PaxTheme.TrafficDetail.hoverGreenText
    case .warning: PaxTheme.TrafficDetail.hoverAmberText
    case .critical: PaxTheme.TrafficDetail.hoverRedText
    case .neutral: PaxTheme.Color.textSecondary
    }
  }

  static func toneBarInk(_ tone: Tone) -> NSColor {
    switch tone {
    case .healthy: PaxTheme.DashboardColor.green
    case .warning: PaxTheme.DashboardColor.amber
    case .critical: PaxTheme.DashboardColor.red
    case .neutral: PaxTheme.Color.textSecondary
    }
  }

  static func toneFill(_ tone: Tone) -> NSColor {
    switch tone {
    case .healthy: PaxTheme.TrafficDetail.hoverGreenFill
    case .warning: PaxTheme.TrafficDetail.hoverAmberFill
    case .critical: PaxTheme.TrafficDetail.hoverRedFill
    case .neutral: PaxTheme.TrafficDetail.hoverSubtleFill
    }
  }
}

private final class StatusPillView: NSView {
  private let text: String
  private let tone: PaxRouteAlertReadout.Tone
  private let label: NSTextField

  init(text: String, tone: PaxRouteAlertReadout.Tone) {
    self.text = text
    self.tone = tone
    label = PaxText.label(
      text, font: PaxTheme.Typography.label(size: PaxTheme.UsageReadout.detailSize, weight: .medium)
    )
    label.textColor = PaxRouteAlertReadout.toneInk(tone)
    label.alignment = .center
    super.init(frame: .zero)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PaxTheme.Spacing.tight),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PaxTheme.Spacing.tight),
      label.topAnchor.constraint(equalTo: topAnchor, constant: PaxTheme.Spacing.xs / 2 + 1),
      label.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -(PaxTheme.Spacing.xs / 2 + 1)),
    ])
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(text)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func draw(_ dirtyRect: NSRect) {
    let border = PaxTheme.Layout.cardBorder
    let rect = bounds.insetBy(dx: border / 2, dy: border / 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
    PaxRouteAlertReadout.toneFill(tone).setFill()
    path.fill()
    PaxRouteAlertReadout.toneInk(tone).withAlphaComponent(0.32).setStroke()
    path.lineWidth = border
    path.stroke()
  }
}

private final class WindowPillView: NSView {
  private let pill: PaxRouteAlertReadout.WindowPill

  init(pill: PaxRouteAlertReadout.WindowPill) {
    self.pill = pill
    super.init(frame: .zero)
    let title = PaxText.label(
      pill.title,
      font: PaxTheme.Typography.label(
        size: PaxTheme.UsageReadout.detailSize, weight: pill.active ? .semibold : .regular))
    title.textColor =
      pill.active ? PaxRouteAlertReadout.toneInk(pill.tone) : PaxTheme.Color.textSecondary
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let value = PaxText.label(
      pill.value,
      font: PaxTheme.Typography.metric(
        size: PaxTheme.UsageReadout.detailSize, weight: pill.active ? .semibold : .medium))
    value.textColor =
      pill.active || pill.tone == .warning || pill.tone == .critical
      ? PaxRouteAlertReadout.toneInk(pill.tone) : PaxTheme.Color.textSecondary
    value.alignment = .right
    value.setContentCompressionResistancePriority(.required, for: .horizontal)

    let stack = NSStackView(views: [title, NSView(), value])
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = PaxTheme.Spacing.xs
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PaxTheme.Spacing.tight),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PaxTheme.Spacing.tight),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: PaxTheme.Spacing.xs + 1),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -(PaxTheme.Spacing.xs + 1)),
    ])
    toolTip = pill.help
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(pill.title + " " + pill.value + " · " + pill.help)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func draw(_ dirtyRect: NSRect) {
    let border = PaxTheme.Layout.cardBorder
    let rect = bounds.insetBy(dx: border / 2, dy: border / 2)
    let radius = PaxTheme.Radius.control
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let highlight = pill.active || pill.tone == .warning || pill.tone == .critical
    let fill =
      highlight ? PaxRouteAlertReadout.toneFill(pill.tone) : PaxTheme.TrafficDetail.hoverSubtleFill
    let stroke =
      highlight
      ? PaxRouteAlertReadout.toneInk(pill.tone).withAlphaComponent(0.32) : PaxTheme.Color.cardBorder
    fill.setFill()
    path.fill()
    stroke.setStroke()
    path.lineWidth = border
    path.stroke()
  }
}

/// 100% is the over-limit redline; 75% marks the warning threshold.
private final class ThresholdRuler: NSView {
  private let fraction: CGFloat
  private let tone: PaxRouteAlertReadout.Tone

  init(fraction: Double, tone: PaxRouteAlertReadout.Tone) {
    self.fraction = min(max(fraction, 0), 1)
    self.tone = tone
    super.init(frame: .zero)
    heightAnchor.constraint(equalToConstant: PaxTheme.UsageReadout.rulerHeight).isActive = true
    setAccessibilityElement(false)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func draw(_ dirtyRect: NSRect) {
    let thickness: CGFloat = 6
    let hairline = PaxTheme.Layout.cardBorder
    let track = bounds.insetBy(dx: 0, dy: (bounds.height - thickness) / 2)
    func pill(_ rect: NSRect, color: NSColor) {
      color.setFill()
      NSBezierPath(roundedRect: rect, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
    pill(track, color: PaxTheme.Color.cardBorder)
    let usedWidth = track.width * fraction
    if usedWidth > 0 {
      pill(
        NSRect(origin: track.origin, size: .init(width: usedWidth, height: thickness)),
        color: PaxRouteAlertReadout.toneBarInk(tone))
    }
    let warnX = track.minX + track.width * 0.75
    PaxTheme.Color.textSecondary.withAlphaComponent(0.45).setFill()
    NSRect(x: warnX - hairline / 2, y: bounds.midY - 5, width: hairline, height: 10).fill()
    PaxTheme.Color.text.withAlphaComponent(0.55).setFill()
    NSRect(x: track.maxX - hairline, y: bounds.midY - 6, width: hairline, height: 12).fill()
  }
}
