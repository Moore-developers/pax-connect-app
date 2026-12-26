import AppKit
import PaxCore
import PaxUI

/// Adaptive bordered surface container used for the split modal workspace and member table card.
@MainActor
final class RouteGroupsBorderedSurface: NSView {
  private let surfaceProvider: () -> NSColor
  private let borderProvider: () -> NSColor
  private let radius: CGFloat
  private let borderWidth: CGFloat

  override var isFlipped: Bool { true }

  init(
    radius: CGFloat = 10,
    borderWidth: CGFloat = 1,
    surface: @escaping () -> NSColor = { PaxTheme.Routes.card },
    border: @escaping () -> NSColor = { PaxTheme.Routes.edge }
  ) {
    self.radius = radius
    self.borderWidth = borderWidth
    self.surfaceProvider = surface
    self.borderProvider = border
    super.init(frame: .zero)
    wantsLayer = true
    applyAppearance()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyAppearance()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    applyAppearance()
  }

  private func applyAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = surfaceProvider().cgColor
      layer?.borderColor = borderProvider().cgColor
      layer?.borderWidth = borderWidth
      layer?.cornerRadius = radius
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
    }
  }
}

/// Thin 1pt horizontal or vertical divider that adapts to Light/Dark appearance.
@MainActor
final class RouteGroupsDivider: NSView {
  private let colorProvider: () -> NSColor

  init(
    orientation: NSUserInterfaceLayoutOrientation,
    color: @escaping () -> NSColor = { PaxTheme.Routes.edge }
  ) {
    self.colorProvider = color
    super.init(frame: .zero)
    wantsLayer = true
    translatesAutoresizingMaskIntoConstraints = false
    if orientation == .horizontal {
      heightAnchor.constraint(equalToConstant: PaxTheme.Layout.cardBorder).isActive = true
    } else {
      widthAnchor.constraint(equalToConstant: PaxTheme.Layout.cardBorder).isActive = true
    }
    applyAppearance()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyAppearance()
  }

  private func applyAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = colorProvider().cgColor
    }
  }
}

/// Pure-navigation sidebar row for either a custom group or a subscription source.
@MainActor
final class RouteGroupSidebarRow: NSView {
  private let iconView = NSImageView()
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: PaxTheme.Table.font, weight: .medium))
  private let countLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let countPill = NSView()
  private var isActive = false
  private var isHovered = false
  private var drawsOwnHighlight = false
  private var onSelect: (() -> Void)?
  private var onContextMenu: ((NSView) -> Void)?

  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.cornerCurve = .continuous
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    countPill.wantsLayer = true
    countPill.layer?.cornerRadius = 8
    countLabel.alignment = .center
    countLabel.font = PaxTheme.Typography.metric(size: 10.5, weight: .medium)
    countPill.addSubview(countLabel)
    for v: NSView in [iconView, titleLabel, countPill] {
      addSubview(v)
    }
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    name: String, count: Int, symbol: String, active: Bool,
    drawsOwnHighlight: Bool = false,
    onSelect: (() -> Void)? = nil,
    onContextMenu: ((NSView) -> Void)? = nil
  ) {
    self.isActive = active
    self.drawsOwnHighlight = drawsOwnHighlight
    self.onSelect = onSelect
    self.onContextMenu = onContextMenu
    iconView.image = PaxRouteIcon.image(symbol, size: 13.5)
    iconView.contentTintColor = active ? PaxTheme.Routes.selectedBlue : PaxTheme.Table.muted
    titleLabel.stringValue = name
    titleLabel.font = PaxTheme.Typography.label(
      size: 12.5, weight: active ? .semibold : .medium)
    titleLabel.textColor = active ? PaxTheme.Routes.selectedBlue : PaxTheme.Table.text
    countLabel.stringValue = "\(count)"
    countLabel.textColor = active ? PaxTheme.Routes.selectedBlue : PaxTheme.Table.muted
    applyBackground()
    needsLayout = true
  }

  private func applyBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      if drawsOwnHighlight && isActive {
        layer?.backgroundColor = PaxTheme.Routes.blue.withAlphaComponent(0.11).cgColor
      } else if drawsOwnHighlight && isHovered {
        layer?.backgroundColor = PaxTheme.Routes.text.withAlphaComponent(0.05).cgColor
      } else {
        layer?.backgroundColor = NSColor.clear.cgColor
      }
      countPill.layer?.backgroundColor =
        isActive
        ? PaxTheme.Routes.blue.withAlphaComponent(0.16).cgColor
        : PaxTheme.Routes.text.withAlphaComponent(0.07).cgColor
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyBackground()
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
    isHovered = true
    applyBackground()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    applyBackground()
  }

  override func mouseDown(with event: NSEvent) {
    if let onSelect {
      onSelect()
    } else {
      super.mouseDown(with: event)
    }
  }

  override func rightMouseDown(with event: NSEvent) {
    if let onContextMenu {
      onContextMenu(self)
    } else {
      super.rightMouseDown(with: event)
    }
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let iconSize: CGFloat = 14
    var rightX = w - 6
    let countSize = countLabel.fittingSize
    let cw = max(20, ceil(countSize.width) + 10)
    let ch: CGFloat = 16
    rightX -= cw
    countPill.frame = NSRect(x: rightX, y: floor((h - ch) / 2), width: cw, height: ch)
    countLabel.frame = NSRect(
      x: 0, y: floor((ch - countSize.height) / 2), width: cw, height: countSize.height)
    rightX -= 6
    let x: CGFloat = 8
    iconView.frame = NSRect(
      x: x, y: floor((h - iconSize) / 2), width: iconSize, height: iconSize)
    let tx = x + iconSize + 6
    let titleSize = titleLabel.fittingSize
    titleLabel.frame = NSRect(
      x: tx, y: floor((h - titleSize.height) / 2),
      width: max(0, rightX - tx), height: titleSize.height)
  }
}

/// Compact member name cell displaying route name and source subtitle.
@MainActor
final class RouteGroupMemberNameCell: NSView {
  private let nameLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: PaxTheme.Table.font, weight: .medium))
  private let sourceLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  override var isFlipped: Bool { true }

  init(name: String, source: String) {
    super.init(frame: .zero)
    nameLabel.stringValue = name
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.maximumNumberOfLines = 1
    sourceLabel.stringValue = source
    sourceLabel.lineBreakMode = .byTruncatingTail
    sourceLabel.maximumNumberOfLines = 1
    addSubview(nameLabel)
    addSubview(sourceLabel)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let topH: CGFloat = 16
    let botH: CGFloat = 13
    let topY = max(0, floor((h - topH - botH - 2) / 2))
    nameLabel.frame = NSRect(x: 0, y: topY, width: w, height: topH)
    sourceLabel.frame = NSRect(x: 0, y: topY + topH + 2, width: w, height: botH)
  }
}

/// Centers a single child view (e.g. a checkbox) horizontally and vertically inside a table cell.
@MainActor
final class RouteGroupCenteredView: NSView {
  private let child: NSView
  override var isFlipped: Bool { true }

  init(_ child: NSView) {
    self.child = child
    super.init(frame: .zero)
    addSubview(child)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func layout() {
    super.layout()
    let s = child.fittingSize
    child.frame = NSRect(
      x: floor((bounds.width - s.width) / 2),
      y: floor((bounds.height - s.height) / 2),
      width: s.width, height: s.height)
  }
}

/// Small 8pt status dot used in subscription read-only rows.
@MainActor
final class RouteGroupStatusDot: NSView {
  private let color: NSColor

  init(color: NSColor) {
    self.color = color
    super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    wantsLayer = true
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func draw(_ dirtyRect: NSRect) {
    let size: CGFloat = 7
    let rect = NSRect(
      x: floor((bounds.width - size) / 2), y: floor((bounds.height - size) / 2),
      width: size, height: size)
    color.setFill()
    NSBezierPath(ovalIn: rect).fill()
  }
}

/// Toggleable capsule filter chip used inside the Manage Groups modal.
@MainActor
final class RouteGroupFilterChip: NSButton {
  var isActive: Bool = false {
    didSet {
      guard oldValue != isActive else { return }
      updateAppearance()
    }
  }

  init(title: String, target: AnyObject?, action: Selector?) {
    super.init(frame: .zero)
    self.title = title
    self.target = target
    self.action = action
    isBordered = false
    focusRingType = .none
    wantsLayer = true
    layer?.cornerRadius = 11
    layer?.borderWidth = 1
    font = PaxTheme.Typography.label(size: 11.5, weight: .medium)
    updateAppearance()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override var intrinsicContentSize: NSSize {
    let f = font ?? PaxTheme.Typography.caption()
    let w = ceil((title as NSString).size(withAttributes: [.font: f]).width)
    return NSSize(width: w + 18, height: 22)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }

  private func updateAppearance() {
    let color = isActive ? PaxTheme.Routes.selectedBlue : PaxTheme.Routes.muted
    attributedTitle = NSAttributedString(
      string: title,
      attributes: [
        .font: font ?? PaxTheme.Typography.caption(),
        .foregroundColor: isActive ? color : PaxTheme.Routes.text,
      ])
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor =
        isActive
        ? PaxTheme.Routes.blue.withAlphaComponent(0.11).cgColor
        : PaxTheme.Routes.card.cgColor
      layer?.borderColor =
        isActive
        ? PaxTheme.Routes.blue.withAlphaComponent(0.45).cgColor
        : PaxTheme.Routes.edge.cgColor
    }
  }
}
