import CryptoKit
import Foundation
import Observation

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
    guard !zhHeadline.isEmpty || !enHeadline.isEmpty || !zhHighlights.isEmpty || !enHighlights.isEmpty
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

public enum AppUpdateVerifier {
  public static func canonicalPayload(for feed: AppUpdateFeed) -> Data {
    Data(
      "pax-update-v1\n\(feed.version)\n\(feed.build)\n\(feed.sha256.lowercased())\n\(feed.size)\n"
        .utf8)
  }

  public static func parseVersion(_ raw: String) -> [Int]? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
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
    _ minimum: String, current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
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

/// 自动检查 → 手动点击下载安装的应用更新状态机。
@MainActor @Observable
public final class AppUpdateStore {
  private static let autoCheckKey = "dev.moore.PaxConnect.update.autoCheck"
  private static let lastCheckKey = "dev.moore.PaxConnect.update.lastCheck"
  private static let dismissedPromptKey = "dev.moore.PaxConnect.update.dismissedPromptVersion"
  private static let checkInterval: TimeInterval = 4 * 60 * 60
  private static let activityThrottleInterval: TimeInterval = 15 * 60

  public private(set) var state: AppUpdateState = .idle
  public private(set) var lastCheckedAt: Date?
  public private(set) var dismissedPromptVersion: String?
  public var autoCheckEnabled: Bool {
    didSet { defaults.set(autoCheckEnabled, forKey: Self.autoCheckKey) }
  }

  public let currentVersion: String
  public let currentBuild: String
  public let bundledHistory: [ReleaseHistoryEntry]
  private let defaults: UserDefaults
  private let now: () -> Date
  private let fetchFeed: @Sendable () async throws -> AppUpdateFeed
  private let downloadAndVerify:
    @Sendable (AppUpdateFeed, @escaping @Sendable (AppUpdateDownloadProgress) -> Void) async throws ->
      AppUpdateStagedArtifacts
  private let installUpdate:
    @MainActor (AppUpdateFeed, AppUpdateStagedArtifacts) async throws -> AppUpdateInstallOutcome
  private let openReleasePage: @MainActor (URL) -> Void
  private let installTimeout: Duration
  private var activeTask: Task<Void, Never>?
  private var installWatchdogTask: Task<Void, Never>?

  public init(
    currentVersion: String, currentBuild: String, defaults: UserDefaults = .standard,
    now: @escaping () -> Date = Date.init,
    installTimeout: Duration = .seconds(35),
    bundledHistory: [ReleaseHistoryEntry] = ReleaseNotesLedger.loadBundled(),
    fetchFeed: @escaping @Sendable () async throws -> AppUpdateFeed,
    downloadAndVerify:
      @escaping @Sendable (
        AppUpdateFeed, @escaping @Sendable (AppUpdateDownloadProgress) -> Void
      ) async throws -> AppUpdateStagedArtifacts,
    installUpdate: @escaping @MainActor (AppUpdateFeed, AppUpdateStagedArtifacts) async throws
      -> AppUpdateInstallOutcome,
    openReleasePage: @escaping @MainActor (URL) -> Void = { _ in }
  ) {
    self.currentVersion = currentVersion
    self.currentBuild = currentBuild
    self.bundledHistory = bundledHistory
    self.defaults = defaults
    self.now = now
    self.installTimeout = installTimeout
    self.fetchFeed = fetchFeed
    self.downloadAndVerify = downloadAndVerify
    self.installUpdate = installUpdate
    self.openReleasePage = openReleasePage
    if defaults.object(forKey: Self.autoCheckKey) == nil {
      autoCheckEnabled = true
    } else {
      autoCheckEnabled = defaults.bool(forKey: Self.autoCheckKey)
    }
    if let ts = defaults.object(forKey: Self.lastCheckKey) as? Double, ts > 0 {
      lastCheckedAt = Date(timeIntervalSince1970: ts)
    }
    if let dismissed = defaults.string(forKey: Self.dismissedPromptKey), !dismissed.isEmpty {
      dismissedPromptVersion = dismissed
    }
  }

  /// 是否应主动弹出菜单栏更新提示（同版本点过「稍后提醒」后不再重复打扰，新版本自动重新触发）。
  public func shouldPromptForAvailableUpdate() -> AppUpdateFeed? {
    guard case .available(let feed) = state else { return nil }
    guard dismissedPromptVersion != feed.version else { return nil }
    return feed
  }

  /// 用户点击「稍后提醒」或关闭提示条时记录，本版本不再主动弹出。
  public func dismissPrompt(for version: String) {
    dismissedPromptVersion = version
    defaults.set(version, forKey: Self.dismissedPromptKey)
  }

  /// 窗口激活或系统唤醒时触发节流检查（>= 3 分钟）。
  public func checkOnActivityIfDue() {
    guard autoCheckEnabled, activeTask == nil else { return }
    if let lastCheckedAt, now().timeIntervalSince(lastCheckedAt) < Self.activityThrottleInterval {
      return
    }
    runCheck(silent: true)
  }

  /// 启动后延迟静默检查：仅在开启自动检查且距上次检查超过 24 小时时执行，失败不打扰用户。
  public func checkIfDue() {
    guard autoCheckEnabled, activeTask == nil else { return }
    if let lastCheckedAt, now().timeIntervalSince(lastCheckedAt) < Self.checkInterval {
      return
    }
    runCheck(silent: true)
  }

  /// 手动触发检查更新。
  public func checkNow() {
    guard activeTask == nil else { return }
    runCheck(silent: false)
  }

  private func runCheck(silent: Bool) {
    if !silent { state = .checking }
    activeTask = Task { [weak self] in
      guard let self else { return }
      defer { self.activeTask = nil }
      do {
        let feed = try await self.fetchFeed()
        let checked = self.now()
        self.lastCheckedAt = checked
        self.defaults.set(checked.timeIntervalSince1970, forKey: Self.lastCheckKey)
        guard feed.schemaVersion == 1,
          AppUpdateVerifier.meetsMinimumMacOS(feed.minMacOS),
          AppUpdateVerifier.isNewer(
            remoteVersion: feed.version, remoteBuild: feed.build,
            currentVersion: self.currentVersion, currentBuild: self.currentBuild)
        else {
          if !silent { self.state = .upToDate(checkedAt: checked) }
          return
        }
        self.state = .available(feed)
      } catch {
        if !silent {
          self.state = .failed("about.update.error_check")
        }
      }
    }
  }

  /// 用户手动点击「下载更新」后才开始下载与强校验。
  public func downloadAvailableUpdate() {
    guard activeTask == nil, case .available(let feed) = state else { return }
    state = .downloading(
      feed, progress: 0,
      telemetry: AppUpdateDownloadProgress(fraction: 0, bytesWritten: 0, totalBytes: feed.size))
    activeTask = Task { [weak self] in
      guard let self else { return }
      defer { self.activeTask = nil }
      do {
        let staged = try await self.downloadAndVerify(feed) { [weak self] update in
          Task { @MainActor [weak self] in
            guard let self else { return }
            guard case .downloading(let active, let prevProgress, let prevTel) = self.state,
              active.version == feed.version
            else { return }
            if update.fraction >= 1.0 {
              self.state = .verifying(feed)
            } else {
              let clamped = max(prevProgress, min(0.99, update.fraction))
              let mergedTel = AppUpdateDownloadProgress(
                fraction: clamped,
                bytesWritten: max(prevTel.bytesWritten, update.bytesWritten),
                totalBytes: max(prevTel.totalBytes, update.totalBytes),
                bytesPerSecond: update.bytesPerSecond > 0
                  ? update.bytesPerSecond : prevTel.bytesPerSecond)
              self.state = .downloading(feed, progress: clamped, telemetry: mergedTel)
            }
          }
        }
        self.state = .readyToInstall(
          feed, stagedApp: staged.stagedApp, verifiedDMG: staged.verifiedDMG)
      } catch let err as AppUpdateError {
        self.state = .failed(err.messageKey, feed: feed)
      } catch {
        self.state = .failed("about.update.error_download", feed: feed)
      }
    }
  }

  /// 用户手动点击「重启并安装」。
  public func installReadyUpdate() {
    guard activeTask == nil,
      case .readyToInstall(let feed, let stagedApp, let verifiedDMG) = state
    else { return }
    state = .installing(feed)
    activeTask = Task { [weak self] in
      guard let self else { return }
      defer { self.activeTask = nil }
      do {
        let outcome = try await self.installUpdate(
          feed, AppUpdateStagedArtifacts(stagedApp: stagedApp, verifiedDMG: verifiedDMG))
        if outcome != .terminating {
          self.state = .readyToInstall(feed, stagedApp: stagedApp, verifiedDMG: verifiedDMG)
        } else {
          self.armInstallWatchdog(feed: feed, stagedApp: stagedApp, verifiedDMG: verifiedDMG)
        }
      } catch let err as AppUpdateError {
        self.state = .failed(err.messageKey, feed: feed)
      } catch {
        self.state = .failed("about.update.error_install", feed: feed)
      }
    }
  }

  private func armInstallWatchdog(feed: AppUpdateFeed, stagedApp: URL?, verifiedDMG: URL) {
    installWatchdogTask?.cancel()
    let timeout = installTimeout
    installWatchdogTask = Task { [weak self] in
      try? await Task.sleep(for: timeout)
      guard !Task.isCancelled, let self, self.state == .installing(feed) else { return }
      self.state = .readyToInstall(feed, stagedApp: stagedApp, verifiedDMG: verifiedDMG)
    }
  }

  public func activeFeed() -> AppUpdateFeed? {
    switch state {
    case .available(let f), .downloading(let f, _, _), .verifying(let f),
      .readyToInstall(let f, _, _), .installing(let f):
      return f
    case .failed(_, let f):
      return f
    default:
      return nil
    }
  }

  /// Merged release history (remote feed newest first + bundled offline ledger).
  public func mergedHistory() -> [ReleaseHistoryEntry] {
    var remote: [ReleaseHistoryEntry] = []
    if let feed = activeFeed() {
      if let entry = feed.asHistoryEntry() {
        remote.append(entry)
      }
      if let hist = feed.history {
        remote.append(contentsOf: hist)
      }
    }
    return ReleaseNotesLedger.merge(remote: remote, local: bundledHistory)
  }

  /// Versions strictly newer than `currentVersion` when an upgrade spans multiple releases.
  public func pendingUpgradeEntries() -> [ReleaseHistoryEntry] {
    guard activeFeed() != nil else { return [] }
    return mergedHistory().filter {
      AppUpdateVerifier.isNewer(
        remoteVersion: $0.version, remoteBuild: "",
        currentVersion: currentVersion, currentBuild: "")
    }
  }

  public func openAllReleasesPage() {
    if let feed = activeFeed(), let url = URL(string: feed.releaseNotesURL), url.scheme == "https" {
      openReleasePage(url)
      return
    }
    if let fallback = URL(string: "https://github.com/Moore-developers/pax-connect-app/releases") {
      openReleasePage(fallback)
    }
  }

  public func openCurrentReleaseNotes() {
    if let urlString = activeFeed()?.releaseNotesURL, let url = URL(string: urlString),
      url.scheme == "https"
    {
      openReleasePage(url)
    }
  }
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
