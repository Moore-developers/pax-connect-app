import Foundation
import PaxClient

public struct ConnectivityCardItem: Sendable, Equatable {
  public let id: String
  public let name: String
  public let edgeCode: String
  public let reachable: Bool
  public let firstMS: Int
  public let medianMS: Int
  public let jitterMS: Int
  public let samples: [Int]
  public let errorText: String
}

public struct ConnectivityGridModel: Sendable, Equatable {
  public let reachableCount: Int
  public let totalCount: Int
  public let overallMedianMS: Int?
  public let items: [ConnectivityCardItem]
}

public enum NetworkDiagnosticConnectivityPresentation {
  private struct TargetSpec {
    let id: String
    let host: String
    let label: String
    let defaultEdge: String
  }

  private static let routeSpecs: [TargetSpec] = [
    .init(id: "google", host: "www.google.com", label: "Google", defaultEdge: ""),
    .init(id: "github", host: "github.com", label: "GitHub", defaultEdge: ""),
    .init(id: "cloudflare", host: "www.cloudflare.com", label: "Cloudflare", defaultEdge: ""),
    .init(id: "claude", host: "claude.ai", label: "Claude", defaultEdge: ""),
    .init(id: "chatgpt", host: "chatgpt.com", label: "ChatGPT", defaultEdge: ""),
    .init(id: "gemini", host: "gemini.google.com", label: "Gemini", defaultEdge: ""),
  ]

  public static func model(
    routeReport: NetworkDiagnosticReport?,
    environmentReport: EnvironmentDiagnosticReport?,
    includeDomesticReference: Bool,
    routeReportStale: Bool = false,
    context: PresentationContext = .chinese
  ) -> ConnectivityGridModel {
    // Never stitch stale route probes from a previous route onto a fresh environment check.
    let useRouteProbes = !(routeReportStale && environmentReport != nil)
    let probes = useRouteProbes ? (routeReport?.probes ?? []) : []
    var items: [ConnectivityCardItem] = []
    var seenIDs = Set<String>()

    for spec in routeSpecs {
      let matching = probes.filter { probeHost($0.target) == spec.host }
        .sorted { $0.attempt < $1.attempt }
      guard !matching.isEmpty else { continue }
      seenIDs.insert(spec.id)
      items.append(buildFromProbes(spec: spec, probes: matching, context: context))
    }

    // Supplement from browser checks in current-network scope when route probes haven't covered them.
    if let checks = environmentReport?.browser.checks, includeDomesticReference {
      let cfEdge =
        checks.first { $0.kind == "echo_cf" && $0.state == "observed" }
        .flatMap { $0.value.components(separatedBy: " · ").dropFirst().first } ?? ""
      let claudeEdge =
        checks.first { $0.kind == "claude_edge" && $0.state == "observed" }?.value ?? ""
      let chatgptEdge =
        checks.first { $0.kind == "chatgpt_edge" && $0.state == "observed" }?.value ?? ""

      let browserFallbacks: [(String, String, String, String)] = [
        ("cloudflare", "Cloudflare", "echo_cf", cfEdge),
        ("claude", "Claude", "echo_claude", claudeEdge),
        ("chatgpt", "ChatGPT", "echo_chatgpt", chatgptEdge),
        ("domestic", context.text("diagnostic.conn.domestic_ref"), "echo_ipip", "CN"),
      ]
      for (id, label, kind, edge) in browserFallbacks where !seenIDs.contains(id) {
        guard let check = checks.first(where: { $0.kind == kind }) else { continue }
        seenIDs.insert(id)
        let ok = check.state == "observed" && check.durationMS > 0
        let ms = Int(check.durationMS)
        items.append(
          ConnectivityCardItem(
            id: id, name: label, edgeCode: edge, reachable: ok,
            firstMS: ok ? ms : 0, medianMS: ok ? ms : 0, jitterMS: 0,
            samples: ok ? [ms] : [0],
            errorText: ok ? "" : EnvironmentDiagnosticPresentation.checkProblem(check.errorCode, context: context)))
      }
    }

    let okItems = items.filter(\.reachable)
    let medians = okItems.map(\.medianMS).filter { $0 > 0 }.sorted()
    let overallMedian = medians.isEmpty ? nil : medians[medians.count / 2]
    return ConnectivityGridModel(
      reachableCount: okItems.count, totalCount: items.count,
      overallMedianMS: overallMedian, items: Array(items.prefix(6)))
  }

  private static func buildFromProbes(
    spec: TargetSpec, probes: [NetworkDiagnosticReport.Probe], context: PresentationContext
  ) -> ConnectivityCardItem {
    let samples = probes.map { p -> Int in
      let blocked = p.httpStatus == 403 || p.errorCode == "target_region_blocked"
      let ok = (p.state == "responded" || (p.httpStatus >= 200 && p.httpStatus < 500)) && !blocked
      return ok && p.durationMS > 0 ? Int(p.durationMS) : 0
    }
    let valid = samples.filter { $0 > 0 }
    let edge = probes.compactMap(\.edgeCode).first { !$0.isEmpty } ?? spec.defaultEdge
    guard !valid.isEmpty else {
      let err = probes.first { !$0.errorCode.isEmpty }?.errorCode ?? ""
      let errText: String
      if err == "target_http_403" {
        errText = context.text("diagnostic.conn.blocked_403")
      } else if err == "target_region_blocked" {
        errText = context.text("diagnostic.ai.blocked")
      } else {
        errText = context.text("diagnostic.conn.unreachable")
      }
      return ConnectivityCardItem(
        id: spec.id, name: spec.label, edgeCode: edge, reachable: false,
        firstMS: 0, medianMS: 0, jitterMS: 0, samples: samples, errorText: errText)
    }
    let firstMS = samples.first.flatMap { $0 > 0 ? $0 : nil } ?? valid[0]
    let reuse = samples.dropFirst().filter { $0 > 0 }
    let steadyPool = reuse.isEmpty ? valid : reuse
    let sortedSteady = steadyPool.sorted()
    let median = sortedSteady[sortedSteady.count / 2]
    let deviations = sortedSteady.map { abs($0 - median) }.sorted()
    let jitter = deviations.isEmpty ? 0 : deviations[deviations.count / 2]
    return ConnectivityCardItem(
      id: spec.id, name: spec.label, edgeCode: edge, reachable: true,
      firstMS: firstMS, medianMS: median, jitterMS: jitter,
      samples: samples, errorText: "")
  }

  private static func probeHost(_ rawURL: String) -> String {
    URL(string: rawURL)?.host?.lowercased() ?? ""
  }
}
