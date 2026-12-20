import AppKit
import QuartzCore

/// A bounded proportion mark reused by summaries, rankings, and category distributions.
public final class PaxShareBar: NSView {
  private var segments: [PaxChartSegment]
  private var colors: [NSColor]
  private var striped: Set<Int>
  /// Fills each segment lighter→colour left to right instead of a flat colour.
  private let gradient: Bool
  /// Denominator may include categories omitted from this row (e.g. a single model's share).
  private var total: Double
  public init(
    segments: [PaxChartSegment], colors: [NSColor], striped: Set<Int> = [], gradient: Bool = false,
    total: Double? = nil
  ) {
    self.gradient = gradient
    self.segments = segments
    self.colors = colors
    self.striped = striped
    self.total = total ?? segments.reduce(0) { $0 + max(0, $1.value) }
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(segments.map { "\($0.label)：\($0.value)" }.joined(separator: "，"))
  }
  private var displayValues: [Double] = []
  private var startValues: [Double] = []
  private var targetValues: [Double] = []
  private var animStart: CFTimeInterval = 0
  private nonisolated(unsafe) var animLink: CADisplayLink?

  public func update(
    segments: [PaxChartSegment], colors: [NSColor], striped: Set<Int> = [], total: Double? = nil
  ) {
    let nextTotal = total ?? segments.reduce(0) { $0 + max(0, $1.value) }
    let sameSegments =
      self.segments.count == segments.count
      && zip(self.segments, segments).allSatisfy { $0.label == $1.label && $0.value == $1.value }
    guard
      !sameSegments || self.colors != colors || self.striped != striped
        || self.total != nextTotal
    else { return }
    let oldFractions =
      !displayValues.isEmpty && displayValues.count == segments.count
      ? displayValues
      : (self.segments.count == segments.count && self.total > 0
        ? self.segments.map { max(0, min(self.total, $0.value)) / self.total }
        : [])
    self.segments = segments
    self.colors = colors
    self.striped = striped
    self.total = nextTotal
    setAccessibilityLabel(segments.map { "\($0.label)：\($0.value)" }.joined(separator: "，"))
    let nextFractions =
      nextTotal > 0 ? segments.map { max(0, min(nextTotal, $0.value)) / nextTotal } : []
    if window != nil, !PaxMotion.reducesMotion, PaxMotion.durationScale > 0,
      oldFractions.count == nextFractions.count, !nextFractions.isEmpty,
      oldFractions != nextFractions
    {
      startValues = oldFractions
      targetValues = nextFractions
      displayValues = oldFractions
      animStart = CACurrentMediaTime()
      startAnimLink()
    } else {
      stopAnimLink()
      displayValues = nextFractions
      needsDisplay = true
    }
  }
  deinit { animLink?.invalidate() }
  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      stopAnimLink()
    }
  }
  private func startAnimLink() {
    if let existing = animLink {
      if existing.isPaused { existing.isPaused = false }
      return
    }
    let link = displayLink(target: self, selector: #selector(tickShareBar(_:)))
    link.preferredFrameRateRange = PaxMotion.frameRateRange120
    link.add(to: .main, forMode: .common)
    animLink = link
  }
  private func stopAnimLink() {
    animLink?.invalidate()
    animLink = nil
  }
  @objc private func tickShareBar(_ link: CADisplayLink) {
    let elapsed = (link.targetTimestamp - animStart) / max(0.01, PaxMotion.durationScale)
    if elapsed >= 0.36 {
      displayValues = targetValues
      stopAnimLink()
      needsDisplay = true
      return
    }
    let p = PaxMotion.springProgress(elapsed: elapsed, stiffness: 360, damping: 32)
    displayValues = zip(startValues, targetValues).map { $0 + ($1 - $0) * p }
    needsDisplay = true
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override var intrinsicContentSize: NSSize {
    .init(width: NSView.noIntrinsicMetric, height: PaxTheme.Chart.shareBarHeight)
  }
  public override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath(
      roundedRect: bounds, xRadius: PaxTheme.Radius.control / 2,
      yRadius: PaxTheme.Radius.control / 2)
    NSGradient(colors: PaxTheme.DashboardColor.track)?.draw(in: path, angle: 0)
    guard total.isFinite, total > 0 else { return }
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    var x = bounds.minX
    for (index, segment) in segments.enumerated() {
      let fraction =
        displayValues.indices.contains(index)
        ? max(0, min(1, displayValues[index]))
        : max(0, min(total, segment.value)) / total
      let width = fraction * bounds.width
      let rect = NSRect(
        x: x, y: 0, width: max(0, width - PaxTheme.Layout.cardBorder), height: bounds.height)
      let color = colors.isEmpty ? PaxTheme.Routes.blue : colors[index % colors.count]
      color.setFill()
      // A lone segment gets a rounded end so it reads as a pill on the track.
      let shape =
        segments.count == 1
        ? NSBezierPath(roundedRect: rect, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        : NSBezierPath(rect: rect)
      if gradient {
        let light = color.blended(withFraction: 0.38, of: .white) ?? color
        NSGradient(starting: light, ending: color)?.draw(in: shape, angle: 0)
      } else {
        shape.fill()
      }
      if striped.contains(index) {
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Self.stripes(in: rect)
        NSGraphicsContext.restoreGraphicsState()
      }
      x += width
    }
    NSGraphicsContext.restoreGraphicsState()
  }
  public static func stripes(in rect: NSRect) {
    guard rect.width > 0, rect.height > 0 else { return }
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: rect).addClip()
    let c = PaxTheme.Chart.self
    c.stripeColor.withAlphaComponent(c.stripeOpacity).setStroke()
    let path = NSBezierPath()
    path.lineWidth = c.stripeWidth
    for x in stride(from: rect.minX - rect.height, through: rect.maxX, by: c.stripePeriod) {
      path.move(to: .init(x: x, y: rect.minY))
      path.line(to: .init(x: x + rect.height, y: rect.maxY))
    }
    path.stroke()
    NSGraphicsContext.restoreGraphicsState()
  }
}
