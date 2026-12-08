import AppKit
import PaxUI

/// Interactive "后续 N 步累计费用对比" bifurcation chart (Keep vs Action) with hover readout.
@MainActor final class AISessionAdvisorForkChart: NSView {
  private var keepCum: [Double] = [0, 1]
  private var actCum: [Double] = [0, 0.5]
  private var actionShortLabel = ""
  private var isPositive = false
  private var isMuted = false
  private var isEnglish = false
  private var crossStep: Int?
  private var hoverStep: Int? {
    didSet {
      needsDisplay = true
      updateHoverCard()
    }
  }
  private var trackingArea: NSTrackingArea?

  private let hoverCard = AISessionAdvisorSurfaceCard(radius: 12)
  private let hoverTitle = NSTextField(labelWithString: "")
  private let hoverKeepName = NSTextField(labelWithString: "")
  private let hoverKeepVal = NSTextField(labelWithString: "")
  private let hoverActName = NSTextField(labelWithString: "")
  private let hoverActVal = NSTextField(labelWithString: "")
  private let hoverDiffName = NSTextField(labelWithString: "")
  private let hoverDiffVal = NSTextField(labelWithString: "")

  private let padLeft: CGFloat = 44
  private let padRight: CGFloat = 52
  private let padTop: CGFloat = 14
  private let padBottom: CGFloat = 20

  override init(frame: NSRect) {
    super.init(frame: frame)
    heightAnchor.constraint(equalToConstant: 148).isActive = true
    setupHoverCard()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    keepCum: [Double], actCum: [Double], actionShortLabel: String,
    isPositive: Bool, isMuted: Bool, english: Bool = false
  ) {
    self.keepCum = keepCum
    self.actCum = actCum
    self.actionShortLabel = actionShortLabel
    self.isPositive = isPositive
    self.isMuted = isMuted
    self.isEnglish = english
    hoverKeepName.stringValue = english ? "Keep as is" : "不做调整"
    self.isEnglish = english
    let n = min(keepCum.count, actCum.count) - 1
    crossStep = (1...max(1, n)).first { actCum[$0] < keepCum[$0] }
    hoverStep = nil
    needsDisplay = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseMoved(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    let plotLeft = padLeft
    let plotRight = bounds.width - padRight
    let n = max(1, keepCum.count - 1)
    guard pt.x >= plotLeft, pt.x <= plotRight, plotRight > plotLeft else {
      hoverStep = nil
      return
    }
    let frac = (pt.x - plotLeft) / (plotRight - plotLeft)
    hoverStep = min(n, max(1, Int((frac * CGFloat(n)).rounded())))
  }

  override func mouseExited(with event: NSEvent) {
    hoverStep = nil
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let n = max(1, min(keepCum.count, actCum.count) - 1)
    let left = padLeft
    let right = max(left + 40, bounds.width - padRight)
    let bottom = padBottom
    let top = max(bottom + 40, bounds.height - padTop)
    let plotW = right - left
    let plotH = top - bottom
    let maxY = max(keepCum[n], actCum[n], 0.01) * 1.18

    func xOf(_ i: Int) -> CGFloat { left + (CGFloat(i) / CGFloat(n)) * plotW }
    func yOf(_ v: Double) -> CGFloat { bottom + CGFloat(v / maxY) * plotH }

    let axisAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
      .foregroundColor: PaxTheme.Color.textSecondary,
    ]

    // Horizontal gridlines
    for g in 0...2 {
      let val = (maxY / 2) * Double(g)
      let y = yOf(val)
      PaxTheme.Color.cardBorder.withAlphaComponent(0.75).setStroke()
      let line = NSBezierPath()
      line.move(to: NSPoint(x: left, y: y))
      line.line(to: NSPoint(x: right, y: y))
      line.lineWidth = 0.8
      line.stroke()

      let txt = AISessionAdvisorFormat.money(val) as NSString
      let sz = txt.size(withAttributes: axisAttrs)
      txt.draw(at: NSPoint(x: left - sz.width - 5, y: y - sz.height / 2), withAttributes: axisAttrs)
    }

    // X-axis step labels
    let strideVal = n <= 5 ? 1 : (n <= 10 ? 2 : 5)
    var i = 0
    while i <= n {
      let label: String =
        if i == 0 { isEnglish ? "Now" : "现在" } else { isEnglish ? "+\(i)" : "+\(i)步" }
      let txt = label as NSString
      let sz = txt.size(withAttributes: axisAttrs)
      txt.draw(at: NSPoint(x: xOf(i) - sz.width / 2, y: 2), withAttributes: axisAttrs)
      i += strideVal
    }

    // Green savings fan area after break-even
    if let cross = crossStep, !isMuted {
      let fan = NSBezierPath()
      fan.move(to: NSPoint(x: xOf(cross - 1), y: yOf(keepCum[cross - 1])))
      for k in cross...n { fan.line(to: NSPoint(x: xOf(k), y: yOf(keepCum[k]))) }
      for k in stride(from: n, through: cross, by: -1) {
        fan.line(to: NSPoint(x: xOf(k), y: yOf(actCum[k])))
      }
      fan.close()
      PaxTheme.DashboardColor.green.withAlphaComponent(0.15).setFill()
      fan.fill()
    }

    // Red loss pocket before break-even (ticket cost honesty)
    let lossEnd = (crossStep ?? (n + 1)) - 1
    if lossEnd >= 1, actCum[1] > keepCum[1] {
      let pocket = NSBezierPath()
      pocket.move(to: NSPoint(x: xOf(0), y: yOf(actCum[0])))
      for k in 1...lossEnd { pocket.line(to: NSPoint(x: xOf(k), y: yOf(actCum[k]))) }
      for k in stride(from: lossEnd, through: 0, by: -1) {
        pocket.line(to: NSPoint(x: xOf(k), y: yOf(keepCum[k])))
      }
      pocket.close()
      PaxTheme.DashboardColor.red.withAlphaComponent(0.13).setFill()
      pocket.fill()
    }

    // Curves
    strokeLine(keepCum, xOf: xOf, yOf: yOf, color: PaxTheme.DashboardColor.red, dashed: isPositive)
    strokeLine(actCum, xOf: xOf, yOf: yOf, color: PaxTheme.DashboardColor.green, dashed: false)

    // Right-end price labels
    let endKeepY = yOf(keepCum[n])
    var endActY = yOf(actCum[n])
    if abs(endActY - endKeepY) < 12 { endActY = max(bottom, endKeepY - 12) }
    drawEndLabel(
      AISessionAdvisorFormat.money(keepCum[n]), x: right + 5, y: endKeepY,
      color: PaxTheme.DashboardColor.redLabel)
    drawEndLabel(
      AISessionAdvisorFormat.money(actCum[n]), x: right + 5, y: endActY,
      color: PaxTheme.DashboardColor.greenLabel)

    // Break-even dot
    if let cross = crossStep, !isMuted, keepCum[n] - actCum[n] >= 0.02 {
      drawDot(
        at: NSPoint(x: xOf(cross), y: yOf(actCum[cross])), color: PaxTheme.DashboardColor.green)
    }

    // Hover guide & dots
    if let h = hoverStep, h <= n {
      let hx = xOf(h)
      let guide = NSBezierPath()
      guide.move(to: NSPoint(x: hx, y: bottom))
      guide.line(to: NSPoint(x: hx, y: top))
      guide.setLineDash([3, 3], count: 2, phase: 0)
      PaxTheme.Color.text.withAlphaComponent(0.3).setStroke()
      guide.lineWidth = 1
      guide.stroke()
      drawDot(at: NSPoint(x: hx, y: yOf(keepCum[h])), color: PaxTheme.DashboardColor.red)
      drawDot(at: NSPoint(x: hx, y: yOf(actCum[h])), color: PaxTheme.DashboardColor.green)
    }
  }

  private func strokeLine(
    _ values: [Double], xOf: (Int) -> CGFloat, yOf: (Double) -> CGFloat,
    color: NSColor, dashed: Bool
  ) {
    let path = NSBezierPath()
    for (idx, val) in values.enumerated() {
      let pt = NSPoint(x: xOf(idx), y: yOf(val))
      if idx == 0 { path.move(to: pt) } else { path.line(to: pt) }
    }
    path.lineWidth = 2.1
    if dashed { path.setLineDash([4, 4], count: 2, phase: 0) }
    color.setStroke()
    path.stroke()
  }

  private func drawEndLabel(_ text: String, x: CGFloat, y: CGFloat, color: NSColor) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
      .foregroundColor: color,
    ]
    let sz = (text as NSString).size(withAttributes: attrs)
    (text as NSString).draw(at: NSPoint(x: x, y: y - sz.height / 2), withAttributes: attrs)
  }

  private func drawDot(at center: NSPoint, color: NSColor) {
    let r: CGFloat = 3.8
    let oval = NSBezierPath(
      ovalIn: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    color.setFill()
    oval.fill()
    PaxTheme.Color.card.setStroke()
    oval.lineWidth = 1.4
    oval.stroke()
  }

  private func setupHoverCard() {
    hoverCard.isHidden = true
    hoverTitle.font = PaxTheme.Typography.label(size: 11, weight: .semibold)
    hoverTitle.textColor = PaxTheme.Color.text

    let r1 = kvRow(hoverKeepName, hoverKeepVal, color: PaxTheme.DashboardColor.redLabel)
    let r2 = kvRow(hoverActName, hoverActVal, color: PaxTheme.DashboardColor.greenLabel)
    let sep = NSBox()
    sep.boxType = .separator
    let r3 = kvRow(hoverDiffName, hoverDiffVal, color: PaxTheme.DashboardColor.greenLabel)

    let stack = NSStackView(views: [hoverTitle, r1, r2, sep, r3])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false
    hoverCard.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: hoverCard.leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: hoverCard.trailingAnchor, constant: -10),
      stack.topAnchor.constraint(equalTo: hoverCard.topAnchor, constant: 8),
      stack.bottomAnchor.constraint(equalTo: hoverCard.bottomAnchor, constant: -8),
      r1.widthAnchor.constraint(equalTo: stack.widthAnchor),
      r2.widthAnchor.constraint(equalTo: stack.widthAnchor),
      sep.widthAnchor.constraint(equalTo: stack.widthAnchor),
      r3.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
    addSubview(hoverCard)
  }

  private func kvRow(_ key: String, _ val: NSTextField, color: NSColor) -> NSView {
    let k = NSTextField(labelWithString: key)
    k.font = PaxTheme.Typography.label(size: 10.5)
    k.textColor = PaxTheme.Color.textSecondary
    return kvRow(k, val, color: color)
  }

  private func kvRow(_ key: NSTextField, _ val: NSTextField, color: NSColor) -> NSView {
    key.font = PaxTheme.Typography.label(size: 10.5)
    key.textColor = PaxTheme.Color.textSecondary
    val.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    val.textColor = color
    let row = NSStackView(views: [key, NSView(), val])
    row.orientation = .horizontal
    return row
  }

  private func updateHoverCard() {
    let n = max(1, min(keepCum.count, actCum.count) - 1)
    guard let h = hoverStep, h >= 1, h <= n else {
      hoverCard.isHidden = true
      return
    }
    let kCost = keepCum[h]
    let aCost = actCum[h]
    let diff = kCost - aCost

    hoverTitle.stringValue = isEnglish ? "After +\(h) steps" : "继续 \(h) 步对比"
    hoverKeepName.stringValue = isEnglish ? "No change" : "不做调整"
    hoverKeepVal.stringValue = AISessionAdvisorFormat.money(kCost)
    hoverActName.stringValue = actionShortLabel
    hoverActVal.stringValue = AISessionAdvisorFormat.money(aCost)
    hoverDiffName.stringValue =
      diff >= 0
      ? (isEnglish ? "Est. savings" : "预计节省")
      : (isEnglish ? "Not paid back" : "尚未回本")
    hoverDiffVal.stringValue =
      diff >= 0
      ? "+\(AISessionAdvisorFormat.money(diff))"
      : (isEnglish
        ? "+\(AISessionAdvisorFormat.money(-diff)) extra"
        : "多花 \(AISessionAdvisorFormat.money(-diff))")
    hoverDiffVal.textColor =
      diff >= 0 ? PaxTheme.DashboardColor.greenLabel : PaxTheme.DashboardColor.redLabel

    hoverCard.isHidden = false
    let cardW: CGFloat = 176
    let cardH: CGFloat = 92
    let plotW = max(40, bounds.width - padLeft - padRight)
    let hx = padLeft + (CGFloat(h) / CGFloat(n)) * plotW
    let placeLeft = hx > bounds.width * 0.52
    let x = placeLeft ? max(4, hx - cardW - 10) : min(bounds.width - cardW - 4, hx + 10)
    hoverCard.frame = NSRect(x: x, y: bounds.height - cardH - 8, width: cardW, height: cardH)
  }
}
