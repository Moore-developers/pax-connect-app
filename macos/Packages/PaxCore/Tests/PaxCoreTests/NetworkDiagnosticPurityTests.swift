import Foundation
import PaxProto
import Testing

@testable import PaxClient
@testable import PaxCore

@Suite("质检主单白盒评分与基线对比") struct NetworkDiagnosticPurityTests {
  @Test("服务端 pax.purity.v1 账单与 MRZ 正确呈现，低于 80 自动展开账单")
  func serverBillAndMRZ() {
    let raw = Pax_V1_NetworkDiagnosticReport.with {
      $0.score = 72
      $0.scoreModel = "pax.purity.v1"
      $0.scoreCeiling = 78
      $0.ipType = "hosting"
      $0.country = "US"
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
          $0.country = "US"
          $0.city = "Los Angeles"
          $0.asn = "AS25820"
          $0.org = "IT7 Networks"
          $0.providerID = "ipquery"
        },
        .with {
          $0.name = "ipwho.is"
          $0.country = "US"
          $0.city = "Los Angeles"
          $0.asn = "AS25820"
          $0.org = "IT7 Networks"
          $0.providerID = "ipwho.is"
        },
      ]
      $0.facts = [
        .with {
          $0.group = "registration"
          $0.label = "原生/广播"
          $0.value = "broadcast|CA>US"
          $0.state = "hit"
        },
        .with {
          $0.group = "score_bill"
          $0.label = "datacenter_range|数据中心机房 IP（非家宽）"
          $0.value = "-15"
          $0.source = "ipquery"
          $0.state = "hit"
        },
        .with {
          $0.group = "score_bill"
          $0.label = "public_vps_asn|高频公共 VPS 网段（IT7 Networks）"
          $0.value = "-8|cap=78"
          $0.source = "AS25820"
          $0.state = "hit"
        },
        .with {
          $0.group = "score_bill"
          $0.label = "broadcast_ip|IP 登记地与实际位置跨区（CA → US）"
          $0.value = "-5"
          $0.source = "RIPEstat"
          $0.state = "hit"
        },
      ]
    }
    let model = NetworkDiagnosticPurityPresentation.model(
      ip: "45.78.102.16", report: NetworkDiagnosticReport(raw), hasIPv6: false,
      at: Date(timeIntervalSince1970: 1_766_620_800))
    #expect(model.score == 72)
    #expect(model.ceiling == 78)
    #expect(model.tierLabel == "中性")
    #expect(model.autoExpandBill)
    #expect(model.maskedIP == "45.78.***.16")
    #expect(model.mrzCode.contains("PAX<<45.78.***.16<<US<<AS25820<<VPS<<BCAST:CA>US<<SCORE:72/78"))
    #expect(model.facts6.count == 6)
    #expect(model.billRows.count == 3)  // 3 deduction rows (no redundant start/total rows)
  }

  @Test("旧记录缺少 score_model 时可按同一白盒规则本地兜底，来源不足不出分")
  func legacyFallbackAndInsufficientSources() {
    let insufficient = NetworkDiagnosticReport(
      .with {
        $0.country = "US"
        $0.providers = [.with {
          $0.id = "ipquery"
          $0.state = "observed"
        }]
      })
    let m1 = NetworkDiagnosticPurityPresentation.model(
      ip: "203.0.113.42", report: insufficient, hasIPv6: false, at: nil)
    #expect(m1.score == nil)
    #expect(m1.tierLabel == "资料不足")
    #expect(m1.autoExpandBill)

    let legacyVPS = NetworkDiagnosticReport(
      .with {
        $0.ipType = "hosting"
        $0.country = "US"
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
            $0.country = "US"
            $0.asn = "AS36352"
            $0.org = "HostPapa"
            $0.providerID = "ipquery"
          },
          .with {
            $0.name = "ipwho.is"
            $0.country = "US"
            $0.asn = "AS36352"
            $0.org = "HostPapa"
            $0.providerID = "ipwho.is"
          },
        ]
      })
    let m2 = NetworkDiagnosticPurityPresentation.model(
      ip: "204.152.192.235", report: legacyVPS, hasIPv6: false, at: nil)
    // 100 - 15 (dc) - 8 (AS36352 ColoCrossing, cap 78) = 77
    #expect(m2.score == 77)
    #expect(m2.ceiling == 78)
    #expect(m2.tierLabel == "中性")
  }

  @Test("固定正常基线对比准确标出 IP 与评分变化")
  func pinnedBaselineDiff() {
    let baseline = DiagnosticBaseline(
      ip: "126.82.194.21", score: 94, country: "JP", claudeEdge: "NRT", at: Date())
    let diff = NetworkDiagnosticPurityPresentation.diff(
      currentIP: "45.78.102.16", currentScore: 72, currentCountry: "US", currentEdge: "LAX",
      pinned: baseline, previousIP: nil, previousScore: nil, previousCountry: nil,
      previousEdge: nil, previousAt: nil)
    #expect(diff?.isPinned == true)
    #expect(diff?.tone == .failure)
    #expect(diff?.summary.contains("出口 IP 变更") == true)
    #expect(diff?.summary.contains("评分下降 22 分") == true)
    #expect(diff?.summary.contains("NRT → LAX") == true)
  }

  @Test("稳态连通性模型准确拆分首包与复用中位并提取边缘节点码")
  func connectivityStabilityModel() {
    let raw = Pax_V1_NetworkDiagnosticReport.with {
      $0.probes = [
        .with {
          $0.target = "https://www.cloudflare.com/cdn-cgi/trace"
          $0.attempt = 1
          $0.httpStatus = 200
          $0.durationMs = 450
          $0.state = "responded"
          $0.edgeCode = "LAX"
        },
        .with {
          $0.target = "https://www.cloudflare.com/cdn-cgi/trace"
          $0.attempt = 2
          $0.httpStatus = 200
          $0.durationMs = 150
          $0.state = "responded"
          $0.edgeCode = "LAX"
        },
        .with {
          $0.target = "https://www.cloudflare.com/cdn-cgi/trace"
          $0.attempt = 3
          $0.httpStatus = 200
          $0.durationMs = 156
          $0.state = "responded"
          $0.edgeCode = "LAX"
        },
        .with {
          $0.target = "https://claude.ai/cdn-cgi/trace"
          $0.attempt = 1
          $0.httpStatus = 403
          $0.durationMs = 180
          $0.state = "responded"
          $0.errorCode = "target_http_403"
          $0.edgeCode = "SIN"
        },
      ]
    }
    let grid = NetworkDiagnosticConnectivityPresentation.model(
      routeReport: NetworkDiagnosticReport(raw), environmentReport: nil,
      includeDomesticReference: false)
    #expect(grid.totalCount == 2)
    #expect(grid.reachableCount == 1)
    #expect(grid.items[0].edgeCode == "LAX")
    #expect(grid.items[0].firstMS == 450)
    #expect(grid.items[0].medianMS == 156)
    #expect(grid.items[1].reachable == false)
    #expect(grid.items[1].errorText == "风控拦截")
  }

  @MainActor @Test("多 AI 平台就绪度返回 Claude / ChatGPT / Gemini 三页签并聚合探测")
  func multiAIEngineTabs() {
    let env = EnvironmentDiagnosticReport(
      .with {
        $0.complete = true
        $0.browser = .with {
          $0.complete = true
          $0.ipv4 = "45.78.102.16"
          $0.checks = [
            .with {
              $0.kind = "echo_claude"
              $0.state = "observed"
              $0.value = "45.78.102.16 · US"
            },
            .with {
              $0.kind = "echo_chatgpt"
              $0.state = "observed"
              $0.value = "45.78.102.16 · US"
            },
          ]
        }
      })
    let route = NetworkDiagnosticReport(
      .with {
        $0.probes = [
          .with {
            $0.target = "https://api.openai.com/v1/models"
            $0.httpStatus = 401
            $0.durationMs = 160
            $0.state = "responded"
          },
          .with {
            $0.target = "https://gemini.google.com/"
            $0.httpStatus = 200
            $0.durationMs = 155
            $0.state = "responded"
          },
        ]
      })
    let tabs = EnvironmentAIReadinessPresentation.tabs(
      sample: env.browser, keychain: nil, checkingKeychain: false,
      routeReport: route, waiting: false)
    #expect(tabs.map(\.label) == ["Claude", "ChatGPT", "Gemini"])
    #expect(tabs[1].rows.count == 2)
    #expect(tabs[2].rows.first?.tone == .matching)
  }

  @Test("纯净家宽 IP 正确展示住宅宽带与防泄露绿点，不出现灰点缺失")
  func residentialFactsAndGuardedIPv4AreGreen() {
    let raw = Pax_V1_NetworkDiagnosticReport.with {
      $0.score = 100
      $0.scoreModel = "pax.purity.v1"
      $0.scoreCeiling = 100
      $0.ipType = "isp"
      $0.country = "US"
      $0.providers = [
        .with { $0.id = "ipquery"; $0.state = "observed" },
        .with { $0.id = "ipwho.is"; $0.state = "observed" },
        .with { $0.id = "ripestat-rir"; $0.state = "observed" },
      ]
      $0.sources = [
        .with { $0.name = "ipquery"; $0.country = "US"; $0.city = "Boston"; $0.asn = "AS7018"; $0.org = "AT&T"; $0.providerID = "ipquery" },
        .with { $0.name = "ipwho.is"; $0.country = "US"; $0.city = "Boston"; $0.asn = "AS7018"; $0.org = "AT&T"; $0.providerID = "ipwho.is" },
      ]
      $0.facts = [
        .with { $0.group = "registration"; $0.label = "原生/广播"; $0.value = "native|US"; $0.state = "clear" },
      ]
    }
    let model = NetworkDiagnosticPurityPresentation.model(
      ip: "12.12.118.57", report: NetworkDiagnosticReport(raw), hasIPv6: false, at: nil)
    #expect(model.facts6[0].value == "住宅宽带")
    #expect(model.facts6[0].tone == .matching)
    #expect(model.facts6[1].value == "原生 · US")
    #expect(model.facts6[1].tone == .matching)
    #expect(model.facts6[5].value == "仅 IPv4 · 已防泄露")
    #expect(model.facts6[5].tone == .matching)
  }

  @MainActor @Test("过期线路报告不拼接进新鲜环境网格；ChatGPT 浏览器失败时回退路由实测；Gemini 覆盖 API 与锁区判定")
  func staleIsolationChatGPTFallbackAndGeminiAPI() {
    let staleRoute = NetworkDiagnosticReport(
      .with {
        $0.probes = [
          .with {
            $0.target = "https://www.google.com/generate_204"
            $0.attempt = 1
            $0.httpStatus = 204
            $0.durationMs = 200
            $0.state = "responded"
          },
        ]
      })
    let env = EnvironmentDiagnosticReport(
      .with {
        $0.complete = true
        $0.browser = .with {
          $0.complete = true
          $0.ipv4 = "12.12.118.57"
          $0.checks = [
            .with { $0.kind = "echo_cf"; $0.state = "observed"; $0.value = "12.12.118.57 · EWR"; $0.durationMs = 300 },
            .with { $0.kind = "echo_chatgpt"; $0.state = "failed"; $0.errorCode = "browser_request_failed"; $0.durationMs = 1 },
          ]
        }
      })
    let grid = NetworkDiagnosticConnectivityPresentation.model(
      routeReport: staleRoute, environmentReport: env, includeDomesticReference: true,
      routeReportStale: true)
    #expect(!grid.items.contains { $0.id == "google" })
    #expect(grid.items.contains { $0.id == "cloudflare" })

    let freshRoute = NetworkDiagnosticReport(
      .with {
        $0.probes = [
          .with {
            $0.target = "https://chatgpt.com/cdn-cgi/trace"
            $0.httpStatus = 200
            $0.durationMs = 240
            $0.state = "responded"
            $0.edgeCode = "EWR"
          },
          .with {
            $0.target = "https://gemini.google.com/"
            $0.httpStatus = 200
            $0.durationMs = 180
            $0.state = "responded"
          },
          .with {
            $0.target = "https://generativelanguage.googleapis.com/v1beta/models"
            $0.httpStatus = 403
            $0.durationMs = 190
            $0.state = "responded"
            $0.errorCode = "target_api_auth_required"
          },
        ]
      })
    let tabs = EnvironmentAIReadinessPresentation.tabs(
      sample: env.browser, keychain: nil, checkingKeychain: false,
      routeReport: freshRoute, waiting: false)
    // ChatGPT falls back to succeeded route probe instead of shadowing with failed browser check
    #expect(tabs[1].rows.first?.id == "probe_chatgpt")
    #expect(tabs[1].rows.first?.tone == .matching)
    // Gemini covers both Web and API gateway
    #expect(tabs[2].rows.count == 2)
    #expect(tabs[2].rows[0].tone == .matching)
    #expect(tabs[2].rows[1].id == "probe_gemini_api")
    #expect(tabs[2].rows[1].tone == .matching)
  }

  @Test("Cloudflare 三字码翻译为可读地名，Mac 5 次稳态采样自动补齐波动曲线")
  func edgeCatalogAndMacSteadyFallback() throws {
    let pack = try #require(LanguageCatalog.bundled().packs[.english])
    let en = PresentationContext(language: .english, messages: pack.messages)

    #expect(CloudflareEdgeCatalog.shortName(for: "EWR") == "纽约")
    #expect(CloudflareEdgeCatalog.shortName(for: "LAX") == "洛杉矶")
    #expect(CloudflareEdgeCatalog.shortName(for: "ZZZ") == "节点 ZZZ")
    #expect(CloudflareEdgeCatalog.tooltip(for: "EWR").contains("EWR"))
    #expect(CloudflareEdgeCatalog.shortName(for: "EWR", context: en) == "Newark")
    #expect(CloudflareEdgeCatalog.shortName(for: "ZZZ", context: en) == "POP ZZZ")

    let env = EnvironmentDiagnosticReport(
      .with {
        $0.complete = true
        $0.mac = .with {
          $0.complete = true
          $0.checks = [
            .with {
              $0.kind = "steady_cloudflare"
              $0.target = "www.cloudflare.com"
              $0.state = "observed"
              $0.value = "edge=EWR;samples=620,180,195,188,210"
              $0.durationMs = 195
            },
            .with {
              $0.kind = "steady_google"
              $0.target = "www.google.com"
              $0.state = "observed"
              $0.value = "samples=410,120,132,126,128"
              $0.durationMs = 128
            },
          ]
        }
        $0.browser = .with {
          $0.complete = true
          $0.checks = [
            .with { $0.kind = "echo_ipip"; $0.state = "observed"; $0.value = "14.19.1.1"; $0.durationMs = 120 }
          ]
        }
      })
    let grid = NetworkDiagnosticConnectivityPresentation.model(
      routeReport: nil, environmentReport: env, includeDomesticReference: true,
      routeReportStale: true)
    let cf = try #require(grid.items.first { $0.id == "cloudflare" })
    #expect(cf.samples == [620, 180, 195, 188, 210])
    #expect(cf.firstMS == 620)
    #expect(cf.edgeCode == "EWR")
    #expect(cf.edgeLabel == "纽约")
    #expect(cf.edgeTooltip.contains("EWR"))
    #expect(cf.jitterMS > 0)

    let domestic = try #require(grid.items.first { $0.id == "domestic" })
    #expect(domestic.edgeCode.isEmpty)
    #expect(domestic.edgeLabel.isEmpty)
  }
}
