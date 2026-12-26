import AppKit
import PaxCore
import PaxUI

/// Unified detail header bar for both subscription and custom-group views in Manage Groups.
@MainActor
final class RouteGroupsSubscriptionBar: NSView {
  let renameButton = PaxRouteButton("", symbol: "pencil", style: .secondary)
  let updateButton = PaxRouteButton("", symbol: "arrow.clockwise", style: .secondary)
  let deleteButton = PaxRouteButton("", symbol: "trash", style: .quiet)
  let moreButton = PaxRouteButton("", symbol: "ellipsis", style: .quiet)
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 14, weight: .semibold))
  private let subtitleLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let surface = RouteGroupsBorderedSurface(
    radius: 9, borderWidth: 1,
    surface: { PaxTheme.Color.workspace },
    border: { PaxTheme.Routes.edge })

  var onRename: (() -> Void)?
  var onUpdate: ((NSView) -> Void)?
  var onDelete: (() -> Void)?
  var onMore: ((NSView) -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    titleLabel.lineBreakMode = .byTruncatingTail
    subtitleLabel.lineBreakMode = .byTruncatingTail

    renameButton.controlSize = .small
    renameButton.target = self
    renameButton.action = #selector(renameTapped)
    renameButton.setAccessibilityIdentifier("group-sub-rename")

    updateButton.controlSize = .small
    updateButton.showsDisclosure = true
    updateButton.target = self
    updateButton.action = #selector(updateTapped)
    updateButton.setAccessibilityIdentifier("group-sub-update")

    deleteButton.controlSize = .small
    deleteButton.contentTintColor = PaxTheme.Color.error
    deleteButton.target = self
    deleteButton.action = #selector(deleteTapped)
    deleteButton.setAccessibilityIdentifier("group-custom-delete")

    moreButton.controlSize = .small
    moreButton.imagePosition = .imageOnly
    moreButton.target = self
    moreButton.action = #selector(moreTapped)
    moreButton.setAccessibilityIdentifier("group-sub-more")

    let textStack = NSStackView(views: [titleLabel, subtitleLabel])
    textStack.orientation = .vertical
    textStack.alignment = .leading
    textStack.spacing = 2
    textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let buttonRow = NSStackView(views: [renameButton, updateButton, deleteButton, moreButton])
    buttonRow.spacing = PaxTheme.Spacing.xs
    buttonRow.setContentHuggingPriority(.required, for: .horizontal)
    buttonRow.setContentCompressionResistancePriority(.required, for: .horizontal)

    let row = NSStackView(views: [textStack, NSView(), buttonRow])
    row.alignment = .centerY
    row.spacing = PaxTheme.Spacing.tight
    row.translatesAutoresizingMaskIntoConstraints = false

    surface.translatesAutoresizingMaskIntoConstraints = false
    surface.addSubview(row)
    addSubview(surface)
    NSLayoutConstraint.activate([
      surface.leadingAnchor.constraint(equalTo: leadingAnchor),
      surface.trailingAnchor.constraint(equalTo: trailingAnchor),
      surface.topAnchor.constraint(equalTo: topAnchor),
      surface.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -10),
      row.topAnchor.constraint(equalTo: surface.topAnchor, constant: 9),
      row.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -9),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func applySubscription(
    name: String, subtitle: String,
    renameTitle: String, updateTitle: String, moreLabel: String,
    canRename: Bool, canRefresh: Bool
  ) {
    titleLabel.stringValue = name
    subtitleLabel.stringValue = subtitle
    renameButton.title = renameTitle
    renameButton.isEnabled = canRename
    renameButton.setAccessibilityLabel(renameTitle)
    updateButton.isHidden = false
    updateButton.title = updateTitle
    updateButton.isEnabled = canRefresh
    updateButton.setAccessibilityLabel(updateTitle)
    deleteButton.isHidden = true
    moreButton.isHidden = false
    moreButton.setAccessibilityLabel(moreLabel)
    moreButton.toolTip = moreLabel
  }

  func applyCustomGroup(
    name: String, subtitle: String,
    renameTitle: String, deleteTitle: String, canManage: Bool
  ) {
    titleLabel.stringValue = name
    subtitleLabel.stringValue = subtitle
    renameButton.title = renameTitle
    renameButton.isEnabled = canManage
    renameButton.setAccessibilityLabel(renameTitle)
    updateButton.isHidden = true
    moreButton.isHidden = true
    deleteButton.isHidden = false
    deleteButton.title = deleteTitle
    deleteButton.isEnabled = canManage
    deleteButton.setAccessibilityLabel(deleteTitle)
  }

  @objc private func renameTapped() { onRename?() }
  @objc private func updateTapped() { onUpdate?(updateButton) }
  @objc private func deleteTapped() { onDelete?() }
  @objc private func moreTapped() { onMore?(moreButton) }
}
