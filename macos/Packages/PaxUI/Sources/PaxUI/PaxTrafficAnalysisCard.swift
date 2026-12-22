import AppKit

/// 聚合后的显示输入；请求样本与节点探测历史互相独立。
public struct PaxTrafficAnalysisRow: Equatable {
  public let id: String
  public let name: String
  public let symbol: String
  public let direction: String
  public let route: String
  public let count: Int
  public let upload: String
  public let download: String
  public let uploadValue: Double
  public let downloadValue: Double
  public let requests: [PaxTrendSample]
  public var latencyText: String
  public var latencyContext = "最新"
  public var latencyTitle = "响应延迟"
  public var latencyPinKey: String?
  /// Real query-window latency series (SCT). When set it replaces the sequence-spaced `requests` chart.
  public var latencySeries: PaxTimeSeries?
  public init(
    id: String, name: String, symbol: String, direction: String, route: String, count: Int,
    upload: String, download: String, uploadValue: Double, downloadValue: Double,
    requests: [PaxTrendSample], latencyText: String
  ) {
    self.id = id
    self.name = name
    self.symbol = symbol
    self.direction = direction
    self.route = route
    self.count = count
    self.upload = upload
    self.download = download
    self.uploadValue = uploadValue
    self.downloadValue = downloadValue
    self.requests = requests
    self.latencyText = latencyText
  }
}

/// 上传、下载各一条渐变段；上方数值同基线，比例由调用方的值决定。
public final class PaxTransferView: NSView {
  private struct Proportion: Equatable {
    let uploadFraction: Double
    let uploadIsZero: Bool
    let downloadIsZero: Bool

    init(upload: Double, download: Double) {
      let upload = max(0, upload)
      let download = max(0, download)
      let total = upload + download
      uploadFraction = total > 0 ? upload / total : 0.5
      uploadIsZero = upload == 0
      downloadIsZero = download == 0
    }
  }

  private enum UnitStyle: Equatable {
    case spaced, compact, short
  }

  private let up: PaxAnimatedMetricLabel, down: PaxAnimatedMetricLabel
  private static let uploadArrow = PaxIcon.image("arrow.up", size: PaxTheme.Dashboard.bodyFont).map
  { PaxImageInk.normalized($0) }
  private static let downloadArrow = PaxIcon.image("arrow.down", size: PaxTheme.Dashboard.bodyFont)
    .map { PaxImageInk.normalized($0) }
  private let upIcon = NSImageView()
  private let downIcon = NSImageView()
  private let uploadBar = CAGradientLayer()
  private let downloadBar = CAGradientLayer()
  private var arrowInkBottom: CGFloat = 0
  private var tooltip: PaxChartTooltipCoordinator?
  private var readout: String
  private var proportion: Proportion
  private let stacksWhenNarrow: Bool
  private var unitStyle: UnitStyle = .spaced
  private var knownValues: Bool
  private var uploadValue: Double
  private var downloadValue: Double
  private var fallbackUploadText: String
  private var fallbackDownloadText: String
  public override var isFlipped: Bool { true }

  private static func formatBytes(_ value: Double, style: UnitStyle = .spaced) -> String {
    let bytes = UInt64(max(0, value.rounded()))
    let sep = style == .spaced ? " " : ""
    let gb = style == .short ? "G" : "GB"
    let mb = style == .short ? "M" : "MB"
    let kb = style == .short ? "K" : "KB"
    if bytes >= 1_000_000_000 {
      let scaled = Int((Double(bytes) / 10_000_000).rounded(.toNearestOrEven))
      let whole = scaled / 100
      let frac = scaled % 100
      return frac < 10 ? "\(whole).0\(frac)\(sep)\(gb)" : "\(whole).\(frac)\(sep)\(gb)"
    }
    if bytes >= 1_000_000 {
      let scaled = Int((Double(bytes) / 100_000).rounded(.toNearestOrEven))
      let whole = scaled / 10
      let frac = scaled % 10
      return frac == 0 ? "\(whole)\(sep)\(mb)" : "\(whole).\(frac)\(sep)\(mb)"
    }
    if bytes >= 1_000 {
      let scaled = Int((Double(bytes) / 100).rounded(.toNearestOrEven))
      let whole = scaled / 10
      let frac = scaled % 10
      return frac == 0 ? "\(whole)\(sep)\(kb)" : "\(whole).\(frac)\(sep)\(kb)"
    }
    return "\(bytes)\(sep)B"
  }

  public init(
    uploadText: String, downloadText: String, upload: Double, download: Double,
    tooltip: PaxChartTooltipCoordinator? = nil, accessibilityReadout: String? = nil,
    stacksWhenNarrow: Bool = false
  ) {
    self.tooltip = tooltip
    self.stacksWhenNarrow = stacksWhenNarrow
    self.knownValues = uploadText != "—"
    self.uploadValue = upload
    self.downloadValue = download
    self.fallbackUploadText = uploadText
    self.fallbackDownloadText = downloadText
    readout =
      accessibilityReadout ?? Self.readout(uploadText: uploadText, downloadText: downloadText)
    proportion = Proportion(upload: upload, download: download)
    let font = PaxTheme.Typography.metric(size: PaxTheme.Dashboard.bodyFont, weight: .medium)
    up = PaxAnimatedMetricLabel(font: font, format: { Self.formatBytes($0, style: .spaced) })
    down = PaxAnimatedMetricLabel(
      font: font, alignment: .right, format: { Self.formatBytes($0, style: .spaced) })
    super.init(frame: .zero)
    wantsLayer = true
    up.lineBreakMode = .byClipping
    down.lineBreakMode = .byClipping
    up.setNumericValue(knownValues ? upload : nil, fallback: uploadText, animated: false)
    down.setNumericValue(knownValues ? download : nil, fallback: downloadText, animated: false)
    upIcon.image = Self.uploadArrow
    downIcon.image = Self.downloadArrow
    upIcon.imageScaling = .scaleProportionallyUpOrDown
    downIcon.imageScaling = .scaleProportionallyUpOrDown
    upIcon.contentTintColor = PaxTheme.DashboardColor.uploadLabel
    downIcon.contentTintColor = PaxTheme.DashboardColor.greenLabel
    for bar in [uploadBar, downloadBar] {
      bar.startPoint = CGPoint(x: 0, y: 0.5)
      bar.endPoint = CGPoint(x: 1, y: 0.5)
      bar.cornerRadius = PaxTheme.Dashboard.transferGap
      layer?.addSublayer(bar)
    }
    for v in [upIcon, up, downIcon, down] { addSubview(v) }
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(readout)
  }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  func update(
    uploadText: String, downloadText: String, upload: Double, download: Double,
    tooltip: PaxChartTooltipCoordinator?, accessibilityReadout: String?,
    animated: Bool = true
  ) {
    if self.tooltip !== tooltip {
      self.tooltip?.close(from: self)
      self.tooltip = tooltip
    }
    let known = uploadText != "—"
    knownValues = known
    uploadValue = upload
    downloadValue = download
    fallbackUploadText = uploadText
    fallbackDownloadText = downloadText
    let uploadChanged = up.setNumericValue(
      known ? upload : nil, fallback: uploadText, animated: animated)
    let downloadChanged = down.setNumericValue(
      known ? download : nil, fallback: downloadText, animated: animated)
    if uploadChanged || downloadChanged { needsLayout = true }
    let nextReadout =
      accessibilityReadout ?? Self.readout(uploadText: uploadText, downloadText: downloadText)
    if nextReadout != readout {
      readout = nextReadout
      setAccessibilityLabel(readout)
      if tooltip?.isShowing(from: self) == true { tooltip?.show(readout, from: self) }
    }
    let next = Proportion(upload: upload, download: download)
    guard proportion != next else { return }
    proportion = next
    updateBarLayers(animated: animated && window != nil)
  }

  private static func readout(uploadText: String, downloadText: String) -> String {
    "上传 " + uploadText + " · 下载 " + downloadText
  }
  private var numberLineHeight: CGFloat {
    max(up.intrinsicContentSize.height, down.intrinsicContentSize.height)
  }
  private func needsStack(at width: CGFloat) -> Bool {
    stacksWhenNarrow
      && width / 2 < max(up.intrinsicContentSize.width, down.intrinsicContentSize.width)
        + PaxTheme.Dashboard.bodyFont + PaxTheme.Spacing.xs * 2
  }
  func contentHeight(for width: CGFloat) -> CGFloat {
    PaxTheme.Dashboard.transferContentHeight + (needsStack(at: width) ? numberLineHeight : 0)
  }

  private func applyUnitStyle(_ next: UnitStyle) {
    guard next != unitStyle else { return }
    unitStyle = next
    up.valueFormatter = { Self.formatBytes($0, style: next) }
    down.valueFormatter = { Self.formatBytes($0, style: next) }
    up.setNumericValue(knownValues ? uploadValue : nil, fallback: fallbackUploadText, animated: false)
    down.setNumericValue(
      knownValues ? downloadValue : nil, fallback: fallbackDownloadText, animated: false)
  }

  private func measuredWidth(_ text: String, font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4
  }

  private func pairWidths(style: UnitStyle, font: NSFont) -> (CGFloat, CGFloat) {
    let upText = knownValues ? Self.formatBytes(uploadValue, style: style) : fallbackUploadText
    let downText = knownValues ? Self.formatBytes(downloadValue, style: style) : fallbackDownloadText
    return (measuredWidth(upText, font: font), measuredWidth(downText, font: font))
  }

  public override func layout() {
    super.layout()
    let icon = PaxTheme.Dashboard.bodyFont
    let iconGap: CGFloat = 2
    let middleGap = PaxTheme.Spacing.xs
    let font =
      up.font ?? PaxTheme.Typography.metric(size: PaxTheme.Dashboard.bodyFont, weight: .medium)
    // NSTextField draws its glyph baseline after the cell's top inset. Offset the
    // field by font metrics. Number and arrow gaps are independent user settings.
    let line = numberLineHeight
    let baseline = ceil(font.ascender)
    let imageHeight = icon
    let numberBaseline = max(baseline, imageHeight)
    arrowInkBottom =
      numberBaseline + PaxTheme.Dashboard.transferGlyphRasterOffset
      + PaxTheme.Dashboard.transferNumberInkGap - PaxTheme.Dashboard.transferArrowInkGap
    let textY = numberBaseline - baseline
    upIcon.frame = NSRect(x: 0, y: arrowInkBottom - imageHeight, width: icon, height: imageHeight)
    if needsStack(at: bounds.width) {
      applyUnitStyle(.spaced)
      let width = max(1, bounds.width - icon - iconGap)
      up.frame = NSRect(x: icon + iconGap, y: textY, width: width, height: line)
      down.frame = NSRect(x: icon + iconGap, y: textY + line, width: width, height: line)
      down.alignment = .left
      arrowInkBottom += line
      downIcon.frame = upIcon.frame.offsetBy(dx: 0, dy: line)
      return
    }
    down.alignment = .right
    let fixedChrome = icon * 2 + iconGap * 2 + middleGap
    let available = max(2, bounds.width - fixedChrome)
    var chosenStyle: UnitStyle = .short
    var upNeed: CGFloat = 0
    var downNeed: CGFloat = 0
    for candidate in [UnitStyle.spaced, .compact, .short] {
      let (u, d) = pairWidths(style: candidate, font: font)
      chosenStyle = candidate
      upNeed = u
      downNeed = d
      if u + d <= available { break }
    }
    applyUnitStyle(chosenStyle)
    upNeed = max(upNeed, ceil(up.intrinsicContentSize.width) + 4)
    downNeed = max(downNeed, ceil(down.intrinsicContentSize.width) + 4)
    let dw: CGFloat
    let uw: CGFloat
    if upNeed + downNeed <= available {
      dw = downNeed
      uw = max(upNeed, available - dw)
    } else {
      let half = available / 2
      if downNeed < half {
        dw = downNeed
        uw = available - dw
      } else if upNeed < half {
        uw = upNeed
        dw = available - uw
      } else {
        uw = half
        dw = available - uw
      }
    }
    down.frame = NSRect(x: bounds.width - dw, y: textY, width: dw, height: line)
    downIcon.frame = NSRect(
      x: down.frame.minX - iconGap - icon, y: arrowInkBottom - imageHeight, width: icon,
      height: imageHeight)
    up.frame = NSRect(
      x: icon + iconGap, y: textY,
      width: max(1, min(uw, downIcon.frame.minX - middleGap - (icon + iconGap))),
      height: line)
    updateBarLayers(animated: false)
  }
  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateBarLayers(animated: false)
  }
  private func updateBarLayers(animated: Bool) {
    let rects = transferRects
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let empty = [PaxTheme.Table.line.cgColor, PaxTheme.Table.line.cgColor]
      let upColors =
        proportion.uploadIsZero ? empty : PaxTheme.DashboardColor.transferUpload.map(\.cgColor)
      let downColors =
        proportion.downloadIsZero ? empty : PaxTheme.DashboardColor.transferDownload.map(\.cgColor)
      CATransaction.begin()
      if animated {
        CATransaction.setAnimationDuration(0.24)
        CATransaction.setAnimationTimingFunction(
          CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0))
      } else {
        CATransaction.setDisableActions(true)
      }
      uploadBar.frame = rects[0]
      uploadBar.colors = upColors
      downloadBar.frame = rects[1]
      downloadBar.colors = downColors
      CATransaction.commit()
    }
  }
  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds,
        options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
        owner: self))
  }
  public override func mouseEntered(with event: NSEvent) { tooltip?.show(readout, from: self) }
  public override func mouseMoved(with event: NSEvent) { tooltip?.show(readout, from: self) }
  public override func mouseExited(with event: NSEvent) { tooltip?.close(from: self) }
  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { tooltip?.close(from: self) }
  }
  var transferRects: [NSRect] {
    let d = PaxTheme.Dashboard.self
    let width = max(0, bounds.width - d.transferGap)
    let upWidth = max(
      d.transferGap, min(max(0, width - d.transferGap), width * proportion.uploadFraction))
    let y = arrowInkBottom + d.transferArrowInkGap
    return [
      NSRect(x: 0, y: y, width: upWidth, height: d.transferHeight),
      NSRect(
        x: upWidth + d.transferGap, y: y, width: max(0, width - upWidth), height: d.transferHeight),
    ]
  }
  public override func draw(_ dirtyRect: NSRect) {}
}

/// 概览「流量分析」外壳：标题、维度与去向页签、空态。列表由调用方注入，
/// 列、单元格与行高同流量页共用同一份定义，本类不持有业务数据。
public final class PaxTrafficAnalysisCard: PaxCard {
  public var onDimension: ((Int) -> Void)?
  public var onFilter: ((Int) -> Void)?
  private let heading = PaxCardHeading("流量分析", symbol: "arrow.triangle.branch")
  private let hint = PaxText.label("", secondary: true)
  private let dimension: PaxTabs
  private let filter = PaxTabs(["全部", "代理", "直连"])
  private let empty = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private var table: PaxDataTable?
  public var preferredHeight: CGFloat {
    PaxTheme.Dashboard.headerHeight + (table?.intrinsicContentSize.height ?? 0)
      + PaxTheme.Dashboard.inset
  }
  public override var isFlipped: Bool { true }
  public init(periodTitle: String, dimensions: [String]) {
    dimension = PaxTabs(dimensions)
    heading.text = "流量分析 · " + periodTitle
    super.init(insets: NSEdgeInsets())
    clipsContent = true
    for v in [heading, dimension, filter, hint, empty] { addSubview(v) }
    empty.alignment = .center
    dimension.onSelect = { [weak self] in self?.onDimension?($0) }
    filter.onSelect = { [weak self] in self?.onFilter?($0) }
    dimension.setAccessibilityIdentifier("workbench-dimension")
    filter.setAccessibilityIdentifier("workbench-direction")
    setAccessibilityIdentifier("workbench-traffic-table")
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public func applyCopy(title: String, dimensions: [String], directions: [String], hint: String) {
    self.hint.stringValue = hint
    heading.text = title
    dimension.apply(labels: dimensions)
    filter.apply(labels: directions)
    needsLayout = true
  }
  /// 展示给定表格；维度切换时可换成另一张表，旧表只摘下不销毁。
  public func show(_ next: PaxDataTable) {
    guard next !== table else { return }
    table?.removeFromSuperview()
    table = next
    next.wantsLayer = true
    next.layer?.cornerRadius = 10
    next.layer?.borderWidth = 1
    effectiveAppearance.performAsCurrentDrawingAppearance {
      next.layer?.borderColor = PaxTheme.CurrentRoute.line.cgColor
    }
    next.layer?.masksToBounds = true
    addSubview(next, positioned: .below, relativeTo: empty)
    needsLayout = true
  }
  /// `emptyMessage` 非空时显示在占位行上方；数据行数只用于辅助功能描述。
  public func apply(
    dimensionIndex: Int, filterIndex: Int, accessibilityTitle: String, emptyMessage: String?,
    controlsEnabled: Bool = true
  ) {
    if dimension.isEnabled != controlsEnabled { dimension.isEnabled = controlsEnabled }
    if filter.isEnabled != controlsEnabled { filter.isEnabled = controlsEnabled }
    if dimension.selectedIndex != dimensionIndex { dimension.selectedIndex = dimensionIndex }
    if filter.selectedIndex != filterIndex { filter.selectedIndex = filterIndex }
    if accessibilityLabel() != accessibilityTitle { setAccessibilityLabel(accessibilityTitle) }
    let message = emptyMessage ?? ""
    if empty.stringValue != message { empty.stringValue = message }
    if empty.isHidden != (emptyMessage == nil) { empty.isHidden = emptyMessage == nil }
  }
  public override func layout() {
    super.layout()
    let d = PaxTheme.Dashboard.self
    let fw = filter.intrinsicContentSize.width
    let dw = dimension.intrinsicContentSize.width
    let hw = hint.stringValue.isEmpty ? 0 : hint.intrinsicContentSize.width
    hint.isHidden = hw == 0
    hint.frame = NSRect(x: bounds.width - d.inset - hw, y: d.inset + 4, width: hw, height: 22)
    let filterX = hw > 0 ? (hint.frame.minX - 10 - fw) : (bounds.width - d.inset - fw)
    filter.frame = NSRect(x: filterX, y: d.inset, width: fw, height: d.tabHeight)
    dimension.frame = NSRect(
      x: d.inset + d.icon + d.titleGap
        + ceil((heading.text as NSString).size(withAttributes: [.font: heading.titleFont]).width)
        + 12, y: d.inset, width: dw,
      height: d.tabHeight)
    heading.frame = NSRect(
      x: d.inset, y: d.inset,
      width: max(1, dimension.frame.minX - d.inset), height: d.icon)
    table?.frame = NSRect(
      x: d.inset, y: d.headerHeight,
      width: bounds.width - d.inset * 2,
      height: max(0, bounds.height - d.headerHeight - d.inset))
    empty.frame = NSRect(
      x: d.inset, y: d.headerHeight + d.tableHeader + d.rowHeight * 2,
      width: bounds.width - d.inset * 2, height: d.rowHeight)
  }
}
