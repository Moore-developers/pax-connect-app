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
  private var isAnimating = false
  private var startValue: Double = 0
  private var targetValue: Double?
  private var currentValue: Double?
  private var startTime: CFTimeInterval = 0
  private let duration: CFTimeInterval = 0.22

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

  /// Updates the displayed numeric value. Returns `true` if the value changed.
  @discardableResult
  public func setNumericValue(
    _ next: Double?, fallback: String = "—", animated: Bool
  ) -> Bool {
    if next == targetValue {
      let expected = next.map(valueFormatter) ?? fallback
      if !isAnimating, stringValue != expected {
        stringValue = expected
        return true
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
    guard animated, window != nil, let from = previous, from.isFinite, next.isFinite, from != next
    else {
      stopDisplayLink()
      currentValue = next
      let text = valueFormatter(next)
      if stringValue != text { stringValue = text }
      return true
    }
    startValue = from
    startTime = CACurrentMediaTime()
    startDisplayLink()
    return true
  }

  private func finishImmediately() {
    stopDisplayLink()
    if let target = targetValue {
      currentValue = target
      let text = valueFormatter(target)
      if stringValue != text { stringValue = text }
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
    let text = valueFormatter(value)
    if stringValue != text { stringValue = text }
    if rawT >= 1.0 {
      isAnimating = false
      return false
    }
    return true
  }
}
