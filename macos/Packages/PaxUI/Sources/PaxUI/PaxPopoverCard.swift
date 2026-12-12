import AppKit

/// Shared Figure-1 popover visual building blocks (Header, 4-column Metric Strip,
/// Section Header, and Tinted Breakdown Pill Row) for consistent Liquid Glass popovers.
@MainActor
public enum PaxPopoverCard {
  public struct MetricItem: Sendable {
    public let label: String
    public let value: String
    public let color: NSColor?
    public init(label: String, value: String, color: NSColor? = nil) {
      self.label = label
      self.value = value
      self.color = color
    }
  }

  public static func header(
    title: String,
    subtitle: String,
    width: CGFloat
  ) -> NSView {
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 3

    let titleLabel = NSTextField(labelWithString: title)
    titleLabel.font = PaxTheme.Typography.label(size: 15, weight: .semibold)
    titleLabel.textColor = .labelColor
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true

    let subLabel = NSTextField(labelWithString: subtitle)
    subLabel.font = PaxTheme.Typography.caption()
    subLabel.textColor = PaxTheme.Color.textSecondary
    subLabel.lineBreakMode = .byTruncatingTail

    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(subLabel)
    return stack
  }

  public static func metricStrip(_ items: [MetricItem], width: CGFloat) -> NSView {
    let strip = PaxPopoverTintedSurface(radius: 10, tint: .labelColor, alphaLight: 0.035, alphaDark: 0.065)
    strip.widthAnchor.constraint(equalToConstant: width).isActive = true

    let row = NSStackView()
    row.orientation = .horizontal
    row.alignment = .centerY
    row.distribution = .fill
    row.spacing = 0
    row.translatesAutoresizingMaskIntoConstraints = false
    strip.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -12),
      row.topAnchor.constraint(equalTo: strip.topAnchor, constant: 10),
      row.bottomAnchor.constraint(equalTo: strip.bottomAnchor, constant: -10),
    ])

    var columns: [NSView] = []
    for (index, item) in items.enumerated() {
      if index > 0 {
        let sep = NSView()
        sep.wantsLayer = true
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        NSLayoutConstraint.activate([
          sep.widthAnchor.constraint(equalToConstant: 1),
          sep.heightAnchor.constraint(equalToConstant: 26),
        ])
        row.addArrangedSubview(sep)
      }
      let col = NSStackView()
      col.orientation = .vertical
      col.alignment = .leading
      col.spacing = 3
      col.edgeInsets = NSEdgeInsets(top: 0, left: index == 0 ? 0 : 12, bottom: 0, right: 8)

      let lbl = NSTextField(labelWithString: item.label)
      lbl.font = PaxTheme.Typography.label(size: 11, weight: .regular)
      lbl.textColor = PaxTheme.Color.textSecondary

      let val = NSTextField(labelWithString: item.value)
      val.font = NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)
      val.textColor = item.color ?? .labelColor
      val.lineBreakMode = .byTruncatingTail

      col.addArrangedSubview(lbl)
      col.addArrangedSubview(val)
      row.addArrangedSubview(col)
      columns.append(col)
    }
    if columns.count > 1, let first = columns.first {
      for col in columns.dropFirst() {
        col.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
      }
    }
    return strip
  }

  public static func sectionHeader(leading: String, trailing: String, width: CGFloat) -> NSView {
    let row = NSStackView()
    row.orientation = .horizontal
    row.alignment = .centerY
    row.widthAnchor.constraint(equalToConstant: width).isActive = true

    let left = NSTextField(labelWithString: leading)
    left.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    left.textColor = PaxTheme.Color.textSecondary

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let right = NSTextField(labelWithString: trailing)
    right.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    right.textColor = PaxTheme.Color.textSecondary

    row.addArrangedSubview(left)
    row.addArrangedSubview(spacer)
    row.addArrangedSubview(right)
    return row
  }

  public static func breakdownRow(
    dotColor: NSColor,
    title: String,
    value: String,
    share: String,
    highlighted: Bool,
    width: CGFloat
  ) -> NSView {
    let container: NSView =
      highlighted
      ? PaxPopoverTintedSurface(radius: 8, tint: dotColor, alphaLight: 0.11, alphaDark: 0.16)
      : NSView()
    container.widthAnchor.constraint(equalToConstant: width).isActive = true

    let row = NSStackView()
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    row.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(row)
    let vPad: CGFloat = highlighted ? 8 : 5
    let hPad: CGFloat = highlighted ? 10 : 4
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: hPad),
      row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -hPad),
      row.topAnchor.constraint(equalTo: container.topAnchor, constant: vPad),
      row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -vPad),
    ])

    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.backgroundColor = dotColor.cgColor
    dot.layer?.cornerRadius = 3.25
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 6.5),
      dot.heightAnchor.constraint(equalToConstant: 6.5),
    ])

    let name = NSTextField(labelWithString: title)
    name.font = PaxTheme.Typography.label(size: 12.5, weight: highlighted ? .medium : .regular)
    name.textColor = .labelColor
    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let valueLabel = NSTextField(labelWithString: value)
    valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    valueLabel.textColor = .labelColor
    valueLabel.setContentHuggingPriority(.required, for: .horizontal)

    let shareLabel = NSTextField(labelWithString: share)
    shareLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    shareLabel.textColor = PaxTheme.Color.textSecondary
    shareLabel.setContentHuggingPriority(.required, for: .horizontal)

    row.addArrangedSubview(dot)
    row.addArrangedSubview(name)
    row.addArrangedSubview(spacer)
    row.addArrangedSubview(valueLabel)
    if !share.isEmpty {
      row.addArrangedSubview(shareLabel)
    }
    return container
  }

  public static func separator(width: CGFloat) -> NSBox {
    let box = NSBox()
    box.boxType = .separator
    box.widthAnchor.constraint(equalToConstant: width).isActive = true
    return box
  }
}

@MainActor
private final class PaxPopoverTintedSurface: NSView {
  private let radius: CGFloat
  private let tint: NSColor
  private let alphaLight: CGFloat
  private let alphaDark: CGFloat

  init(radius: CGFloat, tint: NSColor, alphaLight: CGFloat, alphaDark: CGFloat) {
    self.radius = radius
    self.tint = tint
    self.alphaLight = alphaLight
    self.alphaDark = alphaDark
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = radius
    layer?.masksToBounds = true
    applyTint()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyTint()
  }

  private func applyTint() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      layer?.backgroundColor = tint.withAlphaComponent(isDark ? alphaDark : alphaLight).cgColor
    }
  }
}
