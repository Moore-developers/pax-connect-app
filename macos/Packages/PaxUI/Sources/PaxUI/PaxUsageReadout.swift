import AppKit

extension PaxTheme {
  public enum UsageReadout {
    public static let width: CGFloat = 416
    public static let mainNumber: CGFloat = 31
    static let surface = PaxTheme.Color.adaptive("PaxUsageSurface", light: 0xffffff, dark: 0x292a2d)
    static let border = PaxTheme.Color.adaptive("PaxUsageBorder", light: 0xd5dcd5, dark: 0x3c3e43)
    static let detailInk = Color.adaptive("PaxUsageDetailInk", light: 0x616b65, dark: 0xbac4bd)
    static let detailSize: CGFloat = 11
    static let rulerHeight: CGFloat = 12
    public static let trafficColumn: CGFloat = 184
  }
}

/// Minimal Sentinel route usage popover: one primary load readout and causal app -> domain drivers.
public final class PaxUsageReadout: NSView {
  public struct Rank: Equatable {
    public let id: String
    public let name: String
    public let bytes: String
    public let share: String
    public let shareFraction: Double
    public let domainsText: String
    public let domainsTooltip: String
    public let accentTone: PaxRouteAlertReadout.Tone

    public init(
      id: String, name: String, bytes: String, share: String, shareFraction: Double,
      domainsText: String, domainsTooltip: String, accentTone: PaxRouteAlertReadout.Tone
    ) {
      self.id = id
      self.name = name
      self.bytes = bytes
      self.share = share
      self.shareFraction = shareFraction
      self.domainsText = domainsText
      self.domainsTooltip = domainsTooltip
      self.accentTone = accentTone
    }
  }

  public var onSelectScope: ((Int) -> Void)?
  private let timestamp = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let sectionTitle = PaxText.label(
    "", font: PaxTheme.Typography.label(size: PaxTheme.Routes.nameFont, weight: .semibold))
  private let scopeTabs = PaxTabs(["", ""], style: .tabs)
  private let rowsStack = NSStackView()
  private let status = PaxText.label(
    "", font: PaxTheme.Typography.caption(), secondary: true, wrapping: true)
  private var lastRows: [Rank]?
  private var lastEmptyText = ""

  public init(title: String, progress: NSView) {
    let theme = PaxTheme.UsageReadout.self
    super.init(frame: .zero)

    let name = PaxText.label(
      title,
      font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyTitle, weight: .medium))
    name.lineBreakMode = .byTruncatingTail
    name.toolTip = title
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    timestamp.alignment = .right
    let heading = row([name, NSView(), timestamp])

    sectionTitle.lineBreakMode = .byTruncatingTail
    sectionTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let rankingHeading = row([sectionTitle, NSView(), scopeTabs])

    rowsStack.orientation = .vertical
    rowsStack.alignment = .leading
    rowsStack.spacing = PaxTheme.Spacing.medium

    let rankingSection = column([rankingHeading, rowsStack], gap: PaxTheme.Spacing.medium)
    let stack = column(
      [heading, separator(), progress, separator(), rankingSection, status],
      gap: PaxTheme.Spacing.medium)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: theme.width),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    scopeTabs.onSelect = { [weak self] in self?.onSelectScope?($0) }
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }

  public func apply(
    updated: String, rankingTitle: String, scopes: [String], selectedScope: Int,
    rows: [Rank], emptyText: String, status: String
  ) {
    if timestamp.stringValue != updated { timestamp.stringValue = updated }
    if sectionTitle.stringValue != rankingTitle { sectionTitle.stringValue = rankingTitle }
    if self.status.stringValue != status { self.status.stringValue = status }
    self.status.isHidden = status.isEmpty
    if scopes.count == 2 {
      scopeTabs.isHidden = false
      scopeTabs.apply(labels: scopes)
      scopeTabs.selectedIndex = min(max(selectedScope, 0), 1)
    } else {
      scopeTabs.isHidden = true
    }

    if lastRows == rows && (!rows.isEmpty || lastEmptyText == emptyText) {
      return
    }
    lastRows = rows
    lastEmptyText = emptyText

    for child in rowsStack.arrangedSubviews { child.removeFromSuperview() }
    if rows.isEmpty {
      let empty = PaxText.label(
        emptyText, font: PaxTheme.Typography.caption(), secondary: true, wrapping: true)
      rowsStack.addArrangedSubview(empty)
      empty.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
    } else {
      for (index, rank) in rows.enumerated() {
        let item = rankRow(index: index, rank: rank)
        rowsStack.addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
      }
    }
    invalidateIntrinsicContentSize()
  }

  private func rankRow(index: Int, rank: Rank) -> NSView {
    let ordinal = PaxText.label(
      "\(index + 1)", font: PaxTheme.Typography.metric(size: PaxTheme.Table.font), secondary: true)
    let name = PaxText.label(
      rank.name, font: PaxTheme.Typography.label(size: PaxTheme.Table.font, weight: .medium))
    name.lineBreakMode = .byTruncatingTail
    name.toolTip = rank.name
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let bytes = PaxText.label(
      rank.bytes, font: PaxTheme.Typography.metric(size: PaxTheme.Table.font, weight: .medium))
    bytes.alignment = .right
    bytes.setContentCompressionResistancePriority(.required, for: .horizontal)

    let share = PaxText.label(
      rank.share, font: PaxTheme.Typography.metric(size: PaxTheme.UsageReadout.detailSize),
      secondary: true)
    share.alignment = .right
    share.setContentCompressionResistancePriority(.required, for: .horizontal)

    let top = row([ordinal, name, NSView(), bytes, share])
    top.spacing = PaxTheme.Spacing.xs * 1.5

    var lines: [NSView] = [top]
    let indent: CGFloat = 16
    if !rank.domainsText.isEmpty {
      let domains = PaxText.label(
        "↳ " + rank.domainsText,
        font: PaxTheme.Typography.label(size: PaxTheme.UsageReadout.detailSize), secondary: true)
      domains.lineBreakMode = .byTruncatingTail
      domains.toolTip = rank.domainsTooltip
      domains.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let wrap = insetRow(domains, leading: indent)
      lines.append(wrap)
    }
    let barColor =
      index == 0
      ? PaxRouteAlertReadout.toneBarInk(rank.accentTone).withAlphaComponent(0.75)
      : PaxTheme.Color.textSecondary.withAlphaComponent(0.35)
    let shareBar = insetRow(
      ShareLineView(fraction: rank.shareFraction, fill: barColor), leading: indent)
    lines.append(shareBar)

    let stack = column(lines, gap: PaxTheme.Spacing.xs)
    stack.setAccessibilityElement(true)
    stack.setAccessibilityRole(.staticText)
    stack.setAccessibilityLabel(
      [rank.name, rank.bytes, rank.share, rank.domainsTooltip].filter { !$0.isEmpty }.joined(
        separator: " · "))
    return stack
  }

  private func insetRow(_ view: NSView, leading: CGFloat) -> NSView {
    let box = NSView()
    view.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(view)
    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: leading),
      view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
      view.topAnchor.constraint(equalTo: box.topAnchor),
      view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
    ])
    return box
  }

  private func separator() -> NSView {
    let line = NSBox()
    line.boxType = .separator
    return line
  }

  private func row(_ views: [NSView]) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.alignment = .centerY
    stack.spacing = PaxTheme.Spacing.tight
    return stack
  }

  private func column(_ views: [NSView], gap: CGFloat) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = gap
    for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    return stack
  }
}

private final class ShareLineView: NSView {
  private let fraction: CGFloat
  private let fill: NSColor

  init(fraction: Double, fill: NSColor) {
    self.fraction = min(max(fraction, 0), 1)
    self.fill = fill
    super.init(frame: .zero)
    heightAnchor.constraint(equalToConstant: 2.5).isActive = true
    setAccessibilityElement(false)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func draw(_ dirtyRect: NSRect) {
    let radius = bounds.height / 2
    PaxTheme.TrafficDetail.hoverSubtleFill.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    let width = bounds.width * fraction
    if width > 0 {
      fill.setFill()
      NSBezierPath(
        roundedRect: NSRect(x: 0, y: 0, width: width, height: bounds.height),
        xRadius: radius, yRadius: radius
      ).fill()
    }
  }
}
