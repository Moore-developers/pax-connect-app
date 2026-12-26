import Foundation
import PaxCore
import PaxUI

/// 概览「保护与检查」微标与浮层的场景化投影：纯函数，严格区分保护策略与线路诊断实测。
struct DashboardShieldOutput: Equatable, Sendable {
  let label: String
  let tone: PaxShieldStatusModel.Tone
  let status: PaxShieldStatusModel
}

enum DashboardShieldProjection {
  static func build(
    running: Bool,
    status: ProtectionStatus,
    backendConnected: Bool,
    savedPrivacy: NetworkPrivacy?,
    activePrivacy: NetworkPrivacy?,
    externalTUN: ExternalTUN?,
    activeTLS: ActiveTLS?,
    degradedCodes: Set<String>,
    pathCheckState: String,
    diagnostic: DashboardDiagnosticSnapshot,
    calendar: Calendar = .current,
    context: PresentationContext = .chinese
  ) -> DashboardShieldOutput {
    let isEN = context.language == .english
    let settingsTitle = isEN ? "Protection Settings ›" : "保护设置 ›"

    // 默认策略兜底（与 daemon config.DefaultNetworkPrivacy 一致：balanced / webrtc=true / bypassGuard=true）。
    var defaultPolicy = NetworkPrivacy()
    defaultPolicy.dnsMode = "balanced"
    defaultPolicy.webRTC = true
    defaultPolicy.bypassGuard = true
    let saved = savedPrivacy ?? defaultPolicy
    let active = activePrivacy ?? saved

    // S8: 后台离线，绝不猜测或虚报保护状态。
    if !backendConnected {
      return DashboardShieldOutput(
        label: isEN ? "Unavailable" : "状态未知",
        tone: .inactive,
        status: PaxShieldStatusModel(
          title: isEN ? "Protection Status Unavailable" : "暂无法获取保护状态",
          subtitle: isEN
            ? "Background service is offline and will sync once reconnected"
            : "后台服务未连接，恢复连接后会自动更新",
          sectionTitle: "",
          rows: [],
          diagnostic: nil,
          primaryAction: .openDiagnostics,
          auditTitle: isEN ? "Diagnostics" : "线路诊断",
          settingsTitle: settingsTitle))
    }

    // S1: 直连状态（代理关闭）。
    if !running && status != .starting {
      let extIface = externalTUN?.interface ?? ""
      let subtitle: String =
        !extIface.isEmpty
        ? (isEN
          ? "Pax is off; another VPN (\(extIface)) is routing traffic"
          : "未开启 Pax，当前由其他 VPN（\(extIface)）接管网络")
        : (isEN
          ? "Connecting directly now; policies below apply once enabled"
          : "当前直接联网，开启代理后将启用以下保护")
      let rows: [PaxShieldStatusModel.Row] = [
        .init(
          label: isEN ? "All Apps" : "整机流量",
          value: isEN ? "Routed via proxy" : "全部应用走代理",
          tone: .inactive),
        .init(
          label: isEN ? "Bypass Guard" : "防绕过直连",
          value: saved.bypassGuard
            ? (isEN ? "Block direct bypass" : "已开启拦截")
            : (isEN ? "Off" : "已关闭"),
          tone: .inactive),
        .init(
          label: isEN ? "Domain Privacy" : "域名隐私查询",
          value: saved.dnsMode == "strict"
            ? (isEN ? "All via proxy" : "全部经代理")
            : (isEN ? "Encrypted split" : "加密分流"),
          tone: .inactive),
        .init(
          label: isEN ? "Web IP Guard" : "网页防露 IP",
          value: saved.webRTC
            ? (isEN ? "Restrict WebRTC" : "已限制 WebRTC")
            : (isEN ? "Off" : "未开启"),
          tone: .inactive),
      ]
      return DashboardShieldOutput(
        label: isEN ? "Direct" : "直连中",
        tone: .inactive,
        status: PaxShieldStatusModel(
          title: isEN ? "Proxy Is Off" : "当前未开启代理",
          subtitle: subtitle,
          sectionTitle: isEN ? "When Enabled" : "开启后将生效",
          rows: rows,
          diagnostic: nil,
          primaryAction: .enableProxy,
          auditTitle: isEN ? "Enable Proxy" : "开启代理",
          settingsTitle: settingsTitle))
    }

    // S2: 启动或首次路径核验中。
    if status == .starting || pathCheckState == "checking" {
      let rows: [PaxShieldStatusModel.Row] = [
        .init(
          label: isEN ? "All Apps" : "整机流量",
          value: isEN ? "Starting tunnel" : "正在建立通道",
          tone: .inactive),
        .init(
          label: isEN ? "Bypass Guard" : "防绕过直连",
          value: active.bypassGuard
            ? (isEN ? "Blocking bypass" : "已开启拦截")
            : (isEN ? "Off" : "已关闭"),
          tone: active.bypassGuard ? .protected : .degraded),
        .init(
          label: isEN ? "Domain Privacy" : "域名隐私查询",
          value: isEN ? "Confirming DNS" : "正在确认加密",
          tone: .inactive),
        .init(
          label: isEN ? "Web IP Guard" : "网页防露 IP",
          value: active.webRTC
            ? (isEN ? "WebRTC restricted" : "已限制 WebRTC")
            : (isEN ? "Off" : "未开启"),
          tone: active.webRTC ? .protected : .inactive),
      ]
      return DashboardShieldOutput(
        label: isEN ? "Verifying" : "连接确认中",
        tone: .inactive,
        status: PaxShieldStatusModel(
          title: isEN ? "Establishing Protection" : "正在建立保护通道",
          subtitle: isEN
            ? "Proxy started; confirming connectivity and encryption"
            : "代理已启动，正在确认网络连通与加密状态",
          sectionTitle: "",
          rows: rows,
          diagnostic: nil,
          primaryAction: .openDiagnostics,
          auditTitle: isEN ? "Diagnostics" : "线路诊断",
          settingsTitle: settingsTitle))
    }

    // 运行态根因识别
    let extIface = externalTUN?.interface ?? ""
    let hasExternalTUN =
      !extIface.isEmpty || degradedCodes.contains("external_tun_active")
      || degradedCodes.contains("tun_taken_over")
    let tunMissing = degradedCodes.contains("tun_missing")
    let dnsIssue = degradedCodes.contains("dns_unprotected") || pathCheckState == "failed"
    let routeLost = degradedCodes.contains("route_lost") || degradedCodes.contains("proxy_unreachable")
    let tlsSkipped = activeTLS?.skipped == true
    let hasCritical = hasExternalTUN || tunMissing || dnsIssue || routeLost || tlsSkipped

    let dnsPending = savedPrivacy != nil && activePrivacy != nil && saved.dnsMode != active.dnsMode
    let webRTCPending = savedPrivacy != nil && activePrivacy != nil && saved.webRTC != active.webRTC
    let hasPendingRestart = dnsPending || webRTCPending
    let bypassGuardOff = !active.bypassGuard

    let lowPurityScore = diagnostic.purityScore.map { $0 < 50 } ?? false
    let hasVerifiedCheck: Bool =
      if case .verified = diagnostic.freshness { true } else { false }
    let hasExpiredCheck: Bool =
      if case .expired = diagnostic.freshness { true } else { false }
    let hasCheckRisk =
      hasVerifiedCheck && (!diagnostic.leakItems.isEmpty || diagnostic.splitIssue || lowPurityScore)

    // 检查态对应的自然动作标题（未测：检查出口与防漏 / 过期：重新检查 / 已测：查看检查报告）
    let checkAction: PaxShieldStatusModel.PrimaryAction =
      hasVerifiedCheck ? .openDiagnostics : .startDiagnostics
    let checkActionTitle: String =
      if hasVerifiedCheck {
        isEN ? "View Report" : "查看检查报告"
      } else if hasExpiredCheck {
        isEN ? "Check Again" : "重新检查"
      } else {
        isEN ? "Run Leak Check" : "检查出口与防漏"
      }

    // 4 项真实保护清单（无全角括号，右边缘齐平）
    let captureRow: PaxShieldStatusModel.Row =
      if hasExternalTUN {
        .init(
          label: isEN ? "All Apps" : "整机流量",
          value: extIface.isEmpty
            ? (isEN ? "Taken by another VPN" : "被其他 VPN 接管")
            : (isEN ? "Taken by \(extIface)" : "被 \(extIface) 接管"),
          tone: .critical)
      } else if tunMissing || routeLost {
        .init(
          label: isEN ? "All Apps" : "整机流量",
          value: isEN ? "Tunnel interrupted" : "通道已中断",
          tone: .critical)
      } else {
        .init(
          label: isEN ? "All Apps" : "整机流量",
          value: isEN ? "Routed via proxy" : "全部应用走代理",
          tone: .protected)
      }

    let bypassRow = PaxShieldStatusModel.Row(
      label: isEN ? "Bypass Guard" : "防绕过直连",
      value: active.bypassGuard
        ? (isEN ? "Blocking bypass" : "已开启拦截")
        : (isEN ? "Off" : "已关闭"),
      tone: active.bypassGuard ? .protected : .degraded)

    let dnsRow: PaxShieldStatusModel.Row =
      if dnsIssue {
        .init(
          label: isEN ? "Domain Privacy" : "域名隐私查询",
          value: isEN ? "Encryption inactive" : "加密未生效",
          tone: .critical)
      } else if dnsPending {
        .init(
          label: isEN ? "Domain Privacy" : "域名隐私查询",
          value: isEN ? "Changed · Reconnect" : "已修改 · 重连生效",
          tone: .degraded)
      } else {
        .init(
          label: isEN ? "Domain Privacy" : "域名隐私查询",
          value: active.dnsMode == "strict"
            ? (isEN ? "All via proxy" : "全部经代理")
            : (isEN ? "Encrypted split" : "加密分流"),
          tone: .protected)
      }

    let webRTCRow: PaxShieldStatusModel.Row =
      if webRTCPending {
        .init(
          label: isEN ? "Web IP Guard" : "网页防露 IP",
          value: isEN ? "Changed · Reconnect" : "已修改 · 重连生效",
          tone: .degraded)
      } else if active.webRTC {
        .init(
          label: isEN ? "Web IP Guard" : "网页防露 IP",
          value: isEN ? "WebRTC restricted" : "已限制 WebRTC",
          tone: .protected)
      } else {
        .init(
          label: isEN ? "Web IP Guard" : "网页防露 IP",
          value: isEN ? "Off" : "未开启",
          tone: .inactive)
      }

    var rows = [captureRow, bypassRow, dnsRow, webRTCRow]
    if tlsSkipped {
      rows.append(
        .init(
          label: isEN ? "TLS Certificate" : "传输证书校验",
          value: isEN ? "Verification skipped" : "已跳过校验",
          tone: .critical))
    }

    let diagSummary = buildDiagnosticSummary(
      diagnostic: diagnostic, calendar: calendar, isEN: isEN)

    // S7: 保护异常（最高优先级，精确点名根因）
    if hasCritical {
      let title: String
      let subtitle: String
      if hasExternalTUN {
        title = isEN ? "Impaired · Another VPN Active" : "保护异常 · 被其他 VPN 接管"
        subtitle =
          extIface.isEmpty
          ? (isEN
            ? "Another VPN is routing traffic instead of Pax"
            : "其他 VPN 正在接管网络，流量未经过 Pax")
          : (isEN
            ? "Another VPN (\(extIface)) is routing traffic instead of Pax"
            : "其他 VPN（\(extIface)）正在接管网络，流量未经过 Pax")
      } else if tlsSkipped {
        title = isEN ? "Impaired · TLS Unverified" : "保护异常 · 未校验传输证书"
        subtitle = isEN
          ? "This route skips certificate verification and risks interception"
          : "当前线路跳过了证书校验，通信存在被监听风险"
      } else if dnsIssue {
        title = isEN ? "Impaired · DNS Unprotected" : "保护异常 · 域名加密未生效"
        subtitle = isEN
          ? "Encrypted DNS is inactive; queries may reach local network"
          : "域名加密保护未生效，访问记录可能暴露给本地网络"
      } else {
        title = isEN ? "Impaired · Tunnel Interrupted" : "保护异常 · 代理通道中断"
        subtitle = isEN
          ? "Proxy tunnel is unavailable; diagnose or switch route"
          : "代理通道暂时不可用，建议排查线路或切换节点"
      }
      return DashboardShieldOutput(
        label: isEN ? "Impaired" : "保护异常",
        tone: .critical,
        status: PaxShieldStatusModel(
          title: title,
          subtitle: subtitle,
          sectionTitle: "",
          rows: rows,
          diagnostic: diagSummary,
          primaryAction: .startDiagnostics,
          auditTitle: isEN ? "Troubleshoot" : "立即排查",
          settingsTitle: settingsTitle))
    }

    // S6: 本机保护已开，但本轮实测发现隐私风险
    if hasCheckRisk {
      let subtitle: String
      if !diagnostic.leakItems.isEmpty {
        let joined = diagnostic.leakItems.joined(separator: " / ")
        subtitle = isEN
          ? "Protection is on, but \(joined) exposure was found in this check"
          : "本机保护已开，但实测发现 \(joined) 暴露，建议查看详情"
      } else if diagnostic.splitIssue {
        subtitle = isEN
          ? "Protection is on, but observed routing differs from current mode"
          : "本机保护已开，但实测分流与当前模式不符"
      } else {
        let score = diagnostic.purityScore ?? 0
        subtitle = isEN
          ? "Protection is on, but exit IP purity is low (\(score)/100)"
          : "本机保护正常，但当前出口 IP 纯净度偏低（\(score) 分）"
      }
      return DashboardShieldOutput(
        label: isEN ? "Risk Found" : "发现风险",
        tone: .degraded,
        status: PaxShieldStatusModel(
          title: isEN ? "Privacy Risks Found" : "本次检查发现隐私风险",
          subtitle: subtitle,
          sectionTitle: "",
          rows: rows,
          diagnostic: diagSummary,
          primaryAction: .openDiagnostics,
          auditTitle: isEN ? "View Details" : "查看风险详情",
          settingsTitle: settingsTitle))
    }

    // S5: 部分保护（改设置待重连 / 关闭了防绕过直连）
    if bypassGuardOff || hasPendingRestart {
      if hasPendingRestart {
        return DashboardShieldOutput(
          label: isEN ? "Partial" : "部分保护",
          tone: .degraded,
          status: PaxShieldStatusModel(
            title: isEN ? "New Settings Pending" : "新保护设置待生效",
            subtitle: isEN
              ? "Updated domain or WebRTC settings apply after reconnecting"
              : "你修改的域名或网页防漏设置将在重连后生效",
            sectionTitle: "",
            rows: rows,
            diagnostic: diagSummary,
            primaryAction: .reconnectProxy,
            auditTitle: isEN ? "Reconnect Now" : "立即重连生效",
            settingsTitle: settingsTitle))
      }
      return DashboardShieldOutput(
        label: isEN ? "Partial" : "部分保护",
        tone: .degraded,
        status: PaxShieldStatusModel(
          title: isEN ? "Partial Protection" : "部分保护未开启",
          subtitle: isEN
            ? "Bypass guard is off; some background apps may connect directly"
            : "防绕过直连已关闭，少数后台应用可能绕开代理联网",
          sectionTitle: "",
          rows: rows,
          diagnostic: diagSummary,
          primaryAction: checkAction,
          auditTitle: checkActionTitle,
          settingsTitle: settingsTitle))
    }

    // S4: 保护已开启且本轮检查通过
    if hasVerifiedCheck {
      let subtitle: String =
        !active.webRTC
        ? (isEN
          ? "Core traffic verified; WebRTC kept direct per your setting"
          : "核心流量核验正常，网页 WebRTC 按设置保持直连")
        : (isEN
          ? "Verified in this session; no leaks or routing issues found"
          : "本轮实测未发现泄露，分流与出口表现正常")
      return DashboardShieldOutput(
        label: isEN ? "Protected" : "保护中",
        tone: .protected,
        status: PaxShieldStatusModel(
          title: isEN ? "Protected · Check Passed" : "保护已开启 · 本轮检查通过",
          subtitle: subtitle,
          sectionTitle: "",
          rows: rows,
          diagnostic: diagSummary,
          primaryAction: .openDiagnostics,
          auditTitle: isEN ? "View Report" : "查看检查报告",
          settingsTitle: settingsTitle))
    }

    // S3: 保护已开启（未检查或上次记录已过期；副标题只说保护本身，不与底部检查条复读）
    let subtitle: String =
      !active.webRTC
      ? (isEN
        ? "Core traffic is encrypted; WebRTC kept direct per your setting"
        : "核心流量已加密，网页 WebRTC 按设置保持直连")
      : (isEN
        ? "All app traffic and domain lookups are encrypted and protected"
        : "所有应用流量与域名查询均已加密保护")
    return DashboardShieldOutput(
      label: isEN ? "Protected" : "保护中",
      tone: .protected,
      status: PaxShieldStatusModel(
        title: isEN ? "Privacy Protection Active" : "隐私与防漏保护已开启",
        subtitle: subtitle,
        sectionTitle: "",
        rows: rows,
        diagnostic: diagSummary,
        primaryAction: checkAction,
        auditTitle: checkActionTitle,
        settingsTitle: settingsTitle))
  }
}
