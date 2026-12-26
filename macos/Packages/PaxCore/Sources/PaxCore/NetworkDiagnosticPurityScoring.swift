import Foundation
import PaxClient

struct PurityEvaluation {
  let score: Int?
  let ceiling: Int
  let billRows: [PurityPassportModel.BillRow]
  let vpsOrg: String?
  let originFact: String?
  let hasVPNOrProxy: Bool
  let hasAbuseOrVulns: Bool
  let countryDisagreement: Bool
}

extension NetworkDiagnosticPurityPresentation {
  static let publicVPSASNs: [String: String] = [
    "AS25820": "IT7 Networks", "AS36352": "ColoCrossing", "AS20473": "Vultr",
    "AS14061": "DigitalOcean", "AS63949": "Akamai / Linode", "AS24940": "Hetzner",
    "AS16276": "OVH", "AS51167": "Contabo", "AS12876": "Scaleway",
    "AS202425": "RackNerd / IP Volume", "AS197540": "Netcup", "AS212238": "Datacamp / CDN77",
    "AS60068": "CDN77", "AS9009": "M247", "AS396982": "Google Cloud",
    "AS15169": "Google LLC", "AS16509": "Amazon AWS", "AS14618": "Amazon AWS",
    "AS8075": "Microsoft Azure", "AS31898": "Oracle Cloud", "AS45102": "Alibaba Cloud",
    "AS132203": "Tencent Cloud", "AS136907": "Huawei Cloud", "AS53667": "FranTech / BuyVM",
    "AS62563": "GTHost", "AS32244": "Liquid Web", "AS174": "Cogent",
    "AS49505": "Selectel", "AS206092": "Hostinger", "AS46606": "Unified Layer",
  ]

  static func evaluate(
    _ report: NetworkDiagnosticReport?, context: PresentationContext
  ) -> PurityEvaluation {
    guard let report else {
      return PurityEvaluation(
        score: nil, ceiling: 0,
        billRows: [insufficientRow(sources: 0, context: context)],
        vpsOrg: nil, originFact: nil, hasVPNOrProxy: false, hasAbuseOrVulns: false,
        countryDisagreement: false)
    }
    let originFact = report.facts.first { $0.group == "registration" && $0.label == "原生/广播" }?.value
    let vpsOrg = matchedVPS(report.sources)?.1
    let geoCountries = Set(
      report.sources.filter { $0.providerID != "ripestat" && $0.providerID != "ripestat-rir" }
        .map { $0.country.uppercased() }.filter { $0.count == 2 })
    let hasVPN = !hitSources(report.facts, labels: ["VPN", "代理", "Tor"]).isEmpty
    let hasAbuse = !hitSources(report.facts, labels: ["滥用标记", "恶意扫描", "威胁情报名单", "已知漏洞"]).isEmpty

    if report.scoreModel == "pax.purity.v1" {
      let billFacts = report.facts.filter { $0.group == "score_bill" }
      if let score = report.score {
        let rows = buildBillRowsFromFacts(
          score: score, ceiling: report.scoreCeiling, facts: billFacts, context: context)
        return PurityEvaluation(
          score: score, ceiling: report.scoreCeiling, billRows: rows,
          vpsOrg: vpsOrg, originFact: originFact, hasVPNOrProxy: hasVPN,
          hasAbuseOrVulns: hasAbuse, countryDisagreement: geoCountries.count >= 2)
      }
      return PurityEvaluation(
        score: nil, ceiling: 0,
        billRows: [insufficientRow(sources: independentSourceCount(report), context: context)],
        vpsOrg: vpsOrg, originFact: originFact, hasVPNOrProxy: hasVPN,
        hasAbuseOrVulns: hasAbuse, countryDisagreement: geoCountries.count >= 2)
    }

    var hits: [(String, String, Int, Int?, Bool)] = []
    let torSrc = hitSources(report.facts, labels: ["Tor"])
    if !torSrc.isEmpty {
      hits.append((context.text("diagnostic.bill.tor"), torSrc.joined(separator: " · "), -55, 25, true))
    }
    let vpnSrc = hitSources(report.facts, labels: ["代理", "VPN"])
    if vpnSrc.count >= 2 {
      hits.append((context.text("diagnostic.bill.vpn_multi"), vpnSrc.joined(separator: " · "), -28, 45, true))
    } else if vpnSrc.count == 1 {
      hits.append((context.text("diagnostic.bill.vpn_single"), vpnSrc[0], -16, 64, true))
    }
    let abuseSrc = hitSources(report.facts, labels: ["滥用标记", "恶意扫描", "威胁情报名单"])
    if !abuseSrc.isEmpty {
      hits.append((context.text("diagnostic.bill.abuse"), abuseSrc.joined(separator: " · "), -12, 55, true))
    }
    let vulnSrc = hitSources(report.facts, labels: ["已知漏洞"])
    if !vulnSrc.isEmpty {
      hits.append((context.text("diagnostic.bill.vulns"), vulnSrc.joined(separator: " · "), -8, 60, true))
    }
    let dcSrc = hitSources(report.facts, labels: ["机房 IP"])
    if report.ipType == "hosting" || !dcSrc.isEmpty {
      hits.append((
        context.text("diagnostic.bill.datacenter"),
        dcSrc.isEmpty ? context.text("diagnostic.bill.direct_source") : dcSrc.joined(separator: " · "),
        -15, nil, false))
    }
    if let (asn, org) = matchedVPS(report.sources) {
      hits.append((context.text("diagnostic.bill.vps", ["org": org]), asn, -8, 78, false))
    }
    if geoCountries.count >= 2 {
      hits.append((context.text("diagnostic.bill.geo_split"), geoCountries.sorted().joined(separator: " / "), -6, nil, false))
    }
    if let originFact, originFact.hasPrefix("broadcast|") {
      let pair = String(originFact.dropFirst(10)).replacingOccurrences(of: ">", with: " → ")
      hits.append((context.text("diagnostic.bill.broadcast", ["pair": pair]), "RIPEstat", -5, nil, false))
    }

    let validSources = independentSourceCount(report)
    let hasStrong = hits.contains { $0.4 }
    guard validSources >= 2 || hasStrong else {
      return PurityEvaluation(
        score: nil, ceiling: 0,
        billRows: [insufficientRow(sources: validSources, context: context)],
        vpsOrg: vpsOrg, originFact: originFact, hasVPNOrProxy: hasVPN,
        hasAbuseOrVulns: hasAbuse, countryDisagreement: geoCountries.count >= 2)
    }

    let totalDelta = hits.reduce(0) { $0 + $1.2 }
    let ceiling = hits.compactMap(\.3).min() ?? 100
    let finalScore = min(max(0, 100 + totalDelta), ceiling)
    var rows: [PurityPassportModel.BillRow] = []
    for h in hits {
      rows.append(
        .init(
          title: h.0, source: h.1, deltaText: "\(h.2)",
          capBadge: h.3.map { context.text("diagnostic.bill.cap_badge", ["cap": String($0)]) },
          tone: h.2 <= -20 ? .failure : .difference, isStart: false, isTotal: false))
    }
    if rows.isEmpty {
      rows.append(
        .init(
          title: context.text("diagnostic.bill.no_deductions"),
          source: context.text("diagnostic.bill.start_source"),
          deltaText: "0", capBadge: nil, tone: .matching, isStart: true, isTotal: false))
    }
    let cappedNote =
      ceiling < 100 && (100 + totalDelta) > ceiling
      ? context.text("diagnostic.bill.capped_note", ["cap": String(ceiling)]) : ""
    if !cappedNote.isEmpty {
      rows.append(
        .init(
          title: cappedNote, source: "", deltaText: "", capBadge: nil,
          tone: .difference, isStart: false, isTotal: true))
    }
    return PurityEvaluation(
      score: finalScore, ceiling: ceiling, billRows: rows,
      vpsOrg: vpsOrg, originFact: originFact, hasVPNOrProxy: hasVPN,
      hasAbuseOrVulns: hasAbuse, countryDisagreement: geoCountries.count >= 2)
  }

  static func buildBillRowsFromFacts(
    score: Int, ceiling: Int, facts: [NetworkDiagnosticReport.Fact], context: PresentationContext
  ) -> [PurityPassportModel.BillRow] {
    var rows: [PurityPassportModel.BillRow] = []
    var sumDelta = 0
    for f in facts where f.state == "hit" {
      let labelParts = f.label.split(separator: "|", maxSplits: 1)
      let title = labelParts.count == 2 ? String(labelParts[1]) : f.label
      let valParts = f.value.split(separator: "|")
      let deltaStr = valParts.first.map(String.init) ?? f.value
      let deltaInt = Int(deltaStr) ?? 0
      sumDelta += deltaInt
      let cap = valParts.dropFirst().first { $0.hasPrefix("cap=") }
        .flatMap { Int($0.dropFirst(4)) }
      rows.append(
        .init(
          title: title, source: f.source, deltaText: deltaStr,
          capBadge: cap.map { context.text("diagnostic.bill.cap_badge", ["cap": String($0)]) },
          tone: deltaInt <= -20 ? .failure : .difference, isStart: false, isTotal: false))
    }
    if rows.isEmpty {
      rows.append(
        .init(
          title: context.text("diagnostic.bill.no_deductions"),
          source: context.text("diagnostic.bill.start_source"),
          deltaText: "0", capBadge: nil, tone: .matching, isStart: true, isTotal: false))
    }
    let rawScore = max(0, 100 + sumDelta)
    if ceiling > 0 && ceiling < 100 && rawScore > ceiling {
      rows.append(
        .init(
          title: context.text("diagnostic.bill.capped_note", ["cap": String(ceiling)]),
          source: "", deltaText: "", capBadge: nil, tone: .difference,
          isStart: false, isTotal: true))
    }
    return rows
  }

  static func insufficientRow(sources: Int, context: PresentationContext)
    -> PurityPassportModel.BillRow
  {
    .init(
      title: context.text("diagnostic.bill.insufficient", ["count": String(sources)]),
      source: context.text("diagnostic.bill.insufficient_source"),
      deltaText: context.text("diagnostic.tier.insufficient"),
      capBadge: nil, tone: .pending, isStart: false, isTotal: false)
  }

  static func tierInfo(_ score: Int?, context: PresentationContext) -> (
    label: String, risk: String, tone: EnvironmentDiagnosticPresentation.Tone
  ) {
    guard let score else {
      return (
        context.text("diagnostic.tier.insufficient"),
        context.text("diagnostic.tier.insufficient_risk"), .pending)
    }
    switch score {
    case 90...100:
      return (context.text("diagnostic.tier.ultra"), context.text("diagnostic.risk_band.ultra"), .matching)
    case 80...89:
      return (context.text("diagnostic.tier.clean"), context.text("diagnostic.risk_band.clean"), .matching)
    case 65...79:
      return (context.text("diagnostic.tier.neutral"), context.text("diagnostic.risk_band.neutral"), .difference)
    case 50...64:
      return (context.text("diagnostic.tier.mixed"), context.text("diagnostic.risk_band.mixed"), .difference)
    case 30...49:
      return (context.text("diagnostic.tier.risky"), context.text("diagnostic.risk_band.risky"), .failure)
    default:
      return (context.text("diagnostic.tier.critical"), context.text("diagnostic.risk_band.critical"), .failure)
    }
  }

  static func normalizeASN(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard !s.isEmpty else { return "" }
    if let first = s.split(separator: " ").first { s = String(first) }
    if let first = s.split(separator: "/").first { s = String(first).trimmingCharacters(in: .whitespaces) }
    return s.hasPrefix("AS") ? s : "AS" + s
  }

  static func matchedVPS(_ sources: [NetworkDiagnosticReport.Source]) -> (String, String)? {
    for s in sources {
      let norm = normalizeASN(s.asn)
      if let org = publicVPSASNs[norm] { return (norm, org) }
    }
    return nil
  }

  static func hitSources(_ facts: [NetworkDiagnosticReport.Fact], labels: [String]) -> [String] {
    var seen = Set<String>()
    var out: [String] = []
    for f in facts where (f.group == "risk" || f.group == "source_risk") && f.state == "hit" {
      guard labels.contains(f.label) else { continue }
      let src = (f.providerID?.isEmpty == false ? f.providerID! : f.source).trimmingCharacters(in: .whitespaces)
      let key = src.isEmpty ? "direct" : src
      if seen.insert(key).inserted { out.append(key) }
    }
    return out.sorted()
  }

  static func independentSourceCount(_ report: NetworkDiagnosticReport?) -> Int {
    guard let report else { return 0 }
    var seen = Set<String>()
    for p in report.providers ?? [] where p.id != "internetdb" && p.id != "ripestat" && p.id != "ripestat-rir" {
      if p.state == "observed" || p.state == "partial" { seen.insert(p.id) }
    }
    if !seen.isEmpty { return seen.count }
    for s in report.sources where s.providerID != "ripestat" && s.providerID != "ripestat-rir" {
      let key = s.providerID?.isEmpty == false ? s.providerID! : s.name
      if !key.isEmpty { seen.insert(key) }
    }
    return seen.count
  }
}
