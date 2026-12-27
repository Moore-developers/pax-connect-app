import AppKit
import PaxUI
import QuartzCore

/// 全表共享单链 120Hz ProMotion 弹簧计时器：所有可见流量条共用 1 条 CADisplayLink，静止自动销毁（0 唤醒）。
@MainActor
final class TelemetryBarSpringTicker: NSObject {
  static let shared = TelemetryBarSpringTicker()
  private var displayLink: CADisplayLink?
  private var entries: [ObjectIdentifier: WeakCell] = [:]

  private final class WeakCell {
    weak var value: TelemetryVolumeCell?
    init(_ value: TelemetryVolumeCell) { self.value = value }
  }

  var isRunning: Bool { displayLink != nil }

  func register(_ cell: TelemetryVolumeCell) {
    entries[ObjectIdentifier(cell)] = WeakCell(cell)
    if displayLink == nil {
      let link: CADisplayLink
      if let screen = cell.window?.screen ?? NSScreen.main {
        link = screen.displayLink(target: self, selector: #selector(step))
      } else {
        link = cell.displayLink(target: self, selector: #selector(step))
      }
      link.preferredFrameRateRange = PaxMotion.frameRateRange120
      link.add(to: .main, forMode: .common)
      displayLink = link
    }
  }

  func unregister(_ cell: TelemetryVolumeCell) {
    entries.removeValue(forKey: ObjectIdentifier(cell))
    if entries.isEmpty {
      displayLink?.invalidate()
      displayLink = nil
    }
  }

  @objc private func step(_ sender: CADisplayLink) {
    let now = sender.targetTimestamp
    var dead: [ObjectIdentifier] = []
    for (id, box) in entries {
      guard let cell = box.value else {
        dead.append(id)
        continue
      }
      if cell.window?.occlusionState.contains(.visible) == false {
        cell.settleBarImmediately()
        dead.append(id)
        continue
      }
      if !cell.advanceBarSpring(at: now) {
        dead.append(id)
      }
    }
    for id in dead { entries.removeValue(forKey: id) }
    if entries.isEmpty {
      displayLink?.invalidate()
      displayLink = nil
    }
  }
}

/// 域名行悬停快切微胶囊按钮（支持 120Hz 按压微缩回弹）。
@MainActor
final class TelemetryMiniPillButton: NSButton {
  private let isDirect: Bool
  private let bgGrad = CAGradientLayer()
  var onClick: (() -> Void)?

  init(isDirect: Bool) {
    self.isDirect = isDirect
    super.init(frame: .zero)
    isBordered = false
    focusRingType = .none
    wantsLayer = true
    layer?.cornerRadius = 10.5
    layer?.borderWidth = 0.85
    layer?.masksToBounds = true
    bgGrad.startPoint = CGPoint(x: 0.5, y: 0)
    bgGrad.endPoint = CGPoint(x: 0.5, y: 1)
    layer?.insertSublayer(bgGrad, at: 0)
    target = self
    action = #selector(clicked)
    refreshColors()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func setTitle(_ text: String) {
    attributedTitle = NSAttributedString(
      string: text,
      attributes: [
        .font: PaxTheme.Typography.label(size: 11, weight: .semibold),
        .foregroundColor: isDirect ? PaxTheme.Telemetry.directText : PaxTheme.Telemetry.proxyText,
      ])
  }

  override func mouseDown(with event: NSEvent) {
    PaxMotion.animatePress(self, pressed: true, scale: 0.96)
    super.mouseDown(with: event)
    PaxMotion.animatePress(self, pressed: false, scale: 0.96)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshColors()
  }

  private func refreshColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      bgGrad.colors =
        isDirect
        ? [PaxTheme.Telemetry.directTop.cgColor, PaxTheme.Telemetry.directBottom.cgColor]
        : [PaxTheme.Telemetry.proxyTop.cgColor, PaxTheme.Telemetry.proxyBottom.cgColor]
      layer?.borderColor =
        (isDirect ? PaxTheme.Telemetry.directBorder : PaxTheme.Telemetry.proxyBorder).cgColor
    }
  }

  override func layout() {
    super.layout()
    bgGrad.frame = bounds
  }

  @objc private func clicked() { onClick?() }
}

extension TelemetryVolumeCell {
  func ensureQuickControls() -> NSView {
    if let host = quickHost { return host }
    let host = NSView()
    host.wantsLayer = true
    host.layer?.opacity = 0
    host.layer?.cornerRadius = 8
    host.isHidden = true
    effectiveAppearance.performAsCurrentDrawingAppearance {
      host.layer?.backgroundColor =
        PaxTheme.Telemetry.activeRowFill.withAlphaComponent(0.95).cgColor
    }
    let direct = TelemetryMiniPillButton(isDirect: true)
    direct.setTitle(isEN ? "Direct" : "直连")
    direct.onClick = { [weak self] in self?.onQuickRoute?(true) }
    let proxy = TelemetryMiniPillButton(isDirect: false)
    proxy.setTitle(isEN ? "Proxy" : "代理")
    proxy.onClick = { [weak self] in self?.onQuickRoute?(false) }
    host.addSubview(direct)
    host.addSubview(proxy)
    addSubview(host)
    quickHost = host
    quickDirectBtn = direct
    quickProxyBtn = proxy
    layoutQuickControls()
    return host
  }

  func releaseQuickControls() {
    isHovered = false
    quickHost?.removeFromSuperview()
    quickHost = nil
    quickDirectBtn = nil
    quickProxyBtn = nil
  }

  func layoutQuickControls() {
    guard let quickHost, let quickDirectBtn, let quickProxyBtn else { return }
    let btnH: CGFloat = 21
    let btnW: CGFloat = 42
    let gap: CGFloat = 5
    let hostW = btnW * 2 + gap + 8
    let hostH = btnH + 6
    quickHost.frame = NSRect(
      x: max(0, bounds.width - hostW), y: floor((bounds.height - hostH) / 2),
      width: hostW, height: hostH)
    quickHost.layer?.cornerRadius = 8
    quickDirectBtn.frame = NSRect(x: 4, y: 3, width: btnW, height: btnH)
    quickProxyBtn.frame = NSRect(x: 4 + btnW + gap, y: 3, width: btnW, height: btnH)
  }

  func showQuickControlsOnHover() {
    guard onQuickRoute != nil else { return }
    let host = ensureQuickControls()
    guard let qLayer = host.layer else { return }
    isHovered = true
    host.isHidden = false
    let fromOpacity = qLayer.presentation()?.opacity ?? qLayer.opacity
    let cx = host.bounds.midX
    let cy = host.bounds.midY
    var startT = CATransform3DMakeTranslation(cx, cy, 0)
    startT = CATransform3DScale(startT, 0.92, 0.92, 1)
    startT = CATransform3DTranslate(startT, -cx, -cy, 0)
    let fromT = qLayer.presentation()?.transform ?? startT
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    qLayer.opacity = 1
    qLayer.transform = CATransform3DIdentity
    CATransaction.commit()
    PaxMotion.animateLayer(
      qLayer, keyPath: "opacity", from: fromOpacity, to: Float(1), preset: .snappy,
      key: "pax.quick.op")
    PaxMotion.animateLayer(
      qLayer, keyPath: "transform", from: fromT, to: CATransform3DIdentity, preset: .snappy,
      key: "pax.quick.tf")
  }

  func hideQuickControlsOnExit() {
    guard isHovered, let host = quickHost, let qLayer = host.layer else { return }
    isHovered = false
    let fromOpacity = qLayer.presentation()?.opacity ?? qLayer.opacity
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    qLayer.opacity = 0
    CATransaction.commit()
    if !PaxMotion.reducesMotion && PaxMotion.durationScale > 0 {
      let dur = 0.12 * PaxMotion.durationScale
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = fromOpacity
      fade.toValue = Float(0)
      fade.duration = dur
      fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
      fade.preferredFrameRateRange = PaxMotion.frameRateRange120
      qLayer.add(fade, forKey: "pax.quick.op")
      let hideDelay = Int((dur * 1000).rounded()) + 16
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(hideDelay))
        guard let self, !self.isHovered else { return }
        self.quickHost?.isHidden = true
      }
    } else {
      host.isHidden = true
    }
  }
}
