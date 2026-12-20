import AppKit
import PaxCore
import PaxUI

@MainActor
enum MenuBarUpdateViews {
  /// High-contrast opaque secondary ink for light frosted popovers over arbitrary wallpapers.
  static let crispSecondaryTextColor = NSColor(srgbRed: 0.29, green: 0.31, blue: 0.35, alpha: 1.0)

  static func makeScrollableNotes(_ content: NSView, width: CGFloat, maxHeight: CGFloat) -> NSView {
    content.translatesAutoresizingMaskIntoConstraints = false
    let measureHost = FlippedDocView()
    measureHost.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: measureHost.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: measureHost.trailingAnchor),
      content.topAnchor.constraint(equalTo: measureHost.topAnchor),
      content.bottomAnchor.constraint(equalTo: measureHost.bottomAnchor),
      content.widthAnchor.constraint(equalToConstant: width),
    ])
    measureHost.layoutSubtreeIfNeeded()
    let naturalHeight = ceil(content.fittingSize.height)
    if naturalHeight <= maxHeight + 1 {
      return measureHost
    }

    // Re-host inside a compact inner NSScrollView with right gutter for scroller so header & footer stay pinned.
    let scrollWidth = width
    let contentWidth = scrollWidth - 10
    content.removeFromSuperview()
    let doc = FlippedDocView()
    doc.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -10),
      content.topAnchor.constraint(equalTo: doc.topAnchor),
      content.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
      content.widthAnchor.constraint(equalToConstant: contentWidth),
    ])
    doc.layoutSubtreeIfNeeded()
    let docHeight = ceil(content.fittingSize.height)
    doc.frame = NSRect(x: 0, y: 0, width: scrollWidth, height: docHeight)

    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: scrollWidth, height: maxHeight))
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.documentView = doc
    doc.scroll(.zero)
    scroll.heightAnchor.constraint(equalToConstant: maxHeight).isActive = true
    return scroll
  }

  static func makeBanner(
    version: String, headline: String, viewHint: String,
    onOpen: @escaping () -> Void, onDismiss: @escaping () -> Void
  ) -> NSView {
    let icon = NSImageView(image: NSApp.applicationIconImage)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 18).isActive = true

    let ver = PaxToneBadge("v\(version)", tone: .success)
    ver.compact = true
    ver.setContentHuggingPriority(.required, for: .horizontal)

    let text = PaxText.label(headline, font: PaxTheme.Typography.label(size: 12.5, weight: .medium))
    text.textColor = .labelColor
    text.lineBreakMode = .byTruncatingTail
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let viewLabel = PaxText.label(
      "\(viewHint) ›", font: PaxTheme.Typography.label(size: 12, weight: .semibold))
    viewLabel.textColor = .controlAccentColor
    viewLabel.setContentHuggingPriority(.required, for: .horizontal)
    viewLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let closeBtn = NSButton(
      image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil) ?? NSImage(),
      target: nil, action: nil)
    closeBtn.isBordered = false
    closeBtn.contentTintColor = .tertiaryLabelColor
    closeBtn.setContentHuggingPriority(.required, for: .horizontal)

    let clickable = BannerClickView(onClick: onOpen)
    let inner = NSStackView(views: [icon, ver, text, viewLabel])
    inner.orientation = .horizontal
    inner.alignment = .centerY
    inner.spacing = 8
    inner.translatesAutoresizingMaskIntoConstraints = false
    clickable.addSubview(inner)
    NSLayoutConstraint.activate([
      inner.leadingAnchor.constraint(equalTo: clickable.leadingAnchor),
      inner.trailingAnchor.constraint(equalTo: clickable.trailingAnchor),
      inner.topAnchor.constraint(equalTo: clickable.topAnchor),
      inner.bottomAnchor.constraint(equalTo: clickable.bottomAnchor),
    ])

    attachAction(to: closeBtn, key: "paxCloseRelay", block: onDismiss)

    let row = NSStackView(views: [clickable, closeBtn])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8

    let card = PaxCard(insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
    card.contentView = row
    return card
  }

  static func makeHeadlineStrip(_ text: String) -> NSView {
    let strip = TintedRoundedView(
      radius: 10,
      color: NSColor.controlAccentColor.withAlphaComponent(0.07),
      borderColor: NSColor.controlAccentColor.withAlphaComponent(0.14))
    let icon = NSImageView()
    let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
      .withSymbolConfiguration(cfg)
    icon.contentTintColor = .controlAccentColor
    icon.setContentHuggingPriority(.required, for: .horizontal)

    let label = PaxText.label(
      text, font: .systemFont(ofSize: 12.5, weight: .semibold), wrapping: true)
    label.textColor = .labelColor
    label.preferredMaxLayoutWidth = 296

    let row = NSStackView(views: [icon, label])
    row.orientation = .horizontal
    row.alignment = .firstBaseline
    row.spacing = 8
    row.translatesAutoresizingMaskIntoConstraints = false
    strip.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: 10),
      row.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -10),
      row.topAnchor.constraint(equalTo: strip.topAnchor, constant: 8),
      row.bottomAnchor.constraint(equalTo: strip.bottomAnchor, constant: -8),
    ])
    return strip
  }

  static func makeHighlightRow(symbol: String, title: String, detail: String) -> NSView {
    let iconBox = TintedRoundedView(
      radius: 7, color: NSColor.controlAccentColor.withAlphaComponent(0.10))
    iconBox.translatesAutoresizingMaskIntoConstraints = false
    iconBox.widthAnchor.constraint(equalToConstant: 24).isActive = true
    iconBox.heightAnchor.constraint(equalToConstant: 24).isActive = true

    let icon = NSImageView()
    let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(cfg)
    icon.contentTintColor = .controlAccentColor
    icon.translatesAutoresizingMaskIntoConstraints = false
    iconBox.addSubview(icon)
    NSLayoutConstraint.activate([
      icon.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
      icon.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
    ])

    let titleLabel = PaxText.label(
      title, font: .systemFont(ofSize: 12.5, weight: .semibold), wrapping: true)
    titleLabel.textColor = .labelColor
    titleLabel.preferredMaxLayoutWidth = 300

    let detailLabel = PaxText.label(
      detail, font: .systemFont(ofSize: 11.5, weight: .regular), wrapping: true)
    detailLabel.textColor = crispSecondaryTextColor
    detailLabel.preferredMaxLayoutWidth = 300

    let textCol = NSStackView(views: [titleLabel, detailLabel])
    textCol.orientation = .vertical
    textCol.alignment = .leading
    textCol.spacing = 2

    let row = NSStackView(views: [iconBox, textCol])
    row.orientation = .horizontal
    row.alignment = .top
    row.spacing = 10
    return row
  }

  static func attachAction(to button: NSButton, key: String, block: @escaping () -> Void) {
    let relay = ActionRelay(block)
    button.target = relay
    button.action = #selector(ActionRelay.invoke)
    objc_setAssociatedObject(button, key, relay, .OBJC_ASSOCIATION_RETAIN)
  }
}

private final class TintedRoundedView: NSView {
  private let radius: CGFloat
  private let fillColor: NSColor
  private let borderColor: NSColor?
  init(radius: CGFloat, color: NSColor, borderColor: NSColor? = nil) {
    self.radius = radius
    self.fillColor = color
    self.borderColor = borderColor
    super.init(frame: .zero)
    wantsLayer = true
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
    fillColor.setFill()
    path.fill()
    if let borderColor {
      borderColor.setStroke()
      path.lineWidth = 0.5
      path.stroke()
    }
  }
}

@MainActor
private final class BannerClickView: NSView {
  private let onClick: () -> Void
  init(onClick: @escaping () -> Void) {
    self.onClick = onClick
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
  }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

@MainActor
private final class ActionRelay: NSObject {
  private let block: () -> Void
  init(_ block: @escaping () -> Void) { self.block = block }
  @objc func invoke() { block() }
}

private final class FlippedDocView: NSView {
  override var isFlipped: Bool { true }
}
