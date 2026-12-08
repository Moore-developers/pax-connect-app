import AppKit
import PaxCore
import PaxUI

/// Fixed geometry keeps list reuse inexpensive; the directory owns dates and identity.
@MainActor final class AISessionPickerCell: NSView {
  private let icon = NSImageView()
  private let check = NSImageView()
  private let name = PaxText.tableLabel("")
  private let detail = PaxText.tableLabel("", secondary: true)
  private var hovered = false
  private var selected = false

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    name.font = PaxTheme.Typography.label(size: PaxTheme.Routes.nameFont)
    for label in [name, detail] {
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
    }
    icon.imageScaling = .scaleProportionallyUpOrDown
    check.image = PaxIcon.image("checkmark", size: PaxTheme.Routes.bodyFont)
    check.contentTintColor = PaxTheme.Routes.blue
    for image in [icon, check] {
      image.setAccessibilityElement(false)
      addSubview(image)
    }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    _ entry: AISessionCatalogEntry, showClient: Bool, selected: Bool,
    context: PresentationContext = .chinese
  ) {
    self.selected = selected
    check.isHidden = !selected
    name.stringValue = AISessionPickerController.title(
      entry, showIdentity: false, context: context)
    icon.image = AIClient(code: entry.key.cli).flatMap { AIClientMark.image($0) }
    let unknownDate = context.text("ai_picker.date_unknown")
    let time =
      entry.lastActivity.timeIntervalSince1970 > 0
      ? AIUsageFormatting.recentUse(entry.lastActivity, now: entry.lastActivity)
      : unknownDate
    let date =
      entry.lastActivity.timeIntervalSince1970 > 0
      ? AIUsageFormatting.date(entry.lastActivity, time: true) : unknownDate
    let issue =
      switch entry.titleStatus {
      case "source_unavailable": context.text("ai_picker.issue_unavailable")
      case "source_missing": context.text("ai_picker.issue_missing")
      case "unsupported": context.text("ai_picker.issue_unsupported")
      default: ""
      }
    detail.stringValue =
      (showClient ? AIClientMark.shortName(entry.key.cli) + " · " : "")
      + context.text("ai_picker.recent_activity", ["time": time])
      + issue + (entry.unlinkedChild ? context.text("ai_picker.unlinked_child") : "")
    toolTip =
      name.stringValue + "\n" + context.text("ai_picker.tip_session_id", ["id": entry.key.session])
      + "\n" + context.text("ai_picker.tip_recent_activity", ["date": date])
      + "\n"
      + (AISessionPickerController.isMessagePreview(entry)
        ? context.text("ai_picker.tip_preview")
        : context.text("ai_picker.tip_source", ["source": entry.titleSource]))
      + (entry.unlinkedChild ? "\n" + context.text("ai_picker.tip_unlinked") : "")
    setAccessibilityLabel(name.stringValue)
    setAccessibilityValue(
      detail.stringValue + (selected ? context.text("ai_picker.selected_suffix") : ""))
    needsLayout = true
    needsDisplay = true
  }

  override func layout() {
    super.layout()
    let inset = PaxTheme.Spacing.regular
    let iconSize = PaxTheme.Dashboard.iconGlyph
    icon.frame = .init(
      x: inset, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
    let checkSize = PaxTheme.Routes.bodyFont
    check.frame = .init(
      x: bounds.width - inset - checkSize, y: (bounds.height - checkSize) / 2,
      width: checkSize, height: checkSize)
    let x = icon.frame.maxX + PaxTheme.Spacing.medium
    let width = max(0, check.frame.minX - PaxTheme.Spacing.medium - x)
    let nameHeight = name.intrinsicContentSize.height
    let detailHeight = detail.intrinsicContentSize.height
    let gap = PaxTheme.AISession.contextLineSpacing
    let y = (bounds.height - nameHeight - detailHeight - gap) / 2
    name.frame = .init(x: x, y: y, width: width, height: nameHeight)
    detail.frame = .init(x: x, y: y + nameHeight + gap, width: width, height: detailHeight)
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
    guard hovered, !selected, bounds.intersects(visibleRect) else { return }
    PaxTheme.Color.navigationHover.setFill()
    NSBezierPath(
      roundedRect: bounds.insetBy(dx: PaxTheme.Spacing.xs, dy: PaxTheme.Spacing.xs),
      xRadius: PaxTheme.Radius.control, yRadius: PaxTheme.Radius.control
    ).fill()
  }
}
