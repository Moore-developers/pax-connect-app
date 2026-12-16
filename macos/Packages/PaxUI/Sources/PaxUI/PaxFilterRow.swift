import AppKit

/// A compact filter row shares control height, baseline and spacing with route controls.
/// Callers own widths and filtering; the component owns only presentation.
public final class PaxFilterRow: NSStackView {
  public init(_ controls: [NSView]) {
    super.init(frame: .zero)
    orientation = .horizontal
    alignment = .centerY
    spacing = PaxTheme.Spacing.tight
    for control in controls {
      addArrangedSubview(control)
      control.heightAnchor.constraint(equalToConstant: PaxTheme.Control.filterHeight).isActive =
        true
    }
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
}
