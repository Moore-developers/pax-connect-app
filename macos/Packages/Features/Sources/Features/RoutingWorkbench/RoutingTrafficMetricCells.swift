import AppKit
import PaxCore
import PaxUI

@MainActor
final class DashboardTransferCell: NSView {
  private let up = PaxAnimatedMetricLabel(
    font: PaxTheme.Typography.metric(size: 13), color: PaxTheme.DashboardColor.uploadLabel,
    alignment: .right, format: { "↑ " + TrafficFormatting.bytes(UInt64(max(0, $0.rounded()))) })
  private let down = PaxAnimatedMetricLabel(
    font: PaxTheme.Typography.metric(size: 13), color: PaxTheme.DashboardColor.greenLabel,
    alignment: .left, format: { "↓ " + TrafficFormatting.bytes(UInt64(max(0, $0.rounded()))) })

  var usesNativeToolTip = true

  init(_ transfer: RoutingTrafficCellKey.Transfer, context: PresentationContext) {
    super.init(frame: .zero)
    up.lineBreakMode = .byClipping
    down.lineBreakMode = .byClipping
    addSubview(up)
    addSubview(down)
    apply(transfer, context: context, animated: false)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    let gap: CGFloat = 8
    let side = max(ceil(up.intrinsicContentSize.width), ceil(down.intrinsicContentSize.width)) + 2
    return NSSize(width: side * 2 + gap, height: PaxTheme.Table.memberRow)
  }
  func apply(_ transfer: RoutingTrafficCellKey.Transfer, context: PresentationContext, animated: Bool) {
    let uChanged = up.setNumericValue(
      transfer.known ? Double(transfer.upload) : nil, fallback: "↑ —", animated: animated)
    let dChanged = down.setNumericValue(
      transfer.known ? Double(transfer.download) : nil, fallback: "↓ —", animated: animated)
    if uChanged || dChanged { needsLayout = true }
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
    let gap: CGFloat = 8
    let half = max(1, floor((bounds.width - gap) / 2))
    up.frame = NSRect(x: 0, y: y, width: half, height: line)
    down.frame = NSRect(x: half + gap, y: y, width: max(1, bounds.width - half - gap), height: line)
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
