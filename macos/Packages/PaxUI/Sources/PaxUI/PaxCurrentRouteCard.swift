import AppKit

/// 概览「当前线路」卡：三列仪表带 + 平滑 RTT 趋势。
public struct PaxCurrentRouteModel: Equatable, Codable, Sendable {
  public var name: String
  public var badge: String
  public var tags: [String]
  public var exitIP: String?
  public var exitRegion: String?
  public var exitRegionTooltip: String?
  public var measurementTime: String?
  public var rtt: Double?
  /// 无延迟数字时显示在数字下方的原因。
  public var note: String
  /// 「较上次测量」的变化文本，如「↓ 4 ms」；nil 显示缺测。
  public var delta: String?
  public var series = PaxTimeSeries(
    domain: .init(start: .distantPast, end: .distantPast), points: [], axis: .samples)
  public var pinKey: String?
  public var axis: [String]
  public var trendEmpty: String
  public var firstMeasurement = false
  public var avgMs: Int? = nil
  public var jitterMs: Int? = nil
  public var activeConnections: UInt64? = nil
  public var activeConnectionsKnown = false
  public var liveMonitoring = false
  public var shieldLabel = ""
  public var shieldTone: PaxShieldStatusModel.Tone = .inactive
  public var shieldStatus = PaxShieldStatusModel()

  public init(
    name: String = "", badge: String = "当前线路", tags: [String] = [], rtt: Double? = nil,
    note: String = "", delta: String? = nil, axis: [String] = [],
    trendEmpty: String = ""
  ) {
    self.name = name
    self.badge = badge
    self.tags = tags
    self.rtt = rtt
    self.note = note
    self.delta = delta
    self.axis = axis
    self.trendEmpty = trendEmpty
  }
}

@MainActor
public final class PaxCurrentRouteCard: PaxCard {
  public struct Copy {
    public var noSelection = "未选择线路", comparison = "较上次", latencyTitle = "响应延迟"
    public var latencyCopy = PaxTimeSeriesCopy()
    public var protocolLabel = "协议", exitLabel = "上次测得出口", measuredPrefix = "测量时间 "
    public var region = "出口地区", switchRoute = "切换线路"
    public var avgJitterLabel = "均值 / 抖动", activeConnLabel = "活跃连接", connUnit = "条并发"
    public var standbyMeasuredPrefix = "上次测速 ", standbyConnLabel = "未接管"
    public init() {}
  }

  public var onSwitch: (() -> Void)?
  public var onShieldTap: (() -> Void)?
  public var onEnableProxy: (() -> Void)?
  public var onOpenSettings: (() -> Void)?

  private var copy = Copy()
  private var model = PaxCurrentRouteModel()
  private var hasApplied = false
  private var lastTrendColor: NSColor?
  private var lastTrendTitle: String?

  private let title = PaxText.label("", font: PaxTheme.Typography.label(size: 13.5, weight: .semibold))
  private let statusDot = NSView()
  private let statusLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5, weight: .medium), secondary: true)
  private let link = PaxCompactButton("", style: .text, target: nil, action: nil)

  // Col 1: 主延迟与变化
  private let number = PaxText.label(
    "", font: NSFont.monospacedDigitSystemFont(ofSize: 36, weight: .semibold))
  private let unit = PaxText.label(
    "ms", font: PaxTheme.Typography.label(size: 13, weight: .medium), secondary: true)
  private let sublineLabel = PaxText.label("", font: PaxTheme.Typography.label(size: 11))
  private let note = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  // Col 2: 中间瑞士仪表带（均值/抖动 + 活跃连接）
  private let leftHairline = NSBox()
  private let rightHairline = NSBox()
  private let avgKey = PaxText.label(
    "均值 / 抖动", font: PaxTheme.Typography.label(size: 10.5, weight: .medium), secondary: true)
  private let avgVal = PaxText.label("—", font: PaxTheme.Dashboard.readoutFont(size: 12.5, bold: true))
  private let connKey = PaxText.label(
    "活跃连接", font: PaxTheme.Typography.label(size: 10.5, weight: .medium), secondary: true)
  private let connVal = PaxText.label("—", font: PaxTheme.Dashboard.readoutFont(size: 12.5, bold: true))

  // Col 3: 右侧紧凑两行（出口地区+IP / 协议+单色防漏微标）
  private let exitRow = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .medium))
  private let protoLabel = PaxText.label(
    "", font: PaxTheme.Dashboard.readoutFont(size: 10.5), secondary: true)
  private let shieldBadge = PaxShieldMicroBadge()

  // 底部平滑 RTT 曲线 + 右侧 Y 轴微刻度（无硬水平分隔线）
  private let trend = PaxTimeSeriesChart(
    series: .init(
      domain: .init(start: .distantPast, end: .distantPast), points: [], axis: .samples),
    style: .latency(), density: .compact)
  private let maxAxisLabel = PaxText.label(
    "", font: PaxTheme.Dashboard.readoutFont(size: 10), secondary: true)
  private let minAxisLabel = PaxText.label(
    "", font: PaxTheme.Dashboard.readoutFont(size: 10), secondary: true)
  private let emptySurface = NSView()
  private let emptyIcon = PaxIcon.view("waveform.path.ecg", size: 20)
  private let chartEmpty = PaxText.label("", secondary: true)

  public override var isFlipped: Bool { true }

  public init(tooltip: PaxChartTooltipCoordinator? = nil) {
    super.init(insets: NSEdgeInsets(), style: .currentRoute)
    statusDot.wantsLayer = true
    statusDot.layer?.cornerRadius = 3
    statusDot.layer?.backgroundColor = PaxTheme.DashboardColor.green.cgColor

    for sep in [leftHairline, rightHairline] {
      sep.boxType = .separator
      sep.alphaValue = 0.38
    }
    exitRow.alignment = .right
    protoLabel.alignment = .right
    maxAxisLabel.alignment = .right
    minAxisLabel.alignment = .right
    maxAxisLabel.textColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.75)
    minAxisLabel.textColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.75)

    shieldBadge.onPrimaryAction = { [weak self] tone in
      if tone == .inactive { self?.onEnableProxy?() } else { self?.onShieldTap?() }
    }
    shieldBadge.onOpenSettings = { [weak self] in self?.onOpenSettings?() }

    emptySurface.wantsLayer = true
    emptySurface.layer?.cornerRadius = 12
    emptySurface.layer?.backgroundColor = PaxTheme.Routes.canvas.cgColor
    emptyIcon.contentTintColor = PaxTheme.Color.textSecondary
    chartEmpty.alignment = .center

    trend.tooltipCoordinator = tooltip
    trend.fadesAreaFill = true
    trend.setAccessibilityIdentifier("route-quality-trend")

    link.target = self
    link.action = #selector(open)

    for view in [
      title, statusDot, statusLabel, link, number, unit, sublineLabel, note,
      leftHairline, rightHairline, avgKey, avgVal, connKey, connVal,
      exitRow, protoLabel, shieldBadge,
      emptySurface, emptyIcon, chartEmpty, trend, maxAxisLabel, minAxisLabel,
    ] { addSubview(view) }
    addSubview(note, positioned: .above, relativeTo: emptySurface)

    number.setAccessibilityIdentifier("route-quality-rtt")
    title.setAccessibilityIdentifier("route-quality-name")
    setAccessibilityIdentifier("current-route-card")
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  @objc private func open() { onSwitch?() }

  public func applyCopy(_ copy: Copy) {
    self.copy = copy
    hasApplied = false
    lastTrendTitle = nil
    apply(model)
  }

  public func apply(_ model: PaxCurrentRouteModel) {
    guard !hasApplied || self.model != model else { return }
    hasApplied = true
    self.model = model
    let noRoute = model.name.isEmpty
    title.stringValue = noRoute ? copy.noSelection : model.name
    title.toolTip = title.stringValue
    link.title = copy.switchRoute

    statusDot.isHidden = noRoute
    statusLabel.isHidden = noRoute
    statusLabel.stringValue = model.badge
    statusDot.layer?.backgroundColor =
      (model.liveMonitoring ? PaxTheme.DashboardColor.green : PaxTheme.Color.textSecondary).cgColor

    number.stringValue = model.rtt.map { String(Int($0.rounded())) } ?? "—"
    let liveColor = model.rtt.map(PaxRTTColor.solid) ?? .secondaryLabelColor
    let slateColor = PaxTheme.Color.textSecondary
    let rttColor = model.liveMonitoring ? liveColor : slateColor
    number.textColor = rttColor
    number.isHidden = noRoute
    unit.isHidden = noRoute || model.rtt == nil

    let sub = NSMutableAttributedString()
    if model.liveMonitoring {
      if let d = model.delta, !d.isEmpty {
        let deltaColor =
          d.hasPrefix("↓") ? PaxTheme.DashboardColor.greenLabel : PaxTheme.Color.amberLabel
        sub.append(NSAttributedString(
          string: d,
          attributes: [
            .font: PaxTheme.Dashboard.readoutFont(size: 11, bold: true),
            .foregroundColor: deltaColor,
          ]))
      }
      if let t = model.measurementTime, !t.isEmpty {
        let prefix = sub.length > 0 ? " · " : ""
        sub.append(NSAttributedString(
          string: prefix + t,
          attributes: [
            .font: PaxTheme.Typography.label(size: 11, weight: .regular),
            .foregroundColor: PaxTheme.Color.textSecondary,
          ]))
      }
    } else if let t = model.measurementTime, !t.isEmpty {
      sub.append(NSAttributedString(
        string: copy.standbyMeasuredPrefix + t,
        attributes: [
          .font: PaxTheme.Typography.label(size: 11, weight: .regular),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ]))
    }
    sublineLabel.attributedStringValue = sub
    sublineLabel.isHidden = noRoute || sub.length == 0

    note.stringValue = model.note
    note.isHidden = model.note.isEmpty
    note.alignment = noRoute ? .center : .left

    // Col 2: 均值 / 抖动 + 活跃连接
    avgKey.stringValue = copy.avgJitterLabel
    if let avg = model.avgMs {
      let attr = NSMutableAttributedString()
      let numFont = PaxTheme.Dashboard.readoutFont(size: 13, bold: true)
      let unitFont = PaxTheme.Dashboard.readoutFont(size: 11.5)
      attr.append(NSAttributedString(
        string: "\(avg)", attributes: [.font: numFont, .foregroundColor: PaxTheme.Color.text]))
      attr.append(NSAttributedString(
        string: " ms", attributes: [.font: unitFont, .foregroundColor: PaxTheme.Color.textSecondary]))
      if let jitter = model.jitterMs {
        attr.append(NSAttributedString(
          string: " · ",
          attributes: [.font: unitFont, .foregroundColor: PaxTheme.Color.textSecondary.withAlphaComponent(0.7)]))
        attr.append(NSAttributedString(
          string: "±\(jitter)", attributes: [.font: numFont, .foregroundColor: PaxTheme.Color.text]))
      }
      avgVal.attributedStringValue = attr
    } else {
      avgVal.stringValue = "—"
    }
    connKey.stringValue = copy.activeConnLabel
    if !model.liveMonitoring {
      connVal.attributedStringValue = NSAttributedString(
        string: copy.standbyConnLabel,
        attributes: [
          .font: PaxTheme.Typography.label(size: 12, weight: .medium),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ])
    } else if model.activeConnectionsKnown, let conn = model.activeConnections {
      let attr = NSMutableAttributedString()
      attr.append(NSAttributedString(
        string: "\(conn)",
        attributes: [
          .font: PaxTheme.Dashboard.readoutFont(size: 13, bold: true),
          .foregroundColor: PaxTheme.Color.text,
        ]))
      attr.append(NSAttributedString(
        string: " \(copy.connUnit)",
        attributes: [
          .font: PaxTheme.Typography.label(size: 11.5, weight: .regular),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ]))
      connVal.attributedStringValue = attr
    } else {
      connVal.stringValue = "—"
    }

    // Col 3: 出口 + 协议 + 防漏微标
    let exitAttr = NSMutableAttributedString()
    if let region = model.exitRegion, !region.isEmpty {
      exitAttr.append(NSAttributedString(
        string: region,
        attributes: [
          .font: PaxTheme.Typography.label(size: 12, weight: .medium),
          .foregroundColor: PaxTheme.Color.text,
        ]))
    }
    if let ip = model.exitIP, !ip.isEmpty {
      let sep = exitAttr.length > 0 ? " " : ""
      exitAttr.append(NSAttributedString(
        string: sep + ip,
        attributes: [
          .font: PaxTheme.Dashboard.readoutFont(size: 11.5),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ]))
    }
    if exitAttr.length == 0 {
      exitRow.stringValue = "—"
    } else {
      exitRow.attributedStringValue = exitAttr
    }
    let tipParts = [model.exitRegionTooltip ?? model.exitRegion, model.exitIP]
      .compactMap { $0 }.filter { !$0.isEmpty }
    exitRow.toolTip = tipParts.joined(separator: " · ")

    let hasShield = !noRoute && !model.shieldLabel.isEmpty
    let protoText = model.tags.first ?? "—"
    protoLabel.stringValue = hasShield ? "\(protoText) ·" : protoText
    shieldBadge.isHidden = !hasShield
    shieldBadge.apply(label: model.shieldLabel, tone: model.shieldTone, status: model.shieldStatus)

    for v in [
      leftHairline, rightHairline, avgKey, avgVal, connKey, connVal, exitRow, protoLabel,
    ] { v.isHidden = noRoute }

    // 曲线与 Y 轴微刻度
    let trendColor = model.rtt != nil ? rttColor : PaxTheme.CurrentRoute.muted
    if lastTrendColor != trendColor || lastTrendTitle != copy.latencyTitle {
      lastTrendColor = trendColor
      lastTrendTitle = copy.latencyTitle
      var style = PaxTimeSeriesStyle.latency(title: copy.latencyTitle, color: trendColor)
      style.copy = copy.latencyCopy
      trend.style = style
    }
    trend.showsLiveEndpoint = model.liveMonitoring
    trend.pinKey = model.pinKey
    trend.series = model.series
    let hasTrend = !model.series.points.isEmpty
    trend.isHidden = !hasTrend
    emptySurface.isHidden = hasTrend
    emptyIcon.isHidden = hasTrend
    chartEmpty.isHidden = hasTrend
    chartEmpty.stringValue = model.trendEmpty
    chartEmpty.font =
      noRoute
      ? PaxTheme.Typography.label(size: 15, weight: .semibold) : PaxTheme.Typography.caption()
    chartEmpty.textColor = noRoute ? PaxTheme.Color.text : PaxTheme.Color.textSecondary

    let validVals = model.series.points.compactMap(\.value)
    if hasTrend, let hi = validVals.max(), let lo = validVals.min() {
      maxAxisLabel.stringValue = "\(Int(hi.rounded())) ms"
      minAxisLabel.stringValue = "\(Int(lo.rounded())) ms"
      maxAxisLabel.isHidden = false
      minAxisLabel.isHidden = hi == lo
    } else {
      maxAxisLabel.isHidden = true
      minAxisLabel.isHidden = true
    }
    needsLayout = true
  }

  public override func layout() {
    super.layout()
    let padX: CGFloat = 18
    let padTop: CGFloat = 14
    let padBottom: CGFloat = 10
    let w = max(1, bounds.width - padX * 2)

    // 页头（切换线路按标题中线严格垂直居中）
    link.frame.size = link.intrinsicContentSize
    let statusSize = statusLabel.intrinsicContentSize
    let statusReserved: CGFloat = statusLabel.isHidden ? 0 : (16 + statusSize.width + 4)
    let titleSize = title.intrinsicContentSize
    let maxTitleW = max(1, bounds.width - padX * 2 - link.frame.width - statusReserved - 10)
    title.frame = NSRect(x: padX, y: padTop, width: min(titleSize.width + 2, maxTitleW), height: 18)
    link.frame.origin = NSPoint(
      x: bounds.width - padX - link.frame.width,
      y: round(title.frame.midY - link.frame.height / 2))
    statusDot.frame = NSRect(x: title.frame.maxX + 8, y: round(title.frame.midY - 3), width: 6, height: 6)
    statusLabel.frame = NSRect(
      x: statusDot.frame.maxX + 5, y: round(title.frame.midY - 8), width: statusSize.width + 4, height: 16)

    if model.name.isEmpty {
      let emptyTop = padTop + 28
      emptySurface.frame = NSRect(
        x: padX, y: emptyTop, width: w, height: max(1, bounds.height - emptyTop - padBottom))
      let mid = emptySurface.frame.midY
      emptyIcon.frame = NSRect(x: emptySurface.frame.midX - 15, y: mid - 32, width: 30, height: 30)
      chartEmpty.frame = NSRect(x: padX + 12, y: mid + 2, width: w - 24, height: 20)
      note.frame = NSRect(x: padX + 12, y: mid + 24, width: w - 24, height: 18)
      return
    }

    // 三列瑞士仪表带（三列视觉基线齐平）
    let stripY = padTop + 28
    let stripH: CGFloat = 56
    let numSize = number.intrinsicContentSize
    let unitSize = unit.intrinsicContentSize
    number.frame = NSRect(x: padX, y: stripY + 2, width: min(numSize.width + 2, 96), height: 36)
    unit.frame = NSRect(
      x: number.frame.maxX + 3, y: number.frame.maxY - unitSize.height - 3,
      width: unitSize.width + 2, height: unitSize.height)

    var subMaxX = unit.frame.maxX
    if !sublineLabel.isHidden {
      let ss = sublineLabel.intrinsicContentSize
      sublineLabel.frame = NSRect(
        x: padX, y: number.frame.maxY + 4, width: ss.width + 4, height: 15)
      subMaxX = max(subMaxX, sublineLabel.frame.maxX)
    }

    // 右列宽按内容自适应
    let exitSize = exitRow.intrinsicContentSize
    let protoSize = protoLabel.intrinsicContentSize
    let shieldSize = shieldBadge.isHidden ? .zero : shieldBadge.intrinsicContentSize
    let protoRowW = protoSize.width + (shieldBadge.isHidden ? 0 : (4 + shieldSize.width))
    let rightColW = min(w * 0.46, max(exitSize.width + 4, protoRowW + 4))
    let rightX = bounds.width - padX - rightColW
    exitRow.frame = NSRect(x: rightX, y: stripY + 13, width: rightColW, height: 17)
    let pRowY = exitRow.frame.maxY + 5
    if !shieldBadge.isHidden {
      shieldBadge.frame = NSRect(
        x: bounds.width - padX - shieldSize.width, y: pRowY - 3, width: shieldSize.width, height: 22)
      protoLabel.frame = NSRect(
        x: rightX, y: pRowY + 1, width: max(1, shieldBadge.frame.minX - rightX - 4), height: 15)
    } else {
      protoLabel.frame = NSRect(x: rightX, y: pRowY + 1, width: rightColW, height: 15)
    }

    // 中列（均值/抖动 + 活跃连接）：夹在左列与右列之间，左留 16pt 安全间距
    let leftColEnd = subMaxX + 16
    let midX = leftColEnd
    let midW = rightX - 14 - midX
    let showMid = midW >= 120
    for v in [leftHairline, rightHairline, avgKey, avgVal, connKey, connVal] {
      v.isHidden = !showMid
    }
    if showMid {
      leftHairline.frame = NSRect(x: midX, y: stripY + 8, width: 1, height: 38)
      rightHairline.frame = NSRect(x: rightX - 14, y: stripY + 8, width: 1, height: 38)
      let innerMidX = midX + 14
      let innerMidW = max(1, (rightX - 14) - innerMidX - 10)
      let halfW = innerMidW * 0.56
      avgKey.frame = NSRect(x: innerMidX, y: stripY + 13, width: halfW, height: 14)
      avgVal.frame = NSRect(x: innerMidX, y: avgKey.frame.maxY + 5, width: halfW + 4, height: 18)
      let cX = innerMidX + halfW + 6
      let cW = max(1, innerMidW - halfW - 6)
      connKey.frame = NSRect(x: cX, y: stripY + 13, width: cW, height: 14)
      connVal.frame = NSRect(x: cX, y: connKey.frame.maxY + 5, width: cW + 4, height: 18)
    }

    // 底部满宽平滑 RTT 曲线：顶部 18pt 与底部 16pt 呼吸槽容纳刻度，末点与刻度永不碰撞
    let chartY = stripY + stripH + 6
    let chartH = max(1, bounds.height - padBottom - chartY)
    let axisW: CGFloat = 52
    trend.frame = NSRect(x: padX, y: chartY, width: w, height: chartH)
    maxAxisLabel.frame = NSRect(x: bounds.width - padX - axisW, y: chartY + 1, width: axisW, height: 13)
    minAxisLabel.frame = NSRect(
      x: bounds.width - padX - axisW, y: trend.frame.maxY - 13, width: axisW, height: 13)

    emptySurface.frame = trend.frame
    emptyIcon.frame = NSRect(
      x: emptySurface.frame.midX - 10, y: emptySurface.frame.midY - 20, width: 20, height: 20)
    chartEmpty.frame = NSRect(x: padX + 6, y: emptySurface.frame.midY + 4, width: w - 12, height: 18)
    if !note.isHidden {
      note.frame = NSRect(x: padX, y: stripY + stripH - 2, width: w, height: 14)
    }
  }
}
