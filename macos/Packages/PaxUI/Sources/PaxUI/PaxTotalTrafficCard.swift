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
  private let totalNum = PaxText.label(
    "—", font: NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .semibold))
  private let totalUnit = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 12, weight: .medium), secondary: true)

  private let upDownDivider = NSBox()
  private let upDownLabel = PaxText.label("", font: PaxTheme.Dashboard.readoutFont(size: 11.5))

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
    upDownLabel.alignment = .center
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
      titleLabel, clearChip, totalNum, totalUnit, upDownDivider, upDownLabel,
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
    hasApplied = true
    self.model = model
    if model.statusHint.isEmpty || model.activeFilter != .all {
      titleLabel.stringValue = copy.title
    } else {
      titleLabel.stringValue = "\(copy.title) · \(model.statusHint)"
    }
    totalNum.stringValue = model.totalValue
    totalNum.textColor =
      model.proxyRunning ? PaxTheme.Color.text : PaxTheme.Color.text.withAlphaComponent(0.75)
    totalUnit.stringValue = model.totalUnit
    rangeTabs.selectedIndex = model.range == .month ? 1 : 0

    let upDown = NSMutableAttributedString()
    let centerPara = NSMutableParagraphStyle()
    centerPara.alignment = .center
    let valFont = PaxTheme.Dashboard.readoutFont(size: 11.5, bold: true)
    let unitFont = PaxTheme.Dashboard.readoutFont(size: 10.5)
    let arrowFont = PaxTheme.Typography.label(size: 11.5, weight: .bold)
    upDown.append(NSAttributedString(
      string: "↑ ", attributes: [.font: arrowFont, .foregroundColor: PaxTheme.DashboardColor.amber]))
    upDown.append(NSAttributedString(
      string: model.uploadValue, attributes: [.font: valFont, .foregroundColor: PaxTheme.Color.text]))
    if !model.uploadUnit.isEmpty {
      upDown.append(NSAttributedString(
        string: " " + model.uploadUnit,
        attributes: [.font: unitFont, .foregroundColor: PaxTheme.Color.textSecondary]))
    }
    upDown.append(NSAttributedString(string: "   ", attributes: [.font: valFont]))
    upDown.append(NSAttributedString(
      string: "↓ ", attributes: [.font: arrowFont, .foregroundColor: PaxTheme.DashboardColor.green]))
    upDown.append(NSAttributedString(
      string: model.downloadValue, attributes: [.font: valFont, .foregroundColor: PaxTheme.Color.text]))
    if !model.downloadUnit.isEmpty {
      upDown.append(NSAttributedString(
        string: " " + model.downloadUnit,
        attributes: [.font: unitFont, .foregroundColor: PaxTheme.Color.textSecondary]))
    }
    upDown.addAttribute(
      .paragraphStyle, value: centerPara, range: NSRange(location: 0, length: upDown.length))
    upDownLabel.attributedStringValue = upDown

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
      kicker: "\(copy.proxy) \(pPct)", value: model.proxyValue, unit: model.proxyUnit)
    directColumn.apply(
      kicker: "\(copy.direct) \(dPct)", value: model.directValue, unit: model.directUnit)
    blockedColumn.apply(
      kicker: bPct.isEmpty ? copy.blocked : "\(copy.blocked) \(bPct)",
      value: model.blockedValue, unit: model.blockedUnit)

    barView.apply(
      proxy: model.hasData ? CGFloat(model.proxyPercent) : 0,
      direct: model.hasData ? CGFloat(model.directPercent) : 0,
      blocked: model.hasData ? CGFloat(model.blockedPercent) : 0,
      activeFilter: model.activeFilter,
      standby: !model.proxyRunning)
    needsLayout = true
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
    let unitSize = totalUnit.intrinsicContentSize
    let numY = titleLabel.frame.maxY + 2
    totalNum.frame = NSRect(x: padX, y: numY, width: ceil(numSize.width) + 2, height: numSize.height)
    totalUnit.frame = NSRect(
      x: totalNum.frame.maxX + 1, y: totalNum.frame.maxY - unitSize.height - 3,
      width: ceil(unitSize.width) + 4, height: unitSize.height)

    // 中段累计上传 / 下载（1:1 严格水平居中，与下方直连列共轴）
    let midLeft = totalUnit.frame.maxX + 14
    let midRight = rangeTabs.frame.minX - 10
    let midW = midRight - midLeft
    let showUpDown = midW >= 104
    upDownDivider.isHidden = !showUpDown
    upDownLabel.isHidden = !showUpDown
    if showUpDown {
      upDownDivider.frame = NSRect(x: midLeft, y: numY + 4, width: 1, height: 24)
      let rowY = round(numY + (numSize.height - 16) / 2)
      let availX = midLeft + 8
      let availW = max(1, midRight - availX)
      let labelW = min(availW, ceil(upDownLabel.intrinsicContentSize.width) + 6)
      let centeredX = round(availX + (availW - labelW) / 2)
      upDownLabel.frame = NSRect(x: centeredX, y: rowY, width: labelW, height: 16)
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
  private let value = PaxText.label(
    "", font: NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold))
  private let unit = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 10.5, weight: .medium), secondary: true)

  override var isFlipped: Bool { true }

  init(dotColor: NSColor, alignment: Align) {
    self.align = alignment
    super.init(frame: .zero)
    wantsLayer = true
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3
    dot.layer?.backgroundColor = dotColor.cgColor
    for v in [dot, kicker, value, unit] { addSubview(v) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(kicker text: String, value val: String, unit u: String) {
    if kicker.stringValue == text && value.stringValue == val && unit.stringValue == u {
      return
    }
    kicker.stringValue = text
    value.stringValue = val
    unit.stringValue = u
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
    let us = unit.intrinsicContentSize
    let kw = ceil(ks.width) + 4
    let vw = ceil(vs.width) + 3
    let uw = ceil(us.width) + 4
    if align == .left {
      dot.frame = NSRect(x: 0, y: 4, width: 6, height: 6)
      kicker.frame = NSRect(x: 11, y: 0, width: min(kw, max(1, bounds.width - 11)), height: 14)
      value.frame = NSRect(x: 0, y: 15, width: vw, height: 17)
      unit.frame = NSRect(x: value.frame.maxX + 1, y: 17.5, width: uw, height: 14)
    } else {
      let topW = 6 + 5 + kw
      let topX = max(0, bounds.width - topW)
      dot.frame = NSRect(x: topX, y: 4, width: 6, height: 6)
      kicker.frame = NSRect(x: topX + 11, y: 0, width: kw, height: 14)
      let botW = vw + 1 + uw
      let botX = max(0, bounds.width - botW)
      value.frame = NSRect(x: botX, y: 15, width: vw, height: 17)
      unit.frame = NSRect(x: value.frame.maxX + 1, y: 17.5, width: uw, height: 14)
    }
  }
}

@MainActor
private final class PaxTriSegmentBarView: NSView {
  var onSelect: ((PaxTotalTrafficFilter) -> Void)?
  private var proxy: CGFloat = 0
  private var direct: CGFloat = 0
  private var blocked: CGFloat = 0
  private var activeFilter: PaxTotalTrafficFilter = .all
  private var standby = false
  private var proxyRect = NSRect.zero
  private var directRect = NSRect.zero
  private var blockedRect = NSRect.zero

  override var isFlipped: Bool { true }

  func apply(
    proxy: CGFloat, direct: CGFloat, blocked: CGFloat, activeFilter: PaxTotalTrafficFilter,
    standby: Bool = false
  ) {
    if self.proxy == proxy && self.direct == direct && self.blocked == blocked
      && self.activeFilter == activeFilter && self.standby == standby
    {
      return
    }
    self.proxy = proxy
    self.direct = direct
    self.blocked = blocked
    self.activeFilter = activeFilter
    self.standby = standby
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    if proxyRect.contains(pt) { onSelect?(.proxy) }
    else if directRect.contains(pt) { onSelect?(.direct) }
    else if blockedRect.contains(pt) { onSelect?(.blocked) }
  }

  override func draw(_ dirtyRect: NSRect) {
    let h = bounds.height
    let w = bounds.width
    let radius = h / 2
    let total = proxy + direct + blocked
    if total <= 0 {
      PaxTheme.Color.cardBorder.withAlphaComponent(0.6).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
      proxyRect = .zero
      directRect = .zero
      blockedRect = .zero
      return
    }
    let gap: CGFloat = 3
    let showBlocked = blocked > 0
    let activeSegments = (proxy > 0 ? 1 : 0) + (direct > 0 ? 1 : 0) + (showBlocked ? 1 : 0)
    let avail = max(1, w - CGFloat(max(0, activeSegments - 1)) * gap)

    var bW: CGFloat = showBlocked ? max(12, avail * (blocked / total)) : 0
    let rem = max(0, avail - bW)
    let pdTotal = max(0.001, proxy + direct)
    let pW = proxy > 0 ? rem * (proxy / pdTotal) : 0
    let dW = direct > 0 ? max(0, rem - pW) : 0
    if pW == 0 && dW == 0 { bW = avail }

    var x: CGFloat = 0
    proxyRect = .zero
    directRect = .zero
    blockedRect = .zero

    func drawSeg(_ segW: CGFloat, color: NSColor, filter: PaxTotalTrafficFilter) -> NSRect {
      guard segW > 0 else { return .zero }
      let rect = NSRect(x: x, y: 0, width: segW, height: h)
      let dimmed = activeFilter != .all && activeFilter != filter
      let alpha: CGFloat = dimmed ? 0.22 : (standby && activeFilter == .all ? 0.55 : 1.0)
      color.withAlphaComponent(alpha).setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      x += segW + gap
      return rect
    }

    proxyRect = drawSeg(pW, color: .systemBlue, filter: .proxy)
    directRect = drawSeg(dW, color: PaxTheme.DashboardColor.green, filter: .direct)
    blockedRect = drawSeg(bW, color: PaxTheme.DashboardColor.red, filter: .blocked)
  }
}
