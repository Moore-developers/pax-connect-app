import AppKit
import PaxCore
import PaxUI

/// Scheme B: Direct Auto Layout 2-column split (244pt left client cards + full-width right PaxCard).
@MainActor
final class AIProfileSplitWorkbench: NSView {
  private let leftColumn = NSStackView()
  private let rightCard = PaxCard(
    insets: NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20), style: .standard)
  private let rightStack = NSStackView()

  init() {
    super.init(frame: .zero)
    leftColumn.orientation = .vertical
    leftColumn.alignment = .leading
    leftColumn.spacing = PaxTheme.Spacing.medium
    leftColumn.translatesAutoresizingMaskIntoConstraints = false

    rightStack.orientation = .vertical
    rightStack.alignment = .leading
    rightStack.spacing = PaxTheme.Spacing.medium
    rightCard.contentView = rightStack
    rightCard.translatesAutoresizingMaskIntoConstraints = false

    addSubview(leftColumn)
    addSubview(rightCard)

    NSLayoutConstraint.activate([
      leftColumn.topAnchor.constraint(equalTo: topAnchor),
      leftColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
      leftColumn.widthAnchor.constraint(equalToConstant: 244),
      leftColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

      rightCard.topAnchor.constraint(equalTo: topAnchor),
      rightCard.leadingAnchor.constraint(
        equalTo: leftColumn.trailingAnchor, constant: PaxTheme.Spacing.regular),
      rightCard.trailingAnchor.constraint(equalTo: trailingAnchor),
      rightCard.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
      rightCard.heightAnchor.constraint(
        greaterThanOrEqualTo: rightStack.heightAnchor, constant: 36),
      bottomAnchor.constraint(greaterThanOrEqualTo: leftColumn.bottomAnchor),
      bottomAnchor.constraint(greaterThanOrEqualTo: rightCard.bottomAnchor),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func update(leftViews: [NSView], rightViews: [NSView]) {
    for v in leftColumn.arrangedSubviews {
      leftColumn.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    for v in leftViews {
      leftColumn.addArrangedSubview(v)
      v.widthAnchor.constraint(equalTo: leftColumn.widthAnchor).isActive = true
    }
    for v in rightStack.arrangedSubviews {
      rightStack.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    for v in rightViews {
      rightStack.addArrangedSubview(v)
      v.widthAnchor.constraint(equalTo: rightStack.widthAnchor).isActive = true
    }
  }
}

/// Interactive selectable card with hover, press spring (M3), keyboard focus, and VoiceOver support.
@MainActor
final class AIProfileSelectableCard: NSView {
  var onClick: (() -> Void)?
  var contextMenuProvider: (() -> NSMenu?)?
  private let selected: Bool
  private let dimmed: Bool
  private let enabled: Bool
  private let cornerRadius: CGFloat
  private let contentStack = NSStackView()
  private var hovered = false
  private var pressed = false

  init(
    selected: Bool, dimmed: Bool = false, enabled: Bool = true,
    cornerRadius: CGFloat = 12,
    padding: NSEdgeInsets,
    accessibilityLabel: String = "",
    accessibilityRole: NSAccessibility.Role = .radioButton
  ) {
    self.selected = selected
    self.dimmed = dimmed
    self.enabled = enabled
    self.cornerRadius = cornerRadius
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerCurve = .continuous
    focusRingType = .exterior
    setAccessibilityElement(!dimmed)
    setAccessibilityRole(accessibilityRole)
    if !accessibilityLabel.isEmpty { setAccessibilityLabel(accessibilityLabel) }
    setAccessibilityValue(selected ? 1 : 0)
    setAccessibilityEnabled(enabled && !dimmed)
    contentStack.orientation = .vertical
    contentStack.alignment = .leading
    contentStack.spacing = PaxTheme.Spacing.xs
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(contentStack)
    NSLayoutConstraint.activate([
      contentStack.topAnchor.constraint(equalTo: topAnchor, constant: padding.top),
      contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding.left),
      contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding.right),
      contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding.bottom),
    ])
    alphaValue = enabled || dimmed ? 1 : 0.62
    refreshSurface()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override var acceptsFirstResponder: Bool { !dimmed && enabled }

  override func drawFocusRingMask() {
    NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
  }

  override var focusRingMaskBounds: NSRect { bounds }

  func setContent(_ views: [NSView]) {
    for v in views {
      contentStack.addArrangedSubview(v)
      v.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    guard !dimmed && enabled else { return }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    refreshSurface()
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    pressed = false
    PaxMotion.animatePress(self, pressed: false)
    refreshSurface()
  }

  override func mouseDown(with event: NSEvent) {
    guard !dimmed && enabled else { return }
    pressed = true
    PaxMotion.animatePress(self, pressed: true)
  }

  override func mouseUp(with event: NSEvent) {
    if pressed {
      pressed = false
      PaxMotion.animatePress(self, pressed: false)
    }
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt), !dimmed, enabled { onClick?() }
  }

  override func keyDown(with event: NSEvent) {
    if !dimmed && enabled && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76) {
      onClick?()
      return
    }
    super.keyDown(with: event)
  }

  override func accessibilityPerformPress() -> Bool {
    guard !dimmed && enabled else { return false }
    onClick?()
    return true
  }

  private func refreshSurface() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      if selected {
        layer?.backgroundColor = PaxTheme.Color.accent.withAlphaComponent(0.07).cgColor
        layer?.borderColor = PaxTheme.Color.accent.cgColor
        layer?.borderWidth = 1.5
      } else if dimmed {
        layer?.backgroundColor = PaxTheme.Routes.canvas.cgColor
        layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
        layer?.borderWidth = PaxTheme.Layout.cardBorder
      } else if hovered && enabled {
        layer?.backgroundColor = PaxTheme.DashboardColor.rowHover.cgColor
        layer?.borderColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.32).cgColor
        layer?.borderWidth = PaxTheme.Layout.cardBorder
      } else {
        layer?.backgroundColor = PaxTheme.Color.card.cgColor
        layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
        layer?.borderWidth = PaxTheme.Layout.cardBorder
      }
      layer?.cornerRadius = cornerRadius
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshSurface()
  }

  override func layout() {
    super.layout()
    refreshSurface()
  }

  override func menu(for event: NSEvent) -> NSMenu? { contextMenuProvider?() }
}

/// Native macOS radio indicator (adapts automatically to macOS 15 and macOS 26/27 Liquid Glass).
@MainActor
final class AIProfileRadioIndicator: NSView {
  private let radio: NSButton

  init(active: Bool, enabled: Bool = true) {
    radio = NSButton(radioButtonWithTitle: "", target: nil, action: nil)
    super.init(frame: .zero)
    radio.state = active ? .on : .off
    radio.isEnabled = enabled
    radio.controlSize = .regular
    radio.setAccessibilityElement(false)
    radio.translatesAutoresizingMaskIntoConstraints = false
    addSubview(radio)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 18),
      heightAnchor.constraint(equalToConstant: 18),
      radio.centerXAnchor.constraint(equalTo: centerXAnchor),
      radio.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Lightweight circular macOS icon button (transparent at rest, soft hover fill, M3 press spring).
@MainActor
final class AIProfileCircleIconButton: NSButton {
  private var hovered = false
  private let handler: (NSView) -> Void

  init(
    symbol: String, tooltip: String, size: CGFloat = 24, iconSize: CGFloat = 11.5,
    handler: @escaping (NSView) -> Void
  ) {
    self.handler = handler
    super.init(frame: .zero)
    target = self
    action = #selector(trigger)
    isBordered = false
    focusRingType = .none
    image = PaxIcon.image(symbol, size: iconSize, weight: .medium)
    imagePosition = .imageOnly
    contentTintColor = PaxTheme.Color.textSecondary
    toolTip = tooltip
    setAccessibilityLabel(tooltip)
    wantsLayer = true
    layer?.cornerRadius = size / 2
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size),
      heightAnchor.constraint(equalToConstant: size),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  @objc private func trigger() { handler(self) }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    refreshAppearance()
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    refreshAppearance()
  }

  override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      PaxMotion.animatePress(self, pressed: isHighlighted)
      refreshAppearance()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }

  private func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor =
        (hovered || isHighlighted)
        ? PaxTheme.Color.navigationHover.cgColor : NSColor.clear.cgColor
      contentTintColor =
        (hovered || isHighlighted) ? PaxTheme.Color.text : PaxTheme.Color.textSecondary
    }
  }
}

enum LocalConfigDetection {
  case matched(AIProfile)
  case unimported(endpoint: String)
}

/// Dashed onboarding/empty-state card with semantic icon badge, 2-tier color text, and inline action.
@MainActor
final class AIProfileDashedGuideCard: NSView {
  private let borderLayer = CAShapeLayer()
  private let iconBg = NSView()
  private let iconView = NSImageView()
  private let accentColor: NSColor
  private var actionHandler: (() -> Void)?

  init(
    symbol: String, accent: NSColor, title: String, subtitle: String,
    actionTitle: String, enabled: Bool, onAction: @escaping () -> Void
  ) {
    self.accentColor = accent
    self.actionHandler = onAction
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerCurve = .continuous
    layer?.cornerRadius = PaxTheme.Radius.control + 2

    borderLayer.fillColor = NSColor.clear.cgColor
    borderLayer.lineWidth = 1
    borderLayer.lineDashPattern = [4, 3]
    layer?.addSublayer(borderLayer)

    iconBg.wantsLayer = true
    iconBg.layer?.cornerRadius = 17
    iconBg.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = PaxIcon.image(symbol, size: 16, weight: .medium)
    iconView.contentTintColor = accent
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconBg.addSubview(iconView)
    NSLayoutConstraint.activate([
      iconBg.widthAnchor.constraint(equalToConstant: 34),
      iconBg.heightAnchor.constraint(equalToConstant: 34),
      iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
    ])

    let titleLabel = PaxText.label(
      title, font: PaxTheme.Typography.label(size: 13, weight: .medium), wrapping: false)
    titleLabel.textColor = PaxTheme.Color.text
    titleLabel.lineBreakMode = .byTruncatingTail
    let subLabel = PaxText.label(
      subtitle, font: PaxTheme.Typography.caption(), secondary: true, wrapping: true)
    let textStack = NSStackView(views: [titleLabel, subLabel])
    textStack.orientation = .vertical
    textStack.alignment = .leading
    textStack.spacing = 2
    textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let button = PaxButton(
      .secondary, title: actionTitle, target: self, action: #selector(handleAction))
    button.isEnabled = enabled
    button.setContentCompressionResistancePriority(.required, for: .horizontal)

    let row = AIUsageLayout.stack([iconBg, textStack, spacer, button], vertical: false)
    row.spacing = 12
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
    ])
    refreshSurface()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  @objc private func handleAction() { actionHandler?() }

  private func refreshSurface() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = PaxTheme.Routes.canvas.cgColor
      iconBg.layer?.backgroundColor = accentColor.withAlphaComponent(0.12).cgColor
      borderLayer.strokeColor = PaxTheme.Color.cardBorder.cgColor
    }
  }

  override func layout() {
    super.layout()
    borderLayer.frame = bounds
    let inset = bounds.insetBy(dx: 0.5, dy: 0.5)
    let radius = PaxTheme.Radius.control + 2
    borderLayer.path = CGPath(
      roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil)
    refreshSurface()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshSurface()
  }
}
