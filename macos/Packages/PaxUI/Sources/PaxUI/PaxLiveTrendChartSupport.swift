import AppKit
import QuartzCore

/// Structured hover payload returned by `PaxLiveTrendChart.hoverFormatter` (single series).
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

/// Single row inside a multi-series hover readout popover.
public struct PaxLiveTrendHoverEntry {
  public let color: NSColor
  public let label: String
  public let valueText: String

  public init(color: NSColor, label: String, valueText: String) {
    self.color = color
    self.label = label
    self.valueText = valueText
  }
}

/// Structured multi-series hover payload returned by `PaxLiveTrendChart.multiHoverFormatter`.
public struct PaxLiveTrendMultiHoverInfo {
  public let title: String
  public let entries: [PaxLiveTrendHoverEntry]

  public init(title: String, entries: [PaxLiveTrendHoverEntry]) {
    self.title = title
    self.entries = entries
  }
}

/// One live curve series rendered on a shared Y axis inside `PaxLiveTrendChart`.
public struct PaxLiveTrendSeries {
  public let values: [Double]
  public let color: NSColor
  public let fillArea: Bool

  public init(values: [Double], color: NSColor, fillArea: Bool = true) {
    self.values = values
    self.color = color
    self.fillArea = fillArea
  }
}

@MainActor
final class PaxLiveTrendHoverRowView {
  let dot = PaxLegendDot(color: PaxTheme.Color.accent)
  let label = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11, weight: .regular), secondary: true)
  let value = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: 11, weight: .semibold))
  let container: NSStackView

  init() {
    container = NSStackView(views: [dot, label, NSView(), value])
    container.orientation = .horizontal
    container.alignment = .centerY
    container.spacing = 6
  }

  func apply(_ entry: PaxLiveTrendHoverEntry) {
    dot.color = entry.color
    if label.stringValue != entry.label { label.stringValue = entry.label }
    label.isHidden = entry.label.isEmpty
    if value.stringValue != entry.valueText { value.stringValue = entry.valueText }
    container.isHidden = false
  }
}

@MainActor
final class PaxLiveTrendSeriesTrack {
  let fillGradient = CAGradientLayer()
  let fillMask = CAShapeLayer()
  let lineLayer = CAShapeLayer()
  let endpointDot = CALayer()
  let hoverDot = CALayer()

  var hasRendered = false
  var plottedPoints: [CGPoint] = []
  var strokeColor: NSColor = PaxTheme.Color.accent
  var fillArea: Bool = true

  init() {
    fillGradient.startPoint = CGPoint(x: 0.5, y: 1)
    fillGradient.endPoint = CGPoint(x: 0.5, y: 0)
    fillGradient.mask = fillMask

    lineLayer.fillColor = nil
    lineLayer.lineCap = .round
    lineLayer.lineJoin = .round
    lineLayer.lineWidth = PaxTheme.ChartPlot.lineWidth

    endpointDot.isHidden = true

    hoverDot.borderWidth = 2
    hoverDot.isHidden = true
  }

  func attach(to host: CALayer, hoverContainer: CALayer) {
    host.addSublayer(fillGradient)
    host.addSublayer(lineLayer)
    host.addSublayer(endpointDot)
    hoverContainer.addSublayer(hoverDot)
  }

  func detach() {
    fillGradient.removeFromSuperlayer()
    lineLayer.removeFromSuperlayer()
    endpointDot.removeFromSuperlayer()
    hoverDot.removeFromSuperlayer()
  }

  func clear() {
    plottedPoints = []
    hasRendered = false
    lineLayer.removeAllAnimations()
    fillMask.removeAllAnimations()
    endpointDot.removeAllAnimations()
    lineLayer.path = nil
    fillMask.path = nil
    fillGradient.isHidden = true
    endpointDot.isHidden = true
    hoverDot.isHidden = true
  }
}

enum PaxLiveTrendCurveMath {
  static let morphSegments = 96

  static func gentleSmooth(_ values: [Double]) -> [Double] {
    guard values.count >= 3 else { return values }
    var out = values
    for i in 1..<(values.count - 1) {
      out[i] = values[i - 1] * 0.22 + values[i] * 0.56 + values[i + 1] * 0.22
    }
    return out
  }

  static func mapPoints(_ values: [Double], plot: CGRect, low: Double, high: Double) -> [CGPoint] {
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

  static func resampleMonotoneCubic(_ pts: [CGPoint], count: Int) -> [CGPoint] {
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
