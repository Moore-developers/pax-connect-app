import Foundation
import PaxClient

extension EnvironmentDiagnosticPresentation {
  /// Compact conclusions preserve full readings in the same row's details.
  public static func assessedRows(
    _ report: EnvironmentDiagnosticReport?, local: NetworkDiagnosticEnvironment?, waiting: Bool,
    includePhysical: Bool = true, context: PresentationContext = .chinese
  ) -> [Row] {
    let raw = mergedRows(report, local: local, waiting: waiting, context: context)
    guard let report else { return raw }
    let mac = report.mac
    let web = report.browser
    return raw.map { row in
      if row.kind == "location" || row.kind == "ipv6" { return row }
      var value = row.value
      var tone = row.tone
      var extra = riskExplanation(for: row.kind, context: context)
      switch row.kind {
      case "public_ip":
        let pairs = [("IPv4", mac.ipv4, web.ipv4), ("IPv6", mac.ipv6, web.ipv6)].filter {
          !$0.1.isEmpty && !$0.2.isEmpty
        }
        if let different = pairs.first(where: { $0.1 != $0.2 }) {
          value = context.text(
            "environment_evidence.8cd21214ae", ["arg0": String(describing: different.0)])
          tone = .difference
        } else if let first = pairs.first {
          value = context.text(
            "environment_evidence.e4e09c688d",
            ["arg0": String(describing: first.0), "arg1": String(describing: first.1)])
          tone = .information
        } else {
          value =
            waiting
            ? context.text("environment_evidence.1ef8818116")
            : context.text("environment_evidence.b1b841c146")
          tone = waiting ? .pending : .failure
        }
      case "language":
        let a = local?.languages.map { Locale(identifier: $0).identifier } ?? []
        let b = web.languages.map { Locale(identifier: $0).identifier }
        if !a.isEmpty && !b.isEmpty {
          let locale = Locale(identifier: context.language == .chinese ? "zh_CN" : "en")
          let names = web.languages.map { locale.localizedString(forIdentifier: $0) ?? $0 }
          value =
            a == b
            ? context.text("environment_evidence.c04b31fba1") + names.joined(separator: " → ")
            : context.text("environment_evidence.45ada6e86e")
          tone = .information
        } else {
          value =
            waiting
            ? context.text("environment_evidence.5e3cf85bdf")
            : context.text("environment_evidence.b34d663bf8")
        }
      case "timezone":
        if let zone = local?.timezone, !zone.isEmpty, !web.timezone.isEmpty,
          let a = TimeZone(identifier: zone), let b = TimeZone(identifier: web.timezone)
        {
          if zone == web.timezone {
            value =
              context.text("environment_evidence.0d78716951")
              + timezone(zone, at: report.at, context: context)
          } else {
            value =
              a.secondsFromGMT(for: report.at) == b.secondsFromGMT(for: report.at)
              ? context.text("environment_evidence.1600075c94")
              : context.text("environment_evidence.7e5b67df49")
          }
          tone = zone == web.timezone ? .information : .difference
        } else {
          value =
            waiting
            ? context.text("environment_evidence.8ea304fc23")
            : context.text("environment_evidence.5cc836cd9c")
        }
      case "dns":
        let verdict = dnsPathAssessment(report, waiting: waiting, context: context)
        value = verdict.text
        tone = verdict.tone
        let a = Set(mac.resolvers.map(\.ip))
        let b = Set(web.resolvers.map(\.ip))
        extra =
          context.text(
            "environment_evidence.3d3e5014d3",
            ["arg0": String(describing: a.count), "arg1": String(describing: b.count)])
          + dnsPathDetails(mac, name: "Mac", context: context) + "\n"
          + dnsPathDetails(
            web, name: context.text("environment_evidence.e19c3b9e26"), context: context)
      case "webrtc":
        let verdict = webRTCVerdict(web, pending: web.complete != true && waiting, context: context)
        value = verdict.summary
        tone = verdict.tone
        var parts: [String] = []
        if includePhysical, let physical = verdict.physicalDetail { parts.append(physical) }
        if let udpDetail = macUDPStunDetail(mac, context: context) { parts.append(udpDetail) }
        extra = parts.joined(separator: "\n")
      default: break
      }
      var detail = row.value + "\n" + row.detail + (extra.isEmpty ? "" : "\n" + extra)
      if row.kind == "dns" {
        for (name, sample) in [
          ("Mac", mac), (context.text("environment_evidence.e19c3b9e26"), web),
        ] {
          detail +=
            "\n" + name + context.text("environment_evidence.aa9c277ffa")
            + sample.resolvers.map {
              $0.ip + " · "
                + NetworkDiagnosticPresentation.countryName($0.country, context: context) + " · "
                + $0.organization
            }.joined(separator: "\n")
        }
      }
      return Row(
        title: row.kind, symbol: row.symbol, value: value, detail: detail, tone: tone,
        context: context)
    }
  }

  /// Shared by structured UI details and the report's evidence text.
  public static func riskExplanation(for title: String, context: PresentationContext = .chinese)
    -> String
  {
    switch title {
    case "public_ip": context.text("environment_evidence.51b757bcd4")
    case "language": context.text("environment_evidence.171bcfd4b6")
    case "timezone": context.text("environment_evidence.0d41ecc17c")
    case "dns": context.text("environment_evidence.9569d25d40")
    default: ""
    }
  }

  public struct SplitExitColumn: Sendable, Equatable {
    public let kind: String
    public let title: String
    public let ip: String
    public let location: String
    public let note: String
    public let tone: Tone
  }

  public struct SplitExitVerdict: Sendable, Equatable {
    public let mode: String
    public let modeLabel: String
    public let badge: String
    public let tone: Tone
    public let notice: String
    public let columns: [SplitExitColumn]
  }

  /// Three-way expectation-aware split-tunnel comparison: overseas browser, domestic browser, Mac terminal.
  public static func splitExitVerdict(
    _ report: EnvironmentDiagnosticReport?, fallbackProxyMode: String = "",
    context: PresentationContext = .chinese
  ) -> SplitExitVerdict {
    let rawMode = report?.proxyMode.isEmpty == false ? report!.proxyMode : fallbackProxyMode
    let mode = ["rule", "global", "direct"].contains(rawMode) ? rawMode : "rule"
    let modeLabel: String =
      switch mode {
      case "global": context.text("diagnostic.split.mode.global")
      case "direct": context.text("diagnostic.split.mode.direct")
      default: context.text("diagnostic.split.mode.rule")
      }
    let checks = report?.browser.checks ?? []
    let ipinfo = checks.first { $0.kind == "echo_ipinfo" && $0.state == "observed" }
    let cf = checks.first { $0.kind == "echo_cf" && $0.state == "observed" }
    let ipip = checks.first { $0.kind == "echo_ipip" && $0.state == "observed" }
    let overseasCheck = ipinfo ?? cf
    let overseasParsed = overseasCheck.map { exitParts($0.value) }
    let overseasIP =
      overseasParsed?.ip.isEmpty == false
      ? overseasParsed!.ip
      : (report?.browser.ipv4.isEmpty == false ? report!.browser.ipv4 : report?.browser.ipv6 ?? "")
    let overseasLoc =
      overseasParsed?.location.map { formattedLocation($0, kind: overseasCheck?.kind ?? "", context: context) }
      ?? (report.map { location($0.browser, context: context) } ?? "")

    let domesticParsed = ipip.map { exitParts($0.value) }
    let domesticIP = domesticParsed?.ip ?? ""
    let domesticLoc = domesticParsed?.location ?? ""

    let macIP =
      report?.mac.ipv4.isEmpty == false ? report!.mac.ipv4 : (report?.mac.ipv6 ?? "")
    let macLoc = report.map { location($0.mac, context: context) } ?? ""

    let hasOverseas = !overseasIP.isEmpty
    let hasDomestic = !domesticIP.isEmpty
    let hasMac = !macIP.isEmpty
    let sameFamilyDom = hasOverseas && hasDomestic && (overseasIP.contains(":") == domesticIP.contains(":"))
    let sameFamilyMac = hasOverseas && hasMac && (overseasIP.contains(":") == macIP.contains(":"))
    let terminalMatchesOverseas = sameFamilyMac && macIP == overseasIP
    let domesticDiffersOverseas = sameFamilyDom && domesticIP != overseasIP
    let domesticEqualsOverseas = sameFamilyDom && domesticIP == overseasIP

    let badge: String
    let tone: Tone
    let notice: String
    var domesticTone: Tone = hasDomestic ? .information : .pending
    var terminalTone: Tone = hasMac ? .information : .pending

    if !hasOverseas && !hasDomestic && !hasMac {
      badge = context.text("diagnostic.split.verdict.pending")
      tone = .pending
      notice = ""
    } else if sameFamilyMac && !terminalMatchesOverseas {
      badge = context.text("diagnostic.split.verdict.terminal_split")
      tone = .failure
      terminalTone = .failure
      notice = context.text("diagnostic.split.notice.terminal_split")
    } else if mode == "rule" {
      if domesticDiffersOverseas {
        badge = context.text("diagnostic.split.verdict.rule_ok")
        tone = .matching
        domesticTone = .matching
        terminalTone = terminalMatchesOverseas ? .matching : terminalTone
        notice = ""
      } else if domesticEqualsOverseas {
        badge = context.text("diagnostic.split.verdict.all_same")
        tone = .information
        domesticTone = .information
        terminalTone = terminalMatchesOverseas ? .matching : terminalTone
        notice = context.text("diagnostic.split.notice.rule_same")
      } else {
        badge = context.text("diagnostic.split.verdict.partial")
        tone = .pending
        notice = ""
      }
    } else if mode == "global" {
      if domesticEqualsOverseas {
        badge = context.text("diagnostic.split.verdict.global_ok")
        tone = .matching
        domesticTone = .matching
        terminalTone = terminalMatchesOverseas ? .matching : terminalTone
        notice = ""
      } else if domesticDiffersOverseas {
        badge = context.text("diagnostic.split.verdict.global_drift")
        tone = .difference
        domesticTone = .difference
        notice = context.text("diagnostic.split.notice.global_drift")
      } else {
        badge = context.text("diagnostic.split.verdict.partial")
        tone = .pending
        notice = ""
      }
    } else {
      if domesticEqualsOverseas {
        badge = context.text("diagnostic.split.verdict.direct_ok")
        tone = .matching
        domesticTone = .matching
        terminalTone = terminalMatchesOverseas ? .matching : terminalTone
        notice = ""
      } else if domesticDiffersOverseas {
        badge = context.text("diagnostic.split.verdict.direct_split")
        tone = .difference
        domesticTone = .difference
        notice = context.text("diagnostic.split.notice.direct_split")
      } else {
        badge = context.text("diagnostic.split.verdict.partial")
        tone = .pending
        notice = ""
      }
    }

    let missingText = context.text("diagnostic.split.missing")
    let overseasNote =
      !hasOverseas
      ? missingText
      : mode == "direct"
        ? context.text("diagnostic.split.note.direct")
        : context.text("diagnostic.split.note.proxy")
    let domesticNote =
      !hasDomestic
      ? missingText
      : domesticDiffersOverseas
        ? context.text("diagnostic.split.note.domestic_direct")
        : context.text("diagnostic.split.note.same_as_overseas")
    let terminalNote =
      !hasMac
      ? missingText
      : sameFamilyMac
        ? (terminalMatchesOverseas
          ? context.text("diagnostic.split.note.terminal_match")
          : context.text("diagnostic.split.note.terminal_mismatch"))
        : context.text("diagnostic.split.note.terminal_observed")

    let columns: [SplitExitColumn] = [
      SplitExitColumn(
        kind: "overseas", title: context.text("diagnostic.split.col.overseas"),
        ip: hasOverseas ? overseasIP : "—", location: overseasLoc,
        note: overseasNote, tone: hasOverseas ? .matching : .pending),
      SplitExitColumn(
        kind: "domestic", title: context.text("diagnostic.split.col.domestic"),
        ip: hasDomestic ? domesticIP : "—", location: domesticLoc,
        note: domesticNote, tone: domesticTone),
      SplitExitColumn(
        kind: "terminal", title: context.text("diagnostic.split.col.terminal"),
        ip: hasMac ? macIP : "—", location: macLoc,
        note: terminalNote, tone: terminalTone),
    ]
    return SplitExitVerdict(
      mode: mode, modeLabel: modeLabel, badge: badge, tone: tone, notice: notice, columns: columns)
  }

  public static func exitAssessment(
    _ checks: [EnvironmentDiagnosticReport.Check], proxyMode: String = "",
    context: PresentationContext = .chinese
  )
    -> NetworkDiagnosticPresentation.Assessment
  {
    let a = checks.first { $0.kind == "echo_ipip" && $0.state == "observed" }
      .map { exitParts($0.value).ip }
    let b = checks.first { $0.kind == "echo_ipinfo" && $0.state == "observed" }
      .map { exitParts($0.value).ip }
    guard let a, let b, !a.isEmpty, !b.isEmpty else {
      return .init(text: context.text("environment_evidence.dc0767f559"), tone: .pending)
    }
    guard a.contains(":") == b.contains(":") else {
      return .init(text: context.text("environment_evidence.27c1178bb0"), tone: .information)
    }
    if a == b {
      return .init(text: context.text("environment_evidence.ca00570dd3"), tone: .information)
    }
    if proxyMode == "rule" {
      return .init(text: context.text("diagnostic.split.verdict.rule_ok"), tone: .matching)
    }
    return .init(text: context.text("browser.check_exit_mismatch"), tone: .difference)
  }

  private static func formattedLocation(
    _ raw: String, kind: String, context: PresentationContext
  ) -> String {
    guard kind == "echo_ipinfo" else { return raw }
    let fields = raw.components(separatedBy: ", ")
    let country = fields.first ?? ""
    let name =
      country.isEmpty ? "" : NetworkDiagnosticPresentation.countryName(country, context: context)
    return ([name] + fields.dropFirst()).filter { !$0.isEmpty }.joined(separator: " · ")
  }

  public static func exitReading(
    _ check: EnvironmentDiagnosticReport.Check, context: PresentationContext = .chinese
  ) -> String {
    guard check.kind == "echo_ipip" || check.kind == "echo_ipinfo" else { return check.value }
    let (ip, location) = exitParts(check.value)
    guard let location else { return ip + " · " + context.text("browser.check_exit_no_location") }
    if check.kind == "echo_ipip" { return ip + " · " + location }
    let fields = location.components(separatedBy: ", ")
    let country = fields.first ?? ""
    let name =
      country.isEmpty ? "" : NetworkDiagnosticPresentation.countryName(country, context: context)
    return ([ip, name] + fields.dropFirst()).filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private static func exitParts(_ value: String) -> (ip: String, location: String?) {
    let parts = value.components(separatedBy: " · ")
    return (parts[0], parts.dropFirst().first)
  }
}
