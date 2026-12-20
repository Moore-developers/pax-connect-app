import AppKit
import PaxCore
import PaxUI

@MainActor
final class DashboardTransferCell: NSView {
  private let upLabel: PaxAnimatedMetricLabel
  private let downLabel: PaxAnimatedMetricLabel

  var usesNativeToolTip = true

  init(_ transfer: RoutingTrafficCellKey.Transfer, share: Double = 0, context: PresentationContext) {
    let font = NSFont.monospacedDigitSystemFont(ofSize: PaxTheme.Dashboard.bodyFont, weight: .regular)
    upLabel = PaxAnimatedMetricLabel(
      font: font, color: PaxTheme.DashboardColor.uploadLabel, alignment: .left,
      format: { "↑ " + TrafficFormatting.bytes(UInt64(max(0, $0.rounded()))) })
    downLabel = PaxAnimatedMetricLabel(
      font: font, color: PaxTheme.DashboardColor.greenLabel, alignment: .left,
      format: { "↓ " + TrafficFormatting.bytes(UInt64(max(0, $0.rounded()))) })
    super.init(frame: .zero)
    upLabel.lineBreakMode = .byClipping
    downLabel.lineBreakMode = .byClipping
    addSubview(upLabel)
    addSubview(downLabel)
    apply(transfer, share: share, context: context, animated: false)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    let w = ceil(upLabel.intrinsicContentSize.width + 12 + downLabel.intrinsicContentSize.width) + 4
    return NSSize(width: max(120, w), height: PaxTheme.Table.memberRow)
  }
  func apply(
    _ transfer: RoutingTrafficCellKey.Transfer, share: Double = 0,
    context: PresentationContext, animated: Bool
  ) {
    if transfer.known {
      upLabel.textColor = PaxTheme.DashboardColor.uploadLabel
      downLabel.textColor = PaxTheme.DashboardColor.greenLabel
      let upChanged = upLabel.setNumericValue(Double(transfer.upload), fallback: "↑ —", animated: animated)
      let dnChanged = downLabel.setNumericValue(Double(transfer.download), fallback: "↓ —", animated: animated)
      if upChanged || dnChanged { needsLayout = true }
    } else {
      upLabel.textColor = PaxTheme.Color.textSecondary
      downLabel.textColor = PaxTheme.Color.textSecondary
      _ = upLabel.setNumericValue(nil, fallback: "↑ —", animated: false)
      _ = downLabel.setNumericValue(nil, fallback: "↓ —", animated: false)
      needsLayout = true
    }
    if usesNativeToolTip {
      let tip = transfer.note(presentation: context) ?? transfer.readout(presentation: context)
      if toolTip != tip { toolTip = tip }
    } else if toolTip != nil {
      toolTip = nil
    }
  }
  override func layout() {
    super.layout()
    let line = PaxTheme.RTT.textLine
    let y = (bounds.height - line) / 2
    let upW = ceil(upLabel.intrinsicContentSize.width) + 2
    let gap: CGFloat = 12
    upLabel.frame = NSRect(x: 0, y: y, width: min(upW, bounds.width), height: line)
    let dnX = min(bounds.width, upLabel.frame.maxX + gap)
    downLabel.frame = NSRect(x: dnX, y: y, width: max(0, bounds.width - dnX), height: line)
  }
}

@MainActor
final class RoutingTrafficCountCell: NSView {
  private let count = PaxAnimatedMetricLabel(
    font: PaxTheme.Typography.metric(size: PaxTheme.Dashboard.bodyFont), alignment: .center)
  private let failures = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  var usesNativeToolTip = true

  init(_ value: RoutingTrafficCellKey.Count, context: PresentationContext = .chinese) {
    super.init(frame: .zero)
    failures.alignment = .center
    failures.lineBreakMode = .byTruncatingTail
    let labels = NSStackView(views: [count, failures])
    labels.orientation = .vertical
    labels.alignment = .centerX
    labels.spacing = PaxTheme.Spacing.xs
    labels.translatesAutoresizingMaskIntoConstraints = false
    addSubview(labels)
    NSLayoutConstraint.activate([
      labels.leadingAnchor.constraint(equalTo: leadingAnchor),
      labels.trailingAnchor.constraint(equalTo: trailingAnchor),
      labels.centerYAnchor.constraint(equalTo: centerYAnchor),
      count.widthAnchor.constraint(equalTo: labels.widthAnchor),
    ])
    apply(value, context: context, animated: false)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Table.memberRow)
  }

  func apply(
    _ value: RoutingTrafficCellKey.Count, context: PresentationContext = .chinese,
    animated: Bool = true
  ) {
    count.setNumericValue(Double(value.connections), animated: animated)
    let failureText = value.failures > 0 ? value.failureText(presentation: context) : ""
    if failures.stringValue != failureText { failures.stringValue = failureText }
    if failures.isHidden != failureText.isEmpty { failures.isHidden = failureText.isEmpty }
    let evidence = value.evidence(presentation: context)
    setAccessibilityLabel(evidence)
    if usesNativeToolTip {
      if toolTip != evidence {
        count.toolTip = evidence
        failures.toolTip = evidence
        toolTip = evidence
      }
    } else if toolTip != nil || count.toolTip != nil || failures.toolTip != nil {
      count.toolTip = nil
      failures.toolTip = nil
      toolTip = nil
    }
  }
}
