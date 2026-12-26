import AppKit

/// Clean native inset score bill with hairline dividers and a fixed right-aligned delta column.
public final class PaxDottedBillView: NSStackView {
  public struct Item {
    public let title: String
    public let source: String
    public let value: String
    public let valueColor: NSColor
    public let capBadge: String?
    public let isNotice: Bool
    public init(
      title: String, source: String = "", value: String, valueColor: NSColor = PaxTheme.Color.text,
      capBadge: String? = nil, isNotice: Bool = false
    ) {
      self.title = title
      self.source = source
      self.value = value
      self.valueColor = valueColor
      self.capBadge = capBadge
      self.isNotice = isNotice
    }
  }

  public init(title: String, infoTooltip: String, items: [Item], footerNote: String = "") {
    super.init(frame: .zero)
    orientation = .vertical
    distribution = .fill
    alignment = .leading
    spacing = 0

    let heading = NSTextField(labelWithString: title)
    heading.font = PaxTheme.Typography.label(size: 12, weight: .semibold)
    heading.textColor = PaxTheme.Color.text
    heading.setContentHuggingPriority(.required, for: .horizontal)

    let infoIcon = PaxIcon.view("info.circle", size: 12)
    infoIcon.contentTintColor = PaxTheme.Color.textSecondary
    infoIcon.toolTip = infoTooltip
    infoIcon.setAccessibilityElement(true)
    infoIcon.setAccessibilityRole(.image)
    infoIcon.setAccessibilityLabel(infoTooltip)

    let headerSpacer = NSView()
    headerSpacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
    let headerStack = NSStackView(views: [heading, headerSpacer, infoIcon])
    headerStack.orientation = .horizontal
    headerStack.alignment = .centerY
    headerStack.spacing = PaxTheme.Spacing.tight
    let headerHolder = NSView()
    headerStack.translatesAutoresizingMaskIntoConstraints = false
    headerHolder.addSubview(headerStack)
    NSLayoutConstraint.activate([
      headerStack.leadingAnchor.constraint(equalTo: headerHolder.leadingAnchor),
      headerStack.trailingAnchor.constraint(equalTo: headerHolder.trailingAnchor),
      headerStack.topAnchor.constraint(equalTo: headerHolder.topAnchor),
      headerStack.bottomAnchor.constraint(equalTo: headerHolder.bottomAnchor, constant: -10),
    ])
    addArrangedSubview(headerHolder)
    headerHolder.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

    for item in items {
      let sep = PaxBillHairline()
      addArrangedSubview(sep)
      sep.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      let row = PaxBillRowView(item: item)
      addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    if !footerNote.isEmpty {
      let sep = PaxBillHairline()
      addArrangedSubview(sep)
      sep.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      let note = NSTextField(labelWithString: footerNote)
      note.font = PaxTheme.Typography.caption()
      note.textColor = PaxTheme.Color.textSecondary
      note.lineBreakMode = .byWordWrapping
      note.maximumNumberOfLines = 2
      let holder = NSView()
      note.translatesAutoresizingMaskIntoConstraints = false
      holder.addSubview(note)
      NSLayoutConstraint.activate([
        note.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
        note.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        note.topAnchor.constraint(equalTo: holder.topAnchor, constant: 8),
        note.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -8),
      ])
      addArrangedSubview(holder)
      holder.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
}

private final class PaxBillHairline: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    heightAnchor.constraint(equalToConstant: 1).isActive = true
    refresh()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refresh()
  }
  private func refresh() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = PaxTheme.DashboardColor.divider.cgColor
    }
  }
}

private final class PaxBillRowView: NSView {
  init(item: PaxDottedBillView.Item) {
    super.init(frame: .zero)
    let title = NSTextField(labelWithString: item.title)
    title.font = PaxTheme.Typography.label(size: 12, weight: .medium)
    title.textColor = PaxTheme.Color.text
    title.lineBreakMode = .byTruncatingTail
    title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    var leftViews: [NSView] = [title]
    if !item.source.isEmpty {
      let src = NSTextField(labelWithString: item.source)
      src.font = PaxTheme.Typography.caption()
      src.textColor = PaxTheme.Color.textSecondary
      src.lineBreakMode = .byTruncatingTail
      src.setContentHuggingPriority(.defaultLow, for: .horizontal)
      src.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      leftViews.append(src)
    }

    let spacer = NSView()
    spacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
    var views = leftViews + [spacer]
    if let cap = item.capBadge, !cap.isEmpty {
      let badge = PaxToneBadge(cap, tone: .warning)
      badge.setContentHuggingPriority(.required, for: .horizontal)
      badge.setContentCompressionResistancePriority(.required, for: .horizontal)
      views.append(badge)
    }

    let value = NSTextField(labelWithString: item.value)
    value.font = PaxTheme.Typography.metric(size: 12.5, weight: .semibold)
    value.textColor = item.valueColor
    value.alignment = .right
    value.setContentHuggingPriority(.required, for: .horizontal)
    value.setContentCompressionResistancePriority(.required, for: .horizontal)
    if !item.isNotice {
      value.widthAnchor.constraint(equalToConstant: 42).isActive = true
    }
    views.append(value)

    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = PaxTheme.Spacing.tight
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
}
