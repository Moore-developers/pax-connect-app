import AppKit

/// Reusable two-line metric: pure frame layout for zero-constraint 120fps scrolling.
public final class PaxMetricCell: NSView {
  private let value = PaxText.label("", font: PaxTheme.Typography.metric(size: PaxTheme.Table.font))
  private let caption = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  public override var isFlipped: Bool { true }
  public override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: 32)
  }
  public init() {
    super.init(frame: .zero)
    for label in [value, caption] {
      label.alignment = .right
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      addSubview(label)
    }
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override func layout() {
    super.layout()
    let w = bounds.width
    let vh: CGFloat = 17
    let ch: CGFloat = 13
    let gap = PaxTheme.Spacing.xs
    if caption.isHidden {
      value.frame = NSRect(x: 0, y: max(0, floor((bounds.height - vh) / 2)), width: w, height: vh)
    } else {
      let total = vh + gap + ch
      let top = max(0, floor((bounds.height - total) / 2))
      value.frame = NSRect(x: 0, y: top, width: w, height: vh)
      caption.frame = NSRect(x: 0, y: top + vh + gap, width: w, height: ch)
    }
  }
  public func apply(value: String, caption: String) {
    if self.value.stringValue != value { self.value.stringValue = value }
    if self.caption.stringValue != caption { self.caption.stringValue = caption }
    let hideCaption = caption.isEmpty
    if self.caption.isHidden != hideCaption {
      self.caption.isHidden = hideCaption
      needsLayout = true
    }
    toolTip = hideCaption ? value : value + " · " + caption
  }
}
