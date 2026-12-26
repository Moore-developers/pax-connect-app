import Foundation
import PaxClient

public enum AIEngineTab: Int, CaseIterable, Sendable {
  case claude = 0
  case chatgpt = 1
  case gemini = 2
}

public struct AIEngineCheckRow: Sendable, Equatable {
  public let id: String
  public let title: String
  public let verdict: String
  public let basis: String
  public let detail: String
  public let tone: EnvironmentDiagnosticPresentation.Tone
  public let showRegionLink: Bool
}

public struct AIEngineReadinessModel: Sendable, Equatable {
  public enum StatusKind: Sendable, Equatable {
    case ready
    case readyDatacenter
    case partial
    case regionBlocked
    case blocked
    case checking
    case notRun
  }

  public let engine: AIEngineTab
  public let label: String
  public let badge: String
  public let summary: String
  public let tone: EnvironmentDiagnosticPresentation.Tone
  public let statusKind: StatusKind
  public let rows: [AIEngineCheckRow]

  public init(
    engine: AIEngineTab,
    label: String,
    badge: String,
    summary: String,
    tone: EnvironmentDiagnosticPresentation.Tone,
    statusKind: StatusKind? = nil,
    rows: [AIEngineCheckRow]
  ) {
    self.engine = engine
    self.label = label
    self.badge = badge
    self.summary = summary
    self.tone = tone
    self.statusKind =
      statusKind
      ?? {
        switch tone {
        case .matching: .ready
        case .difference: .partial
        case .failure: .blocked
        case .information, .pending: .notRun
        }
      }()
    self.rows = rows
  }
}

public enum EnvironmentAIReadinessPresentation {
  @MainActor public static func tabs(
    sample: EnvironmentDiagnosticReport.Sample?,
    macSample: EnvironmentDiagnosticReport.Sample? = nil,
    keychain: ClaudeKeychainReading?,
    checkingKeychain: Bool,
    routeReport: NetworkDiagnosticReport?,
    waiting: Bool,
    context: PresentationContext = .chinese
  ) -> [AIEngineReadinessModel] {
    [
      claudeTab(
        sample: sample, keychain: keychain, checkingKeychain: checkingKeychain,
        routeReport: routeReport, waiting: waiting, context: context),
      chatgptTab(sample: sample, routeReport: routeReport, waiting: waiting, context: context),
      geminiTab(
        sample: sample, macSample: macSample, routeReport: routeReport, waiting: waiting,
        context: context),
    ]
  }

  @MainActor private static func claudeTab(
    sample: EnvironmentDiagnosticReport.Sample?,
    keychain: ClaudeKeychainReading?,
    checkingKeychain: Bool,
    routeReport: NetworkDiagnosticReport?,
    waiting: Bool,
    context: PresentationContext
  ) -> AIEngineReadinessModel {
    typealias E = EnvironmentDiagnosticPresentation
    var rows: [AIEngineCheckRow] = []
    for check in E.ClaudeCheck.allCases {
      let reading = E.claudeReading(check, sample: waiting ? nil : sample, context: context)
      let observed = waiting ? nil : sample?.checks?.first { $0.kind == check.rawValue && $0.state == "observed" }
      let parts = reading.text.components(separatedBy: " · ")
      let isExit = check == .exit || check == .apiExit
      let verdict =
        waiting
        ? context.text("browser.check_checking")
        : (isExit && observed != nil ? (parts.last ?? reading.text) : (parts.first ?? reading.text))
      let basis =
        waiting
        ? "—"
        : (check == .edge && observed != nil
          ? CloudflareEdgeCatalog.displayWithCode(for: observed!.value, context: context)
          : (isExit && observed != nil
            ? parts.dropLast().joined(separator: " · ")
            : (parts.dropFirst().joined(separator: " · ").isEmpty ? reading.text : parts.dropFirst().joined(separator: " · "))))
      rows.append(
        AIEngineCheckRow(
          id: check.rawValue, title: context.text(check.titleKey),
          verdict: verdict, basis: basis, detail: reading.detail, tone: reading.tone,
          showRegionLink: check == .exit))
    }

    // Extra developer console checks (platform.claude.com & console.anthropic.com) if observed
    for (kind, titleKey) in [
      ("echo_claude_platform", "diagnostic.ai.claude_platform"),
      ("echo_claude_console", "diagnostic.ai.claude_console"),
    ] {
      if let c = sample?.checks?.first(where: { $0.kind == kind }) {
        let ok = c.state == "observed"
        rows.append(
          AIEngineCheckRow(
            id: kind, title: context.text(titleKey),
            verdict: context.text(ok ? "diagnostic.ai.reachable" : "diagnostic.ai.unavailable"),
            basis: ok ? c.value : E.checkProblem(c.errorCode, context: context),
            detail: E.checkText(c, context: context),
            tone: ok ? .matching : .difference, showRegionLink: false))
      }
    }

    if let api = routeReport?.probes.first(where: { $0.target.contains("api.anthropic.com/v1/models") }) {
      let ok = api.httpStatus == 401 || (api.httpStatus >= 200 && api.httpStatus < 400)
      let verdictKey =
        api.httpStatus == 401
        ? "diagnostic.ai.api_gateway_ok"
        : (api.httpStatus == 403 ? "diagnostic.ai.blocked" : (ok ? "diagnostic.ai.reachable" : "diagnostic.ai.unavailable"))
      rows.append(
        AIEngineCheckRow(
          id: "probe_anthropic_api", title: context.text("diagnostic.ai.claude_api_gateway"),
          verdict: context.text(verdictKey),
          basis: api.httpStatus > 0 ? "HTTP \(api.httpStatus) · \(api.durationMS) ms" : E.checkProblem(api.errorCode, context: context),
          detail: "https://api.anthropic.com/v1/models",
          tone: ok ? .matching : (api.httpStatus == 403 ? .failure : .difference),
          showRegionLink: false))
    }

    let kc = E.claudeKeychainReading(keychain, checking: checkingKeychain, context: context)
    rows.append(
      AIEngineCheckRow(
        id: "claude-keychain", title: context.text("diagnostic.claude.keychain"),
        verdict: kc.text,
        basis: keychain != nil ? context.text("diagnostic.overview.keychain_source") : "—",
        detail: kc.detail, tone: kc.tone, showRegionLink: false))

    let (badge, tone, statusKind, summary) = summarizeRows(
      rows, engineName: "Claude", ipType: sample?.intelligence?.ipType ?? routeReport?.ipType,
      waiting: waiting, context: context)
    return AIEngineReadinessModel(
      engine: .claude, label: "Claude", badge: badge, summary: summary, tone: tone,
      statusKind: statusKind, rows: rows)
  }

  @MainActor private static func chatgptTab(
    sample: EnvironmentDiagnosticReport.Sample?,
    routeReport: NetworkDiagnosticReport?,
    waiting: Bool,
    context: PresentationContext
  ) -> AIEngineReadinessModel {
    typealias E = EnvironmentDiagnosticPresentation
    var rows: [AIEngineCheckRow] = []

    let browserWeb = sample?.checks?.first(where: { $0.kind == "echo_chatgpt" })
    let routeWebProbes = routeReport?.probes.filter { $0.target.contains("chatgpt.com") } ?? []
    if let web = browserWeb, web.state == "observed" {
      rows.append(
        AIEngineCheckRow(
          id: "echo_chatgpt", title: context.text("diagnostic.ai.chatgpt_web"),
          verdict: context.text("diagnostic.ai.reachable"),
          basis: web.value,
          detail: E.checkText(web, context: context),
          tone: .matching, showRegionLink: false))
    } else if !routeWebProbes.isEmpty {
      let ok = routeWebProbes.contains { $0.httpStatus >= 200 && $0.httpStatus < 400 }
      let edge = routeWebProbes.compactMap(\.edgeCode).first { !$0.isEmpty } ?? ""
      let ms = routeWebProbes.first { $0.durationMS > 0 }.map { "\($0.durationMS) ms" } ?? ""
      var detail = "https://chatgpt.com/cdn-cgi/trace"
      if let failedBrowser = browserWeb {
        detail += "\n" + E.checkText(failedBrowser, context: context)
      }
      rows.append(
        AIEngineCheckRow(
          id: "probe_chatgpt", title: context.text("diagnostic.ai.chatgpt_web"),
          verdict: context.text(ok ? "diagnostic.ai.reachable" : "diagnostic.ai.blocked"),
          basis: [edge, ms].filter { !$0.isEmpty }.joined(separator: " · "),
          detail: detail,
          tone: ok ? .matching : .failure, showRegionLink: false))
    } else if let web = browserWeb {
      rows.append(
        AIEngineCheckRow(
          id: "echo_chatgpt", title: context.text("diagnostic.ai.chatgpt_web"),
          verdict: context.text("diagnostic.ai.unavailable"),
          basis: E.checkProblem(web.errorCode, context: context),
          detail: E.checkText(web, context: context),
          tone: .difference, showRegionLink: false))
    }

    if let edge = sample?.checks?.first(where: { $0.kind == "chatgpt_edge" && $0.state == "observed" }) {
      rows.append(
        AIEngineCheckRow(
          id: "chatgpt_edge", title: context.text("diagnostic.ai.chatgpt_edge"),
          verdict: context.text("diagnostic.ai.reachable"),
          basis: CloudflareEdgeCatalog.displayWithCode(for: edge.value, context: context),
          detail: E.checkText(edge, context: context),
          tone: .matching, showRegionLink: false))
    }

    if let proto = sample?.checks?.first(where: { $0.kind == "chatgpt_protocol" && $0.state == "observed" }) {
      let ok = proto.value.contains("TLS 1.2") || proto.value.contains("TLS 1.3")
      rows.append(
        AIEngineCheckRow(
          id: "chatgpt_protocol", title: context.text("diagnostic.ai.chatgpt_protocol"),
          verdict: context.text(ok ? "diagnostic.ai.reachable" : "diagnostic.ai.unavailable"),
          basis: proto.value,
          detail: E.checkText(proto, context: context),
          tone: ok ? .matching : .difference, showRegionLink: false))
    }

    if let status = sample?.checks?.first(where: { $0.kind == "chatgpt_status" && $0.state == "observed" }) {
      let ok = status.value == "operational"
      rows.append(
        AIEngineCheckRow(
          id: "chatgpt_status", title: context.text("diagnostic.ai.chatgpt_status"),
          verdict: context.text("browser.claude_status_" + status.value),
          basis: "status.openai.com",
          detail: E.checkText(status, context: context),
          tone: ok ? .matching : .difference, showRegionLink: false))
    }

    if let api = routeReport?.probes.first(where: { $0.target.contains("api.openai.com") }) {
      let ok = api.httpStatus == 401 || (api.httpStatus >= 200 && api.httpStatus < 400)
      let verdictKey =
        api.httpStatus == 401
        ? "diagnostic.ai.api_gateway_ok"
        : (api.httpStatus == 403 ? "diagnostic.ai.blocked" : (ok ? "diagnostic.ai.reachable" : "diagnostic.ai.unavailable"))
      rows.append(
        AIEngineCheckRow(
          id: "probe_openai_api", title: context.text("diagnostic.ai.openai_api"),
          verdict: context.text(verdictKey),
          basis: api.httpStatus > 0 ? "HTTP \(api.httpStatus) · \(api.durationMS) ms" : E.checkProblem(api.errorCode, context: context),
          detail: "https://api.openai.com/v1/models",
          tone: ok ? .matching : (api.httpStatus == 403 ? .failure : .difference),
          showRegionLink: false))
    }

    if rows.isEmpty {
      rows.append(
        AIEngineCheckRow(
          id: "chatgpt_pending", title: context.text("diagnostic.ai.chatgpt_web"),
          verdict: context.text(waiting ? "browser.check_checking" : "native_diagnostic.4d2966c438"),
          basis: context.text("diagnostic.ai.run_hint"),
          detail: "", tone: .pending, showRegionLink: false))
    }
    let (badge, tone, statusKind, summary) = summarizeRows(
      rows, engineName: "ChatGPT", ipType: sample?.intelligence?.ipType ?? routeReport?.ipType,
      waiting: waiting, context: context)
    return AIEngineReadinessModel(
      engine: .chatgpt, label: "ChatGPT", badge: badge, summary: summary, tone: tone,
      statusKind: statusKind, rows: rows)
  }

  @MainActor private static func geminiTab(
    sample: EnvironmentDiagnosticReport.Sample?,
    macSample: EnvironmentDiagnosticReport.Sample?,
    routeReport: NetworkDiagnosticReport?,
    waiting: Bool,
    context: PresentationContext
  ) -> AIEngineReadinessModel {
    typealias E = EnvironmentDiagnosticPresentation
    var rows: [AIEngineCheckRow] = []
    if let probes = routeReport?.probes.filter({ $0.target.contains("gemini.google.com") }), !probes.isEmpty {
      let regionBlocked = probes.contains { $0.errorCode == "target_region_blocked" || $0.httpStatus == 403 }
      let ok = !regionBlocked && probes.contains { $0.httpStatus >= 200 && $0.httpStatus < 400 }
      let ms = probes.first { $0.durationMS > 0 }.map { "\($0.durationMS) ms" } ?? ""
      let status = probes.first { $0.httpStatus > 0 }.map { "HTTP \($0.httpStatus)" } ?? ""
      rows.append(
        AIEngineCheckRow(
          id: "probe_gemini", title: context.text("diagnostic.ai.gemini_web"),
          verdict: context.text(ok ? "diagnostic.ai.reachable" : (regionBlocked ? "diagnostic.ai.blocked" : "diagnostic.ai.unavailable")),
          basis: [status, ms].filter { !$0.isEmpty }.joined(separator: " · "),
          detail: "https://gemini.google.com/",
          tone: ok ? .matching : (regionBlocked ? .failure : .difference), showRegionLink: false))
    } else if let web = macSample?.checks?.first(where: { $0.kind == "gemini_web" }) {
      let regionBlocked = web.errorCode == "target_region_blocked" || web.httpStatus == 403
      let ok = !regionBlocked && web.state == "observed"
      let status = web.httpStatus > 0 ? "HTTP \(web.httpStatus)" : ""
      let ms = web.durationMS > 0 ? "\(web.durationMS) ms" : ""
      let basis =
        ok || web.httpStatus > 0
        ? [status, ms].filter { !$0.isEmpty }.joined(separator: " · ")
        : E.checkProblem(web.errorCode, context: context)
      rows.append(
        AIEngineCheckRow(
          id: "probe_gemini", title: context.text("diagnostic.ai.gemini_web"),
          verdict: context.text(ok ? "diagnostic.ai.reachable" : (regionBlocked ? "diagnostic.ai.blocked" : "diagnostic.ai.unavailable")),
          basis: basis,
          detail: E.checkText(web, context: context),
          tone: ok ? .matching : (regionBlocked ? .failure : .difference), showRegionLink: false))
    }
    if let api = routeReport?.probes.first(where: { $0.target.contains("generativelanguage.googleapis.com") }) {
      let regionBlocked = api.errorCode == "target_region_blocked"
      let gatewayOK =
        !regionBlocked
        && (api.errorCode == "target_api_auth_required" || api.httpStatus == 401
          || (api.httpStatus >= 200 && api.httpStatus < 400))
      let verdictKey =
        gatewayOK
        ? "diagnostic.ai.api_gateway_ok"
        : (regionBlocked || api.httpStatus == 403 ? "diagnostic.ai.blocked" : "diagnostic.ai.unavailable")
      rows.append(
        AIEngineCheckRow(
          id: "probe_gemini_api", title: context.text("diagnostic.ai.gemini_api"),
          verdict: context.text(verdictKey),
          basis: api.httpStatus > 0 ? "HTTP \(api.httpStatus) · \(api.durationMS) ms" : E.checkProblem(api.errorCode, context: context),
          detail: "https://generativelanguage.googleapis.com/v1beta/models",
          tone: gatewayOK ? .matching : (regionBlocked || api.httpStatus == 403 ? .failure : .difference),
          showRegionLink: false))
    } else if let api = macSample?.checks?.first(where: { $0.kind == "gemini_api" }) {
      let regionBlocked = api.errorCode == "target_region_blocked"
      let gatewayOK = !regionBlocked && api.state == "observed"
      let verdictKey =
        gatewayOK
        ? "diagnostic.ai.api_gateway_ok"
        : (regionBlocked || api.httpStatus == 403 ? "diagnostic.ai.blocked" : "diagnostic.ai.unavailable")
      rows.append(
        AIEngineCheckRow(
          id: "probe_gemini_api", title: context.text("diagnostic.ai.gemini_api"),
          verdict: context.text(verdictKey),
          basis: api.httpStatus > 0 ? "HTTP \(api.httpStatus) · \(api.durationMS) ms" : E.checkProblem(api.errorCode, context: context),
          detail: E.checkText(api, context: context),
          tone: gatewayOK ? .matching : (regionBlocked || api.httpStatus == 403 ? .failure : .difference),
          showRegionLink: false))
    }
    if rows.isEmpty {
      rows.append(
        AIEngineCheckRow(
          id: "gemini_pending", title: context.text("diagnostic.ai.gemini_web"),
          verdict: context.text(waiting ? "browser.check_checking" : "native_diagnostic.4d2966c438"),
          basis: context.text("diagnostic.ai.run_hint"),
          detail: "", tone: .pending, showRegionLink: false))
    }
    let ipType = sample?.intelligence?.ipType ?? macSample?.intelligence?.ipType ?? routeReport?.ipType
    let (badge, tone, statusKind, summary) = summarizeRows(
      rows, engineName: "Gemini", ipType: ipType, waiting: waiting, context: context)
    return AIEngineReadinessModel(
      engine: .gemini, label: "Gemini", badge: badge, summary: summary, tone: tone,
      statusKind: statusKind, rows: rows)
  }

  private static func summarizeRows(
    _ rows: [AIEngineCheckRow], engineName: String, ipType: String?,
    waiting: Bool, context: PresentationContext
  ) -> (String, EnvironmentDiagnosticPresentation.Tone, AIEngineReadinessModel.StatusKind, String) {
    if waiting {
      return (
        context.text("browser.check_checking"), .pending, .checking,
        context.text("diagnostic.ai.summary_checking", ["engine": engineName]))
    }
    if rows.contains(where: { $0.tone == .failure }) {
      let regionBlocked = rows.contains {
        $0.tone == .failure && $0.verdict == context.text("diagnostic.ai.blocked")
      }
      return (
        context.text("diagnostic.ai.badge_issue"), .failure,
        regionBlocked ? .regionBlocked : .blocked,
        context.text("diagnostic.ai.summary_issue", ["engine": engineName]))
    }
    if rows.allSatisfy({ $0.tone == .pending }) {
      return (
        context.text("native_diagnostic.4d2966c438"), .pending, .notRun,
        context.text("diagnostic.ai.summary_pending", ["engine": engineName]))
    }
    if rows.contains(where: { $0.tone == .difference }) {
      return (
        context.text("diagnostic.ai.badge_warn"), .difference, .partial,
        context.text("diagnostic.ai.summary_warn", ["engine": engineName]))
    }
    if ipType == "hosting" {
      return (
        context.text("diagnostic.ai.badge_dc"), .difference, .readyDatacenter,
        context.text("diagnostic.ai.summary_dc", ["engine": engineName]))
    }
    return (
      context.text("diagnostic.ai.badge_ok"), .matching, .ready,
      context.text("diagnostic.ai.summary_ok", ["engine": engineName]))
  }
}
