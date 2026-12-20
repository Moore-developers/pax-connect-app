import Foundation
import Testing

@testable import PaxCore

@Suite("EngineIdentity & Compatibility")
struct EngineIdentityTests {
  @Test("Decodes engine-identity JSON payload")
  func decodeIdentity() throws {
    let data = Data(#"{"fingerprint":"abc123def456","protocol":2}"#.utf8)
    let id = try JSONDecoder().decode(EngineIdentity.self, from: data)
    #expect(id.fingerprint == "abc123def456")
    #expect(id.protocolVersion == 2)
  }

  @Test("Evaluates all three upgrade tiers accurately")
  func evaluateCompatibility() {
    let base = EngineIdentity(fingerprint: "aaaa", protocolVersion: 2)
    let same = EngineIdentity(fingerprint: "aaaa", protocolVersion: 2)
    let compatible = EngineIdentity(fingerprint: "bbbb", protocolVersion: 2)
    let newerProto = EngineIdentity(fingerprint: "cccc", protocolVersion: 3)
    let olderProto = EngineIdentity(fingerprint: "dddd", protocolVersion: 1)

    #expect(EngineCompatibility.evaluate(installed: base, target: same) == .upToDate)
    #expect(EngineCompatibility.evaluate(installed: base, target: compatible) == .compatibleUpdate)
    #expect(EngineCompatibility.evaluate(installed: base, target: newerProto) == .requiredUpgrade)
    #expect(EngineCompatibility.evaluate(installed: base, target: olderProto) == .compatibleUpdate)
    #expect(EngineCompatibility.evaluate(installed: nil, target: base) == .requiredUpgrade)
    #expect(EngineCompatibility.evaluate(installed: base, target: nil) == .requiredUpgrade)
    #expect(
      EngineCompatibility.evaluate(
        installed: EngineIdentity(fingerprint: "", protocolVersion: 2), target: base)
        == .requiredUpgrade)
  }

  @Test("AppUpdateFeed stays backward-compatible with optional engine metadata")
  func feedDecodeAndCanonicalPayload() throws {
    let baseJSON = Data(
      #"""
      {
        "schemaVersion": 1,
        "version": "2.0.3",
        "build": "1900",
        "minMacOS": "15.0",
        "singboxVersion": "1.14.8",
        "downloadURL": "https://example.com/app.dmg",
        "releaseNotesURL": "https://example.com/notes",
        "releaseNotes": "",
        "sha256": "deadbeef",
        "size": 1234,
        "publishedAt": "2026-12-20T00:00:00Z",
        "ed25519Signature": ""
      }
      """#.utf8)
    let extendedJSON = Data(
      #"""
      {
        "schemaVersion": 1,
        "version": "2.0.3",
        "build": "1900",
        "minMacOS": "15.0",
        "singboxVersion": "1.14.8",
        "downloadURL": "https://example.com/app.dmg",
        "releaseNotesURL": "https://example.com/notes",
        "releaseNotes": "",
        "sha256": "deadbeef",
        "size": 1234,
        "publishedAt": "2026-12-20T00:00:00Z",
        "ed25519Signature": "",
        "engineFingerprint": "f9839e58ffcec562",
        "engineProtocol": 2
      }
      """#.utf8)
    let legacy = try JSONDecoder().decode(AppUpdateFeed.self, from: baseJSON)
    let extended = try JSONDecoder().decode(AppUpdateFeed.self, from: extendedJSON)
    #expect(legacy.engineFingerprint == nil)
    #expect(legacy.engineProtocol == nil)
    #expect(extended.engineFingerprint == "f9839e58ffcec562")
    #expect(extended.engineProtocol == 2)
    #expect(
      AppUpdateVerifier.canonicalPayload(for: legacy)
        == AppUpdateVerifier.canonicalPayload(for: extended))
  }
}
