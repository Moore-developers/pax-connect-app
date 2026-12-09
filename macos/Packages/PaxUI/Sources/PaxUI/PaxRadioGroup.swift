import AppKit

/// Horizontal group of native macOS radio buttons (adapts automatically to macOS 15 and macOS 26/27 Liquid Glass).
/// Keeps selection explicitly by index without relying on AppKit's implicit sibling radio grouping.
public final class PaxRadioGroup: NSStackView {
  public var onSelect: ((Int) -> Void)?
  public var selectedIndex = 0 { didSet { showSelection() } }
  public var isEnabled = true {
    didSet { for option in options { option.isEnabled = isEnabled } }
  }
  private var options: [NSButton] = []

  public init(_ titles: [String]) {
    super.init(frame: .zero)
    orientation = .horizontal
    alignment = .centerY
    spacing = PaxTheme.Spacing.regular
    for (index, title) in titles.enumerated() {
      let option = NSButton(radioButtonWithTitle: title, target: self, action: #selector(choose(_:)))
      option.tag = index
      option.font = PaxTheme.Typography.label(size: PaxTheme.Routes.bodyFont)
      option.controlSize = .regular
      option.setAccessibilityLabel(title)
      options.append(option)
      addArrangedSubview(option)
    }
    showSelection()
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel(titles.joined(separator: " / "))
  }

  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }

  public func apply(titles: [String]) {
    guard titles.count == options.count else { return }
    for (option, title) in zip(options, titles) {
      option.title = title
      option.setAccessibilityLabel(title)
      option.invalidateIntrinsicContentSize()
    }
    setAccessibilityLabel(titles.joined(separator: " / "))
  }

  private func showSelection() {
    for (index, option) in options.enumerated() {
      option.state = index == selectedIndex ? .on : .off
    }
  }

  @objc private func choose(_ sender: NSButton) {
    selectedIndex = sender.tag
    onSelect?(sender.tag)
  }
}
