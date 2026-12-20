import AppKit
import QuartzCore

/// 概览右上「上传 / 下载」实时速率小卡的值输入。
public struct PaxLiveSpeedModel: Equatable, Codable, Sendable {
  public var title: String
  public var value: String
  public var unit: String
  public var peakLabel: String
  public var midLabel: String
  /// 归一化 0...1 的最近采样点（旧→新）；空时画平直基线。
  public var samples: [Double]
  public var active: Bool

  public init(
    title: String = "", value: String = "0", unit: String = "KB/s",
    peakLabel: String = "", midLabel: String = "", samples: [Double] = [], active: Bool = false
  ) {
    self.title = title
    self.value = value
    self.unit = unit
    self.peakLabel = peakLabel
    self.midLabel = midLabel
    self.samples = samples
    self.active = active
  }
}

/// 纯 AppKit 实时速率小卡：顶部语义色点 + 速率大数 + 参考刻度，底部全宽平滑面积波形。
@MainActor
public final class PaxLiveSpeedCard: PaxCard {
  public enum Direction { case upload, download }

  private let direction: Direction
  private var model = PaxLiveSpeedModel()
  private var hasApplied = false

  private let dot = NSView()
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5, weight: .medium), secondary: true)
  private let valueLabel = PaxAnimatedMetricLabel(
    font: NSFont.monospacedDigitSystemFont(ofSize: 24, weight: .semibold))
  private let unitLabel = PaxText.label(
    "KB/s", font: PaxTheme.Typography.label(size: 11.5, weight: .medium), secondary: true)
  private let peakLabel = PaxText.label(
    "", font: PaxTheme.Dashboard.readoutFont(size: 9.5), secondary: true)
  private let midLabel = PaxText.label(
    "", font: PaxTheme.Dashboard.readoutFont(size: 9.5), secondary: true)
  private let sparkline: PaxLiveSparklineView

  public override var isFlipped: Bool { true }

  public init(direction: Direction, identifier: String) {
    self.direction = direction
    let accent =
      direction == .upload ? PaxTheme.DashboardColor.amber : PaxTheme.DashboardColor.green
    self.sparkline = PaxLiveSparklineView(color: accent)
    super.init(insets: NSEdgeInsets(), style: .currentRoute)
    wantsLayer = true
    layer?.masksToBounds = true
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3
    dot.layer?.backgroundColor = accent.cgColor
    peakLabel.alignment = .right
    midLabel.alignment = .right
    peakLabel.textColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.72)
    midLabel.textColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.72)
    for view in [dot, titleLabel, valueLabel, unitLabel, peakLabel, midLabel, sparkline] {
      addSubview(view)
    }
    setAccessibilityIdentifier(identifier)
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  public func apply(_ model: PaxLiveSpeedModel) {
    guard !hasApplied || self.model != model else { return }
    let prev = self.model
    let first = !hasApplied
    hasApplied = true
    self.model = model
    var layoutChanged = first
    if first || prev.title != model.title {
      titleLabel.stringValue = model.title
      layoutChanged = true
    }
    if first || prev.value != model.value || prev.unit != model.unit {
      valueLabel.setDisplayNumber(model.value, animated: !first && prev.unit == model.unit)
      layoutChanged = true
    }
    if first || prev.unit != model.unit {
      unitLabel.stringValue = model.unit
      layoutChanged = true
    }
    if first || prev.peakLabel != model.peakLabel {
      peakLabel.stringValue = model.peakLabel
    }
    if first || prev.midLabel != model.midLabel {
      midLabel.stringValue = model.midLabel
    }
    sparkline.apply(samples: model.samples, active: model.active)
    if layoutChanged {
      needsLayout = true
    }
  }

  public override func layout() {
    super.layout()
    let padX: CGFloat = 15
    let padTop: CGFloat = 11
    let innerW = max(1, bounds.width - padX * 2)

    dot.frame = NSRect(x: padX, y: padTop + 4, width: 6, height: 6)
    let titleSize = titleLabel.intrinsicContentSize
    titleLabel.frame = NSRect(
      x: dot.frame.maxX + 5, y: padTop, width: min(titleSize.width, innerW * 0.55),
      height: titleSize.height)

    let scaleW = min(98, innerW * 0.50)
    peakLabel.frame = NSRect(x: bounds.width - padX - scaleW, y: padTop + 1, width: scaleW, height: 14)
    midLabel.frame = NSRect(
      x: bounds.width - padX - scaleW, y: peakLabel.frame.maxY + 1, width: scaleW, height: 13)

    let valSize = valueLabel.intrinsicContentSize
    let unitSize = unitLabel.intrinsicContentSize
    let numY = titleLabel.frame.maxY + 3
    let unitW = ceil(unitSize.width) + 4
    let maxValW = max(1, innerW - unitW - 4)
    valueLabel.frame = NSRect(
      x: padX, y: numY, width: min(ceil(valSize.width) + 4, maxValW), height: valSize.height)
    unitLabel.frame = NSRect(
      x: valueLabel.frame.maxX + 2, y: valueLabel.frame.maxY - unitSize.height - 3,
      width: unitW, height: unitSize.height)

    let sparkH: CGFloat = 34
    sparkline.frame = NSRect(
      x: 0, y: max(valueLabel.frame.maxY + 2, bounds.height - sparkH),
      width: bounds.width, height: sparkH)
  }
}

/// GPU 合成平滑面积波形视图（三次贝塞尔样条，零离屏位图开销）。
@MainActor
private final class PaxLiveSparklineView: NSView {
  private let accent: NSColor
  private var samples: [Double] = []
  private var active = false
  private let lineLayer = CAShapeLayer()
  private let fillMask = CAShapeLayer()
  private let gradientLayer = CAGradientLayer()
  private var lastPathSize: CGSize = .zero
  private var lastSampleCount = 0
  private var pathDirty = true

  override var isFlipped: Bool { true }

  init(color: NSColor) {
    self.accent = color
    super.init(frame: .zero)
    wantsLayer = true
    lineLayer.fillColor = nil
    lineLayer.lineWidth = 1.8
    lineLayer.lineCap = .round
    lineLayer.lineJoin = .round
    gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
    gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
    gradientLayer.mask = fillMask
    layer?.addSublayer(gradientLayer)
    layer?.addSublayer(lineLayer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(samples: [Double], active: Bool) {
    self.samples = samples
    self.active = active
    pathDirty = true
    if bounds.width > 1 && bounds.height > 1 {
      lastPathSize = bounds.size
      pathDirty = false
      rebuildPath()
    }
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradientLayer.frame = bounds
    lineLayer.frame = bounds
    fillMask.frame = bounds
    if pathDirty || bounds.size != lastPathSize {
      lastPathSize = bounds.size
      pathDirty = false
      rebuildPath()
    }
    CATransaction.commit()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }

  private func updateColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let stroke = active ? accent : accent.withAlphaComponent(0.45)
      lineLayer.strokeColor = stroke.cgColor
      gradientLayer.colors = [
        stroke.withAlphaComponent(active ? 0.20 : 0.10).cgColor,
        stroke.withAlphaComponent(0.01).cgColor,
      ]
    }
  }

  private func rebuildPath() {
    updateColors()
    guard bounds.width > 2, bounds.height > 2 else { return }
    let w = bounds.width
    let h = bounds.height
    let padTop: CGFloat = 4
    let padBottom: CGFloat = 6
    let usableH = max(1, h - padTop - padBottom)
    let pts: [CGPoint]
    if samples.count >= 2 {
      let denom = CGFloat(samples.count - 1)
      pts = samples.enumerated().map { idx, val in
        let clamped = min(1, max(0, val))
        let x = CGFloat(idx) / denom * w
        let y = padTop + (1 - CGFloat(clamped)) * usableH
        return CGPoint(x: x, y: y)
      }
    } else {
      let y = h - padBottom
      pts = [CGPoint(x: 0, y: y), CGPoint(x: w, y: y)]
    }

    let line = CGMutablePath()
    line.move(to: pts[0])
    for i in 0..<(pts.count - 1) {
      let p0 = pts[max(0, i - 1)]
      let p1 = pts[i]
      let p2 = pts[i + 1]
      let p3 = pts[min(pts.count - 1, i + 2)]
      let cp1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
      let cp2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
      line.addCurve(to: p2, control1: cp1, control2: cp2)
    }

    let area = line.mutableCopy() ?? CGMutablePath()
    area.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: h))
    area.addLine(to: CGPoint(x: pts[0].x, y: h))
    area.closeSubpath()

    let canAnimatePath =
      window != nil && !PaxMotion.reducesMotion && lastSampleCount == samples.count
      && samples.count >= 2 && lineLayer.path != nil && fillMask.path != nil
    lastSampleCount = samples.count

    if canAnimatePath {
      let prevLine = lineLayer.presentation()?.path ?? lineLayer.path
      let prevArea = fillMask.presentation()?.path ?? fillMask.path
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      lineLayer.path = line
      fillMask.path = area
      CATransaction.commit()
      let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
      let lineAnim = CABasicAnimation(keyPath: "path")
      lineAnim.fromValue = prevLine
      lineAnim.toValue = line
      lineAnim.duration = 0.20
      lineAnim.timingFunction = timing
      lineLayer.add(lineAnim, forKey: "pax.spark.line")
      let areaAnim = CABasicAnimation(keyPath: "path")
      areaAnim.fromValue = prevArea
      areaAnim.toValue = area
      areaAnim.duration = 0.20
      areaAnim.timingFunction = timing
      fillMask.add(areaAnim, forKey: "pax.spark.area")
    } else {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      lineLayer.path = line
      fillMask.path = area
      CATransaction.commit()
    }
  }
}
