import AppKit

/// 240° precision purity score gauge (0–100) with true angular 3-stop gradient sweep,
/// inner instrument micro-ticks, soft ambient glow, and dial tip indicator.
public final class PaxPurityGauge: NSView {
  private let score: Int?
  private let tierLabel: String
  private let accentColor: NSColor
  private let gradientColors: (start: NSColor, mid: NSColor, end: NSColor)

  public init(score: Int?, tierLabel: String, accentColor: NSColor) {
    self.score = score.map { min(100, max(0, $0)) }
    self.tierLabel = tierLabel
    self.accentColor = accentColor
    self.gradientColors = PaxTheme.NetworkDiagnostics.purityGradient(for: self.score)
    super.init(frame: NSRect(origin: .zero, size: PaxTheme.NetworkDiagnostics.gaugeSize))
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    let valueDesc = score.map { "\($0) / 100" } ?? "—"
    setAccessibilityLabel("\(valueDesc) · \(tierLabel)")
    toolTip = "\(valueDesc) · \(tierLabel)"
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }

  public override var intrinsicContentSize: NSSize { PaxTheme.NetworkDiagnostics.gaugeSize }
  public override var isFlipped: Bool { true }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  public override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    let line = PaxTheme.NetworkDiagnostics.gaugeStrokeWidth
    let radius: CGFloat = 46
    let center = CGPoint(x: bounds.midX, y: 56)
    let startDeg: CGFloat = 150
    let sweepDeg: CGFloat = 240

    func degToRad(_ deg: CGFloat) -> CGFloat { deg * .pi / 180 }

    func arcPath(fraction: CGFloat) -> CGPath {
      let path = CGMutablePath()
      let endDeg = startDeg + sweepDeg * min(1, max(0, fraction))
      path.addArc(
        center: center, radius: radius,
        startAngle: degToRad(startDeg), endAngle: degToRad(endDeg),
        clockwise: false)
      return path
    }

    // 1. Subtle recessed instrument track
    let trackPath = arcPath(fraction: 1)
    ctx.saveGState()
    ctx.addPath(trackPath)
    ctx.setLineWidth(line)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(PaxTheme.Color.text.withAlphaComponent(0.085).cgColor)
    ctx.strokePath()
    ctx.restoreGState()

    // 2. Precision inner micro-ticks (24 intervals; major ticks at 0/25/50/75/100)
    let tickCount = 24
    let innerOuterR = radius - line / 2 - 3.5
    ctx.saveGState()
    ctx.setLineCap(.round)
    for i in 0...tickCount {
      let frac = CGFloat(i) / CGFloat(tickCount)
      let rad = degToRad(startDeg + sweepDeg * frac)
      let isMajor = i % 6 == 0
      let len: CGFloat = isMajor ? 4.2 : 2.3
      let r1 = innerOuterR
      let r2 = innerOuterR - len
      let p1 = CGPoint(x: center.x + cos(rad) * r1, y: center.y + sin(rad) * r1)
      let p2 = CGPoint(x: center.x + cos(rad) * r2, y: center.y + sin(rad) * r2)
      ctx.move(to: p1)
      ctx.addLine(to: p2)
      ctx.setLineWidth(isMajor ? 1.2 : 0.85)
      let alpha: CGFloat = isMajor ? 0.22 : 0.11
      ctx.setStrokeColor(PaxTheme.Color.text.withAlphaComponent(alpha).cgColor)
      ctx.strokePath()
    }
    ctx.restoreGState()

    // 3. Active arc: soft ambient glow + true angular 3-stop gradient sweep + specular highlight
    if let score, score > 0 {
      let fraction = CGFloat(score) / 100
      let activePath = arcPath(fraction: fraction)
      let startRGBA = rgba(gradientColors.start)
      let midRGBA = rgba(gradientColors.mid)
      let endRGBA = rgba(gradientColors.end)

      // 3a. Soft ambient glow underneath active arc
      ctx.saveGState()
      ctx.setShadow(
        offset: CGSize(width: 0, height: 2), blur: 7,
        color: gradientColors.end.withAlphaComponent(0.28).cgColor)
      ctx.addPath(activePath)
      ctx.setLineWidth(line)
      ctx.setLineCap(.round)
      ctx.setStrokeColor(gradientColors.mid.withAlphaComponent(0.92).cgColor)
      ctx.strokePath()
      ctx.restoreGState()

      // 3b. True angular 3-stop sweep clipped to exact anti-aliased stroked arc
      let stroked = activePath.copy(
        strokingWithWidth: line, lineCap: .round, lineJoin: .round, miterLimit: 2)
      ctx.saveGState()
      ctx.addPath(stroked)
      ctx.clip()

      let steps = max(24, Int(ceil(96 * fraction)))
      let activeSweep = sweepDeg * fraction
      let outerR = radius + line
      let overlapDeg: CGFloat = 0.8
      for i in 0..<steps {
        let t0 = CGFloat(i) / CGFloat(steps)
        let t1 = CGFloat(i + 1) / CGFloat(steps)
        let a0 = degToRad(startDeg + activeSweep * t0 - (i == 0 ? 12 : overlapDeg))
        let a1 = degToRad(startDeg + activeSweep * t1 + (i == steps - 1 ? 12 : overlapDeg))
        let tMid = (t0 + t1) * 0.5
        let color = blend3(startRGBA, midRGBA, endRGBA, t: tMid)
        ctx.beginPath()
        ctx.move(to: center)
        ctx.addArc(center: center, radius: outerR, startAngle: a0, endAngle: a1, clockwise: false)
        ctx.closePath()
        ctx.setFillColor(color)
        ctx.fillPath()
      }
      ctx.restoreGState()

      // 3c. Subtle top specular hairline for crisp Apple instrument depth
      ctx.saveGState()
      ctx.addPath(stroked)
      ctx.clip()
      let highlightPath = CGMutablePath()
      highlightPath.addArc(
        center: CGPoint(x: center.x, y: center.y - 0.6), radius: radius + line * 0.24,
        startAngle: degToRad(startDeg), endAngle: degToRad(startDeg + activeSweep),
        clockwise: false)
      ctx.addPath(highlightPath)
      ctx.setLineWidth(1.2)
      ctx.setLineCap(.round)
      ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.26).cgColor)
      ctx.strokePath()
      ctx.restoreGState()

      // 3d. Precision dial tip indicator knob at exact score angle
      let tipRad = degToRad(startDeg + activeSweep)
      let tip = CGPoint(x: center.x + cos(tipRad) * radius, y: center.y + sin(tipRad) * radius)
      let knobR: CGFloat = line * 0.58
      ctx.saveGState()
      ctx.setShadow(
        offset: CGSize(width: 0, height: 1), blur: 3,
        color: NSColor.black.withAlphaComponent(0.24).cgColor)
      ctx.setFillColor(NSColor.white.cgColor)
      ctx.fillEllipse(
        in: CGRect(x: tip.x - knobR, y: tip.y - knobR, width: knobR * 2, height: knobR * 2))
      ctx.restoreGState()

      let coreR: CGFloat = 2.8
      ctx.saveGState()
      ctx.setFillColor(gradientColors.end.cgColor)
      ctx.fillEllipse(
        in: CGRect(x: tip.x - coreR, y: tip.y - coreR, width: coreR * 2, height: coreR * 2))
      ctx.restoreGState()
    }

    // 4. Center typography: optical tabular numeral + high-contrast tier label
    let scoreText = (score.map(String.init) ?? "—") as NSString
    let scoreAttrs: [NSAttributedString.Key: Any] = [
      .font: PaxTheme.Typography.metric(
        size: PaxTheme.NetworkDiagnostics.gaugeScoreFont, weight: .bold),
      .foregroundColor: PaxTheme.Color.text,
    ]
    let scoreSize = scoreText.size(withAttributes: scoreAttrs)
    scoreText.draw(
      at: NSPoint(x: center.x - scoreSize.width / 2, y: center.y - scoreSize.height * 0.66),
      withAttributes: scoreAttrs)

    let tierText = tierLabel as NSString
    let tierAttrs: [NSAttributedString.Key: Any] = [
      .font: PaxTheme.Typography.label(size: 12, weight: .semibold),
      .foregroundColor: accentColor,
    ]
    let tierSize = tierText.size(withAttributes: tierAttrs)
    tierText.draw(
      at: NSPoint(x: center.x - tierSize.width / 2, y: center.y + 10),
      withAttributes: tierAttrs)

    // 5. Endpoint scale labels aligned beneath the 240° arc ends
    let tickAttrs: [NSAttributedString.Key: Any] = [
      .font: PaxTheme.Typography.metric(size: 10, weight: .medium),
      .foregroundColor: PaxTheme.Color.textSecondary.withAlphaComponent(0.85),
    ]
    let leftX = center.x + cos(degToRad(startDeg)) * radius
    let rightX = center.x + cos(degToRad(startDeg + sweepDeg)) * radius
    let labelY = center.y + sin(degToRad(startDeg)) * radius + 9
    let zero = "0" as NSString
    let zSize = zero.size(withAttributes: tickAttrs)
    zero.draw(at: NSPoint(x: leftX - zSize.width / 2, y: labelY), withAttributes: tickAttrs)
    let hundred = "100" as NSString
    let hSize = hundred.size(withAttributes: tickAttrs)
    hundred.draw(at: NSPoint(x: rightX - hSize.width / 2, y: labelY), withAttributes: tickAttrs)
  }

  private func rgba(_ color: NSColor) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
    let srgb = color.usingColorSpace(.sRGB) ?? color
    return (srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent)
  }

  private func blend3(
    _ a: (CGFloat, CGFloat, CGFloat, CGFloat),
    _ b: (CGFloat, CGFloat, CGFloat, CGFloat),
    _ c: (CGFloat, CGFloat, CGFloat, CGFloat),
    t: CGFloat
  ) -> CGColor {
    let clamped = min(1, max(0, t))
    let (p, q, u): ((CGFloat, CGFloat, CGFloat, CGFloat), (CGFloat, CGFloat, CGFloat, CGFloat), CGFloat) =
      clamped < 0.5 ? (a, b, clamped * 2) : (b, c, (clamped - 0.5) * 2)
    return CGColor(
      srgbRed: p.0 + (q.0 - p.0) * u,
      green: p.1 + (q.1 - p.1) * u,
      blue: p.2 + (q.2 - p.2) * u,
      alpha: p.3 + (q.3 - p.3) * u)
  }
}
