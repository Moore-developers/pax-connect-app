import CryptoKit
import Darwin
import Foundation
import PaxCore
import Security

/// Validates the bundled executable and fingerprint before process launch.
@MainActor
final class DaemonInstaller {
  nonisolated static let plistName = "dev.moore.pax-connect.daemon.plist"
  private static let stampDefaultsKey = "dev.moore.pax-connect.verifiedDaemonLaunchStamp.v1"
  private static var cachedDaemonValidation: ClientError??
  private static var cachedFullValidation: ClientError??
  private static var deferredVerificationStarted = false

  private struct LaunchStamp: Codable, Equatable, Sendable {
    let bundlePath: String
    let fingerprint: String
    let daemonInode: UInt64
    let daemonSize: Int64
    let daemonMtimeSec: Int
    let daemonMtimeNsec: Int
    let plistInode: UInt64
    let plistSize: Int64
    let plistMtimeSec: Int
    let plistMtimeNsec: Int
  }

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

  /// Synchronously checks whether the current bundle matches a previously verified
  /// `(bundlePath, fingerprint, daemon stat, plist stat)` stamp (~0.2ms). On hit, allows
  /// immediate daemon spawn while scheduling full background cryptographic + code-signature
  /// re-verification; any deferred failure trips `onBackgroundFailure`.
  static func canFastPassDaemonLaunch(
    onBackgroundFailure: @escaping @MainActor (ClientError) -> Void
  ) -> Bool {
    if let cached = cachedDaemonValidation {
      return cached == nil
    }
    let bundleURL = Bundle.main.bundleURL
    guard let expected = fingerprint,
      let current = computeLaunchStamp(bundleURL: bundleURL, fingerprint: expected),
      let saved = loadVerifiedStamp(),
      current == saved
    else { return false }

    if !deferredVerificationStarted {
      deferredVerificationStarted = true
      Task.detached(priority: .utility) {
        let error = Self.performDaemonValidation(bundleURL: bundleURL, expectedFingerprint: expected)
        await MainActor.run {
          Self.cachedDaemonValidation = .some(error)
          if let error {
            Self.clearVerifiedStamp()
            onBackgroundFailure(error)
          }
        }
      }
    }
    return true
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
    if result == nil, let expected,
      let stamp = computeLaunchStamp(bundleURL: bundleURL, fingerprint: expected)
    {
      saveVerifiedStamp(stamp)
    } else if result != nil {
      clearVerifiedStamp()
    }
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
    if result == nil {
      cachedDaemonValidation = .some(nil)
      if let expected,
        let stamp = computeLaunchStamp(bundleURL: bundleURL, fingerprint: expected)
      {
        saveVerifiedStamp(stamp)
      }
    }
    return result
  }

  static func validate() -> ClientError? {
    if let cached = cachedFullValidation { return cached }
    let result = performFullValidation(
      bundleURL: Bundle.main.bundleURL, expectedFingerprint: fingerprint)
    cachedFullValidation = .some(result)
    return result
  }

  private static func loadVerifiedStamp() -> LaunchStamp? {
    guard let data = UserDefaults.standard.data(forKey: stampDefaultsKey) else { return nil }
    return try? JSONDecoder().decode(LaunchStamp.self, from: data)
  }

  private static func saveVerifiedStamp(_ stamp: LaunchStamp) {
    if let data = try? JSONEncoder().encode(stamp) {
      UserDefaults.standard.set(data, forKey: stampDefaultsKey)
    }
  }

  private static func clearVerifiedStamp() {
    UserDefaults.standard.removeObject(forKey: stampDefaultsKey)
  }

  nonisolated private static func computeLaunchStamp(
    bundleURL: URL, fingerprint: String
  ) -> LaunchStamp? {
    let contents = bundleURL.appendingPathComponent("Contents")
    let daemonPath = contents.appendingPathComponent("MacOS/pax-connectd").path
    let plistPath = contents.appendingPathComponent("Library/LaunchDaemons/\(plistName)").path
    guard FileManager.default.isExecutableFile(atPath: daemonPath) else { return nil }
    var dStat = stat()
    var pStat = stat()
    guard stat(daemonPath, &dStat) == 0, stat(plistPath, &pStat) == 0 else { return nil }
    return LaunchStamp(
      bundlePath: bundleURL.standardizedFileURL.path,
      fingerprint: fingerprint,
      daemonInode: dStat.st_ino,
      daemonSize: Int64(dStat.st_size),
      daemonMtimeSec: dStat.st_mtimespec.tv_sec,
      daemonMtimeNsec: dStat.st_mtimespec.tv_nsec,
      plistInode: pStat.st_ino,
      plistSize: Int64(pStat.st_size),
      plistMtimeSec: pStat.st_mtimespec.tv_sec,
      plistMtimeNsec: pStat.st_mtimespec.tv_nsec)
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
