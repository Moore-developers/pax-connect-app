import AppKit
import QuartzCore

/// 滑块位移的一次运行：120Hz 真实二阶物理弹簧，起点是被打断时的当前显示位置。
struct PaxThumbRun: Equatable {
  var from: CGFloat
  var to: CGFloat
  var start: CFTimeInterval
  var step: PaxMotion.Step

  private static let settleDuration: CFTimeInterval = 0.36

  @MainActor
  func position(at now: CFTimeInterval) -> CGFloat {
    guard step.duration > 0 else { return to }
    let elapsed = (now - start) / max(0.01, PaxMotion.durationScale)
    if elapsed >= Self.settleDuration { return to }
    let eased = PaxMotion.springProgress(elapsed: elapsed, stiffness: 420, damping: 32)
    return from + (to - from) * CGFloat(eased)
  }
  @MainActor
  func finished(at now: CFTimeInterval) -> Bool {
    guard step.duration > 0 else { return true }
    return (now - start) >= Self.settleDuration * max(0.01, PaxMotion.durationScale)
  }
}

extension PaxTabs {
  /// 状态（selectedIndex / AX）已是终值；这里只推进绘制用的 `thumbPosition`。
  /// 从当前显示位置出发，打断即接管；减少动态效果、无窗口或无可见位移时即时到位。
  func animateThumb(to target: CGFloat, now: CFTimeInterval = CACurrentMediaTime()) {
    stopThumbDriver()
    let step = PaxMotion.plan(.indicator).primary
    guard window != nil, step.duration > 0, thumbPosition != target else {
      thumbPosition = target
      needsDisplay = true
      return
    }
    thumbRun = PaxThumbRun(from: thumbPosition, to: target, start: now, step: step)
    let link = displayLink(target: self, selector: #selector(thumbTick(_:)))
    link.preferredFrameRateRange = PaxMotion.frameRateRange120
    link.add(to: .main, forMode: .common)
    thumbLink = link
  }

  /// 按给定时刻推进一帧；到时落终值并停止驱动。
  func advanceThumb(now: CFTimeInterval) {
    guard let run = thumbRun else { return }
    thumbPosition = run.position(at: now)
    if usesGlassThumb {
      syncGlassThumb()
    } else {
      needsDisplay = true
    }
    if run.finished(at: now) {
      thumbRun = nil
      stopThumbDriver()
      if usesGlassThumb { syncGlassThumb() }
    }
  }

  /// 停止动画并保持当前显示位置（拖动接管时用）。
  func cancelThumbAnimation() {
    thumbRun = nil
    stopThumbDriver()
  }

  /// 停止动画并落到终值（离开窗口时用）。
  func settleThumb() {
    thumbRun = nil
    stopThumbDriver()
    thumbPosition = CGFloat(selectedIndex)
    syncGlassThumb()
    needsDisplay = true
  }

  /// Tier 2 玻璃滑块判定：
  /// - `.mode`（代理/直连）：仅 macOS 27 使用交互式 Liquid Glass 滑块；26/15 保持既有自定义外观。
  /// - `.tabs`（页面顶部筛选）：开启 `usesMaterialChrome` 且 macOS 26/27 时使用 Liquid Glass 滑块；15 保持实底。
  var usesGlassThumb: Bool {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return false }
    switch style {
    case .mode:
      return PaxMaterialTier.current == .interactive27
    case .tabs:
      return usesMaterialChrome && PaxMaterialTier.current != .sequoia15
    }
  }

  func syncGlassThumb(rects: [NSRect]? = nil, thumbRect: NSRect? = nil) {
    guard usesGlassThumb else {
      glassThumbView?.isHidden = true
      return
    }
    let resolvedRects = rects ?? segmentRects
    let hasSelection = selectedIndex >= 0 && selectedIndex < resolvedRects.count
    let resolvedThumb =
      hasSelection
      ? (thumbRect ?? self.thumbRect(at: dragPosition ?? thumbPosition, in: resolvedRects))
      : .zero
    guard !resolvedRects.isEmpty else { return }

    let glass: PaxMaterialSurface
    let activeLabel: PaxTabsActiveThumbView
    if let existing = glassThumbView, let label = labelOverlayView as? PaxTabsActiveThumbView {
      glass = existing
      activeLabel = label
    } else {
      let created = PaxMaterialSurface(
        style: .regular,
        cornerRadius: style == .mode ? max(1, resolvedThumb.height / 2) : PaxTheme.Dashboard.tabRadius,
        interactive: true,
        role: .floatingControl)
      created.passesThroughHits = true
      let label = PaxTabsActiveThumbView(owner: self)
      created.contentView = label
      addSubview(created, positioned: .below, relativeTo: subviews.first)
      glassThumbView = created
      labelOverlayView = label
      glass = created
      activeLabel = label
    }

    let showThumb = hasSelection && resolvedThumb.width > 0 && resolvedThumb.height > 0
    glass.isHidden = !showThumb
    if showThumb {
      glass.frame = resolvedThumb
      glass.cornerRadius = style == .mode ? resolvedThumb.height / 2 : PaxTheme.Dashboard.tabRadius
      glass.tintColor = nil
      activeLabel.needsDisplay = true
    }
  }

  func drawSegmentLabel(at i: Int, in rect: NSRect) {
    let c = PaxTheme.DashboardColor.self
    let mode = style == .mode
    let proxy = selectedIndex == 0
    let color =
      mode
      ? (proxy
        ? (i == selectedIndex ? c.modeProxyText : c.modeProxyInactiveText)
        : (i == selectedIndex ? c.modeDirectText : c.modeDirectInactiveText))
      : tabTextColor(selected: i == selectedIndex)
    let content =
      mode
      ? NSAttributedString(
        string: labels[i],
        attributes: [
          .font: PaxTheme.Mode.labelFont(selected: i == selectedIndex),
          .foregroundColor: isEnabled ? color : PaxTheme.Color.textSecondary,
        ])
      : text(at: i, selected: i == selectedIndex)
    let size = content.size()
    let iconSize = PaxTheme.Tabs.labelFont
    let glyphWidth = symbols[i] == nil ? 0 : iconSize + PaxTheme.Tabs.iconGap
    let x = rect.midX - (size.width + glyphWidth) / 2
    if let symbol = symbols[i], let image = PaxIcon.image(symbol, size: iconSize) {
      PaxRouteDrawing.icon(
        image,
        in: NSRect(x: x, y: rect.midY - iconSize / 2, width: iconSize, height: iconSize),
        color: isEnabled ? color : PaxTheme.Color.textSecondary)
    }
    content.draw(at: NSPoint(x: x + glyphWidth, y: rect.midY - size.height / 2))
  }

  func drawSegmentLabels(in rects: [NSRect], skipIndex: Int? = nil) {
    for i in labels.indices {
      if i == skipIndex { continue }
      guard rects.indices.contains(i) else { continue }
      drawSegmentLabel(at: i, in: rects[i])
    }
  }

  private func stopThumbDriver() {
    thumbLink?.invalidate()
    thumbLink = nil
  }

  @objc private func thumbTick(_ link: CADisplayLink) {
    advanceThumb(now: link.targetTimestamp)
  }
}

/// 嵌入 `NSGlassEffectView.contentView` 的选中项标签视图：
/// AppKit 保证 `contentView` 始终位于玻璃材质之上，避免在 `NSGlassEffectContainerView` 内被提升的玻璃层雾化。
private final class PaxTabsActiveThumbView: NSView {
  private weak var owner: PaxTabs?
  init(owner: PaxTabs) {
    self.owner = owner
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    guard let owner, owner.labels.indices.contains(owner.selectedIndex) else { return }
    owner.drawSegmentLabel(at: owner.selectedIndex, in: bounds)
  }
}
