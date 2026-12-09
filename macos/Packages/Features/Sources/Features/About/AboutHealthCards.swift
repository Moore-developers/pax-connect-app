import AppKit
import PaxCore
import PaxUI

/// Full-width real-time system health grid using the shared `PaxLiveTrendChart` with hover readouts:
/// - Row 1 (2 cards): CPU Usage | CPU Temperature
/// - Row 2 (3 cards): Total Physical Memory | PaxConnect App Memory | pax-connectd Daemon Memory
/// - Row 3 (2 cards): Live Download Throughput | Live Upload Throughput
@MainActor
final class AboutPerformanceGridView: NSView {
  private let cpuTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .semibold))
  private let cpuBadge = PaxToneBadge("—", tone: .neutral)
  private let cpuMetric = PaxText.label("0.0%", font: PaxTheme.Typography.metric(size: 24, weight: .light))
  private let cpuChart = PaxLiveTrendChart()
  private let cpuDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  private let tempTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .semibold))
  private let tempBadge = PaxToneBadge("—", tone: .neutral)
  private let tempMetric = PaxText.label("—", font: PaxTheme.Typography.metric(size: 24, weight: .light))
  private let tempChart = PaxLiveTrendChart()
  private let tempDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  private let memTotalTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .semibold))
  private let memTotalBadge = PaxToneBadge("—", tone: .neutral)
  private let memTotalMetric = PaxText.label("0 MB", font: PaxTheme.Typography.metric(size: 24, weight: .light))
  private let memTotalChart = PaxLiveTrendChart()
  private let memTotalDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  private let memAppTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .semibold))
  private let memAppBadge = PaxToneBadge("—", tone: .neutral)
  private let memAppMetric = PaxText.label("0 MB", font: PaxTheme.Typography.metric(size: 24, weight: .light))
  private let memAppChart = PaxLiveTrendChart()
  private let memAppDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  private let memDaemonTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .semibold))
  private let memDaemonBadge = PaxToneBadge("—", tone: .neutral)
  private let memDaemonMetric = PaxText.label("—", font: PaxTheme.Typography.metric(size: 24, weight: .light))
  private let memDaemonChart = PaxLiveTrendChart()
  private let memDaemonDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  private let downTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .semibold))
  private let downBadge = PaxToneBadge("—", tone: .neutral)
  private let downMetric = PaxText.label("0 B/s", font: PaxTheme.Typography.metric(size: 24, weight: .light))
  private let downChart = PaxLiveTrendChart()
  private let downDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  private let upTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .semibold))
  private let upBadge = PaxToneBadge("—", tone: .neutral)
  private let upMetric = PaxText.label("0 B/s", font: PaxTheme.Typography.metric(size: 24, weight: .light))
  private let upChart = PaxLiveTrendChart()
  private let upDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)

  private var lastSnapshot: SystemPerformanceSnapshot?
  private var lastContext: PresentationContext = .chinese

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    let badges = [
      cpuBadge, tempBadge, memTotalBadge, memAppBadge, memDaemonBadge, downBadge, upBadge,
    ]
    for badge in badges { badge.compact = true }

    let charts = [
      cpuChart, tempChart, memTotalChart, memAppChart, memDaemonChart, downChart, upChart,
    ]
    for chart in charts {
      chart.translatesAutoresizingMaskIntoConstraints = false
      chart.heightAnchor.constraint(equalToConstant: 66).isActive = true
    }
    let details = [
      cpuDetail, tempDetail, memTotalDetail, memAppDetail, memDaemonDetail, downDetail, upDetail,
    ]
    for detail in details { detail.lineBreakMode = .byTruncatingTail }

    installHoverFormatters()

    let cpuCard = makeCard(
      header: makeHeader(symbol: "cpu", color: PaxTheme.Color.accent, title: cpuTitle, badge: cpuBadge),
      body: [cpuMetric, cpuChart, cpuDetail])
    let tempCard = makeCard(
      header: makeHeader(symbol: "thermometer.medium", color: PaxTheme.DashboardColor.amber, title: tempTitle, badge: tempBadge),
      body: [tempMetric, tempChart, tempDetail])

    let memTotalCard = makeCard(
      header: makeHeader(symbol: "memorychip", color: NSColor.systemPurple, title: memTotalTitle, badge: memTotalBadge),
      body: [memTotalMetric, memTotalChart, memTotalDetail])
    let memAppCard = makeCard(
      header: makeHeader(symbol: "macwindow", color: PaxTheme.Color.accent, title: memAppTitle, badge: memAppBadge),
      body: [memAppMetric, memAppChart, memAppDetail])
    let memDaemonCard = makeCard(
      header: makeHeader(symbol: "server.rack", color: PaxTheme.DashboardColor.green, title: memDaemonTitle, badge: memDaemonBadge),
      body: [memDaemonMetric, memDaemonChart, memDaemonDetail])

    let downCard = makeCard(
      header: makeHeader(symbol: "arrow.down.circle", color: PaxTheme.Color.accent, title: downTitle, badge: downBadge),
      body: [downMetric, downChart, downDetail])
    let upCard = makeCard(
      header: makeHeader(symbol: "arrow.up.circle", color: PaxTheme.DashboardColor.green, title: upTitle, badge: upBadge),
      body: [upMetric, upChart, upDetail])

    let row1 = makeRow([cpuCard, tempCard])
    let row2 = makeRow([memTotalCard, memAppCard, memDaemonCard])
    let row3 = makeRow([downCard, upCard])
    let grid = NSStackView(views: [row1, row2, row3])
    grid.orientation = .vertical
    grid.alignment = .leading
    grid.spacing = PaxTheme.Spacing.medium
    grid.translatesAutoresizingMaskIntoConstraints = false
    addSubview(grid)
    NSLayoutConstraint.activate([
      grid.leadingAnchor.constraint(equalTo: leadingAnchor),
      grid.trailingAnchor.constraint(equalTo: trailingAnchor),
      grid.topAnchor.constraint(equalTo: topAnchor),
      grid.bottomAnchor.constraint(equalTo: bottomAnchor),
      row1.widthAnchor.constraint(equalTo: grid.widthAnchor),
      row2.widthAnchor.constraint(equalTo: grid.widthAnchor),
      row3.widthAnchor.constraint(equalTo: grid.widthAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  private func installHoverFormatters() {
    cpuChart.hoverFormatter = { [weak self] idx, count, val in
      let ctx = self?.lastContext ?? .chinese
      return PaxLiveTrendHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        metricLabel: ctx.text("about.perf.cpu"),
        valueText: String(format: "%.1f%%", val))
    }
    tempChart.hoverFormatter = { [weak self] idx, count, val in
      let ctx = self?.lastContext ?? .chinese
      return PaxLiveTrendHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        metricLabel: ctx.text("about.perf.temp"),
        valueText: String(format: "%.1f °C", val))
    }
    memTotalChart.hoverFormatter = { [weak self] idx, count, val in
      let ctx = self?.lastContext ?? .chinese
      return PaxLiveTrendHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        metricLabel: ctx.text("about.perf.mem_total"),
        valueText: TrafficFormatting.bytes(UInt64(max(0, val) * 1024.0 * 1024.0)))
    }
    memAppChart.hoverFormatter = { [weak self] idx, count, val in
      let ctx = self?.lastContext ?? .chinese
      return PaxLiveTrendHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        metricLabel: ctx.text("about.perf.mem_app"),
        valueText: TrafficFormatting.bytes(UInt64(max(0, val) * 1024.0 * 1024.0)))
    }
    memDaemonChart.hoverFormatter = { [weak self] idx, count, val in
      let ctx = self?.lastContext ?? .chinese
      return PaxLiveTrendHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        metricLabel: ctx.text("about.perf.mem_daemon"),
        valueText: TrafficFormatting.bytes(UInt64(max(0, val) * 1024.0 * 1024.0)))
    }
    downChart.hoverFormatter = { [weak self] idx, count, val in
      let ctx = self?.lastContext ?? .chinese
      return PaxLiveTrendHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        metricLabel: ctx.text("about.perf.net_down"),
        valueText: Self.rateText(val * 1024.0))
    }
    upChart.hoverFormatter = { [weak self] idx, count, val in
      let ctx = self?.lastContext ?? .chinese
      return PaxLiveTrendHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        metricLabel: ctx.text("about.perf.net_up"),
        valueText: Self.rateText(val * 1024.0))
    }
  }

  private static func agoText(idx: Int, count: Int, context: PresentationContext) -> String {
    let ago = max(0, count - 1 - idx)
    return ago == 0
      ? context.text("about.perf.hover_now")
      : context.text("about.perf.hover_ago", ["seconds": "\(ago)"])
  }

  func apply(_ snap: SystemPerformanceSnapshot, context: PresentationContext) {
    lastContext = context
    setIf(cpuTitle, context.text("about.perf.cpu"))
    setIf(tempTitle, context.text("about.perf.temp"))
    setIf(memTotalTitle, context.text("about.perf.mem_total"))
    setIf(memAppTitle, context.text("about.perf.mem_app"))
    setIf(memDaemonTitle, context.text("about.perf.mem_daemon"))
    setIf(downTitle, context.text("about.perf.net_down"))
    setIf(upTitle, context.text("about.perf.net_up"))

    guard lastSnapshot != snap else { return }
    lastSnapshot = snap

    let windowCaption = context.text(
      "about.perf.window_samples", ["count": "\(max(snap.cpuHistory.count, 1))"])

    // Row 1: CPU & Temperature
    let cpu = snap.totalCPUPercent
    setIf(cpuMetric, String(format: "%.1f%%", cpu))
    let (cpuTone, cpuColor, cpuStateKey): (PaxToneBadge.Tone, NSColor, String) =
      cpu < 2.0 ? (.success, PaxTheme.DashboardColor.green, "about.perf.state_light")
      : cpu < 15.0 ? (.warning, PaxTheme.DashboardColor.amber, "about.perf.state_active")
      : (.error, PaxTheme.DashboardColor.red, "about.perf.state_high")
    setBadge(cpuBadge, text: context.text(cpuStateKey), tone: cpuTone)
    cpuChart.update(values: snap.cpuHistory, color: cpuColor, caption: windowCaption, minScale: 5)
    let daemonCPU = snap.daemonFound ? String(format: "%.1f%%", snap.daemonCPUPercent) : "—"
    setIf(
      cpuDetail,
      context.text(
        "about.perf.cpu_detail",
        ["app": String(format: "%.1f%%", snap.appCPUPercent), "daemon": daemonCPU]))

    let (tempTone, tempColor, tempStateKey) = thermalStatus(
      celsius: snap.cpuTempCelsius, state: snap.thermalState)
    setBadge(tempBadge, text: context.text(tempStateKey), tone: tempTone)
    if let c = snap.cpuTempCelsius {
      setIf(tempMetric, String(format: "%.1f °C", c))
      tempChart.update(
        values: snap.tempHistory, color: tempColor, caption: windowCaption,
        minScale: 10, baselineZero: false)
      setIf(
        tempDetail,
        context.text(
          "about.perf.temp_detail",
          ["state": context.text(thermalLabelKey(snap.thermalState))]))
    } else {
      setIf(tempMetric, context.text(thermalLabelKey(snap.thermalState)))
      tempChart.update(values: [], color: tempColor, caption: "", minScale: 10, baselineZero: false)
      setIf(tempDetail, context.text("about.perf.temp_fallback"))
    }

    // Row 2: Total Memory | App Memory | Daemon Memory
    let totalBytes = snap.totalMemoryBytes
    let totalMB = Double(totalBytes) / (1024.0 * 1024.0)
    setIf(memTotalMetric, TrafficFormatting.bytes(totalBytes))
    let (memTone, memStateKey): (PaxToneBadge.Tone, String) =
      totalMB < 500 ? (.success, "about.perf.state_normal")
      : totalMB < 900 ? (.warning, "about.perf.state_elevated")
      : (.error, "about.perf.state_high")
    setBadge(memTotalBadge, text: context.text(memStateKey), tone: memTone)
    memTotalChart.update(
      values: snap.memoryMBHistory, color: .systemPurple, caption: windowCaption,
      minScale: 32, baselineZero: false)
    setIf(memTotalDetail, context.text("about.perf.mem_total_detail"))

    let appPct = totalBytes > 0 ? Int((Double(snap.appMemoryBytes) / Double(totalBytes) * 100).rounded()) : 0
    setIf(memAppMetric, TrafficFormatting.bytes(snap.appMemoryBytes))
    setBadge(memAppBadge, text: "\(appPct)%", tone: .neutral)
    memAppChart.update(
      values: snap.appMemoryMBHistory, color: PaxTheme.Color.accent, caption: windowCaption,
      minScale: 16, baselineZero: false)
    setIf(memAppDetail, context.text("about.perf.mem_app_detail"))

    let daemonPct = totalBytes > 0 ? max(0, 100 - appPct) : 0
    setIf(
      memDaemonMetric,
      snap.daemonFound ? TrafficFormatting.bytes(snap.daemonMemoryBytes) : "—")
    setBadge(
      memDaemonBadge,
      text: snap.daemonFound ? "\(daemonPct)%" : context.text("about.disconnected"),
      tone: snap.daemonFound ? .success : .neutral)
    memDaemonChart.update(
      values: snap.daemonFound ? snap.daemonMemoryMBHistory : [],
      color: PaxTheme.DashboardColor.green, caption: windowCaption,
      minScale: 32, baselineZero: false)
    setIf(memDaemonDetail, context.text("about.perf.mem_daemon_detail"))

    // Row 3: Download | Upload
    let rx = max(0, snap.rxBytesPerSec)
    let peakRx = max(rx, (snap.rxKBpsHistory.max() ?? 0) * 1024.0)
    setIf(downMetric, Self.rateText(rx))
    downMetric.textColor = rx >= 1024 ? PaxTheme.Color.accent : .labelColor
    setBadge(
      downBadge,
      text: context.text(rx >= 1024 ? "about.perf.state_active" : "about.perf.state_idle"),
      tone: rx >= 1024 ? .success : .neutral)
    downChart.update(
      values: snap.rxKBpsHistory, color: PaxTheme.Color.accent,
      caption: context.text("about.perf.peak_single", ["peak": Self.rateText(peakRx)]),
      minScale: 32)
    setIf(downDetail, context.text("about.perf.net_down_detail"))

    let tx = max(0, snap.txBytesPerSec)
    let peakTx = max(tx, (snap.txKBpsHistory.max() ?? 0) * 1024.0)
    setIf(upMetric, Self.rateText(tx))
    upMetric.textColor = tx >= 1024 ? PaxTheme.DashboardColor.green : .labelColor
    setBadge(
      upBadge,
      text: context.text(tx >= 1024 ? "about.perf.state_active" : "about.perf.state_idle"),
      tone: tx >= 1024 ? .success : .neutral)
    upChart.update(
      values: snap.txKBpsHistory, color: PaxTheme.DashboardColor.green,
      caption: context.text("about.perf.peak_single", ["peak": Self.rateText(peakTx)]),
      minScale: 32)
    setIf(upDetail, context.text("about.perf.net_up_detail"))
  }

  private func thermalStatus(celsius: Double?, state: ProcessInfo.ThermalState) -> (
    PaxToneBadge.Tone, NSColor, String
  ) {
    if state == .critical || (celsius ?? 0) >= 80 {
      return (.error, PaxTheme.DashboardColor.red, "about.perf.temp_hot")
    }
    if state == .serious || state == .fair || (celsius ?? 0) >= 55 {
      return (.warning, PaxTheme.DashboardColor.amber, "about.perf.temp_warm")
    }
    return (.success, PaxTheme.DashboardColor.green, "about.perf.temp_cool")
  }

  private func thermalLabelKey(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: return "about.perf.thermal_nominal"
    case .fair: return "about.perf.thermal_fair"
    case .serious: return "about.perf.thermal_serious"
    case .critical: return "about.perf.thermal_critical"
    @unknown default: return "about.perf.thermal_nominal"
    }
  }

  private static func rateText(_ bytesPerSec: Double) -> String {
    let clamped = max(0, bytesPerSec)
    if clamped < 1024 { return "\(Int(clamped)) B/s" }
    return TrafficFormatting.bytes(UInt64(clamped)) + "/s"
  }

  private func makeHeader(
    symbol: String, color: NSColor, title: NSTextField, badge: PaxToneBadge
  ) -> NSView {
    let icon = NSImageView()
    if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
      let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
      icon.image = img.withSymbolConfiguration(cfg)
      icon.contentTintColor = color
    }
    let row = NSStackView(views: [icon, title, NSView(), badge])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 6
    return row
  }

  private func makeCard(header: NSView, body: [NSView]) -> PaxCard {
    let stack = NSStackView(views: [header] + body)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = PaxTheme.Spacing.tight
    for view in [header] + body {
      view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    let card = PaxCard(insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
    card.contentView = stack
    return card
  }

  private func makeRow(_ cards: [NSView]) -> NSStackView {
    let row = NSStackView(views: cards)
    row.orientation = .horizontal
    row.distribution = .fillEqually
    row.spacing = PaxTheme.Spacing.medium
    return row
  }

  private func setIf(_ label: NSTextField, _ value: String) {
    if label.stringValue != value { label.stringValue = value }
  }

  private func setBadge(_ badge: PaxToneBadge, text: String, tone: PaxToneBadge.Tone) {
    if badge.text != text { badge.text = text }
    if badge.tone != tone { badge.tone = tone }
  }
}
