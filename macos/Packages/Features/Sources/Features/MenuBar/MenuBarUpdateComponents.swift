import AppKit
import PaxCore
import PaxUI

/// Crisp light-mode editorial palette (cool Slate ink hierarchy + Royal Blue accent) shared
/// across L1 glass pill and L2 popover for razor-sharp legibility over any macOS wallpaper.
@MainActor
enum UpdateLightPalette {
  static let appearance = NSAppearance(named: .aqua)
  /// Pure achromatic white glass tint (NSGlassEffectView amplifies RGB chroma).
  static let popoverGlassTint = NSColor(white: 1.0, alpha: 0.88)
  /// L1 primary ink (Slate-900): titles & headings.
  static let inkPrimary = NSColor(srgbRed: 0.067, green: 0.094, blue: 0.153, alpha: 1.0)
  /// L2 secondary ink (Slate-600): subtitles, highlight body, download telemetry.
  static let inkSecondary = NSColor(srgbRed: 0.294, green: 0.333, blue: 0.388, alpha: 1.0)
  /// L3 tertiary ink (Slate-400): expand/collapse hints, size tag, close glyph.
  static let inkTertiary = NSColor(srgbRed: 0.580, green: 0.639, blue: 0.722, alpha: 1.0)
  /// Muted bullet dot matching L3 tertiary anchor.
  static let dotMuted = NSColor(srgbRed: 0.580, green: 0.639, blue: 0.722, alpha: 1.0)
  /// Royal blue link, primary dot, percentage accent, and primary CTA.
  static let accentBlue = NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 1.0)
  static let accentBlueHover = NSColor(srgbRed: 0.114, green: 0.306, blue: 0.847, alpha: 1.0)
  /// Fresh emerald install CTA for verified ready state.
  static let installGreen = NSColor(srgbRed: 0.086, green: 0.639, blue: 0.290, alpha: 1.0)
  static let installGreenHover = NSColor(srgbRed: 0.082, green: 0.502, blue: 0.239, alpha: 1.0)
  /// Subtle 0.5pt cool slate hairline divider.
  static let hairline = NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.085)
  static let rowHover = NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.042)
  static let bannerSurface = NSColor(white: 0.995, alpha: 0.94)
  static let bannerBorder = NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.10)
}

/// Ultra-clean 0.5pt hairline divider (replaces heavy system `NSBox(.separator)`).
@MainActor
final class UpdateHairlineView: NSView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    translatesAutoresizingMaskIntoConstraints = false
    heightAnchor.constraint(equalToConstant: 0.5).isActive = true
    wantsLayer = true
    layer?.backgroundColor = UpdateLightPalette.hairline.cgColor
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }
}

/// Zero Glass-on-Glass light-mode button engineered for frosted light popovers and
/// non-activating floating pills (stays high-contrast even when the host panel is not key).
@MainActor
final class UpdateOverlayButton: NSButton {
  enum Tone { case primaryBlue, primaryGreen, secondary }

  var tone: Tone {
    didSet { if tone != oldValue { needsDisplay = true } }
  }
  private let capsule: Bool
  private let controlHeight: CGFloat
  private let hPad: CGFloat
  private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
  private var tracking: NSTrackingArea?

  override var title: String {
    didSet {
      setAccessibilityLabel(title)
      invalidateIntrinsicContentSize()
      needsDisplay = true
    }
  }

  override var isEnabled: Bool {
    didSet { needsDisplay = true }
  }

  override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      PaxMotion.animatePress(self, pressed: isHighlighted)
      needsDisplay = true
    }
  }

  init(
    _ tone: Tone, title: String, capsule: Bool = false,
    height: CGFloat = 30, horizontalPadding: CGFloat = 14, fontSize: CGFloat = 12.5
  ) {
    self.tone = tone
    self.capsule = capsule
    self.controlHeight = height
    self.hPad = horizontalPadding
    super.init(frame: .zero)
    appearance = UpdateLightPalette.appearance
    isBordered = false
    focusRingType = .none
    self.title = title
    self.font = .systemFont(ofSize: fontSize, weight: tone == .secondary ? .medium : .semibold)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  override var intrinsicContentSize: NSSize {
    let f = font ?? .systemFont(ofSize: 12.5, weight: .medium)
    let w = ceil((title as NSString).size(withAttributes: [.font: f]).width)
    return NSSize(width: max(56, w + hPad * 2), height: controlHeight)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) {
    guard isEnabled else { return }
    hovered = true
    NSCursor.pointingHand.set()
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    NSCursor.arrow.set()
  }

  override func draw(_ dirtyRect: NSRect) {
    let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
    let radius = capsule ? rect.height / 2 : 9.0
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    let fill: NSColor
    let border: NSColor?
    let textColor: NSColor
    switch tone {
    case .primaryBlue:
      fill =
        !isEnabled
        ? UpdateLightPalette.accentBlue.withAlphaComponent(0.42)
        : (hovered || isHighlighted
          ? UpdateLightPalette.accentBlueHover : UpdateLightPalette.accentBlue)
      border = NSColor.white.withAlphaComponent(0.20)
      textColor = .white
    case .primaryGreen:
      fill =
        !isEnabled
        ? UpdateLightPalette.installGreen.withAlphaComponent(0.42)
        : (hovered || isHighlighted
          ? UpdateLightPalette.installGreenHover : UpdateLightPalette.installGreen)
      border = NSColor.white.withAlphaComponent(0.20)
      textColor = .white
    case .secondary:
      fill =
        hovered || isHighlighted
        ? NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.085)
        : NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.045)
      border = NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.11)
      textColor =
        isEnabled ? UpdateLightPalette.inkPrimary : UpdateLightPalette.inkTertiary
    }

    fill.setFill()
    path.fill()
    if let border {
      border.setStroke()
      path.lineWidth = 0.5
      path.stroke()
    }

    let labelFont =
      font ?? .systemFont(ofSize: 12.5, weight: tone == .secondary ? .medium : .semibold)
    let para = NSMutableParagraphStyle()
    para.alignment = .center
    para.lineBreakMode = .byTruncatingTail
    let attrs: [NSAttributedString.Key: Any] = [
      .font: labelFont,
      .foregroundColor: textColor,
      .paragraphStyle: para,
    ]
    let size = (title as NSString).size(withAttributes: attrs)
    let textRect = NSRect(
      x: 4, y: (bounds.height - size.height) / 2 - 0.5,
      width: max(0, bounds.width - 8), height: size.height)
    (title as NSString).draw(in: textRect, withAttributes: attrs)
  }
}

/// Editorial light-mode highlight row: zero resting box, crisp 6pt bullet, Medium title
/// weight (distinct from Semibold header), 3.5pt airy Chinese line spacing on expand.
@MainActor
final class UpdateHighlightRowView: NSView {
  private let titleLabel: NSTextField
  private let detailLabel: NSTextField
  private let toggleHint: NSTextField
  private let detailText: String
  private let expandLabel: String
  private let collapseLabel: String
  private let accentDot: Bool
  private let onToggle: () -> Void
  private var isExpanded = false
  private var hovered = false {
    didSet {
      guard hovered != oldValue else { return }
      toggleHint.textColor =
        hovered ? UpdateLightPalette.accentBlue : UpdateLightPalette.inkTertiary
      needsDisplay = true
    }
  }
  private var trackingArea: NSTrackingArea?

  override var isFlipped: Bool { true }

  init(
    title: String, detail: String, accentDot: Bool,
    expandLabel: String, collapseLabel: String, onToggle: @escaping () -> Void
  ) {
    self.detailText = detail
    self.accentDot = accentDot
    self.expandLabel = expandLabel
    self.collapseLabel = collapseLabel
    self.onToggle = onToggle

    titleLabel = PaxText.label(
      title, font: .systemFont(ofSize: 12.5, weight: .medium), wrapping: true)
    titleLabel.textColor = UpdateLightPalette.inkPrimary
    titleLabel.preferredMaxLayoutWidth = 264
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    toggleHint = PaxText.label(expandLabel, font: .systemFont(ofSize: 10.5, weight: .regular))
    toggleHint.textColor = UpdateLightPalette.inkTertiary
    toggleHint.setContentHuggingPriority(.required, for: .horizontal)
    toggleHint.setContentCompressionResistancePriority(.required, for: .horizontal)
    toggleHint.isHidden = detail.isEmpty

    detailLabel = PaxText.label(
      detail, font: .systemFont(ofSize: 11.5, weight: .regular), wrapping: true)
    detailLabel.textColor = UpdateLightPalette.inkSecondary
    detailLabel.preferredMaxLayoutWidth = 304
    detailLabel.isHidden = detail.isEmpty

    super.init(frame: .zero)
    appearance = UpdateLightPalette.appearance
    applyDetailCollapseState()

    let titleSpacer = NSView()
    titleSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let titleRow = NSStackView(views: [titleLabel, titleSpacer, toggleHint])
    titleRow.orientation = .horizontal
    titleRow.alignment = .firstBaseline
    titleRow.spacing = 6

    let textCol = NSStackView(views: [titleRow, detailLabel])
    textCol.orientation = .vertical
    textCol.alignment = .leading
    textCol.spacing = 3.5
    titleRow.widthAnchor.constraint(equalTo: textCol.widthAnchor).isActive = true
    detailLabel.widthAnchor.constraint(equalTo: textCol.widthAnchor).isActive = true

    textCol.translatesAutoresizingMaskIntoConstraints = false
    addSubview(textCol)
    NSLayoutConstraint.activate([
      textCol.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
      textCol.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      textCol.topAnchor.constraint(equalTo: topAnchor, constant: 6),
      textCol.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  func resetHover() { hovered = false }

  func updateWrapWidth(_ rowWidth: CGFloat) {
    let textWidth = max(160, rowWidth - 26)
    titleLabel.preferredMaxLayoutWidth = max(120, textWidth - 36)
    detailLabel.preferredMaxLayoutWidth = textWidth
  }

  private func applyDetailCollapseState() {
    let para = NSMutableParagraphStyle()
    para.lineBreakMode = isExpanded ? .byWordWrapping : .byTruncatingTail
    if isExpanded { para.lineSpacing = 3.5 }
    detailLabel.attributedStringValue = NSAttributedString(
      string: detailText,
      attributes: [
        .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
        .foregroundColor: UpdateLightPalette.inkSecondary,
        .paragraphStyle: para,
      ])
    if isExpanded {
      detailLabel.maximumNumberOfLines = 0
      detailLabel.lineBreakMode = .byWordWrapping
      detailLabel.cell?.wraps = true
      detailLabel.cell?.isScrollable = false
      detailLabel.cell?.truncatesLastVisibleLine = false
    } else {
      detailLabel.maximumNumberOfLines = 1
      detailLabel.lineBreakMode = .byTruncatingTail
      detailLabel.cell?.wraps = false
      detailLabel.cell?.isScrollable = false
      detailLabel.cell?.truncatesLastVisibleLine = true
    }
    toggleHint.stringValue = isExpanded ? collapseLabel : expandLabel
    detailLabel.invalidateIntrinsicContentSize()
    invalidateIntrinsicContentSize()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    hovered = false
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if hovered {
      UpdateLightPalette.rowHover.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
    let dotColor = accentDot ? UpdateLightPalette.accentBlue : UpdateLightPalette.dotMuted
    dotColor.setFill()
    NSBezierPath(ovalIn: NSRect(x: 6, y: 11.5, width: 6, height: 6)).fill()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    guard !detailLabel.isHidden else { return }
    hovered = true
    NSCursor.pointingHand.set()
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    NSCursor.arrow.set()
  }

  override func mouseUp(with event: NSEvent) {
    guard !detailLabel.isHidden, bounds.contains(convert(event.locationInWindow, from: nil)) else {
      return
    }
    isExpanded.toggle()
    applyDetailCollapseState()
    onToggle()
  }
}

/// Crisp light-mode semantic notice strip for engine pre-flight hints, Ed25519 verification,
/// and inline error feedback.
@MainActor
final class UpdateSemanticStrip: NSView {
  enum Tone { case healthy, accent, warning, error }

  private let dot = NSView()
  private let iconView = NSImageView()
  private let textLabel = PaxText.label(
    "", font: .systemFont(ofSize: 11.5, weight: .medium), wrapping: true)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    appearance = UpdateLightPalette.appearance
    wantsLayer = true
    layer?.cornerRadius = 9
    layer?.cornerCurve = .continuous
    layer?.borderWidth = 0.5

    dot.wantsLayer = true
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.layer?.cornerRadius = 3
    dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
    dot.heightAnchor.constraint(equalToConstant: 6).isActive = true

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.widthAnchor.constraint(equalToConstant: 13.5).isActive = true
    iconView.heightAnchor.constraint(equalToConstant: 13.5).isActive = true
    iconView.isHidden = true

    textLabel.preferredMaxLayoutWidth = 298
    textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let row = NSStackView(views: [dot, iconView, textLabel])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 7
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  func configure(tone: Tone, symbol: String?, text: String) {
    textLabel.stringValue = text
    let bg: NSColor
    let border: NSColor
    let accent: NSColor
    let ink: NSColor
    switch tone {
    case .healthy:
      bg = NSColor(srgbRed: 0.925, green: 0.992, blue: 0.953, alpha: 0.90)
      border = NSColor(srgbRed: 0.086, green: 0.639, blue: 0.290, alpha: 0.20)
      accent = UpdateLightPalette.installGreen
      ink = NSColor(srgbRed: 0.078, green: 0.325, blue: 0.176, alpha: 1.0)
    case .accent:
      bg = NSColor(srgbRed: 0.937, green: 0.965, blue: 1.000, alpha: 0.92)
      border = NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 0.18)
      accent = UpdateLightPalette.accentBlue
      ink = NSColor(srgbRed: 0.118, green: 0.251, blue: 0.541, alpha: 1.0)
    case .warning:
      bg = NSColor(srgbRed: 1.000, green: 0.984, blue: 0.922, alpha: 0.94)
      border = NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 0.22)
      accent = NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1.0)
      ink = NSColor(srgbRed: 0.471, green: 0.208, blue: 0.059, alpha: 1.0)
    case .error:
      bg = NSColor(srgbRed: 0.996, green: 0.949, blue: 0.949, alpha: 0.94)
      border = NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 0.22)
      accent = NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1.0)
      ink = NSColor(srgbRed: 0.600, green: 0.106, blue: 0.106, alpha: 1.0)
    }

    layer?.backgroundColor = bg.cgColor
    layer?.borderColor = border.cgColor
    dot.layer?.backgroundColor = accent.cgColor
    iconView.contentTintColor = accent
    textLabel.textColor = ink

    if let symbol {
      dot.isHidden = true
      iconView.isHidden = false
      let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
      iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg)
    } else {
      dot.isHidden = false
      iconView.isHidden = true
    }
  }
}

final class UpdateFlippedView: NSView {
  override var isFlipped: Bool { true }
}
