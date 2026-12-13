import AppKit

/// 图例标记：默认实心圆点，支持空心圆环（伴随指标/参照项）与方块。
public final class PaxLegendDot: NSView {
  public enum Shape { case circle, ring, square }
  public var color: NSColor { didSet { needsDisplay = true } }
  public var shape: Shape { didSet { needsDisplay = true } }
  public init(color: NSColor, shape: Shape = .circle) {
    self.color = color
    self.shape = shape
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override var intrinsicContentSize: NSSize {
    .init(width: PaxTheme.Chart.proportionDot, height: PaxTheme.Chart.proportionDot)
  }
  public override func draw(_ dirtyRect: NSRect) {
    switch shape {
    case .square:
      color.setFill()
      NSBezierPath(rect: bounds).fill()
    case .circle:
      color.setFill()
      NSBezierPath(ovalIn: bounds).fill()
    case .ring:
      let stroke: CGFloat = 1.5
      let path = NSBezierPath(ovalIn: bounds.insetBy(dx: stroke / 2, dy: stroke / 2))
      path.lineWidth = stroke
      color.setStroke()
      path.stroke()
    }
  }
  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}
