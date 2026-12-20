import AppKit
import QuartzCore

/// Zero-constraint, zero-allocation reusable today-usage cell for `PaxRouteTable` column 6:
/// 120Hz animated upload/download metrics (`PaxAnimatedMetricLabel`) + dual-color proportion bar.
@MainActor
final class PaxRouteUsageCell: NSView {
  private let upLabel: PaxAnimatedMetricLabel
  private let downLabel: PaxAnimatedMetricLabel
  private let warnLabel = PaxText.label("", font: PaxTheme.Typography.caption())

  private let trackLayer = CALayer()
  private let uploadBar = CALayer()
  private let downloadBar = CALayer()

  private var lastRouteID: String?
  private var uploadValue: Double = 0
  private var downloadValue: Double = 0
  private var knownValues = false
  private var pendingBarAnimation = false

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Routes.rowHeight - 10)
  }

  init() {
    let font = PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont)
    upLabel = PaxAnimatedMetricLabel(
      font: font, color: PaxTheme.DashboardColor.amber, alignment: .left,
      format: { "↑ " + Self.formatCompact($0) })
    downLabel = PaxAnimatedMetricLabel(
      font: font, color: PaxTheme.DashboardColor.green, alignment: .right,
      format: { "↓ " + Self.formatCompact($0) })
    super.init(frame: .zero)
    wantsLayer = true
    for bar in [trackLayer, uploadBar, downloadBar] {
      bar.cornerRadius = 2.25
      bar.masksToBounds = true
      layer?.addSublayer(bar)
    }
    for label in [upLabel, downLabel, warnLabel] {
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      addSubview(label)
    }
    warnLabel.alignment = .center
    warnLabel.isHidden = true
    applyColors()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyColors()
  }

  private func applyColors() {
    trackLayer.backgroundColor = PaxTheme.Color.cardBorder.withAlphaComponent(0.45).cgColor
    uploadBar.backgroundColor = PaxTheme.DashboardColor.amber.cgColor
    downloadBar.backgroundColor = PaxTheme.DashboardColor.green.cgColor
  }

  func apply(_ item: PaxRouteTableRow) {
    let sameRoute = lastRouteID == item.id
    lastRouteID = item.id
    let known = item.uploadText != "—" || item.downloadText != "—"
    let shouldAnimate = sameRoute && known && knownValues
    let barChanged =
      known != knownValues || uploadValue != item.upload || downloadValue != item.download
    knownValues = known
    uploadValue = item.upload
    downloadValue = item.download

    var dirty = barChanged
    if known {
      let upChanged = upLabel.setNumericValue(
        item.upload, fallback: "↑ " + item.uploadText, animated: shouldAnimate)
      let dnChanged = downLabel.setNumericValue(
        item.download, fallback: "↓ " + item.downloadText, animated: shouldAnimate)
      if upChanged || dnChanged { dirty = true }
    } else {
      if upLabel.setNumericValue(nil, fallback: "↑ —", animated: false) { dirty = true }
      if downLabel.setNumericValue(nil, fallback: "↓ —", animated: false) { dirty = true }
    }

    let upColor = known && item.upload > 0 ? PaxTheme.DashboardColor.amber : PaxTheme.Routes.muted
    let downColor = known && item.download > 0 ? PaxTheme.DashboardColor.green : PaxTheme.Routes.muted
    if upLabel.textColor != upColor { upLabel.textColor = upColor }
    if downLabel.textColor != downColor { downLabel.textColor = downColor }

    if let warning = item.usageWarning, !warning.isEmpty {
      if warnLabel.stringValue != warning {
        warnLabel.stringValue = warning
        dirty = true
      }
      let wc = item.usageWarningCritical ? PaxTheme.Color.error : PaxTheme.Color.warning
      if warnLabel.textColor != wc { warnLabel.textColor = wc }
      if warnLabel.isHidden {
        warnLabel.isHidden = false
        dirty = true
      }
    } else if !warnLabel.isHidden {
      warnLabel.isHidden = true
      dirty = true
    }

    if barChanged {
      pendingBarAnimation = shouldAnimate && window != nil && !PaxMotion.reducesMotion
      dirty = true
    }
    if dirty { needsLayout = true }
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    guard w > 0, h > 0 else { return }

    let upW = ceil(upLabel.fittingSize.width)
    let downW = ceil(downLabel.fittingSize.width)
    let lineH = max(15, ceil(upLabel.fittingSize.height))
    let gap: CGFloat = 6
    let stacked = (upW + gap + downW) > w
    let barH: CGFloat = 4.5
    let barGap: CGFloat = 4
    let hasWarn = !warnLabel.isHidden
    let warnH = hasWarn ? max(12, ceil(warnLabel.fittingSize.height)) : 0
    let warnGap: CGFloat = hasWarn ? 2 : 0

    let textH = stacked ? lineH * 2 : lineH
    let totalH = textH + barGap + barH + warnGap + warnH
    let topY = max(0, floor((h - totalH) / 2))

    if !stacked {
      let pairW = upW + gap + downW
      let startX = max(0, floor((w - pairW) / 2))
      upLabel.alignment = .left
      downLabel.alignment = .right
      upLabel.frame = NSRect(x: startX, y: topY, width: upW, height: lineH)
      downLabel.frame = NSRect(x: startX + upW + gap, y: topY, width: downW, height: lineH)
    } else {
      upLabel.alignment = .center
      downLabel.alignment = .center
      upLabel.frame = NSRect(x: 0, y: topY, width: w, height: lineH)
      downLabel.frame = NSRect(x: 0, y: topY + lineH, width: w, height: lineH)
    }

    let barY = topY + textH + barGap
    if hasWarn {
      warnLabel.frame = NSRect(x: 0, y: barY + barH + warnGap, width: w, height: warnH)
    }
    let animateBar = pendingBarAnimation
    pendingBarAnimation = false
    positionBars(barY: barY, barH: barH, animated: animateBar)
  }

  private func positionBars(barY: CGFloat, barH: CGFloat, animated: Bool) {
    let pad: CGFloat = 4
    let trackW = max(0, bounds.width - pad * 2)
    let total = knownValues ? max(0, uploadValue) + max(0, downloadValue) : 0
    let hasUp = total > 0 && uploadValue > 0
    let hasDown = total > 0 && downloadValue > 0
    let segGap: CGFloat = (hasUp && hasDown) ? 2 : 0
    let avail = max(0, trackW - segGap)
    let minSeg: CGFloat = 4

    var upW: CGFloat = 0
    var dnW: CGFloat = 0
    if hasUp && hasDown {
      let rawUp = avail * CGFloat(uploadValue / total)
      upW = min(max(minSeg, rawUp), max(minSeg, avail - minSeg))
      dnW = max(0, avail - upW)
    } else if hasUp {
      upW = avail
    } else if hasDown {
      dnW = avail
    }

    CATransaction.begin()
    if animated {
      CATransaction.setAnimationDuration(0.22)
      CATransaction.setAnimationTimingFunction(
        CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0))
    } else {
      CATransaction.setDisableActions(true)
    }
    trackLayer.frame = CGRect(x: pad, y: barY, width: trackW, height: barH)
    uploadBar.frame = CGRect(x: pad, y: barY, width: upW, height: barH)
    downloadBar.frame = CGRect(x: pad + upW + segGap, y: barY, width: dnW, height: barH)
    uploadBar.isHidden = !hasUp
    downloadBar.isHidden = !hasDown
    CATransaction.commit()
  }

  /// High-sensitivity compact byte formatter so 10 KB / 1 MB live increments visibly tick.
  private static func formatCompact(_ raw: Double) -> String {
    let bytes = max(0, raw)
    if bytes >= 1_000_000_000 {
      let gb = bytes / 1_000_000_000
      return gb < 10 ? String(format: "%.3f G", gb) : String(format: "%.2f G", gb)
    }
    if bytes >= 1_000_000 {
      let mb = bytes / 1_000_000
      return mb < 100 ? String(format: "%.2f M", mb) : String(format: "%.1f M", mb)
    }
    if bytes >= 1_000 {
      let kb = bytes / 1_000
      return kb < 10 ? String(format: "%.1f K", kb) : String(format: "%.0f K", kb)
    }
    return "\(Int(bytes.rounded())) B"
  }
}
