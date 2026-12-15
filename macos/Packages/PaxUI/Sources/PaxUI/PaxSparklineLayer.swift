import AppKit
import QuartzCore

/// Reusable 120fps GPU sparkline layer (`CAShapeLayer` + `CAGradientLayer` + endpoint dot).
/// Normalizes smooth monotone-cubic curves to a fixed vertex topology so data updates morph
/// smoothly on the GPU (`CABasicAnimation`, 0 CPU `draw(_:)` per frame) without flicker.
@MainActor
public final class PaxSparklineLayer {
  public let layer = CALayer()
  private let gridLayer = CAShapeLayer()
  private let fillGradient = CAGradientLayer()
  private let fillMask = CAShapeLayer()
  private let lineLayer = CAShapeLayer()
  private let endpointHalo = CALayer()
  private let endpointDot = CALayer()
  private struct RenderSignature: Equatable {
    let bounds: CGRect
    let plot: CGRect
    let points: [CGPoint]
    let fadesAreaFill: Bool
    let showsEndpoint: Bool
    let isolatedDotRadius: CGFloat
  }
  private var lastSignature: RenderSignature?
  private var lastColor: CGColor?
  private var hasRendered = false
  private var lastBounds = CGRect.zero
  private static let morphSegments = 120

  public init() {
    layer.zPosition = 10
    gridLayer.fillColor = nil
    gridLayer.lineWidth = 0.75
    gridLayer.lineDashPattern = [2, 3]
    fillGradient.startPoint = CGPoint(x: 0.5, y: 0)
    fillGradient.endPoint = CGPoint(x: 0.5, y: 1)
    fillGradient.mask = fillMask
    lineLayer.fillColor = nil
    lineLayer.lineCap = .round
    lineLayer.lineJoin = .round
    lineLayer.lineWidth = PaxTheme.ChartPlot.lineWidth
    endpointHalo.isHidden = true
    endpointDot.isHidden = true
    endpointDot.borderWidth = 1.5
    layer.addSublayer(gridLayer)
    layer.addSublayer(fillGradient)
    layer.addSublayer(lineLayer)
    layer.addSublayer(endpointHalo)
    layer.addSublayer(endpointDot)
  }

  public func hide() {
    hasRendered = false
    lastSignature = nil
    lastColor = nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gridLayer.path = nil
    lineLayer.path = nil
    fillMask.path = nil
    endpointHalo.isHidden = true
    endpointDot.isHidden = true
    CATransaction.commit()
  }

  public func update(
    bounds: CGRect,
    plot: CGRect,
    points: [CGPoint],
    color: CGColor,
    fadesAreaFill: Bool,
    showsEndpoint: Bool,
    isolatedDotRadius: CGFloat,
    animate: Bool
  ) {
    let signature = RenderSignature(
      bounds: bounds, plot: plot, points: points, fadesAreaFill: fadesAreaFill,
      showsEndpoint: showsEndpoint, isolatedDotRadius: isolatedDotRadius)
    if lastSignature == signature, lastColor == color { return }
    lastSignature = signature
    lastColor = color
    let sizeChanged = lastBounds != bounds
    lastBounds = bounds
    let shouldAnimate = animate && hasRendered && !sizeChanged && points.count >= 2

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.frame = bounds
    gridLayer.frame = bounds
    fillGradient.frame = bounds
    fillMask.frame = bounds
    lineLayer.frame = bounds
    lineLayer.strokeColor = color
    gridLayer.strokeColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    if fadesAreaFill && plot.width > 4 && plot.height > 12 {
      let grid = CGMutablePath()
      for yRaw in [plot.minY, plot.midY, plot.maxY] {
        let y = round(yRaw) + 0.5
        grid.move(to: CGPoint(x: plot.minX, y: y))
        grid.addLine(to: CGPoint(x: plot.maxX, y: y))
      }
      gridLayer.path = grid
    } else {
      gridLayer.path = nil
    }
    let topAlpha =
      fadesAreaFill ? PaxTheme.ChartPlot.fadingAreaOpacity : PaxTheme.ChartPlot.areaOpacity
    let bottomAlpha = fadesAreaFill ? 0 : PaxTheme.ChartPlot.areaOpacity
    fillGradient.colors = [
      color.copy(alpha: topAlpha) ?? color,
      color.copy(alpha: bottomAlpha) ?? color,
    ]
    CATransaction.commit()

    guard !points.isEmpty else {
      hide()
      return
    }

    if points.count == 1 {
      let pt = points[0]
      let d = isolatedDotRadius * 2
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      lineLayer.removeAllAnimations()
      fillMask.removeAllAnimations()
      lineLayer.path = nil
      fillMask.path = nil
      endpointDot.frame = CGRect(x: pt.x - isolatedDotRadius, y: pt.y - isolatedDotRadius, width: d, height: d)
      endpointDot.cornerRadius = isolatedDotRadius
      endpointDot.backgroundColor = color
      endpointDot.isHidden = false
      CATransaction.commit()
      hasRendered = true
      return
    }

    let sampled = Self.resampleMonotoneCubic(points, count: Self.morphSegments)
    let strokePath = CGMutablePath()
    strokePath.move(to: sampled[0])
    for pt in sampled.dropFirst() { strokePath.addLine(to: pt) }

    let areaPath = CGMutablePath()
    areaPath.move(to: sampled[0])
    for pt in sampled.dropFirst() { areaPath.addLine(to: pt) }
    areaPath.addLine(to: CGPoint(x: sampled[sampled.count - 1].x, y: plot.maxY))
    areaPath.addLine(to: CGPoint(x: sampled[0].x, y: plot.maxY))
    areaPath.closeSubpath()

    let endPt = sampled[sampled.count - 1]
    let dotR: CGFloat = fadesAreaFill ? 3.5 : PaxTheme.ChartPlot.endpointRadius
    let haloR: CGFloat = dotR + 3.0
    let dotFrame = CGRect(x: endPt.x - dotR, y: endPt.y - dotR, width: dotR * 2, height: dotR * 2)
    let haloFrame = CGRect(
      x: endPt.x - haloR, y: endPt.y - haloR, width: haloR * 2, height: haloR * 2)

    if shouldAnimate, let prevStroke = lineLayer.presentation()?.path ?? lineLayer.path,
      let prevArea = fillMask.presentation()?.path ?? fillMask.path
    {
      let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
      let duration: CFTimeInterval = 0.24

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

      if showsEndpoint && !endpointDot.isHidden {
        let prevPos = endpointDot.presentation()?.position ?? endpointDot.position
        let nextPos = CGPoint(x: dotFrame.midX, y: dotFrame.midY)
        let posAnim = CABasicAnimation(keyPath: "position")
        posAnim.fromValue = NSValue(point: prevPos)
        posAnim.toValue = NSValue(point: nextPos)
        posAnim.duration = duration
        posAnim.timingFunction = timing
        endpointDot.add(posAnim, forKey: "morph")
        endpointHalo.add(posAnim, forKey: "morph")
      }
    } else {
      lineLayer.removeAllAnimations()
      fillMask.removeAllAnimations()
      endpointDot.removeAllAnimations()
      endpointHalo.removeAllAnimations()
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    lineLayer.path = strokePath
    fillMask.path = areaPath
    endpointHalo.frame = haloFrame
    endpointHalo.cornerRadius = haloR
    endpointHalo.backgroundColor = color.copy(alpha: 0.22) ?? color
    endpointHalo.isHidden = !showsEndpoint || !fadesAreaFill
    endpointDot.frame = dotFrame
    endpointDot.cornerRadius = dotR
    endpointDot.backgroundColor = color
    endpointDot.borderColor =
      fadesAreaFill ? PaxTheme.Color.card.cgColor : nil
    endpointDot.borderWidth = fadesAreaFill ? 1.5 : 0
    endpointDot.isHidden = !showsEndpoint
    CATransaction.commit()
    hasRendered = true
  }

  /// Evaluates Fritsch-Carlson monotone cubic spline at `count` fixed intervals so any two
  /// curves share an identical polyline topology for artifact-free `CAShapeLayer.path` morphing.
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
      if slope[i - 1] * slope[i] <= 0 {
        m[i] = 0
      } else {
        m[i] = (slope[i - 1] + slope[i]) / 2
      }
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
