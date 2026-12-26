import AppKit
import PaxCore
import PaxUI
import QuartzCore

/// L1 ephemeral ceramic-white floating glass pill anchored beneath the menu bar.
/// Deliberately avoids non-activating `NSGlassEffectView` gray-out on macOS 27 and
/// eliminates Glass-on-Glass borders.
@MainActor
final class MenuBarUpdateBannerView: NSView {
  enum Kind: Equatable { case available, ready }

  private let kind: Kind
  private let backdrop = NSVisualEffectView()
  private let timerTrack = NSView()
  private let timerFill = NSView()
  private var timerFillWidth: NSLayoutConstraint?
  private var hoverArea: NSTrackingArea?
  private let onOpen: () -> Void
  private let onDismiss: () -> Void
  private let onHoverChanged: (Bool) -> Void

  init(
    version: String,
    sizeBytes: Int64,
    headline: String,
    kind: Kind,
    context: PresentationContext,
    onOpen: @escaping () -> Void,
    onDismiss: @escaping () -> Void,
    onHoverChanged: @escaping (Bool) -> Void
  ) {
    self.kind = kind
    self.onOpen = onOpen
    self.onDismiss = onDismiss
    self.onHoverChanged = onHoverChanged
    super.init(frame: .zero)
    appearance = UpdateLightPalette.appearance
    wantsLayer = true
    translatesAutoresizingMaskIntoConstraints = false
    widthAnchor.constraint(equalToConstant: 360).isActive = true

    backdrop.appearance = UpdateLightPalette.appearance
    backdrop.material = .popover
    backdrop.blendingMode = .behindWindow
    backdrop.state = .active
    backdrop.wantsLayer = true
    backdrop.layer?.cornerRadius = 18
    backdrop.layer?.cornerCurve = .continuous
    backdrop.layer?.masksToBounds = true
    backdrop.translatesAutoresizingMaskIntoConstraints = false
    addSubview(backdrop)
    NSLayoutConstraint.activate([
      backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
      backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
      backdrop.topAnchor.constraint(equalTo: topAnchor),
      backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    let tintWash = NSView()
    tintWash.wantsLayer = true
    tintWash.layer?.backgroundColor = UpdateLightPalette.bannerSurface.cgColor
    tintWash.layer?.cornerRadius = 18
    tintWash.layer?.cornerCurve = .continuous
    tintWash.layer?.borderWidth = 0.5
    tintWash.layer?.borderColor = UpdateLightPalette.bannerBorder.cgColor
    tintWash.translatesAutoresizingMaskIntoConstraints = false
    backdrop.addSubview(tintWash)
    NSLayoutConstraint.activate([
      tintWash.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
      tintWash.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
      tintWash.topAnchor.constraint(equalTo: backdrop.topAnchor),
      tintWash.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
    ])

    let icon = NSImageView(image: NSApp.applicationIconImage)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 32).isActive = true

    let titleText =
      kind == .ready
      ? context.text("about.update.prompt_ready_title", ["version": version])
      : context.text("about.update.prompt_title", ["version": version])
    let titleLabel = PaxText.label(
      titleText, font: .systemFont(ofSize: 13, weight: .semibold))
    titleLabel.textColor = UpdateLightPalette.inkPrimary
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    let sizeText = sizeBytes > 0 ? String(format: "%.1f MB", Double(sizeBytes) / 1_048_576.0) : ""
    let sizeLabel = PaxText.label(
      sizeText, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular))
    sizeLabel.textColor = UpdateLightPalette.inkTertiary
    sizeLabel.isHidden = sizeText.isEmpty || kind == .ready
    sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
    sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let titleRow = NSStackView(views: [titleLabel, sizeLabel])
    titleRow.orientation = .horizontal
    titleRow.alignment = .firstBaseline
    titleRow.spacing = 6

    let subText =
      kind == .ready
      ? context.text("about.update.prompt_ready_subtitle")
      : headline
    let subtitleLabel = PaxText.label(
      subText, font: .systemFont(ofSize: 11.5, weight: .regular))
    subtitleLabel.textColor = UpdateLightPalette.inkSecondary
    subtitleLabel.lineBreakMode = .byTruncatingTail
    subtitleLabel.maximumNumberOfLines = 1
    subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let textCol = NSStackView(views: [titleRow, subtitleLabel])
    textCol.orientation = .vertical
    textCol.alignment = .leading
    textCol.spacing = 2
    titleRow.widthAnchor.constraint(equalTo: textCol.widthAnchor).isActive = true
    subtitleLabel.widthAnchor.constraint(equalTo: textCol.widthAnchor).isActive = true

    let clickTarget = UpdateClickRegion(onClick: onOpen)
    let leftGroup = NSStackView(views: [icon, textCol])
    leftGroup.orientation = .horizontal
    leftGroup.alignment = .centerY
    leftGroup.spacing = 10
    leftGroup.translatesAutoresizingMaskIntoConstraints = false
    clickTarget.addSubview(leftGroup)
    NSLayoutConstraint.activate([
      leftGroup.leadingAnchor.constraint(equalTo: clickTarget.leadingAnchor),
      leftGroup.trailingAnchor.constraint(equalTo: clickTarget.trailingAnchor),
      leftGroup.topAnchor.constraint(equalTo: clickTarget.topAnchor),
      leftGroup.bottomAnchor.constraint(equalTo: clickTarget.bottomAnchor),
    ])

    let actionTitle =
      kind == .ready
      ? context.text("about.update.install_action")
      : context.text("about.update.prompt_view")
    let actionBtn = UpdateOverlayButton(
      kind == .ready ? .primaryGreen : .primaryBlue,
      title: actionTitle, capsule: true, height: 26, horizontalPadding: 12, fontSize: 12)
    actionBtn.setContentHuggingPriority(.required, for: .horizontal)
    actionBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
    UpdateActionRelay.attach(to: actionBtn, key: "paxBannerOpen", block: onOpen)

    let closeBtn = NSButton(
      image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil) ?? NSImage(),
      target: nil, action: nil)
    closeBtn.isBordered = false
    closeBtn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
    closeBtn.contentTintColor = UpdateLightPalette.inkTertiary
    closeBtn.translatesAutoresizingMaskIntoConstraints = false
    closeBtn.widthAnchor.constraint(equalToConstant: 20).isActive = true
    closeBtn.heightAnchor.constraint(equalToConstant: 20).isActive = true
    UpdateActionRelay.attach(to: closeBtn, key: "paxBannerClose", block: onDismiss)

    let bodyRow = NSStackView(views: [clickTarget, actionBtn, closeBtn])
    bodyRow.orientation = .horizontal
    bodyRow.alignment = .centerY
    bodyRow.spacing = 8
    bodyRow.setCustomSpacing(4, after: actionBtn)
    bodyRow.translatesAutoresizingMaskIntoConstraints = false
    backdrop.addSubview(bodyRow)

    timerTrack.wantsLayer = true
    timerTrack.layer?.backgroundColor = UpdateLightPalette.hairline.cgColor
    timerTrack.layer?.cornerRadius = 1
    timerTrack.translatesAutoresizingMaskIntoConstraints = false

    timerFill.wantsLayer = true
    let fillColor = kind == .ready ? UpdateLightPalette.installGreen : UpdateLightPalette.accentBlue
    timerFill.layer?.backgroundColor = fillColor.withAlphaComponent(0.75).cgColor
    timerFill.layer?.cornerRadius = 1
    timerFill.translatesAutoresizingMaskIntoConstraints = false
    timerTrack.addSubview(timerFill)
    backdrop.addSubview(timerTrack)

    let fillWidth = timerFill.widthAnchor.constraint(
      equalTo: timerTrack.widthAnchor, multiplier: 1)
    timerFillWidth = fillWidth
    NSLayoutConstraint.activate([
      bodyRow.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 12),
      bodyRow.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -10),
      bodyRow.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 11),
      bodyRow.bottomAnchor.constraint(equalTo: timerTrack.topAnchor, constant: -9),

      timerTrack.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 16),
      timerTrack.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -16),
      timerTrack.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -3),
      timerTrack.heightAnchor.constraint(equalToConstant: 2),

      timerFill.leadingAnchor.constraint(equalTo: timerTrack.leadingAnchor),
      timerFill.topAnchor.constraint(equalTo: timerTrack.topAnchor),
      timerFill.bottomAnchor.constraint(equalTo: timerTrack.bottomAnchor),
      fillWidth,
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  func updateCountdownFraction(_ fraction: CGFloat) {
    let clamped = max(0, min(1, fraction))
    timerFillWidth?.isActive = false
    let next = timerFill.widthAnchor.constraint(
      equalTo: timerTrack.widthAnchor, multiplier: max(0.0001, clamped))
    next.isActive = true
    timerFillWidth = next
    timerFill.isHidden = clamped <= 0.001
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    hoverArea = area
  }

  override func mouseEntered(with event: NSEvent) { onHoverChanged(true) }
  override func mouseExited(with event: NSEvent) { onHoverChanged(false) }
}

@MainActor
private final class UpdateClickRegion: NSView {
  private let onClick: () -> Void
  init(onClick: @escaping () -> Void) {
    self.onClick = onClick
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { fatalError("代码构建") }
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
  }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

@MainActor
private final class UpdateActionRelay: NSObject {
  private let block: () -> Void
  init(_ block: @escaping () -> Void) { self.block = block }
  @objc func invoke() { block() }

  static func attach(to button: NSButton, key: String, block: @escaping () -> Void) {
    let relay = UpdateActionRelay(block)
    button.target = relay
    button.action = #selector(UpdateActionRelay.invoke)
    objc_setAssociatedObject(button, key, relay, .OBJC_ASSOCIATION_RETAIN)
  }
}
