import CryptoKit
import Foundation

/// 静态更新清单（`stable.json`），托管于官网或 GitHub Releases。
public struct AppUpdateFeed: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let version: String
  public let build: String
  public let minMacOS: String
  public let singboxVersion: String
  public let downloadURL: String
  public let releaseNotesURL: String
  public let releaseNotes: String
  public let sha256: String
  public let size: Int64
  public let publishedAt: String
  public let ed25519Signature: String
  public let headline: String?
  public let headlineEn: String?
  public let highlights: [ReleaseHighlightItem]?
  public let highlightsEn: [ReleaseHighlightItem]?
  public let history: [ReleaseHistoryEntry]?
  public let engineFingerprint: String?
  public let engineProtocol: Int?

  public init(
    schemaVersion: Int = 1, version: String, build: String, minMacOS: String = "15.0",
    singboxVersion: String = "", downloadURL: String, releaseNotesURL: String = "",
    releaseNotes: String = "", sha256: String, size: Int64, publishedAt: String = "",
    ed25519Signature: String = "", headline: String? = nil, headlineEn: String? = nil,
    highlights: [ReleaseHighlightItem]? = nil, highlightsEn: [ReleaseHighlightItem]? = nil,
    history: [ReleaseHistoryEntry]? = nil,
    engineFingerprint: String? = nil, engineProtocol: Int? = nil
  ) {
    self.schemaVersion = schemaVersion
    self.version = version
    self.build = build
    self.minMacOS = minMacOS
    self.singboxVersion = singboxVersion
    self.downloadURL = downloadURL
    self.releaseNotesURL = releaseNotesURL
    self.releaseNotes = releaseNotes
    self.sha256 = sha256
    self.size = size
    self.publishedAt = publishedAt
    self.ed25519Signature = ed25519Signature
    self.headline = headline
    self.headlineEn = headlineEn
    self.highlights = highlights
    self.highlightsEn = highlightsEn
    self.history = history
    self.engineFingerprint = engineFingerprint
    self.engineProtocol = engineProtocol
  }

  public func asHistoryEntry() -> ReleaseHistoryEntry? {
    let zhHeadline = headline ?? ""
    let enHeadline = headlineEn ?? ""
    let zhHighlights = highlights ?? []
    let enHighlights = highlightsEn ?? []
    guard
      !zhHeadline.isEmpty || !enHeadline.isEmpty || !zhHighlights.isEmpty || !enHighlights.isEmpty
    else { return nil }
    let datePrefix = String(publishedAt.prefix(10))
    return ReleaseHistoryEntry(
      version: version, date: datePrefix,
      zh: ReleaseLocaleNotes(headline: zhHeadline, highlights: zhHighlights),
      en: ReleaseLocaleNotes(headline: enHeadline, highlights: enHighlights))
  }
}

/// Real-time download progress telemetry (bytes written, expected total, smoothed rate).
public struct AppUpdateDownloadProgress: Equatable, Sendable {
  public let fraction: Double
  public let bytesWritten: Int64
  public let totalBytes: Int64
  public let bytesPerSecond: Double

  public init(
    fraction: Double, bytesWritten: Int64 = 0, totalBytes: Int64 = 0, bytesPerSecond: Double = 0
  ) {
    self.fraction = max(0, min(1, fraction))
    self.bytesWritten = max(0, bytesWritten)
    self.totalBytes = max(0, totalBytes)
    self.bytesPerSecond = max(0, bytesPerSecond)
  }

  public static let zero = AppUpdateDownloadProgress(fraction: 0)
}

public enum AppUpdateState: Equatable, Sendable {
  case idle
  case checking
  case upToDate(checkedAt: Date)
  case available(AppUpdateFeed)
  case downloading(AppUpdateFeed, progress: Double, telemetry: AppUpdateDownloadProgress = .zero)
  case verifying(AppUpdateFeed)
  case readyToInstall(AppUpdateFeed, stagedApp: URL?, verifiedDMG: URL)
  case installing(AppUpdateFeed)
  case failed(String, feed: AppUpdateFeed? = nil)
}

public struct AppUpdateStagedArtifacts: Equatable, Sendable {
  public let stagedApp: URL?
  public let verifiedDMG: URL
  public init(stagedApp: URL?, verifiedDMG: URL) {
    self.stagedApp = stagedApp
    self.verifiedDMG = verifiedDMG
  }
}

public enum AppUpdateInstallOutcome: Equatable, Sendable {
  case terminating
  case cancelled
  case openedDMG
}

public enum AppUpdateError: Error, Equatable, Sendable {
  case invalidFeed
  case signatureInvalid
  case digestMismatch
  case bundleInvalid
  case installFailed

  public var messageKey: String {
    switch self {
    case .invalidFeed: return "about.update.error_check"
    case .signatureInvalid: return "about.update.error_signature"
    case .digestMismatch: return "about.update.error_digest"
    case .bundleInvalid: return "about.update.error_bundle"
    case .installFailed: return "about.update.error_install"
    }
  }
}

public enum AppUpdateVerifier {
  public static func canonicalPayload(for feed: AppUpdateFeed) -> Data {
    Data(
      "pax-update-v1\n\(feed.version)\n\(feed.build)\n\(feed.sha256.lowercased())\n\(feed.size)\n"
        .utf8)
  }

  public static func parseVersion(_ raw: String) -> [Int]? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped =
      trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
      ? String(trimmed.dropFirst()) : trimmed
    let parts = stripped.split(separator: ".").map(String.init)
    guard !parts.isEmpty else { return nil }
    var out: [Int] = []
    for p in parts {
      guard let v = Int(p), v >= 0 else { return nil }
      out.append(v)
    }
    return out
  }

  /// 返回 remote 是否比 current 更新。
  public static func isNewer(
    remoteVersion: String, remoteBuild: String, currentVersion: String, currentBuild: String
  ) -> Bool {
    guard let r = parseVersion(remoteVersion), let c = parseVersion(currentVersion) else {
      return false
    }
    let count = max(r.count, c.count)
    for i in 0..<count {
      let rv = i < r.count ? r[i] : 0
      let cv = i < c.count ? c[i] : 0
      if rv != cv { return rv > cv }
    }
    if let rb = Int(remoteBuild.trimmingCharacters(in: .whitespacesAndNewlines)),
      let cb = Int(currentBuild.trimmingCharacters(in: .whitespacesAndNewlines))
    {
      return rb > cb
    }
    return false
  }

  public static func meetsMinimumMacOS(
    _ minimum: String,
    current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
  ) -> Bool {
    guard let req = parseVersion(minimum) else { return true }
    let cur = [current.majorVersion, current.minorVersion, current.patchVersion]
    let count = max(req.count, cur.count)
    for i in 0..<count {
      let rv = i < req.count ? req[i] : 0
      let cv = i < cur.count ? cur[i] : 0
      if cv != rv { return cv > rv }
    }
    return true
  }

  public static func verifySignature(feed: AppUpdateFeed, publicKeyBase64: String) -> Bool {
    let trimmedKey = publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedSig = feed.ed25519Signature.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedKey.isEmpty, !trimmedSig.isEmpty,
      let keyData = Data(base64Encoded: trimmedKey),
      let sigData = Data(base64Encoded: trimmedSig),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
    else { return false }
    return publicKey.isValidSignature(sigData, for: canonicalPayload(for: feed))
  }

  public static func verifyFileDigest(
    fileURL: URL, expectedSHA256: String, expectedSize: Int64
  ) throws -> Bool {
    let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    guard let fileSize = (attrs[.size] as? NSNumber)?.int64Value, fileSize == expectedSize else {
      return false
    }
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    return actual == expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}
