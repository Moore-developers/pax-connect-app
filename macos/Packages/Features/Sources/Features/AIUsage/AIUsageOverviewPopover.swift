import AppKit
import PaxCore
import PaxUI

/// Figure-1 styled 120fps overview popover for the top 4 KPI cards in AI Usage Overview.
@MainActor
final class AIUsageOverviewPopoverView: NSView {
  struct Fingerprint: Hashable {
    let kind: Int
    let intervalStart: TimeInterval
    let intervalEnd: TimeInterval
    let requestCount: Int
    let totalTokens: Int
    let invalidation: UInt64
    let locale: String
  }

  private let contentWidth: CGFloat
  private let root = NSStackView()
  private let bodyHost = NSStackView()
  private let tabs: PaxTabs
  private let modelRows: [NSView]
  private let clientRows: [NSView]
  private let modelSectionTitle: String
  private let clientSectionTitle: String
  private let valueColumnTitle: String
  var onResize: (() -> Void)?

  init(
    store: AIUsageStore,
    kind: AIUsageDetailController.Kind,
    context: PresentationContext,
    width: CGFloat
  ) {
    self.contentWidth = width
    let isEN = context.language == .english
    let s = store.summary

    let title: String
    let metricItems: [PaxPopoverCard.MetricItem]
    switch kind {
    case .cost:
      title = context.text("ai_projection.dd4e402aba")
      let costs = s.officialCosts
      let ordinary = costs.indices.contains(0) ? AIUsageFormatting.cost(costs[0], precision: 3) : "—"
      let cacheRead = costs.indices.contains(1) ? AIUsageFormatting.cost(costs[1], precision: 3) : "—"
      let output = costs.indices.contains(3) ? AIUsageFormatting.cost(costs[3], precision: 3) : "—"
      let fourth: PaxPopoverCard.MetricItem =
        s.hasChannelEstimate
        ? .init(label: isEN ? "Channel" : "渠道折算", value: s.costLabel)
        : .init(label: context.text("session_limits.1ded6559f6"), value: cacheRead)
      metricItems = [
        .init(label: isEN ? "Total" : "总费用", value: s.officialCostLabel),
        .init(label: context.text("session_limits.faa58c14d8"), value: ordinary, color: PaxTheme.Color.warning),
        .init(label: context.text("dashboard_value.output"), value: output, color: PaxTheme.DashboardColor.greenLabel),
        fourth,
      ]
      valueColumnTitle = isEN ? "Cost / Share" : "费用 / 占比"
    case .tokens:
      title = context.text("ai_usage.detail.tokens")
      metricItems = [
        .init(label: isEN ? "Total" : "总 Token", value: AIUsageFormatting.tokens(s.tokens)),
        .init(label: context.text("session_limits.faa58c14d8"), value: AIUsageFormatting.tokens(s.ordinary), color: PaxTheme.Color.warning),
        .init(label: context.text("session_limits.1ded6559f6"), value: AIUsageFormatting.tokens(s.read), color: PaxTheme.DashboardColor.greenLabel),
        .init(label: isEN ? "Cache Hit" : "缓存命中", value: AIUsageFormatting.percent(s.cache)),
      ]
      valueColumnTitle = isEN ? "Tokens / Share" : "Token / 占比"
    case .requests:
      title = context.text("ai_usage.detail.requests")
      metricItems = [
        .init(label: isEN ? "Requests" : "请求次数", value: "\(s.count)"),
        .init(label: context.text("dashboard_value.success"), value: "\(s.success)", color: PaxTheme.DashboardColor.greenLabel),
        .init(
          label: context.text("event.result.failed"), value: "\(s.failed)",
          color: s.failed > 0 ? PaxTheme.DashboardColor.redLabel : nil),
        .init(label: context.text("ai_usage.success_rate"), value: AIUsageFormatting.percent(s.successRate)),
      ]
      valueColumnTitle = isEN ? "Requests / Share" : "次数 / 占比"
    default:
      title = ""
      metricItems = []
      valueColumnTitle = ""
    }

    let lower = store.interval.lowerBound
    let upper = store.interval.upperBound.addingTimeInterval(-1)
    let subtitle =
      Calendar.current.isDate(lower, inSameDayAs: upper)
      ? AIUsageFormatting.date(lower)
      : AIUsageFormatting.date(lower) + " – " + AIUsageFormatting.date(upper)

    self.modelSectionTitle = isEN ? "By Model" : "按模型分布"
    self.clientSectionTitle = isEN ? "By Client" : "按客户端分布"
    self.tabs = PaxTabs([isEN ? "By Model" : "按模型", isEN ? "By Client" : "按客户端"], style: .tabs)
    self.tabs.distributesEqually = true

    // Use store.ranking & store.usageSummary(client:) which are backed by overview buckets
    // (store.selected is only populated on the Logs page, not on Overview).
    let modelGroups: [(String, AIUsageSummary)] = store.ranking.map { ($0.0.name, $0.1) }
    let clientGroups: [(String, AIUsageSummary)] = AIClient.allCases.compactMap { client in
      let sum = store.usageSummary(client: client)
      guard sum.count > 0 || sum.tokens > 0 else { return nil }
      return (client.rawValue, sum)
    }

    self.modelRows = Self.buildRows(
      groups: modelGroups, kind: kind, totalSummary: s, width: width, isEN: isEN)
    self.clientRows = Self.buildRows(
      groups: clientGroups, kind: kind, totalSummary: s, width: width, isEN: isEN)

    super.init(frame: .zero)

    root.orientation = .vertical
    root.alignment = .leading
    root.spacing = 12
    root.translatesAutoresizingMaskIntoConstraints = false
    addSubview(root)
    NSLayoutConstraint.activate([
      root.leadingAnchor.constraint(equalTo: leadingAnchor),
      root.trailingAnchor.constraint(equalTo: trailingAnchor),
      root.topAnchor.constraint(equalTo: topAnchor),
      root.bottomAnchor.constraint(equalTo: bottomAnchor),
      widthAnchor.constraint(equalToConstant: width),
    ])

    root.addArrangedSubview(PaxPopoverCard.header(title: title, subtitle: subtitle, width: width))
    root.addArrangedSubview(PaxPopoverCard.metricStrip(metricItems, width: width))

    tabs.widthAnchor.constraint(equalToConstant: width).isActive = true
    tabs.heightAnchor.constraint(equalToConstant: PaxTheme.Dashboard.tabHeight).isActive = true
    tabs.onSelect = { [weak self] index in
      self?.selectTab(index)
    }
    root.addArrangedSubview(tabs)

    bodyHost.orientation = .vertical
    bodyHost.alignment = .leading
    bodyHost.spacing = 6
    root.addArrangedSubview(bodyHost)

    selectTab(0, notifyResize: false)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  private func selectTab(_ index: Int, notifyResize: Bool = true) {
    for view in bodyHost.arrangedSubviews {
      bodyHost.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    let sectionTitle = index == 0 ? modelSectionTitle : clientSectionTitle
    let rows = index == 0 ? modelRows : clientRows
    bodyHost.addArrangedSubview(
      PaxPopoverCard.sectionHeader(
        leading: sectionTitle, trailing: valueColumnTitle, width: contentWidth))
    for row in rows {
      bodyHost.addArrangedSubview(row)
    }
    if notifyResize {
      layoutSubtreeIfNeeded()
      onResize?()
    }
  }

  private static func buildRows(
    groups: [(String, AIUsageSummary)],
    kind: AIUsageDetailController.Kind,
    totalSummary: AIUsageSummary,
    width: CGFloat,
    isEN: Bool
  ) -> [NSView] {
    let metricValue: (AIUsageSummary) -> Double = { sum in
      switch kind {
      case .cost: return sum.officialCosts.reduce(0, +)
      case .tokens: return Double(sum.tokens)
      case .requests: return Double(sum.count)
      default: return 0
      }
    }
    let total = max(metricValue(totalSummary), 0.000001)
    let sorted = groups.sorted { metricValue($0.1) > metricValue($1.1) }.prefix(6)
    if sorted.isEmpty {
      let empty = NSTextField(labelWithString: isEN ? "No records in this range" : "当前时间范围内暂无记录")
      empty.font = PaxTheme.Typography.caption()
      empty.textColor = PaxTheme.Color.textSecondary
      return [empty]
    }
    let palette: [NSColor] = [
      PaxTheme.DashboardColor.greenLabel,
      PaxTheme.Color.warning,
      PaxTheme.Color.accent,
      .systemPurple,
      .systemTeal,
      .secondaryLabelColor,
    ]
    return sorted.enumerated().map { idx, entry in
      let (name, sum) = entry
      let val = metricValue(sum)
      let pct = Int((val / total * 100).rounded())
      let formatted: String
      switch kind {
      case .cost: formatted = sum.officialCostLabel
      case .tokens: formatted = AIUsageFormatting.tokens(sum.tokens)
      case .requests: formatted = "\(sum.count)"
      default: formatted = "—"
      }
      return PaxPopoverCard.breakdownRow(
        dotColor: palette[idx % palette.count],
        title: name.isEmpty ? (isEN ? "Unknown" : "未知") : name,
        value: formatted,
        share: "(\(pct)%)",
        highlighted: idx == 0,
        width: width)
    }
  }
}
