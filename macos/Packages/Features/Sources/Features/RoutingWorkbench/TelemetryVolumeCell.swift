import AppKit
import PaxCore
import PaxUI
import QuartzCore

/// Col 3: 120Hz 共享数字滚表（总流量 + ↑/↓）+ 全宽 4.5pt 上传/下载弹簧比例条 + GPU 域名快切胶囊。
@MainActor
final class TelemetryVolumeCell: NSView {
  enum Mode: Equatable, Hashable {
    case traffic(upload: UInt64, download: UInt64)
    case dns(queries: String, detail: String)
    case blockedOnly
    case zeroTraffic
    case unknown
  }

  private static let totalFont = PaxTheme.Typography.metric(size: 13, weight: .semibold)
  private static let detailFont = PaxTheme.Typography.metric(size: 11.5, weight: .regular)
  private static let arrowFont = PaxTheme.Typography.metric(size: 11.5, weight: .semibold)
  private static let barSettleDuration: CFTimeInterval = 0.36

  private let totalLabel = PaxAnimatedMetricLabel(
    font: TelemetryVolumeCell.totalFont,
    color: PaxTheme.Telemetry.textPrimary,
    alignment: .left,
    format: { TrafficFormatting.bytes(UInt64(max(0, $0.rounded()))) })
  private var detailLabel: NSTextField?
  private let upArrowLabel = PaxText.label("↑", font: TelemetryVolumeCell.arrowFont)
  private let upValueLabel = PaxAnimatedMetricLabel(
    font: TelemetryVolumeCell.detailFont,
    color: PaxTheme.Telemetry.textTertiary,
    alignment: .left,
    format: { TrafficFormatting.bytes(UInt64(max(0, $0.rounded()))) })
  private let sepDotLabel = PaxText.label("·", font: TelemetryVolumeCell.detailFont)
  private let downArrowLabel = PaxText.label("↓", font: TelemetryVolumeCell.arrowFont)
  private let downValueLabel = PaxAnimatedMetricLabel(
    font: TelemetryVolumeCell.detailFont,
    color: PaxTheme.Telemetry.textTertiary,
    alignment: .left,
    format: { TrafficFormatting.bytes(UInt64(max(0, $0.rounded()))) })

  private let trackLayer = CALayer()
  private let energyTube = CALayer()
  private let energyUp = CAGradientLayer()
  private let energyDown = CAGradientLayer()
  private let energySheen = CAGradientLayer()
  private let pulseSheen = CAGradientLayer()

  var quickHost: NSView?
  var quickDirectBtn: TelemetryMiniPillButton?
  var quickProxyBtn: TelemetryMiniPillButton?
  private var hoverArea: NSTrackingArea?
  var isHovered = false
  var onQuickRoute: ((Bool) -> Void)? {
    didSet {
      if onQuickRoute == nil { releaseQuickControls() }
    }
  }

  private var mode: Mode
  private var currentRowID: String
  var isEN: Bool
  private var colorsInitialized = false
  private var cachedTotalW: CGFloat = 0
  private var cachedUpW: CGFloat = 0
  private var cachedDownW: CGFloat = 0
  private var lastKnownTotal: UInt64 = 0

  private var displayedUpFrac: Double = 0.5
  private var springStartFrac: Double = 0.5
  private var springTargetFrac: Double = 0.5
  private var springStartTime: CFTimeInterval = 0
  private var isAnimatingBar = false

  init(_ mode: Mode, rowID: String = "", isEN: Bool) {
    self.mode = mode
    self.currentRowID = rowID
    self.isEN = isEN
    super.init(frame: .zero)
    wantsLayer = true

    totalLabel.lineBreakMode = .byClipping
    addSubview(totalLabel)

    upArrowLabel.textColor = PaxTheme.Telemetry.uploadArrow
    downArrowLabel.textColor = PaxTheme.Telemetry.downloadArrow
    sepDotLabel.textColor = PaxTheme.Telemetry.textTertiary.withAlphaComponent(0.45)
    for v in [upArrowLabel, upValueLabel, sepDotLabel, downArrowLabel, downValueLabel] {
      v.lineBreakMode = .byClipping
      addSubview(v)
    }

    trackLayer.cornerRadius = PaxTheme.Telemetry.grooveHeight / 2
    trackLayer.masksToBounds = true
    layer?.addSublayer(trackLayer)

    energyTube.masksToBounds = true
    trackLayer.addSublayer(energyTube)

    energyUp.startPoint = CGPoint(x: 0, y: 0.5)
    energyUp.endPoint = CGPoint(x: 1, y: 0.5)
    energyUp.cornerRadius = PaxTheme.Telemetry.grooveHeight / 2
    energyUp.masksToBounds = true
    energyTube.addSublayer(energyUp)

    energyDown.startPoint = CGPoint(x: 0, y: 0.5)
    energyDown.endPoint = CGPoint(x: 1, y: 0.5)
    energyDown.cornerRadius = PaxTheme.Telemetry.grooveHeight / 2
    energyDown.masksToBounds = true
    energyTube.addSublayer(energyDown)

    energySheen.startPoint = CGPoint(x: 0.5, y: 0)
    energySheen.endPoint = CGPoint(x: 0.5, y: 1)
    energySheen.colors = [
      NSColor.white.withAlphaComponent(0.36).cgColor,
      NSColor.white.withAlphaComponent(0.0).cgColor,
    ]
    energyTube.addSublayer(energySheen)

    pulseSheen.startPoint = CGPoint(x: 0, y: 0.5)
    pulseSheen.endPoint = CGPoint(x: 1, y: 0.5)
    pulseSheen.colors = [
      NSColor.white.withAlphaComponent(0.0).cgColor,
      NSColor.white.withAlphaComponent(0.62).cgColor,
      NSColor.white.withAlphaComponent(0.0).cgColor,
    ]
    pulseSheen.opacity = 0
    energyTube.addSublayer(pulseSheen)

    apply(mode, rowID: rowID, isEN: isEN, animated: false)
  }

  private func ensureDetailLabel() -> NSTextField {
    if let existing = detailLabel { return existing }
    let label = PaxText.label("", font: TelemetryVolumeCell.detailFont)
    label.alignment = .right
    label.lineBreakMode = .byTruncatingHead
    addSubview(label)
    detailLabel = label
    return label
  }

  isolated deinit {
    if isAnimatingBar {
      TelemetryBarSpringTicker.shared.unregister(self)
    }
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      settleBarImmediately()
      releaseQuickControls()
    }
  }

  func apply(_ next: Mode, rowID: String = "", isEN: Bool, animated: Bool = false) {
    let sameRow = !rowID.isEmpty && rowID == currentRowID
    let canAnimate =
      sameRow && animated && window != nil && !PaxMotion.reducesMotion && PaxMotion.durationScale > 0
    currentRowID = rowID
    self.mode = next
    self.isEN = isEN
    quickDirectBtn?.setTitle(isEN ? "Direct" : "直连")
    quickProxyBtn?.setTitle(isEN ? "Proxy" : "代理")

    switch next {
    case .traffic(let up, let down):
      let total = up &+ down
      let bytesIncreased = canAnimate && total > lastKnownTotal && lastKnownTotal > 0
      lastKnownTotal = total
      let formatted = TrafficFormatting.bytes(total)
      let upStr = TrafficFormatting.bytes(up)
      let downStr = TrafficFormatting.bytes(down)
      totalLabel.alignment = .left
      totalLabel.font = Self.totalFont
      totalLabel.textColor = PaxTheme.Telemetry.textPrimary
      totalLabel.setNumericValue(Double(total), fallback: formatted, animated: canAnimate)
      cachedTotalW =
        ceil((formatted as NSString).size(withAttributes: [.font: Self.totalFont]).width) + 6

      upValueLabel.setNumericValue(Double(up), fallback: upStr, animated: canAnimate)
      downValueLabel.setNumericValue(Double(down), fallback: downStr, animated: canAnimate)
      cachedUpW =
        ceil((upStr as NSString).size(withAttributes: [.font: Self.detailFont]).width) + 4
      cachedDownW =
        ceil((downStr as NSString).size(withAttributes: [.font: Self.detailFont]).width) + 4
      setUpDownVisible(true)
      detailLabel?.isHidden = true
      trackLayer.isHidden = false

      let nextFrac = total > 0 ? Double(up) / Double(total) : 0.5
      if canAnimate && abs(nextFrac - displayedUpFrac) > 0.002 {
        springStartFrac = displayedUpFrac
        springTargetFrac = nextFrac
        springStartTime = CACurrentMediaTime()
        if !isAnimatingBar {
          isAnimatingBar = true
          TelemetryBarSpringTicker.shared.register(self)
        }
      } else {
        stopBarSpring()
        displayedUpFrac = nextFrac
        springTargetFrac = nextFrac
      }
      if bytesIncreased {
        triggerDataPulseSheen()
      }
    case .dns(let queries, let detail):
      stopBarSpring()
      setUpDownVisible(false)
      totalLabel.alignment = .right
      totalLabel.font = PaxTheme.Typography.metric(size: 12.5, weight: .semibold)
      totalLabel.textColor = PaxTheme.Telemetry.textPrimary
      totalLabel.setNumericValue(nil, fallback: queries, animated: false)
      if detail.isEmpty {
        detailLabel?.stringValue = ""
        detailLabel?.isHidden = true
      } else {
        let lbl = ensureDetailLabel()
        lbl.alignment = .right
        lbl.textColor = PaxTheme.Telemetry.textTertiary
        lbl.stringValue = detail
        lbl.isHidden = false
      }
      trackLayer.isHidden = true
    case .blockedOnly:
      stopBarSpring()
      setUpDownVisible(false)
      totalLabel.alignment = .right
      totalLabel.font = PaxTheme.Typography.metric(size: 12, weight: .medium)
      totalLabel.textColor = PaxTheme.Telemetry.textTertiary
      totalLabel.setNumericValue(
        nil, fallback: isEN ? "Blocked · 0 B" : "已拦截 · 0 B", animated: false)
      detailLabel?.stringValue = ""
      detailLabel?.isHidden = true
      trackLayer.isHidden = true
    case .zeroTraffic:
      stopBarSpring()
      setUpDownVisible(false)
      totalLabel.alignment = .right
      totalLabel.font = PaxTheme.Typography.metric(size: 12, weight: .regular)
      totalLabel.textColor = PaxTheme.Telemetry.textTertiary
      totalLabel.setNumericValue(
        nil, fallback: isEN ? "No transfer · 0 B" : "未传输 · 0 B", animated: false)
      detailLabel?.stringValue = ""
      detailLabel?.isHidden = true
      trackLayer.isHidden = true
    case .unknown:
      stopBarSpring()
      setUpDownVisible(false)
      totalLabel.alignment = .right
      totalLabel.font = PaxTheme.Typography.metric(size: 12, weight: .regular)
      totalLabel.textColor = PaxTheme.Telemetry.textTertiary
      totalLabel.setNumericValue(nil, fallback: "—", animated: false)
      detailLabel?.stringValue = ""
      detailLabel?.isHidden = true
      trackLayer.isHidden = true
    }
    if !colorsInitialized {
      refreshColors()
    }
    needsLayout = true
  }

  private func triggerDataPulseSheen() {
    let fullW = bounds.width
    let barH = PaxTheme.Telemetry.grooveHeight
    guard fullW > 20, window != nil, !PaxMotion.reducesMotion, PaxMotion.durationScale > 0 else {
      return
    }
    let beamW = max(36, min(72, fullW * 0.28))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pulseSheen.frame = CGRect(x: -beamW, y: 0, width: beamW, height: barH)
    pulseSheen.opacity = 0
    CATransaction.commit()

    let dur = 0.42 * PaxMotion.durationScale
    let slide = CABasicAnimation(keyPath: "position.x")
    slide.fromValue = -beamW * 0.5
    slide.toValue = fullW + beamW * 0.5
    slide.duration = dur
    slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    slide.preferredFrameRateRange = PaxMotion.frameRateRange120

    let alpha = CAKeyframeAnimation(keyPath: "opacity")
    alpha.values = [Float(0), Float(1), Float(1), Float(0)]
    alpha.keyTimes = [0, 0.15, 0.80, 1.0]
    alpha.duration = dur
    alpha.preferredFrameRateRange = PaxMotion.frameRateRange120

    let group = CAAnimationGroup()
    group.animations = [slide, alpha]
    group.duration = dur
    group.preferredFrameRateRange = PaxMotion.frameRateRange120
    pulseSheen.add(group, forKey: "pax.data.pulse")
  }

  private func stopBarSpring() {
    guard isAnimatingBar else { return }
    isAnimatingBar = false
    TelemetryBarSpringTicker.shared.unregister(self)
  }

  func settleBarImmediately() {
    stopBarSpring()
    displayedUpFrac = springTargetFrac
    layoutBarSegments(upFrac: displayedUpFrac)
  }

  func advanceBarSpring(at now: CFTimeInterval) -> Bool {
    let elapsed = (now - springStartTime) / max(0.01, PaxMotion.durationScale)
    let p = PaxMotion.springProgress(elapsed: elapsed, stiffness: 360, damping: 32)
    let done = elapsed >= Self.barSettleDuration || abs(1.0 - p) < 0.001
    displayedUpFrac =
      done
      ? springTargetFrac
      : max(0, min(1, springStartFrac + (springTargetFrac - springStartFrac) * p))
    layoutBarSegments(upFrac: displayedUpFrac)
    if done {
      isAnimatingBar = false
      return false
    }
    return true
  }

  private func setUpDownVisible(_ visible: Bool) {
    upArrowLabel.isHidden = !visible
    upValueLabel.isHidden = !visible
    sepDotLabel.isHidden = !visible
    downArrowLabel.isHidden = !visible
    downValueLabel.isHidden = !visible
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshColors()
  }

  private func refreshColors() {
    colorsInitialized = true
    effectiveAppearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      trackLayer.backgroundColor = NSColor.clear.cgColor
      energyUp.colors = [
        PaxTheme.Telemetry.uploadStart.cgColor, PaxTheme.Telemetry.uploadEnd.cgColor,
      ]
      energyDown.colors = [
        PaxTheme.Telemetry.downloadStart.cgColor, PaxTheme.Telemetry.downloadEnd.cgColor,
      ]
      quickHost?.layer?.backgroundColor =
        PaxTheme.Telemetry.activeRowFill.withAlphaComponent(0.95).cgColor
      CATransaction.commit()
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    guard onQuickRoute != nil else { return }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    hoverArea = area
    addTrackingArea(area)
  }

  override func mouseEntered(with event: NSEvent) {
    showQuickControlsOnHover()
  }

  override func mouseExited(with event: NSEvent) {
    hideQuickControlsOnExit()
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: 216, height: PaxTheme.Telemetry.rowHeight)
  }

  private func layoutBarSegments(upFrac: Double) {
    guard case .traffic(let up, let down) = mode else { return }
    let fullW = bounds.width
    let barH = PaxTheme.Telemetry.grooveHeight
    guard fullW > 0 else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let splitGap: CGFloat = (up > 0 && down > 0 && fullW > 16) ? 2 : 0
    let usableW = max(0, fullW - splitGap)
    let upW: CGFloat
    if up == 0 {
      upW = 0
    } else if down == 0 {
      upW = usableW
    } else {
      upW = max(6, min(usableW - 6, floor(usableW * upFrac)))
    }
    let downW = down == 0 ? 0 : max(0, usableW - upW)
    energyUp.frame = CGRect(x: 0, y: 0, width: upW, height: barH)
    energyDown.frame = CGRect(x: upW + splitGap, y: 0, width: downW, height: barH)
    energySheen.frame = CGRect(x: 0, y: 0, width: fullW, height: barH * 0.5)
    CATransaction.commit()
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)

    switch mode {
    case .traffic:
      let topH: CGFloat = 17
      let barH = PaxTheme.Telemetry.grooveHeight
      let gap: CGFloat = 7
      let startY = floor((bounds.height - (topH + gap + barH)) / 2)

      let totalW = max(cachedTotalW, totalLabel.intrinsicContentSize.width)
      totalLabel.frame = NSRect(x: 0, y: startY, width: min(totalW, bounds.width), height: topH)

      let subY = startY + 1.5
      let subH: CGFloat = 15
      let arrowW: CGFloat = 10
      let sepW: CGFloat = 10
      let downW = max(cachedDownW, downValueLabel.intrinsicContentSize.width)
      let upW = max(cachedUpW, upValueLabel.intrinsicContentSize.width)
      let minLeft = totalLabel.frame.maxX + 8
      let downX = bounds.width - downW
      let downArrowX = downX - arrowW
      let sepX = downArrowX - sepW
      let upX = sepX - upW
      let upArrowX = upX - arrowW
      if upArrowX >= minLeft {
        upArrowLabel.isHidden = false
        upValueLabel.isHidden = false
        sepDotLabel.isHidden = false
        downArrowLabel.isHidden = false
        downValueLabel.isHidden = false
        upArrowLabel.frame = NSRect(x: upArrowX, y: subY, width: arrowW, height: subH)
        upValueLabel.frame = NSRect(x: upX, y: subY, width: upW, height: subH)
        sepDotLabel.frame = NSRect(x: sepX, y: subY, width: sepW, height: subH)
        downArrowLabel.frame = NSRect(x: downArrowX, y: subY, width: arrowW, height: subH)
        downValueLabel.frame = NSRect(x: downX, y: subY, width: downW, height: subH)
      } else {
        setUpDownVisible(false)
      }

      let barY = startY + topH + gap
      let fullW = bounds.width
      trackLayer.frame = CGRect(x: 0, y: barY, width: fullW, height: barH)
      energyTube.frame = CGRect(x: 0, y: 0, width: fullW, height: barH)
      energyTube.cornerRadius = barH / 2
      layoutBarSegments(upFrac: displayedUpFrac)

    case .dns, .blockedOnly, .zeroTraffic, .unknown:
      let topH: CGFloat = 17
      let subH: CGFloat = 15
      let gap: CGFloat = 2
      if let detailLabel, !detailLabel.isHidden, !detailLabel.stringValue.isEmpty {
        let startY = floor((bounds.height - (topH + gap + subH)) / 2)
        totalLabel.frame = NSRect(x: 0, y: startY, width: bounds.width, height: topH)
        detailLabel.frame = NSRect(x: 0, y: startY + topH + gap, width: bounds.width, height: subH)
      } else {
        totalLabel.frame = NSRect(
          x: 0, y: floor((bounds.height - topH) / 2), width: bounds.width, height: topH)
      }
    }

    if quickHost != nil {
      layoutQuickControls()
    }

    CATransaction.commit()
  }
}
