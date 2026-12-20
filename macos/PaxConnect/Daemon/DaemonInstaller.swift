import CryptoKit
import Foundation
import PaxCore
import Security

/// Validates the bundled executable and fingerprints before privileged launch or MCP install.
@MainActor
final class DaemonInstaller {
  nonisolated static let plistName = "dev.moore.pax-connect.daemon.plist"
  private static var cachedFullValidation: ClientError??

  static var fingerprint: String? {
    guard let url = Bundle.main.url(forResource: "daemon-fingerprint", withExtension: "txt"),
      let value = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(
        in: .whitespacesAndNewlines),
      value.count == 64, value.allSatisfy({ $0.isHexDigit })
    else { return nil }
    return value
  }

  /// Full off-MainActor validation for privileged engine launch and MCP installation.
  static func validateFull() async -> ClientError? {
    if let cached = cachedFullValidation { return cached }
    let bundleURL = Bundle.main.bundleURL
    let expected = fingerprint
    let result = await Task.detached(priority: .userInitiated) {
      Self.performFullValidation(bundleURL: bundleURL, expectedFingerprint: expected)
    }.value
    cachedFullValidation = .some(result)
    return result
  }

  /// Verifies cryptographic fingerprints and code signature of a staged `.app` bundle
  /// before in-place replacement (single pass over `pax-engine` and deduped symlink hashes).
  nonisolated static func verifyStagedBundle(at bundleURL: URL) -> Bool {
    let contents = bundleURL.appendingPathComponent("Contents")
    guard
      let expectedDaemon = try? String(
        contentsOf: contents.appendingPathComponent("Resources/daemon-fingerprint.txt"),
        encoding: .utf8
      ).trimmingCharacters(in: .whitespacesAndNewlines),
      verifyFingerprints(contents: contents, expectedDaemon: expectedDaemon)
    else { return false }
    var code: SecStaticCode?
    return SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess
      && code != nil
      && SecStaticCodeCheckValidity(code!, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil)
        == errSecSuccess
  }

  nonisolated private static func performFullValidation(
    bundleURL: URL, expectedFingerprint: String?
  ) -> ClientError? {
    let contents = bundleURL.appendingPathComponent("Contents")
    let engineURL = contents.appendingPathComponent("MacOS/pax-engine")
    guard FileManager.default.isExecutableFile(atPath: engineURL.path),
      let expectedFingerprint,
      verifyFingerprints(contents: contents, expectedDaemon: expectedFingerprint)
    else { return .installationInvalid }

    var engineCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(engineURL as CFURL, [], &engineCode) == errSecSuccess,
      let engineCode,
      SecStaticCodeCheckValidity(
        engineCode, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
    else { return .installationInvalid }

    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess,
      let code,
      SecStaticCodeCheckValidity(
        code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), nil)
        == errSecSuccess
    else { return .installationInvalid }
    return nil
  }

  nonisolated private static func verifyFingerprints(
    contents: URL, expectedDaemon: String
  ) -> Bool {
    let engineURL = contents.appendingPathComponent("MacOS/pax-engine")
    let plistURL = contents.appendingPathComponent("Library/LaunchDaemons/\(plistName)")
    let resources = contents.appendingPathComponent("Resources")
    guard FileManager.default.fileExists(atPath: plistURL.path),
      let engineData = try? Data(contentsOf: engineURL, options: .mappedIfSafe),
      let plist = try? Data(contentsOf: plistURL),
      let expectedCore = try? String(
        contentsOf: resources.appendingPathComponent("core-fingerprint.txt"),
        encoding: .utf8
      ).trimmingCharacters(in: .whitespacesAndNewlines),
      let manifestData = try? Data(
        contentsOf: resources.appendingPathComponent("mcp-fingerprints.json")),
      let manifest = try? JSONDecoder().decode([String: String].self, from: manifestData)
    else { return false }

    // Single pass over pax-engine covers both core-fingerprint.txt and daemon-fingerprint.txt.
    var coreHasher = SHA256()
    coreHasher.update(data: engineData)
    var daemonHasher = coreHasher
    daemonHasher.update(data: plist)
    guard daemonHasher.finalize().map({ String(format: "%02x", $0) }).joined() == expectedDaemon,
      coreHasher.finalize().map({ String(format: "%02x", $0) }).joined() == expectedCore
    else { return false }

    // Deduplicate SHA-256 by resolved real path so multi-call symlinks hash once.
    var hashByRealPath: [String: String] = [:]
    for name in ["pax-mcp", "pax-mcp-launcher", "pax-ai-helper"] {
      let realPath = contents.appendingPathComponent("MacOS/\(name)").resolvingSymlinksInPath().path
      let digest: String
      if let cached = hashByRealPath[realPath] {
        digest = cached
      } else {
        guard let binary = try? Data(contentsOf: URL(fileURLWithPath: realPath), options: .mappedIfSafe)
        else { return false }
        let computed = SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined()
        hashByRealPath[realPath] = computed
        digest = computed
      }
      guard digest == manifest[name] else { return false }
    }
    return true
  }
}
