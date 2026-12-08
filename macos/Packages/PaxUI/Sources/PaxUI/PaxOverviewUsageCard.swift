import AppKit

/// One filter and metric drive the daily composition and the ranking.
public final class PaxOverviewUsageCard: PaxCard {
  private let heading = PaxCardHeading("AI 模型用量", symbol: "chart.bar")
  private let summarySurface = NSView()
  private let summary = PaxText.label("", secondary: true)
  private let tabs = PaxTabs(["费用", "Token"])
  private let chartTitle = PaxText.label("")
  private let rankTitle = PaxText.label("")
  private let order = PaxText.label("", secondary: true)
  private let footer = (0..<3).map { _ in PaxText.label("") }
  private let footerLine = NSBox()
  private let legend = PaxSeriesLegend()
  private let chart = PaxStackedChart(samples: [], seriesLabels: [], unit: "$")
  private let chartEmpty = PaxText.label("", secondary: true)
  private let rankLines = (0..<PaxModelRankModel.rowLimit).map { _ in NSBox() }
  private let divider = NSBox(), middle = NSBox()
  private var ranking:
    [(name: NSTextField, bar: PaxShareBar, amount: NSTextField, share: NSTextField)] =
      []
  private var trend = PaxModelTrendModel()
  private var rank = PaxModelRankModel()
  private var copy = PaxModelTrendCard.Copy()
  private var rankCopy = PaxModelRankCard.Copy()
  private var period = "近 10 日", leader = "主力"
  private var metric = 0
  public var onSelectFilter: ((PaxUsageFilter) -> Void)?
  public var onOpen: (() -> Void)?
  public override var isFlipped: Bool { true }

  public init(tooltip: PaxChartTooltipCoordinator?) {
    super.init(insets: NSEdgeInsets())
    for view in [
      heading, summarySurface, summary, tabs, chartTitle, rankTitle, order,
      footerLine,
      legend, chart, chartEmpty, divider, middle,
    ] as [NSView] { addSubview(view) }
    footerLine.boxType = .separator
    for field in footer { addSubview(field) }
    footer[1].alignment = .center
    footer[2].alignment = .right
    for label in [chartTitle, rankTitle] {
      label.font = PaxTheme.Typography.label(size: 14, weight: .semibold)
    }
    summarySurface.wantsLayer = true
    summarySurface.layer?.backgroundColor = PaxTheme.Routes.canvas.cgColor
    summarySurface.layer?.cornerRadius = 6
    for line in rankLines {
      line.boxType = .separator
      addSubview(line)
    }
    divider.boxType = .separator
    middle.boxType = .separator
    order.alignment = .right
    chart.style = .summaryColumns
    chart.barWidthFraction = 0.38
    chart.colors = [
      PaxTheme.Chart.inputSeries, PaxTheme.Chart.outputSeries, PaxTheme.Chart.cacheSeries,
    ]
    chart.tooltipCoordinator = tooltip
    tabs.onSelect = { [weak self] index in
      self?.metric = index
      self?.render()
    }
    tabs.setAccessibilityIdentifier("model-trend-metric")
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError() }

  public func applyCopy(
    _ copy: PaxModelTrendCard.Copy, _ rankCopy: PaxModelRankCard.Copy, period: String,
    leader: String
  ) {
    self.copy = copy
    self.rankCopy = rankCopy
    self.period = period
    self.leader = leader
    heading.text = copy.title
    rankTitle.stringValue = rankCopy.title
    tabs.apply(labels: copy.metrics)
    chart.seriesLabels = copy.series
    chart.summarize = copy.chartSummary
    legend.items = zip(copy.series, chart.colors).map { .init($0, color: $1) }
    render()
  }
  public func apply(_ trend: PaxModelTrendModel, _ rank: PaxModelRankModel) {
    guard self.trend != trend || self.rank != rank else { return }
    self.trend = trend
    self.rank = rank
    render()
  }
  private func render() {
    tabs.selectedIndex = metric
    let series = metric == 0 ? trend.cost : trend.tokens
    chart.samples = series.days
    chart.currentIndex = trend.currentIndex
    chart.unit = metric == 0 ? "$" : "tokens"
    chartTitle.stringValue = copy.chart[metric]
    chartEmpty.stringValue = trend.empty ?? trend.selectionEmpty ?? ""
    chart.isHidden = !chartEmpty.stringValue.isEmpty
    let header = NSMutableAttributedString(
      string: "  " + period + " ",
      attributes: [
        .font: PaxTheme.Typography.caption(), .foregroundColor: PaxTheme.Color.textSecondary,
      ])
    header.append(
      NSAttributedString(
        string: rank.cost,
        attributes: [
          .font: PaxTheme.Typography.metric(size: 13, weight: .semibold),
          .foregroundColor: PaxTheme.Color.text,
        ]))
    if !rank.caption.isEmpty {
      header.append(
        NSAttributedString(
          string: "   |   " + rank.caption.replacingOccurrences(of: " · ", with: "   |   ") + "  ",
          attributes: [
            .font: PaxTheme.Typography.caption(), .foregroundColor: PaxTheme.Color.textSecondary,
          ]))
    }
    summary.attributedStringValue = header
    summary.toolTip = trend.updated
    let main = series.facts.count == 3 ? series.facts[2] : nil
    let facts = [
      (copy.yesterday[metric], series.yesterday), (copy.average, series.average),
      (leader, main.map { $0.label + " " + $0.value } ?? "—"),
    ]
    for (field, fact) in zip(footer, facts) {
      let text = NSMutableAttributedString(
        string: fact.0 + " ",
        attributes: [
          .foregroundColor: PaxTheme.Color.textSecondary, .font: PaxTheme.Typography.caption(),
        ])
      text.append(
        NSAttributedString(
          string: fact.1,
          attributes: [
            .foregroundColor: PaxTheme.Color.text,
            .font: PaxTheme.Typography.label(size: 12, weight: .semibold),
          ]))
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = field === footer[2] ? .right : field === footer[1] ? .center : .left
      paragraph.lineBreakMode = .byTruncatingTail
      text.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
      field.attributedStringValue = text
      field.toolTip = text.string
    }
    order.stringValue = copy.metrics[metric] + " ↓ / " + rankCopy.shares[metric]
    let values = metric == 0 ? rank.rows : rank.tokenRows
    while ranking.count < values.count {
      let index = ranking.count
      let name = PaxText.label("", font: PaxTheme.Dashboard.readoutFont())
      let bar = PaxShareBar(
        segments: [], colors: [PaxTheme.Dashboard.rankColors[index % PaxTheme.Dashboard.rankColors.count]],
        striped: [0], total: 1)
      let amount = PaxText.label("", font: PaxTheme.Dashboard.readoutFont(bold: true))
      let share = PaxText.label("", font: PaxTheme.Dashboard.readoutFont(size: 12), secondary: true)
      amount.alignment = .right
      share.alignment = .right
      for view in [name, bar, amount, share] as [NSView] { addSubview(view) }
      ranking.append((name, bar, amount, share))
    }
    for (index, row) in values.enumerated() {
      let slot = ranking[index]
      for view in [slot.name, slot.bar, slot.amount, slot.share] as [NSView] {
        view.isHidden = false
      }
      if slot.name.stringValue != row.name { slot.name.stringValue = row.name }
      slot.name.toolTip = row.name
      slot.bar.update(
        segments: [.init(row.name, value: row.fraction)],
        colors: [PaxTheme.Dashboard.rankColors[index % PaxTheme.Dashboard.rankColors.count]],
        striped: [0], total: 1)
      let nextAmount = metric == 0 ? row.cost : row.tokens
      if slot.amount.stringValue != nextAmount { slot.amount.stringValue = nextAmount }
      if slot.share.stringValue != row.percent { slot.share.stringValue = row.percent }
    }
    for index in values.count..<ranking.count {
      let slot = ranking[index]
      for view in [slot.name, slot.bar, slot.amount, slot.share] as [NSView] {
        view.isHidden = true
      }
    }
    needsLayout = true
  }
  public override func layout() {
    super.layout()
    let pad = PaxTheme.Dashboard.inset
    let width = bounds.width - 2 * pad
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
      NSRect(x: x, y: y, width: max(0, w), height: max(0, h))
    }
    let wide = bounds.width >= 700
    let headY: CGFloat = 12
    let headHeight = PaxTheme.Dashboard.icon
    let headCenter = headY + headHeight / 2
    let controlHeight: CGFloat = 28
    let controlY = headCenter - controlHeight / 2
    heading.frame = rect(pad, headY, 134, headHeight)
    let tabW = tabs.intrinsicContentSize.width
    tabs.frame = rect(bounds.width - pad - tabW, controlY, tabW, controlHeight)
    let summarySize = summary.intrinsicContentSize
    let summaryWidth = min(summarySize.width + 6, tabs.frame.minX - heading.frame.maxX - 8)
    let summaryHeight: CGFloat = 20
    summarySurface.frame = rect(
      heading.frame.maxX, headCenter - summaryHeight / 2, summaryWidth, summaryHeight)
    summary.frame = rect(
      summarySurface.frame.minX, headCenter - summarySize.height / 2, summaryWidth,
      summarySize.height)
    divider.frame = rect(pad, 49, width, 1)
    let half = wide ? (width - 28) / 2 : width
    let bottom = wide ? bounds.height - pad : bounds.height / 2
    chartTitle.frame = rect(pad, 60, half, 22)
    let lw = legend.intrinsicContentSize.width
    legend.frame = rect(pad + half - lw, 60, lw, 22)
    chart.frame = rect(pad, 86, half, bottom - 123)
    chartEmpty.frame = rect(pad, 120, half, 24)
    footerLine.frame = rect(pad, bottom - 30, half, 1)
    let first = half * 0.24
    let last = half * 0.39
    footer[0].frame = rect(pad, bottom - 20, first, 20)
    footer[1].frame = rect(pad + first, bottom - 20, half - first - last, 20)
    footer[2].frame = rect(pad + half - last, bottom - 20, last, 20)
    let rx = wide ? pad + half + 28 : pad
    let top = wide ? 60 : bottom + 12
    middle.frame = wide ? rect(rx - 14, 60, 1, bottom - 60) : rect(pad, bottom + 3, width, 1)
    rankTitle.frame = rect(rx, top, half * 0.65, 22)
    order.frame = rect(rx + half * 0.60, top, half * 0.40, 22)
    let step = (bounds.height - pad - top - 24) / CGFloat(rankLines.count)
    for (index, line) in rankLines.enumerated() {
      line.frame = rect(rx, top + 24 + CGFloat(index) * step, half, 1)
    }
    let visibleRanking = ranking.filter { !$0.name.isHidden }
    let shareWidth =
      (visibleRanking.map { $0.share.intrinsicContentSize.width }.max() ?? 0).rounded(.up) + 4
    let amountWidth =
      (visibleRanking.map { $0.amount.intrinsicContentSize.width }.max() ?? 0).rounded(.up) + 4
    for (i, row) in visibleRanking.enumerated() {
      let y = top + 24 + CGFloat(i) * step
      let barX = rx + half * 0.34
      let shareX = rx + half - shareWidth
      let amountX = shareX - 8 - amountWidth
      row.name.frame = rect(rx, y + (step - 20) / 2, half * 0.34 - 6, 20)
      row.bar.frame = rect(barX, y + (step - 13.5) / 2, amountX - barX - 8, 13.5)
      row.amount.frame = rect(amountX, y + (step - 20) / 2, amountWidth, 20)
      row.share.frame = rect(shareX, y + (step - 20) / 2, shareWidth, 20)
    }
  }
}
