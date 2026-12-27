import AppKit
import PaxCore
import PaxUI
import QuartzCore

/// Col 2: 120fps 内容自适应延迟微仓（框宽弹簧伸缩 + 色温柔切 + 曲线平滑过渡）。
@MainActor
final class TelemetryLatencyCell: NSView {
  enum SlotStyle: Equatable, Hashable {
    case normal
    case warn
    case error
    case allTimeout
    case plainMuted
  }

  enum SubTone: Equatable, Hashable {
    case warn, error, muted
  }

  struct Model: Equatable, Hashable {
    let text: String
    let rawMS: UInt64?
    let slotStyle: SlotStyle
    let subNote: String
    let subTone: SubTone
    let sparkline: [Double]
    let sparklineDirect: Bool
  }

  private static let valueFont = PaxTheme.Typography.metric(size: 12, weight: .semibold)

  private let slotBg = CAGradientLayer()
  private let slotInnerShadow = CAGradientLayer()
  private let statusDot = CALayer()
  private let valueLabel = PaxAnimatedMetricLabel(
    font: TelemetryLatencyCell.valueFont,
    color: PaxTheme.Telemetry.textPrimary,
    alignment: .left,
    format: { val in
      DashboardColumnFormatting.latencyText(UInt64(max(0, val.rounded())))
    })
  private let noteLabel = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: 11, weight: .medium))

  private let sparkHost = CALayer()
  private let sparkAreaMask = CAShapeLayer()
  private let sparkAreaGrad = CAGradientLayer()
  private let sparkStroke = CAShapeLayer()
  private let sparkEndDot = CALayer()

  private var model: Model
  private var currentRowID: String
  private var cachedTextWidth: CGFloat = 12
  private var lastColorKey: (SlotStyle, SubTone, Bool)?
  private var lastSparkPoints: [Double] = []
  private var lastSparkSize: CGSize = .zero
  private var pendingSlotAnimation = false
  private var pendingSparkAnimation = false

  init(_ model: Model, rowID: String = "") {
    self.model = model
    self.currentRowID = rowID
    super.init(frame: .zero)
    wantsLayer = true

    slotBg.cornerRadius = PaxTheme.Telemetry.wellRadius
    slotBg.cornerCurve = .continuous
    slotBg.borderWidth = 0.75
    slotBg.startPoint = CGPoint(x: 0.5, y: 0)
    slotBg.endPoint = CGPoint(x: 0.5, y: 1)
    slotBg.masksToBounds = true
    layer?.addSublayer(slotBg)

    slotInnerShadow.startPoint = CGPoint(x: 0.5, y: 0)
    slotInnerShadow.endPoint = CGPoint(x: 0.5, y: 1)
    slotBg.addSublayer(slotInnerShadow)

    statusDot.cornerRadius = 2.75
    layer?.addSublayer(statusDot)

    valueLabel.alignment = .left
    valueLabel.lineBreakMode = .byClipping
    addSubview(valueLabel)

    noteLabel.alignment = .left
    noteLabel.lineBreakMode = .byTruncatingTail
    addSubview(noteLabel)

    sparkAreaGrad.startPoint = CGPoint(x: 0.5, y: 0)
    sparkAreaGrad.endPoint = CGPoint(x: 0.5, y: 1)
    sparkAreaGrad.mask = sparkAreaMask
    sparkHost.addSublayer(sparkAreaGrad)

    sparkStroke.fillColor = nil
    sparkStroke.lineWidth = 1.6
    sparkStroke.lineCap = .round
    sparkStroke.lineJoin = .round
    sparkHost.addSublayer(sparkStroke)

    sparkEndDot.cornerRadius = 2.2
    sparkHost.addSublayer(sparkEndDot)
    layer?.addSublayer(sparkHost)

    apply(model, rowID: rowID, animated: false)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func apply(_ next: Model, rowID: String = "", animated: Bool = false) {
    let sameRow = !rowID.isEmpty && rowID == currentRowID
    let canAnimate =
      sameRow && animated && window != nil && !PaxMotion.reducesMotion && PaxMotion.durationScale > 0
    let prevStyle = model.slotStyle
    let prevDotHidden = statusDot.isHidden
    let prevText = model.text
    let prevSpark = model.sparkline

    currentRowID = rowID
    model = next

    if prevText != next.text || cachedTextWidth == 12 {
      cachedTextWidth =
        ceil((next.text as NSString).size(withAttributes: [.font: Self.valueFont]).width) + 2
    }
    if let ms = next.rawMS, ms > 0, next.slotStyle != .allTimeout && next.slotStyle != .plainMuted {
      valueLabel.setNumericValue(Double(ms), fallback: next.text, animated: canAnimate)
    } else {
      valueLabel.setNumericValue(nil, fallback: next.text, animated: false)
    }
    if noteLabel.stringValue != next.subNote {
      noteLabel.stringValue = next.subNote
    }
    noteLabel.isHidden = next.subNote.isEmpty
    slotBg.isHidden = next.slotStyle == .plainMuted
    let nextDotHidden = !(next.slotStyle == .warn || next.slotStyle == .error)
    statusDot.isHidden = nextDotHidden
    sparkHost.isHidden = next.sparkline.count < 2

    if canAnimate && prevDotHidden && !nextDotHidden {
      let pop = CATransform3DMakeScale(0.35, 0.35, 1)
      PaxMotion.animateLayer(
        statusDot, keyPath: "transform", from: pop, to: CATransform3DIdentity,
        preset: .snappy, key: "pax.dot.pop")
    }

    let colorKey = (next.slotStyle, next.subTone, next.sparklineDirect)
    let colorChanged = lastColorKey.map { $0 != colorKey } ?? true
    if colorChanged {
      refreshColors(animated: canAnimate && prevStyle != next.slotStyle && !slotBg.isHidden)
    }

    if canAnimate && (prevText != next.text || prevStyle != next.slotStyle) {
      pendingSlotAnimation = true
    }
    if canAnimate && next.sparkline.count >= 2 && next.sparkline != prevSpark {
      pendingSparkAnimation = true
    }
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    lastColorKey = nil
    refreshColors(animated: false)
  }

  private func refreshColors(animated: Bool) {
    lastColorKey = (model.slotStyle, model.subTone, model.sparklineDirect)
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let prevColors = slotBg.presentation()?.colors ?? slotBg.colors
      let prevBorder = slotBg.presentation()?.borderColor ?? slotBg.borderColor

      CATransaction.begin()
      CATransaction.setDisableActions(true)

      slotInnerShadow.colors = [
        PaxTheme.Telemetry.slotInnerShadow.cgColor,
        NSColor.clear.cgColor,
      ]

      let nextColors: [CGColor]?
      let nextBorder: CGColor?
      switch model.slotStyle {
      case .normal:
        nextColors = [PaxTheme.Telemetry.slotTop.cgColor, PaxTheme.Telemetry.slotBottom.cgColor]
        nextBorder = PaxTheme.Telemetry.slotBorder.cgColor
        valueLabel.textColor = PaxTheme.Telemetry.textPrimary
      case .warn:
        nextColors = [
          PaxTheme.Telemetry.slotWarnTop.cgColor, PaxTheme.Telemetry.slotWarnBottom.cgColor,
        ]
        nextBorder = PaxTheme.Telemetry.slotWarnBorder.cgColor
        valueLabel.textColor = PaxTheme.Telemetry.warnText
        statusDot.backgroundColor = PaxTheme.Telemetry.warnDot.cgColor
      case .error, .allTimeout:
        nextColors = [
          PaxTheme.Telemetry.slotErrTop.cgColor, PaxTheme.Telemetry.slotErrBottom.cgColor,
        ]
        nextBorder = PaxTheme.Telemetry.slotErrBorder.cgColor
        valueLabel.textColor = PaxTheme.Telemetry.errorText
        statusDot.backgroundColor = PaxTheme.Telemetry.errorDot.cgColor
      case .plainMuted:
        nextColors = nil
        nextBorder = nil
        valueLabel.textColor = PaxTheme.Telemetry.textTertiary
      }
      if let nextColors { slotBg.colors = nextColors }
      if let nextBorder { slotBg.borderColor = nextBorder }

      switch model.subTone {
      case .error: noteLabel.textColor = PaxTheme.Telemetry.errorText
      case .warn: noteLabel.textColor = PaxTheme.Telemetry.warnText
      case .muted: noteLabel.textColor = PaxTheme.Telemetry.textTertiary
      }

      let strokeColor: NSColor
      let fillColor: NSColor
      if model.slotStyle == .error || model.slotStyle == .allTimeout {
        strokeColor = PaxTheme.Telemetry.errorDot
        fillColor = PaxTheme.Telemetry.errorDot
      } else if model.slotStyle == .warn {
        strokeColor = PaxTheme.Telemetry.warnDot
        fillColor = PaxTheme.Telemetry.warnDot
      } else if model.sparklineDirect {
        strokeColor = PaxTheme.Telemetry.directText
        fillColor = PaxTheme.Telemetry.directBarStart
      } else {
        strokeColor = PaxTheme.Telemetry.proxyText
        fillColor = PaxTheme.Telemetry.proxyBarStart
      }
      sparkStroke.strokeColor = strokeColor.cgColor
      sparkEndDot.backgroundColor = strokeColor.cgColor
      sparkAreaGrad.colors = [
        fillColor.withAlphaComponent(0.22).cgColor,
        fillColor.withAlphaComponent(0.0).cgColor,
      ]
      CATransaction.commit()

      if animated, let nextColors, let prevColors {
        let colorAnim = CABasicAnimation(keyPath: "colors")
        colorAnim.fromValue = prevColors
        colorAnim.toValue = nextColors
        colorAnim.duration = 0.18 * PaxMotion.durationScale
        colorAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        colorAnim.preferredFrameRateRange = PaxMotion.frameRateRange120
        slotBg.add(colorAnim, forKey: "pax.slot.colors")
      }
      if animated, let nextBorder, let prevBorder {
        let borderAnim = CABasicAnimation(keyPath: "borderColor")
        borderAnim.fromValue = prevBorder
        borderAnim.toValue = nextBorder
        borderAnim.duration = 0.18 * PaxMotion.durationScale
        borderAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        borderAnim.preferredFrameRateRange = PaxMotion.frameRateRange120
        slotBg.add(borderAnim, forKey: "pax.slot.border")
      }
    }
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: model.sparkline.count >= 2 ? 136 : 86, height: PaxTheme.Telemetry.rowHeight)
  }

  override func layout() {
    super.layout()
    let animateSlot = pendingSlotAnimation
    let animateSpark = pendingSparkAnimation
    pendingSlotAnimation = false
    pendingSparkAnimation = false

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    let slotH = PaxTheme.Telemetry.wellHeight
    let noteH: CGFloat = 14
    let gap: CGFloat = 3.5
    let hasSpark = model.sparkline.count >= 2
    let spW: CGFloat = 46
    let spGap: CGFloat = 8
    let showSpark = hasSpark && bounds.width >= spW + spGap + 44

    let slotX: CGFloat = showSpark ? (spW + spGap) : 0
    let availW = max(24, bounds.width - slotX)
    let slotY =
      noteLabel.isHidden
      ? floor((bounds.height - slotH) / 2)
      : floor((bounds.height - (slotH + gap + noteH)) / 2)

    let textH: CGFloat = 15
    let textY = slotY + floor((slotH - textH) / 2)

    if model.slotStyle == .plainMuted {
      valueLabel.alignment = .left
      valueLabel.frame = NSRect(x: slotX + 2, y: textY, width: max(12, availW - 2), height: textH)
    } else {
      let showDot = !statusDot.isHidden
      let padX: CGFloat = 8
      let dotSz: CGFloat = 5.5
      let dotGap: CGFloat = 5
      let dotExtra: CGFloat = showDot ? (dotSz + dotGap) : 0
      let naturalW = ceil(padX * 2 + dotExtra + cachedTextWidth)
      let slotW = min(availW, max(36, naturalW))
      let slotRect = CGRect(x: slotX, y: slotY, width: slotW, height: slotH)

      let prevBounds = slotBg.presentation()?.bounds ?? slotBg.bounds
      let prevPos = slotBg.presentation()?.position ?? slotBg.position
      slotBg.frame = slotRect
      slotInnerShadow.frame = CGRect(x: 0, y: 0, width: slotW, height: 1.5)
      if animateSlot && prevBounds.width > 0 && abs(prevBounds.width - slotRect.width) > 0.5 {
        PaxMotion.animateLayer(
          slotBg, keyPath: "bounds", from: prevBounds, to: slotBg.bounds,
          preset: .snappy, key: "pax.slot.bounds")
        PaxMotion.animateLayer(
          slotBg, keyPath: "position", from: prevPos, to: slotBg.position,
          preset: .snappy, key: "pax.slot.pos")
      }

      if showDot {
        statusDot.frame = CGRect(
          x: slotX + padX,
          y: slotY + floor((slotH - dotSz) / 2),
          width: dotSz, height: dotSz)
        let textX = slotX + padX + dotSz + dotGap
        valueLabel.alignment = .left
        valueLabel.frame = NSRect(
          x: textX, y: textY, width: max(0, slotRect.maxX - padX - textX + 2), height: textH)
      } else {
        valueLabel.alignment = .center
        valueLabel.frame = NSRect(x: slotX + 2, y: textY, width: max(0, slotW - 4), height: textH)
      }
    }

    if !noteLabel.isHidden {
      noteLabel.alignment = .left
      noteLabel.frame = NSRect(
        x: slotX, y: slotY + slotH + gap, width: max(0, bounds.width - slotX), height: noteH)
    }

    if showSpark {
      sparkHost.isHidden = false
      let spH: CGFloat = 20
      let spY = floor((bounds.height - spH) / 2)
      sparkHost.frame = CGRect(x: 0, y: spY, width: spW, height: spH)
      sparkAreaGrad.frame = sparkHost.bounds
      if lastSparkPoints != model.sparkline || lastSparkSize != sparkHost.bounds.size {
        let canMorph =
          animateSpark && lastSparkSize == sparkHost.bounds.size
          && lastSparkPoints.count == model.sparkline.count
        rebuildSparkline(in: sparkHost.bounds, animated: canMorph)
      }
    } else {
      sparkHost.isHidden = true
    }

    CATransaction.commit()
  }

  private func rebuildSparkline(in rect: CGRect, animated: Bool) {
    let pts = model.sparkline
    guard pts.count >= 2 else { return }
    let prevStroke = sparkStroke.presentation()?.path ?? sparkStroke.path
    let prevArea = sparkAreaMask.presentation()?.path ?? sparkAreaMask.path
    lastSparkPoints = pts
    lastSparkSize = rect.size

    let pad: CGFloat = 2
    let maxV = max(pts.max() ?? 10, 10)
    let minV = min(pts.min() ?? 0, 0)
    let span = max(maxV - minV, 1)
    let linePath = CGMutablePath()
    let areaPath = CGMutablePath()
    var lastPt = CGPoint.zero
    for (idx, v) in pts.enumerated() {
      let x = pad + (CGFloat(idx) / CGFloat(pts.count - 1)) * max(1, rect.width - pad * 2)
      let y = rect.height - pad - CGFloat((v - minV) / span) * max(1, rect.height - pad * 2)
      let p = CGPoint(x: x, y: y)
      if idx == 0 {
        linePath.move(to: p)
        areaPath.move(to: CGPoint(x: x, y: rect.height))
        areaPath.addLine(to: p)
      } else {
        linePath.addLine(to: p)
        areaPath.addLine(to: p)
      }
      lastPt = p
    }
    areaPath.addLine(to: CGPoint(x: lastPt.x, y: rect.height))
    areaPath.closeSubpath()

    let prevDotPos = sparkEndDot.presentation()?.position ?? sparkEndDot.position
    sparkStroke.path = linePath
    sparkAreaMask.path = areaPath
    sparkEndDot.frame = CGRect(x: lastPt.x - 2.2, y: lastPt.y - 2.2, width: 4.4, height: 4.4)

    if animated, let prevStroke, let prevArea {
      let strokeAnim = CABasicAnimation(keyPath: "path")
      strokeAnim.fromValue = prevStroke
      strokeAnim.toValue = linePath
      strokeAnim.duration = 0.22 * PaxMotion.durationScale
      strokeAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
      strokeAnim.preferredFrameRateRange = PaxMotion.frameRateRange120
      sparkStroke.add(strokeAnim, forKey: "pax.spark.line")

      let areaAnim = CABasicAnimation(keyPath: "path")
      areaAnim.fromValue = prevArea
      areaAnim.toValue = areaPath
      areaAnim.duration = 0.22 * PaxMotion.durationScale
      areaAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
      areaAnim.preferredFrameRateRange = PaxMotion.frameRateRange120
      sparkAreaMask.add(areaAnim, forKey: "pax.spark.area")

      PaxMotion.animateLayer(
        sparkEndDot, keyPath: "position", from: prevDotPos, to: sparkEndDot.position,
        preset: .snappy, key: "pax.spark.dot")
    }
  }
}
