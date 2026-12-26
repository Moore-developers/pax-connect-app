import AppKit
import PaxCore
import PaxUI

extension NetworkDiagnosticView {
  typealias E = EnvironmentDiagnosticPresentation

  func showEnvironmentBlock() {
    append(environmentSummary())
    append(splitExitCard())
    if let conn = connectivityGridCard(forSingleRoute: false) {
      append(conn)
    }
    let environment = store.currentEnvironment
    let title = text(context.text("diagnostic.overview.environment"))
    title.font = PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyTitle, weight: .semibold)
    let stamp =
      context.text(
        environment?.stale == true ? "native_diagnostic.46acb06da6" : "native_diagnostic.d3aababeca"
      )
      + MeasurementTimestamp.text(environment?.report?.at)
    append(
      horizontal([
        title, text("Mac · " + browserName, secondary: true), NSView(),
        text(stamp, secondary: true),
      ]))
    append(mergedEnvironmentCard())
  }

  func currentEnvironmentPassportModel() -> PurityPassportModel {
    let environment = store.currentEnvironment
    let overview = E.overview(environment?.report, context: context)
    let hasIPv6 = environment?.report.map {
      !$0.browser.ipv6.isEmpty || !$0.mac.ipv6.isEmpty
    }
    return NetworkDiagnosticPurityPresentation.model(
      ip: overview.address, report: overview.intelligence, hasIPv6: hasIPv6,
      at: environment?.report?.at, context: context)
  }

  var browserName: String {
    let name = store.currentEnvironment?.report?.browser.browser ?? ""
    return name.isEmpty ? context.text("diagnostic.overview.default_browser") : name
  }

  private func environmentSummary() -> NSView {
    let environment = store.currentEnvironment
    let model = currentEnvironmentPassportModel()
    let browser = environment?.report?.browser
    let hasBrowserIP = [browser?.ipv4, browser?.ipv6].contains { $0?.isEmpty == false }
    let tagText =
      model.ip.isEmpty ? context.text("common.unknown") : hasBrowserIP ? browserName : "Mac"
    let stamp = MeasurementTimestamp.text(environment?.report?.at)
    return passportHeroCard(
      model: model, scopeBadge: tagText, timestampText: stamp,
      accessibilityID: "diagnostic-environment-overview")
  }

  private func mergedEnvironmentCard() -> NSView {
    let environment = store.currentEnvironment
    let rows = E.assessedRows(
      environment?.report, local: environment?.local, waiting: environment?.busy == true,
      context: context)
    let order = ["public_ip", "dns", "webrtc", "ipv6", "language", "timezone", "location"]
    let ordered = rows.sorted {
      (order.firstIndex(of: $0.kind) ?? order.count)
        < (order.firstIndex(of: $1.kind) ?? order.count)
    }
    let table = diagnosticTable(
      ordered.map { row in
        diagnosticRow(
          title: row.title, kind: row.kind, subtitle: row.value, symbol: row.symbol,
          detail: environmentReadingDetails(row), tone: row.tone)
      })
    let result = card(
      vertical(
        [
          cardHeading("diagnostic.overview.checks", symbol: "laptopcomputer", count: rows.count),
          table,
        ],
        spacing: PaxTheme.Spacing.medium))
    result.setAccessibilityIdentifier("environment-merged-card")
    return result
  }

  private func environmentReadingDetails(_ row: E.Row) -> String {
    guard let report = store.currentEnvironment?.report else { return row.detail }
    let local = store.currentEnvironment?.local
    var lines: [String] = []
    for browser in [false, true] {
      if row.kind == "webrtc" && !browser { continue }
      let sample = browser ? report.browser : report.mac
      let name =
        browser
        ? (sample.browser.isEmpty ? context.text("native_diagnostic.e19c3b9e26") : sample.browser)
        : "Mac"
      lines.append(name + " · " + row.title)
      lines.append(
        context.text("native_diagnostic.2f3e61e480") + MeasurementTimestamp.text(report.at))
      switch row.kind {
      case "public_ip":
        lines += [
          "IPv4：" + E.familyValue(sample, v6: false, context: context),
          "IPv6：" + E.familyValue(sample, v6: true, context: context),
          context.text("native_diagnostic.35e12e464c") + E.location(sample, context: context),
          P.acquisitionSummary(sample.intelligence, context: context),
          (sample.intelligence?.providers ?? []).map {
            P.providerDetails(sample.intelligence, id: $0.id, context: context)
          }.joined(separator: "\n\n"),
        ]
      case "language":
        let languages = browser ? sample.languages : local?.languages ?? []
        lines += [
          context.text("native_diagnostic.315e93563e")
            + (languages.isEmpty
              ? context.text("native_diagnostic.e7954a2f3a") : languages.joined(separator: " → ")),
          context.text("native_diagnostic.8f466fd632")
            + (browser
              ? sample.region : local?.region ?? context.text("native_diagnostic.e7954a2f3a")),
        ]
      case "timezone":
        let zone = browser ? sample.timezone : local?.timezone ?? ""
        lines += [
          context.text("native_diagnostic.58600047a4")
            + (zone.isEmpty ? context.text("native_diagnostic.e7954a2f3a") : zone),
          context.text("native_diagnostic.eb22b3bfcb")
            + E.timezone(zone, at: report.at, context: context),
        ]
      case "dns":
        lines += [
          E.dnsPathDetails(
            sample, name: browser ? context.text("native_diagnostic.e19c3b9e26") : "Mac",
            context: context),
          context.text(
            "native_diagnostic.3cc64903bf", ["arg0": String(describing: sample.resolvers.count)]),
          context.text("native_diagnostic.bbb17e8cb8"),
        ]
        if !sample.dnsError.isEmpty {
          lines.append(
            context.text("native_diagnostic.edd04ba74c")
              + E.checkProblem(sample.dnsError, context: context))
        }
        lines += sample.resolvers.map {
          $0.ip + " · " + P.countryName($0.country, context: context) + " · " + $0.organization
        }
      case "webrtc":
        let verdict = E.webRTCVerdict(
          sample, pending: !sample.complete && store.currentEnvironment?.busy == true,
          context: context)
        lines += [verdict.text] + verdict.routeDetails
        if let physical = verdict.physicalDetail { lines.append(physical) }
        if let udpDetail = E.macUDPStunDetail(report.mac, context: context) {
          lines.append(udpDetail)
        }
        lines.append(
          context.text(
            "native_diagnostic.963e43ae47", ["arg0": String(describing: sample.rtcAddresses.count)])
        )
        if sample.rtcAddresses.isEmpty {
          lines.append(context.text("native_diagnostic.ff9a9d1d55"))
        }
        lines += sample.rtcAddresses
      default: return row.detail
      }
      let checks = (sample.checks ?? []).filter { check in
        switch row.kind {
        case "public_ip": ["ipv4", "ipv6", "ipv6_route", "intelligence"].contains(check.kind)
        case "dns": ["dns_session", "dns_query", "dns_result"].contains(check.kind)
        case "webrtc": check.kind.hasPrefix("rtc_")
        default: false
        }
      }
      if !checks.isEmpty {
        lines.append(context.text("native_diagnostic.d46cb91a2d"))
        lines += checks.map {
          $0.target + "："
            + E.checkText($0, ipv6Off: E.ipv6Exposure(report) == .off, context: context)
        }
      }
    }
    let explanation = E.riskExplanation(for: row.kind, context: context)
    if !explanation.isEmpty { lines.append(explanation) }
    return lines.joined(separator: "\n")
  }

}
