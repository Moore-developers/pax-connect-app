import Foundation
import PaxCore
import PaxUI

/// 概览浮层对「线路诊断」内存缓存的只读桥接：不发起联网请求，严格区分本轮有效与历史过期。
struct DashboardDiagnosticSnapshot: Equatable, Sendable {
  enum Freshness: Equatable, Sendable {
    case none
    case verified(at: Date)
    case expired(at: Date)
  }

  var freshness: Freshness = .none
  var purityScore: Int?
  var purityTierLabel: String = ""
  var leakItems: [String] = []
  var splitIssue: Bool = false
  var splitSummary: String = ""
}

extension DashboardShieldProjection {
  static func sessionKey(
    connectionGeneration: UInt64, routeID: String?, configRevision: UInt64?,
    physicalNetwork: String?, running: Bool
  ) -> String {
    "\(connectionGeneration)|\(routeID ?? "")|\(configRevision ?? 0)|\(physicalNetwork ?? "")|\(running)"
  }

  /// 只读提取「线路诊断」内存缓存中的最新结论，不发起任何联网请求。
  @MainActor
  static func diagnosticSnapshot(
    from store: NetworkDiagnosticStore?,
    sessionKey currentKey: String,
    fallbackProxyMode: String,
    context: PresentationContext
  ) -> DashboardDiagnosticSnapshot {
    guard let store else { return DashboardDiagnosticSnapshot() }
    let envStore = store.currentEnvironment
    let envReport = envStore?.report
    let routeReport = store.report
    let latestAt = [envReport?.at, routeReport?.at].compactMap { $0 }.max()
    guard let latestAt else { return DashboardDiagnosticSnapshot() }

    let isCurrentSession =
      store.verifiedSessionKey != nil && store.verifiedSessionKey == currentKey
    guard isCurrentSession else {
      return DashboardDiagnosticSnapshot(freshness: .expired(at: latestAt))
    }

    let intelReport = envReport?.browser.intelligence ?? envReport?.mac.intelligence ?? routeReport
    let ip =
      [envReport?.browser.ipv4, envReport?.mac.ipv4, routeReport?.exit?.ip]
      .compactMap { $0 }.first { !$0.isEmpty } ?? ""
    let hasIPv6: Bool? = envReport.map { !$0.browser.ipv6.isEmpty || !$0.mac.ipv6.isEmpty }
    let passport =
      intelReport != nil
      ? NetworkDiagnosticPurityPresentation.model(
        ip: ip, report: intelReport, hasIPv6: hasIPv6, at: latestAt, context: context)
      : nil

    let isEN = context.language == .english
    var leakItems: [String] = []
    if let envReport {
      let rows = EnvironmentDiagnosticPresentation.assessedRows(
        envReport, local: envStore?.local, waiting: false, context: context)
      for row in rows where row.tone == .difference || row.tone == .failure {
        switch row.kind {
        case "dns": leakItems.append("DNS")
        case "webrtc": leakItems.append("WebRTC")
        case "ipv6": leakItems.append("IPv6")
        default: break
        }
      }
    }

    let splitVerdict = envReport.map {
      EnvironmentDiagnosticPresentation.splitExitVerdict(
        $0, fallbackProxyMode: fallbackProxyMode, context: context)
    }
    let splitIssue = splitVerdict?.tone == .difference || splitVerdict?.tone == .failure
    let splitSummary: String =
      if let splitVerdict {
        switch splitVerdict.tone {
        case .matching: isEN ? "Routing OK" : "分流正常"
        case .difference, .failure: isEN ? "Routing drift" : "分流异常"
        default: ""
        }
      } else {
        ""
      }

    return DashboardDiagnosticSnapshot(
      freshness: .verified(at: latestAt),
      purityScore: passport?.score,
      purityTierLabel: passport?.tierLabel ?? "",
      leakItems: leakItems,
      splitIssue: splitIssue,
      splitSummary: splitSummary)
  }

  static func buildDiagnosticSummary(
    diagnostic: DashboardDiagnosticSnapshot, calendar: Calendar, isEN: Bool
  ) -> PaxShieldStatusModel.DiagnosticSummary {
    let header = isEN ? "Exit & Leak Check" : "出口与防漏检查"
    switch diagnostic.freshness {
    case .none:
      return .init(
        header: header,
        timestamp: isEN ? "Not run" : "未检查",
        body: isEN
          ? "Actual exit IP and browser leak status not yet checked"
          : "还未检查实际出口 IP 与浏览器防漏效果",
        tone: .inactive)
    case .expired(let at):
      let clock = DashboardFormat.clock(at, calendar: calendar)
      return .init(
        header: header,
        timestamp: isEN ? "Expired" : "已过期",
        body: isEN
          ? "Route or network changed; \(clock) result is outdated"
          : "线路或网络已变更，\(clock) 的结果已失效",
        tone: .inactive)
    case .verified(let at):
      let clock = DashboardFormat.clock(at, calendar: calendar)
      var parts: [String] = []
      if let score = diagnostic.purityScore {
        if diagnostic.purityTierLabel.isEmpty {
          parts.append(isEN ? "Exit \(score)/100" : "出口 \(score) 分")
        } else {
          parts.append(
            isEN
              ? "Exit \(score) (\(diagnostic.purityTierLabel))"
              : "出口 \(score) 分（\(diagnostic.purityTierLabel)）")
        }
      }
      if !diagnostic.splitSummary.isEmpty {
        parts.append(diagnostic.splitSummary)
      }
      if !diagnostic.leakItems.isEmpty {
        let joined = diagnostic.leakItems.joined(separator: "/")
        parts.append(isEN ? "\(joined) exposed" : "发现 \(joined) 暴露")
      } else {
        parts.append(isEN ? "No leaks found" : "未发现泄露")
      }
      let lowPurity = diagnostic.purityScore.map { $0 < 50 } ?? false
      let tone: PaxShieldStatusModel.Tone =
        (!diagnostic.leakItems.isEmpty || diagnostic.splitIssue || lowPurity)
        ? .degraded : .protected
      return .init(
        header: header,
        timestamp: clock,
        body: parts.joined(separator: " · "),
        tone: tone)
    }
  }
}
