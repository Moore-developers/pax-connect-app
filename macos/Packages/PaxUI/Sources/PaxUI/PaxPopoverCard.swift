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
    subtitle: String = "",
    width: CGFloat? = nil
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
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    if let width {
      titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
    }

    stack.addArrangedSubview(titleLabel)
    if !subtitle.isEmpty {
      let subLabel = NSTextField(labelWithString: subtitle)
      subLabel.font = PaxTheme.Typography.caption()
      subLabel.textColor = PaxTheme.Color.textSecondary
      subLabel.lineBreakMode = .byTruncatingTail
      subLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      stack.addArrangedSubview(subLabel)
    }
    return stack
  }

  public static func metricStrip(_ items: [MetricItem], width: CGFloat? = nil) -> NSView {
    let strip = PaxPopoverTintedSurface(radius: 10, tint: .labelColor, alphaLight: 0.035, alphaDark: 0.065)
    if let width {
      strip.widthAnchor.constraint(equalToConstant: width).isActive = true
    }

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

  public static func sectionHeader(leading: String, trailing: String, width: CGFloat? = nil) -> NSView {
    let row = NSStackView()
    row.orientation = .horizontal
    row.alignment = .centerY
    if let width {
      row.widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    let left = NSTextField(labelWithString: leading)
    left.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    left.textColor = PaxTheme.Color.textSecondary
    left.setContentCompressionResistancePriority(.required, for: .horizontal)

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 12).isActive = true

    let right = NSTextField(labelWithString: trailing)
    right.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    right.textColor = PaxTheme.Color.textSecondary
    right.setContentCompressionResistancePriority(.required, for: .horizontal)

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
    width: CGFloat? = nil
  ) -> NSView {
    let container: NSView =
      highlighted
      ? PaxPopoverTintedSurface(radius: 8, tint: dotColor, alphaLight: 0.11, alphaDark: 0.16)
      : NSView()
    if let width {
      container.widthAnchor.constraint(equalToConstant: width).isActive = true
    }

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
    spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 12).isActive = true

    let valueLabel = NSTextField(labelWithString: value)
    valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    valueLabel.textColor = .labelColor
    valueLabel.setContentHuggingPriority(.required, for: .horizontal)
    valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let shareLabel = NSTextField(labelWithString: share)
    shareLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    shareLabel.textColor = PaxTheme.Color.textSecondary
    shareLabel.setContentHuggingPriority(.required, for: .horizontal)
    shareLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    row.addArrangedSubview(dot)
    row.addArrangedSubview(name)
    row.addArrangedSubview(spacer)
    row.addArrangedSubview(valueLabel)
    if !share.isEmpty {
      row.addArrangedSubview(shareLabel)
    }
    return container
  }

  public static func codeBlock(_ text: String, maxLines: Int = 3) -> NSView {
    let box = PaxPopoverTintedSurface(
      radius: 8, tint: .labelColor, alphaLight: 0.04, alphaDark: 0.075)
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    label.textColor = .labelColor
    label.maximumNumberOfLines = maxLines
    label.lineBreakMode = .byTruncatingTail
    label.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
      label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
      label.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
      label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
    ])
    return box
  }

  public static func note(_ text: String, color: NSColor? = nil) -> NSView {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = PaxTheme.Typography.caption()
    label.textColor = color ?? PaxTheme.Color.textSecondary
    label.maximumNumberOfLines = 3
    label.lineBreakMode = .byTruncatingTail
    return label
  }

  public static func separator(width: CGFloat? = nil) -> NSBox {
    let box = NSBox()
    box.boxType = .separator
    if let width {
      box.widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    return box
  }

  public static func keyValueBlock(_ rows: [(label: String, value: String, monospaced: Bool)]) -> NSView {
    let box = PaxPopoverTintedSurface(
      radius: 8, tint: .labelColor, alphaLight: 0.04, alphaDark: 0.075)
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
      stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
      stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
    ])
    for item in rows {
      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .firstBaseline
      row.spacing = 10
      row.translatesAutoresizingMaskIntoConstraints = false

      let key = NSTextField(labelWithString: item.label)
      key.font = PaxTheme.Typography.label(size: 11, weight: .regular)
      key.textColor = PaxTheme.Color.textSecondary
      key.setContentHuggingPriority(.required, for: .horizontal)
      key.setContentCompressionResistancePriority(.required, for: .horizontal)

      let val = NSTextField(wrappingLabelWithString: item.value)
      val.font =
        item.monospaced
        ? NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        : PaxTheme.Typography.label(size: 12, weight: .medium)
      val.textColor = .labelColor
      val.maximumNumberOfLines = 2
      val.lineBreakMode = .byTruncatingTail
      val.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      row.addArrangedSubview(key)
      row.addArrangedSubview(val)
      stack.addArrangedSubview(row)
      row.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
      row.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
    }
    return box
  }

  /// Wraps vertical popover sections so the popover naturally shrinks to compact content
  /// and expands up to `maxWidth` for long route names or rule expressions.
  public static func adaptiveContainer(
    views: [NSView],
    spacing: CGFloat = 10,
    minWidth: CGFloat = 220,
    maxWidth: CGFloat = 380
  ) -> NSView {
    let host = NSView()
    host.translatesAutoresizingMaskIntoConstraints = false
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = spacing
    stack.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: host.trailingAnchor),
      stack.topAnchor.constraint(equalTo: host.topAnchor),
      stack.bottomAnchor.constraint(equalTo: host.bottomAnchor),
    ])
    for view in views {
      view.translatesAutoresizingMaskIntoConstraints = false
      view.setContentHuggingPriority(.required, for: .vertical)
      view.setContentCompressionResistancePriority(.required, for: .vertical)
      stack.addArrangedSubview(view)
      view.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
      view.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
    }
    host.layoutSubtreeIfNeeded()
    let natural = ceil(stack.fittingSize.width)
    let clamped = min(maxWidth, max(minWidth, natural))
    host.widthAnchor.constraint(equalToConstant: clamped).isActive = true
    host.layoutSubtreeIfNeeded()
    return host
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
