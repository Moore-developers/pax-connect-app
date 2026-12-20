import AppKit
import QuartzCore

/// Three-segment destination bar (proxy blue / direct green / blocked red) with 120Hz
/// critically-damped spring interpolation (0% idle CPU when settled or detached).
@MainActor
final class PaxTriSegmentBarView: NSView {
  var onSelect: ((PaxTotalTrafficFilter) -> Void)?
  private var targetProxy: CGFloat = 0
  private var targetDirect: CGFloat = 0
  private var targetBlocked: CGFloat = 0
  private var proxy: CGFloat = 0
  private var direct: CGFloat = 0
  private var blocked: CGFloat = 0
  private var startProxy: CGFloat = 0
  private var startDirect: CGFloat = 0
  private var startBlocked: CGFloat = 0
  private var hasApplied = false
  private var activeFilter: PaxTotalTrafficFilter = .all
  private var standby = false
  private var proxyRect = NSRect.zero
  private var directRect = NSRect.zero
  private var blockedRect = NSRect.zero
  private nonisolated(unsafe) var animLink: CADisplayLink?
  private var animStart: CFTimeInterval = 0

  override var isFlipped: Bool { true }

  deinit {
    animLink?.invalidate()
    animLink = nil
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      stopAnimation()
      proxy = targetProxy
      direct = targetDirect
      blocked = targetBlocked
    }
  }

  func apply(
    proxy nextProxy: CGFloat, direct nextDirect: CGFloat, blocked nextBlocked: CGFloat,
    activeFilter: PaxTotalTrafficFilter, standby: Bool = false
  ) {
    if hasApplied && targetProxy == nextProxy && targetDirect == nextDirect
      && targetBlocked == nextBlocked && self.activeFilter == activeFilter
      && self.standby == standby
    {
      return
    }
    let first = !hasApplied
    let proportionsChanged =
      targetProxy != nextProxy || targetDirect != nextDirect || targetBlocked != nextBlocked
    hasApplied = true
    targetProxy = nextProxy
    targetDirect = nextDirect
    targetBlocked = nextBlocked
    self.activeFilter = activeFilter
    self.standby = standby

    if !first && proportionsChanged, !PaxMotion.reducesMotion, PaxMotion.durationScale > 0,
      let window, window.occlusionState.contains(.visible)
    {
      startProxy = proxy
      startDirect = direct
      startBlocked = blocked
      animStart = CACurrentMediaTime()
      startAnimation()
    } else {
      stopAnimation()
      proxy = nextProxy
      direct = nextDirect
      blocked = nextBlocked
      needsDisplay = true
    }
  }

  private func startAnimation() {
    guard animLink == nil else { return }
    let link = (window?.screen ?? NSScreen.main)?.displayLink(
      target: self, selector: #selector(tickBar(_:)))
      ?? displayLink(target: self, selector: #selector(tickBar(_:)))
    link.preferredFrameRateRange = PaxMotion.frameRateRange120
    link.add(to: .main, forMode: .common)
    animLink = link
  }

  private func stopAnimation() {
    animLink?.invalidate()
    animLink = nil
  }

  @objc private func tickBar(_ link: CADisplayLink) {
    let elapsed = (link.targetTimestamp - animStart) / max(0.01, PaxMotion.durationScale)
    if elapsed >= 0.42 || window?.occlusionState.contains(.visible) == false {
      proxy = targetProxy
      direct = targetDirect
      blocked = targetBlocked
      stopAnimation()
      needsDisplay = true
      return
    }
    let p = PaxMotion.springProgress(elapsed: elapsed, stiffness: 360, damping: 32)
    proxy = startProxy + (targetProxy - startProxy) * p
    direct = startDirect + (targetDirect - startDirect) * p
    blocked = startBlocked + (targetBlocked - startBlocked) * p
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    if proxyRect.contains(pt) { onSelect?(.proxy) }
    else if directRect.contains(pt) { onSelect?(.direct) }
    else if blockedRect.contains(pt) { onSelect?(.blocked) }
  }

  override func draw(_ dirtyRect: NSRect) {
    let h = bounds.height
    let w = bounds.width
    let radius = h / 2
    let total = proxy + direct + blocked
    if total <= 0 {
      PaxTheme.Color.cardBorder.withAlphaComponent(0.6).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
      proxyRect = .zero
      directRect = .zero
      blockedRect = .zero
      return
    }
    let gap: CGFloat = 3
    let showBlocked = blocked > 0
    let activeSegments = (proxy > 0 ? 1 : 0) + (direct > 0 ? 1 : 0) + (showBlocked ? 1 : 0)
    let avail = max(1, w - CGFloat(max(0, activeSegments - 1)) * gap)

    var bW: CGFloat = showBlocked ? max(12, avail * (blocked / total)) : 0
    let rem = max(0, avail - bW)
    let pdTotal = max(0.001, proxy + direct)
    let pW = proxy > 0 ? rem * (proxy / pdTotal) : 0
    let dW = direct > 0 ? max(0, rem - pW) : 0
    if pW == 0 && dW == 0 { bW = avail }

    var x: CGFloat = 0
    proxyRect = .zero
    directRect = .zero
    blockedRect = .zero

    func drawSeg(_ segW: CGFloat, color: NSColor, filter: PaxTotalTrafficFilter) -> NSRect {
      guard segW > 0 else { return .zero }
      let rect = NSRect(x: x, y: 0, width: segW, height: h)
      let dimmed = activeFilter != .all && activeFilter != filter
      let alpha: CGFloat = dimmed ? 0.22 : (standby && activeFilter == .all ? 0.55 : 1.0)
      color.withAlphaComponent(alpha).setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      x += segW + gap
      return rect
    }

    proxyRect = drawSeg(pW, color: .systemBlue, filter: .proxy)
    directRect = drawSeg(dW, color: PaxTheme.DashboardColor.green, filter: .direct)
    blockedRect = drawSeg(bW, color: PaxTheme.DashboardColor.red, filter: .blocked)
  }
}
