import AppKit
import QuartzCore

/// 左上角原点容器。
@MainActor
private final class FlippedCardView: NSView {
  override var isFlipped: Bool { true }
}

/// 120Hz GPU 浮层面板。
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
final class PaxShieldPopoverView: NSView {
  private static let cardWidth: CGFloat = 306
  private static let padX: CGFloat = 16

  private let model: PaxShieldStatusModel
  private let onAudit: () -> Void
  private let onSettings: () -> Void
  private let onHoverChanged: (Bool) -> Void

  private let cardLayerView = FlippedCardView()
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 13.5, weight: .semibold))
  private let subtitleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5, weight: .regular), secondary: true,
    wrapping: true)
  private let headerSep = NSBox()
  private let sectionLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 10.5, weight: .medium), secondary: true)
  private var rowViews: [(label: NSTextField, value: NSTextField, sep: NSBox?)] = []
  private let diagCard = FlippedCardView()
  private let diagHeaderLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 10.5, weight: .medium), secondary: true)
  private let diagTimeLabel = PaxText.label(
    "", font: PaxTheme.Dashboard.readoutFont(size: 10.5), secondary: true)
  private let diagBodyLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5, weight: .medium), wrapping: true)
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
    subtitleLabel.maximumNumberOfLines = 2
    subtitleLabel.isHidden = model.subtitle.isEmpty
    cardLayerView.addSubview(subtitleLabel)

    headerSep.boxType = .separator
    cardLayerView.addSubview(headerSep)

    sectionLabel.stringValue = model.sectionTitle
    sectionLabel.isHidden = model.sectionTitle.isEmpty || model.rows.isEmpty
    cardLayerView.addSubview(sectionLabel)

    for (idx, row) in model.rows.enumerated() {
      let sep: NSBox? = idx == 0 ? nil : {
        let box = NSBox()
        box.boxType = .separator
        box.alphaValue = 0.55
        cardLayerView.addSubview(box)
        return box
      }()
      let lbl = PaxText.label(
        row.label, font: PaxTheme.Typography.label(size: 12, weight: .regular), secondary: true)
      let val = PaxText.label(
        row.value, font: PaxTheme.Typography.label(size: 12, weight: .medium))
      val.alignment = .right
      val.textColor = Self.toneTextColor(row.tone)
      cardLayerView.addSubview(lbl)
      cardLayerView.addSubview(val)
      rowViews.append((lbl, val, sep))
    }

    if let diag = model.diagnostic {
      diagCard.wantsLayer = true
      diagCard.layer?.cornerRadius = 8
      diagCard.layer?.borderWidth = 1
      diagHeaderLabel.stringValue = diag.header
      diagTimeLabel.stringValue = diag.timestamp
      diagTimeLabel.alignment = .right
      diagBodyLabel.stringValue = diag.body
      diagBodyLabel.maximumNumberOfLines = 2
      diagBodyLabel.textColor = Self.diagnosticTextColor(diag.tone)
      diagCard.addSubview(diagHeaderLabel)
      diagCard.addSubview(diagTimeLabel)
      diagCard.addSubview(diagBodyLabel)
      cardLayerView.addSubview(diagCard)
    } else {
      diagCard.isHidden = true
    }

    footerSep.boxType = .separator
    cardLayerView.addSubview(footerSep)

    auditButton.title = model.auditTitle
    auditButton.target = self
    auditButton.action = #selector(handleAudit)
    auditButton.isHidden = model.auditTitle.isEmpty
    settingsButton.title = model.settingsTitle
    settingsButton.target = self
    settingsButton.action = #selector(handleSettings)
    settingsButton.isHidden = model.settingsTitle.isEmpty
    cardLayerView.addSubview(auditButton)
    cardLayerView.addSubview(settingsButton)
    updateSurfaceColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  private static func toneTextColor(_ tone: PaxShieldStatusModel.Tone) -> NSColor {
    switch tone {
    case .protected: PaxTheme.DashboardColor.greenLabel
    case .inactive: PaxTheme.Color.textSecondary
    case .degraded: PaxTheme.Color.amberLabel
    case .critical: PaxTheme.DashboardColor.redLabel
    }
  }

  private static func diagnosticTextColor(_ tone: PaxShieldStatusModel.Tone) -> NSColor {
    switch tone {
    case .protected: PaxTheme.Color.text
    case .inactive: PaxTheme.Color.textSecondary
    case .degraded: PaxTheme.Color.amberLabel
    case .critical: PaxTheme.DashboardColor.redLabel
    }
  }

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
      diagCard.layer?.backgroundColor = PaxTheme.Routes.canvas.cgColor
      diagCard.layer?.borderColor = PaxTheme.Color.cardBorder.withAlphaComponent(0.75).cgColor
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

  private func measuredHeight(for label: NSTextField, width: CGFloat) -> CGFloat {
    let size = label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude))
    return max(15, ceil(size.height))
  }

  private func computeLayout(width: CGFloat, applyFrames: Bool) -> CGFloat {
    let padX = Self.padX
    let innerW = max(1, width - padX * 2)
    var y: CGFloat = 14

    if applyFrames {
      titleLabel.frame = NSRect(x: padX, y: y, width: innerW, height: 19)
    }
    y += 20

    if !subtitleLabel.isHidden {
      let subH = measuredHeight(for: subtitleLabel, width: innerW)
      if applyFrames {
        subtitleLabel.frame = NSRect(x: padX, y: y + 1, width: innerW, height: subH)
      }
      y += subH + 4
    }

    y += 8
    if applyFrames {
      headerSep.frame = NSRect(x: padX, y: y, width: innerW, height: 1)
    }
    y += 10

    if !sectionLabel.isHidden {
      if applyFrames {
        sectionLabel.frame = NSRect(x: padX, y: y, width: innerW, height: 14)
      }
      y += 18
    }

    for (idx, item) in rowViews.enumerated() {
      if let sep = item.sep {
        if applyFrames { sep.frame = NSRect(x: padX, y: y, width: innerW, height: 1) }
        y += 1
      }
      let rowH: CGFloat = 29
      let rowY = y + round((rowH - 17) / 2)
      if applyFrames {
        let ls = item.label.intrinsicContentSize
        let lw = min(ceil(ls.width) + 4, innerW * 0.44)
        let vw = max(1, innerW - lw - 8)
        item.label.frame = NSRect(x: padX, y: rowY, width: lw, height: 17)
        item.value.frame = NSRect(x: width - padX - vw, y: rowY, width: vw, height: 17)
      }
      y += rowH
      if idx == rowViews.count - 1 { y += 2 }
    }

    if !diagCard.isHidden {
      y += 6
      let insetPadX: CGFloat = 11
      let insetW = max(1, innerW - insetPadX * 2)
      let bodyH = measuredHeight(for: diagBodyLabel, width: insetW)
      let cardH = 9 + 14 + 4 + bodyH + 9
      if applyFrames {
        diagCard.frame = NSRect(x: padX, y: y, width: innerW, height: cardH)
        let tw = min(ceil(diagTimeLabel.intrinsicContentSize.width) + 4, insetW * 0.42)
        diagHeaderLabel.frame = NSRect(x: insetPadX, y: 9, width: insetW - tw - 6, height: 14)
        diagTimeLabel.frame = NSRect(
          x: innerW - insetPadX - tw, y: 9, width: tw, height: 14)
        diagBodyLabel.frame = NSRect(x: insetPadX, y: 27, width: insetW, height: bodyH)
      }
      y += cardH + 10
    } else {
      y += 6
    }

    if applyFrames {
      footerSep.frame = NSRect(x: padX, y: y, width: innerW, height: 1)
    }
    y += 9

    let asize = auditButton.intrinsicContentSize
    let ssize = settingsButton.intrinsicContentSize
    let btnH = max(asize.height, ssize.height)
    if applyFrames {
      auditButton.frame = NSRect(x: padX - 4, y: y, width: asize.width, height: asize.height)
      settingsButton.frame = NSRect(
        x: width - padX - ssize.width + 4, y: y, width: ssize.width, height: ssize.height)
    }
    y += btnH + 10
    return y
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: Self.cardWidth, height: computeLayout(width: Self.cardWidth, applyFrames: false))
  }

  override func layout() {
    super.layout()
    cardLayerView.frame = bounds
    _ = computeLayout(width: bounds.width, applyFrames: true)
  }
}

/// 轻克制四态防护微标：内部图标与文字严格垂直居中，内置 120fps GPU Hover 浮层。
@MainActor
final class PaxShieldMicroBadge: NSView {
  var onPrimaryAction: ((PaxShieldStatusModel.PrimaryAction) -> Void)?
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
  private nonisolated(unsafe) var dismissObserver: NSObjectProtocol?

  override var isFlipped: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = 6
    icon.imageScaling = .scaleProportionallyDown
    addSubview(icon)
    addSubview(textLabel)
    dismissObserver = PaxTransientOverlayGuard.observeDismissal(for: self) { [weak self] in
      self?.hovered = false
      self?.closePanel(immediate: true)
    }
  }

  isolated deinit {
    if let dismissObserver { NotificationCenter.default.removeObserver(dismissObserver) }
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
    case .critical:
      icon.image = NSImage(
        systemSymbolName: "xmark.shield.fill", accessibilityDescription: nil)
      icon.contentTintColor = PaxTheme.DashboardColor.red
      textLabel.textColor = PaxTheme.DashboardColor.redLabel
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
    guard PaxTransientOverlayGuard.isAllowedToPresent(from: self, requirePointerHit: true) else {
      return
    }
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
    guard let hostWindow = window,
      PaxTransientOverlayGuard.isAllowedToPresent(from: self, requirePointerHit: true)
    else { return }
    closePanel(immediate: true)
    isClosing = false
    let action = statusModel.primaryAction
    let content = PaxShieldPopoverView(
      model: statusModel,
      onAudit: { [weak self] in
        self?.closePanel(immediate: true)
        self?.onPrimaryAction?(action)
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
