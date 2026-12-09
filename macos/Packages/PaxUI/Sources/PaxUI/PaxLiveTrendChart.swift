import AppKit
import QuartzCore

/// Structured hover payload returned by `PaxLiveTrendChart.hoverFormatter`.
public struct PaxLiveTrendHoverInfo: Equatable, Sendable {
  public let title: String
  public let metricLabel: String
  public let valueText: String

  public init(title: String, metricLabel: String, valueText: String) {
    self.title = title
    self.metricLabel = metricLabel
    self.valueText = valueText
  }
}

/// Reusable 120Hz GPU-composited smooth trend chart (monotone cubic spline + fading area gradient +
/// endpoint dot + optional top hairline & right-aligned window caption + structured hover readout).
/// Uses a fixed 96-segment topology so live updates morph smoothly via `CABasicAnimation` with 0 CPU `draw(_:)`.
@MainActor
public final class PaxLiveTrendChart: NSView {
  private let hairline = NSBox()
  private let captionLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let plotHost = NSView()

  private let fillGradient = CAGradientLayer()
  private let fillMask = CAShapeLayer()
  private let lineLayer = CAShapeLayer()
  private let endpointDot = CALayer()
  private let hoverLine = CAShapeLayer()
  private let hoverDot = CALayer()

  private let hoverCard = NSVisualEffectView()
  private let hoverDotView = PaxLegendDot(color: PaxTheme.Color.accent)
  private let hoverTitleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 10, weight: .medium), secondary: true)
  private let hoverMetricLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11, weight: .regular), secondary: true)
  private let hoverValueLabel = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: 11, weight: .semibold))

  private var rawValues: [Double] = []
  private var plottedPoints: [CGPoint] = []
  private var strokeColor: NSColor = PaxTheme.Color.accent
  private var minScale: Double = 1
  private var baselineZero: Bool = true
  private var smoothKernel: Bool = true
  private var hasRendered = false
  private var lastPlotBounds = CGRect.zero
  private var hoverIndex: Int?
  private var trackingArea: NSTrackingArea?

  private static let morphSegments = 96

  public var hoverFormatter: ((_ index: Int, _ count: Int, _ value: Double) -> PaxLiveTrendHoverInfo)?

  public var showsTopHairline: Bool = true {
    didSet { hairline.isHidden = !showsTopHairline }
  }

  public var caption: String = "" {
    didSet {
      if captionLabel.stringValue != caption { captionLabel.stringValue = caption }
      captionLabel.isHidden = caption.isEmpty
    }
  }

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    hairline.boxType = .separator
    hairline.translatesAutoresizingMaskIntoConstraints = false

    captionLabel.alignment = .right
    captionLabel.isHidden = true
    captionLabel.translatesAutoresizingMaskIntoConstraints = false

    plotHost.wantsLayer = true
    plotHost.layer?.masksToBounds = false
    plotHost.translatesAutoresizingMaskIntoConstraints = false

    // Non-flipped CALayer: y=1 is top, y=0 is bottom (fade top -> bottom under the curve).
    fillGradient.startPoint = CGPoint(x: 0.5, y: 1)
    fillGradient.endPoint = CGPoint(x: 0.5, y: 0)
    fillGradient.mask = fillMask

    lineLayer.fillColor = nil
    lineLayer.lineCap = .round
    lineLayer.lineJoin = .round
    lineLayer.lineWidth = PaxTheme.ChartPlot.lineWidth

    endpointDot.isHidden = true

    hoverLine.fillColor = nil
    hoverLine.lineWidth = 1
    hoverLine.lineDashPattern = [3, 3]
    hoverLine.isHidden = true

    hoverDot.borderWidth = 2
    hoverDot.isHidden = true

    plotHost.layer?.addSublayer(fillGradient)
    plotHost.layer?.addSublayer(lineLayer)
    plotHost.layer?.addSublayer(hoverLine)
    plotHost.layer?.addSublayer(endpointDot)
    plotHost.layer?.addSublayer(hoverDot)

    setupHoverCard()

    addSubview(hairline)
    addSubview(captionLabel)
    addSubview(plotHost)
    addSubview(hoverCard)

    NSLayoutConstraint.activate([
      hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
      hairline.topAnchor.constraint(equalTo: topAnchor),

      captionLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
      captionLabel.topAnchor.constraint(equalTo: hairline.bottomAnchor, constant: 4),

      plotHost.leadingAnchor.constraint(equalTo: leadingAnchor),
      plotHost.trailingAnchor.constraint(equalTo: trailingAnchor),
      plotHost.topAnchor.constraint(equalTo: hairline.bottomAnchor, constant: 14),
      plotHost.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }

  private func setupHoverCard() {
    hoverCard.material = .popover
    hoverCard.blendingMode = .withinWindow
    hoverCard.state = .active
    hoverCard.wantsLayer = true
    hoverCard.layer?.cornerRadius = 7
    hoverCard.layer?.cornerCurve = .continuous
    hoverCard.layer?.borderWidth = 0.5
    hoverCard.layer?.shadowOpacity = 0.14
    hoverCard.layer?.shadowRadius = 6
    hoverCard.layer?.shadowOffset = CGSize(width: 0, height: -2)
    hoverCard.isHidden = true

    let valueRow = NSStackView(views: [hoverDotView, hoverMetricLabel, hoverValueLabel])
    valueRow.orientation = .horizontal
    valueRow.alignment = .centerY
    valueRow.spacing = 5

    let stack = NSStackView(views: [hoverTitleLabel, valueRow])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 2
    stack.translatesAutoresizingMaskIntoConstraints = false
    hoverCard.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: hoverCard.leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: hoverCard.trailingAnchor, constant: -8),
      stack.topAnchor.constraint(equalTo: hoverCard.topAnchor, constant: 5),
      stack.bottomAnchor.constraint(equalTo: hoverCard.bottomAnchor, constant: -5),
    ])
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingArea { removeTrackingArea(existing) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  public override func mouseMoved(with event: NSEvent) {
    guard !plottedPoints.isEmpty else {
      clearHover()
      return
    }
    let pt = plotHost.convert(event.locationInWindow, from: nil)
    guard pt.x >= -4 && pt.x <= plotHost.bounds.width + 4 && pt.y >= -6
      && pt.y <= plotHost.bounds.height + 14
    else {
      clearHover()
      return
    }
    var bestIdx = 0
    var bestDist = CGFloat.greatestFiniteMagnitude
    for (i, p) in plottedPoints.enumerated() {
      let d = abs(p.x - pt.x)
      if d < bestDist {
        bestDist = d
        bestIdx = i
      }
    }
    hoverIndex = bestIdx
    updateHoverOverlay()
  }

  public override func mouseExited(with event: NSEvent) {
    clearHover()
  }

  private func clearHover() {
    guard hoverIndex != nil || !hoverCard.isHidden else { return }
    hoverIndex = nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    hoverLine.isHidden = true
    hoverDot.isHidden = true
    CATransaction.commit()
    hoverCard.isHidden = true
  }

  public func update(
    values: [Double],
    color: NSColor,
    caption: String? = nil,
    minScale: Double = 1,
    baselineZero: Bool = true,
    smooth: Bool = true,
    animate: Bool = true
  ) {
    if let caption { self.caption = caption }
    rawValues = values
    strokeColor = color
    self.minScale = max(minScale, 0.0001)
    self.baselineZero = baselineZero
    self.smoothKernel = smooth
    render(animate: animate)
  }

  public override func layout() {
    super.layout()
    render(animate: false)
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    render(animate: false)
  }

  private func render(animate: Bool) {
    let bounds = plotHost.bounds
    guard bounds.width > 8, bounds.height > 8 else { return }
    let plot = CGRect(
      x: 2, y: 4, width: bounds.width - 8, height: bounds.height - 8)
    let sizeChanged = lastPlotBounds != bounds
    lastPlotBounds = bounds

    effectiveAppearance.performAsCurrentDrawingAppearance {
      let cgColor = strokeColor.cgColor
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      fillGradient.frame = bounds
      fillMask.frame = bounds
      lineLayer.frame = bounds
      hoverLine.frame = bounds
      lineLayer.strokeColor = cgColor
      hoverLine.strokeColor = NSColor.separatorColor.cgColor
      hoverCard.layer?.borderColor = NSColor.separatorColor.cgColor
      fillGradient.colors = [
        cgColor.copy(alpha: PaxTheme.ChartPlot.fadingAreaOpacity) ?? cgColor,
        cgColor.copy(alpha: 0) ?? cgColor,
      ]
      CATransaction.commit()

      guard !rawValues.isEmpty else {
        plottedPoints = []
        clearHover()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lineLayer.path = nil
        fillMask.path = nil
        endpointDot.isHidden = true
        CATransaction.commit()
        hasRendered = false
        return
      }

      let series = smoothKernel ? Self.gentleSmooth(rawValues) : rawValues
      let rawMax = series.max() ?? 0
      let rawMin = series.min() ?? 0
      let low: Double
      let high: Double
      if baselineZero {
        low = 0
        high = max(minScale, rawMax * 1.12)
      } else {
        let span = max(minScale, (rawMax - rawMin) * 1.4)
        let mid = (rawMax + rawMin) / 2
        low = max(0, mid - span / 2)
        high = low + span
      }

      let pts = Self.mapPoints(series, plot: plot, low: low, high: high)
      plottedPoints = pts

      if pts.count == 1 {
        let pt = pts[0]
        let r: CGFloat = 3.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lineLayer.removeAllAnimations()
        fillMask.removeAllAnimations()
        lineLayer.path = nil
        fillMask.path = nil
        endpointDot.frame = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
        endpointDot.cornerRadius = r
        endpointDot.backgroundColor = cgColor
        endpointDot.isHidden = false
        CATransaction.commit()
        hasRendered = true
        updateHoverOverlay()
        return
      }

      let sampled = Self.resampleMonotoneCubic(pts, count: Self.morphSegments)
      let strokePath = CGMutablePath()
      strokePath.move(to: sampled[0])
      for pt in sampled.dropFirst() { strokePath.addLine(to: pt) }

      let areaPath = CGMutablePath()
      areaPath.move(to: sampled[0])
      for pt in sampled.dropFirst() { areaPath.addLine(to: pt) }
      areaPath.addLine(to: CGPoint(x: sampled[sampled.count - 1].x, y: plot.minY))
      areaPath.addLine(to: CGPoint(x: sampled[0].x, y: plot.minY))
      areaPath.closeSubpath()

      let endPt = sampled[sampled.count - 1]
      let dotR: CGFloat = 3.2
      let dotFrame = CGRect(x: endPt.x - dotR, y: endPt.y - dotR, width: dotR * 2, height: dotR * 2)

      let shouldAnimate =
        animate && hasRendered && !sizeChanged
        && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      if shouldAnimate,
        let prevStroke = lineLayer.presentation()?.path ?? lineLayer.path,
        let prevArea = fillMask.presentation()?.path ?? fillMask.path
      {
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        let duration: CFTimeInterval = 0.28

        let strokeAnim = CABasicAnimation(keyPath: "path")
        strokeAnim.fromValue = prevStroke
        strokeAnim.toValue = strokePath
        strokeAnim.duration = duration
        strokeAnim.timingFunction = timing
        lineLayer.add(strokeAnim, forKey: "morph")

        let areaAnim = CABasicAnimation(keyPath: "path")
        areaAnim.fromValue = prevArea
        areaAnim.toValue = areaPath
        areaAnim.duration = duration
        areaAnim.timingFunction = timing
        fillMask.add(areaAnim, forKey: "morph")

        if !endpointDot.isHidden {
          let prevPos = endpointDot.presentation()?.position ?? endpointDot.position
          let posAnim = CABasicAnimation(keyPath: "position")
          posAnim.fromValue = NSValue(point: prevPos)
          posAnim.toValue = NSValue(point: CGPoint(x: dotFrame.midX, y: dotFrame.midY))
          posAnim.duration = duration
          posAnim.timingFunction = timing
          endpointDot.add(posAnim, forKey: "morph")
        }
      } else {
        lineLayer.removeAllAnimations()
        fillMask.removeAllAnimations()
        endpointDot.removeAllAnimations()
      }

      CATransaction.begin()
      CATransaction.setDisableActions(true)
      lineLayer.path = strokePath
      fillMask.path = areaPath
      endpointDot.frame = dotFrame
      endpointDot.cornerRadius = dotR
      endpointDot.backgroundColor = cgColor
      endpointDot.isHidden = false
      CATransaction.commit()
      hasRendered = true
      updateHoverOverlay()
    }
  }

  private func updateHoverOverlay() {
    guard let idx = hoverIndex, idx >= 0, idx < plottedPoints.count, idx < rawValues.count else {
      clearHover()
      return
    }
    let pt = plottedPoints[idx]
    let rawVal = rawValues[idx]
    let info: PaxLiveTrendHoverInfo
    if let formatter = hoverFormatter {
      info = formatter(idx, rawValues.count, rawVal)
    } else {
      let ago = rawValues.count - 1 - idx
      info = PaxLiveTrendHoverInfo(
        title: ago == 0 ? "Now" : "-\(ago)s",
        metricLabel: "",
        valueText: String(format: "%.1f", rawVal))
    }

    effectiveAppearance.performAsCurrentDrawingAppearance {
      let linePath = CGMutablePath()
      linePath.move(to: CGPoint(x: pt.x, y: 2))
      linePath.addLine(to: CGPoint(x: pt.x, y: plotHost.bounds.height - 2))

      let r: CGFloat = 4.2
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      hoverLine.path = linePath
      hoverLine.isHidden = false
      hoverDot.frame = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
      hoverDot.cornerRadius = r
      hoverDot.backgroundColor = strokeColor.cgColor
      hoverDot.borderColor = NSColor.controlBackgroundColor.cgColor
      hoverDot.isHidden = false
      CATransaction.commit()

      hoverDotView.color = strokeColor
      hoverTitleLabel.stringValue = info.title
      hoverMetricLabel.stringValue = info.metricLabel
      hoverMetricLabel.isHidden = info.metricLabel.isEmpty
      hoverValueLabel.stringValue = info.valueText

      let cardSize = hoverCard.fittingSize
      let anchorInSelf = convert(pt, from: plotHost)
      var x = anchorInSelf.x + 10
      if x + cardSize.width > bounds.width - 2 {
        x = anchorInSelf.x - cardSize.width - 10
      }
      x = max(2, min(x, bounds.width - cardSize.width - 2))
      var y = anchorInSelf.y - cardSize.height / 2
      y = max(2, min(y, bounds.height - cardSize.height - 2))
      hoverCard.frame = CGRect(x: x, y: y, width: cardSize.width, height: cardSize.height)
      hoverCard.isHidden = false
    }
  }

  private static func gentleSmooth(_ values: [Double]) -> [Double] {
    guard values.count >= 3 else { return values }
    var out = values
    for i in 1..<(values.count - 1) {
      out[i] = values[i - 1] * 0.22 + values[i] * 0.56 + values[i + 1] * 0.22
    }
    return out
  }

  private static func mapPoints(_ values: [Double], plot: CGRect, low: Double, high: Double)
    -> [CGPoint]
  {
    let span = max(high - low, 0.0001)
    if values.count == 1 {
      let norm = min(max((values[0] - low) / span, 0), 1)
      return [CGPoint(x: plot.maxX, y: plot.minY + CGFloat(norm) * plot.height)]
    }
    let step = plot.width / CGFloat(values.count - 1)
    return values.enumerated().map { idx, val in
      let x = plot.minX + CGFloat(idx) * step
      let norm = min(max((val - low) / span, 0), 1)
      let y = plot.minY + CGFloat(norm) * plot.height
      return CGPoint(x: x, y: y)
    }
  }

  private static func resampleMonotoneCubic(_ pts: [CGPoint], count: Int) -> [CGPoint] {
    let n = pts.count
    guard n >= 2, count >= 2 else { return pts }
    var dx = [CGFloat](repeating: 0, count: n - 1)
    var slope = [CGFloat](repeating: 0, count: n - 1)
    for i in 0..<(n - 1) {
      dx[i] = max(0.0001, pts[i + 1].x - pts[i].x)
      slope[i] = (pts[i + 1].y - pts[i].y) / dx[i]
    }
    var m = [CGFloat](repeating: 0, count: n)
    m[0] = slope[0]
    m[n - 1] = slope[n - 2]
    for i in 1..<(n - 1) {
      m[i] = slope[i - 1] * slope[i] <= 0 ? 0 : (slope[i - 1] + slope[i]) / 2
    }
    for i in 0..<(n - 1) {
      if abs(slope[i]) < 1e-6 {
        m[i] = 0
        m[i + 1] = 0
      } else {
        let a = m[i] / slope[i]
        let b = m[i + 1] / slope[i]
        let s = a * a + b * b
        if s > 9 {
          let tau = 3 / sqrt(s)
          m[i] = tau * a * slope[i]
          m[i + 1] = tau * b * slope[i]
        }
      }
    }
    let minX = pts[0].x
    let spanX = max(0.0001, pts[n - 1].x - minX)
    var out: [CGPoint] = []
    out.reserveCapacity(count)
    var seg = 0
    for step in 0..<count {
      let u = CGFloat(step) / CGFloat(count - 1)
      let x = minX + u * spanX
      while seg < n - 2 && x > pts[seg + 1].x { seg += 1 }
      let h = dx[seg]
      let t = min(1, max(0, (x - pts[seg].x) / h))
      let t2 = t * t
      let t3 = t2 * t
      let h00 = 2 * t3 - 3 * t2 + 1
      let h10 = t3 - 2 * t2 + t
      let h01 = -2 * t3 + 3 * t2
      let h11 = t3 - t2
      let y = h00 * pts[seg].y + h10 * h * m[seg] + h01 * pts[seg + 1].y + h11 * h * m[seg + 1]
      out.append(CGPoint(x: x, y: y))
    }
    return out
  }
}
