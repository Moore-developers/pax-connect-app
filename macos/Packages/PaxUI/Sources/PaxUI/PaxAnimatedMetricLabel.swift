import AppKit
import QuartzCore

/// Shared 120Hz ProMotion ticker so 20–40 visible metric labels drive from a single CADisplayLink.
@MainActor
private final class PaxMetricAnimationTicker: NSObject {
  static let shared = PaxMetricAnimationTicker()
  private var displayLink: CADisplayLink?
  private var entries: [ObjectIdentifier: WeakLabel] = [:]

  private final class WeakLabel {
    weak var value: PaxAnimatedMetricLabel?
    init(_ value: PaxAnimatedMetricLabel) { self.value = value }
  }

  func register(_ label: PaxAnimatedMetricLabel) {
    entries[ObjectIdentifier(label)] = WeakLabel(label)
    if displayLink == nil {
      let link: CADisplayLink
      if let screen = label.window?.screen ?? NSScreen.main {
        link = screen.displayLink(target: self, selector: #selector(step))
      } else {
        link = label.displayLink(target: self, selector: #selector(step))
      }
      link.preferredFrameRateRange = PaxMotion.frameRateRange120
      link.add(to: .main, forMode: .common)
      displayLink = link
    }
  }

  func unregister(_ label: PaxAnimatedMetricLabel) {
    entries.removeValue(forKey: ObjectIdentifier(label))
    if entries.isEmpty {
      displayLink?.invalidate()
      displayLink = nil
    }
  }

  @objc private func step(_ sender: CADisplayLink) {
    let now = CACurrentMediaTime()
    var dead: [ObjectIdentifier] = []
    for (id, box) in entries {
      guard let label = box.value else {
        dead.append(id)
        continue
      }
      if label.window == nil || label.window?.isVisible == false
        || label.window?.isMiniaturized == true
      {
        label.finishForOcclusion()
        dead.append(id)
        continue
      }
      if !label.advanceAnimation(at: now) {
        dead.append(id)
      }
    }
    for id in dead {
      entries.removeValue(forKey: id)
    }
    if entries.isEmpty {
      displayLink?.invalidate()
      displayLink = nil
    }
  }
}

/// Reusable 120Hz ProMotion animated numeric label (`NSTextField` subclass).
/// Smoothly interpolates numeric transitions (latency ms, connection count, upload/download bytes)
/// using a shared 120Hz `CADisplayLink` with Apple ease-out easing and zero idle CPU.
@MainActor
public final class PaxAnimatedMetricLabel: NSTextField {
  public var valueFormatter: (Double) -> String = { String(Int($0.rounded())) }
  public var attributedFormatter: ((Double) -> NSAttributedString)?
  private var isAnimating = false
  private var startValue: Double = 0
  private var targetValue: Double?
  private var currentValue: Double?
  private var startTime: CFTimeInterval = 0
  private let duration: CFTimeInterval = 0.36
  private var lastMeasuredWidth: CGFloat = 0

  public override var intrinsicContentSize: NSSize {
    let current = currentCellSize()
    guard isAnimating, let target = targetValue else { return current }
    let targetSize = measureTargetCellSize(for: target)
    return NSSize(
      width: max(current.width, targetSize.width),
      height: max(current.height, targetSize.height))
  }

  public override var fittingSize: NSSize {
    intrinsicContentSize
  }

  private func currentCellSize() -> NSSize {
    let unbounded = NSRect(x: 0, y: 0, width: 100_000, height: 100_000)
    let cellSz = cell?.cellSize(forBounds: unbounded) ?? super.intrinsicContentSize
    return NSSize(width: ceil(cellSz.width), height: ceil(cellSz.height))
  }

  /// Measures the target text using a clone of the exact `NSTextFieldCell` so animated and
  /// idle measurements share 100% identical cell insets (zero +2~3pt horizontal breathing).
  private func measureTargetCellSize(for value: Double) -> NSSize {
    guard let copy = cell?.copy() as? NSTextFieldCell else {
      return currentCellSize()
    }
    if let attributedFormatter {
      copy.attributedStringValue = attributedFormatter(value)
    } else {
      copy.stringValue = valueFormatter(value)
    }
    let unbounded = NSRect(x: 0, y: 0, width: 100_000, height: 100_000)
    let sz = copy.cellSize(forBounds: unbounded)
    return NSSize(width: ceil(sz.width), height: ceil(sz.height))
  }

  public init(
    font: NSFont, color: NSColor = PaxTheme.Color.text, alignment: NSTextAlignment = .left,
    format: @escaping (Double) -> String = { String(Int($0.rounded())) }
  ) {
    self.valueFormatter = format
    super.init(frame: .zero)
    isEditable = false
    isSelectable = false
    isBordered = false
    drawsBackground = false
    self.font = font
    textColor = color
    self.alignment = alignment
    cell?.usesSingleLineMode = true
    lineBreakMode = .byTruncatingTail
    wantsLayer = true
    layer?.masksToBounds = true
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  isolated deinit {
    if isAnimating {
      PaxMetricAnimationTicker.shared.unregister(self)
    }
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { finishImmediately() }
  }

  /// Updates from a pre-formatted decimal string (e.g. `"1.234"`, `"42.1"`, `"182"`, `"—"`),
  /// automatically matching its decimal precision during 120Hz ease-out interpolation.
  @discardableResult
  public func setDisplayNumber(_ text: String, animated: Bool) -> Bool {
    guard let parsed = Double(text), parsed.isFinite else {
      return setNumericValue(nil, fallback: text, animated: false)
    }
    let decimals: Int
    if let dot = text.firstIndex(of: ".") {
      decimals = text.distance(from: text.index(after: dot), to: text.endIndex)
    } else {
      decimals = 0
    }
    valueFormatter =
      decimals == 0
      ? { String(Int($0.rounded())) }
      : { String(format: "%.\(decimals)f", $0) }
    return setNumericValue(parsed, fallback: text, animated: animated)
  }

  /// Updates the displayed numeric value. Returns `true` if the value changed.
  @discardableResult
  public func setNumericValue(
    _ next: Double?, fallback: String = "—", animated: Bool
  ) -> Bool {
    if next == targetValue {
      if !isAnimating {
        return applyRendered(next, fallback: fallback)
      }
      return false
    }
    let previous = currentValue
    targetValue = next
    guard let next else {
      stopDisplayLink()
      currentValue = nil
      if stringValue != fallback { stringValue = fallback }
      return true
    }
    guard animated, !PaxMotion.reducesMotion, PaxMotion.durationScale > 0,
      let window, window.isVisible, !window.isMiniaturized,
      let from = previous, from.isFinite, next.isFinite, from != next
    else {
      stopDisplayLink()
      currentValue = next
      _ = applyRendered(next, fallback: fallback)
      invalidateIntrinsicContentSize()
      lastMeasuredWidth = intrinsicContentSize.width
      return true
    }

    let fromText = renderedString(for: from)
    let toText = renderedString(for: next)
    if fromText == toText {
      stopDisplayLink()
      currentValue = next
      return false
    }

    // Check whether intermediate formatted values exist for a smooth counting roll.
    // For 1–2 step precision ticks (e.g. 5.2 MB → 5.3 MB, 1.3 s → 1.4 s), use a crisp
    // 120Hz GPU odometer vertical push-roll so the change is unmistakably alive instead of a 1-frame snap.
    let q1Text = renderedString(for: from + (next - from) * 0.25)
    let midText = renderedString(for: from + (next - from) * 0.50)
    let q3Text = renderedString(for: from + (next - from) * 0.75)
    let distinctIntermediates = Set([q1Text, midText, q3Text]).subtracting([fromText, toText])
    if distinctIntermediates.count < 2 {
      stopDisplayLink()
      currentValue = next
      triggerOdometerRoll(increasing: next > from)
      _ = applyRendered(next, fallback: fallback)
      invalidateIntrinsicContentSize()
      let neededW = intrinsicContentSize.width
      if neededW > bounds.width || abs(neededW - lastMeasuredWidth) > 0.5 {
        lastMeasuredWidth = neededW
        superview?.needsLayout = true
      }
      return true
    }

    if lastMeasuredWidth == 0 {
      lastMeasuredWidth = currentCellSize().width
    }
    startValue = from
    startTime = CACurrentMediaTime()
    startDisplayLink()
    invalidateIntrinsicContentSize()
    let neededW = intrinsicContentSize.width
    if neededW > bounds.width || abs(neededW - lastMeasuredWidth) > 0.5 {
      lastMeasuredWidth = neededW
      superview?.needsLayout = true
    }
    return true
  }

  private func renderedString(for value: Double) -> String {
    if let attributedFormatter { return attributedFormatter(value).string }
    return valueFormatter(value)
  }

  private func triggerOdometerRoll(increasing: Bool) {
    wantsLayer = true
    guard let layer else { return }
    layer.masksToBounds = true
    let transition = CATransition()
    transition.type = .push
    let flipped = layer.isGeometryFlipped
    let pushUp: CATransitionSubtype = flipped ? .fromTop : .fromBottom
    let pushDown: CATransitionSubtype = flipped ? .fromBottom : .fromTop
    transition.subtype = increasing ? pushUp : pushDown
    transition.duration = 0.28 * PaxMotion.durationScale
    transition.timingFunction = CAMediaTimingFunction(controlPoints: 0.20, 1.0, 0.32, 1.0)
    transition.preferredFrameRateRange = PaxMotion.frameRateRange120
    layer.add(transition, forKey: "pax.numeric.odometer")
  }

  @discardableResult
  private func applyRendered(_ value: Double?, fallback: String = "—") -> Bool {
    guard let value else {
      if stringValue != fallback {
        stringValue = fallback
        return true
      }
      return false
    }
    if let attributedFormatter {
      let attr = attributedFormatter(value)
      if attributedStringValue != attr {
        attributedStringValue = attr
        return true
      }
      return false
    }
    let text = valueFormatter(value)
    if stringValue != text {
      stringValue = text
      return true
    }
    return false
  }

  fileprivate func finishForOcclusion() {
    isAnimating = false
    if let target = targetValue {
      currentValue = target
      _ = applyRendered(target)
    }
  }

  private func finishImmediately() {
    stopDisplayLink()
    if let target = targetValue {
      currentValue = target
      _ = applyRendered(target)
      invalidateIntrinsicContentSize()
      superview?.needsLayout = true
    }
  }

  private func startDisplayLink() {
    guard !isAnimating else { return }
    isAnimating = true
    PaxMetricAnimationTicker.shared.register(self)
  }

  private func stopDisplayLink() {
    guard isAnimating else { return }
    isAnimating = false
    PaxMetricAnimationTicker.shared.unregister(self)
  }

  fileprivate func advanceAnimation(at now: CFTimeInterval) -> Bool {
    guard let target = targetValue else {
      isAnimating = false
      return false
    }
    let elapsed = now - startTime
    let rawT = min(1.0, max(0.0, elapsed / duration))
    let inv = 1.0 - rawT
    let eased = 1.0 - inv * inv * inv
    let value = rawT >= 1.0 ? target : startValue + (target - startValue) * eased
    currentValue = value
    _ = applyRendered(value)
    let curW = currentCellSize().width
    if curW > bounds.width {
      invalidateIntrinsicContentSize()
      superview?.needsLayout = true
    }
    if rawT >= 1.0 {
      isAnimating = false
      invalidateIntrinsicContentSize()
      let finalW = intrinsicContentSize.width
      if abs(finalW - lastMeasuredWidth) > 0.5 {
        lastMeasuredWidth = finalW
        superview?.needsLayout = true
      }
      return false
    }
    return true
  }
}
