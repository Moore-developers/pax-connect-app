import AppKit

/// Pure value model for rendering the Style C redacted IP inspection share card in `PaxUI`.
public struct PaxDiagnosticShareCardModel: Sendable, Equatable {
  public struct FactItem: Sendable, Equatable {
    public let title: String
    public let value: String
    public let tone: PaxToneBadge.Tone
    public init(title: String, value: String, tone: PaxToneBadge.Tone) {
      self.title = title
      self.value = value
      self.tone = tone
    }
  }

  public struct StatusRow: Sendable, Equatable {
    public let name: String
    public let status: String
    public let tone: PaxToneBadge.Tone
    public init(name: String, status: String, tone: PaxToneBadge.Tone) {
      self.name = name
      self.status = status
      self.tone = tone
    }
  }

  public struct TripletItem: Sendable, Equatable {
    public let title: String
    public let badge: String
    public let detail: String
    public let rows: [StatusRow]
    public let tone: PaxToneBadge.Tone
    public init(
      title: String, badge: String, detail: String, rows: [StatusRow] = [],
      tone: PaxToneBadge.Tone
    ) {
      self.title = title
      self.badge = badge
      self.detail = detail
      self.rows = rows
      self.tone = tone
    }
  }

  public struct AIItem: Sendable, Equatable {
    public let name: String
    public let badge: String
    public let tone: PaxToneBadge.Tone
    public init(name: String, badge: String, tone: PaxToneBadge.Tone) {
      self.name = name
      self.badge = badge
      self.tone = tone
    }
  }

  public struct BillItem: Sendable, Equatable {
    public let title: String
    public let deltaText: String
    public let capBadge: String?
    public let tone: PaxToneBadge.Tone
    public init(title: String, deltaText: String, capBadge: String?, tone: PaxToneBadge.Tone) {
      self.title = title
      self.deltaText = deltaText
      self.capBadge = capBadge
      self.tone = tone
    }
  }

  public let cardTitle: String
  public let metaText: String
  public let score: Int?
  public let tierLabel: String
  public let riskCaption: String
  public let displayIP: String
  public let redactionBadge: String?
  public let locationASN: String
  public let verdictLine: String
  public let facts: [FactItem]
  public let splitExit: TripletItem
  public let leakGuard: TripletItem
  public let aiTitle: String
  public let aiItems: [AIItem]
  public let billTitle: String
  public let billItems: [BillItem]
  public let footerBrand: String
  public let footerCommand: String
  public let footerURL: String

  public init(
    cardTitle: String,
    metaText: String,
    score: Int?,
    tierLabel: String,
    riskCaption: String,
    displayIP: String,
    redactionBadge: String?,
    locationASN: String,
    verdictLine: String,
    facts: [FactItem],
    splitExit: TripletItem,
    leakGuard: TripletItem,
    aiTitle: String,
    aiItems: [AIItem],
    billTitle: String,
    billItems: [BillItem],
    footerBrand: String,
    footerCommand: String,
    footerURL: String
  ) {
    self.cardTitle = cardTitle
    self.metaText = metaText
    self.score = score
    self.tierLabel = tierLabel
    self.riskCaption = riskCaption
    self.displayIP = displayIP
    self.redactionBadge = redactionBadge
    self.locationASN = locationASN
    self.verdictLine = verdictLine
    self.facts = facts
    self.splitExit = splitExit
    self.leakGuard = leakGuard
    self.aiTitle = aiTitle
    self.aiItems = aiItems
    self.billTitle = billTitle
    self.billItems = billItems
    self.footerBrand = footerBrand
    self.footerCommand = footerCommand
    self.footerURL = footerURL
  }
}

/// Compact 3-second-scannable Style C inspection share card view (pure AppKit, draw-based chrome).
@MainActor
public final class PaxDiagnosticShareCardView: NSView {
  public init(model: PaxDiagnosticShareCardModel) {
    super.init(frame: .zero)
    let edgeAccent = PaxTheme.NetworkDiagnostics.purityAccentEdge(for: model.score)
    let body = Self.buildBody(model: model, edgeAccent: edgeAccent)
    let surface = PaxShareCardSurface(
      content: body,
      insets: NSEdgeInsets(top: 18, left: 20, bottom: 14, right: 20),
      style: .primary,
      radius: 14,
      topAccent: edgeAccent)
    surface.translatesAutoresizingMaskIntoConstraints = false
    addSubview(surface)
    NSLayoutConstraint.activate([
      surface.leadingAnchor.constraint(equalTo: leadingAnchor),
      surface.trailingAnchor.constraint(equalTo: trailingAnchor),
      surface.topAnchor.constraint(equalTo: topAnchor),
      surface.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }

  public override var isFlipped: Bool { true }

  private static func buildBody(
    model: PaxDiagnosticShareCardModel,
    edgeAccent: NSColor
  ) -> NSView {
    var sections: [NSView] = [
      buildHeader(model: model, accent: edgeAccent),
      buildHero(model: model, edgeAccent: edgeAccent),
      buildTripletStrip(model: model),
    ]
    if !model.billItems.isEmpty {
      sections.append(buildBillStrip(title: model.billTitle, items: model.billItems))
    }
    sections.append(buildHairline())
    sections.append(buildFooter(model: model))
    return vStack(sections, spacing: 12)
  }

  private static func buildHeader(model: PaxDiagnosticShareCardModel, accent: NSColor) -> NSView {
    let shield = NSImageView()
    if let img = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: nil) {
      let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
      shield.image = img.withSymbolConfiguration(cfg)
      shield.contentTintColor = accent
    }
    shield.setContentHuggingPriority(.required, for: .horizontal)

    let title = label(model.cardTitle, font: PaxTheme.Typography.label(size: 13.5, weight: .semibold))
    title.setContentHuggingPriority(.required, for: .horizontal)

    let meta = label(model.metaText, font: PaxTheme.Typography.time, secondary: true)
    meta.alignment = .right
    meta.lineBreakMode = .byTruncatingTail

    return hStack([shield, title, NSView(), meta], spacing: 6)
  }

  private static func buildHero(
    model: PaxDiagnosticShareCardModel,
    edgeAccent: NSColor
  ) -> NSView {
    let textAccent = PaxTheme.NetworkDiagnostics.purityColor(for: model.score)
    let gauge = PaxPurityGauge(score: model.score, tierLabel: model.tierLabel, accentColor: textAccent)
    let risk = label(model.riskCaption, font: PaxTheme.Typography.caption(), secondary: true)
    risk.alignment = .center
    risk.maximumNumberOfLines = 1
    let gaugeCol = vStack([gauge, risk], spacing: 4, alignment: .centerX)
    let gaugeCard = PaxShareCardSurface(
      content: gaugeCol,
      insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10),
      style: .inset,
      radius: 10)
    gaugeCard.widthAnchor.constraint(equalToConstant: 156).isActive = true

    let ipField = label(
      model.displayIP,
      font: PaxTheme.Typography.metric(size: 21, weight: .bold))
    ipField.lineBreakMode = .byTruncatingTail
    ipField.setContentHuggingPriority(.required, for: .horizontal)

    var ipViews: [NSView] = [ipField]
    if let badgeText = model.redactionBadge, !badgeText.isEmpty {
      let badge = PaxToneBadge(badgeText, tone: .neutral)
      badge.compact = true
      badge.setContentHuggingPriority(.required, for: .horizontal)
      ipViews.append(badge)
    }
    ipViews.append(NSView())
    let ipRow = hStack(ipViews, spacing: 8)

    let subField = label(
      model.locationASN,
      font: PaxTheme.Typography.label(size: 12, weight: .regular),
      secondary: true)
    subField.lineBreakMode = .byTruncatingTail

    let quoteBar = PaxShareAccentBar(color: edgeAccent)
    quoteBar.widthAnchor.constraint(equalToConstant: 3).isActive = true
    let verdictField = label(
      model.verdictLine,
      font: PaxTheme.Typography.label(size: 12.5, weight: .medium),
      wrapping: true)
    verdictField.maximumNumberOfLines = 2
    let verdictRow = NSStackView(views: [quoteBar, verdictField])
    verdictRow.orientation = .horizontal
    verdictRow.alignment = .top
    verdictRow.spacing = 8
    quoteBar.heightAnchor.constraint(equalTo: verdictField.heightAnchor).isActive = true

    let factCells = model.facts.prefix(4).map { buildFactCell($0) }
    let factsRow = NSStackView(views: factCells)
    factsRow.orientation = .horizontal
    factsRow.distribution = .fillEqually
    factsRow.alignment = .top
    factsRow.spacing = 6

    let rightCol = vStack([ipRow, subField, verdictRow, factsRow], spacing: 7)
    rightCol.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let split = NSStackView(views: [gaugeCard, rightCol])
    split.orientation = .horizontal
    split.alignment = .centerY
    split.spacing = 14
    split.distribution = .fill
    rightCol.widthAnchor.constraint(equalTo: split.widthAnchor, constant: -170).isActive = true
    return split
  }

  private static func buildFactCell(_ item: PaxDiagnosticShareCardModel.FactItem) -> NSView {
    let title = label(item.title, font: PaxTheme.Typography.label(size: 10, weight: .regular), secondary: true)
    title.lineBreakMode = .byTruncatingTail
    let dot = PaxShareDot(color: toneDotColor(item.tone))
    let val = label(item.value, font: PaxTheme.Typography.label(size: 11.5, weight: .medium))
    val.lineBreakMode = .byTruncatingTail
    let valRow = hStack([dot, val], spacing: 4)
    let box = vStack([title, valRow], spacing: 2)
    return PaxShareCardSurface(
      content: box,
      insets: NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8),
      style: .inset,
      radius: 8)
  }

  private static func buildTripletStrip(model: PaxDiagnosticShareCardModel) -> NSView {
    let splitCard = buildTripletCard(model.splitExit)
    let leakCard = buildTripletCard(model.leakGuard)
    let aiCard = buildAICard(title: model.aiTitle, items: model.aiItems)
    let row = NSStackView(views: [splitCard, leakCard, aiCard])
    row.orientation = .horizontal
    row.distribution = .fillEqually
    row.alignment = .top
    row.spacing = 8
    splitCard.heightAnchor.constraint(equalTo: aiCard.heightAnchor).isActive = true
    leakCard.heightAnchor.constraint(equalTo: aiCard.heightAnchor).isActive = true
    return row
  }

  private static func buildTripletCard(_ item: PaxDiagnosticShareCardModel.TripletItem) -> NSView {
    let title = label(item.title, font: PaxTheme.Typography.label(size: 11, weight: .medium), secondary: true)
    title.setContentHuggingPriority(.required, for: .horizontal)
    let badge = PaxToneBadge(item.badge, tone: item.tone)
    badge.compact = true
    badge.setContentHuggingPriority(.required, for: .horizontal)
    let top = hStack([title, NSView(), badge], spacing: 6)

    var contentRows: [NSView] = [top]
    if item.rows.isEmpty {
      let detail = label(
        item.detail, font: PaxTheme.Typography.label(size: 11.5, weight: .regular), secondary: true)
      detail.maximumNumberOfLines = 2
      detail.lineBreakMode = .byTruncatingTail
      contentRows.append(detail)
    } else {
      for row in item.rows.prefix(3) {
        let dot = PaxShareDot(color: toneDotColor(row.tone))
        let name = label(row.name, font: PaxTheme.Typography.label(size: 11, weight: .medium))
        name.setContentHuggingPriority(.required, for: .horizontal)
        let status = label(row.status, font: PaxTheme.Typography.label(size: 10.5, weight: .medium))
        status.textColor = toneTextColor(row.tone)
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        contentRows.append(hStack([dot, name, NSView(), status], spacing: 5))
      }
    }

    return PaxShareCardSurface(
      content: vStack(contentRows, spacing: 5),
      insets: NSEdgeInsets(top: 9, left: 11, bottom: 9, right: 11),
      style: .inset,
      radius: 10)
  }

  private static func buildAICard(
    title: String,
    items: [PaxDiagnosticShareCardModel.AIItem]
  ) -> NSView {
    let heading = label(title, font: PaxTheme.Typography.label(size: 11, weight: .medium), secondary: true)
    let top = hStack([heading, NSView()], spacing: 6)
    top.heightAnchor.constraint(greaterThanOrEqualToConstant: 19).isActive = true
    var rows: [NSView] = [top]
    for item in items.prefix(3) {
      let dot = PaxShareDot(color: toneDotColor(item.tone))
      let name = label(item.name, font: PaxTheme.Typography.label(size: 11, weight: .medium))
      name.setContentHuggingPriority(.required, for: .horizontal)
      let status = label(item.badge, font: PaxTheme.Typography.label(size: 10.5, weight: .medium))
      status.textColor = toneTextColor(item.tone)
      status.alignment = .right
      rows.append(hStack([dot, name, NSView(), status], spacing: 5))
    }
    return PaxShareCardSurface(
      content: vStack(rows, spacing: 5),
      insets: NSEdgeInsets(top: 9, left: 11, bottom: 9, right: 11),
      style: .inset,
      radius: 10)
  }

  private static func buildBillStrip(
    title: String,
    items: [PaxDiagnosticShareCardModel.BillItem]
  ) -> NSView {
    let heading = label(title, font: PaxTheme.Typography.label(size: 11, weight: .medium), secondary: true)
    var rows: [NSView] = [heading]
    for item in items.prefix(3) {
      let name = label(item.title, font: PaxTheme.Typography.label(size: 11.5, weight: .regular))
      name.lineBreakMode = .byTruncatingTail
      var trailing: [NSView] = [name, NSView()]
      if let cap = item.capBadge, !cap.isEmpty {
        let pill = PaxToneBadge(cap, tone: item.tone)
        pill.compact = true
        pill.setContentHuggingPriority(.required, for: .horizontal)
        trailing.append(pill)
      }
      let delta = label(item.deltaText, font: PaxTheme.Typography.metric(size: 11.5, weight: .semibold))
      delta.textColor = toneTextColor(item.tone)
      delta.alignment = .right
      delta.setContentHuggingPriority(.required, for: .horizontal)
      trailing.append(delta)
      rows.append(hStack(trailing, spacing: 6))
    }
    return PaxShareCardSurface(
      content: vStack(rows, spacing: 5),
      insets: NSEdgeInsets(top: 8, left: 11, bottom: 8, right: 11),
      style: .inset,
      radius: 10)
  }

  private static func buildHairline() -> NSView {
    let line = PaxShareHairline()
    line.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return line
  }

  private static func buildFooter(model: PaxDiagnosticShareCardModel) -> NSView {
    var leftItems: [NSView] = []
    if Bundle.main.bundlePath.hasSuffix(".app"), let appIcon = NSApp?.applicationIconImage {
      let iconView = NSImageView(image: appIcon)
      iconView.imageScaling = .scaleProportionallyUpOrDown
      NSLayoutConstraint.activate([
        iconView.widthAnchor.constraint(equalToConstant: 16),
        iconView.heightAnchor.constraint(equalToConstant: 16),
      ])
      leftItems.append(iconView)
    } else if let symbol = NSImage(
      systemSymbolName: "network.badge.shield.half.filled", accessibilityDescription: nil)
    {
      let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
      let iconView = NSImageView(image: symbol.withSymbolConfiguration(cfg) ?? symbol)
      iconView.contentTintColor = PaxTheme.NetworkDiagnostics.summaryAccent
      iconView.setContentHuggingPriority(.required, for: .horizontal)
      leftItems.append(iconView)
    }
    let brand = label(model.footerBrand, font: PaxTheme.Typography.label(size: 10.5, weight: .medium), secondary: true)
    brand.setContentHuggingPriority(.required, for: .horizontal)
    brand.setContentCompressionResistancePriority(.required, for: .horizontal)
    leftItems.append(brand)

    let cmdLabel = label(
      model.footerCommand,
      font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium),
      secondary: true)
    cmdLabel.setContentHuggingPriority(.required, for: .horizontal)
    let cmdPill = PaxShareCardSurface(
      content: cmdLabel,
      insets: NSEdgeInsets(top: 3, left: 7, bottom: 3, right: 7),
      style: .pill,
      radius: 5)
    cmdPill.setContentHuggingPriority(.required, for: .horizontal)

    let urlLabel = label(
      model.footerURL,
      font: PaxTheme.Typography.label(size: 10.5, weight: .semibold))
    urlLabel.textColor = PaxTheme.NetworkDiagnostics.summaryAccent
    urlLabel.setContentHuggingPriority(.required, for: .horizontal)

    return hStack(leftItems + [NSView(), cmdPill, urlLabel], spacing: 7)
  }

  private static func label(
    _ text: String,
    font: NSFont,
    secondary: Bool = false,
    wrapping: Bool = false
  ) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = font
    field.textColor = secondary ? PaxTheme.Color.textSecondary : PaxTheme.Color.text
    field.maximumNumberOfLines = wrapping ? 0 : 1
    field.lineBreakMode = wrapping ? .byWordWrapping : .byTruncatingTail
    if wrapping {
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    return field
  }

  private static func vStack(
    _ views: [NSView],
    spacing: CGFloat,
    alignment: NSLayoutConstraint.Attribute = .leading
  ) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = alignment
    stack.spacing = spacing
    if alignment == .leading {
      for v in views { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }
    return stack
  }

  private static func hStack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = spacing
    return stack
  }

  private static func toneDotColor(_ tone: PaxToneBadge.Tone) -> NSColor {
    switch tone {
    case .success: PaxTheme.Color.healthy
    case .warning: PaxTheme.Color.amberLabel
    case .error: PaxTheme.Color.error
    case .neutral: PaxTheme.Color.textSecondary.withAlphaComponent(0.6)
    }
  }

  private static func toneTextColor(_ tone: PaxToneBadge.Tone) -> NSColor {
    switch tone {
    case .success: PaxTheme.DashboardColor.greenLabel
    case .warning: PaxTheme.Color.amberLabel
    case .error: PaxTheme.DashboardColor.redLabel
    case .neutral: PaxTheme.Color.textSecondary
    }
  }
}

private final class PaxShareDot: NSView {
  private let color: NSColor
  init(color: NSColor) {
    self.color = color
    super.init(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 6),
      heightAnchor.constraint(equalToConstant: 6),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      color.setFill()
      NSBezierPath(ovalIn: bounds).fill()
    }
  }
}

private final class PaxShareAccentBar: NSView {
  private let color: NSColor
  init(color: NSColor) {
    self.color = color
    super.init(frame: .zero)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      color.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
    }
  }
}

private final class PaxShareHairline: NSView {
  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      PaxTheme.DashboardColor.divider.setFill()
      bounds.fill()
    }
  }
}
