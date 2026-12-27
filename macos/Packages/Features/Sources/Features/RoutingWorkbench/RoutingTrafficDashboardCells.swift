import AppKit
import PaxCore
import PaxUI

enum DashboardColumnFormatting {
  static func relativeTime(_ date: Date?, now: Date = Date(), context: PresentationContext) -> String {
    guard let date, date.timeIntervalSince1970 > 0 else { return "" }
    let delta = max(0, Int(now.timeIntervalSince(date)))
    let isEN = context.language == .english
    if delta < 15 { return isEN ? "Just now" : "刚刚" }
    if delta < 60 { return isEN ? "\(delta)s ago" : "\(delta)秒前" }
    let mins = delta / 60
    if mins < 60 { return isEN ? "\(mins)m ago" : "\(mins)分钟前" }
    let hours = mins / 60
    if hours < 24 { return isEN ? "\(hours)h ago" : "\(hours)小时前" }
    return isEN ? "Earlier" : "较早"
  }

  static func shortRule(
    _ match: TrafficRoutingMatch?, fallback: String = "", extraCount: Int = 0,
    context: PresentationContext
  ) -> String {
    let raw = match.map { TrafficRuleFormatting.latestTitle($0, context: context) } ?? fallback
    let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? raw
    let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
    let isEN = context.language == .english
    let base: String
    if trimmed.isEmpty || trimmed == "—" || trimmed == "未记录" {
      base = isEN ? "Default Route" : "默认线路"
    } else if trimmed == "默认线路" || trimmed == "Default Route" || trimmed == "Default" {
      base = isEN ? "Default Route" : "默认线路"
    } else if trimmed.hasPrefix("优先规则：") || trimmed.hasPrefix("优先规则:") {
      let rest = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
      base = rest.isEmpty ? "优先规则" : "优先 · \(rest)"
    } else if trimmed.hasPrefix("Geo 分流：") || trimmed.hasPrefix("Geo 分流:") {
      let rest = trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces)
      base = rest.isEmpty ? "Geo 规则" : "Geo · \(rest)"
    } else {
      base = trimmed
    }
    if extraCount > 1 {
      return isEN ? "\(base) · \(extraCount) rules" : "\(base) · 等 \(extraCount) 条"
    }
    return base
  }

  static func latencyText(_ ms: UInt64?) -> String {
    guard let ms, ms > 0 else { return "—" }
    if ms >= 1000 {
      return String(format: "%.1f s", Double(ms) / 1000.0)
    }
    return "\(ms) ms"
  }
}

@MainActor
enum TelemetryCellProjection {
  static func identitySubtitle(
    fact: PaxCore.TrafficRow?, fallbackConns: Int, dimension: RoutingWorkbenchStore.Dimension,
    referenceNow: Date, context: PresentationContext
  ) -> String {
    let isEN = context.language == .english
    let conns = fact?.connections ?? UInt64(max(0, fallbackConns))
    let recency = DashboardColumnFormatting.relativeTime(
      fact?.lastActiveAt, now: referenceNow, context: context)

    if fact?.kind == "dns" {
      if let src = fact?.sourceLabel, !src.isEmpty {
        return recency.isEmpty ? src : "\(recency) · \(src)"
      }
      let q = isEN ? "\(conns.formatted()) queries" : "\(conns.formatted()) 次解析"
      return recency.isEmpty ? q : "\(recency) · \(q)"
    }
    if dimension == .domain, let appSummary = fact?.sourceLabel, !appSummary.isEmpty,
      appSummary != fact?.name
    {
      var parts: [String] = []
      if !recency.isEmpty { parts.append(recency) }
      parts.append(appSummary)
      if conns > 0 {
        parts.append(isEN ? "\(conns.formatted()) conns" : "\(conns.formatted()) 连接")
      }
      return parts.joined(separator: " · ")
    }
    if dimension == .system, let src = fact?.sourceLabel, !src.isEmpty, src != fact?.name {
      if conns > 0 {
        let c = isEN ? "\(conns.formatted()) conns" : "\(conns.formatted()) 连接"
        return "\(src) · \(c)"
      }
      return src
    }
    var parts: [String] = []
    if !recency.isEmpty { parts.append(recency) }
    if conns > 0 {
      parts.append(isEN ? "\(conns.formatted()) conns" : "\(conns.formatted()) 连接")
    }
    return parts.joined(separator: " · ")
  }

  static func routeModel(
    fact: PaxCore.TrafficRow?, fallbackRow: RoutingWorkbenchStore.TrafficRow?,
    dimension: RoutingWorkbenchStore.Dimension, store: RoutingWorkbenchStore,
    context: PresentationContext
  ) -> TelemetryRouteCell.Model {
    let isEN = context.language == .english
    let summary: TrafficExitSummary
    if let fact {
      summary = TrafficExitSummary.summarize(fact, context: context)
    } else if let fallbackRow {
      let names = fallbackRow.route.split(separator: "\n").map(String.init)
      summary = TrafficExitSummary.summarize(names: names, context: context)
    } else {
      summary = TrafficExitSummary.summarize(names: [], context: context)
    }

    let primaryName =
      summary.primary?.name ?? (isEN ? "Unrecorded" : "去向未记录")
    let primaryDir = summary.primary?.direction ?? "unknown"

    // Build proportional multi-exit segments (proxy / direct / blocked) for the recessed split groove.
    var segments: [TelemetryRouteCell.Segment] = []
    var overflowText = ""
    if let fact {
      var bucketWeights: [(dir: String, weight: Double, label: String)] = []
      let knownExits = fact.exits.filter { $0.direction == "proxy" || $0.direction == "direct" }
      for ex in knownExits {
        let bytes = Double(ex.upload &+ ex.download)
        let w = bytes > 0 ? bytes : Double(max(1, ex.connections))
        let lbl = TrafficFormatting.actualConnection(
          direction: ex.direction, route: ex.routeName, context: context)
        bucketWeights.append((ex.direction, w, lbl))
      }
      if fact.blockedCount > 0 {
        let existingSum = bucketWeights.reduce(0.0) { $0 + $1.weight }
        let blockedWeight =
          existingSum > 0 ? max(existingSum * 0.12, Double(fact.blockedCount)) : Double(fact.blockedCount)
        bucketWeights.append(("blocked", blockedWeight, context.text("flow.blocked")))
      }
      if bucketWeights.count > 1 {
        let totalW = max(1, bucketWeights.reduce(0.0) { $0 + $1.weight })
        segments = bucketWeights.prefix(3).map {
          .init(direction: $0.dir, fraction: $0.weight / totalW)
        }
        if bucketWeights.count == 2 {
          let second = bucketWeights[1]
          overflowText =
            second.dir == "direct"
            ? (isEN ? "+Direct" : "+直连")
            : second.dir == "blocked"
              ? (isEN ? "+Blocked" : "+阻断")
              : (isEN ? "+1 route" : "+1 线路")
        } else {
          overflowText =
            isEN ? "+\(bucketWeights.count - 1) split" : "+\(bucketWeights.count - 1) 分流"
        }
      }
    } else if let overflow = summary.overflow {
      switch overflow {
      case .direct(let text): overflowText = text
      case .count(let n): overflowText = isEN ? "+\(n) split" : "+\(n) 分流"
      }
    }

    var seenRules = Set<String>()
    let distinctRuleCount = (fact?.bases ?? []).filter {
      !$0.rule.isEmpty && $0.rule != "未记录" && seenRules.insert("\($0.source)\u{0}\($0.rule)").inserted
    }.count
    let fallbackBasis =
      fact?.basis.isEmpty == false ? (fact?.basis ?? "") : (fallbackRow?.basisTitle ?? "")
    let ruleSubtitle = DashboardColumnFormatting.shortRule(
      fact?.latestMatch, fallback: fallbackBasis, extraCount: distinctRuleCount, context: context)

    return TelemetryRouteCell.Model(
      primaryName: primaryName,
      primaryDirection: primaryDir,
      segments: segments,
      overflowLabel: overflowText,
      ruleSubtitle: ruleSubtitle)
  }

  static func latencyModel(
    fact: PaxCore.TrafficRow?, fallbackRow: RoutingWorkbenchStore.TrafficRow?,
    showSparkline: Bool, context: PresentationContext
  ) -> TelemetryLatencyCell.Model {
    let isEN = context.language == .english
    let blockedCount = fact?.blockedCount ?? 0
    let failedCount = fact?.failedCount ?? 0
    let nonBlockedFail = failedCount > blockedCount ? failedCount - blockedCount : 0
    let totalBytes = (fact?.upload ?? 0) &+ (fact?.download ?? 0)
    let isBlockedOnly =
      blockedCount > 0 && totalBytes == 0
      && (fact?.exits.allSatisfy { $0.direction == "blocked" || $0.direction.isEmpty } ?? false)

    if isBlockedOnly {
      return .init(
        text: "—",
        rawMS: nil,
        slotStyle: .plainMuted,
        subNote: "",
        subTone: .muted,
        sparkline: [],
        sparklineDirect: false)
    }

    // Prefer P50 median latency (locked decision #3); fall back to latest sample if P50 absent.
    let p50: UInt64?
    if let fact {
      if fact.p50MS > 0 {
        p50 = fact.p50MS
      } else if fact.latencyKnown && fact.latestLatencyMS > 0 {
        p50 = fact.latestLatencyMS
      } else if let last = fact.recentResponses.last?.milliseconds, last > 0 {
        p50 = last
      } else {
        p50 = nil
      }
    } else if let raw = fallbackRow?.latestLatency
      ?? fallbackRow?.establishment.last(where: { $0.value != nil })?.value,
      raw > 0
    {
      p50 = UInt64(raw.rounded())
    } else {
      p50 = nil
    }

    let conns = fact?.connections ?? UInt64(fallbackRow?.count ?? 0)
    let failRatio = conns > 0 ? Double(nonBlockedFail) / Double(conns) : 0
    let isDirect = (fact?.exits.first?.direction ?? fact?.direction) == "direct"

    // No latency measurement + failures → explicit "全部超时" slot (eliminates nonsense "● —").
    if p50 == nil && nonBlockedFail > 0 {
      let note =
        conns >= nonBlockedFail && conns > 0
        ? (isEN ? "\(nonBlockedFail)/\(conns) timeout" : "\(nonBlockedFail)/\(conns) 超时")
        : (isEN ? "\(nonBlockedFail) failed" : "\(nonBlockedFail) 失败")
      return .init(
        text: isEN ? "Timed out" : "全部超时",
        rawMS: nil,
        slotStyle: .allTimeout,
        subNote: note,
        subTone: .muted,
        sparkline: [],
        sparklineDirect: isDirect)
    }

    // Decoupled speed tone: ONLY latency value colors the meter slot (36 ms stays calm slate!).
    let warnThreshold: UInt64 = isDirect ? 260 : 1500
    let errorThreshold: UInt64 = isDirect ? 600 : 2500
    let slotStyle: TelemetryLatencyCell.SlotStyle
    if let ms = p50 {
      if ms >= errorThreshold {
        slotStyle = .error
      } else if ms >= warnThreshold {
        slotStyle = .warn
      } else {
        slotStyle = .normal
      }
    } else {
      slotStyle = .plainMuted
    }

    // Independent failure / blocked sub-label below the meter slot.
    var subNote = ""
    var subTone: TelemetryLatencyCell.SubTone = .muted
    if nonBlockedFail >= 5 && failRatio >= 0.40 {
      subTone = .error
      subNote =
        conns >= nonBlockedFail && conns > 0
        ? (isEN ? "\(nonBlockedFail)/\(conns) timeout" : "\(nonBlockedFail)/\(conns) 超时")
        : (isEN ? "\(nonBlockedFail) failed" : "\(nonBlockedFail) 失败")
    } else if nonBlockedFail >= 5 && failRatio >= 0.25 {
      subTone = .warn
      subNote =
        conns >= nonBlockedFail && conns > 0
        ? (isEN ? "\(nonBlockedFail)/\(conns) failed" : "\(nonBlockedFail)/\(conns) 失败")
        : (isEN ? "\(nonBlockedFail) failed" : "\(nonBlockedFail) 失败")
    } else if blockedCount > 0 {
      subTone = .warn
      subNote = isEN ? "\(blockedCount.formatted()) blocked" : "\(blockedCount.formatted()) 阻断"
    }

    let spark: [Double]
    if showSparkline, let fact {
      spark = fact.recentResponses.suffix(12).map { Double($0.milliseconds) }
    } else {
      spark = []
    }

    return .init(
      text: DashboardColumnFormatting.latencyText(p50),
      rawMS: p50,
      slotStyle: slotStyle,
      subNote: subNote,
      subTone: subTone,
      sparkline: spark,
      sparklineDirect: isDirect)
  }

  static func volumeModel(
    fact: PaxCore.TrafficRow?, fallbackRow: RoutingWorkbenchStore.TrafficRow?,
    context: PresentationContext
  ) -> TelemetryVolumeCell.Mode {
    let isEN = context.language == .english
    if let fact, fact.kind == "dns" {
      let q =
        isEN ? "\(fact.connections.formatted()) queries" : "\(fact.connections.formatted()) 次解析"
      let directConns = fact.exits.filter { $0.direction == "direct" }.reduce(UInt64(0)) {
        $0 &+ $1.connections
      }
      let proxyConns = fact.exits.filter { $0.direction == "proxy" }.reduce(UInt64(0)) {
        $0 &+ $1.connections
      }
      let detail: String
      if directConns > 0 && proxyConns > 0 {
        detail =
          isEN
          ? "\(directConns.formatted()) direct · \(proxyConns.formatted()) remote"
          : "\(directConns.formatted()) 直连 · \(proxyConns.formatted()) 远程"
      } else {
        detail = isEN ? "DNS resolution" : "域名解析统计"
      }
      return .dns(queries: q, detail: detail)
    }
    if let fact {
      let total = fact.upload &+ fact.download
      if fact.blockedCount > 0 && total == 0
        && fact.exits.allSatisfy({ $0.direction == "blocked" || $0.direction.isEmpty })
      {
        return .blockedOnly
      }
      if !fact.bytesKnown { return .unknown }
      if total == 0 { return .zeroTraffic }
      return .traffic(upload: fact.upload, download: fact.download)
    }
    if let fallbackRow {
      return .traffic(upload: fallbackRow.upload, download: fallbackRow.download)
    }
    return .unknown
  }
}

extension RoutingTrafficList {
  func syncTelemetryHeaders() {
    let isEN = context.language == .english
    let first: String
    switch store.dimension {
    case .application: first = isEN ? "App" : "应用"
    case .domain: first = isEN ? "Domain & App" : "域名与归属"
    case .system: first = isEN ? "System & DNS" : "系统服务 / DNS"
    case .anomaly: first = isEN ? "Anomaly" : "异常对象"
    }
    activeTable.setColumnTitle(first, at: 0)
    if let routeIdx = activeColumns.firstIndex(of: 1) {
      activeTable.setColumnTitle(isEN ? "Route & Rule" : "路由决策（去向 · 规则）", at: routeIdx)
    }
    if let latIdx = activeColumns.firstIndex(of: 3) {
      let showTrend = store.dimension == .domain
      activeTable.setColumnTitle(
        showTrend
          ? (isEN ? "Trend · Latency" : "趋势 · 延迟")
          : (isEN ? "Latency" : "延迟"),
        at: latIdx)
    }
    if let volIdx = activeColumns.firstIndex(of: 5) {
      activeTable.setColumnTitle(isEN ? "Traffic" : "总流量", at: volIdx)
    }
  }
}
