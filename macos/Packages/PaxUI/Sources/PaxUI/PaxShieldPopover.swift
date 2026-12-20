import AppKit
import QuartzCore

/// 防漏保护三态只读浮层的数据模型（保护中 / 未开启 / 受限）。
public struct PaxShieldStatusModel: Equatable, Codable, Sendable {
  public enum Tone: String, Equatable, Codable, Sendable {
    case protected
    case inactive
    case degraded
  }

  public struct Row: Equatable, Codable, Sendable {
    public var label: String
    public var value: String
    public var tone: Tone
    public init(label: String, value: String, tone: Tone = .protected) {
      self.label = label
      self.value = value
      self.tone = tone
    }
  }

  public var title: String
  public var subtitle: String
  public var rows: [Row]
  public var auditTitle: String
  public var settingsTitle: String

  public init(
    title: String = "防漏保护已生效",
    subtitle: String = "",
    rows: [Row] = [
      Row(label: "DNS 防泄漏", value: "DoH 加密分流", tone: .protected),
      Row(label: "WebRTC 防泄漏", value: "公网 STUN 已限制", tone: .protected),
      Row(label: "全局接管", value: "TUN 全进程接管", tone: .protected),
    ],
    auditTitle: String = "一键防漏体检",
    settingsTitle: String = "修改设置 ›"
  ) {
    self.title = title
    self.subtitle = subtitle
    self.rows = rows
    self.auditTitle = auditTitle
    self.settingsTitle = settingsTitle
  }
}

/// 120Hz ProMotion GPU 浮层面板（替代 60Hz NSPopover，使用 PaxMotion 120fps 弹簧形变与淡入淡出）。
@MainActor
private final class PaxShieldFloatingPanel: NSPanel {
  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    appearance = NSAppearance(named: .aqua)
    hasShadow = true
    level = .floating
    hidesOnDeactivate = true
    isReleasedWhenClosed = false
    collectionBehavior = [.transient, .moveToActiveSpace]
  }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

@MainActor
private final class PaxShieldPopoverView: NSView {
  private let model: PaxShieldStatusModel
  private let onAudit: () -> Void
  private let onSettings: () -> Void
  private let onHoverChanged: (Bool) -> Void

  private let cardLayerView = NSView()
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 13.5, weight: .semibold))
  private let subtitleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5, weight: .regular), secondary: true)
  private var rowViews: [(label: NSTextField, value: NSTextField, sep: NSBox)] = []
  private let footerSep = NSBox()
  private let auditButton = PaxCompactButton("", style: .text, target: nil, action: nil)
  private let settingsButton = PaxCompactButton("", style: .text, target: nil, action: nil)
  private var tracking: NSTrackingArea?

  override var isFlipped: Bool { true }

  init(
    model: PaxShieldStatusModel,
    onAudit: @escaping () -> Void,
    onSettings: @escaping () -> Void,
    onHoverChanged: @escaping (Bool) -> Void
  ) {
    self.model = model
    self.onAudit = onAudit
    self.onSettings = onSettings
    self.onHoverChanged = onHoverChanged
    super.init(frame: .zero)
    appearance = NSAppearance(named: .aqua)
    wantsLayer = true
    cardLayerView.wantsLayer = true
    cardLayerView.layer?.cornerRadius = 14
    cardLayerView.layer?.borderWidth = 1
    addSubview(cardLayerView)

    titleLabel.stringValue = model.title
    cardLayerView.addSubview(titleLabel)
    subtitleLabel.stringValue = model.subtitle
    subtitleLabel.isHidden = model.subtitle.isEmpty
    cardLayerView.addSubview(subtitleLabel)

    for row in model.rows {
      let sep = NSBox()
      sep.boxType = .separator
      let lbl = PaxText.label(
        row.label, font: PaxTheme.Typography.label(size: 12, weight: .regular), secondary: true)
      let val = PaxText.label(
        row.value, font: PaxTheme.Typography.label(size: 12, weight: .medium))
      val.alignment = .right
      switch row.tone {
      case .protected: val.textColor = PaxTheme.DashboardColor.greenLabel
      case .inactive: val.textColor = PaxTheme.Color.textSecondary
      case .degraded: val.textColor = PaxTheme.Color.amberLabel
      }
      cardLayerView.addSubview(sep)
      cardLayerView.addSubview(lbl)
      cardLayerView.addSubview(val)
      rowViews.append((lbl, val, sep))
    }

    footerSep.boxType = .separator
    cardLayerView.addSubview(footerSep)

    auditButton.title = model.auditTitle
    auditButton.target = self
    auditButton.action = #selector(handleAudit)
    settingsButton.title = model.settingsTitle
    settingsButton.target = self
    settingsButton.action = #selector(handleSettings)
    cardLayerView.addSubview(auditButton)
    cardLayerView.addSubview(settingsButton)
    updateSurfaceColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  @objc private func handleAudit() { onAudit() }
  @objc private func handleSettings() { onSettings() }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateSurfaceColors()
  }

  private func updateSurfaceColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      cardLayerView.layer?.backgroundColor = PaxTheme.Color.card.cgColor
      cardLayerView.layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let t = tracking { removeTrackingArea(t) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { onHoverChanged(true) }
  override func mouseExited(with event: NSEvent) { onHoverChanged(false) }

  override var intrinsicContentSize: NSSize {
    let rowCount = CGFloat(model.rows.count)
    let subH: CGFloat = model.subtitle.isEmpty ? 0 : 20
    let h: CGFloat = 15 + 20 + subH + 10 + rowCount * 35 + 1 + 40
    return NSSize(width: 288, height: h)
  }

  override func layout() {
    super.layout()
    cardLayerView.frame = bounds
    let padX: CGFloat = 18
    let innerW = max(1, bounds.width - padX * 2)
    var y: CGFloat = 15

    titleLabel.frame = NSRect(x: padX, y: y, width: innerW, height: 20)
    y += 22
    if !subtitleLabel.isHidden {
      subtitleLabel.frame = NSRect(x: padX, y: y, width: innerW, height: 16)
      y += 20
    }
    y += 8

    for item in rowViews {
      item.sep.frame = NSRect(x: padX, y: y, width: innerW, height: 1)
      let rowY = y + 9
      let ls = item.label.intrinsicContentSize
      let lw = min(ceil(ls.width) + 4, innerW * 0.44)
      let vw = max(1, innerW - lw - 8)
      item.label.frame = NSRect(x: padX, y: rowY, width: lw, height: 18)
      item.value.frame = NSRect(x: bounds.width - padX - vw, y: rowY, width: vw, height: 18)
      y += 35
    }

    footerSep.frame = NSRect(x: padX, y: y, width: innerW, height: 1)
    y += 10
    let asize = auditButton.intrinsicContentSize
    let ssize = settingsButton.intrinsicContentSize
    auditButton.frame = NSRect(x: padX - 4, y: y, width: asize.width, height: asize.height)
    settingsButton.frame = NSRect(
      x: bounds.width - padX - ssize.width + 4, y: y, width: ssize.width, height: ssize.height)
  }
}

/// 轻克制三态防漏微标：内部图标与文字严格垂直居中，内置 120fps GPU Hover 浮层。
@MainActor
final class PaxShieldMicroBadge: NSView {
  var onPrimaryAction: ((PaxShieldStatusModel.Tone) -> Void)?
  var onOpenSettings: (() -> Void)?

  private var tone: PaxShieldStatusModel.Tone = .inactive
  private var statusModel = PaxShieldStatusModel()
  private let icon = NSImageView()
  private let textLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5, weight: .medium))
  private var hovered = false { didSet { updateBackground() } }
  private var panelHovered = false
  private var panel: PaxShieldFloatingPanel?
  private var openTask: Task<Void, Never>?
  private var closeTask: Task<Void, Never>?
  private var isClosing = false
  private var tracking: NSTrackingArea?

  override var isFlipped: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = 6
    icon.imageScaling = .scaleProportionallyDown
    addSubview(icon)
    addSubview(textLabel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(label: String, tone: PaxShieldStatusModel.Tone, status: PaxShieldStatusModel) {
    self.tone = tone
    self.statusModel = status
    textLabel.stringValue = label
    switch tone {
    case .protected:
      icon.image = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: nil)
      icon.contentTintColor = PaxTheme.DashboardColor.green
      textLabel.textColor = PaxTheme.Color.text.withAlphaComponent(0.78)
    case .inactive:
      icon.image = NSImage(systemSymbolName: "shield", accessibilityDescription: nil)
      icon.contentTintColor = PaxTheme.Color.textSecondary
      textLabel.textColor = PaxTheme.Color.textSecondary
    case .degraded:
      icon.image = NSImage(
        systemSymbolName: "exclamationmark.shield.fill", accessibilityDescription: nil)
      icon.contentTintColor = PaxTheme.DashboardColor.amber
      textLabel.textColor = PaxTheme.Color.amberLabel
    }
    invalidateIntrinsicContentSize()
    needsLayout = true
  }

  override var intrinsicContentSize: NSSize {
    let ts = textLabel.intrinsicContentSize
    return NSSize(width: 7 + 12 + 4 + ceil(ts.width) + 7, height: 22)
  }

  override func layout() {
    super.layout()
    let ts = textLabel.intrinsicContentSize
    let th = ceil(ts.height)
    icon.frame = NSRect(x: 7, y: round((bounds.height - 12) / 2), width: 12, height: 12)
    textLabel.frame = NSRect(
      x: 23, y: round((bounds.height - th) / 2) + 0.5, width: ceil(ts.width) + 2, height: th)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let t = tracking { removeTrackingArea(t) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    syncHoverPanel()
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    syncHoverPanel()
  }

  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

  override func mouseUp(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    guard bounds.contains(pt) else { return }
    if panel?.isVisible == true && !isClosing { closePanel() } else { showPanel() }
  }

  private func syncHoverPanel() {
    if hovered || panelHovered {
      closeTask?.cancel()
      closeTask = nil
      if (panel?.isVisible != true || isClosing) && openTask == nil {
        openTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(140))
          guard let self, !Task.isCancelled, self.hovered || self.panelHovered else { return }
          self.openTask = nil
          self.showPanel()
        }
      }
    } else {
      openTask?.cancel()
      openTask = nil
      closeTask?.cancel()
      closeTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(200))
        guard let self, !Task.isCancelled, !self.hovered && !self.panelHovered else { return }
        self.closeTask = nil
        self.closePanel()
      }
    }
  }

  private func showPanel() {
    guard let hostWindow = window else { return }
    closePanel(immediate: true)
    isClosing = false
    let currentTone = tone
    let content = PaxShieldPopoverView(
      model: statusModel,
      onAudit: { [weak self] in
        self?.closePanel(immediate: true)
        self?.onPrimaryAction?(currentTone)
      },
      onSettings: { [weak self] in
        self?.closePanel(immediate: true)
        self?.onOpenSettings?()
      },
      onHoverChanged: { [weak self] inside in
        self?.panelHovered = inside
        self?.syncHoverPanel()
      })
    let size = content.intrinsicContentSize
    content.frame = NSRect(origin: .zero, size: size)

    let badgeInWindow = convert(bounds, to: nil)
    let badgeOnScreen = hostWindow.convertToScreen(badgeInWindow)
    let originX = round(badgeOnScreen.maxX - size.width)
    let originY = round(badgeOnScreen.minY - size.height - 6)
    let frame = NSRect(origin: NSPoint(x: originX, y: originY), size: size)

    let pop = PaxShieldFloatingPanel(contentRect: frame)
    pop.appearance = NSAppearance(named: .aqua)
    pop.contentView = content
    hostWindow.addChildWindow(pop, ordered: .above)
    pop.orderFront(nil)
    panel = pop
    updateBackground()

    // 120Hz ProMotion GPU 弹簧入场动画（缩放 + 位移 + 透明度，零 CPU 重绘）
    if let layer = content.layer {
      let cx = size.width / 2
      let cy = size.height / 2
      var start = CATransform3DMakeTranslation(cx, cy - 6, 0)
      start = CATransform3DScale(start, 0.96, 0.96, 1)
      start = CATransform3DTranslate(start, -cx, -cy, 0)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.opacity = 1
      layer.transform = CATransform3DIdentity
      CATransaction.commit()
      PaxMotion.animateLayer(layer, keyPath: "transform", from: start, to: CATransform3DIdentity, preset: .snappy)
      PaxMotion.animateLayer(layer, keyPath: "opacity", from: Float(0), to: Float(1), preset: .snappy)
    }
  }

  private func closePanel(immediate: Bool = false) {
    openTask?.cancel()
    openTask = nil
    guard let pop = panel else { return }
    if immediate || PaxMotion.reducesMotion {
      pop.parent?.removeChildWindow(pop)
      pop.orderOut(nil)
      panel = nil
      panelHovered = false
      isClosing = false
      updateBackground()
      return
    }
    guard !isClosing else { return }
    isClosing = true
    if let layer = pop.contentView?.layer {
      let cx = pop.frame.width / 2
      let cy = pop.frame.height / 2
      var end = CATransform3DMakeTranslation(cx, cy - 4, 0)
      end = CATransform3DScale(end, 0.97, 0.97, 1)
      end = CATransform3DTranslate(end, -cx, -cy, 0)
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak self, weak pop] in
        guard let self, let pop, self.isClosing else { return }
        pop.parent?.removeChildWindow(pop)
        pop.orderOut(nil)
        if self.panel === pop { self.panel = nil }
        self.panelHovered = false
        self.isClosing = false
        self.updateBackground()
      }
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
      fade.toValue = Float(0)
      fade.duration = 0.14
      fade.preferredFrameRateRange = PaxMotion.frameRateRange120
      let scale = CABasicAnimation(keyPath: "transform")
      scale.fromValue = layer.presentation()?.transform ?? layer.transform
      scale.toValue = end
      scale.duration = 0.14
      scale.preferredFrameRateRange = PaxMotion.frameRateRange120
      layer.opacity = 0
      layer.transform = end
      layer.add(fade, forKey: "fadeOut")
      layer.add(scale, forKey: "scaleOut")
      CATransaction.commit()
    } else {
      pop.parent?.removeChildWindow(pop)
      pop.orderOut(nil)
      panel = nil
      panelHovered = false
      isClosing = false
      updateBackground()
    }
  }

  private func updateBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let showBg = hovered || (panel?.isVisible == true && !isClosing)
      layer?.backgroundColor =
        showBg ? NSColor.labelColor.withAlphaComponent(0.06).cgColor : NSColor.clear.cgColor
    }
  }
}
