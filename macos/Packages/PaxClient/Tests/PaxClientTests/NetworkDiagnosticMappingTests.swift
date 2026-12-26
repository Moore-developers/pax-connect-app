import Foundation
import PaxProto
import Testing

@testable import PaxClient

@Suite("网络诊断契约") struct NetworkDiagnosticMappingTests {
  @Test("缺失评分不能映射为0分，未知风险和跨国分歧保留")
  func partialEvidence() {
    let raw = Pax_V1_NetworkDiagnosticReport.with {
      $0.targetRouteID = "target"
      $0.runningRouteID = "running"
      $0.changedDuringCapture = true
      $0.sources = [
        .with {
          $0.name = "one"
          $0.country = "US"
        },
        .with {
          $0.name = "two"
          $0.country = "CA"
        },
      ]
      $0.facts = [
        .with {
          $0.group = "risk"
          $0.label = "VPN"
          $0.state = "unknown"
        }
      ]
      $0.probes = [
        .with {
          $0.target = "https://api.anthropic.com/v1/models"
          $0.httpStatus = 401
          $0.expectedResponse = false
          $0.edgeCode = "LAX"
        }
      ]
    }
    let value = NetworkDiagnosticReport(raw)
    #expect(value.score == nil)
    #expect(value.targetRouteID != value.runningRouteID)
    #expect(value.changedDuringCapture)
    #expect(value.sources.map(\.country) == ["US", "CA"])
    #expect(value.facts.first?.state == "unknown")
    #expect(value.probes.first?.httpStatus == 401)
    #expect(value.probes.first?.expectedResponse == false)
    #expect(value.probes.first?.edgeCode == "LAX")
    var zero = raw
    zero.score = 0
    #expect(NetworkDiagnosticReport(zero).score == 0)
  }

  @Test("环境报告映射 proxyMode，旧 JSON 缺省解码为空串")
  func environmentProxyModeAndLegacyDecode() throws {
    let raw = Pax_V1_EnvironmentDiagnosticReport.with {
      $0.sessionID = "env-1"
      $0.proxyMode = "rule"
      $0.complete = true
    }
    let mapped = EnvironmentDiagnosticReport(raw)
    #expect(mapped.proxyMode == "rule")
    let legacyJSON = #"{"at":0,"mac":{"ipv4":"","ipv6":"","complete":true,"resolvers":[],"dnsError":"","languages":[],"region":"","timezone":"","browser":"","rtcAddresses":[],"rtcState":"","ipError":""},"browser":{"ipv4":"","ipv6":"","complete":true,"resolvers":[],"dnsError":"","languages":[],"region":"","timezone":"","browser":"","rtcAddresses":[],"rtcState":"","ipError":""},"complete":true}"#
    let decoded = try JSONDecoder().decode(
      EnvironmentDiagnosticReport.self, from: Data(legacyJSON.utf8))
    #expect(decoded.proxyMode == "")
  }
}
