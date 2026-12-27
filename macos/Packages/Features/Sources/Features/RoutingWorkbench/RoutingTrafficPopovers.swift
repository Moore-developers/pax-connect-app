import AppKit
import PaxCore
import PaxUI

/// 「流量分析」表格的自适应结构化 Liquid Glass 浮层（复用 `PaxPopoverCard` 视觉规范）。
/// 仅用于承载折叠/截断/多维证据的列（实际去向、最近命中规则、超长对象名）。
@MainActor
enum RoutingTrafficPopovers {
  private static func stackedRows(_ rows: [NSView]) -> NSView {
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 4
    for row in rows {
      row.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(row)
      row.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
      row.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
    }
    return stack
  }

  static func object(name: String, subtitle: String = "") -> NSView? {
    guard !name.isEmpty, name.count >= 18 || !subtitle.isEmpty else { return nil }
    return PaxPopoverCard.adaptiveContainer(
      views: [PaxPopoverCard.header(title: name, subtitle: subtitle)],
      spacing: 6, minWidth: 180, maxWidth: 340)
  }

  static func exit(for row: PaxCore.TrafficRow, context: PresentationContext) -> NSView? {
    let isEN = context.language == .english
    let known: [TrafficExit]
    if !row.exits.isEmpty {
      known = row.exits.filter { $0.direction == "proxy" || $0.direction == "direct" }
    } else if row.direction == "proxy" || row.direction == "direct" {
      var single = TrafficExit()
      single.direction = row.direction
      single.routeID = row.routeID
      single.routeName = row.routeName
      single.connections = row.connections
      single.upload = row.upload
      single.download = row.download
      known = [single]
    } else {
      known = []
    }
    guard !known.isEmpty || row.blockedCount > 0 else { return nil }

    let totalAllowedConns = known.reduce(UInt64(0)) { $0 &+ $1.connections }
    let totalBytes = known.reduce(UInt64(0)) { $0 &+ $1.upload &+ $1.download }
    let title = row.name.isEmpty ? context.text("connection_groups.exit") : row.name
    let subtitle: String
    if known.isEmpty {
      subtitle = isEN ? "Blocked connections only" : "仅含阻断记录"
    } else if totalAllowedConns > 0 {
      subtitle =
        isEN
        ? "\(known.count) \(known.count == 1 ? "exit" : "exits") · \(totalAllowedConns.formatted()) connections"
        : "\(known.count) 条去向 · 共 \(totalAllowedConns.formatted()) 个连接"
    } else {
      subtitle = isEN ? "\(known.count) \(known.count == 1 ? "exit" : "exits")" : "\(known.count) 条去向"
    }

    var views: [NSView] = [PaxPopoverCard.header(title: title, subtitle: subtitle)]

    if known.count > 1 || row.blockedCount > 0 {
      var metrics: [PaxPopoverCard.MetricItem] = []
      if row.bytesKnown && totalBytes > 0 {
        metrics.append(
          .init(
            label: isEN ? "Traffic" : "总流量",
            value: TrafficFormatting.bytes(totalBytes)))
      }
      if totalAllowedConns > 0 {
        metrics.append(
          .init(
            label: isEN ? "Connections" : "放行连接",
            value: totalAllowedConns.formatted()))
      }
      if row.blockedCount > 0 {
        metrics.append(
          .init(
            label: isEN ? "Blocked" : "阻断次数",
            value: row.blockedCount.formatted(),
            color: PaxTheme.DashboardColor.redLabel))
      }
      if !metrics.isEmpty {
        views.append(PaxPopoverCard.metricStrip(metrics))
      }
    }

    views.append(
      PaxPopoverCard.sectionHeader(
        leading: isEN ? "By Exit" : "去向分布",
        trailing: totalBytes > 0
          ? (isEN ? "Traffic / Conns" : "流量 / 连接")
          : (isEN ? "Connections" : "连接数")))

    var breakdownRows: [NSView] = []
    for (index, item) in known.prefix(6).enumerated() {
      let name = TrafficFormatting.actualConnection(
        direction: item.direction, route: item.routeName, context: context)
      let bytes = item.upload &+ item.download
      let value: String
      let share: String
      if bytes > 0 {
        value = TrafficFormatting.bytes(bytes)
        share =
          item.connections > 0
          ? (isEN ? "(\(item.connections.formatted()))" : "(\(item.connections.formatted()) 次)")
          : ""
      } else if item.connections > 0 {
        value = isEN ? item.connections.formatted() : "\(item.connections.formatted()) 次"
        share = ""
      } else {
        value = "—"
        share = ""
      }
      let dotColor =
        item.direction == "proxy"
        ? PaxTheme.Telemetry.proxyBarStart
        : PaxTheme.Telemetry.directBarStart
      breakdownRows.append(
        PaxPopoverCard.breakdownRow(
          dotColor: dotColor, title: name, value: value, share: share, highlighted: index == 0))
    }

    if row.blockedCount > 0 {
      let blockedValue =
        isEN ? row.blockedCount.formatted() : "\(row.blockedCount.formatted()) 次"
      breakdownRows.append(
        PaxPopoverCard.breakdownRow(
          dotColor: PaxTheme.DashboardColor.redLabel,
          title: context.text("flow.blocked"),
          value: blockedValue, share: "", highlighted: known.isEmpty))
    }

    views.append(stackedRows(breakdownRows))

    if known.count > 6 {
      let more = known.count - 6
      views.append(
        PaxPopoverCard.note(
          isEN
            ? "+\(more) more exits · Double-click row for details"
            : "另有 \(more) 条去向，双击行查看完整明细"))
    }

    return PaxPopoverCard.adaptiveContainer(
      views: views, spacing: 10, minWidth: 230, maxWidth: 380)
  }

  static func exit(for row: RoutingWorkbenchStore.TrafficRow, context: PresentationContext) -> NSView? {
    let names = row.route.split(separator: "\n").map(String.init)
    let summary = TrafficExitSummary.summarize(names: names, context: context)
    guard summary.primary != nil else { return nil }
    let isEN = context.language == .english
    let directLabel = context.text("common.direct")
    var views: [NSView] = [
      PaxPopoverCard.header(
        title: row.name,
        subtitle: isEN ? "\(summary.tooltipLines.count) exits" : "\(summary.tooltipLines.count) 条去向")
    ]
    let rows = summary.tooltipLines.prefix(6).enumerated().map { index, name in
      let dotColor =
        name == directLabel ? PaxTheme.Telemetry.directBarStart : PaxTheme.Telemetry.proxyBarStart
      return PaxPopoverCard.breakdownRow(
        dotColor: dotColor, title: name, value: "", share: "", highlighted: index == 0)
    }
    views.append(stackedRows(rows))
    return PaxPopoverCard.adaptiveContainer(
      views: views, spacing: 10, minWidth: 220, maxWidth: 360)
  }

  static func rule(for row: PaxCore.TrafficRow, context: PresentationContext) -> NSView? {
    let isEN = context.language == .english
    let bases = row.bases.filter { !$0.rule.isEmpty && $0.rule != "未记录" }
    let hasFallbackBasis = !row.basis.isEmpty && row.basis != "未记录"
    guard row.latestMatch != nil || !bases.isEmpty || hasFallbackBasis else { return nil }

    let packageTitle: String
    if let match = row.latestMatch {
      packageTitle = TrafficRuleFormatting.package(
        rule: match.rule, source: match.source, context: context)
    } else if let first = bases.first {
      packageTitle = TrafficRuleFormatting.package(
        rule: first.rule, source: first.source, context: context)
    } else if hasFallbackBasis {
      packageTitle = TrafficRuleFormatting.package(rule: row.basis, source: "", context: context)
    } else {
      packageTitle = context.text("traffic_details.d17db68e8a")
    }

    var subtitleParts: [String] = []
    if let match = row.latestMatch {
      let clock = TrafficFormatting.time(match.at)
      subtitleParts.append(isEN ? "Latest \(clock)" : "最近命中 \(clock)")
    }
    if bases.count == 1, let only = bases.first, only.connections > 0 {
      subtitleParts.append(
        isEN ? "\(only.connections.formatted()) hits" : "共 \(only.connections.formatted()) 次")
    } else if bases.count > 1 {
      subtitleParts.append(isEN ? "\(bases.count) rules" : "\(bases.count) 条规则")
    }

    var views: [NSView] = [
      PaxPopoverCard.header(
        title: packageTitle,
        subtitle: subtitleParts.joined(separator: " · "))
    ]

    var kvRows: [(label: String, value: String, monospaced: Bool)] = []
    if let match = row.latestMatch {
      let rawRule = match.rule.trimmingCharacters(in: .whitespacesAndNewlines)
      let cond = TrafficRuleFormatting.condition(
        rule: match.rule, source: match.source, context: context)
      if !rawRule.isEmpty && rawRule != "未记录" {
        kvRows.append((isEN ? "Rule" : "匹配规则", rawRule, true))
      } else if !cond.isEmpty {
        kvRows.append((isEN ? "Condition" : "触发条件", cond, false))
      }
      let source = match.source.trimmingCharacters(in: .whitespacesAndNewlines)
      if !source.isEmpty && source != packageTitle {
        kvRows.append((isEN ? "Source" : "规则来源", source, false))
      }
    } else if let first = bases.first {
      let rawRule = first.rule.trimmingCharacters(in: .whitespacesAndNewlines)
      if !rawRule.isEmpty {
        kvRows.append((isEN ? "Rule" : "匹配规则", rawRule, true))
      }
      let source = first.source.trimmingCharacters(in: .whitespacesAndNewlines)
      if !source.isEmpty && source != packageTitle {
        kvRows.append((isEN ? "Source" : "规则来源", source, false))
      }
    }
    if !kvRows.isEmpty {
      views.append(PaxPopoverCard.keyValueBlock(kvRows))
    }

    if bases.count > 1 {
      views.append(
        PaxPopoverCard.sectionHeader(
          leading: isEN ? "Matched Rules" : "历史命中分布",
          trailing: isEN ? "Conns" : "连接数"))
      let rows = bases.prefix(5).enumerated().map { index, basis in
        let pkg = TrafficRuleFormatting.package(
          rule: basis.rule, source: basis.source, context: context)
        let cond = TrafficRuleFormatting.condition(
          rule: basis.rule, source: basis.source, context: context)
        let title = cond.isEmpty ? pkg : "\(pkg) · \(cond)"
        let value =
          basis.connections > 0
          ? (isEN ? basis.connections.formatted() : "\(basis.connections.formatted()) 次")
          : "—"
        return PaxPopoverCard.breakdownRow(
          dotColor: index == 0 ? PaxTheme.Color.accent : PaxTheme.Color.textSecondary,
          title: title, value: value, share: "", highlighted: index == 0)
      }
      views.append(stackedRows(rows))
      if bases.count > 5 {
        views.append(
          PaxPopoverCard.note(
            isEN ? "+\(bases.count - 5) more rules" : "另有 \(bases.count - 5) 条命中规则"))
      }
    }

    return PaxPopoverCard.adaptiveContainer(
      views: views, spacing: 10, minWidth: 230, maxWidth: 380)
  }

  static func latency(for row: PaxCore.TrafficRow, context: PresentationContext) -> NSView? {
    let isEN = context.language == .english
    let p50 = row.p50MS
    let p95 = row.p95MS
    let latest =
      row.latencyKnown && row.latestLatencyMS > 0
      ? row.latestLatencyMS : (row.recentResponses.last?.milliseconds ?? 0)
    guard p50 > 0 || p95 > 0 || latest > 0 || row.failedCount > 0 || row.blockedCount > 0 else {
      return nil
    }
    func fmt(_ ms: UInt64) -> String {
      guard ms > 0 else { return "—" }
      if ms >= 1000 { return String(format: "%.2f s", Double(ms) / 1000.0) }
      return "\(ms) ms"
    }
    let sampleCount = max(Int(row.validLatencyCount), row.recentResponses.count)
    let subtitle =
      sampleCount > 0
      ? (isEN ? "\(sampleCount) samples" : "近 \(sampleCount) 次有效样本")
      : (isEN ? "Connection timing" : "连接建立耗时")
    var views: [NSView] = [
      PaxPopoverCard.header(
        title: isEN ? "Latency Distribution" : "连接建立延迟分布",
        subtitle: subtitle)
    ]
    let metrics: [PaxPopoverCard.MetricItem] = [
      .init(label: isEN ? "Median" : "典型延迟", value: fmt(p50 > 0 ? p50 : latest)),
      .init(label: isEN ? "High" : "高位延迟", value: fmt(p95)),
      .init(label: isEN ? "Latest" : "最近一次", value: fmt(latest)),
    ]
    views.append(PaxPopoverCard.metricStrip(metrics))
    if row.failedCount > 0 || row.blockedCount > 0 {
      let timeouts = row.failedCount > row.blockedCount ? row.failedCount - row.blockedCount : 0
      var parts: [String] = []
      if timeouts > 0 {
        parts.append(isEN ? "\(timeouts) failed" : "\(timeouts) 次失败/超时")
      }
      if row.blockedCount > 0 {
        parts.append(isEN ? "\(row.blockedCount) blocked" : "\(row.blockedCount) 次策略阻断")
      }
      views.append(PaxPopoverCard.note(parts.joined(separator: " · ")))
    } else {
      views.append(
        PaxPopoverCard.note(
          isEN
            ? "Table displays typical median latency so isolated spikes do not cause false alarms."
            : "主表默认展示中位延迟，避免单次偶发抖动引起误判。"))
    }
    return PaxPopoverCard.adaptiveContainer(
      views: views, spacing: 10, minWidth: 230, maxWidth: 340)
  }
}
