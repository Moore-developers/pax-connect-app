import AppKit

/// 概览右下「总流量与去向」卡的时间范围与点击筛选枚举。
public enum PaxTotalTrafficRange: Int, Equatable, Codable, Sendable {
  case today = 0
  case month = 1
}

public enum PaxTotalTrafficFilter: String, Equatable, Codable, Sendable {
  case all
  case proxy
  case direct
  case blocked
}

public struct PaxTotalTrafficModel: Equatable, Codable, Sendable {
  public var totalValue: String
  public var totalUnit: String
  public var uploadValue: String
  public var uploadUnit: String
  public var downloadValue: String
  public var downloadUnit: String
  public var proxyValue: String
  public var proxyUnit: String
  public var proxyPercent: Int
  public var directValue: String
  public var directUnit: String
  public var directPercent: Int
  public var blockedValue: String
  public var blockedUnit: String
  public var blockedPercent: Int
  public var hasData: Bool
  public var range: PaxTotalTrafficRange
  public var activeFilter: PaxTotalTrafficFilter
  public var proxyRunning: Bool
  public var statusHint: String

  public init(
    totalValue: String = "—", totalUnit: String = "",
    uploadValue: String = "—", uploadUnit: String = "",
    downloadValue: String = "—", downloadUnit: String = "",
    proxyValue: String = "—", proxyUnit: String = "", proxyPercent: Int = 0,
    directValue: String = "—", directUnit: String = "", directPercent: Int = 0,
    blockedValue: String = "0", blockedUnit: String = "次", blockedPercent: Int = 0,
    hasData: Bool = false, range: PaxTotalTrafficRange = .today,
    activeFilter: PaxTotalTrafficFilter = .all,
    proxyRunning: Bool = true, statusHint: String = ""
  ) {
    self.totalValue = totalValue
    self.totalUnit = totalUnit
    self.uploadValue = uploadValue
    self.uploadUnit = uploadUnit
    self.downloadValue = downloadValue
    self.downloadUnit = downloadUnit
    self.proxyValue = proxyValue
    self.proxyUnit = proxyUnit
    self.proxyPercent = proxyPercent
    self.directValue = directValue
    self.directUnit = directUnit
    self.directPercent = directPercent
    self.blockedValue = blockedValue
    self.blockedUnit = blockedUnit
    self.blockedPercent = blockedPercent
    self.hasData = hasData
    self.range = range
    self.activeFilter = activeFilter
    self.proxyRunning = proxyRunning
    self.statusHint = statusHint
  }
}

/// 精修 v6「总流量」卡：三段零废白顶栏 + 今日/本月切换 + 代理蓝 / 直连绿 / 阻断红可点击横条。
@MainActor
public final class PaxTotalTrafficCard: PaxCard {
  public struct Copy: Equatable, Sendable {
    public var title = "总流量"
    public var today = "今日"
    public var month = "本月"
    public var proxy = "代理"
    public var direct = "直连"
    public var blocked = "阻断"
    public var clearProxy = "× 仅看代理"
    public var clearDirect = "× 仅看直连"
    public var clearBlocked = "× 仅看阻断"
    public init() {}
  }

  public var onRangeChange: ((PaxTotalTrafficRange) -> Void)?
  public var onFilterSelect: ((PaxTotalTrafficFilter) -> Void)?

  private var copy = Copy()
  private var model = PaxTotalTrafficModel()
  private var hasApplied = false

  private let titleLabel = PaxText.label(
    "总流量", font: PaxTheme.Typography.label(size: 11.5, weight: .medium), secondary: true)
  private let clearChip = PaxCompactButton("", style: .text, target: nil, action: nil)
  private let totalNum = PaxAnimatedMetricLabel(
    font: NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .semibold))

  private let upDownDivider = NSBox()
  private let upSummaryLabel = PaxAnimatedMetricLabel(
    font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold))
  private let dnSummaryLabel = PaxAnimatedMetricLabel(
    font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold))

  private let rangeTabs = PaxTabs(["今日", "本月"], style: .tabs)

  private let proxyColumn: PaxDestinationColumnView
  private let directColumn: PaxDestinationColumnView
  private let blockedColumn: PaxDestinationColumnView
  private let barView = PaxTriSegmentBarView()

  public override var isFlipped: Bool { true }

  public init() {
    let proxyBlue = NSColor.systemBlue
    let directGreen = PaxTheme.DashboardColor.green
    let blockedRed = PaxTheme.DashboardColor.red
    proxyColumn = PaxDestinationColumnView(dotColor: proxyBlue, alignment: .left)
    directColumn = PaxDestinationColumnView(dotColor: directGreen, alignment: .left)
    blockedColumn = PaxDestinationColumnView(dotColor: blockedRed, alignment: .right)
    super.init(insets: NSEdgeInsets(), style: .currentRoute)

    upDownDivider.boxType = .separator
    upDownDivider.alphaValue = 0.55
    clearChip.target = self
    clearChip.action = #selector(handleClearFilter)
    clearChip.isHidden = true

    rangeTabs.onSelect = { [weak self] index in
      let next: PaxTotalTrafficRange = index == 1 ? .month : .today
      self?.onRangeChange?(next)
    }
    proxyColumn.onClick = { [weak self] in self?.toggleFilter(.proxy) }
    directColumn.onClick = { [weak self] in self?.toggleFilter(.direct) }
    blockedColumn.onClick = { [weak self] in self?.toggleFilter(.blocked) }
    barView.onSelect = { [weak self] filter in self?.toggleFilter(filter) }

    for v in [
      titleLabel, clearChip, totalNum, upDownDivider,
      upSummaryLabel, dnSummaryLabel,
      rangeTabs, proxyColumn, directColumn, blockedColumn, barView,
    ] { addSubview(v) }
    setAccessibilityIdentifier("total-traffic-card")
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  private func toggleFilter(_ target: PaxTotalTrafficFilter) {
    let next: PaxTotalTrafficFilter = model.activeFilter == target ? .all : target
    onFilterSelect?(next)
  }

  @objc private func handleClearFilter() {
    onFilterSelect?(.all)
  }

  public func applyCopy(_ copy: Copy) {
    guard self.copy != copy else { return }
    self.copy = copy
    titleLabel.stringValue = copy.title
    rangeTabs.apply(labels: [copy.today, copy.month])
    hasApplied = false
    apply(model)
  }

  public func apply(_ model: PaxTotalTrafficModel) {
    guard !hasApplied || self.model != model else { return }
    let prev = self.model
    let first = !hasApplied
    hasApplied = true
    self.model = model
    if model.statusHint.isEmpty || model.activeFilter != .all {
      titleLabel.stringValue = copy.title
    } else {
      titleLabel.stringValue = "\(copy.title) · \(model.statusHint)"
    }
    let sameRange = !first && prev.range == model.range
    let heroColor =
      model.proxyRunning ? PaxTheme.Color.text : PaxTheme.Color.text.withAlphaComponent(0.75)
    Self.applyMetricWithUnit(
      totalNum, value: model.totalValue, unit: model.totalUnit,
      valueFont: NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .semibold),
      valueColor: heroColor,
      unitFont: NSFont.systemFont(ofSize: 12, weight: .medium),
      animated: sameRange && prev.totalUnit == model.totalUnit)
    rangeTabs.selectedIndex = model.range == .month ? 1 : 0

    applyUpDownSummary(
      upSummaryLabel, arrow: "↑", arrowColor: PaxTheme.DashboardColor.amber,
      value: model.uploadValue, unit: model.uploadUnit,
      animated: sameRange && prev.uploadUnit == model.uploadUnit)
    applyUpDownSummary(
      dnSummaryLabel, arrow: "↓", arrowColor: PaxTheme.DashboardColor.green,
      value: model.downloadValue, unit: model.downloadUnit,
      animated: sameRange && prev.downloadUnit == model.downloadUnit)

    switch model.activeFilter {
    case .all:
      clearChip.isHidden = true
    case .proxy:
      clearChip.title = copy.clearProxy
      clearChip.isHidden = false
    case .direct:
      clearChip.title = copy.clearDirect
      clearChip.isHidden = false
    case .blocked:
      clearChip.title = copy.clearBlocked
      clearChip.isHidden = false
    }

    let pPct = model.hasData ? "\(model.proxyPercent)%" : "—"
    let dPct = model.hasData ? "\(model.directPercent)%" : "—"
    let bPct = model.hasData && model.blockedPercent > 0 ? "\(model.blockedPercent)%" : ""
    proxyColumn.apply(
      kicker: "\(copy.proxy) \(pPct)", value: model.proxyValue, unit: model.proxyUnit,
      animated: sameRange && prev.proxyUnit == model.proxyUnit)
    directColumn.apply(
      kicker: "\(copy.direct) \(dPct)", value: model.directValue, unit: model.directUnit,
      animated: sameRange && prev.directUnit == model.directUnit)
    blockedColumn.apply(
      kicker: bPct.isEmpty ? copy.blocked : "\(copy.blocked) \(bPct)",
      value: model.blockedValue, unit: model.blockedUnit,
      animated: sameRange && prev.blockedUnit == model.blockedUnit)

    barView.apply(
      proxy: model.hasData ? CGFloat(model.proxyPercent) : 0,
      direct: model.hasData ? CGFloat(model.directPercent) : 0,
      blocked: model.hasData ? CGFloat(model.blockedPercent) : 0,
      activeFilter: model.activeFilter,
      standby: !model.proxyRunning)
    needsLayout = true
  }

  fileprivate static func applyMetricWithUnit(
    _ label: PaxAnimatedMetricLabel, value: String, unit: String,
    valueFont: NSFont, valueColor: NSColor, unitFont: NSFont, animated: Bool
  ) {
    func build(_ text: String) -> NSAttributedString {
      let out = NSMutableAttributedString(
        string: text, attributes: [.font: valueFont, .foregroundColor: valueColor])
      if !unit.isEmpty {
        out.append(
          NSAttributedString(
            string: " " + unit,
            attributes: [.font: unitFont, .foregroundColor: PaxTheme.Color.textSecondary]))
      }
      return out
    }
    guard Double(value)?.isFinite == true else {
      label.attributedFormatter = nil
      label.setDisplayNumber(value, animated: false)
      label.attributedStringValue = build(value)
      return
    }
    let decimals: Int
    if let dot = value.firstIndex(of: ".") {
      decimals = value.distance(from: value.index(after: dot), to: value.endIndex)
    } else {
      decimals = 0
    }
    label.attributedFormatter = { num in
      let formatted =
        decimals == 0 ? String(Int(num.rounded())) : String(format: "%.\(decimals)f", num)
      return build(formatted)
    }
    label.setDisplayNumber(value, animated: animated)
  }

  private func applyUpDownSummary(
    _ label: PaxAnimatedMetricLabel, arrow: String, arrowColor: NSColor,
    value: String, unit: String, animated: Bool
  ) {
    guard Double(value)?.isFinite == true else {
      label.attributedFormatter = nil
      label.setDisplayNumber(value, animated: false)
      label.attributedStringValue = Self.makeUpDownAttributed(
        arrow: arrow, arrowColor: arrowColor, number: value, unit: unit)
      return
    }
    let decimals: Int
    if let dot = value.firstIndex(of: ".") {
      decimals = value.distance(from: value.index(after: dot), to: value.endIndex)
    } else {
      decimals = 0
    }
    label.attributedFormatter = { num in
      let formatted =
        decimals == 0 ? String(Int(num.rounded())) : String(format: "%.\(decimals)f", num)
      return Self.makeUpDownAttributed(
        arrow: arrow, arrowColor: arrowColor, number: formatted, unit: unit)
    }
    label.setDisplayNumber(value, animated: animated)
  }

  private static func makeUpDownAttributed(
    arrow: String, arrowColor: NSColor, number: String, unit: String
  ) -> NSAttributedString {
    let result = NSMutableAttributedString()
    result.append(
      NSAttributedString(
        string: arrow + " ",
        attributes: [
          .font: NSFont.systemFont(ofSize: 11.5, weight: .bold),
          .foregroundColor: arrowColor,
        ]))
    result.append(
      NSAttributedString(
        string: number,
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold),
          .foregroundColor: PaxTheme.Color.text,
        ]))
    if !unit.isEmpty {
      result.append(
        NSAttributedString(
          string: " " + unit,
          attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: PaxTheme.Color.textSecondary,
          ]))
    }
    return result
  }

  public override func layout() {
    super.layout()
    let padX: CGFloat = 16
    let padTop: CGFloat = 11
    let padBottom: CGFloat = 12
    let innerW = max(1, bounds.width - padX * 2)

    let titleSize = titleLabel.intrinsicContentSize
    titleLabel.frame = NSRect(x: padX, y: padTop, width: ceil(titleSize.width) + 4, height: titleSize.height)
    if !clearChip.isHidden {
      let cs = clearChip.intrinsicContentSize
      clearChip.frame = NSRect(
        x: titleLabel.frame.maxX + 4, y: padTop - 2, width: ceil(cs.width) + 2, height: cs.height)
    }

    let tabsSize = rangeTabs.intrinsicContentSize
    rangeTabs.frame = NSRect(
      x: bounds.width - padX - tabsSize.width, y: padTop, width: tabsSize.width,
      height: tabsSize.height)

    let numSize = totalNum.intrinsicContentSize
    let numY = titleLabel.frame.maxY + 2
    totalNum.frame = NSRect(x: padX, y: numY, width: ceil(numSize.width) + 2, height: numSize.height)

    // 中段累计上传 / 下载（单行 CoreText 统一基线，120Hz 平滑滚数）
    let midLeft = totalNum.frame.maxX + 14
    let midRight = rangeTabs.frame.minX - 10
    let midW = midRight - midLeft
    let showUpDown = midW >= 104
    upDownDivider.isHidden = !showUpDown
    upSummaryLabel.isHidden = !showUpDown
    dnSummaryLabel.isHidden = !showUpDown
    if showUpDown {
      upDownDivider.frame = NSRect(x: midLeft, y: numY + 4, width: 1, height: 24)
      let upSize = upSummaryLabel.intrinsicContentSize
      let dnSize = dnSummaryLabel.intrinsicContentSize
      let rowH = ceil(max(upSize.height, dnSize.height))
      let rowY = round(numY + (numSize.height - rowH) / 2)
      let availX = midLeft + 8
      let availW = max(1, midRight - availX)
      let upW = ceil(upSize.width) + 2
      let dnW = ceil(dnSize.width) + 2
      let pairGap: CGFloat = 14
      let totalW = upW + pairGap + dnW
      var x = round(availX + max(0, (availW - totalW) / 2))
      upSummaryLabel.frame = NSRect(x: x, y: rowY, width: upW, height: rowH)
      x += upW + pairGap
      dnSummaryLabel.frame = NSRect(x: x, y: rowY, width: dnW, height: rowH)
    }

    // 底部 10pt 三段横条 + 上方三列（左代理、中直连与上方 ↑/↓ 同轴、右阻断）
    let barH: CGFloat = 10
    let barY = bounds.height - padBottom - barH
    barView.frame = NSRect(x: padX, y: barY, width: innerW, height: barH)

    let colH: CGFloat = 33
    let colY = barY - 6 - colH
    let col3W = min(96, innerW * 0.28)
    let col2W = min(116, innerW * 0.32)
    let col2X = round(padX + innerW * 0.42)
    let col1W = max(1, col2X - padX - 8)
    proxyColumn.frame = NSRect(x: padX, y: colY, width: col1W, height: colH)
    directColumn.frame = NSRect(x: col2X, y: colY, width: col2W, height: colH)
    blockedColumn.frame = NSRect(x: bounds.width - padX - col3W, y: colY, width: col3W, height: colH)
  }
}

@MainActor
private final class PaxDestinationColumnView: NSView {
  enum Align { case left, right }
  var onClick: (() -> Void)?
  private let align: Align
  private let dot = NSView()
  private let kicker = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11, weight: .medium), secondary: true)
  private let value = PaxAnimatedMetricLabel(
    font: NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold))
  private var lastValueText = ""
  private var lastUnitText = ""

  override var isFlipped: Bool { true }

  init(dotColor: NSColor, alignment: Align) {
    self.align = alignment
    super.init(frame: .zero)
    wantsLayer = true
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3
    dot.layer?.backgroundColor = dotColor.cgColor
    for v in [dot, kicker, value] { addSubview(v) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(kicker text: String, value val: String, unit u: String, animated: Bool = false) {
    if kicker.stringValue == text && lastValueText == val && lastUnitText == u {
      return
    }
    kicker.stringValue = text
    lastValueText = val
    lastUnitText = u
    PaxTotalTrafficCard.applyMetricWithUnit(
      value, value: val, unit: u,
      valueFont: NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold),
      valueColor: PaxTheme.Color.text,
      unitFont: NSFont.systemFont(ofSize: 10.5, weight: .medium),
      animated: animated)
    needsLayout = true
  }

  override func mouseUp(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt) { onClick?() }
  }

  override func layout() {
    super.layout()
    let ks = kicker.intrinsicContentSize
    let vs = value.intrinsicContentSize
    let kw = ceil(ks.width) + 4
    let vw = ceil(vs.width) + 2
    let vh = ceil(vs.height)
    if align == .left {
      dot.frame = NSRect(x: 0, y: 4, width: 6, height: 6)
      kicker.frame = NSRect(x: 11, y: 0, width: min(kw, max(1, bounds.width - 11)), height: 14)
      value.frame = NSRect(x: 0, y: 14, width: vw, height: vh)
    } else {
      let topW = 6 + 5 + kw
      let topX = max(0, bounds.width - topW)
      dot.frame = NSRect(x: topX, y: 4, width: 6, height: 6)
      kicker.frame = NSRect(x: topX + 11, y: 0, width: kw, height: 14)
      let botX = max(0, bounds.width - vw)
      value.frame = NSRect(x: botX, y: 14, width: vw, height: vh)
    }
  }
}
