import Foundation
import PaxClient

public struct DiagnosticBaseline: Sendable, Equatable, Codable {
  public let ip: String
  public let score: Int?
  public let country: String
  public let claudeEdge: String
  public let at: Date
  public init(ip: String, score: Int?, country: String, claudeEdge: String, at: Date) {
    self.ip = ip
    self.score = score
    self.country = country
    self.claudeEdge = claudeEdge
    self.at = at
  }
}

public struct DiagnosticDiffSummary: Sendable, Equatable {
  public let isPinned: Bool
  public let prefix: String
  public let summary: String
  public let details: [String]
  public let tone: EnvironmentDiagnosticPresentation.Tone
}

public struct PurityPassportModel: Sendable, Equatable {
  public struct FactCell: Sendable, Equatable {
    public let title: String
    public let value: String
    public let tone: EnvironmentDiagnosticPresentation.Tone
  }
  public struct BillRow: Sendable, Equatable {
    public let title: String
    public let source: String
    public let deltaText: String
    public let capBadge: String?
    public let tone: EnvironmentDiagnosticPresentation.Tone
    public let isStart: Bool
    public let isTotal: Bool
  }
  public let score: Int?
  public let ceiling: Int
  public let tierLabel: String
  public let riskLabel: String
  public let tone: EnvironmentDiagnosticPresentation.Tone
  public let ip: String
  public let maskedIP: String
  public let location: String
  public let asnOrg: String
  public let verdictLine: String
  public let sourceCount: Int
  public let facts6: [FactCell]
  public let mrzCode: String
  public let billRows: [BillRow]
  public let autoExpandBill: Bool
}

public enum NetworkDiagnosticPurityPresentation {
  public static func maskIP(_ ip: String) -> String {
    guard !ip.isEmpty else { return "" }
    let v4 = ip.split(separator: ".")
    if v4.count == 4 { return "\(v4[0]).\(v4[1]).***.\(v4[3])" }
    let v6 = ip.split(separator: ":")
    if v6.count >= 3 { return "\(v6[0]):\(v6[1]):***:\(v6.last!)" }
    return ip
  }

  public static func model(
    ip: String, report: NetworkDiagnosticReport?, hasIPv6: Bool?,
    at: Date?, context: PresentationContext = .chinese
  ) -> PurityPassportModel {
    let intel = report?.excludingProviderEvidence("ipx.al")
    let evaluated = evaluate(intel, context: context)
    let tier = tierInfo(evaluated.score, context: context)

    let primarySource =
      intel?.sources.first {
        !$0.org.isEmpty && (intel?.country.isEmpty == true || $0.country == intel?.country)
      } ?? intel?.sources.first { !$0.org.isEmpty }
    let countryRaw =
      intel?.country.isEmpty == false ? intel!.country : (report?.exit?.country ?? "")
    let countryName =
      countryRaw.isEmpty
      ? "" : NetworkDiagnosticPresentation.countryName(countryRaw, context: context)
    let city =
      primarySource?.city.isEmpty == false ? primarySource!.city : (report?.exit?.city ?? "")
    let location = [countryName, city].filter { !$0.isEmpty }.joined(separator: " · ")
    let asn = normalizeASN(primarySource?.asn ?? report?.exit?.asn ?? "")
    let org = primarySource?.org ?? ""
    let asnOrg = [asn, org].filter { !$0.isEmpty }.joined(separator: " ")

    let sourceCount = independentSourceCount(intel)
    let facts6 = buildSixFacts(
      intel: intel, asn: asn, hasIPv6: hasIPv6, evaluated: evaluated, context: context)
    let verdictLine = buildVerdictLine(
      score: evaluated.score, ceiling: evaluated.ceiling, countryName: countryName,
      intel: intel, asn: asn, evaluated: evaluated, context: context)
    let mrzCode = buildMRZ(
      ip: ip, countryCode: countryRaw.uppercased(), asn: asn, intel: intel,
      evaluated: evaluated, at: at ?? report?.at)

    return PurityPassportModel(
      score: evaluated.score, ceiling: evaluated.ceiling,
      tierLabel: tier.label, riskLabel: tier.risk, tone: tier.tone,
      ip: ip, maskedIP: maskIP(ip),
      location: location.isEmpty ? context.text("diagnostic.passport.location_unknown") : location,
      asnOrg: asnOrg, verdictLine: verdictLine, sourceCount: sourceCount,
      facts6: facts6, mrzCode: mrzCode, billRows: evaluated.billRows,
      autoExpandBill: evaluated.score == nil || (evaluated.score ?? 100) < 80)
  }

  public static func diff(
    currentIP: String, currentScore: Int?, currentCountry: String, currentEdge: String,
    pinned: DiagnosticBaseline?, previousIP: String?, previousScore: Int?,
    previousCountry: String?, previousEdge: String?, previousAt: Date?,
    context: PresentationContext = .chinese
  ) -> DiagnosticDiffSummary? {
    let refIP: String
    let refScore: Int?
    let refEdge: String
    let isPinned: Bool
    if let pinned {
      refIP = pinned.ip
      refScore = pinned.score
      refEdge = pinned.claudeEdge
      isPinned = true
    } else if let previousIP, !previousIP.isEmpty {
      refIP = previousIP
      refScore = previousScore
      refEdge = previousEdge ?? ""
      isPinned = false
    } else {
      return nil
    }
    guard !currentIP.isEmpty else { return nil }
    let prefix = context.text(
      isPinned ? "diagnostic.diff.prefix_pinned" : "diagnostic.diff.prefix_last")
    var parts: [String] = []
    var details: [String] = []
    var tone: EnvironmentDiagnosticPresentation.Tone = .matching

    if currentIP == refIP {
      parts.append(context.text("diagnostic.diff.ip_same"))
      details.append(context.text("diagnostic.diff.detail_ip_same", ["ip": maskIP(currentIP)]))
    } else {
      parts.append(context.text("diagnostic.diff.ip_changed"))
      details.append(
        context.text(
          "diagnostic.diff.detail_ip_changed",
          ["old": maskIP(refIP), "new": maskIP(currentIP)]))
      tone = .difference
    }

    if let cur = currentScore, let old = refScore {
      let delta = cur - old
      if delta == 0 {
        parts.append(context.text("diagnostic.diff.score_same", ["score": String(cur)]))
      } else if delta < 0 {
        parts.append(
          context.text(
            "diagnostic.diff.score_down", ["delta": String(abs(delta)), "score": String(cur)]))
        tone = delta <= -15 ? .failure : .difference
      } else {
        parts.append(
          context.text("diagnostic.diff.score_up", ["delta": String(delta), "score": String(cur)]))
      }
      details.append(
        context.text("diagnostic.diff.detail_score", ["old": String(old), "new": String(cur)]))
    } else if let cur = currentScore {
      parts.append(context.text("diagnostic.diff.score_now", ["score": String(cur)]))
    }

    if !currentEdge.isEmpty && !refEdge.isEmpty && currentEdge != refEdge {
      parts.append(
        context.text("diagnostic.diff.edge_changed", ["old": refEdge, "new": currentEdge]))
      details.append(
        context.text("diagnostic.diff.detail_edge", ["old": refEdge, "new": currentEdge]))
      if tone == .matching { tone = .information }
    }
    if details.isEmpty { details.append(context.text("diagnostic.diff.no_changes")) }
    return DiagnosticDiffSummary(
      isPinned: isPinned, prefix: prefix, summary: parts.joined(separator: " · "),
      details: details, tone: tone)
  }

  private static func buildSixFacts(
    intel: NetworkDiagnosticReport?, asn: String, hasIPv6: Bool?, evaluated: PurityEvaluation,
    context: PresentationContext
  ) -> [PurityPassportModel.FactCell] {
    let typeVal: String
    let typeTone: EnvironmentDiagnosticPresentation.Tone
    let inferredResidential: Bool = {
      guard let intel, intel.ipType.isEmpty, evaluated.vpsOrg == nil else { return false }
      let dcClear = intel.facts.contains {
        ($0.group == "risk" || $0.group == "source_risk") && $0.label == "机房 IP" && $0.state == "clear"
      }
      let mobHit = intel.facts.contains {
        ($0.group == "risk" || $0.group == "source_risk") && $0.label == "移动网络" && $0.state == "hit"
      }
      return dcClear && !mobHit && !asn.isEmpty
    }()
    if evaluated.vpsOrg != nil {
      typeVal = context.text("diagnostic.fact6.type_vps")
      typeTone = .difference
    } else if intel?.ipType == "hosting" {
      typeVal = context.text("diagnostic.fact6.type_dc")
      typeTone = .difference
    } else if intel?.ipType == "isp" || inferredResidential {
      typeVal = context.text("diagnostic.fact6.type_residential")
      typeTone = .matching
    } else if intel?.ipType == "mobile" {
      typeVal = context.text("diagnostic.fact6.type_mobile")
      typeTone = .matching
    } else {
      typeVal = context.text("diagnostic.fact6.unknown")
      typeTone = .pending
    }

    let originVal: String
    let originTone: EnvironmentDiagnosticPresentation.Tone
    if let o = evaluated.originFact, o.hasPrefix("native|") {
      originVal = context.text("diagnostic.fact6.native", ["cc": String(o.dropFirst(7))])
      originTone = .matching
    } else if let o = evaluated.originFact, o.hasPrefix("broadcast|") {
      let pair = String(o.dropFirst(10)).replacingOccurrences(of: ">", with: " → ")
      originVal = context.text("diagnostic.fact6.broadcast", ["pair": pair])
      originTone = .difference
    } else {
      originVal = context.text("diagnostic.fact6.unconfirmed")
      originTone = .pending
    }

    let blVal =
      evaluated.hasAbuseOrVulns
      ? context.text("diagnostic.fact6.bl_hit")
      : (intel == nil ? context.text("diagnostic.fact6.unknown") : context.text("diagnostic.fact6.bl_clean"))
    let blTone: EnvironmentDiagnosticPresentation.Tone =
      evaluated.hasAbuseOrVulns ? .failure : (intel == nil ? .pending : .matching)

    let geoCount = Set(
      (intel?.sources ?? []).filter { $0.providerID != "ripestat" && !$0.country.isEmpty }.map(\.name)
    ).count
    let geoVal: String
    let geoTone: EnvironmentDiagnosticPresentation.Tone
    if geoCount == 0 {
      geoVal = context.text("diagnostic.fact6.unknown")
      geoTone = .pending
    } else if evaluated.countryDisagreement {
      geoVal = context.text("diagnostic.fact6.geo_split")
      geoTone = .difference
    } else {
      geoVal = context.text("diagnostic.fact6.geo_match", ["count": String(geoCount)])
      geoTone = .matching
    }

    let proxyVal =
      evaluated.hasVPNOrProxy
      ? context.text("diagnostic.fact6.proxy_hit")
      : (intel == nil ? context.text("diagnostic.fact6.unknown") : context.text("diagnostic.fact6.proxy_clean"))
    let proxyTone: EnvironmentDiagnosticPresentation.Tone =
      evaluated.hasVPNOrProxy ? .failure : (intel == nil ? .pending : .matching)

    let protoVal: String
    let protoTone: EnvironmentDiagnosticPresentation.Tone
    if let hasIPv6 {
      protoVal = context.text(hasIPv6 ? "diagnostic.fact6.dual_stack" : "diagnostic.fact6.ipv4_only")
      protoTone = .matching
    } else {
      protoVal = context.text("diagnostic.fact6.ipv4_default")
      protoTone = .pending
    }

    return [
      .init(title: context.text("diagnostic.fact6.k_type"), value: typeVal, tone: typeTone),
      .init(title: context.text("diagnostic.fact6.k_origin"), value: originVal, tone: originTone),
      .init(title: context.text("diagnostic.fact6.k_blacklist"), value: blVal, tone: blTone),
      .init(title: context.text("diagnostic.fact6.k_geo"), value: geoVal, tone: geoTone),
      .init(title: context.text("diagnostic.fact6.k_proxy"), value: proxyVal, tone: proxyTone),
      .init(title: context.text("diagnostic.fact6.k_proto"), value: protoVal, tone: protoTone),
    ]
  }

  private static func buildVerdictLine(
    score: Int?, ceiling: Int, countryName: String, intel: NetworkDiagnosticReport?,
    asn: String, evaluated: PurityEvaluation, context: PresentationContext
  ) -> String {
    guard let score else { return context.text("diagnostic.verdict.insufficient") }
    if score >= 90 { return context.text("diagnostic.verdict.ultra", ["place": countryName]) }
    if score >= 80 { return context.text("diagnostic.verdict.clean", ["place": countryName]) }
    if score >= 65 {
      let kind =
        evaluated.vpsOrg ?? (intel?.ipType == "hosting" ? context.text("diagnostic.fact6.type_dc") : asn)
      return context.text("diagnostic.verdict.neutral", ["place": countryName, "kind": kind])
    }
    if score >= 50 { return context.text("diagnostic.verdict.mixed", ["place": countryName]) }
    return context.text("diagnostic.verdict.risky", ["cap": String(ceiling)])
  }

  private static func buildMRZ(
    ip: String, countryCode: String, asn: String, intel: NetworkDiagnosticReport?,
    evaluated: PurityEvaluation, at: Date?
  ) -> String {
    let ipPart = ip.isEmpty ? "UNKNOWN" : maskIP(ip)
    let cc = countryCode.count == 2 ? countryCode : "UN"
    let asnPart = asn.isEmpty ? "AS0" : asn
    let typePart =
      evaluated.vpsOrg != nil
      ? "VPS" : (intel?.ipType.isEmpty == false ? intel!.ipType.uppercased() : "UNK")
    let originPart: String
    if let o = evaluated.originFact, o.hasPrefix("broadcast|") {
      originPart = "BCAST:" + String(o.dropFirst(10))
    } else if let o = evaluated.originFact, o.hasPrefix("native|") {
      originPart = "NATIVE:" + String(o.dropFirst(7))
    } else {
      originPart = "ORIGIN:UN"
    }
    let scorePart = evaluated.score.map { "\($0)/\(evaluated.ceiling)" } ?? "N/A"
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd"
    return "PAX<<\(ipPart)<<\(cc)<<\(asnPart)<<\(typePart)<<\(originPart)<<SCORE:\(scorePart)<<\(formatter.string(from: at ?? Date()))"
  }
}
