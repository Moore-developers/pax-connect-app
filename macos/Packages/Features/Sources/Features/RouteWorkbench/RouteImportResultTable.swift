import AppKit
import PaxCore
import PaxUI

/// Virtualized 120fps ProMotion table for the import result sheet.
/// Zero offscreen glass layers inside scroll cells; reuses a fixed pool of ~8 cells regardless of route count.
@MainActor
final class RouteImportResultTable: NSView, NSTableViewDataSource, NSTableViewDelegate {
  struct Row: Equatable {
    let id: String
    let title: String
    let subtitle: String
    let protocolLabel: String
    let deletable: Bool
    let isError: Bool
  }

  static let rowHeight: CGFloat = 46
  static let maxVisibleRows = 6

  var onDelete: ((String) -> Void)?

  private var rows: [Row] = []
  private let scroll = NSScrollView()
  private let table = NSTableView()
  private let column = NSTableColumn(identifier: .init("import-row"))
  private var heightConstraint: NSLayoutConstraint?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .plain
    table.selectionHighlightStyle = .none
    table.rowHeight = Self.rowHeight
    table.usesAutomaticRowHeights = false
    table.intercellSpacing = .zero
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.backgroundColor = .clear
    table.gridStyleMask = .solidHorizontalGridLineMask
    table.gridColor = NSColor.separatorColor.withAlphaComponent(0.35)
    table.dataSource = self
    table.delegate = self

    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scroll)

    let h = heightAnchor.constraint(equalToConstant: 0)
    h.isActive = true
    heightConstraint = h

    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
      scroll.topAnchor.constraint(equalTo: topAnchor),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(_ next: [Row]) -> Bool {
    guard next != rows else { return false }
    rows = next
    let visible = min(Self.maxVisibleRows, rows.count)
    heightConstraint?.constant = CGFloat(visible) * Self.rowHeight
    table.reloadData()
    return true
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    guard rows.indices.contains(row) else { return nil }
    let item = rows[row]
    let id = NSUserInterfaceItemIdentifier("import-result-cell")
    let cell =
      (tableView.makeView(withIdentifier: id, owner: self) as? ImportResultCell)
      ?? ImportResultCell(identifier: id)
    cell.configure(item) { [weak self] routeID in self?.onDelete?(routeID) }
    return cell
  }
}

/// Lightweight reusable cell with zero NSGlassEffectView layers for locked 120fps scrolling.
@MainActor
private final class ImportResultCell: NSTableCellView {
  private let titleField = NSTextField(labelWithString: "")
  private let subtitleField = NSTextField(labelWithString: "")
  private let protoContainer = NSView()
  private let protoLabel = NSTextField(labelWithString: "")
  private let deleteButton = NSButton()
  private var routeID = ""
  private var onDelete: ((String) -> Void)?

  init(identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier

    titleField.font = PaxTheme.Typography.label(size: 13, weight: .medium)
    titleField.lineBreakMode = .byTruncatingTail
    titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    subtitleField.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    subtitleField.textColor = .secondaryLabelColor
    subtitleField.lineBreakMode = .byTruncatingTail
    subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let leftCol = NSStackView(views: [titleField, subtitleField])
    leftCol.orientation = .vertical
    leftCol.alignment = .leading
    leftCol.spacing = 2
    leftCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    protoContainer.wantsLayer = true
    protoContainer.layer?.cornerRadius = 5
    protoContainer.layer?.cornerCurve = .continuous
    protoContainer.translatesAutoresizingMaskIntoConstraints = false
    protoLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
    protoLabel.textColor = .secondaryLabelColor
    protoLabel.translatesAutoresizingMaskIntoConstraints = false
    protoContainer.addSubview(protoLabel)
    NSLayoutConstraint.activate([
      protoLabel.leadingAnchor.constraint(equalTo: protoContainer.leadingAnchor, constant: 7),
      protoLabel.trailingAnchor.constraint(equalTo: protoContainer.trailingAnchor, constant: -7),
      protoLabel.topAnchor.constraint(equalTo: protoContainer.topAnchor, constant: 2),
      protoLabel.bottomAnchor.constraint(equalTo: protoContainer.bottomAnchor, constant: -2),
    ])

    deleteButton.isBordered = false
    deleteButton.bezelStyle = .regularSquare
    deleteButton.imagePosition = .imageOnly
    deleteButton.image = PaxRouteIcon.image("trash")
    deleteButton.contentTintColor = .secondaryLabelColor
    deleteButton.toolTip = "删除此线路"
    deleteButton.target = self
    deleteButton.action = #selector(deleteClicked)
    deleteButton.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      deleteButton.widthAnchor.constraint(equalToConstant: 24),
      deleteButton.heightAnchor.constraint(equalToConstant: 24),
    ])

    let row = NSStackView(views: [leftCol, NSView(), protoContainer, deleteButton])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 10
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    updateAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }

  private func updateAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      protoContainer.layer?.backgroundColor =
        NSColor.quaternaryLabelColor.withAlphaComponent(0.18).cgColor
    }
  }

  func configure(_ item: RouteImportResultTable.Row, onDelete: @escaping (String) -> Void) {
    self.routeID = item.id
    self.onDelete = onDelete
    titleField.stringValue = item.title
    titleField.textColor = item.isError ? PaxTheme.Color.error : .labelColor
    subtitleField.stringValue = item.subtitle
    subtitleField.isHidden = item.subtitle.isEmpty
    protoLabel.stringValue = item.protocolLabel
    protoContainer.isHidden = item.protocolLabel.isEmpty
    deleteButton.isHidden = item.isError
    deleteButton.isEnabled = item.deletable
  }

  @objc private func deleteClicked() {
    guard !routeID.isEmpty else { return }
    onDelete?(routeID)
  }
}
