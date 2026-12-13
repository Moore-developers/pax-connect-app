import AppKit
import PaxCore
import PaxUI

/// Consolidated 3-card real-time system health grid:
/// 1. System CPU Usage (0-100% normalized macOS CPU curve, top-right chip temp pill, Top 3 apps)
/// 2. Physical Memory (Pax app + daemon dual curve, host RAM share, 48s peak)
/// 3. Live Network (download + upload dual curve, physical NIC, 48s peak)
@MainActor
final class AboutPerformanceGridView: NSView {
  private let cpuCard = AboutTelemetryCardView(rowColors: [
    (PaxTheme.DashboardColor.green, .circle),
    (PaxTheme.Color.accent, .circle),
    (.secondaryLabelColor, .circle),
  ])
  private let memCard = AboutTelemetryCardView(rowColors: [
    (PaxTheme.Color.accent, .circle),
    (PaxTheme.DashboardColor.green, .circle),
    (.tertiaryLabelColor, .ring),
  ])
  private let netCard = AboutTelemetryCardView(rowColors: [
    (PaxTheme.Color.accent, .circle),
    (PaxTheme.DashboardColor.green, .circle),
    (.tertiaryLabelColor, .ring),
  ])

  private let grid = NSStackView()
  private var stackedWidthConstraints: [NSLayoutConstraint] = []
  private var isStackedVertically = false
  private var lastSnapshot: SystemPerformanceSnapshot?
  private var lastContext: PresentationContext = .chinese

  private static let compactBreakpoint: CGFloat = 740

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    grid.orientation = .horizontal
    grid.distribution = .fillEqually
    grid.alignment = .top
    grid.spacing = PaxTheme.Spacing.medium
    grid.translatesAutoresizingMaskIntoConstraints = false
    for card in [cpuCard, memCard, netCard] { grid.addArrangedSubview(card) }
    stackedWidthConstraints = [cpuCard, memCard, netCard].map {
      $0.widthAnchor.constraint(equalTo: grid.widthAnchor)
    }
    addSubview(grid)
    NSLayoutConstraint.activate([
      grid.leadingAnchor.constraint(equalTo: leadingAnchor),
      grid.trailingAnchor.constraint(equalTo: trailingAnchor),
      grid.topAnchor.constraint(equalTo: topAnchor),
      grid.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    wireInteractions()
    installHoverFormatters()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func layout() {
    super.layout()
    let shouldStack = bounds.width > 1 && bounds.width < Self.compactBreakpoint
    if shouldStack != isStackedVertically {
      isStackedVertically = shouldStack
      grid.orientation = shouldStack ? .vertical : .horizontal
      grid.distribution = shouldStack ? .fill : .fillEqually
      grid.alignment = shouldStack ? .leading : .top
      if shouldStack {
        NSLayoutConstraint.activate(stackedWidthConstraints)
      } else {
        NSLayoutConstraint.deactivate(stackedWidthConstraints)
      }
    }
  }

  private func wireInteractions() {
    // Hovering Memory / Network series rows highlights the corresponding curve on the chart.
    memCard.rows[0].onHoverChange = { [weak self] h in
      self?.memCard.chart.highlightedSeriesIndex = h ? 0 : nil
    }
    memCard.rows[1].onHoverChange = { [weak self] h in
      self?.memCard.chart.highlightedSeriesIndex = h ? 1 : nil
    }
    netCard.rows[0].onHoverChange = { [weak self] h in
      self?.netCard.chart.highlightedSeriesIndex = h ? 0 : nil
    }
    netCard.rows[1].onHoverChange = { [weak self] h in
      self?.netCard.chart.highlightedSeriesIndex = h ? 1 : nil
    }
  }

  private func installHoverFormatters() {
    cpuCard.chart.multiHoverFormatter = { [weak self] idx, count, values in
      let ctx = self?.lastContext ?? .chinese
      let title = Self.agoText(idx: idx, count: count, context: ctx)
      let color = self?.currentCPUColor() ?? PaxTheme.DashboardColor.green
      return PaxLiveTrendMultiHoverInfo(
        title: title,
        entries: [
          PaxLiveTrendHoverEntry(
            color: color, label: ctx.text("about.perf.cpu_system"),
            valueText: String(format: "%.1f%%", values.first ?? 0))
        ])
    }

    memCard.chart.multiHoverFormatter = { [weak self] idx, count, values in
      let ctx = self?.lastContext ?? .chinese
      let appBytes = UInt64(max(0, values.indices.contains(0) ? values[0] : 0) * 1024.0 * 1024.0)
      let daemonBytes = UInt64(max(0, values.indices.contains(1) ? values[1] : 0) * 1024.0 * 1024.0)
      return PaxLiveTrendMultiHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        entries: [
          PaxLiveTrendHoverEntry(
            color: PaxTheme.Color.accent, label: ctx.text("about.perf.mem_app"),
            valueText: TrafficFormatting.bytes(appBytes)),
          PaxLiveTrendHoverEntry(
            color: PaxTheme.DashboardColor.green, label: ctx.text("about.perf.mem_daemon"),
            valueText: TrafficFormatting.bytes(daemonBytes)),
        ])
    }

    netCard.chart.multiHoverFormatter = { [weak self] idx, count, values in
      let ctx = self?.lastContext ?? .chinese
      let rx = max(0, values.indices.contains(0) ? values[0] : 0) * 1024.0
      let tx = max(0, values.indices.contains(1) ? values[1] : 0) * 1024.0
      return PaxLiveTrendMultiHoverInfo(
        title: Self.agoText(idx: idx, count: count, context: ctx),
        entries: [
          PaxLiveTrendHoverEntry(
            color: PaxTheme.Color.accent, label: ctx.text("about.perf.net_down"),
            valueText: Self.rateText(rx)),
          PaxLiveTrendHoverEntry(
            color: PaxTheme.DashboardColor.green, label: ctx.text("about.perf.net_up"),
            valueText: Self.rateText(tx)),
        ])
    }
  }

  func apply(_ snap: SystemPerformanceSnapshot, context: PresentationContext) {
    lastContext = context
    setIf(cpuCard.titleLabel, context.text("about.perf.cpu_short"))
    setIf(memCard.titleLabel, context.text("about.perf.memory_short"))
    setIf(netCard.titleLabel, context.text("about.perf.net_short"))

    guard lastSnapshot != snap else { return }
    lastSnapshot = snap

    renderCPU(snap, context: context)
    renderMemory(snap, context: context)
    renderNetwork(snap, context: context)
  }

  private func renderCPU(_ snap: SystemPerformanceSnapshot, context ctx: PresentationContext) {
    let sysCPU = snap.systemCPUPercent
    let peakCPU = max(sysCPU, snap.systemCPUHistory.max() ?? 0)
    let (_, cpuColor, _) = cpuStatus(sysCPU)

    setIf(cpuCard.primaryMetric, String(format: "%.1f%%", sysCPU))
    setIf(
      cpuCard.secondaryMeta,
      ctx.text("about.perf.cpu_peak_short", ["peak": String(format: "%.1f%%", peakCPU)]))

    // Calm plain-text temperature in top-right; only tints amber/red when actually warm/hot.
    if let celsius = snap.cpuTempCelsius {
      setIf(cpuCard.eyebrowMeta, String(format: "%.1f °C", celsius))
      cpuCard.eyebrowMeta.textColor =
        celsius >= 80 ? PaxTheme.DashboardColor.red
        : celsius >= 65 ? PaxTheme.DashboardColor.amber
        : .secondaryLabelColor
    } else if snap.thermalState != .nominal {
      setIf(cpuCard.eyebrowMeta, ctx.text(thermalLabelKey(snap.thermalState)))
      cpuCard.eyebrowMeta.textColor = PaxTheme.DashboardColor.amber
    } else {
      setIf(cpuCard.eyebrowMeta, "")
    }

    let rankColors: [NSColor] = [cpuColor, PaxTheme.Color.accent, .secondaryLabelColor]
    for i in 0..<3 {
      if i < snap.topCPUProcesses.count {
        let proc = snap.topCPUProcesses[i]
        cpuCard.rows[i].configure(
          color: rankColors[i], shape: .circle,
          title: proc.name,
          valueText: String(format: "%.1f%%", proc.cpuPercent))
      } else {
        cpuCard.rows[i].configure(
          color: .tertiaryLabelColor, shape: .ring,
          title: "—", valueText: "—", muted: true)
      }
    }

    cpuCard.chart.update(
      series: [PaxLiveTrendSeries(values: snap.systemCPUHistory, color: cpuColor, fillArea: true)],
      minScale: 20, baselineZero: true)
  }

  private func renderMemory(_ snap: SystemPerformanceSnapshot, context: PresentationContext) {
    let totalBytes = snap.totalMemoryBytes
    let totalMB = Double(totalBytes) / (1024.0 * 1024.0)
    let peakMB = max(totalMB, snap.memoryMBHistory.max() ?? 0)
    let peakBytes = UInt64(max(0, peakMB) * 1024.0 * 1024.0)

    setIf(memCard.primaryMetric, TrafficFormatting.bytes(totalBytes))
    let hostShare =
      snap.totalPhysicalMemoryBytes > 0
      ? Double(totalBytes) / Double(snap.totalPhysicalMemoryBytes) * 100.0 : 0
    setIf(
      memCard.secondaryMeta,
      context.text("about.perf.mem_host_share", ["pct": String(format: "%.1f", hostShare)]))

    setIf(memCard.eyebrowMeta, context.text("about.perf.mem_scope"))
    memCard.eyebrowMeta.textColor =
      totalMB >= 900 ? PaxTheme.DashboardColor.red
      : totalMB >= 500 ? PaxTheme.DashboardColor.amber
      : .secondaryLabelColor

    memCard.rows[0].configure(
      color: PaxTheme.Color.accent,
      shape: .circle,
      title: context.text("about.perf.mem_app"),
      valueText: TrafficFormatting.bytes(snap.appMemoryBytes))
    memCard.rows[1].configure(
      color: PaxTheme.DashboardColor.green,
      shape: .circle,
      title: context.text("about.perf.mem_daemon"),
      valueText: snap.daemonFound
        ? TrafficFormatting.bytes(snap.daemonMemoryBytes)
        : context.text("about.disconnected"),
      muted: !snap.daemonFound)
    memCard.rows[2].configure(
      color: .tertiaryLabelColor,
      shape: .ring,
      title: context.text("about.perf.peak_label"),
      valueText: TrafficFormatting.bytes(peakBytes),
      muted: true)

    var series: [PaxLiveTrendSeries] = [
      PaxLiveTrendSeries(
        values: snap.appMemoryMBHistory, color: PaxTheme.Color.accent, fillArea: true)
    ]
    if snap.daemonFound {
      series.append(
        PaxLiveTrendSeries(
          values: snap.daemonMemoryMBHistory, color: PaxTheme.DashboardColor.green, fillArea: false))
    }
    memCard.chart.update(series: series, minScale: 16, baselineZero: false)
  }

  private func renderNetwork(_ snap: SystemPerformanceSnapshot, context: PresentationContext) {
    let rx = max(0, snap.rxBytesPerSec)
    let tx = max(0, snap.txBytesPerSec)
    let total = rx + tx
    let peakRx = max(rx, (snap.rxKBpsHistory.max() ?? 0) * 1024.0)
    let peakTx = max(tx, (snap.txKBpsHistory.max() ?? 0) * 1024.0)

    setIf(netCard.primaryMetric, Self.rateText(total))
    setIf(netCard.secondaryMeta, context.text("about.perf.net_nic"))

    let active = total >= 1024
    setIf(
      netCard.eyebrowMeta,
      context.text(active ? "about.perf.state_active" : "about.perf.state_idle"))
    netCard.eyebrowMeta.textColor = active ? PaxTheme.DashboardColor.green : .secondaryLabelColor

    netCard.rows[0].configure(
      color: PaxTheme.Color.accent,
      shape: .circle,
      title: context.text("about.perf.net_down"),
      valueText: Self.rateText(rx))
    netCard.rows[1].configure(
      color: PaxTheme.DashboardColor.green,
      shape: .circle,
      title: context.text("about.perf.net_up"),
      valueText: Self.rateText(tx))
    netCard.rows[2].configure(
      color: .tertiaryLabelColor,
      shape: .ring,
      title: context.text("about.perf.peak_label"),
      valueText: context.text(
        "about.perf.net_peak_short",
        ["down": Self.rateText(peakRx), "up": Self.rateText(peakTx)]),
      muted: true)

    netCard.chart.update(
      series: [
        PaxLiveTrendSeries(
          values: snap.rxKBpsHistory, color: PaxTheme.Color.accent, fillArea: true),
        PaxLiveTrendSeries(
          values: snap.txKBpsHistory, color: PaxTheme.DashboardColor.green, fillArea: false),
      ],
      minScale: 32, baselineZero: true)
  }

  private func currentCPUColor() -> NSColor {
    cpuStatus(lastSnapshot?.systemCPUPercent ?? 0).1
  }

  private func cpuStatus(_ cpu: Double) -> (PaxToneBadge.Tone, NSColor, String) {
    if cpu < 35.0 { return (.success, PaxTheme.DashboardColor.green, "about.perf.state_light") }
    if cpu < 70.0 { return (.warning, PaxTheme.DashboardColor.amber, "about.perf.state_active") }
    return (.error, PaxTheme.DashboardColor.red, "about.perf.state_high")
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

  private static func agoText(idx: Int, count: Int, context: PresentationContext) -> String {
    let ago = max(0, count - 1 - idx)
    return ago == 0
      ? context.text("about.perf.hover_now")
      : context.text("about.perf.hover_ago", ["seconds": "\(ago)"])
  }

  private static func rateText(_ bytesPerSec: Double) -> String {
    let clamped = max(0, bytesPerSec)
    if clamped < 1024 { return "\(Int(clamped)) B/s" }
    return TrafficFormatting.bytes(UInt64(clamped)) + "/s"
  }

  private func setIf(_ label: NSTextField, _ value: String) {
    if label.stringValue != value { label.stringValue = value }
  }
}
