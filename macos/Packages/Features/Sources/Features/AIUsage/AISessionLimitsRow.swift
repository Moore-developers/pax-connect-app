import AppKit
import PaxCore
import PaxUI

/// Clean 3-essential session card in the left Master List of v6:
/// 1) CLI icon + native title + 1 status tag, 2) model + total input spend,
/// 3) solid 3-color bar (normal / rewrite / over) + normal cache percentage.
@MainActor final class AILimitRowView: NSView {
  let interfaceCopy: InterfaceCopyBindings
  var context: PresentationContext { interfaceCopy.context }

  var onSelect: ((String) -> Void)?
  private(set) var row: AILimitListRow
  private var selected = false
  private var hovered = false
  private var showDivider = true
  private var tracking: NSTrackingArea?

  private let iconHost = NSView()
  private var renderedCLI = ""
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 12.5, weight: .semibold))
  private let tagHost = NSView()
  private var renderedStatus: AILimitRowStatus?
  private var renderedTagText = ""
  private let modelLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11), secondary: true)
  private let costLabel = PaxText.label("", font: PaxTheme.Typography.time)
  private let barHost = NSView()
  private var renderedPercents: [Int] = []
  private var renderedBandCosts: [Double] = []
  private let normalLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11), secondary: true)

  init(
    row: AILimitListRow, interfaceCopy: InterfaceCopyBindings = InterfaceCopyBindings()
  ) {
    self.row = row
    self.interfaceCopy = interfaceCopy
    super.init(frame: .zero)
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.button)

    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    modelLabel.lineBreakMode = .byTruncatingTail
    modelLabel.maximumNumberOfLines = 1
    modelLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    modelLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    costLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    costLabel.setContentHuggingPriority(.required, for: .horizontal)
    normalLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    normalLabel.setContentHuggingPriority(.required, for: .horizontal)
    tagHost.setContentCompressionResistancePriority(.required, for: .horizontal)
    tagHost.setContentHuggingPriority(.required, for: .horizontal)

    for sub in [iconHost, titleLabel, tagHost, modelLabel, costLabel, barHost, normalLabel] {
      sub.translatesAutoresizingMaskIntoConstraints = false
      addSubview(sub)
    }
    NSLayoutConstraint.activate([
      iconHost.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      iconHost.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
      iconHost.widthAnchor.constraint(equalToConstant: 16),
      iconHost.heightAnchor.constraint(equalToConstant: 16),

      titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      titleLabel.leadingAnchor.constraint(equalTo: iconHost.trailingAnchor, constant: 6),
      titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: tagHost.leadingAnchor, constant: -6),

      tagHost.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      tagHost.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

      modelLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 5),
      modelLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      modelLabel.trailingAnchor.constraint(
        lessThanOrEqualTo: costLabel.leadingAnchor, constant: -6),

      costLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      costLabel.centerYAnchor.constraint(equalTo: modelLabel.centerYAnchor),

      barHost.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      barHost.trailingAnchor.constraint(equalTo: normalLabel.leadingAnchor, constant: -8),
      barHost.centerYAnchor.constraint(equalTo: normalLabel.centerYAnchor),
      barHost.heightAnchor.constraint(equalToConstant: 5),

      normalLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      normalLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
    ])

    let click = NSClickGestureRecognizer(target: self, action: #selector(clicked))
    addGestureRecognizer(click)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func prepareForReuse() {
    super.prepareForReuse()
    hovered = false
    needsDisplay = true
  }

  func invalidateLanguage() {
    renderedStatus = nil
    renderedTagText = ""
    renderedPercents = []
    renderedBandCosts = []
    apply(row, selected: selected, showDivider: showDivider)
  }

  func apply(_ row: AILimitListRow, selected: Bool, showDivider: Bool = true) {
    self.row = row
    let visualChanged = self.selected != selected || self.showDivider != showDivider
    self.selected = selected
    self.showDivider = showDivider
    if visualChanged { needsDisplay = true }

    if row.cli != renderedCLI {
      renderedCLI = row.cli
      for child in iconHost.subviews { child.removeFromSuperview() }
      let icon = AIClientMark.icon(row.cli, size: 16)
      icon.translatesAutoresizingMaskIntoConstraints = false
      iconHost.addSubview(icon)
      NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: iconHost.leadingAnchor),
        icon.trailingAnchor.constraint(equalTo: iconHost.trailingAnchor),
        icon.topAnchor.constraint(equalTo: iconHost.topAnchor),
        icon.bottomAnchor.constraint(equalTo: iconHost.bottomAnchor),
      ])
    }

    titleLabel.stringValue = row.title
    let shortID = row.sessionID ?? row.id
    toolTip = "\(row.title)\n\(AIClientMark.shortName(row.cli)) · \(shortID)"
    modelLabel.stringValue = row.model.isEmpty ? "—" : row.model

    let priced = row.input.official > 0
    costLabel.stringValue =
      context.text("session_limits.v6.list.total_prefix")
      + (priced ? AILimitStyle.money(row.input.official, precision: 2) : "—")
    costLabel.textColor = priced ? PaxTheme.Color.text : PaxTheme.Color.textSecondary

    let status = row.status
    let tagText = Self.statusTagText(status, readMultiple: row.readMultiple, context: context)
    if renderedStatus != status || renderedTagText != tagText {
      renderedStatus = status
      renderedTagText = tagText
      for child in tagHost.subviews { child.removeFromSuperview() }
      let tag = Self.statusTag(status, readMultiple: row.readMultiple, context: context)
      tag.translatesAutoresizingMaskIntoConstraints = false
      tagHost.addSubview(tag)
      NSLayoutConstraint.activate([
        tag.leadingAnchor.constraint(equalTo: tagHost.leadingAnchor),
        tag.trailingAnchor.constraint(equalTo: tagHost.trailingAnchor),
        tag.topAnchor.constraint(equalTo: tagHost.topAnchor),
        tag.bottomAnchor.constraint(equalTo: tagHost.bottomAnchor),
      ])
    }

    let bandCosts = (0..<3).map { row.cacheBands[$0].money.official }
    if renderedPercents != row.percents || renderedBandCosts != bandCosts
      || barHost.subviews.isEmpty
    {
      renderedPercents = row.percents
      renderedBandCosts = bandCosts
      for child in barHost.subviews { child.removeFromSuperview() }
      let bar = PaxShareBar(
        segments: (0..<3).map {
          .init(
            AILimitStyle.bandShortNames(context: context)[$0],
            value: bandCosts[$0])
        },
        colors: AILimitStyle.bandColors, striped: [])
      bar.translatesAutoresizingMaskIntoConstraints = false
      barHost.addSubview(bar)
      NSLayoutConstraint.activate([
        bar.leadingAnchor.constraint(equalTo: barHost.leadingAnchor),
        bar.trailingAnchor.constraint(equalTo: barHost.trailingAnchor),
        bar.centerYAnchor.constraint(equalTo: barHost.centerYAnchor),
        bar.heightAnchor.constraint(equalToConstant: 5),
      ])
    }

    if priced {
      normalLabel.stringValue =
        context.text("session_limits.v6.list.normal_prefix") + "\(row.percents[0])%"
      normalLabel.textColor =
        row.percents[0] >= 80 ? PaxTheme.DashboardColor.greenLabel : PaxTheme.Color.textSecondary
    } else {
      normalLabel.stringValue = "—"
      normalLabel.textColor = PaxTheme.Color.textSecondary
    }
    setAccessibilityLabel("\(AIClientMark.shortName(row.cli)) \(row.title)")
    setAccessibilityValue("\(row.model) \(costLabel.stringValue) \(normalLabel.stringValue)")
  }

  static func statusTagText(
    _ status: AILimitRowStatus, readMultiple: Double? = nil, context: PresentationContext
  ) -> String {
    switch status {
    case .over:
      let base = context.text("session_limits.v6.status.over")
      if let m = readMultiple, m >= 1.5 {
        return "\(base) \(String(format: "%.1f×", m))"
      }
      return base
    case .rewrite:
      return context.text("session_limits.v6.status.rewrite")
    case .normal:
      return context.text("session_limits.v6.status.normal")
    case .unpriced:
      return context.text("session_limits.v6.status.unpriced")
    }
  }

  static func statusTag(
    _ status: AILimitRowStatus, readMultiple: Double? = nil, context: PresentationContext
  ) -> PaxFeatureTag {
    let text = statusTagText(status, readMultiple: readMultiple, context: context)
    switch status {
    case .over:
      return PaxFeatureTag(text, tone: .red)
    case .rewrite:
      return PaxFeatureTag(text, tone: .amber)
    case .normal:
      return PaxFeatureTag(text, tone: .green)
    case .unpriced:
      return PaxFeatureTag(text, tone: .neutral)
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    tracking = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    if let tracking { addTrackingArea(tracking) }
  }
  override func mouseEntered(with event: NSEvent) {
    hovered = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsDisplay = true
  }
  @objc private func clicked() {
    if let id = row.sessionID { onSelect?(id) }
  }
  override func accessibilityPerformPress() -> Bool {
    guard let id = row.sessionID else { return false }
    onSelect?(id)
    return true
  }
  override func draw(_ dirtyRect: NSRect) {
    guard bounds.intersects(visibleRect) else { return }
    let shape = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
      xRadius: PaxTheme.Radius.control + 2, yRadius: PaxTheme.Radius.control + 2)
    if selected {
      PaxTheme.Color.accent.withAlphaComponent(0.085).setFill()
      shape.fill()
      PaxTheme.Color.accent.withAlphaComponent(0.24).setStroke()
      shape.lineWidth = 1
      shape.stroke()
    } else if hovered {
      PaxTheme.Color.navigationHover.withAlphaComponent(0.55).setFill()
      shape.fill()
    } else if showDivider {
      PaxTheme.Color.text.withAlphaComponent(0.055).setFill()
      NSRect(x: 10, y: 0, width: max(0, bounds.width - 20), height: 1).fill()
    }
  }
}

/// Symmetrical macOS-native ghost sidebar toggle used for both collapsing and expanding the list.
@MainActor final class AILimitSidebarToggle: NSButton {
  private var hovered = false
  private var tracking: NSTrackingArea?
  var badgeText: String = "" {
    didSet {
      invalidateIntrinsicContentSize()
      needsDisplay = true
    }
  }

  init(tooltip: String, target: AnyObject?, action: Selector?) {
    super.init(frame: .zero)
    isBordered = false
    title = ""
    toolTip = tooltip
    self.target = target
    self.action = action
    setAccessibilityLabel(tooltip)
    wantsLayer = true
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override var intrinsicContentSize: NSSize {
    if badgeText.isEmpty { return NSSize(width: 26, height: 26) }
    let textW = (badgeText as NSString).size(withAttributes: [
      .font: PaxTheme.Typography.label(size: 11.5, weight: .medium)
    ]).width
    return NSSize(width: ceil(textW) + 38, height: 26)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    tracking = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    if let tracking { addTrackingArea(tracking) }
  }
  override func mouseEntered(with event: NSEvent) {
    hovered = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
    let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
    if isHighlighted {
      PaxTheme.Color.text.withAlphaComponent(0.10).setFill()
      path.fill()
    } else if hovered {
      PaxTheme.Color.navigationHover.withAlphaComponent(0.85).setFill()
      path.fill()
    } else if !badgeText.isEmpty {
      PaxTheme.Color.text.withAlphaComponent(0.045).setFill()
      path.fill()
    }

    let tint = hovered ? PaxTheme.Color.text : PaxTheme.Color.textSecondary
    let iconSize: CGFloat = 13.5
    if let symbol = PaxIcon.image("sidebar.left", size: iconSize) {
      let tinted = symbol.copy() as? NSImage ?? symbol
      tinted.lockFocus()
      tint.set()
      NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
      tinted.unlockFocus()
      let x = badgeText.isEmpty ? (bounds.width - tinted.size.width) / 2 : 8
      let y = (bounds.height - tinted.size.height) / 2
      tinted.draw(in: NSRect(x: x, y: y, width: tinted.size.width, height: tinted.size.height))
    }

    if !badgeText.isEmpty {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: PaxTheme.Typography.label(size: 11.5, weight: .medium),
        .foregroundColor: tint,
      ]
      let size = (badgeText as NSString).size(withAttributes: attrs)
      let x = bounds.width - size.width - 8
      let y = (bounds.height - size.height) / 2
      (badgeText as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
    }
  }
}
