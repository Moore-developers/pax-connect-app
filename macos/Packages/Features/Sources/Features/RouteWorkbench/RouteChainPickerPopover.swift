import AppKit
import PaxCore
import PaxUI

/// Rounded 44pt selector card matching the prototype's Front / Final picker buttons.
@MainActor
final class RouteChainSelectorButton: NSControl {
  enum LeadingStyle {
    case dot(NSColor)
    case pill(String, NSColor, NSColor)
  }

  var onTap: (() -> Void)?
  var isPopoverOpen = false { didSet { needsDisplay = true } }
  var isInvalidState = false { didSet { needsDisplay = true } }
  private var hovered = false

  private let dotView = NSView()
  private let leadingPill = RouteChainPill()
  private let titleLabel = NSTextField(labelWithString: "")
  private let cfPill = RouteChainPill(
    "CF", textColor: RouteChainPalette.blue, fillColor: RouteChainPalette.blueSoft)
  private let trailingLabel = NSTextField(labelWithString: "")
  private let chevron = NSImageView()
  private let stack = NSStackView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    setAccessibilityRole(.popUpButton)
    heightAnchor.constraint(equalToConstant: 44).isActive = true

    dotView.wantsLayer = true
    dotView.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      dotView.widthAnchor.constraint(equalToConstant: 8),
      dotView.heightAnchor.constraint(equalToConstant: 8),
    ])
    dotView.layer?.cornerRadius = 4

    titleLabel.font = PaxTheme.Typography.label(size: 13, weight: .semibold)
    titleLabel.textColor = RouteChainPalette.textPrimary
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    trailingLabel.font = PaxTheme.Typography.time
    trailingLabel.textColor = RouteChainPalette.textTertiary
    trailingLabel.lineBreakMode = .byTruncatingTail
    trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
    trailingLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    chevron.image = PaxRouteIcon.image("chevron.down", size: 11)
    chevron.contentTintColor = RouteChainPalette.textTertiary
    chevron.setContentHuggingPriority(.required, for: .horizontal)

    cfPill.isHidden = true

    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for view in [dotView, leadingPill, titleLabel, cfPill, spacer, trailingLabel, chevron] {
      stack.addArrangedSubview(view)
    }
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    leading: LeadingStyle, title: String, titleColor: NSColor = RouteChainPalette.textPrimary,
    showCF: Bool = false, trailing: String = "",
    trailingColor: NSColor = RouteChainPalette.textTertiary,
    invalid: Bool = false
  ) {
    switch leading {
    case .dot(let color):
      dotView.isHidden = false
      leadingPill.isHidden = true
      effectiveAppearance.performAsCurrentDrawingAppearance {
        dotView.layer?.backgroundColor = color.cgColor
      }
    case .pill(let text, let fg, let bg):
      dotView.isHidden = true
      leadingPill.isHidden = false
      leadingPill.update(text, textColor: fg, fillColor: bg)
    }
    titleLabel.stringValue = title
    titleLabel.textColor = titleColor
    cfPill.isHidden = !showCF
    trailingLabel.stringValue = trailing
    trailingLabel.textColor = trailingColor
    trailingLabel.isHidden = trailing.isEmpty
    isInvalidState = invalid
    setAccessibilityLabel("\(title) \(trailing)")
    needsDisplay = true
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

  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) != nil ? self : nil
  }

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    onTap?()
  }

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
      let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
      let fill: NSColor
      let border: NSColor
      let lineWidth: CGFloat
      if isInvalidState {
        fill = RouteChainPalette.amberSoft
        border = RouteChainPalette.amberBorder
        lineWidth = 1.2
      } else if isPopoverOpen {
        fill = RouteChainPalette.fieldBg
        border = RouteChainPalette.fieldFocusBorder
        lineWidth = 1.5
      } else if hovered {
        fill = RouteChainPalette.fieldHoverBg
        border = RouteChainPalette.blue.withAlphaComponent(0.36)
        lineWidth = 1
      } else {
        fill = RouteChainPalette.fieldBg
        border = RouteChainPalette.fieldBorder
        lineWidth = 1
      }
      fill.setFill()
      path.fill()
      border.setStroke()
      path.lineWidth = lineWidth
      path.stroke()
    }
  }
}

/// Compact 32x32 swap button positioned beside the Front/Final selector rows.
@MainActor
final class RouteChainSwapButton: NSButton {
  private var hovered = false

  init(target: AnyObject?, action: Selector?) {
    super.init(frame: .zero)
    self.target = target
    self.action = action
    title = ""
    isBordered = false
    focusRingType = .none
    image = PaxRouteIcon.image("arrow.up.arrow.down", size: 13)
    imagePosition = .imageOnly
    contentTintColor = RouteChainPalette.textSecondary
    translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 32),
      heightAnchor.constraint(equalToConstant: 32),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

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

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let path = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 10, yRadius: 10)
      let fill = hovered && isEnabled ? RouteChainPalette.fieldHoverBg : RouteChainPalette.fieldBg
      let border =
        hovered && isEnabled
        ? RouteChainPalette.blue.withAlphaComponent(0.36) : RouteChainPalette.fieldBorder
      fill.setFill()
      path.fill()
      border.setStroke()
      path.lineWidth = 1
      path.stroke()
    }
    super.draw(dirtyRect)
  }
}

/// Searchable macOS Popover picker for selecting Front or Final chain hops.
@MainActor
final class RouteChainPickerPopoverController: NSViewController, NSTextFieldDelegate {
  struct Option {
    let node: NodeProfile
    let subtitle: String
    let rttMS: Double?
    let showCF: Bool
    let isOriginal: Bool
    let isSelected: Bool
    let disabledReason: String?
    let isErrorReason: Bool
  }

  private let options: [Option]
  private let isEnglish: Bool
  private let onSelect: (NodeProfile) -> Void

  private let searchField = PaxRouteField("", style: .filter)
  private let listStack = NSStackView()
  private let scrollView = NSScrollView()
  private let emptyLabel = NSTextField(labelWithString: "")

  init(
    options: [Option], width: CGFloat, isEnglish: Bool, onSelect: @escaping (NodeProfile) -> Void
  ) {
    self.options = options
    self.isEnglish = isEnglish
    self.onSelect = onSelect
    super.init(nibName: nil, bundle: nil)
    preferredContentSize = NSSize(width: max(360, width), height: 300)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    let root = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
    root.wantsLayer = true

    searchField.placeholderString =
      isEnglish ? "Search name, region, or protocol…" : "搜索节点名、地区或协议…"
    searchField.font = PaxTheme.Typography.caption()
    searchField.delegate = self
    searchField.translatesAutoresizingMaskIntoConstraints = false

    listStack.orientation = .vertical
    listStack.alignment = .leading
    listStack.spacing = 2
    listStack.translatesAutoresizingMaskIntoConstraints = false

    let doc = FlippedContainer()
    doc.translatesAutoresizingMaskIntoConstraints = false
    doc.addSubview(listStack)

    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.documentView = doc
    scrollView.translatesAutoresizingMaskIntoConstraints = false

    emptyLabel.font = PaxTheme.Typography.caption()
    emptyLabel.textColor = RouteChainPalette.textTertiary
    emptyLabel.alignment = .center
    emptyLabel.stringValue = isEnglish ? "No matching routes" : "未找到匹配线路"
    emptyLabel.isHidden = true
    emptyLabel.translatesAutoresizingMaskIntoConstraints = false

    root.addSubview(searchField)
    root.addSubview(scrollView)
    root.addSubview(emptyLabel)

    NSLayoutConstraint.activate([
      searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
      searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
      searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),

      scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
      scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
      scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
      scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),

      doc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
      listStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
      listStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
      listStack.topAnchor.constraint(equalTo: doc.topAnchor),
      listStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),

      emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
      emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
    ])

    view = root
    rebuildList(query: "")
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(searchField)
  }

  func controlTextDidChange(_ obj: Notification) {
    rebuildList(query: searchField.stringValue)
  }

  private func rebuildList(query: String) {
    for sub in listStack.arrangedSubviews {
      listStack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let filtered = options.filter { opt in
      guard !needle.isEmpty else { return true }
      return opt.node.name.lowercased().contains(needle)
        || opt.node.protocolName.lowercased().contains(needle)
        || opt.subtitle.lowercased().contains(needle)
    }
    emptyLabel.isHidden = !filtered.isEmpty
    for opt in filtered {
      let row = PickerOptionRow(option: opt, isEnglish: isEnglish) { [weak self] in
        self?.onSelect(opt.node)
      }
      listStack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
    }
    let contentHeight = CGFloat(max(1, min(filtered.count, 5))) * 46 + 62
    preferredContentSize = NSSize(
      width: preferredContentSize.width, height: min(320, max(124, contentHeight)))
  }

  #if DEBUG
    func debugApplySearch(_ text: String) {
      searchField.stringValue = text
      rebuildList(query: text)
    }
    var debugVisibleRowIDs: [String] {
      listStack.arrangedSubviews.compactMap { ($0 as? PickerOptionRow)?.optionID }
    }
    var debugIsEmptyShown: Bool { !emptyLabel.isHidden }
    func debugTapOption(id: String) -> Bool {
      guard
        let row = listStack.arrangedSubviews.compactMap({ $0 as? PickerOptionRow }).first(where: {
          $0.optionID == id
        })
      else { return false }
      return row.debugSimulateClick()
    }
  #endif
}

private final class FlippedContainer: NSView {
  override var isFlipped: Bool { true }
}

@MainActor
private final class PickerOptionRow: NSView {
  private let option: RouteChainPickerPopoverController.Option
  private let onClick: () -> Void
  private var hovered = false

  #if DEBUG
    var optionID: String { option.node.id }
    func debugSimulateClick() -> Bool {
      guard isInteractive else { return false }
      onClick()
      return true
    }
  #endif

  init(
    option: RouteChainPickerPopoverController.Option, isEnglish: Bool,
    onClick: @escaping () -> Void
  ) {
    self.option = option
    self.onClick = onClick
    super.init(frame: .zero)
    wantsLayer = true
    alphaValue = option.disabledReason != nil && !option.isErrorReason ? 0.48 : 1.0
    heightAnchor.constraint(equalToConstant: 44).isActive = true

    let dot = NSView()
    dot.wantsLayer = true
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.layer?.cornerRadius = 4
    dot.layer?.backgroundColor = RouteChainPreflight.rttColor(ms: option.rttMS).cgColor
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 8),
      dot.heightAnchor.constraint(equalToConstant: 8),
    ])

    let nameLabel = NSTextField(labelWithString: option.node.name)
    nameLabel.font = PaxTheme.Typography.label(size: 12.5, weight: .medium)
    nameLabel.textColor = RouteChainPalette.textPrimary
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let topLine = NSStackView(views: [nameLabel])
    topLine.orientation = .horizontal
    topLine.alignment = .centerY
    topLine.spacing = 5
    if option.showCF {
      topLine.addArrangedSubview(
        RouteChainPill(
          "CF", textColor: RouteChainPalette.blue, fillColor: RouteChainPalette.blueSoft,
          hPad: 5, vPad: 1, cornerRadius: 4))
    }
    if option.isOriginal {
      topLine.addArrangedSubview(
        RouteChainPill(
          isEnglish ? "Saved" : "原配置", textColor: RouteChainPalette.textTertiary,
          fillColor: RouteChainPalette.chipBg, hPad: 5, vPad: 1, cornerRadius: 4))
    }

    let subLabel = NSTextField(labelWithString: option.subtitle)
    subLabel.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    subLabel.textColor = RouteChainPalette.textTertiary
    subLabel.lineBreakMode = .byTruncatingTail

    let textCol = NSStackView(views: [topLine, subLabel])
    textCol.orientation = .vertical
    textCol.alignment = .leading
    textCol.spacing = 2
    textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let row = NSStackView(views: [dot, textCol, spacer])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    row.translatesAutoresizingMaskIntoConstraints = false

    if let reason = option.disabledReason {
      row.addArrangedSubview(
        RouteChainPill(
          reason,
          textColor: option.isErrorReason ? RouteChainPalette.red : RouteChainPalette.textTertiary,
          fillColor: option.isErrorReason ? RouteChainPalette.redSoft : RouteChainPalette.chipBg,
          hPad: 6, vPad: 2, cornerRadius: 5))
    } else if let ms = option.rttMS {
      let rtt = NSTextField(labelWithString: "\(Int(ms.rounded())) ms")
      rtt.font = PaxTheme.Typography.time
      rtt.textColor = RouteChainPalette.textTertiary
      rtt.setContentHuggingPriority(.required, for: .horizontal)
      row.addArrangedSubview(rtt)
    }

    if option.isSelected {
      let check = NSImageView(image: PaxRouteIcon.image("checkmark", size: 11) ?? NSImage())
      check.contentTintColor = RouteChainPalette.blue
      check.setContentHuggingPriority(.required, for: .horizontal)
      row.addArrangedSubview(check)
    }

    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  private var isInteractive: Bool {
    option.disabledReason == nil || option.isErrorReason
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
    guard isInteractive else { return }
    hovered = true
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsDisplay = true
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) != nil ? self : nil
  }

  override func mouseDown(with event: NSEvent) {
    guard isInteractive else { return }
    onClick()
  }

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let fill: NSColor?
      if option.isSelected {
        fill = RouteChainPalette.blueSoft
      } else if hovered && isInteractive {
        fill = RouteChainPalette.fieldHoverBg
      } else {
        fill = nil
      }
      if let fill {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        fill.setFill()
        path.fill()
      }
    }
  }
}
