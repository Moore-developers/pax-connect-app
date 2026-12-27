import AppKit
import PaxUI

@MainActor
final class BrokenFrontBanner: NSView {
  var onQuickPick: (() -> Void)?
  private let label = NSTextField(wrappingLabelWithString: "")
  private let actionBtn = NSButton(title: "", target: nil, action: nil)

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    label.font = PaxTheme.Typography.label(size: 12, weight: .medium)
    label.textColor = RouteChainPalette.amber
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    actionBtn.isBordered = false
    actionBtn.font = PaxTheme.Typography.label(size: 11.5, weight: .semibold)
    actionBtn.contentTintColor = RouteChainPalette.amber
    actionBtn.wantsLayer = true
    actionBtn.layer?.cornerRadius = 7
    actionBtn.target = self
    actionBtn.action = #selector(tapped)
    actionBtn.setContentHuggingPriority(.required, for: .horizontal)

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let row = NSStackView(views: [label, spacer, actionBtn])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 10
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
      actionBtn.heightAnchor.constraint(equalToConstant: 24),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(message: String, buttonTitle: String) {
    label.stringValue = message
    actionBtn.title = "  \(buttonTitle)  "
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = RouteChainPalette.amberSoft.cgColor
      layer?.cornerRadius = 12
      layer?.borderWidth = 1
      layer?.borderColor = RouteChainPalette.amberBorder.cgColor
      actionBtn.layer?.backgroundColor = RouteChainPalette.neutralNodeBg.cgColor
      actionBtn.layer?.borderWidth = 1
      actionBtn.layer?.borderColor = RouteChainPalette.amberBorder.cgColor
    }
  }

  @objc private func tapped() { onQuickPick?() }
}

@MainActor
final class InlineChainNameField: NSTextField {
  override init(frame: NSRect) {
    super.init(frame: frame)
    cell = VerticallyCenteredTextFieldCell(textCell: "")
    isEditable = true
    isSelectable = true
    isBordered = false
    isBezeled = false
    drawsBackground = false
    focusRingType = .none
    font = PaxTheme.Typography.label(size: 12.5, weight: .medium)
    textColor = RouteChainPalette.textPrimary
    lineBreakMode = .byTruncatingTail
    wantsLayer = true
    heightAnchor.constraint(equalToConstant: 26).isActive = true
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    updateHighlight(focused: ok)
    return ok
  }

  override func textDidEndEditing(_ notification: Notification) {
    super.textDidEndEditing(notification)
    updateHighlight(focused: false)
  }

  private func updateHighlight(focused: Bool) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.cornerRadius = 7
      layer?.backgroundColor = focused ? RouteChainPalette.fieldBg.cgColor : NSColor.clear.cgColor
      layer?.borderWidth = focused ? 1 : 0
      layer?.borderColor = focused ? RouteChainPalette.fieldBorder.cgColor : nil
    }
  }
}

private final class VerticallyCenteredTextFieldCell: NSTextFieldCell {
  override func drawingRect(forBounds rect: NSRect) -> NSRect {
    let base = super.drawingRect(forBounds: rect)
    let h = cellSize.height
    return NSRect(x: rect.minX + 6, y: rect.midY - h / 2, width: max(0, base.width - 12), height: h)
  }
  override func edit(
    withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
    event: NSEvent?
  ) {
    super.edit(
      withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
      event: event)
  }
  override func select(
    withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
    start selStart: Int, length selLength: Int
  ) {
    super.select(
      withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
      start: selStart, length: selLength)
  }
}

@MainActor
final class RouteChainPillButton: NSButton {
  override init(frame: NSRect) {
    super.init(frame: frame)
    isBordered = false
    focusRingType = .none
    wantsLayer = true
    font = PaxTheme.Typography.label(size: 11.5, weight: .medium)
    setContentHuggingPriority(.required, for: .horizontal)
    heightAnchor.constraint(equalToConstant: 22).isActive = true
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func configure(title: String, fg: NSColor, bg: NSColor, target: AnyObject?, action: Selector?) {
    self.title = " \(title) "
    self.contentTintColor = fg
    self.attributedTitle = NSAttributedString(
      string: " \(title) ",
      attributes: [
        .font: PaxTheme.Typography.label(size: 11.5, weight: .medium),
        .foregroundColor: fg,
      ])
    self.target = target
    self.action = action
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = bg.cgColor
      layer?.cornerRadius = 6
    }
  }
}

@MainActor
final class AmberRevertButton: NSButton {
  override var title: String {
    didSet {
      attributedTitle = NSAttributedString(
        string: title,
        attributes: [
          .font: PaxTheme.Typography.label(size: 12, weight: .medium),
          .foregroundColor: RouteChainPalette.amber,
        ])
    }
  }
  override init(frame: NSRect) {
    super.init(frame: frame)
    isBordered = false
    focusRingType = .none
    wantsLayer = true
    font = PaxTheme.Typography.label(size: 12, weight: .medium)
    contentTintColor = RouteChainPalette.amber
    heightAnchor.constraint(equalToConstant: PaxTheme.Routes.controlHeight).isActive = true
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override var intrinsicContentSize: NSSize {
    let w = (title as NSString).size(withAttributes: [.font: font ?? PaxTheme.Typography.caption()])
      .width
    return NSSize(width: ceil(w) + 22, height: PaxTheme.Routes.controlHeight)
  }

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let path = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
      RouteChainPalette.amberSoft.setFill()
      path.fill()
    }
    super.draw(dirtyRect)
  }
}
