import AppKit
import PaxCore
import PaxUI

/// Single legend/breakdown row styled after a calm key-value list:
/// `[dot] Label ……………… Value` with optional hover highlight (series focus) & click toggle.
@MainActor
final class AboutBreakdownRowView: NSView {
  let dot: PaxLegendDot
  let label = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .regular))
  let value = PaxText.label("", font: PaxTheme.Typography.metric(size: 12, weight: .medium))

  var onHoverChange: ((Bool) -> Void)?
  var onClick: (() -> Void)?

  private var trackingArea: NSTrackingArea?
  private var isHovered = false {
    didSet {
      guard oldValue != isHovered else { return }
      updateHighlightBackground()
      onHoverChange?(isHovered)
    }
  }

  init(color: NSColor, shape: PaxLegendDot.Shape = .circle) {
    dot = PaxLegendDot(color: color, shape: shape)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 5
    layer?.cornerCurve = .continuous

    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    value.alignment = .right
    value.setContentCompressionResistancePriority(.required, for: .horizontal)
    value.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [dot, label, NSView(), value])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 7
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func configure(
    color: NSColor,
    shape: PaxLegendDot.Shape,
    title: String,
    valueText: String,
    muted: Bool = false
  ) {
    dot.color = color
    if dot.shape != shape { dot.shape = shape }
    if label.stringValue != title { label.stringValue = title }
    if value.stringValue != valueText { value.stringValue = valueText }
    let textColor: NSColor = muted ? .secondaryLabelColor : .labelColor
    if label.textColor != textColor { label.textColor = textColor }
    if value.textColor != textColor { value.textColor = textColor }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingArea { removeTrackingArea(existing) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    guard onHoverChange != nil || onClick != nil else { return }
    isHovered = true
    if onClick != nil { NSCursor.pointingHand.set() }
  }

  override func mouseExited(with event: NSEvent) {
    if isHovered { isHovered = false }
    if onClick != nil { NSCursor.arrow.set() }
  }

  override func mouseUp(with event: NSEvent) {
    guard let onClick else { return }
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt) { onClick() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateHighlightBackground()
  }

  private func updateHighlightBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor =
        isHovered ? NSColor.labelColor.withAlphaComponent(0.055).cgColor : nil
    }
  }
}

/// Unified telemetry breakdown card:
/// Eyebrow + calm right meta → Hero metric + right context → Live curve → 3 breakdown rows.
@MainActor
final class AboutTelemetryCardView: NSView {
  let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 12, weight: .medium), secondary: true)
  let eyebrowMeta = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: 12, weight: .medium), secondary: true)
  let primaryMetric = PaxText.label("—", font: PaxTheme.Typography.metric(size: 20, weight: .medium))
  let secondaryMeta = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: 12, weight: .regular), secondary: true)
  let chart = PaxLiveTrendChart()
  let rows: [AboutBreakdownRowView]

  init(rowColors: [(NSColor, PaxLegendDot.Shape)]) {
    rows = rowColors.map { AboutBreakdownRowView(color: $0.0, shape: $0.1) }
    super.init(frame: .zero)

    eyebrowMeta.alignment = .right
    eyebrowMeta.setContentCompressionResistancePriority(.required, for: .horizontal)
    primaryMetric.setContentCompressionResistancePriority(.required, for: .horizontal)
    secondaryMeta.alignment = .right
    secondaryMeta.lineBreakMode = .byTruncatingTail
    secondaryMeta.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    chart.showsTopHairline = false
    chart.caption = ""
    chart.translatesAutoresizingMaskIntoConstraints = false
    chart.heightAnchor.constraint(equalToConstant: 56).isActive = true

    let eyebrow = NSStackView(views: [titleLabel, NSView(), eyebrowMeta])
    eyebrow.orientation = .horizontal
    eyebrow.alignment = .firstBaseline
    eyebrow.spacing = 6

    let hero = NSStackView(views: [primaryMetric, NSView(), secondaryMeta])
    hero.orientation = .horizontal
    hero.alignment = .firstBaseline
    hero.spacing = 8

    let breakdown = NSStackView(views: rows)
    breakdown.orientation = .vertical
    breakdown.alignment = .leading
    breakdown.spacing = 4
    for row in rows {
      row.widthAnchor.constraint(equalTo: breakdown.widthAnchor).isActive = true
    }

    let stack = NSStackView(views: [eyebrow, hero, chart, breakdown])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.setCustomSpacing(6, after: eyebrow)
    stack.setCustomSpacing(12, after: hero)
    stack.setCustomSpacing(12, after: chart)
    for item in [eyebrow, hero, chart, breakdown] {
      item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    let card = PaxCard(insets: NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16))
    card.contentView = stack
    card.translatesAutoresizingMaskIntoConstraints = false
    addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: leadingAnchor),
      card.trailingAnchor.constraint(equalTo: trailingAnchor),
      card.topAnchor.constraint(equalTo: topAnchor),
      card.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
}
