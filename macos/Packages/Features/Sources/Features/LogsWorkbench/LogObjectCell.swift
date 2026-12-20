import AppKit
import PaxCore
import PaxUI

@MainActor
func logObjectCell(
  id: String, column: Int, store: LogsWorkbenchStore, icons: WorkbenchObjectIcons,
  context: PresentationContext = .chinese
) -> NSView? {
  if id == "group" { return NSView() }
  guard let object = store.object(for: id) else { return nil }
  if column == 1 {
    if id == store.requestedObject && id != store.selectedObject {
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.setAccessibilityLabel(
        context.text("logs_presentation.cac242b31f", ["arg0": String(describing: object.title)]))
      spinner.translatesAutoresizingMaskIntoConstraints = false
      let content = NSView()
      content.addSubview(spinner)
      NSLayoutConstraint.activate([
        spinner.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        spinner.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        content.heightAnchor.constraint(equalToConstant: PaxTheme.Control.navigationIcon),
      ])
      spinner.startAnimation(nil)
      return content
    }
    let count = PaxText.label(
      String(object.count),
      font: PaxTheme.Typography.metric(size: PaxTheme.Logs.directoryCountFont), secondary: true)
    count.alignment = .right
    return count
  }
  let iconSize =
    store.dimension == .domain || store.dimension == .system
    ? PaxTheme.Logs.directoryCompactIconSize : PaxTheme.Logs.directoryIconSize
  let image =
    id == "all"
    ? PaxIcon.image("list.bullet", size: iconSize) ?? NSImage()
    : icons.image(
      kind: store.dimension.iconKind, id: object.id, name: object.title)
  let displayTitle =
    id == "all"
    ? store.allTitle(context: context)
    : id == "unknown" ? store.dimension.unknown(context: context) : object.title
  let text = PaxText.label(
    displayTitle, font: PaxTheme.Typography.label(size: PaxTheme.Logs.directoryFont))
  text.lineBreakMode = .byTruncatingTail
  text.toolTip = displayTitle
  let color = id == store.selectedObject ? PaxTheme.Table.rail : PaxTheme.Table.text
  text.textColor = color
  if id == "all" || store.dimension == .system
    || (store.dimension == .application && (object.id.hasPrefix("tool:") || object.symbol == "terminal"))
  {
    let symbol: String
    if id == "all" {
      symbol = "list.bullet"
    } else if store.dimension == .system {
      symbol = object.symbol.isEmpty ? "gearshape" : object.symbol
    } else {
      symbol = "terminal"
    }
    let resolvedImage = PaxIcon.image(symbol, size: iconSize) ?? image
    return PaxObjectIdentityView(
      image: resolvedImage, content: text, iconSize: iconSize, tint: color)
  }
  return icons.identityView(
    kind: store.dimension.iconKind, id: object.id, name: object.title,
    content: text, size: iconSize,
    tint: id == store.selectedObject ? PaxTheme.Table.rail : PaxTheme.Logs.directoryIcon)
}

/// Identity content excludes the changing count; selecting another object recolors both rows.
@MainActor
func logObjectCellKey(
  id: String, store: LogsWorkbenchStore, context: PresentationContext = .chinese
) -> [String] {
  let object = store.object(for: id)
  return [
    String(context.revision), id, object?.title ?? "", object?.symbol ?? "",
    String(store.dimension.rawValue),
    String(id == store.selectedObject),
  ]
}

/// Update displayed properties without detaching the live text field from the table.
@MainActor
func updateLogTextCell(_ label: NSTextField, from next: NSTextField) {
  if label.stringValue != next.stringValue { label.stringValue = next.stringValue }
  if label.toolTip != next.toolTip { label.toolTip = next.toolTip }
  if label.textColor != next.textColor { label.textColor = next.textColor }
}

/// In-place update for directory object cells to avoid rebuilding views and AutoLayout constraints.
@MainActor
func updateLogObjectCell(
  _ existing: NSView, id: String, column: Int, store: LogsWorkbenchStore,
  icons: WorkbenchObjectIcons, context: PresentationContext = .chinese
) -> Bool {
  if id == "group" { return false }
  guard let object = store.object(for: id) else { return false }
  if column == 1 {
    if id == store.requestedObject && id != store.selectedObject {
      return !(existing is NSTextField)
    }
    guard let label = existing as? NSTextField else { return false }
    let value = String(object.count)
    if label.stringValue != value { label.stringValue = value }
    return true
  }
  guard let identity = existing as? PaxObjectIdentityView else { return false }
  let iconSize =
    store.dimension == .domain || store.dimension == .system
    ? PaxTheme.Logs.directoryCompactIconSize : PaxTheme.Logs.directoryIconSize
  let image: NSImage
  let tint: NSColor
  let textColor = id == store.selectedObject ? PaxTheme.Table.rail : PaxTheme.Table.text
  if id == "all" || store.dimension == .system {
    let symbol = id == "all" ? "list.bullet" : object.symbol.isEmpty ? "gearshape" : object.symbol
    image = PaxIcon.image(symbol, size: iconSize) ?? NSImage()
    tint = textColor
  } else {
    image = icons.image(kind: store.dimension.iconKind, id: object.id, name: object.title)
    tint = id == store.selectedObject ? PaxTheme.Table.rail : PaxTheme.Logs.directoryIcon
  }
  let displayTitle =
    id == "all"
    ? store.allTitle(context: context)
    : id == "unknown" ? store.dimension.unknown(context: context) : object.title
  identity.update(
    image: image, iconSize: iconSize, tint: tint, title: displayTitle, textColor: textColor)
  return true
}
