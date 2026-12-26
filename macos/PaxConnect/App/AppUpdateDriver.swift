import AppKit
import CryptoKit
import Darwin
import Foundation
import PaxCore
import Security

/// 执行更新清单拉取、DMG 下载与四重校验，以及安全停机后的原子替换/回滚。
@MainActor
final class AppUpdateDriver {
  static let defaultEdgeFeedURL = "https://paxproxy.org/releases/stable.json"
  static let defaultPrimaryFeedURL =
    "https://github.com/Moore-developers/pax-connect-app/releases/latest/download/stable.json"

  private actor FeedETagCache {
    private var entries: [URL: (etag: String, feed: AppUpdateFeed)] = [:]
    func etag(for url: URL) -> String? { entries[url]?.etag }
    func feed(for url: URL) -> AppUpdateFeed? { entries[url]?.feed }
    func store(url: URL, etag: String?, feed: AppUpdateFeed) {
      if let etag, !etag.isEmpty {
        entries[url] = (etag, feed)
      }
    }
  }

  let connection: ConnectionStore
  let language: () -> PresentationContext
  let prepareForExit: (_ keepBackgroundEngine: Bool) async -> Void
  private let feedURLs: [URL]
  private let publicKeyBase64: String
  private let etagCache = FeedETagCache()
  private var backgroundScheduler: NSBackgroundActivityScheduler?

  init(
    connection: ConnectionStore,
    language: @escaping () -> PresentationContext,
    prepareForExit: @escaping (_ keepBackgroundEngine: Bool) async -> Void = { _ in },
    bundle: Bundle = .main
  ) {
    self.connection = connection
    self.language = language
    self.prepareForExit = prepareForExit
    var urls: [URL] = []
    if let configured = bundle.object(forInfoDictionaryKey: "PaxUpdateFeedURL") as? String,
      let url = URL(string: configured), url.scheme == "https"
    {
      urls.append(url)
    }
    if let edge = URL(string: Self.defaultEdgeFeedURL), !urls.contains(edge) {
      urls.append(edge)
    }
    if let fallback = URL(string: Self.defaultPrimaryFeedURL), !urls.contains(fallback) {
      urls.append(fallback)
    }
    feedURLs = urls
    publicKeyBase64 =
      (bundle.object(forInfoDictionaryKey: "PaxUpdatePublicKey") as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  func makeStore() -> AppUpdateStore {
    if ProcessInfo.processInfo.environment["PAX_UPDATE_DEMO_PROGRESS"] == "1" {
      return makeProgressDemoStore()
    }
    let version =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    let urls = feedURLs
    let pubKey = publicKeyBase64
    let cache = etagCache
    let store = AppUpdateStore(
      currentVersion: version, currentBuild: build,
      fetchFeed: { try await Self.fetchFeed(urls: urls, cache: cache) },
      downloadAndVerify: { feed, onProgress in
        try await Self.downloadAndVerify(feed: feed, publicKeyBase64: pubKey, onProgress: onProgress)
      },
      installUpdate: { feed, artifacts in
        try await self.performInstall(feed: feed, artifacts: artifacts)
      },
      openReleasePage: { url in NSWorkspace.shared.open(url) },
      previewEngineUpgrade: { feed in Self.previewEngineUpgrade(for: feed) })
    // 1. Cold-launch check (2s delay); no dedicated polling Task.
    Task { [weak store] in
      try? await Task.sleep(for: .seconds(2))
      store?.checkIfDue()
    }
    // 2. OS-coalesced background check via NSBackgroundActivityScheduler (zero dedicated wakeups).
    let scheduler = NSBackgroundActivityScheduler(identifier: "dev.moore.PaxConnect.updateCheck")
    scheduler.repeats = true
    scheduler.interval = 4 * 3600
    scheduler.tolerance = 3600
    scheduler.qualityOfService = .utility
    scheduler.schedule { [weak store] completion in
      Task { @MainActor in
        store?.checkIfDue()
        completion(.finished)
      }
    }
    backgroundScheduler = scheduler
    // 3. Activity triggers: app activation & system wake (throttled >= 15 min).
    NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak store] _ in
      Task { @MainActor in store?.checkOnActivityIfDue() }
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak store] _ in
      Task { @MainActor in store?.checkOnActivityIfDue() }
    }
    return store
  }

  private func makeProgressDemoStore() -> AppUpdateStore {
    let total: Int64 = 22_235_823
    let feed = AppUpdateFeed(
      version: "1.8.2", build: "1690", singboxVersion: "v1.14.8",
      downloadURL: "https://github.com/Moore-developers/pax-connect-app/releases/download/v1.8.2/PaxConnect-1.8.2-arm64.dmg",
      releaseNotesURL: "https://github.com/Moore-developers/pax-connect-app/releases/tag/v1.8.2",
      sha256: String(repeating: "a", count: 64), size: total,
      publishedAt: "2026-12-12T23:59:00Z",
      headline: "发版后菜单栏即时提醒更新，点击 120fps 浮层一键直装",
      headlineEn: "Instant menu-bar update alerts with a 120fps adaptive install popover",
      highlights: [
        ReleaseHighlightItem(
          title: "菜单栏正下方即时更新提醒",
          detail: "新版本发布后通过边缘轻量检测快速下发，不抢焦点即可第一时间知道有哪些新好处。"),
        ReleaseHighlightItem(
          title: "120fps 自适应更新确认浮层",
          detail: "点击提示条原地展开更新要点，浮层随内容自动适配尺寸，支持「稍后提醒」或「立即更新」。"),
        ReleaseHighlightItem(
          title: "浮层内直看实时进度与网速",
          detail: "点击「立即更新」无需跳转页面，浮层内直接以 120fps 渐变横条展示进度与网速，完成后秒级重启。"),
      ],
      highlightsEn: [
        ReleaseHighlightItem(
          title: "Instant Menu-Bar Update Banner",
          detail: "Lightweight edge ETag checks notify you right below the menu bar without stealing focus."),
        ReleaseHighlightItem(
          title: "120fps Content-Adaptive Confirmation Popover",
          detail: "Click the banner to review formal, plain-language highlights in a smoothly sized popover."),
        ReleaseHighlightItem(
          title: "In-Place Live Progress & 1-Second Restart",
          detail: "Update directly inside the popover with a 120fps gradient progress bar and seamless restart."),
      ])
    let demoDefaults =
      UserDefaults(suiteName: "dev.moore.PaxConnect.demo.update.\(UUID().uuidString)") ?? .standard
    let store = AppUpdateStore(
      currentVersion: "1.8.1", currentBuild: "1685", defaults: demoDefaults,
      fetchFeed: { feed },
      downloadAndVerify: { feed, onProgress in
        let steps = 60
        for step in 1...steps {
          try await Task.sleep(for: .milliseconds(90))
          let frac = min(0.99, Double(step) / Double(steps))
          let written = Int64(Double(total) * frac)
          let speed = 3_600_000.0 + sin(Double(step) * 0.35) * 900_000.0
          onProgress(
            AppUpdateDownloadProgress(
              fraction: frac, bytesWritten: written, totalBytes: total, bytesPerSecond: speed))
        }
        onProgress(AppUpdateDownloadProgress(fraction: 1.0, bytesWritten: total, totalBytes: total))
        try await Task.sleep(for: .milliseconds(1200))
        return AppUpdateStagedArtifacts(
          stagedApp: nil, verifiedDMG: URL(fileURLWithPath: "/tmp/PaxConnect-1.8.1-arm64.dmg"))
      },
      installUpdate: { _, _ in .cancelled },
      openReleasePage: { url in NSWorkspace.shared.open(url) },
      previewEngineUpgrade: { _ in .upToDate })
    Task { @MainActor [weak store] in
      try? await Task.sleep(for: .milliseconds(400))
      store?.checkNow()
    }
    return store
  }

  nonisolated private static func fetchFeed(
    urls: [URL], cache: FeedETagCache
  ) async throws -> AppUpdateFeed {
    // Use a short-lived ephemeral session so menu-bar-only mode does not keep URLSession.shared's
    // CFNetwork/TLS pools and Cache.db/httpstorages.sqlite dirty pages resident.
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 20
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }

    var lastError: Error = AppUpdateError.invalidFeed
    for url in urls {
      var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
      request.setValue("PaxConnect-Updater/1", forHTTPHeaderField: "User-Agent")
      if let etag = await cache.etag(for: url) {
        request.setValue(etag, forHTTPHeaderField: "If-None-Match")
      }
      do {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
          lastError = AppUpdateError.invalidFeed
          continue
        }
        if http.statusCode == 304, let cached = await cache.feed(for: url) {
          return cached
        }
        guard (200..<300).contains(http.statusCode) else {
          lastError = AppUpdateError.invalidFeed
          continue
        }
        let decoded = try JSONDecoder().decode(AppUpdateFeed.self, from: data)
        let etag = http.value(forHTTPHeaderField: "ETag")
        await cache.store(url: url, etag: etag, feed: decoded)
        return decoded
      } catch {
        lastError = error
      }
    }
    throw lastError
  }

  private static func previewEngineUpgrade(for feed: AppUpdateFeed) -> EngineUpgradeKind? {
    guard EngineDaemonInstaller.isLaunchDaemonInstalled,
      let fp = feed.engineFingerprint, !fp.isEmpty,
      let proto = feed.engineProtocol, proto > 0
    else {
      return nil
    }
    let installed = EngineDaemonInstaller.readBinaryIdentity(at: EngineDaemonInstaller.helperPath)
    return EngineCompatibility.evaluate(
      installed: installed,
      target: EngineIdentity(fingerprint: fp, protocolVersion: proto))
  }

  nonisolated private static func downloadAndVerify(
    feed: AppUpdateFeed, publicKeyBase64: String,
    onProgress: @escaping @Sendable (AppUpdateDownloadProgress) -> Void
  ) async throws -> AppUpdateStagedArtifacts {
    if !publicKeyBase64.isEmpty {
      guard AppUpdateVerifier.verifySignature(feed: feed, publicKeyBase64: publicKeyBase64) else {
        throw AppUpdateError.signatureInvalid
      }
    }
    guard let url = URL(string: feed.downloadURL), url.scheme == "https" else {
      throw AppUpdateError.invalidFeed
    }
    let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
      .appendingPathComponent("dev.moore.PaxConnect/updates/\(feed.version)-\(feed.build)", isDirectory: true)
    try? FileManager.default.removeItem(at: cacheRoot)
    try FileManager.default.createDirectory(
      at: cacheRoot, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let dmgURL = cacheRoot.appendingPathComponent("PaxConnect-\(feed.version)-arm64.dmg")
    do {
      try await AppUpdateDownloader.download(
        from: url, to: dmgURL, expectedSize: feed.size, onProgress: onProgress)
    } catch {
      try? FileManager.default.removeItem(at: cacheRoot)
      throw error
    }
    try Task.checkCancellation()
    onProgress(AppUpdateDownloadProgress(fraction: 1.0, bytesWritten: feed.size, totalBytes: feed.size))

    guard
      try AppUpdateVerifier.verifyFileDigest(
        fileURL: dmgURL, expectedSHA256: feed.sha256, expectedSize: feed.size)
    else {
      try? FileManager.default.removeItem(at: dmgURL)
      throw AppUpdateError.digestMismatch
    }
    let stagedApp = try stageAndVerifyBundle(fromDMG: dmgURL, into: cacheRoot)
    return AppUpdateStagedArtifacts(stagedApp: stagedApp, verifiedDMG: dmgURL)
  }

  nonisolated private static func stageAndVerifyBundle(fromDMG dmgURL: URL, into cacheRoot: URL)
    throws -> URL
  {
    let mountPoint = cacheRoot.appendingPathComponent("mnt", isDirectory: true)
    try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
    let attach = Process()
    attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    attach.arguments = [
      "attach", "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", mountPoint.path, dmgURL.path,
    ]
    attach.standardOutput = FileHandle.nullDevice
    attach.standardError = FileHandle.nullDevice
    try attach.run()
    attach.waitUntilExit()
    guard attach.terminationStatus == 0 else { throw AppUpdateError.bundleInvalid }
    defer {
      let detach = Process()
      detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
      detach.arguments = ["detach", "-quiet", mountPoint.path]
      detach.standardOutput = FileHandle.nullDevice
      detach.standardError = FileHandle.nullDevice
      try? detach.run()
      detach.waitUntilExit()
    }
    let mountedApp = mountPoint.appendingPathComponent("PaxConnect.app")
    guard verifyBundleIntegrity(at: mountedApp) else { throw AppUpdateError.bundleInvalid }
    let stagedApp = cacheRoot.appendingPathComponent("PaxConnect.app")
    try? FileManager.default.removeItem(at: stagedApp)
    try FileManager.default.copyItem(at: mountedApp, to: stagedApp)
    return stagedApp
  }

  nonisolated private static func verifyBundleIntegrity(at bundleURL: URL) -> Bool {
    DaemonInstaller.verifyStagedBundle(at: bundleURL)
  }
}
