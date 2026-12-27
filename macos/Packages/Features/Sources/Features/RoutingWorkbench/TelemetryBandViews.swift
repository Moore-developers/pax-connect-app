import AppKit
import PaxCore
import PaxUI

/// 活跃组与静默组之间的分组说明条（28pt 高，对齐 Style B 浅色定稿）。
@MainActor
final class TelemetrySectionBandView: NSView {
  private let leadingLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5, weight: .medium))
  private let trailingLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11, weight: .regular))

  init(leading: String, trailing: String) {
    super.init(frame: .zero)
    leadingLabel.textColor = PaxTheme.Telemetry.textTertiary
    leadingLabel.lineBreakMode = .byTruncatingTail
    trailingLabel.textColor = PaxTheme.Telemetry.textTertiary
    trailingLabel.alignment = .right
    trailingLabel.lineBreakMode = .byTruncatingTail
    addSubview(leadingLabel)
    addSubview(trailingLabel)
    update(leading: leading, trailing: trailing)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func update(leading: String, trailing: String) {
    if leadingLabel.stringValue != leading {
      leadingLabel.stringValue = leading
      needsLayout = true
    }
    if trailingLabel.stringValue != trailing {
      trailingLabel.stringValue = trailing
      needsLayout = true
    }
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Telemetry.sectionBandHeight)
  }

  override func layout() {
    super.layout()
    let h: CGFloat = 15
    let y = floor((bounds.height - h) / 2)
    let trailFont = trailingLabel.font ?? PaxTheme.Typography.label(size: 11, weight: .regular)
    let trailW =
      ceil((trailingLabel.stringValue as NSString).size(withAttributes: [.font: trailFont]).width) + 10
    trailingLabel.frame = NSRect(x: max(0, bounds.width - trailW), y: y, width: trailW, height: h)
    leadingLabel.frame = NSRect(
      x: 0, y: y, width: max(0, trailingLabel.frame.minX - 12), height: h)
  }
}

/// 折叠在表底的未归属系统底层流量汇总条（36pt 高，彻底取代幽灵「—」占位行）。
@MainActor
final class TelemetryUnknownFooterView: NSView {
  private let dot = CALayer()
  private let leadingLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 12, weight: .regular))
  private let metricsLabel = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: 12, weight: .regular))
  private let actionLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 12, weight: .medium))

  init(title: String, metrics: String, action: String) {
    super.init(frame: .zero)
    wantsLayer = true
    dot.cornerRadius = 3.5
    layer?.addSublayer(dot)

    leadingLabel.textColor = PaxTheme.Telemetry.textSecondary
    leadingLabel.lineBreakMode = .byTruncatingTail
    metricsLabel.textColor = PaxTheme.Telemetry.textTertiary
    metricsLabel.alignment = .right
    actionLabel.textColor = PaxTheme.Telemetry.proxyText
    actionLabel.alignment = .right

    addSubview(leadingLabel)
    addSubview(metricsLabel)
    addSubview(actionLabel)
    update(title: title, metrics: metrics, action: action)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func update(title: String, metrics: String, action: String) {
    leadingLabel.stringValue = title
    metricsLabel.stringValue = metrics
    actionLabel.stringValue = action
    refreshColors()
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshColors()
  }

  private func refreshColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      dot.backgroundColor = PaxTheme.Telemetry.textTertiary.cgColor
    }
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Telemetry.footerBandHeight)
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let dotSz: CGFloat = 7
    dot.frame = CGRect(x: 0, y: floor((bounds.height - dotSz) / 2), width: dotSz, height: dotSz)
    let h: CGFloat = 16
    let y = floor((bounds.height - h) / 2)
    let actW = ceil(actionLabel.intrinsicContentSize.width) + 2
    let metW = ceil(metricsLabel.intrinsicContentSize.width) + 2
    actionLabel.frame = NSRect(x: max(0, bounds.width - actW), y: y, width: actW, height: h)
    metricsLabel.frame = NSRect(
      x: max(0, actionLabel.frame.minX - 12 - metW), y: y, width: metW, height: h)
    let leadX = dotSz + 8
    leadingLabel.frame = NSRect(
      x: leadX, y: y, width: max(0, metricsLabel.frame.minX - 12 - leadX), height: h)
    CATransaction.commit()
  }
}
