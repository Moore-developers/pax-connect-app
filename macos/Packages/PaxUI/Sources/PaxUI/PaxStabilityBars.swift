import AppKit

/// Smooth area sparkline for steady-state connection reuse latency.
/// Separates cold handshake outliers so steady jitter waveforms remain crisp and legible,
/// with a dashed median guide, translucent vertical gradient fill, and live hover crosshair.
public final class PaxStabilityBars: NSView {
  private let plotSamples: [Int]
  private let medianMS: Int
  private let isSingleSample: Bool
  private let reachable: Bool
  private let firstTipPrefix: String
  private let reuseTipPrefix: String
  private let failedTipText: String
  private var tracking: NSTrackingArea?
  private var hoveredIndex: Int? {
    didSet { if hoveredIndex != oldValue { needsDisplay = true } }
  }

  public init(
    samples: [Int], medianMS: Int, reachable: Bool = true,
    firstTipPrefix: String, reuseTipPrefix: String, failedTipText: String
  ) {
    let trimmed = Array(samples.prefix(10))
    if trimmed.count >= 2 {
      self.plotSamples = Array(trimmed.dropFirst())
      self.isSingleSample = false
    } else {
      self.plotSamples = trimmed
      self.isSingleSample = true
    }
    self.medianMS = medianMS
    self.reachable = reachable
    self.firstTipPrefix = firstTipPrefix
    self.reuseTipPrefix = reuseTipPrefix
    self.failedTipText = failedTipText
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(reachable ? "\(medianMS) ms" : failedTipText)
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }

  public override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: 28)
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    tracking = area
  }

  public override func mouseExited(with event: NSEvent) {
    hoveredIndex = nil
  }

  public override func mouseMoved(with event: NSEvent) {
    guard !plotSamples.isEmpty, bounds.width > 8 else { return }
    let pt = convert(event.locationInWindow, from: nil)
    let padX: CGFloat = 4
    let usableW = max(1, bounds.width - padX * 2)
    let frac = min(1, max(0, (pt.x - padX) / usableW))
    let idx: Int
    if plotSamples.count == 1 {
      idx = 0
    } else {
      idx = Int(round(frac * CGFloat(plotSamples.count - 1)))
    }
    guard plotSamples.indices.contains(idx) else { return }
    hoveredIndex = idx
    let ms = plotSamples[idx]
    if ms <= 0 {
      toolTip = "#\(idx + 1) \(failedTipText)"
    } else if isSingleSample {
      toolTip = "\(firstTipPrefix)\(ms) ms"
    } else {
      toolTip = "#\(idx + 1) \(reuseTipPrefix)\(ms) ms"
    }
  }

  public override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 12, bounds.height > 10
    else { return }
    let padX: CGFloat = 4
    let topY: CGFloat = bounds.height - 4
    let botY: CGFloat = 3
    let usableW = bounds.width - padX * 2
    let usableH = max(4, topY - botY)

    let valid = plotSamples.filter { $0 > 0 }
    guard reachable, !valid.isEmpty else {
      // Unreachable / failed subtle dashed baseline
      ctx.saveGState()
      ctx.setStrokeColor(PaxTheme.DashboardColor.red.withAlphaComponent(0.38).cgColor)
      ctx.setLineWidth(1.5)
      ctx.setLineDash(phase: 0, lengths: [3, 3])
      ctx.move(to: CGPoint(x: padX, y: botY + usableH * 0.35))
      ctx.addLine(to: CGPoint(x: bounds.width - padX, y: botY + usableH * 0.35))
      ctx.strokePath()
      ctx.restoreGState()
      return
    }

    let isSlow = medianMS >= 800
    let strokeColor =
      isSlow
      ? PaxTheme.Color.adaptive("PaxSparkAmber", light: 0xf59e0b, dark: 0xfbbf24)
      : PaxTheme.Color.adaptive("PaxSparkGreen", light: 0x10b981, dark: 0x34d399)
    let fillTop = strokeColor.withAlphaComponent(isSlow ? 0.28 : 0.24)
    let fillBot = strokeColor.withAlphaComponent(0.01)

    let minV = Double(valid.min() ?? medianMS)
    let maxV = Double(valid.max() ?? medianMS)
    let spread = maxV - minV
    let refMid = Double(medianMS > 0 ? medianMS : Int((minV + maxV) / 2))
    let window = max(spread * 1.45, max(refMid * 0.24, 40.0))
    let centerV = (minV + maxV) * 0.5
    let lowV = max(0, centerV - window * 0.52)
    let highV = lowV + window

    func yFor(_ ms: Int) -> CGFloat {
      let norm = min(1, max(0, (Double(ms) - lowV) / max(1, highV - lowV)))
      return botY + CGFloat(norm) * usableH
    }

    func xFor(_ idx: Int) -> CGFloat {
      if plotSamples.count <= 1 { return bounds.midX }
      return padX + (CGFloat(idx) / CGFloat(plotSamples.count - 1)) * usableW
    }

    // 1. Subtle dashed median reference guide
    let medY = yFor(medianMS > 0 ? medianMS : Int(centerV))
    ctx.saveGState()
    ctx.setStrokeColor(PaxTheme.Color.text.withAlphaComponent(0.11).cgColor)
    ctx.setLineWidth(1)
    ctx.setLineDash(phase: 0, lengths: [2.5, 3])
    ctx.move(to: CGPoint(x: padX, y: medY))
    ctx.addLine(to: CGPoint(x: bounds.width - padX, y: medY))
    ctx.strokePath()
    ctx.restoreGState()

    // Single sample: render a calm centered marker on the dashed reference line
    // instead of a full-width horizontal stroke that mimics a zero-jitter curve.
    if plotSamples.count == 1 {
      let centerPt = CGPoint(x: bounds.midX, y: medY)
      drawNode(ctx, at: centerPt, color: strokeColor, radius: hoveredIndex == 0 ? 4.0 : 3.4)
      return
    }

    let points = plotSamples.enumerated().compactMap { idx, ms in
      ms > 0 ? CGPoint(x: xFor(idx), y: yFor(ms)) : nil
    }
    guard let firstPt = points.first, let lastPt = points.last else { return }

    // 2. Smooth monotone cubic curve (zero artificial overshoot)
    let linePath = smoothPath(points)

    // 3. Soft translucent vertical gradient fill under the curve
    if points.count >= 2, let areaPath = linePath.mutableCopy() {
      areaPath.addLine(to: CGPoint(x: lastPt.x, y: botY))
      areaPath.addLine(to: CGPoint(x: firstPt.x, y: botY))
      areaPath.closeSubpath()
      ctx.saveGState()
      ctx.addPath(areaPath)
      ctx.clip()
      if let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [fillTop.cgColor, fillBot.cgColor] as CFArray,
        locations: [0, 1])
      {
        ctx.drawLinearGradient(
          gradient,
          start: CGPoint(x: bounds.midX, y: topY),
          end: CGPoint(x: bounds.midX, y: botY),
          options: [])
      }
      ctx.restoreGState()
    }

    // 4. Crisp luminous curve stroke
    ctx.saveGState()
    ctx.addPath(linePath)
    ctx.setStrokeColor(strokeColor.cgColor)
    ctx.setLineWidth(1.85)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Mark any failed individual probes along the baseline
    for (idx, ms) in plotSamples.enumerated() where ms <= 0 {
      let fx = xFor(idx)
      ctx.saveGState()
      ctx.setFillColor(PaxTheme.DashboardColor.red.cgColor)
      ctx.fillEllipse(in: CGRect(x: fx - 2, y: botY, width: 4, height: 4))
      ctx.restoreGState()
    }

    // 6. Active hover crosshair & jewel node (or calm endpoint node when idle)
    if let hIdx = hoveredIndex, plotSamples.indices.contains(hIdx) {
      let hx = xFor(hIdx)
      ctx.saveGState()
      ctx.setStrokeColor(PaxTheme.Color.text.withAlphaComponent(0.18).cgColor)
      ctx.setLineWidth(1)
      ctx.move(to: CGPoint(x: hx, y: botY))
      ctx.addLine(to: CGPoint(x: hx, y: topY))
      ctx.strokePath()
      ctx.restoreGState()
      let hms = plotSamples[hIdx]
      if hms > 0 {
        drawNode(ctx, at: CGPoint(x: hx, y: yFor(hms)), color: strokeColor, radius: 3.8)
      }
    } else {
      drawNode(ctx, at: lastPt, color: strokeColor, radius: 3.1)
    }
  }

  private func drawNode(_ ctx: CGContext, at pt: CGPoint, color: NSColor, radius: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -0.5), blur: 2.5,
      color: color.withAlphaComponent(0.35).cgColor)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(
      in: CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2))
    ctx.restoreGState()

    let core = max(1.8, radius - 1.3)
    ctx.saveGState()
    ctx.setFillColor(color.cgColor)
    ctx.fillEllipse(in: CGRect(x: pt.x - core, y: pt.y - core, width: core * 2, height: core * 2))
    ctx.restoreGState()
  }

  private func smoothPath(_ pts: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    guard let first = pts.first else { return path }
    path.move(to: first)
    if pts.count == 2 {
      path.addLine(to: pts[1])
      return path
    }
    for i in 0..<(pts.count - 1) {
      let p0 = pts[max(0, i - 1)]
      let p1 = pts[i]
      let p2 = pts[i + 1]
      let p3 = pts[min(pts.count - 1, i + 2)]
      let dx = p2.x - p1.x
      let m1 = clampedSlope(prev: p0, curr: p1, next: p2)
      let m2 = clampedSlope(prev: p1, curr: p2, next: p3)
      let c1 = CGPoint(x: p1.x + dx / 3, y: p1.y + m1 * dx / 3)
      let c2 = CGPoint(x: p2.x - dx / 3, y: p2.y - m2 * dx / 3)
      path.addCurve(to: p2, control1: c1, control2: c2)
    }
    return path
  }

  private func clampedSlope(prev: CGPoint, curr: CGPoint, next: CGPoint) -> CGFloat {
    let dx1 = curr.x - prev.x
    let dx2 = next.x - curr.x
    guard dx1 > 0.01, dx2 > 0.01 else { return 0 }
    let s1 = (curr.y - prev.y) / dx1
    let s2 = (next.y - curr.y) / dx2
    if s1 * s2 <= 0 { return 0 }
    return (s1 + s2) * 0.45
  }
}
