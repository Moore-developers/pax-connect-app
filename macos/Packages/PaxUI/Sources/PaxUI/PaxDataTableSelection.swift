import AppKit

extension PaxDataTable {
  public var selectedRowIDs: Set<String> {
    Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
  }
  public var toggleSelectionOnClick: Bool {
    get { table.toggleSelectionOnClick }
    set { table.toggleSelectionOnClick = newValue }
  }
  public func selectAllRows() {
    guard selection == .multiple else { return }
    table.selectAll(nil)
  }
  public func clearSelection() {
    table.deselectAll(nil)
  }
}

final class PaxNativeTable: NSTableView {
  var activate: (() -> Void)?
  var onDelete: (() -> Void)?
  var onEscape: (() -> Void)?
  var context: ((Int) -> NSMenu?)?
  var toggleSelectionOnClick = false
  override func menu(for event: NSEvent) -> NSMenu? {
    let index = row(at: convert(event.locationInWindow, from: nil))
    guard index >= 0 else { return nil }
    return context?(index)
  }
  func present(_ menu: NSMenu, row: Int) {
    let point = NSPoint(x: PaxTheme.Table.inset, y: rect(ofRow: row).midY)
    menu.popUp(positioning: nil, at: point, in: self)
  }
  override func mouseDown(with event: NSEvent) {
    if toggleSelectionOnClick,
      event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
      event.clickCount == 1
    {
      let index = row(at: convert(event.locationInWindow, from: nil))
      if index >= 0 {
        window?.makeFirstResponder(self)
        if isRowSelected(index) {
          deselectRow(index)
        } else {
          selectRowIndexes(IndexSet(integer: index), byExtendingSelection: true)
        }
        return
      }
    }
    super.mouseDown(with: event)
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 109 && event.modifierFlags.contains(.shift), selectedRow >= 0,
      let menu = context?(selectedRow)
    {
      present(menu, row: selectedRow)
    } else if event.keyCode == 53, let onEscape {
      onEscape()
    } else if (event.keyCode == 51 || event.keyCode == 117), !selectedRowIndexes.isEmpty,
      let onDelete
    {
      onDelete()
    } else if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49 {
      activate?()
    } else {
      super.keyDown(with: event)
    }
  }
}
