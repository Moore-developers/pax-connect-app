import AppKit
import QuartzCore

/// Reusable 120Hz ProMotion frame-paced dirty-mask coalescer backed by `NSView.displayLink`.
/// Multiple `markDirty(_:)` calls within the same vsync collapse into a single `onFlush` callback,
/// and the display link automatically pauses when idle (zero background CPU wakeups).
@MainActor
public final class PaxFrameCoalescer<Mask: OptionSet> {
  private weak var hostView: NSView?
  private var displayLink: CADisplayLink?
  private var dirty: Mask = []
  private var scheduledFallback = false
  private let onFlush: @MainActor (Mask) -> Void

  public init(hostView: NSView, onFlush: @escaping @MainActor (Mask) -> Void) {
    self.hostView = hostView
    self.onFlush = onFlush
  }

  isolated deinit {
    displayLink?.invalidate()
  }

  public func attach(to view: NSView) {
    if hostView !== view {
      displayLink?.invalidate()
      displayLink = nil
      hostView = view
    }
    if !dirty.isEmpty { resume() }
  }

  public func markDirty(_ mask: Mask) {
    dirty.formUnion(mask)
    resume()
  }

  public func flushNow() {
    guard !dirty.isEmpty else { return }
    let pending = dirty
    dirty = []
    displayLink?.isPaused = true
    onFlush(pending)
  }

  public func invalidate() {
    dirty = []
    displayLink?.invalidate()
    displayLink = nil
  }

  private func resume() {
    guard let hostView else { return }
    if hostView.window != nil {
      let link: CADisplayLink
      if let existing = displayLink {
        link = existing
      } else {
        link = hostView.displayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = PaxMotion.frameRateRange120
        link.add(to: .main, forMode: .common)
        displayLink = link
      }
      if link.isPaused { link.isPaused = false }
    } else if !scheduledFallback {
      scheduledFallback = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.scheduledFallback = false
        self.flushNow()
      }
    }
  }

  @objc private func step(_ sender: CADisplayLink) {
    flushNow()
  }
}
