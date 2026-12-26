import Foundation
import PaxProto
import Testing

@testable import PaxClient
@testable import PaxCore

@Suite("IP 质检脱敏分享卡模型与脱敏红线") struct DiagnosticShareCardTests {
  private func englishContext() throws -> PresentationContext {
    let pack = try #require(LanguageCatalog.bundled().packs[.english])
    return PresentationContext(language: .english, messages: pack.messages)
  }
  private func sampleReport(score: Int32 = 92, ceiling: Int32 = 100, ipType: String = "isp")
    -> NetworkDiagnosticReport
  {
    let raw = Pax_V1_NetworkDiagnosticReport.with {
      $0.score = score
      $0.scoreModel = "pax.purity.v1"
      $0.scoreCeiling = ceiling
      $0.ipType = ipType
      $0.country = "JP"
      $0.targetRouteName = "SECRET-NODE-TOKYO-01"
      $0.providers = [
        .with {
          $0.id = "ipquery"
          $0.state = "observed"
        },
        .with {
          $0.id = "ipwho.is"
          $0.state = "observed"
        },
      ]
      $0.sources = [
        .with {
          $0.name = "ipquery"
          $0.country = "JP"
          $0.city = "Tokyo"
          $0.asn = "AS2516"
          $0.org = "KDDI Corporation"
          $0.providerID = "ipquery"
        },
        .with {
          $0.name = "ipwho.is"
          $0.country = "JP"
          $0.city = "Tokyo"
          $0.asn = "AS2516"
          $0.org = "KDDI Corporation"
          $0.providerID = "ipwho.is"
        },
      ]
      if score < 80 {
        $0.facts = [
          .with {
            $0.group = "score_bill"
            $0.label = "commercial_vpn_multi|商业代理或公开 VPN（多源命中）"
            $0.value = "-28|cap=45"
            $0.source = "ipquery"
            $0.state = "hit"
          },
          .with {
            $0.group = "score_bill"
            $0.label = "datacenter_range|数据中心机房 IP（非家宽）"
            $0.value = "-15"
            $0.source = "ipquery"
            $0.state = "hit"
          },
        ]
      }
    }
    return NetworkDiagnosticReport(raw)
  }

  private func sampleSplitVerdict(context: PresentationContext = .chinese)
    -> EnvironmentDiagnosticPresentation.SplitExitVerdict
  {
    .init(
      mode: "rule",
      modeLabel: context.text("diagnostic.split.mode.rule"),
      badge: context.text("diagnostic.split.verdict.rule_ok"),
      tone: .matching,
      notice: "",
      columns: [])
  }

  private func sampleAITabs(context: PresentationContext = .chinese) -> [AIEngineReadinessModel] {
    [
      .init(engine: .claude, label: "Claude", badge: "畅通", summary: "", tone: .matching, rows: []),
      .init(engine: .chatgpt, label: "ChatGPT", badge: "可用", summary: "", tone: .difference, rows: []),
      .init(engine: .gemini, label: "Gemini", badge: "畅通", summary: "", tone: .matching, rows: []),
    ]
  }

  @Test("IPv4 与 IPv6 三档脱敏规则准确且不暴露后段")
  func ipMaskingTiers() throws {
    let en = try englishContext()
    #expect(
      DiagnosticShareCardBuilder.shareMaskIP("104.28.192.42", level: .standard) == "104.28.*.*")
    #expect(
      DiagnosticShareCardBuilder.shareMaskIP("2606:4700:4700::1111", level: .standard)
        == "2606:4700:*:*")
    #expect(
      DiagnosticShareCardBuilder.shareMaskIP("104.28.192.42", level: .strict) == "出口 IP 已隐藏")
    #expect(
      DiagnosticShareCardBuilder.shareMaskIP("104.28.192.42", level: .fullIP) == "104.28.192.42")
    #expect(
      DiagnosticShareCardBuilder.shareMaskIP("", level: .standard, context: en) == "No Exit IP")
  }

  @Test("标准与极致隐身模式下绝不泄露完整 IP、节点名、物理 IP 或敏感环境字段")
  func zeroSensitiveLeakage() {
    let report = sampleReport(score: 92, ceiling: 100, ipType: "isp")
    let passport = NetworkDiagnosticPurityPresentation.model(
      ip: "104.28.192.42", report: report, hasIPv6: false,
      at: Date(timeIntervalSince1970: 1_766_620_800))
    let envRows: [EnvironmentDiagnosticPresentation.Row] = [
      .init(title: "公网 IP", symbol: "globe", value: "203.0.113.99", detail: "203.0.113.99", tone: .information),
      .init(title: "DNS", symbol: "server.rack", value: "正常", detail: "1.1.1.1", tone: .matching),
      .init(title: "WebRTC", symbol: "point.3.connected.trianglepath.dotted", value: "安全", detail: "", tone: .matching),
      .init(title: "IPv6", symbol: "globe", value: "未暴露", detail: "", tone: .matching),
      .init(title: "定位", symbol: "location", value: "35.6762, 139.6503", detail: "Tokyo Home", tone: .difference),
      .init(title: "时区", symbol: "clock", value: "Asia/Shanghai", detail: "Asia/Shanghai", tone: .difference),
    ]

    let standard = DiagnosticShareCardBuilder.build(
      passport: passport,
      splitVerdict: sampleSplitVerdict(),
      environmentRows: envRows,
      aiTabs: sampleAITabs(),
      at: Date(timeIntervalSince1970: 1_766_620_800),
      isStale: false,
      options: .init(redaction: .standard))

    #expect(standard.displayIP == "104.28.*.*")
    #expect(standard.billItems.isEmpty)
    #expect(standard.leakGuard.badge == "无泄露")
    #expect(standard.leakGuard.tone == .matching)
    #expect(standard.facts4.count == 4)

    let md = DiagnosticShareCardBuilder.markdown(standard)
    #expect(!md.contains("104.28.192.42"))
    #expect(!md.contains("203.0.113.99"))
    #expect(!md.contains("SECRET-NODE-TOKYO-01"))
    #expect(!md.contains("35.6762"))
    #expect(!md.contains("Asia/Shanghai"))
    #expect(md.contains("104.28.*.*"))
    #expect(md.contains("paxproxy.org"))

    let strict = DiagnosticShareCardBuilder.build(
      passport: passport,
      splitVerdict: sampleSplitVerdict(),
      environmentRows: envRows,
      aiTabs: sampleAITabs(),
      at: Date(timeIntervalSince1970: 1_766_620_800),
      isStale: false,
      options: .init(redaction: .strict))
    #expect(strict.displayIP == "出口 IP 已隐藏")
    #expect(!strict.locationASN.contains("AS2516"))
    #expect(!strict.locationASN.contains("KDDI"))
    #expect(!strict.locationASN.contains("Tokyo"))
  }

  @Test("低分自动附带扣分依据，泄露项精准标出，过期态诚实标注历史采样")
  func lowScoreBillAndLeakAndStale() throws {
    let en = try englishContext()
    let report = sampleReport(score: 45, ceiling: 45, ipType: "hosting")
    let passport = NetworkDiagnosticPurityPresentation.model(
      ip: "45.78.102.16", report: report, hasIPv6: false,
      at: Date(timeIntervalSince1970: 1_766_620_800))
    let envRows: [EnvironmentDiagnosticPresentation.Row] = [
      .init(title: "DNS", symbol: "server.rack", value: "正常", detail: "", tone: .matching),
      .init(title: "WebRTC", symbol: "point.3.connected.trianglepath.dotted", value: "公网暴露", detail: "", tone: .failure),
      .init(title: "IPv6", symbol: "globe", value: "未暴露", detail: "", tone: .matching),
    ]

    let snap = DiagnosticShareCardBuilder.build(
      passport: passport,
      splitVerdict: sampleSplitVerdict(context: en),
      environmentRows: envRows,
      aiTabs: sampleAITabs(context: en),
      at: Date(timeIntervalSince1970: 1_766_620_800),
      isStale: true,
      options: .init(redaction: .standard),
      context: en)

    #expect(snap.score == 45)
    #expect(snap.billItems.count == 2)
    #expect(snap.leakGuard.tone == .failure)
    #expect(snap.leakGuard.detail.contains("WebRTC"))
    #expect(snap.timestampText.hasPrefix("Previous · "))

    let md = DiagnosticShareCardBuilder.markdown(snap, context: en)
    #expect(md.contains("45/100"))
    #expect(md.contains("Key Deductions"))
    #expect(md.contains("brew install --cask moore-developers/tap/pax-connect"))
  }

  @Test("一次性 Star 轻提示偏好仅展示一次且可永久关闭")
  func oneTimeStarHintPreference() {
    let suiteName = "pax.test.starhint.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let prefs = ShareStarHintPreferences(defaults: defaults, key: "test.star.key")
    #expect(prefs.shouldShowHint == true)
    prefs.markDismissed()
    #expect(prefs.shouldShowHint == false)
  }

  @Test("WebRTC 已防护计入无泄露，待确认与未检测语义区分")
  func leakGuardProtectedAndUnconfirmedDistinction() throws {
    let en = try englishContext()
    let report = sampleReport(score: 100, ceiling: 100, ipType: "isp")
    let passport = NetworkDiagnosticPurityPresentation.model(
      ip: "12.12.118.57", report: report, hasIPv6: false,
      at: Date(timeIntervalSince1970: 1_766_620_800))
    let cleanRows: [EnvironmentDiagnosticPresentation.Row] = [
      .init(title: "DNS", symbol: "server.rack", value: "本次 DNS 请求已确认经代理 · Mac 与浏览器均经代理", detail: "", tone: .matching),
      .init(title: "WebRTC", symbol: "point.3.connected.trianglepath.dotted", value: "已防护 · 无公网暴露（节点未转发 UDP）", detail: "", tone: .matching),
      .init(title: "IPv6", symbol: "network", value: "已由 Pax TUN 接管", detail: "", tone: .matching),
    ]
    let clean = DiagnosticShareCardBuilder.build(
      passport: passport,
      splitVerdict: sampleSplitVerdict(),
      environmentRows: cleanRows,
      aiTabs: sampleAITabs(),
      at: Date(timeIntervalSince1970: 1_766_620_800),
      isStale: false)
    #expect(clean.leakGuard.badge == "无泄露")
    #expect(clean.leakGuard.tone == .matching)
    #expect(clean.leakGuard.rows.map(\.status) == ["正常", "已防护", "正常"])

    let partialRows: [EnvironmentDiagnosticPresentation.Row] = [
      .init(title: "DNS", symbol: "server.rack", value: "请求路径未确认 · 尚无完整的本轮 DNS 传输证据", detail: "", tone: .pending),
      .init(title: "WebRTC", symbol: "point.3.connected.trianglepath.dotted", value: "尚未检测", detail: "", tone: .pending),
      .init(title: "IPv6", symbol: "network", value: "已由 Pax TUN 接管", detail: "", tone: .matching),
    ]
    let partial = DiagnosticShareCardBuilder.build(
      passport: passport,
      splitVerdict: sampleSplitVerdict(),
      environmentRows: partialRows,
      aiTabs: sampleAITabs(),
      at: Date(timeIntervalSince1970: 1_766_620_800),
      isStale: false)
    #expect(partial.leakGuard.badge == "部分未确认")
    #expect(partial.leakGuard.rows.map(\.status) == ["无法确认", "待检测", "正常"])

    let cleanENRows: [EnvironmentDiagnosticPresentation.Row] = [
      .init(title: "DNS", symbol: "server.rack", value: en.text("environment_evidence.1493c24466"), detail: "", tone: .matching, context: en),
      .init(title: "WebRTC", symbol: "point.3.connected.trianglepath.dotted", value: en.text("environment.webrtc.guarded_no_udp"), detail: "", tone: .matching, context: en),
      .init(title: "IPv6", symbol: "network", value: en.text("environment_evidence.pax_ipv6_protected"), detail: "", tone: .matching, context: en),
    ]
    let cleanEN = DiagnosticShareCardBuilder.build(
      passport: passport,
      splitVerdict: sampleSplitVerdict(context: en),
      environmentRows: cleanENRows,
      aiTabs: sampleAITabs(context: en),
      at: Date(timeIntervalSince1970: 1_766_620_800),
      isStale: false,
      context: en)
    #expect(cleanEN.leakGuard.badge == "Protected")
    #expect(cleanEN.leakGuard.rows.map(\.status) == ["Normal", "Protected", "Normal"])
  }

  @Test("AI 场景化短标清晰区分畅通、机房出口、部分受限、地区受限与 Gemini Mac 兜底")
  @MainActor func aiScenarioBadgesAndMacGeminiFallback() throws {
    let en = try englishContext()
    let mac = EnvironmentDiagnosticReport.Sample(
      .with {
        $0.complete = true
        $0.intelligence = .with { $0.ipType = "hosting" }
        $0.checks = [
          .with {
            $0.kind = "gemini_web"
            $0.target = "gemini.google.com"
            $0.state = "observed"
            $0.httpStatus = 200
            $0.durationMs = 180
          },
          .with {
            $0.kind = "gemini_api"
            $0.target = "generativelanguage.googleapis.com"
            $0.state = "observed"
            $0.httpStatus = 403
            $0.errorCode = "target_api_auth_required"
            $0.durationMs = 210
          },
        ]
      })
    let tabs = EnvironmentAIReadinessPresentation.tabs(
      sample: nil, macSample: mac, keychain: nil, checkingKeychain: false,
      routeReport: nil, waiting: false)
    let gemini = try #require(tabs.first { $0.engine == .gemini })
    #expect(gemini.statusKind == .readyDatacenter)
    #expect(gemini.tone == .difference)

    let passport = NetworkDiagnosticPurityPresentation.model(
      ip: "204.152.192.235", report: sampleReport(score: 77, ceiling: 100, ipType: "hosting"),
      hasIPv6: false, at: Date(timeIntervalSince1970: 1_766_620_800))
    let scenarioTabs: [AIEngineReadinessModel] = [
      .init(engine: .claude, label: "Claude", badge: "", summary: "", tone: .matching, statusKind: .ready, rows: []),
      .init(engine: .chatgpt, label: "ChatGPT", badge: "", summary: "", tone: .difference, statusKind: .readyDatacenter, rows: []),
      .init(engine: .gemini, label: "Gemini", badge: "", summary: "", tone: .failure, statusKind: .regionBlocked, rows: []),
    ]
    let zhSnap = DiagnosticShareCardBuilder.build(
      passport: passport, splitVerdict: sampleSplitVerdict(), environmentRows: [],
      aiTabs: scenarioTabs, at: Date(timeIntervalSince1970: 1_766_620_800), isStale: false)
    #expect(zhSnap.aiStatuses.map(\.badge) == ["畅通可用", "可用 · 机房IP", "地区受限"])

    let enSnap = DiagnosticShareCardBuilder.build(
      passport: passport, splitVerdict: sampleSplitVerdict(context: en), environmentRows: [],
      aiTabs: scenarioTabs, at: Date(timeIntervalSince1970: 1_766_620_800), isStale: false,
      context: en)
    #expect(enSnap.aiStatuses.map(\.badge) == ["Ready", "OK · DC IP", "Region Blocked"])
  }
}
