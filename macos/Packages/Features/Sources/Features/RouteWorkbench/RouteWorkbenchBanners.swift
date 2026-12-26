import AppKit
import PaxCore
import PaxUI

/// Native PaxCard 38pt single-line contextual selection bar for multi-select.
@MainActor
final class RouteBatchSelectionBar: NSView {
  var onSelectAll: (() -> Void)?
  var onClear: (() -> Void)?
  var onAssignGroup: ((NSView) -> Void)?
  var onTestSelected: (() -> Void)?
  var onDeleteSelected: (() -> Void)?

  private let card = PaxCard(
    insets: NSEdgeInsets(top: 5, left: 12, bottom: 5, right: 8), style: .routesSection)
  private let titleLabel = PaxRouteText.label("", font: PaxTheme.Typography.label(weight: .medium))
  private let hintLabel = PaxRouteText.label(
    "⌫ 删除 · Esc 退出", font: PaxTheme.Typography.caption(), secondary: true)
  private let selectAllButton = PaxRouteButton("全选当前", style: .quiet)
  private let groupButton = PaxRouteButton("归入分组", symbol: "folder", style: .quiet)
  private let testButton = PaxRouteButton("批量测速", symbol: "waveform.path.ecg", style: .quiet)
  private let deleteButton = PaxRouteButton("删除所选", symbol: "trash", style: .quiet)
  private let doneButton = PaxRouteButton("完成", style: .quiet)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setContentHuggingPriority(.required, for: .vertical)
    setContentCompressionResistancePriority(.required, for: .vertical)
    heightAnchor.constraint(equalToConstant: 38).isActive = true

    selectAllButton.target = self
    selectAllButton.action = #selector(selectAllClicked)
    groupButton.showsDisclosure = true
    groupButton.target = self
    groupButton.action = #selector(assignGroupClicked)
    testButton.target = self
    testButton.action = #selector(testClicked)
    deleteButton.target = self
    deleteButton.action = #selector(deleteClicked)
    deleteButton.contentTintColor = PaxTheme.Color.error
    deleteButton.setAccessibilityIdentifier("routes-batch-delete")
    doneButton.target = self
    doneButton.action = #selector(clearClicked)
    doneButton.contentTintColor = .controlAccentColor

    let row = NSStackView(views: [
      titleLabel, hintLabel, NSView(), selectAllButton, groupButton, testButton, deleteButton,
      doneButton,
    ])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = PaxTheme.Spacing.tight
    hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    card.contentView = row
    card.translatesAutoresizingMaskIntoConstraints = false
    addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: leadingAnchor),
      card.trailingAnchor.constraint(equalTo: trailingAnchor),
      card.topAnchor.constraint(equalTo: topAnchor),
      card.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    isHidden = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    batchMode: Bool, selectedCount: Int, deletableCount: Int, activeProtected: Bool, canDelete: Bool,
    context: PresentationContext = .chinese
  ) {
    let visible = batchMode || selectedCount >= 2
    isHidden = !visible
    guard visible else { return }
    if selectedCount == 0 {
      titleLabel.stringValue = "点击线路多选"
      hintLabel.stringValue = "⌘A 全选当前 · Esc 退出"
    } else if activeProtected {
      titleLabel.stringValue = "已选 \(selectedCount) 条线路"
      hintLabel.stringValue = "含使用中将跳过 · ⌫ 删除"
    } else {
      titleLabel.stringValue = "已选 \(selectedCount) 条线路"
      hintLabel.stringValue = "⌫ 删除 · Esc 退出"
    }
    groupButton.title = context.text("action.routes.group")
    groupButton.isEnabled = selectedCount > 0 && canDelete
    testButton.title =
      selectedCount > 0
      ? context.text("action.routes.check_selected_count", ["count": "\(selectedCount)"])
      : context.text("action.routes.check_selected")
    testButton.isEnabled = selectedCount > 0
    deleteButton.title = deletableCount > 0 ? "删除所选 (\(deletableCount))" : "删除所选"
    deleteButton.isEnabled = canDelete && deletableCount > 0
  }

  @objc private func selectAllClicked() { onSelectAll?() }
  @objc private func clearClicked() { onClear?() }
  @objc private func assignGroupClicked() { onAssignGroup?(groupButton) }
  @objc private func testClicked() { onTestSelected?() }
  @objc private func deleteClicked() { onDeleteSelected?() }
}
