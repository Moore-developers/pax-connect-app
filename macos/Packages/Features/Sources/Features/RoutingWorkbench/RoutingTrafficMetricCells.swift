import AppKit
import PaxCore
import PaxUI

@MainActor
final class DashboardTransferCell: NSView {
  private let label = PaxText.label("", font: PaxTheme.Typography.metric(size: PaxTheme.Dashboard.bodyFont))

  var usesNativeToolTip = true

  init(_ transfer: RoutingTrafficCellKey.Transfer, share: Double = 0, context: PresentationContext) {
    super.init(frame: .zero)
    label.alignment = .left
    label.lineBreakMode = .byClipping
    addSubview(label)
    apply(transfer, share: share, context: context, animated: false)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: max(120, ceil(label.intrinsicContentSize.width) + 4), height: PaxTheme.Table.memberRow)
  }
  func apply(
    _ transfer: RoutingTrafficCellKey.Transfer, share: Double = 0,
    context: PresentationContext, animated: Bool
  ) {
    let font = NSFont.monospacedDigitSystemFont(ofSize: PaxTheme.Dashboard.bodyFont, weight: .regular)
    let attr = NSMutableAttributedString()
    if transfer.known {
      attr.append(NSAttributedString(
        string: "↑ " + TrafficFormatting.bytes(transfer.upload),
        attributes: [.font: font, .foregroundColor: PaxTheme.DashboardColor.uploadLabel]))
      attr.append(NSAttributedString(
        string: "   ",
        attributes: [.font: font, .foregroundColor: PaxTheme.Color.textSecondary]))
      attr.append(NSAttributedString(
        string: "↓ " + TrafficFormatting.bytes(transfer.download),
        attributes: [.font: font, .foregroundColor: PaxTheme.DashboardColor.greenLabel]))
    } else {
      attr.append(NSAttributedString(
        string: "↑ —   ↓ —",
        attributes: [.font: font, .foregroundColor: PaxTheme.Color.textSecondary]))
    }
    if label.attributedStringValue != attr {
      label.attributedStringValue = attr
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
    label.frame = NSRect(x: 0, y: (bounds.height - line) / 2, width: bounds.width, height: line)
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
