import AppKit
import PaxCore
import PaxUI

/// 3-hop visual topology canvas + docked preflight diagnostic strip matching the HTML prototype 1:1.
@MainActor
final class RouteChainTopologyView: NSView {
  struct Snapshot {
    let localSubtitle: String
    let localStatus: String

    let frontTitle: String
    let frontBadge: String
    let frontBadgeSolid: Bool
    let frontProto: String
    let frontStatus: String
    let frontChanged: Bool
    let frontMissing: Bool
    let frontProbing: Bool

    let finalTitle: String
    let finalBadge: String
    let finalBadgeSolid: Bool
    let finalMeta: String
    let finalStatus: String
    let finalStatusColor: NSColor
    let finalChanged: Bool
    let finalProbing: Bool

    let preflight: RouteChainPreflight
    let exitIPSuffix: String
    let probeButtonTitle: String
    let probeButtonEnabled: Bool
  }

  var onProbe: (() -> Void)?

  private let localCard = TopologyHopCard(tone: .neutral)
  private let frontCard = TopologyHopCard(tone: .blue)
  private let finalCard = TopologyHopCard(tone: .purple)

  private let preflightStrip = PreflightStripView()
  private let dividerLine = NSView()
  private let preflightIcon = NSImageView()
  private let preflightLabel = NSTextField(wrappingLabelWithString: "")
  private let probeButton = ProbePillButton()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true

    let arrow1 = makeArrow()
    let arrow2 = makeArrow()

    let upperWrap = NSView()
    upperWrap.translatesAutoresizingMaskIntoConstraints = false
    for sub in [localCard, arrow1, frontCard, arrow2, finalCard] {
      sub.translatesAutoresizingMaskIntoConstraints = false
      upperWrap.addSubview(sub)
    }
    NSLayoutConstraint.activate([
      localCard.leadingAnchor.constraint(equalTo: upperWrap.leadingAnchor, constant: 14),
      localCard.topAnchor.constraint(equalTo: upperWrap.topAnchor, constant: 14),
      localCard.bottomAnchor.constraint(equalTo: upperWrap.bottomAnchor, constant: -14),

      arrow1.leadingAnchor.constraint(equalTo: localCard.trailingAnchor, constant: 8),
      arrow1.centerYAnchor.constraint(equalTo: localCard.centerYAnchor),

      frontCard.leadingAnchor.constraint(equalTo: arrow1.trailingAnchor, constant: 8),
      frontCard.topAnchor.constraint(equalTo: localCard.topAnchor),
      frontCard.bottomAnchor.constraint(equalTo: localCard.bottomAnchor),
      frontCard.widthAnchor.constraint(equalTo: localCard.widthAnchor),

      arrow2.leadingAnchor.constraint(equalTo: frontCard.trailingAnchor, constant: 8),
      arrow2.centerYAnchor.constraint(equalTo: localCard.centerYAnchor),

      finalCard.leadingAnchor.constraint(equalTo: arrow2.trailingAnchor, constant: 8),
      finalCard.trailingAnchor.constraint(equalTo: upperWrap.trailingAnchor, constant: -14),
      finalCard.topAnchor.constraint(equalTo: localCard.topAnchor),
      finalCard.bottomAnchor.constraint(equalTo: localCard.bottomAnchor),
      finalCard.widthAnchor.constraint(equalTo: localCard.widthAnchor),
    ])

    dividerLine.wantsLayer = true
    dividerLine.translatesAutoresizingMaskIntoConstraints = false
    dividerLine.heightAnchor.constraint(equalToConstant: 1).isActive = true

    preflightIcon.translatesAutoresizingMaskIntoConstraints = false
    preflightIcon.setContentHuggingPriority(.required, for: .horizontal)
    NSLayoutConstraint.activate([
      preflightIcon.widthAnchor.constraint(equalToConstant: 14),
      preflightIcon.heightAnchor.constraint(equalToConstant: 14),
    ])

    preflightLabel.font = PaxTheme.Typography.label(size: 12, weight: .medium)
    preflightLabel.maximumNumberOfLines = 2
    preflightLabel.lineBreakMode = .byWordWrapping
    preflightLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    probeButton.onTap = { [weak self] in self?.onProbe?() }
    probeButton.setContentHuggingPriority(.required, for: .horizontal)
    probeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

    let msgRow = NSStackView(views: [preflightIcon, preflightLabel])
    msgRow.orientation = .horizontal
    msgRow.alignment = .centerY
    msgRow.spacing = 6
    msgRow.translatesAutoresizingMaskIntoConstraints = false
    probeButton.translatesAutoresizingMaskIntoConstraints = false

    preflightStrip.translatesAutoresizingMaskIntoConstraints = false
    preflightStrip.addSubview(msgRow)
    preflightStrip.addSubview(probeButton)
    NSLayoutConstraint.activate([
      msgRow.leadingAnchor.constraint(equalTo: preflightStrip.leadingAnchor, constant: 14),
      msgRow.topAnchor.constraint(equalTo: preflightStrip.topAnchor, constant: 10),
      msgRow.bottomAnchor.constraint(equalTo: preflightStrip.bottomAnchor, constant: -10),
      msgRow.trailingAnchor.constraint(lessThanOrEqualTo: probeButton.leadingAnchor, constant: -10),
      probeButton.trailingAnchor.constraint(equalTo: preflightStrip.trailingAnchor, constant: -14),
      probeButton.centerYAnchor.constraint(equalTo: preflightStrip.centerYAnchor),
    ])

    let vStack = NSStackView(views: [upperWrap, dividerLine, preflightStrip])
    vStack.orientation = .vertical
    vStack.alignment = .leading
    vStack.spacing = 0
    vStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(vStack)

    NSLayoutConstraint.activate([
      vStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      vStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      vStack.topAnchor.constraint(equalTo: topAnchor),
      vStack.bottomAnchor.constraint(equalTo: bottomAnchor),
      upperWrap.widthAnchor.constraint(equalTo: vStack.widthAnchor),
      dividerLine.widthAnchor.constraint(equalTo: vStack.widthAnchor),
      preflightStrip.widthAnchor.constraint(equalTo: vStack.widthAnchor),
    ])

    applyOuterLayer()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(_ s: Snapshot) {
    localCard.apply(
      title: s.localSubtitle.isEmpty ? "本机入口" : s.localSubtitle,
      badge: nil, showGreenDot: true,
      line2: "TUN + pf",
      line3: s.localStatus, line3Color: RouteChainPalette.textTertiary,
      emphasized: false, missing: false, probing: false)

    frontCard.apply(
      title: s.frontTitle,
      badge: (
        s.frontBadge,
        s.frontMissing
          ? RouteChainPalette.amber
          : s.frontBadgeSolid
            ? NSColor.white
            : (s.frontBadge == "CF" ? RouteChainPalette.blue : RouteChainPalette.chipText),
        s.frontMissing
          ? NSColor.white.withAlphaComponent(0.75)
          : s.frontBadgeSolid
            ? RouteChainPalette.blue
            : (s.frontBadge == "CF" ? RouteChainPalette.blueSoft : RouteChainPalette.chipBg)
      ),
      showGreenDot: false,
      line2: s.frontProto,
      line3: s.frontStatus,
      line3Color: s.frontMissing ? RouteChainPalette.amber : RouteChainPalette.blue,
      emphasized: s.frontChanged, missing: s.frontMissing, probing: s.frontProbing)

    finalCard.apply(
      title: s.finalTitle,
      badge: (
        s.finalBadge,
        s.finalBadgeSolid ? NSColor.white : RouteChainPalette.purple,
        s.finalBadgeSolid ? RouteChainPalette.purple : RouteChainPalette.purpleSoft
      ),
      showGreenDot: false,
      line2: s.finalMeta,
      line3: s.finalStatus,
      line3Color: s.finalStatusColor,
      emphasized: s.finalChanged, missing: false, probing: s.finalProbing)

    let fg: NSColor
    let bg: NSColor
    let symbol: String
    switch s.preflight.level {
    case .ok:
      fg = RouteChainPalette.green
      bg = RouteChainPalette.greenSoft
      symbol = "checkmark"
    case .warn:
      fg = RouteChainPalette.amber
      bg = RouteChainPalette.amberSoft
      symbol = "exclamationmark.triangle"
    case .error:
      fg = RouteChainPalette.red
      bg = RouteChainPalette.redSoft
      symbol = "xmark.circle"
    }
    preflightStrip.fillColor = bg
    preflightIcon.image = PaxRouteIcon.image(symbol, size: 12)
    preflightIcon.contentTintColor = fg
    preflightLabel.stringValue = s.preflight.text + s.exitIPSuffix
    preflightLabel.textColor = fg

    probeButton.title = s.probeButtonTitle
    probeButton.isEnabled = s.probeButtonEnabled
    probeButton.alphaValue = s.probeButtonEnabled ? 1.0 : 0.44
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyOuterLayer()
  }

  private func applyOuterLayer() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = RouteChainPalette.canvasBg.cgColor
      layer?.cornerRadius = 15
      layer?.borderWidth = 1
      layer?.borderColor = RouteChainPalette.canvasBorder.cgColor
      layer?.masksToBounds = true
      dividerLine.layer?.backgroundColor = RouteChainPalette.divider.cgColor
    }
  }

  private func makeArrow() -> NSImageView {
    let view = NSImageView(image: PaxRouteIcon.image("arrow.right", size: 12) ?? NSImage())
    view.contentTintColor = RouteChainPalette.textTertiary
    view.setContentHuggingPriority(.required, for: .horizontal)
    view.setContentCompressionResistancePriority(.required, for: .horizontal)
    return view
  }
}

@MainActor
private final class PreflightStripView: NSView {
  var fillColor: NSColor = RouteChainPalette.greenSoft { didSet { needsDisplay = true } }
  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      fillColor.setFill()
      bounds.fill()
    }
  }
}

@MainActor
private final class TopologyHopCard: NSView {
  enum Tone { case neutral, blue, purple }
  private let tone: Tone
  private var emphasized = false
  private var missing = false
  private var probing = false

  private let titleLabel = NSTextField(labelWithString: "")
  private let badgePill = RouteChainPill(hPad: 5, vPad: 1, cornerRadius: 4)
  private let greenDot = NSView()
  private let line2Label = NSTextField(labelWithString: "")
  private let line3Label = NSTextField(labelWithString: "")

  init(tone: Tone) {
    self.tone = tone
    super.init(frame: .zero)
    wantsLayer = true

    titleLabel.font = PaxTheme.Typography.label(size: 12, weight: .semibold)
    titleLabel.textColor = RouteChainPalette.textPrimary
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    greenDot.wantsLayer = true
    greenDot.translatesAutoresizingMaskIntoConstraints = false
    greenDot.layer?.cornerRadius = 4
    greenDot.layer?.backgroundColor = PaxTheme.DashboardColor.green.cgColor
    NSLayoutConstraint.activate([
      greenDot.widthAnchor.constraint(equalToConstant: 8),
      greenDot.heightAnchor.constraint(equalToConstant: 8),
    ])

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let topRow = NSStackView(views: [titleLabel, spacer, badgePill, greenDot])
    topRow.orientation = .horizontal
    topRow.alignment = .centerY
    topRow.spacing = 4

    line2Label.font = PaxTheme.Typography.label(size: 11.5, weight: .regular)
    line2Label.textColor = RouteChainPalette.textSecondary
    line2Label.lineBreakMode = .byTruncatingTail

    line3Label.font = PaxTheme.Typography.time
    line3Label.textColor = RouteChainPalette.textTertiary
    line3Label.lineBreakMode = .byTruncatingTail

    let col = NSStackView(views: [topRow, line2Label, line3Label])
    col.orientation = .vertical
    col.alignment = .leading
    col.spacing = 4
    col.translatesAutoresizingMaskIntoConstraints = false
    addSubview(col)
    NSLayoutConstraint.activate([
      col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
      col.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
      col.topAnchor.constraint(equalTo: topAnchor, constant: 10),
      col.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
      topRow.widthAnchor.constraint(equalTo: col.widthAnchor),
      line2Label.widthAnchor.constraint(equalTo: col.widthAnchor),
      line3Label.widthAnchor.constraint(equalTo: col.widthAnchor),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    title: String,
    badge: (String, NSColor, NSColor)?,
    showGreenDot: Bool,
    line2: String,
    line3: String,
    line3Color: NSColor,
    emphasized: Bool,
    missing: Bool,
    probing: Bool
  ) {
    titleLabel.stringValue = title
    if let badge, !badge.0.isEmpty {
      badgePill.isHidden = false
      badgePill.update(badge.0, textColor: badge.1, fillColor: badge.2)
    } else {
      badgePill.isHidden = true
    }
    greenDot.isHidden = !showGreenDot
    line2Label.stringValue = line2
    line3Label.stringValue = line3
    line3Label.textColor = line3Color
    self.emphasized = emphasized
    self.missing = missing
    self.probing = probing
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let inset: CGFloat = emphasized || probing ? 1.0 : 0.75
      let path = NSBezierPath(
        roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 12, yRadius: 12)
      let bg: NSColor
      let border: NSColor
      let width: CGFloat = emphasized || probing ? 1.5 : 1.0

      if missing {
        bg = RouteChainPalette.amberSoft
        border = RouteChainPalette.amberBorder
      } else {
        switch tone {
        case .neutral:
          bg = RouteChainPalette.neutralNodeBg
          border = RouteChainPalette.neutralNodeBorder
        case .blue:
          bg = RouteChainPalette.blueCardBg
          border = emphasized || probing ? RouteChainPalette.blue : RouteChainPalette.blueCardBorder
        case .purple:
          bg = RouteChainPalette.purpleCardBg
          border =
            emphasized || probing ? RouteChainPalette.purple : RouteChainPalette.purpleCardBorder
        }
      }
      bg.setFill()
      path.fill()
      border.setStroke()
      path.lineWidth = width
      if missing {
        let pattern: [CGFloat] = [4, 3]
        path.setLineDash(pattern, count: 2, phase: 0)
      }
      path.stroke()
    }
  }
}

@MainActor
private final class ProbePillButton: NSControl {
  var onTap: (() -> Void)?
  var title: String = "预检连通性" {
    didSet {
      label.stringValue = title
      setAccessibilityLabel(title)
      invalidateIntrinsicContentSize()
    }
  }
  override var isEnabled: Bool { didSet { needsDisplay = true } }

  private var hovered = false
  private let iconView = NSImageView()
  private let label = NSTextField(labelWithString: "预检连通性")

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    setAccessibilityRole(.button)
    heightAnchor.constraint(equalToConstant: 26).isActive = true

    iconView.image = PaxRouteIcon.image("waveform.path.ecg", size: 12)
    iconView.contentTintColor = RouteChainPalette.textPrimary
    iconView.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      iconView.widthAnchor.constraint(equalToConstant: 13),
      iconView.heightAnchor.constraint(equalToConstant: 13),
    ])

    label.font = PaxTheme.Typography.label(size: 11.5, weight: .medium)
    label.textColor = RouteChainPalette.textPrimary
    label.lineBreakMode = .byTruncatingTail
    label.setContentHuggingPriority(.required, for: .horizontal)

    let stack = NSStackView(views: [iconView, label])
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 5
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) != nil ? self : nil
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsDisplay = true
  }
  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    onTap?()
  }

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
      (hovered && isEnabled
        ? RouteChainPalette.neutralNodeBg
        : RouteChainPalette.neutralNodeBg.withAlphaComponent(0.88)).setFill()
      path.fill()
      RouteChainPalette.fieldBorder.setStroke()
      path.lineWidth = 1
      path.stroke()
    }
  }
}
