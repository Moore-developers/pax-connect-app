import AppKit
import PaxCore
import PaxUI

/// Right detail panel of v6: title + identity metadata, dedicated official-basis metric ribbon with
/// 1-line diagnosis, minimal context legend, and the untouched native `PaxContextTrendChart`.
@MainActor final class AILimitTrendCard {
  let interfaceCopy: InterfaceCopyBindings
  var context: PresentationContext { interfaceCopy.context }

  let view: NSView
  private let options: AISessionOptions
  private let readout: AILimitReadout

  var onExpandList: (() -> Void)?
  var onStepSession: ((Int) -> Void)?

  private var collapsedList = false
  private var currentRow: AILimitListRow?
  private var currentTrend: AILimitTrend?
  private var currentSubagents = 0
  private var visibleSessionCount = 0
  private var loading = false

  private let expandButton: AILimitSidebarToggle
  private let expandDivider = NSView()
  private let iconHost = NSView()
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 15, weight: .medium))
  private let titleHost: PaxHoverReadoutHost
  private let statusHost = NSView()
  private let identityLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5), secondary: true)
  private let prevButton: PaxCompactButton
  private let nextButton: PaxCompactButton
  private let metricRibbon: AILimitMetricRibbon
  private let chartHintLabel: NSTextField
  private let layerLegend = PaxSeriesLegend()
  private let chart = PaxContextTrendChart(frame: .zero)
  private let emptyLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let card: PaxCard
  private let bodySlot: AILimitLoadingSlot
  private var renderedIconCLI: String?
  private var renderedStatusKey: String?

  init(
    options: AISessionOptions, readout: AILimitReadout,
    interfaceCopy: InterfaceCopyBindings = InterfaceCopyBindings()
  ) {
    self.options = options
    self.readout = readout
    self.interfaceCopy = interfaceCopy
    metricRibbon = AILimitMetricRibbon(readout: readout)
    let context = interfaceCopy.context

    expandButton = AILimitSidebarToggle(
      tooltip: context.text("session_limits.v6.list.expand", ["count": "0"]), target: nil,
      action: nil)
    expandButton.isHidden = true
    expandButton.setAccessibilityIdentifier("ai-session-list-expand")

    expandDivider.wantsLayer = true
    expandDivider.layer?.backgroundColor = PaxTheme.Color.cardBorder.cgColor
    expandDivider.isHidden = true
    expandDivider.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      expandDivider.widthAnchor.constraint(equalToConstant: 1),
      expandDivider.heightAnchor.constraint(equalToConstant: 16),
    ])

    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    prevButton = PaxCompactButton("↑", style: .bordered, target: nil, action: nil)
    nextButton = PaxCompactButton("↓", style: .bordered, target: nil, action: nil)
    for btn in [prevButton, nextButton] {
      btn.widthAnchor.constraint(equalToConstant: 26).isActive = true
      btn.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }
    prevButton.setAccessibilityIdentifier("ai-session-prev")
    nextButton.setAccessibilityIdentifier("ai-session-next")

    identityLabel.lineBreakMode = .byTruncatingTail
    identityLabel.maximumNumberOfLines = 1
    identityLabel.setContentCompressionResistancePriority(.init(200), for: .horizontal)

    chartHintLabel = PaxText.label(
      context.text("session_limits.v6.trend.chart_hint"),
      font: PaxTheme.Typography.label(size: 11), secondary: true)
    chartHintLabel.lineBreakMode = .byTruncatingTail
    chartHintLabel.maximumNumberOfLines = 1
    chartHintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    chart.tokenTitle = context.text("session_chart.context_title")
    chart.costTitle = context.text("session_chart.cost_title")
    chart.emptyMessage = context.text("session_chart.empty")
    chart.tokenFormat = AILimitStyle.axisTokens
    chart.costFormat = AILimitStyle.axisCost
    chart.setContentHuggingPriority(.init(1), for: .vertical)
    chart.setContentHuggingPriority(.init(1), for: .horizontal)
    chart.setContentCompressionResistancePriority(.init(1), for: .vertical)

    emptyLabel.alignment = .center
    emptyLabel.isHidden = true

    var capturedTitle: (() -> (String, String)?)?
    titleHost = PaxHoverReadoutHost(titleLabel, readout: readout.hover) {
      guard let info = capturedTitle?() else { return nil }
      return AILimitReadout.explanation(info.0, info.1)
    }
    titleHost.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let topSpacer = NSView()
    topSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
    topSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    let leftHead = AIUsageLayout.stack(
      [expandButton, expandDivider, iconHost, titleHost, statusHost, identityLabel],
      vertical: false)
    leftHead.spacing = 8
    let stepControls = AIUsageLayout.stack([prevButton, nextButton], vertical: false)
    stepControls.spacing = 6
    let topRow = AIUsageLayout.stack([leftHead, topSpacer, stepControls], vertical: false)
    topRow.spacing = 8

    let legendSpacer = NSView()
    legendSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
    legendSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    let legendRow = AIUsageLayout.stack(
      [chartHintLabel, legendSpacer, layerLegend], vertical: false)
    legendRow.spacing = 8

    let chartContainer = NSView()
    chartContainer.setContentHuggingPriority(.init(1), for: .vertical)
    chartContainer.setContentHuggingPriority(.init(1), for: .horizontal)
    chartContainer.setContentCompressionResistancePriority(.init(1), for: .vertical)
    chart.translatesAutoresizingMaskIntoConstraints = false
    emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    chartContainer.addSubview(chart)
    chartContainer.addSubview(emptyLabel)
    NSLayoutConstraint.activate([
      chart.leadingAnchor.constraint(equalTo: chartContainer.leadingAnchor),
      chart.trailingAnchor.constraint(equalTo: chartContainer.trailingAnchor),
      chart.topAnchor.constraint(equalTo: chartContainer.topAnchor),
      chart.bottomAnchor.constraint(equalTo: chartContainer.bottomAnchor),
      chartContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      emptyLabel.centerXAnchor.constraint(equalTo: chartContainer.centerXAnchor),
      emptyLabel.centerYAnchor.constraint(equalTo: chartContainer.centerYAnchor),
    ])

    let column = AIUsageLayout.stack([topRow, metricRibbon, legendRow, chartContainer])
    column.spacing = 8
    card = PaxCard(insets: .init(top: 12, left: 16, bottom: 12, right: 16))
    card.contentView = column
    column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12).isActive = true

    bodySlot = AILimitLoadingSlot(
      card, placeholder: AIUsageLayout.card(NSView()), height: 360, fillsHeight: true)
    view = bodySlot
    view.setAccessibilityIdentifier("ai-session-trend-section")

    capturedTitle = { [weak self] in
      guard let row = self?.currentRow else { return nil }
      return (row.title, "\(AIClientMark.shortName(row.cli)) · \(row.sessionID ?? row.id)")
    }

    expandButton.target = self
    expandButton.action = #selector(expandClicked)
    prevButton.target = self
    prevButton.action = #selector(prevClicked)
    nextButton.target = self
    nextButton.action = #selector(nextClicked)
  }

  func invalidateLanguage() {
    renderedStatusKey = nil
    chart.tokenTitle = context.text("session_chart.context_title")
    chart.costTitle = context.text("session_chart.cost_title")
    chartHintLabel.stringValue = context.text("session_limits.v6.trend.chart_hint")
    render()
  }

  func setListCollapsed(_ collapsed: Bool, totalCount: Int) {
    collapsedList = collapsed
    visibleSessionCount = totalCount
    expandButton.isHidden = !collapsed
    expandDivider.isHidden = !collapsed
    expandButton.badgeText = "\(totalCount)"
    let tip = context.text("session_limits.v6.list.expand", ["count": String(totalCount)])
    expandButton.toolTip = tip
    expandButton.setAccessibilityLabel(tip)
    prevButton.isEnabled = !loading && totalCount > 1
    nextButton.isEnabled = !loading && totalCount > 1
  }

  func setLoading(_ loading: Bool) {
    self.loading = loading
    bodySlot.setLoading(loading)
    prevButton.isEnabled = !loading && visibleSessionCount > 1
    nextButton.isEnabled = !loading && visibleSessionCount > 1
  }

  func apply(row: AILimitListRow?, trend: AILimitTrend?, subagents: Int) {
    currentRow = row
    currentTrend = trend
    currentSubagents = max(subagents, row?.subagents ?? 0)
    render()
  }

  private func render() {
    guard let row = currentRow else {
      renderedIconCLI = nil
      renderedStatusKey = nil
      titleLabel.stringValue = context.text("session_limits.v6.trend.select_hint")
      identityLabel.stringValue = ""
      metricRibbon.clear(context: context)
      for child in iconHost.subviews { child.removeFromSuperview() }
      for child in statusHost.subviews { child.removeFromSuperview() }
      chart.content = .init()
      emptyLabel.stringValue = context.text("session_limits.v6.trend.select_hint")
      emptyLabel.isHidden = false
      return
    }

    if renderedIconCLI != row.cli || iconHost.subviews.isEmpty {
      renderedIconCLI = row.cli
      for child in iconHost.subviews { child.removeFromSuperview() }
      let icon = AIClientMark.icon(row.cli, size: 18)
      icon.translatesAutoresizingMaskIntoConstraints = false
      iconHost.addSubview(icon)
      NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: iconHost.leadingAnchor),
        icon.trailingAnchor.constraint(equalTo: iconHost.trailingAnchor),
        icon.topAnchor.constraint(equalTo: iconHost.topAnchor),
        icon.bottomAnchor.constraint(equalTo: iconHost.bottomAnchor),
      ])
    }

    titleLabel.stringValue = row.title
    let switchByIdx = Dictionary(
      (currentTrend?.switches ?? []).map { ($0.index, $0) }, uniquingKeysWith: { $1 })
    let diagnosisSummary = currentTrend.map {
      AISessionLimitsDiagnosis.analyze(trend: $0, switchByIdx: switchByIdx)
    }
    let sessionMultiple = row.readMultiple ?? diagnosisSummary?.peakReadMultiple
    let statusText = AILimitRowView.statusTagText(
      row.status, readMultiple: sessionMultiple, context: context)
    let statusKey = "\(row.status)|\(statusText)"
    if renderedStatusKey != statusKey || statusHost.subviews.isEmpty {
      renderedStatusKey = statusKey
      for child in statusHost.subviews { child.removeFromSuperview() }
      let statusTag = AILimitRowView.statusTag(
        row.status, readMultiple: sessionMultiple, context: context)
      statusTag.translatesAutoresizingMaskIntoConstraints = false
      statusHost.addSubview(statusTag)
      NSLayoutConstraint.activate([
        statusTag.leadingAnchor.constraint(equalTo: statusHost.leadingAnchor),
        statusTag.trailingAnchor.constraint(equalTo: statusHost.trailingAnchor),
        statusTag.topAnchor.constraint(equalTo: statusHost.topAnchor),
        statusTag.bottomAnchor.constraint(equalTo: statusHost.bottomAnchor),
      ])
    }

    var identity = row.model.isEmpty ? "—" : row.model
    if currentSubagents > 0 {
      identity += context.text(
        "session_limits.v6.trend.subagents_short", ["count": String(currentSubagents)])
    }
    identityLabel.stringValue = identity

    let cb = row.cacheBands
    let diagnosis = AISessionLimitsDiagnosis.ribbonText(summary: diagnosisSummary, context: context)
    let hasPopover = diagnosisSummary.map { !$0.buckets.isEmpty } ?? false
    metricRibbon.apply(
      priced: row.input.official > 0, total: row.input.official, normalPercent: row.percents[0],
      rewrite: cb[1].money.official, over: cb[2].money.official, diagnosis: diagnosis,
      hasPopover: hasPopover, context: context)
    let diagContext = context
    metricRibbon.diagnosisPopover = {
      guard let diagnosisSummary else { return nil }
      return AISessionLimitsDiagnosis.breakdownPopover(
        summary: diagnosisSummary, context: diagContext)
    }

    guard let trend = currentTrend else {
      chart.content = .init()
      emptyLabel.isHidden = true
      return
    }

    let rows = trend.requests
    if rows.isEmpty {
      chart.content = .init()
      emptyLabel.stringValue = context.text("session_chart.empty")
      emptyLabel.isHidden = false
      layerLegend.items = []
      return
    }
    emptyLabel.isHidden = true

    let write = trend.hasWriteLayer

    var layers: [(String, NSColor, (AILimitRequest) -> Int)] = [
      (context.text("session_limits.1ded6559f6"), AILimitStyle.cacheRead, \.read)
    ]
    if write {
      layers.append((context.text("session_limits.6078a681a3"), AILimitStyle.cacheWrite, \.write))
    }
    layers.append((context.text("session_limits.faa58c14d8"), AILimitStyle.fresh, \.fresh))

    var content = PaxContextTrendChart.Content(
      layers: layers.map { name, color, tokens in
        .init(name: name, color: color, values: rows.map { Double(tokens($0)) })
      },
      lines: lines(trend),
      costs: rows.map { pt in
        .init(
          value: pt.costs(channel: false)?.total,
          color: AILimitStyle.bandColors[min(2, max(0, pt.cacheBand))])
      })

    if let anchor = diagnosisSummary?.readAnchor, anchor > 0 {
      content.costBaseline = .init(
        value: anchor,
        label: context.text(
          "session_limits.v6.chart.baseline", ["cost": AILimitStyle.compactMoney(anchor)]),
        color: PaxTheme.Color.textSecondary.withAlphaComponent(0.65),
        labelColor: PaxTheme.Color.textSecondary, dash: [4, 4])
    }
    if let peak = diagnosisSummary?.peakReadMultiple, peak >= 1.5,
      let peakIdx = diagnosisSummary?.peakReadIndex
    {
      content.costPeak = .init(
        index: peakIdx, text: String(format: "%.1f×", peak),
        color: AILimitStyle.bandLabels[2])
    }

    if let limit = trend.limit {
      content.danger = .init(start: Double(limit.limit), color: AILimitStyle.limitLine)
      if let firstOverIdx = rows.firstIndex(where: { r in
        r.lines.map { r.context > $0.limit } ?? false
      }) {
        content.firstOver = .init(
          index: firstOverIdx,
          text: context.text("session_limits.6e7d5e2572", ["arg0": String(firstOverIdx + 1)]),
          color: AILimitStyle.bandLabels[2])
      }
    }

    var markers: [PaxContextTrendChart.Marker] = []
    for marker in trend.switches where marker.index < rows.count {
      switch marker.kind {
      case .model:
        let r = rows[marker.index]
        markers.append(
          .init(
            index: marker.index,
            kind: .label(
              title: r.model,
              annotation: r.effort.isEmpty ? context.text("session_limits.7450cc5b16") : r.effort,
              color: AILimitStyle.effortTone(r.effort).color,
              details: AILimitTrendHoverBuilder.comparisons(
                marker, compact: true, context: context))))
      case .effort(let from, let to):
        markers.append(.init(index: marker.index, kind: .tick("\(from)→\(to)")))
      }
    }
    for (idx, pt) in rows.enumerated() where pt.compressed {
      let prevCompressed = idx > 0 && rows[idx - 1].compressed
      let sameTurn = idx > 0 && rows[idx - 1].turn == pt.turn
      if !(prevCompressed && sameTurn) {
        markers.append(.init(index: idx, kind: .tick("✂")))
      }
    }
    content.markers = markers
    let hoverContext = context
    content.hoverProvider = { idx in
      guard rows.indices.contains(idx) else { return nil }
      let cause = AISessionLimitsDiagnosis.classifyStep(
        rows: rows, index: idx, switchByIdx: switchByIdx, summary: diagnosisSummary)
      return AILimitTrendHoverBuilder.hover(
        rows[idx], origIndex: idx, marker: switchByIdx[idx], cause: cause,
        readStats: diagnosisSummary?.turnStatsByIndex[idx], write: write,
        channel: false, context: hoverContext)
    }

    layerLegend.items = layers.map { .init($0.0, color: $0.1) }
    chart.content = content
    chart.setAccessibilityLabel(
      context.text("session_limits.c051957f0d", ["arg0": String(rows.count)]))
  }

  private func lines(_ trend: AILimitTrend) -> [PaxContextTrendChart.Line] {
    guard let limit = trend.limit else { return [] }
    var lines: [PaxContextTrendChart.Line] = [
      .init(
        value: Double(limit.warn),
        label: context.text("session_limits.b56413a95e") + AILimitStyle.k(limit.warn),
        color: AILimitStyle.warnLine, labelColor: AILimitStyle.bandLabels[1], dash: [2, 4]),
      .init(
        value: Double(limit.limit),
        label: context.text("session_limits.8c6b2b8843") + AILimitStyle.k(limit.limit),
        color: AILimitStyle.limitLine, labelColor: AILimitStyle.bandLabels[2], dash: [6, 4]),
    ]
    if limit.hasSecondLimit {
      lines.append(
        .init(
          value: Double(limit.flatLimit),
          label: context.text("session_limits.8c6b2b8843") + AILimitStyle.k(limit.flatLimit),
          color: AILimitStyle.flatLine, dash: [6, 4]))
    }
    return lines
  }

  @objc private func expandClicked() { onExpandList?() }
  @objc private func prevClicked() { onStepSession?(-1) }
  @objc private func nextClicked() { onStepSession?(1) }
}
