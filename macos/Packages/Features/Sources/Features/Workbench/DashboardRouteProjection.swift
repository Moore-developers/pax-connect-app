import Foundation
import PaxCore
import PaxUI

/// 概览 v2 各卡的投影：输入 Snapshot / 历史 / 桶，输出 PaxUI 值模型。纯函数，不读 Store、不发请求。
enum DashboardFormat {
  /// 「HH:mm」，按调用方日历的时区。
  static func clock(_ date: Date, calendar: Calendar = .current) -> String {
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }
}

enum DashboardRouteProjection {
  /// 后台自动延迟的指标名，与 daemon 约定（decisions/route-auto-latency.md）。
  static let metric = "latency_auto"
  /// 与 daemon 对 `latency_auto` 的保留条数一致（config.HistoryLimit）。
  static let capacity = 120
  /// 当前卡只展示最近30次有效测量。
  static let displayCapacity = 30

  /// 当前线路本配置版本的自动测量，按时间升序、最多最近 120 条。
  /// 失败样本保留（用于「最近一次失败」原因），是否画点由调用方按 `success` 决定。
  static func samples(_ items: [RouteHistorySample], route: NodeProfile?) -> [RouteHistorySample] {
    guard let route else { return [] }
    let matching = items.filter {
      $0.metric == metric && $0.configRevision == route.configRevision
        && $0.at.timeIntervalSince1970 > 0
    }
    return Array(matching.sorted { $0.at < $1.at }.suffix(capacity))
  }

  static func isMeasured(_ sample: RouteHistorySample) -> Bool {
    sample.success && sample.value.isFinite && sample.value >= 0
  }

  /// 已保存的出口测量：只认 `exitSummary` 且与当前配置版本一致。成功取最新 IP / 地区；
  /// 最近一次失败时 IP 与地区一并回退 `lastLocation`。无任何可显示内容返回 nil。
  @MainActor static func savedExit(_ node: NodeProfile, context: PresentationContext) -> (
    ip: String?, region: String?, fullRegion: String?
  )? {
    guard let exit = node.exitSummary, exit.testedConfigRevision == node.configRevision else {
      return nil
    }
    let location = exit.location ?? exit.lastLocation
    let ip = [exit.ip, location?.ip ?? ""].first { !$0.isEmpty }
    let missing = context.text("exit.region_missing")
    let full = location.map { ExitLocationPresentation.region($0, context: context) }
    let compact = location.map { ExitLocationPresentation.compactRegion($0, context: context) }
    let shown = compact == missing ? nil : compact
    let shownFull = full == missing ? nil : full
    return ip == nil && shown == nil ? nil : (ip, shown, shownFull)
  }

  /// 「当前线路」卡。`running` 为代理是否开启；`exitIP` / `exitRegion` 是已保存测量的出口 IP 与地区（均可空；无地区只显示 IP）。
  static func card(
    route: NodeProfile?, badge: String, exitIP: String?, exitRegion: String? = nil,
    exitRegionTooltip: String? = nil,
    running: Bool,
    history: [RouteHistorySample],
    activeConnections: UInt64? = nil, activeConnectionsKnown: Bool = false,
    degradedCodes: Set<String> = [], pathCheckFailed: Bool = false,
    calendar: Calendar = .current,
    context: PresentationContext = .chinese
  ) -> PaxCurrentRouteModel {
    guard let route else {
      if running {
        return PaxCurrentRouteModel(
          name: context.text("dashboard_value.route_unconfirmed"), badge: badge, tags: [],
          note: context.text("dashboard_value.reconnect_instruction"),
          trendEmpty: context.text("dashboard_value.backend_recovered"))
      }
      return PaxCurrentRouteModel(
        name: "", badge: badge, tags: [], note: context.text("dashboard_value.add_route_connect"),
        trendEmpty: context.text("dashboard_value.no_routes"))
    }
    var model = PaxCurrentRouteModel(
      name: route.name, badge: badge,
      tags: [
        [
          route.protocolName.uppercased(),
          route.security.lowercased() == "reality" ? "Reality" : route.security.uppercased(),
        ].filter { !$0.isEmpty && $0 != "NONE" }.joined(separator: " ")
      ])
    model.exitIP = exitIP
    model.exitRegion = exitRegion
    model.exitRegionTooltip = exitRegionTooltip
    model.liveMonitoring = running
    model.activeConnections = activeConnections
    model.activeConnectionsKnown = activeConnectionsKnown
    let tunIssue = degradedCodes.contains("tun_missing") || degradedCodes.contains("tun_taken_over")
    let dnsIssue = degradedCodes.contains("dns_unprotected") || pathCheckFailed
    let routeLost = degradedCodes.contains("route_lost") || degradedCodes.contains("proxy_unreachable")
    let hasRealLeakIssue = tunIssue || dnsIssue || routeLost
    let unverifiedOnly = !hasRealLeakIssue && degradedCodes.contains("protection_unverified")

    let isEN = context.language == .english
    if !running {
      model.shieldTone = .inactive
      model.shieldLabel = isEN ? "Unprotected" : "未开启保护"
      model.shieldStatus = PaxShieldStatusModel(
        title: isEN ? "Leak Protection Inactive" : "防漏保护未开启",
        subtitle: isEN ? "Direct mode — local IP & DNS are not tunneled" : "当前直连，本机 IP 与 DNS 未经代理加密",
        rows: [
          .init(
            label: isEN ? "DNS Guard" : "DNS 防泄漏",
            value: isEN ? "Auto DoH when enabled" : "开启后自动启用 DoH", tone: .inactive),
          .init(
            label: isEN ? "WebRTC Guard" : "WebRTC 防泄漏",
            value: isEN ? "Auto STUN block when enabled" : "开启后自动限制公网 STUN", tone: .inactive),
          .init(
            label: isEN ? "Capture Mode" : "全局接管",
            value: isEN ? "Auto TUN capture when enabled" : "开启后自动 TUN 全进程接管", tone: .inactive),
        ],
        auditTitle: isEN ? "Enable Protection" : "立即开启代理",
        settingsTitle: isEN ? "Settings ›" : "修改设置 ›")
    } else if hasRealLeakIssue {
      model.shieldTone = .degraded
      model.shieldLabel = isEN ? "Limited" : "防护受限"
      model.shieldStatus = PaxShieldStatusModel(
        title: isEN ? "Leak Protection Limited" : "防漏保护受限",
        subtitle: isEN ? "Some protections are not active — run check" : "部分防护未完全生效，建议一键体检",
        rows: [
          .init(
            label: isEN ? "DNS Guard" : "DNS 防泄漏",
            value: dnsIssue
              ? (isEN ? "DNS guard inactive" : "DNS 保护未生效")
              : (isEN ? "DoH Encrypted Split" : "DoH 加密分流"),
            tone: dnsIssue ? .degraded : .protected),
          .init(
            label: isEN ? "WebRTC Guard" : "WebRTC 防泄漏",
            value: isEN ? "Public STUN Restricted" : "公网 STUN 已限制", tone: .protected),
          .init(
            label: isEN ? "Capture Mode" : "全局接管",
            value: tunIssue
              ? (isEN ? "TUN takeover issue" : "系统 TUN 接管异常")
              : (isEN ? "TUN Full-Process" : "TUN 全进程接管"),
            tone: tunIssue ? .degraded : .protected),
        ],
        auditTitle: isEN ? "Run Leak Check" : "一键防漏体检",
        settingsTitle: isEN ? "Settings ›" : "修改设置 ›")
    } else {
      model.shieldTone = .protected
      model.shieldLabel = isEN ? "Protected" : "已防泄漏"
      model.shieldStatus = PaxShieldStatusModel(
        title: isEN ? "Leak Protection Active" : "防漏保护已生效",
        subtitle: unverifiedOnly
          ? (isEN ? "TUN & DoH running · click check to verify exit" : "TUN 与 DoH 已接管 · 可一键实测出口防漏")
          : "",
        rows: [
          .init(
            label: isEN ? "DNS Guard" : "DNS 防泄漏",
            value: isEN ? "DoH Encrypted Split" : "DoH 加密分流", tone: .protected),
          .init(
            label: isEN ? "WebRTC Guard" : "WebRTC 防泄漏",
            value: isEN ? "Public STUN Restricted" : "公网 STUN 已限制", tone: .protected),
          .init(
            label: isEN ? "Capture Mode" : "全局接管",
            value: isEN ? "TUN Full-Process" : "TUN 全进程接管", tone: .protected),
        ],
        auditTitle: isEN ? "Run Leak Check" : "一键防漏体检",
        settingsTitle: isEN ? "Settings ›" : "修改设置 ›")
    }
    let all = samples(history, route: route)
    model.measurementTime = all.last.map { DashboardFormat.clock($0.at, calendar: calendar) }
    let good = Array(all.filter(isMeasured).suffix(displayCapacity))
    let waiting =
      running
      ? context.text("dashboard_value.waiting_measurement")
      : context.text("dashboard_value.measure_when_enabled")
    let waitingNote = running ? waiting : context.text("dashboard_value.proxy_off")
    model.trendEmpty =
      good.isEmpty ? waiting : ""
    if let last = all.last, !last.success {
      model.note =
        context.text("dashboard_value.last_measurement_failed")
        + DashboardFormat.clock(last.at, calendar: calendar)
    } else if all.isEmpty || good.isEmpty {
      // L2: 全新线路尚无自动测速历史时，若同配置版本已有真实手动/订阅测速结果（testSummary），0.01ms 首帧直接兜底展示！
      if let summary = route.testSummary,
        summary.success,
        summary.testedConfigRevision == route.configRevision
      {
        let seed = summary.stableMS > 0 ? Double(summary.stableMS) : Double(summary.durationMS)
        if seed > 0 {
          model.rtt = seed.rounded()
          model.avgMs = Int(seed.rounded())
          model.measurementTime = DashboardFormat.clock(summary.at, calendar: calendar)
          model.delta = isEN ? "Recent test" : "最近测速"
          model.firstMeasurement = true
        } else {
          model.note = waitingNote
        }
      } else {
        model.note = waitingNote
      }
    } else if let last = good.last {
      model.rtt = last.value.rounded()
    }
    if !good.isEmpty {
      let mean = good.reduce(0.0) { $0 + $1.value } / Double(good.count)
      model.avgMs = Int(mean.rounded())
      let tail = good.suffix(10)
      let mad = tail.reduce(0.0) { $0 + abs($1.value - mean) } / Double(tail.count)
      model.jitterMs = Int(mad.rounded())
    }
    if model.rtt != nil, let last = good.last {
      if good.count >= 2 {
        let change = Int((last.value - good[good.count - 2].value).rounded())
        model.delta =
          change == 0
          ? context.text("dashboard_value.unchanged")
          : "\(change > 0 ? "↑" : "↓") \(abs(change)) ms"
      } else {
        model.delta = context.text("dashboard_value.first_measurement")
        model.firstMeasurement = true
      }
    }
    model.pinKey = "route-\(route.id)-\(route.configRevision)"
    let points = good.map { sample in
      PaxTimeSeriesPoint(
        at: sample.at, value: sample.value,
        sampleID:
          "\(sample.configRevision)|\(sample.metric)|\(sample.network)|\(sample.method)|\(sample.at.timeIntervalSince1970)|\(sample.value)",
        note: context.text("dashboard_value.measurement_time"))
    }
    model.series = PaxTimeSeries(
      domain: .init(start: good.first?.at ?? .distantPast, end: good.last?.at ?? .distantPast),
      points: points, axis: .samples)
    model.axis =
      points.isEmpty ? [] : [context.text("dashboard_value.recent_samples", count: points.count)]
    return model
  }
}
