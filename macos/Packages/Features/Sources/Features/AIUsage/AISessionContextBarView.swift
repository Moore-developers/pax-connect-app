import AppKit
import PaxUI

/// Clean two-segment capsule context bar:
/// - Under limit (`ctxK <= limitK`): single smooth fill on `0 -> limitK` scale.
/// - Over limit (`ctxK > limitK`): left soft-green normal segment (`limitK`), 2pt gap,
///   right coral-red exceeded segment (`+overK`).
final class AISessionContextBarView: NSView {
  private var ctxK = 0
  private var limitK = 200
  private var urgency: AISessionAdvisorUrgency = .ok
  private var isMuted = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    heightAnchor.constraint(equalToConstant: 16).isActive = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(ctxK: Int, limitK: Int, urgency: AISessionAdvisorUrgency, isMuted: Bool) {
    self.ctxK = ctxK
    self.limitK = max(1, limitK)
    self.urgency = urgency
    self.isMuted = isMuted
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let h = bounds.height
    let r = h / 2
    PaxTheme.Color.cardBorder.withAlphaComponent(0.55).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()

    if isMuted {
      let pct = min(1, CGFloat(ctxK) / CGFloat(max(ctxK, limitK)))
      let w = max(36, bounds.width * pct)
      PaxTheme.Color.textSecondary.withAlphaComponent(0.62).setFill()
      NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: h), xRadius: r, yRadius: r)
        .fill()
      drawInsideText("\(ctxK)k", in: NSRect(x: 0, y: 0, width: w, height: h), alignRight: true)
      return
    }

    if ctxK > limitK {
      let gap: CGFloat = 2
      let usable = max(0, bounds.width - gap)
      let normFrac = min(0.76, max(0.28, CGFloat(limitK) / CGFloat(ctxK)))
      let leftW = usable * normFrac
      let rightW = usable - leftW

      let leftRect = NSRect(x: 0, y: 0, width: leftW, height: h)
      AISessionAdvisorUrgency.rgb(0x34d399, dark: 0x10b981).setFill()
      roundedSegment(leftRect, leftRadius: r, rightRadius: 2).fill()
      if leftW >= 42 { drawInsideText("\(limitK)k", in: leftRect, alignRight: false) }

      let rightRect = NSRect(x: leftW + gap, y: 0, width: rightW, height: h)
      PaxTheme.DashboardColor.red.setFill()
      roundedSegment(rightRect, leftRadius: 2, rightRadius: r).fill()
      if rightW >= 40 { drawInsideText("+\(ctxK - limitK)k", in: rightRect, alignRight: true) }
      return
    }

    let frac = min(1, max(0.18, CGFloat(ctxK) / CGFloat(limitK)))
    let w = max(38, bounds.width * frac)
    let fillCol = urgency.barColor
    let rect = NSRect(x: 0, y: 0, width: w, height: h)
    fillCol.setFill()
    NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
    drawInsideText("\(ctxK)k", in: rect, alignRight: true)
  }

  private func roundedSegment(_ rect: NSRect, leftRadius lr: CGFloat, rightRadius rr: CGFloat)
    -> NSBezierPath
  {
    let p = NSBezierPath()
    let minX = rect.minX
    let maxX = rect.maxX
    let minY = rect.minY
    let maxY = rect.maxY
    p.move(to: NSPoint(x: minX + lr, y: minY))
    p.line(to: NSPoint(x: maxX - rr, y: minY))
    p.appendArc(
      withCenter: NSPoint(x: maxX - rr, y: minY + rr), radius: rr, startAngle: 270, endAngle: 0)
    p.line(to: NSPoint(x: maxX, y: maxY - rr))
    p.appendArc(
      withCenter: NSPoint(x: maxX - rr, y: maxY - rr), radius: rr, startAngle: 0, endAngle: 90)
    p.line(to: NSPoint(x: minX + lr, y: maxY))
    p.appendArc(
      withCenter: NSPoint(x: minX + lr, y: maxY - lr), radius: lr, startAngle: 90, endAngle: 180)
    p.line(to: NSPoint(x: minX, y: minY + lr))
    p.appendArc(
      withCenter: NSPoint(x: minX + lr, y: minY + lr), radius: lr, startAngle: 180, endAngle: 270)
    p.close()
    return p
  }

  private func drawInsideText(_ text: String, in rect: NSRect, alignRight: Bool) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
      .foregroundColor: NSColor.white,
    ]
    let size = (text as NSString).size(withAttributes: attrs)
    let x = alignRight ? rect.maxX - size.width - 7 : rect.minX + 8
    let y = rect.midY - size.height / 2
    (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
  }
}
