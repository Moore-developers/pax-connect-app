import AppKit
import PaxCore
import PaxUI
import QuartzCore

extension WorkbenchObjectIcons {
  func resolveAsyncIfNeeded(
    kind: Kind, id: String, name: String, onLoaded: @escaping @MainActor (NSImage) -> Void
  ) {
    if kind == .application, customApplicationIcon == nil,
      appIconEngine.cachedImage(id: id, name: name) == nil,
      !appIconEngine.isKnownMissing(id: id, name: name)
    {
      let key = Key(kind: kind, id: id, name: name)
      appIconEngine.resolveAsync(id: id, name: name) { [weak self] loaded in
        guard let self, let loaded else { return }
        self.insertCache(key: key, image: loaded)
        onLoaded(loaded)
      }
      return
    }
    if kind == .domain, canFetch(kind: kind, id: id, name: name),
      let canonical = canonicalDomain(name)
    {
      enqueueBatchFetch(host: canonical)
    }
  }
}

/// Col 0: 120fps 扁平化图标底座 + 静态符号缓存 + GPU 低功耗活体信标。
@MainActor
final class TelemetryIdentityCell: NSView {
  enum IconStyle: Equatable, Hashable {
    case app
    case cli
    case ssh
    case domain
    case dns
    case system
    case blocked
  }

  private static var symbolCache: [IconStyle: NSImage] = [:]

  static func trimSymbolCache() {
    symbolCache.removeAll(keepingCapacity: false)
  }

  private static func cachedSymbol(for style: IconStyle) -> NSImage? {
    if let hit = symbolCache[style] { return hit }
    let name: String
    switch style {
    case .ssh: name = "lock.fill"
    case .cli: name = "terminal"
    case .dns: name = "line.3.horizontal.decrease.circle"
    case .domain: name = "globe"
    case .system: name = "gearshape"
    case .blocked: name = "shield.slash"
    case .app: name = "terminal"
    }
    if let img = PaxIcon.image(name, size: 14) {
      symbolCache[style] = img
      return img
    }
    return nil
  }

  private let iconShadowLayer = CALayer()
  private let iconClipHost = NSView()
  private let iconBgGradient = CAGradientLayer()
  private let iconImageView = NSImageView()
  private let iconSheen = CAGradientLayer()
  private let iconTopRim = CALayer()
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 13, weight: .medium))
  private let subLabel = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: 11.5, weight: .regular))
  private let beaconHalo = CALayer()
  private let beaconLayer = CAGradientLayer()

  private var assignedImage: NSImage?
  private var iconStyle: IconStyle = .app
  private var colorStyleApplied: IconStyle?
  private var isLive = false
  private var lastShadowSize: CGSize = .zero
  private nonisolated(unsafe) var occlusionObserver: NSObjectProtocol?

  init(
    image: NSImage, iconStyle: IconStyle, title: String, subtitle: String, isLive: Bool
  ) {
    super.init(frame: .zero)
    wantsLayer = true

    iconShadowLayer.cornerRadius = PaxTheme.Telemetry.iconRadius
    iconShadowLayer.cornerCurve = .continuous
    iconShadowLayer.shadowOpacity = 0.06
    iconShadowLayer.shadowRadius = 1.5
    iconShadowLayer.shadowOffset = CGSize(width: 0, height: -0.5)
    layer?.addSublayer(iconShadowLayer)

    iconClipHost.wantsLayer = true
    iconClipHost.layer?.cornerRadius = PaxTheme.Telemetry.iconRadius
    iconClipHost.layer?.cornerCurve = .continuous
    iconClipHost.layer?.masksToBounds = true
    iconClipHost.layer?.borderWidth = 0.5

    iconBgGradient.startPoint = CGPoint(x: 0.5, y: 0)
    iconBgGradient.endPoint = CGPoint(x: 0.5, y: 1)
    iconClipHost.layer?.addSublayer(iconBgGradient)

    iconImageView.imageScaling = .scaleProportionallyUpOrDown
    iconClipHost.addSubview(iconImageView)

    iconSheen.startPoint = CGPoint(x: 0.5, y: 0)
    iconSheen.endPoint = CGPoint(x: 0.5, y: 1)
    iconSheen.colors = [
      NSColor.white.withAlphaComponent(0.36).cgColor,
      NSColor.white.withAlphaComponent(0.0).cgColor,
    ]
    iconClipHost.layer?.addSublayer(iconSheen)

    iconTopRim.backgroundColor = NSColor.white.withAlphaComponent(0.65).cgColor
    iconClipHost.layer?.addSublayer(iconTopRim)
    addSubview(iconClipHost)

    titleLabel.textColor = PaxTheme.Telemetry.textPrimary
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    addSubview(titleLabel)

    subLabel.textColor = PaxTheme.Telemetry.textTertiary
    subLabel.lineBreakMode = .byTruncatingTail
    subLabel.maximumNumberOfLines = 1
    addSubview(subLabel)

    beaconHalo.cornerRadius = PaxTheme.Telemetry.liveBeaconSize / 2
    beaconHalo.opacity = 0
    layer?.addSublayer(beaconHalo)

    beaconLayer.cornerRadius = PaxTheme.Telemetry.liveBeaconSize / 2
    beaconLayer.startPoint = CGPoint(x: 0.3, y: 0.2)
    beaconLayer.endPoint = CGPoint(x: 0.85, y: 0.9)
    layer?.addSublayer(beaconLayer)

    update(image: image, iconStyle: iconStyle, title: title, subtitle: subtitle, isLive: isLive)
  }

  deinit {
    if let occlusionObserver {
      NotificationCenter.default.removeObserver(occlusionObserver)
    }
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func update(
    image: NSImage, iconStyle: IconStyle, title: String, subtitle: String, isLive: Bool
  ) {
    let imageChanged = image !== assignedImage || self.iconStyle != iconStyle
    if imageChanged {
      assignedImage = image
      self.iconStyle = iconStyle
      applyIcon(image: image, style: iconStyle)
    }
    if titleLabel.stringValue != title {
      titleLabel.stringValue = title
      needsLayout = true
    }
    if subLabel.stringValue != subtitle {
      subLabel.stringValue = subtitle
      subLabel.isHidden = subtitle.isEmpty
      needsLayout = true
    }
    if self.isLive != isLive {
      self.isLive = isLive
      beaconLayer.isHidden = !isLive
      beaconHalo.isHidden = !isLive
      syncBeaconPulse()
      needsLayout = true
    } else if beaconLayer.isHidden == isLive {
      beaconLayer.isHidden = !isLive
      beaconHalo.isHidden = !isLive
    }
    if colorStyleApplied != iconStyle {
      refreshAppearanceColors()
    }
  }

  func setResolvedImage(_ image: NSImage) {
    assignedImage = image
    applyIcon(image: image, style: iconStyle)
    needsLayout = true
  }

  private func applyIcon(image: NSImage, style: IconStyle) {
    let useTemplatePedestal = image.isTemplate || style == .dns || style == .blocked
    iconShadowLayer.isHidden = !useTemplatePedestal
    if useTemplatePedestal {
      iconImageView.image = Self.cachedSymbol(for: style) ?? image
      iconImageView.contentTintColor =
        (style == .dns || style == .blocked) ? .white : PaxTheme.Telemetry.cliGlyph
      iconBgGradient.isHidden = false
      iconClipHost.layer?.borderWidth = (style == .dns || style == .blocked) ? 0 : 0.75
    } else {
      iconImageView.image = image
      iconImageView.contentTintColor = nil
      iconBgGradient.isHidden = true
      iconClipHost.layer?.borderWidth = 0
    }
    colorStyleApplied = nil
    refreshAppearanceColors()
    needsLayout = true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let occlusionObserver {
      NotificationCenter.default.removeObserver(occlusionObserver)
      self.occlusionObserver = nil
    }
    if let window {
      occlusionObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification,
        object: window,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.syncBeaconPulse() }
      }
    }
    syncBeaconPulse()
  }

  private func syncBeaconPulse() {
    let key = "pax.beacon.pulse"
    let visible = window?.occlusionState.contains(.visible) == true
    guard isLive, visible, !PaxMotion.reducesMotion, PaxMotion.durationScale > 0 else {
      beaconHalo.removeAnimation(forKey: key)
      beaconHalo.opacity = 0
      return
    }
    guard beaconHalo.animation(forKey: key) == nil else { return }
    let scale = CABasicAnimation(keyPath: "transform.scale")
    scale.fromValue = 1.0
    scale.toValue = 1.85
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = Float(0.32)
    fade.toValue = Float(0.0)
    let group = CAAnimationGroup()
    group.animations = [scale, fade]
    group.duration = 2.6 * PaxMotion.durationScale
    group.repeatCount = .infinity
    group.timingFunction = CAMediaTimingFunction(name: .easeOut)
    group.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
    beaconHalo.add(group, forKey: key)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    colorStyleApplied = nil
    refreshAppearanceColors()
  }

  private func refreshAppearanceColors() {
    colorStyleApplied = iconStyle
    effectiveAppearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      switch iconStyle {
      case .dns:
        iconBgGradient.colors = [
          PaxTheme.Telemetry.railTop.cgColor,
          PaxTheme.Telemetry.railBottom.cgColor,
        ]
      case .blocked:
        iconBgGradient.colors = [
          PaxTheme.Telemetry.blockedBarStart.cgColor,
          PaxTheme.Telemetry.blockedBarEnd.cgColor,
        ]
      default:
        iconBgGradient.colors = [
          PaxTheme.Telemetry.cliTop.cgColor,
          PaxTheme.Telemetry.cliBottom.cgColor,
        ]
      }
      iconClipHost.layer?.borderColor = PaxTheme.Telemetry.cliBorder.cgColor
      iconShadowLayer.shadowColor = PaxTheme.Telemetry.textPrimary.cgColor
      beaconLayer.colors = [
        PaxTheme.Telemetry.beaconHighlight.cgColor,
        PaxTheme.Telemetry.beaconCore.cgColor,
        PaxTheme.Telemetry.beaconDeep.cgColor,
      ]
      beaconHalo.backgroundColor = PaxTheme.Telemetry.beaconCore.cgColor
      CATransaction.commit()
    }
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: 190, height: PaxTheme.Telemetry.rowHeight)
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)

    let sz = PaxTheme.Telemetry.iconSize
    let iconY = floor((bounds.height - sz) / 2)
    let iconRect = NSRect(x: 0, y: iconY, width: sz, height: sz)
    iconShadowLayer.frame = iconRect
    iconClipHost.frame = iconRect
    if lastShadowSize != iconRect.size {
      lastShadowSize = iconRect.size
      iconShadowLayer.shadowPath = CGPath(
        roundedRect: CGRect(origin: .zero, size: iconRect.size),
        cornerWidth: PaxTheme.Telemetry.iconRadius,
        cornerHeight: PaxTheme.Telemetry.iconRadius,
        transform: nil)
    }
    iconBgGradient.frame = iconClipHost.bounds
    iconSheen.frame = CGRect(x: 0, y: 0, width: sz, height: sz * 0.46)
    iconTopRim.frame = CGRect(x: 2, y: 0, width: sz - 4, height: 1)

    let isTemplatePedestal =
      (assignedImage?.isTemplate ?? true) || iconStyle == .dns || iconStyle == .blocked
    if isTemplatePedestal {
      let glyphSz: CGFloat = 15
      iconImageView.frame = NSRect(
        x: floor((sz - glyphSz) / 2), y: floor((sz - glyphSz) / 2), width: glyphSz, height: glyphSz
      )
    } else {
      iconImageView.frame = iconClipHost.bounds
    }

    let textX = sz + 11
    let textW = max(1, bounds.width - textX)
    let titleH: CGFloat = 18
    let subH: CGFloat = 15
    if subLabel.isHidden {
      titleLabel.frame = NSRect(
        x: textX, y: floor((bounds.height - titleH) / 2), width: textW, height: titleH)
    } else {
      let gap: CGFloat = 2
      let top = floor((bounds.height - (titleH + gap + subH)) / 2)
      titleLabel.frame = NSRect(x: textX, y: top, width: textW, height: titleH)
      let subY = top + titleH + gap
      if isLive {
        let bSz = PaxTheme.Telemetry.liveBeaconSize
        let bRect = CGRect(
          x: textX, y: subY + floor((subH - bSz) / 2) + 0.5, width: bSz, height: bSz)
        beaconHalo.frame = bRect
        beaconLayer.frame = bRect
        let subX = textX + bSz + 6
        subLabel.frame = NSRect(x: subX, y: subY, width: max(1, bounds.width - subX), height: subH)
      } else {
        subLabel.frame = NSRect(x: textX, y: subY, width: textW, height: subH)
      }
    }
    CATransaction.commit()
  }

  static func inferredIconStyle(
    dimension: RoutingWorkbenchStore.Dimension, fact: PaxCore.TrafficRow?, name: String
  ) -> IconStyle {
    if fact?.kind == "dns" { return .dns }
    if let fact, fact.blockedCount > 0, (fact.upload &+ fact.download) == 0,
      fact.exits.allSatisfy({ $0.direction == "blocked" || $0.direction.isEmpty })
    {
      return .blocked
    }
    if dimension == .domain || (dimension == .anomaly && fact?.sourceKind == "domain") {
      return .domain
    }
    let lower = name.lowercased()
    if lower == "ssh" || lower.hasPrefix("ssh-") || lower == "sftp" || lower == "scp" {
      return .ssh
    }
    if dimension == .system || (dimension == .anomaly && fact?.sourceKind == "system") {
      if lower.contains("git") || lower.contains("curl") || lower.contains("python")
        || lower.contains("node") || lower.contains("docker")
      {
        return .cli
      }
      return .system
    }
    return .app
  }
}
