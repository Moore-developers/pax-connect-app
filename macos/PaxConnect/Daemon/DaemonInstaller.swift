import CryptoKit
import Foundation
import PaxCore
import Security

/// Validates the bundled executable and fingerprint before process launch.
@MainActor
final class DaemonInstaller {
  nonisolated static let plistName = "dev.moore.pax-connect.daemon.plist"
  private static var cachedDaemonValidation: ClientError??
  private static var cachedFullValidation: ClientError??

  static var expectedVersion: String? {
    guard let url = Bundle.main.url(forResource: "daemon-version", withExtension: "txt") else {
      return nil
    }
    return try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(
      in: .whitespacesAndNewlines)
  }

  static var fingerprint: String? {
    guard let url = Bundle.main.url(forResource: "daemon-fingerprint", withExtension: "txt"),
      let value = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(
        in: .whitespacesAndNewlines),
      value.count == 64, value.allSatisfy({ $0.isHexDigit })
    else { return nil }
    return value
  }

  /// Fast off-MainActor validation for launching pax-connectd: checks only pax-connectd + plist
  /// and its own code signature, avoiding blocking startup on pax-core/pax-mcp and deep bundle scan.
  static func validateForDaemonLaunch() async -> ClientError? {
    if let cached = cachedDaemonValidation { return cached }
    let bundleURL = Bundle.main.bundleURL
    let expected = fingerprint
    let result = await Task.detached(priority: .userInitiated) {
      Self.performDaemonValidation(bundleURL: bundleURL, expectedFingerprint: expected)
    }.value
    cachedDaemonValidation = .some(result)
    return result
  }

  /// Full off-MainActor validation for privileged core launch and MCP installation.
  static func validateFull() async -> ClientError? {
    if let cached = cachedFullValidation { return cached }
    let bundleURL = Bundle.main.bundleURL
    let expected = fingerprint
    let result = await Task.detached(priority: .userInitiated) {
      Self.performFullValidation(bundleURL: bundleURL, expectedFingerprint: expected)
    }.value
    cachedFullValidation = .some(result)
    if result == nil { cachedDaemonValidation = .some(nil) }
    return result
  }

  static func validate() -> ClientError? {
    if let cached = cachedFullValidation { return cached }
    let result = performFullValidation(
      bundleURL: Bundle.main.bundleURL, expectedFingerprint: fingerprint)
    cachedFullValidation = .some(result)
    return result
  }

  nonisolated private static func performDaemonValidation(
    bundleURL: URL, expectedFingerprint: String?
  ) -> ClientError? {
    let contents = bundleURL.appendingPathComponent("Contents")
    let daemonURL = contents.appendingPathComponent("MacOS/pax-connectd")
    let plistURL = contents.appendingPathComponent("Library/LaunchDaemons/\(plistName)")
    guard FileManager.default.isExecutableFile(atPath: daemonURL.path),
      FileManager.default.fileExists(atPath: plistURL.path),
      let binary = try? Data(contentsOf: daemonURL, options: .mappedIfSafe),
      let plist = try? Data(contentsOf: plistURL),
      let expectedFingerprint
    else { return .installationInvalid }
    var hash = SHA256()
    hash.update(data: binary)
    hash.update(data: plist)
    let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
    guard actual == expectedFingerprint else { return .installationInvalid }
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(daemonURL as CFURL, [], &code) == errSecSuccess,
      let code,
      SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil)
        == errSecSuccess
    else { return .installationInvalid }
    return nil
  }

  nonisolated private static func performFullValidation(
    bundleURL: URL, expectedFingerprint: String?
  ) -> ClientError? {
    if let err = performDaemonValidation(
      bundleURL: bundleURL, expectedFingerprint: expectedFingerprint)
    {
      return err
    }
    let contents = bundleURL.appendingPathComponent("Contents")
    guard
      let core = try? Data(
        contentsOf: contents.appendingPathComponent("MacOS/pax-core"), options: .mappedIfSafe),
      let expectedCore = try? String(
        contentsOf: contents.appendingPathComponent("Resources/core-fingerprint.txt"),
        encoding: .utf8
      )
      .trimmingCharacters(in: .whitespacesAndNewlines),
      SHA256.hash(data: core).map({ String(format: "%02x", $0) }).joined() == expectedCore
    else { return .installationInvalid }
    guard
      let manifestData = try? Data(
        contentsOf: contents.appendingPathComponent("Resources/mcp-fingerprints.json")),
      let manifest = try? JSONDecoder().decode([String: String].self, from: manifestData)
    else { return .installationInvalid }
    for name in ["pax-mcp", "pax-mcp-launcher"] {
      guard
        let binary = try? Data(
          contentsOf: contents.appendingPathComponent("MacOS/\(name)"), options: .mappedIfSafe),
        SHA256.hash(data: binary).map({ String(format: "%02x", $0) }).joined() == manifest[name]
      else { return .installationInvalid }
    }
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess,
      let code,
      SecStaticCodeCheckValidity(
        code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), nil)
        == errSecSuccess
    else { return .installationInvalid }
    return nil
  }
}
