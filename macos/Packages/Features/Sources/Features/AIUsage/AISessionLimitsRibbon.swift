import AppKit
import PaxCore
import PaxUI

/// Dedicated single-session financial metric ribbon (Plan A) shown above the context waterline chart.
/// Elevates total input, normal cache share, rewrite spend, and over-limit spend out of secondary
/// prose while keeping price-basis controls right beside the numbers they govern.
@MainActor final class AILimitMetricRibbon: NSView {
  @MainActor private struct Slot {
    let title = PaxText.label("", font: PaxTheme.Typography.label(size: 10), secondary: true)
    let value = PaxText.label("", font: PaxTheme.Typography.metric(size: 14.5, weight: .semibold))
    let column: NSStackView

    init() {
      title.setContentCompressionResistancePriority(.required, for: .horizontal)
      value.setContentCompressionResistancePriority(.required, for: .horizontal)
      column = AIUsageLayout.stack([title, value])
      column.spacing = 1
      column.alignment = .leading
    }
  }

  private let slots = (0..<4).map { _ in Slot() }
  private let diagnosisLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5), secondary: true)
  private let diagnosisChevron = NSImageView()
  var diagnosisPopover: (() -> NSView?)?

  init(readout: AILimitReadout? = nil) {
    super.init(frame: .zero)
    wantsLayer = true

    diagnosisLabel.alignment = .right
    diagnosisLabel.lineBreakMode = .byTruncatingTail
    diagnosisLabel.maximumNumberOfLines = 1
    diagnosisLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    diagnosisLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    diagnosisChevron.image = PaxIcon.image("chevron.down", size: 9, weight: .semibold)
    diagnosisChevron.contentTintColor = PaxTheme.Color.textSecondary
    diagnosisChevron.isHidden = true
    diagnosisChevron.setContentHuggingPriority(.required, for: .horizontal)
    diagnosisChevron.setContentCompressionResistancePriority(.required, for: .horizontal)

    var metricItems: [NSView] = []
    for (idx, slot) in slots.enumerated() {
      if idx > 0 { metricItems.append(Self.verticalDivider()) }
      metricItems.append(slot.column)
    }
    let metricsRow = AIUsageLayout.stack(metricItems, vertical: false)
    metricsRow.spacing = 16
    metricsRow.alignment = .centerY

    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

    let diagnosisGroup = AIUsageLayout.stack([diagnosisLabel, diagnosisChevron], vertical: false)
    diagnosisGroup.spacing = 4
    diagnosisGroup.alignment = .centerY
    diagnosisGroup.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    diagnosisGroup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    var capturedPopover: (() -> NSView?)?
    let diagnosisView: NSView
    if let readout {
      let host = PaxHoverReadoutHost(diagnosisGroup, readout: readout.hover) {
        capturedPopover?()
      }
      host.setContentHuggingPriority(.defaultHigh, for: .horizontal)
      host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      diagnosisView = host
    } else {
      diagnosisView = diagnosisGroup
    }

    let outer = AIUsageLayout.stack([metricsRow, spacer, diagnosisView], vertical: false)
    outer.spacing = 12
    outer.alignment = .centerY
    outer.translatesAutoresizingMaskIntoConstraints = false
    addSubview(outer)
    NSLayoutConstraint.activate([
      outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      outer.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      outer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
    ])
    capturedPopover = { [weak self] in self?.diagnosisPopover?() }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    priced: Bool, total: Double, normalPercent: Int, rewrite: Double, over: Double,
    diagnosis: NSAttributedString, hasPopover: Bool = false, context: PresentationContext
  ) {
    slots[0].title.stringValue = context.text("session_limits.v6.ribbon.input_clean")
    slots[0].value.stringValue = priced ? AILimitStyle.money(total, precision: 2) : "—"
    slots[0].value.textColor = priced ? PaxTheme.Color.text : PaxTheme.Color.textSecondary

    slots[1].title.stringValue = context.text("session_limits.v6.ribbon.normal")
    slots[1].value.stringValue = priced ? "\(normalPercent)%" : "—"
    slots[1].value.textColor =
      priced ? PaxTheme.DashboardColor.greenLabel : PaxTheme.Color.textSecondary

    slots[2].title.stringValue = context.text("session_limits.v6.ribbon.rewrite")
    slots[2].value.stringValue = priced ? AILimitStyle.money(rewrite, precision: 2) : "—"
    slots[2].value.textColor =
      priced && rewrite > 0.0001 ? PaxTheme.Color.amberLabel : PaxTheme.Color.textSecondary

    slots[3].title.stringValue = context.text("session_limits.v6.ribbon.over")
    slots[3].value.stringValue = priced ? AILimitStyle.money(over, precision: 2) : "—"
    slots[3].value.textColor =
      priced && over > 0.0001 ? PaxTheme.DashboardColor.redLabel : PaxTheme.Color.textSecondary

    diagnosisLabel.attributedStringValue = diagnosis
    diagnosisChevron.isHidden = !hasPopover
  }

  func clear(context: PresentationContext) {
    diagnosisPopover = nil
    apply(
      priced: false, total: 0, normalPercent: 0, rewrite: 0, over: 0,
      diagnosis: NSAttributedString(), hasPopover: false, context: context)
  }

  override func draw(_ dirtyRect: NSRect) {
    let shape = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
      xRadius: PaxTheme.Radius.control + 2, yRadius: PaxTheme.Radius.control + 2)
    PaxTheme.Color.text.withAlphaComponent(0.03).setFill()
    shape.fill()
    PaxTheme.Color.cardBorder.withAlphaComponent(0.7).setStroke()
    shape.lineWidth = 1
    shape.stroke()
  }

  private static func verticalDivider() -> NSView {
    let line = AILimitRibbonHairline()
    line.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      line.widthAnchor.constraint(equalToConstant: 1),
      line.heightAnchor.constraint(equalToConstant: 24),
    ])
    return line
  }
}

@MainActor private final class AILimitRibbonHairline: NSView {
  override func draw(_ dirtyRect: NSRect) {
    PaxTheme.Color.cardBorder.withAlphaComponent(0.85).setFill()
    bounds.fill()
  }
}
