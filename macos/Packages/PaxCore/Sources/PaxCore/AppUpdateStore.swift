import Foundation
import Observation

/// 自动检查 → 手动点击下载安装的应用更新状态机。
@MainActor @Observable
public final class AppUpdateStore {
  private static let autoCheckKey = "dev.moore.PaxConnect.update.autoCheck"
  private static let lastCheckKey = "dev.moore.PaxConnect.update.lastCheck"
  private static let dismissedPromptKey = "dev.moore.PaxConnect.update.dismissedPromptVersion"
  private static let snoozedVersionKey = "dev.moore.PaxConnect.update.snoozedPromptVersion"
  private static let snoozedUntilKey = "dev.moore.PaxConnect.update.snoozedPromptUntil"
  private static let checkInterval: TimeInterval = 4 * 60 * 60
  private static let activityThrottleInterval: TimeInterval = 15 * 60
  public static let defaultSnoozeInterval: TimeInterval = 24 * 60 * 60

  public private(set) var state: AppUpdateState = .idle

  #if DEBUG
    public func setDemoAvailableFeed(_ feed: AppUpdateFeed) {
      state = .available(feed)
    }
  #endif
  public private(set) var lastCheckedAt: Date?
  public private(set) var dismissedPromptVersion: String?
  public private(set) var snoozedPromptVersion: String?
  public private(set) var snoozedPromptUntil: Date?
  public private(set) var dismissedReadyPromptVersion: String?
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
    @Sendable (AppUpdateFeed, @escaping @Sendable (AppUpdateDownloadProgress) -> Void) async throws
      ->
      AppUpdateStagedArtifacts
  private let installUpdate:
    @MainActor (AppUpdateFeed, AppUpdateStagedArtifacts) async throws -> AppUpdateInstallOutcome
  private let openReleasePage: @MainActor (URL) -> Void
  private let previewEngineUpgrade: @MainActor (AppUpdateFeed) -> EngineUpgradeKind?
  private let installTimeout: Duration
  private var activeTask: Task<Void, Never>?
  private var activeGeneration: UInt64 = 0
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
    installUpdate:
      @escaping @MainActor (AppUpdateFeed, AppUpdateStagedArtifacts) async throws
      -> AppUpdateInstallOutcome,
    openReleasePage: @escaping @MainActor (URL) -> Void = { _ in },
    previewEngineUpgrade: @escaping @MainActor (AppUpdateFeed) -> EngineUpgradeKind? = { _ in nil }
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
    self.previewEngineUpgrade = previewEngineUpgrade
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
    if let snoozed = defaults.string(forKey: Self.snoozedVersionKey), !snoozed.isEmpty {
      let untilTs = defaults.double(forKey: Self.snoozedUntilKey)
      if untilTs > 0 {
        snoozedPromptVersion = snoozed
        snoozedPromptUntil = Date(timeIntervalSince1970: untilTs)
      }
    }
  }

  /// 是否应主动弹出菜单栏更新提示（跳过该版本或处于稍后提醒冷静期内则静默退入 L0 菜单入口）。
  public func shouldPromptForAvailableUpdate() -> AppUpdateFeed? {
    guard case .available(let feed) = state else { return nil }
    guard dismissedPromptVersion != feed.version else { return nil }
    if snoozedPromptVersion == feed.version, let until = snoozedPromptUntil, now() < until {
      return nil
    }
    return feed
  }

  /// 后台下载并校验完成后是否应温和弹出一次「已就绪」胶囊。
  public func shouldPromptForReadyUpdate() -> AppUpdateFeed? {
    guard case .readyToInstall(let feed, _, _) = state else { return nil }
    guard dismissedReadyPromptVersion != feed.version else { return nil }
    return feed
  }

  /// 用户点击「跳过此版本」时持久化记录，本版本不再主动弹出（菜单栏 L0 仍保留入口）。
  public func dismissPrompt(for version: String) {
    dismissedPromptVersion = version
    defaults.set(version, forKey: Self.dismissedPromptKey)
  }

  /// 语义别名：跳过当前发现的版本，直到下次发布新版本再提醒。
  public func skipVersion(_ version: String) {
    dismissPrompt(for: version)
  }

  /// 暂时收起更新提示，在指定时长内（默认 24 小时）不再主动弹出 L1 胶囊。
  public func snoozePrompt(
    for version: String, duration: TimeInterval = AppUpdateStore.defaultSnoozeInterval
  ) {
    let until = now().addingTimeInterval(max(60, duration))
    snoozedPromptVersion = version
    snoozedPromptUntil = until
    defaults.set(version, forKey: Self.snoozedVersionKey)
    defaults.set(until.timeIntervalSince1970, forKey: Self.snoozedUntilKey)
  }

  /// 标记本版本的「已就绪」胶囊已被用户查看或关闭，避免重复弹出。
  public func dismissReadyPrompt(for version: String) {
    dismissedReadyPromptVersion = version
  }

  /// 预判目标版本对本机后台引擎（pax-engine）的升级影响，供 L2 预检条提前告知用户。
  public func engineUpgradePreview(for feed: AppUpdateFeed) -> EngineUpgradeKind? {
    previewEngineUpgrade(feed)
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
    activeGeneration &+= 1
    let gen = activeGeneration
    activeTask = Task { [weak self] in
      guard let self else { return }
      defer { if self.activeGeneration == gen { self.activeTask = nil } }
      do {
        let feed = try await self.fetchFeed()
        guard self.activeGeneration == gen else { return }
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
        guard self.activeGeneration == gen else { return }
        if !silent {
          self.state = .failed("about.update.error_check")
        }
      }
    }
  }

  /// 用户手动点击「下载更新」后才开始下载与强校验；支持失败后直接重试。
  public func downloadAvailableUpdate() {
    guard activeTask == nil else { return }
    let feed: AppUpdateFeed
    switch state {
    case .available(let f): feed = f
    case .failed(_, let f?): feed = f
    default: return
    }
    dismissedReadyPromptVersion = nil
    activeGeneration &+= 1
    let gen = activeGeneration
    state = .downloading(
      feed, progress: 0,
      telemetry: AppUpdateDownloadProgress(fraction: 0, bytesWritten: 0, totalBytes: feed.size))
    activeTask = Task { [weak self] in
      guard let self else { return }
      defer { if self.activeGeneration == gen { self.activeTask = nil } }
      do {
        let staged = try await self.downloadAndVerify(feed) { [weak self] update in
          Task { @MainActor [weak self] in
            guard let self, self.activeGeneration == gen else { return }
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
        guard self.activeGeneration == gen, !Task.isCancelled else { return }
        self.state = .readyToInstall(
          feed, stagedApp: staged.stagedApp, verifiedDMG: staged.verifiedDMG)
      } catch is CancellationError {
        guard self.activeGeneration == gen else { return }
        self.state = .available(feed)
      } catch let urlError as URLError where urlError.code == .cancelled {
        guard self.activeGeneration == gen else { return }
        self.state = .available(feed)
      } catch let err as AppUpdateError {
        guard self.activeGeneration == gen else { return }
        self.state = .failed(err.messageKey, feed: feed)
      } catch {
        guard self.activeGeneration == gen else { return }
        self.state = .failed("about.update.error_download", feed: feed)
      }
    }
  }

  /// 取消进行中的更新包下载，立即恢复为待下载状态。
  public func cancelDownload() {
    guard case .downloading(let feed, _, _) = state else { return }
    activeGeneration &+= 1
    activeTask?.cancel()
    activeTask = nil
    state = .available(feed)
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

  /// Versions strictly newer than `currentVersion` and no newer than the target feed version.
  public func pendingUpgradeEntries() -> [ReleaseHistoryEntry] {
    guard let target = activeFeed() else { return [] }
    return mergedHistory().filter { entry in
      let newerThanCurrent = AppUpdateVerifier.isNewer(
        remoteVersion: entry.version, remoteBuild: "",
        currentVersion: currentVersion, currentBuild: "")
      let newerThanTarget = AppUpdateVerifier.isNewer(
        remoteVersion: entry.version, remoteBuild: "",
        currentVersion: target.version, currentBuild: "")
      return newerThanCurrent && !newerThanTarget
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
