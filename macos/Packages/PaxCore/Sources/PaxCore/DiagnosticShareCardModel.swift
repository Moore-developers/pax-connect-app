import Foundation

/// Privacy redaction tier for externally shared diagnostic inspection cards.
/// Decoupled from the in-app `store.maskIP` toggle; `.fullIP` is never persisted across sessions.
public enum DiagnosticShareRedactionLevel: String, CaseIterable, Sendable, Equatable {
  /// Mask IPv4 last two octets (`a.b.*.*`) and IPv6 trailing groups; keep country/city & ASN.
  case standard
  /// Hide IP, city, and ASN completely; keep only country, IP type, score, and verdicts.
  case strict
  /// Show full exit IP for private vendor troubleshooting (never default, never persisted).
  case fullIP
}

/// User-adjustable rendering options for the diagnostic share card.
public struct DiagnosticShareCardOptions: Sendable, Equatable {
  public var redaction: DiagnosticShareRedactionLevel
  /// `nil` means automatic: include deduction summary only when `score == nil || score < 80`.
  public var includeBill: Bool?

  public init(
    redaction: DiagnosticShareRedactionLevel = .standard,
    includeBill: Bool? = nil
  ) {
    self.redaction = redaction
    self.includeBill = includeBill
  }
}

/// Immutable, privacy-redacted value snapshot ready for offscreen AppKit rendering or Markdown export.
public struct DiagnosticShareCardSnapshot: Sendable, Equatable {
  public struct StatusRow: Sendable, Equatable {
    public let name: String
    public let status: String
    public let tone: EnvironmentDiagnosticPresentation.Tone
  }

  public struct TripletCell: Sendable, Equatable {
    public let title: String
    public let badge: String
    public let detail: String
    public let rows: [StatusRow]
    public let tone: EnvironmentDiagnosticPresentation.Tone
  }

  public struct AIStatusCell: Sendable, Equatable {
    public let name: String
    public let badge: String
    public let tone: EnvironmentDiagnosticPresentation.Tone
  }

  public struct BillSummaryItem: Sendable, Equatable {
    public let title: String
    public let deltaText: String
    public let capBadge: String?
    public let tone: EnvironmentDiagnosticPresentation.Tone
  }

  public let score: Int?
  public let ceiling: Int
  public let tierLabel: String
  public let riskLabel: String
  public let tone: EnvironmentDiagnosticPresentation.Tone
  public let displayIP: String
  public let locationASN: String
  public let verdictLine: String
  public let sourceCount: Int
  public let timestampText: String
  public let isStale: Bool
  public let redaction: DiagnosticShareRedactionLevel
  public let facts4: [PurityPassportModel.FactCell]
  public let splitExit: TripletCell
  public let leakGuard: TripletCell
  public let aiStatuses: [AIStatusCell]
  public let billItems: [BillSummaryItem]
  public let footerBrand: String
  public let footerCommand: String
  public let footerURL: String

  public var suggestedFilename: String {
    let scorePart = score.map(String.init) ?? "unscored"
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd"
    return "pax-ip-check-\(scorePart)-\(formatter.string(from: Date())).png"
  }
}

/// Builds redacted share snapshots and structured Markdown strictly from verified local evidence.
/// Never includes route names, node hostnames/credentials, physical egress IPs, language, timezone,
/// exact geolocation, or Claude Keychain probe entries.
public enum DiagnosticShareCardBuilder {
  public static let footerCommand = "brew install --cask moore-developers/tap/pax-connect"
  public static let footerURL = "paxproxy.org"
  public static let githubRepoURL = URL(string: "https://github.com/Moore-developers/pax-connect-app")!

  public static func shareMaskIP(
    _ ip: String,
    level: DiagnosticShareRedactionLevel,
    context: PresentationContext = .chinese
  ) -> String {
    let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return context.text("diagnostic.share.ip_unavailable") }
    switch level {
    case .strict:
      return context.text("diagnostic.share.ip_hidden")
    case .fullIP:
      return trimmed
    case .standard:
      let v4 = trimmed.split(separator: ".", omittingEmptySubsequences: false)
      if v4.count == 4 {
        return "\(v4[0]).\(v4[1]).*.*"
      }
      if trimmed.contains(":") {
        let groups = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        let prefix = groups.prefix(2).filter { !$0.isEmpty }
        if prefix.count >= 2 {
          return "\(prefix[0]):\(prefix[1]):*:*"
        }
        if let first = prefix.first {
          return "\(first):*:*"
        }
      }
      return context.text("diagnostic.share.ip_hidden")
    }
  }

  public static func build(
    passport: PurityPassportModel,
    splitVerdict: EnvironmentDiagnosticPresentation.SplitExitVerdict,
    environmentRows: [EnvironmentDiagnosticPresentation.Row],
    aiTabs: [AIEngineReadinessModel],
    at: Date?,
    isStale: Bool,
    options: DiagnosticShareCardOptions = .init(),
    context: PresentationContext = .chinese
  ) -> DiagnosticShareCardSnapshot {
    let displayIP = shareMaskIP(passport.ip, level: options.redaction, context: context)
    let locationASN = redactedLocationASN(passport: passport, level: options.redaction, context: context)

    // Pick the 4 highest-signal facts: IP type, native/broadcast, abuse/vulns, proxy/VPN.
    let facts4: [PurityPassportModel.FactCell]
    if passport.facts6.count >= 5 {
      facts4 = [passport.facts6[0], passport.facts6[1], passport.facts6[2], passport.facts6[4]]
    } else {
      facts4 = Array(passport.facts6.prefix(4))
    }

    let splitRows: [DiagnosticShareCardSnapshot.StatusRow] = splitVerdict.columns.prefix(3).map { col in
      let shortName: String =
        switch col.kind {
        case "overseas": context.text("diagnostic.share.split_overseas")
        case "domestic": context.text("diagnostic.share.split_domestic")
        case "terminal": context.text("diagnostic.share.split_terminal")
        default: col.title
        }
      return .init(name: shortName, status: col.note, tone: col.tone)
    }
    let splitExit = DiagnosticShareCardSnapshot.TripletCell(
      title: context.text("diagnostic.share.triplet.split"),
      badge: splitVerdict.badge,
      detail: splitVerdict.modeLabel,
      rows: splitRows,
      tone: splitVerdict.tone)

    let leakGuard = buildLeakGuard(rows: environmentRows, context: context)

    let aiStatuses = aiTabs.map { tab in
      DiagnosticShareCardSnapshot.AIStatusCell(
        name: tab.label,
        badge: compactAIBadge(tab, context: context),
        tone: tab.tone)
    }

    let showBill = options.includeBill ?? (passport.score == nil || (passport.score ?? 100) < 80)
    let billItems: [DiagnosticShareCardSnapshot.BillSummaryItem]
    if showBill {
      billItems = passport.billRows
        .filter { !$0.isStart && !$0.isTotal }
        .prefix(3)
        .map {
          .init(
            title: $0.title,
            deltaText: $0.deltaText,
            capBadge: $0.capBadge,
            tone: $0.tone)
        }
    } else {
      billItems = []
    }

    let stamp = formattedTimestamp(at: at, isStale: isStale, context: context)

    return DiagnosticShareCardSnapshot(
      score: passport.score,
      ceiling: passport.ceiling,
      tierLabel: passport.tierLabel,
      riskLabel: passport.riskLabel,
      tone: passport.tone,
      displayIP: displayIP,
      locationASN: locationASN,
      verdictLine: redactedVerdict(passport: passport, level: options.redaction, context: context),
      sourceCount: passport.sourceCount,
      timestampText: stamp,
      isStale: isStale,
      redaction: options.redaction,
      facts4: facts4,
      splitExit: splitExit,
      leakGuard: leakGuard,
      aiStatuses: aiStatuses,
      billItems: billItems,
      footerBrand: context.text("diagnostic.share.footer_brand"),
      footerCommand: footerCommand,
      footerURL: footerURL)
  }

  public static func markdown(
    _ snapshot: DiagnosticShareCardSnapshot,
    context: PresentationContext = .chinese
  ) -> String {
    let scoreHeadline: String =
      if let score = snapshot.score {
        "\(score)/100（\(snapshot.tierLabel)）"
      } else {
        snapshot.tierLabel
      }
    let enHeadline: String =
      if let score = snapshot.score {
        "\(score)/100 (\(snapshot.tierLabel))"
      } else {
        snapshot.tierLabel
      }
    let headerScore = context.language == .chinese ? scoreHeadline : enHeadline
    var lines: [String] = []
    lines.append("### \(context.text("diagnostic.share.card_title")) · \(headerScore)")

    var exitParts = [snapshot.displayIP, snapshot.locationASN].filter { !$0.isEmpty }
    if snapshot.sourceCount > 0 {
      exitParts.append(
        context.text("diagnostic.passport.verified_sources", ["count": String(snapshot.sourceCount)]))
    }
    if !snapshot.timestampText.isEmpty {
      exitParts.append(snapshot.timestampText)
    }
    lines.append("- \(context.text("diagnostic.share.md_exit")): \(exitParts.joined(separator: " · "))")
    if !snapshot.verdictLine.isEmpty {
      lines.append("- \(context.text("diagnostic.share.md_verdict")): \(snapshot.verdictLine)")
    }
    lines.append(
      "- \(snapshot.splitExit.title): \(snapshot.splitExit.badge) · \(snapshot.splitExit.detail)")
    lines.append(
      "- \(snapshot.leakGuard.title): \(snapshot.leakGuard.badge) · \(snapshot.leakGuard.detail)")

    if !snapshot.aiStatuses.isEmpty {
      let aiText = snapshot.aiStatuses.map { "\($0.name) \($0.badge)" }.joined(separator: " · ")
      lines.append("- \(context.text("diagnostic.share.triplet.ai")): \(aiText)")
    }
    if !snapshot.billItems.isEmpty {
      let billText = snapshot.billItems.map { item in
        if let cap = item.capBadge, !cap.isEmpty {
          return "\(item.title) \(item.deltaText) (\(cap))"
        }
        return "\(item.title) \(item.deltaText)"
      }.joined(separator: " / ")
      lines.append("- \(context.text("diagnostic.share.md_deductions")): \(billText)")
    }
    lines.append("")
    lines.append(
      "> \(context.text("diagnostic.share.md_footer", ["url": "https://\(snapshot.footerURL)", "cmd": snapshot.footerCommand]))")
    return lines.joined(separator: "\n")
  }

  private static func redactedLocationASN(
    passport: PurityPassportModel,
    level: DiagnosticShareRedactionLevel,
    context: PresentationContext
  ) -> String {
    switch level {
    case .standard, .fullIP:
      return [passport.location, passport.asnOrg].filter { !$0.isEmpty }.joined(separator: " · ")
    case .strict:
      let countryOnly = passport.location.components(separatedBy: " · ").first ?? ""
      let ipType = passport.facts6.first?.value ?? ""
      let parts = [countryOnly, ipType].filter {
        !$0.isEmpty && $0 != context.text("diagnostic.fact6.unknown")
      }
      return parts.isEmpty ? context.text("diagnostic.share.strict_meta") : parts.joined(separator: " · ")
    }
  }

  private static func redactedVerdict(
    passport: PurityPassportModel,
    level: DiagnosticShareRedactionLevel,
    context: PresentationContext
  ) -> String {
    guard level == .strict, !passport.asnOrg.isEmpty else { return passport.verdictLine }
    // Ensure strict mode does not leak the ASN / VPS org string embedded in neutral verdicts.
    let asnToken = passport.asnOrg.split(separator: " ").first.map(String.init) ?? ""
    var text = passport.verdictLine
    if !asnToken.isEmpty {
      text = text.replacingOccurrences(of: asnToken, with: context.text("diagnostic.fact6.type_dc"))
    }
    return text
  }

  private static func buildLeakGuard(
    rows: [EnvironmentDiagnosticPresentation.Row],
    context: PresentationContext
  ) -> DiagnosticShareCardSnapshot.TripletCell {
    let targetKinds: [(kind: String, label: String)] = [
      ("dns", "DNS"),
      ("webrtc", "WebRTC"),
      ("ipv6", "IPv6"),
    ]
    var issueLabels: [String] = []
    var pendingCount = 0
    var observedCount = 0
    var worstTone: EnvironmentDiagnosticPresentation.Tone = .matching
    var statusRows: [DiagnosticShareCardSnapshot.StatusRow] = []

    for entry in targetKinds {
      guard let row = rows.first(where: { $0.kind == entry.kind }) else {
        pendingCount += 1
        statusRows.append(
          .init(
            name: entry.label,
            status: context.text("diagnostic.share.leak_item_pending"),
            tone: .pending))
        continue
      }
      switch row.tone {
      case .failure:
        observedCount += 1
        issueLabels.append(entry.label)
        worstTone = .failure
        statusRows.append(
          .init(
            name: entry.label,
            status: context.text("diagnostic.share.leak_item_risk"),
            tone: .failure))
      case .difference:
        observedCount += 1
        issueLabels.append(entry.label)
        if worstTone != .failure { worstTone = .difference }
        statusRows.append(
          .init(
            name: entry.label,
            status: context.text("diagnostic.share.leak_item_notice"),
            tone: .difference))
      case .pending:
        pendingCount += 1
        let isUnchecked =
          row.value == context.text("environment_evidence.4d2966c438")
          || row.value == context.text("environment_evidence.e8b970bc3e")
        statusRows.append(
          .init(
            name: entry.label,
            status: context.text(
              isUnchecked
                ? "diagnostic.share.leak_item_pending"
                : "diagnostic.share.leak_item_unconfirmed"),
            tone: .pending))
      case .matching, .information:
        observedCount += 1
        let isGuarded =
          entry.kind == "webrtc"
          && [
            context.text("environment.webrtc.blocked"),
            context.text("environment.webrtc.guarded"),
            context.text("environment.webrtc.guarded_no_udp"),
          ].contains(row.value)
        statusRows.append(
          .init(
            name: entry.label,
            status: context.text(
              isGuarded
                ? "diagnostic.share.leak_item_guarded"
                : "diagnostic.share.leak_item_ok"),
            tone: .matching))
      }
    }

    let title = context.text("diagnostic.share.triplet.leak")
    if !issueLabels.isEmpty {
      let badge = context.text(
        worstTone == .failure ? "diagnostic.share.leak_risk" : "diagnostic.share.leak_notice")
      let detail = context.text(
        "diagnostic.share.leak_flagged", ["items": issueLabels.joined(separator: " · ")])
      return .init(title: title, badge: badge, detail: detail, rows: statusRows, tone: worstTone)
    }
    if observedCount == 0 {
      return .init(
        title: title,
        badge: context.text("diagnostic.share.leak_pending"),
        detail: "DNS · WebRTC · IPv6",
        rows: statusRows,
        tone: .pending)
    }
    if pendingCount > 0 {
      return .init(
        title: title,
        badge: context.text("diagnostic.share.leak_partial"),
        detail: "DNS · WebRTC · IPv6",
        rows: statusRows,
        tone: .information)
    }
    return .init(
      title: title,
      badge: context.text("diagnostic.share.leak_clean"),
      detail: "DNS · WebRTC · IPv6",
      rows: statusRows,
      tone: .matching)
  }

  private static func compactAIBadge(
    _ tab: AIEngineReadinessModel,
    context: PresentationContext
  ) -> String {
    switch tab.statusKind {
    case .ready:
      return context.text("diagnostic.share.ai_ok")
    case .readyDatacenter:
      return context.text("diagnostic.share.ai_dc")
    case .partial:
      return context.text("diagnostic.share.ai_partial")
    case .regionBlocked:
      return context.text("diagnostic.share.ai_region_blocked")
    case .blocked:
      return context.text("diagnostic.share.ai_blocked")
    case .checking:
      return context.text("diagnostic.share.ai_checking")
    case .notRun:
      return context.text("diagnostic.share.ai_pending")
    }
  }

  private static func formattedTimestamp(
    at: Date?,
    isStale: Bool,
    context: PresentationContext
  ) -> String {
    guard let at else { return "" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    let base = formatter.string(from: at)
    if isStale {
      return context.text("diagnostic.share.timestamp_stale", ["time": base])
    }
    return base
  }
}

/// One-time non-intrusive GitHub Star hint preference (local UserDefaults only, zero network).
public final class ShareStarHintPreferences: @unchecked Sendable {
  public static let shared = ShareStarHintPreferences()
  private let defaults: UserDefaults
  private let key: String

  public init(
    defaults: UserDefaults = .standard,
    key: String = "pax.share.star-hint-dismissed.v1"
  ) {
    self.defaults = defaults
    self.key = key
  }

  public var shouldShowHint: Bool {
    !defaults.bool(forKey: key)
  }

  public func markDismissed() {
    defaults.set(true, forKey: key)
  }
}
