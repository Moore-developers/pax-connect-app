import AppKit
import Foundation
import Observation
import PaxCore

/// 关于与系统健康页状态：仅在页面可见时驱动 1s 内核直读采样（后台 0 CPU / 0 唤醒）。
@MainActor @Observable
final class AboutStore {
  static let licenses: [(name: String, detail: String, license: String)] = [
    ("sing-box", "about.kernel", "GPL v3"),
    ("domain-list-community", "about.domain_rules", "MIT"),
    ("sing-geodata", "about.geodata_rules", "about.gpl_later"),
    ("GeoLite2 / MaxMind", "about.geographic_data", "about.geolite_terms"),
  ]

  let connection: ConnectionStore?
  let telemetry: TelemetryStore?
  let update: AppUpdateStore?
  let bundle: Bundle
  let version: String
  let build: String
  let bundledDaemon: String
  let kernel: String
  let system: String
  let architecture: String
  let preview: Bool

  private let onTrimCache: (() -> Void)?
  @ObservationIgnored private let sampler = SystemPerformanceSampler()
  @ObservationIgnored private var monitorTask: Task<Void, Never>?
  @ObservationIgnored private var isMonitoring = false

  private(set) var performance: SystemPerformanceSnapshot = .empty
  private(set) var iconCacheBytes: UInt64 = 0
  private(set) var langCacheBytes: UInt64 = 0
  private(set) var urlCacheBytes: UInt64 = 0
  private(set) var cleaningKind: CleanupKind?
  private(set) var lastFreedBytes: UInt64?
  private(set) var lastCleanupKind: CleanupKind?

  enum CleanupKind: Equatable { case iconCache, langCache, urlCache, historyLogs }

  var totalTempCacheBytes: UInt64 { iconCacheBytes &+ langCacheBytes &+ urlCacheBytes }

  init(
    connection: ConnectionStore? = nil, telemetry: TelemetryStore? = nil,
    update: AppUpdateStore? = nil, preview: Bool = false, bundle: Bundle = .main,
    onTrimCache: (() -> Void)? = nil
  ) {
    self.connection = connection
    self.telemetry = telemetry
    self.update = update
    self.preview = preview
    self.bundle = bundle
    self.onTrimCache = onTrimCache
    version =
      bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    bundledDaemon = Self.resource("daemon-version", bundle: bundle)
    kernel = Self.resource("kernel-version", bundle: bundle)
    let os = ProcessInfo.processInfo.operatingSystemVersion
    system = "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    #if arch(arm64)
      architecture = "arm64"
    #else
      architecture = "x86_64"
    #endif
  }

  var connected: Bool { connection?.connection == .connected }
  var sqliteStorage: SQLiteStorageUsage? {
    connected ? telemetry?.history.sqliteStorage : nil
  }

  func runningDaemon(context: PresentationContext) -> String {
    preview
      ? context.text("about.demo")
      : connected
        ? (connection?.daemonVersion ?? context.text("common.unknown"))
        : context.text("about.disconnected")
  }

  /// Starts 1s in-process + on-demand engine sampling ONLY while the About page is visibly shown.
  func startMonitoring() {
    guard !isMonitoring else { return }
    isMonitoring = true
    refreshTempCacheSizes()
    monitorTask?.cancel()
    monitorTask = Task { @MainActor [weak self] in
      while let self, self.isMonitoring, !Task.isCancelled {
        let engineMetrics = await self.telemetry?.queryEngineMetrics()
        guard self.isMonitoring, !Task.isCancelled else { break }
        self.performance = self.sampler.sample(engineMetrics: engineMetrics)
        do {
          try await Task.sleep(for: .seconds(1))
        } catch {
          break
        }
      }
    }
  }

  /// Immediately stops sampling when leaving About or hiding the window (0 CPU / 0 wakeups).
  func stopMonitoring() {
    isMonitoring = false
    monitorTask?.cancel()
    monitorTask = nil
    sampler.releaseThermalReader()
  }

  func refreshTempCacheSizes() {
    let root = Self.cacheRootURL()
    let urlUsage = UInt64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage)
    Task.detached(priority: .utility) {
      let icons = root.map { Self.directorySize(at: $0.appendingPathComponent("ObjectIcons")) } ?? 0
      let langs = root.map { Self.languageCacheSize(in: $0) } ?? 0
      await MainActor.run { [weak self] in
        guard let self else { return }
        self.iconCacheBytes = icons
        self.langCacheBytes = langs
        self.urlCacheBytes = urlUsage
      }
    }
  }

  func cleanIconCache() {
    guard cleaningKind == nil, let root = Self.cacheRootURL() else { return }
    cleaningKind = .iconCache
    let before = iconCacheBytes
    let dir = root.appendingPathComponent("ObjectIcons", isDirectory: true)
    onTrimCache?()
    Task.detached(priority: .userInitiated) {
      Self.removeChildren(in: dir)
      let after = Self.directorySize(at: dir)
      let freed = before > after ? (before - after) : 0
      await MainActor.run { [weak self] in
        guard let self else { return }
        self.iconCacheBytes = after
        self.cleaningKind = nil
        self.lastFreedBytes = freed
        self.lastCleanupKind = .iconCache
      }
    }
  }

  func cleanLanguageCache() {
    guard cleaningKind == nil, let root = Self.cacheRootURL() else { return }
    cleaningKind = .langCache
    let before = langCacheBytes
    Task.detached(priority: .userInitiated) {
      let fm = FileManager.default
      if let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
        for item in items
        where item.lastPathComponent.hasPrefix("lang-")
          && (item.pathExtension == "json" || item.pathExtension == "paxbin")
        {
          try? fm.removeItem(at: item)
        }
      }
      let after = Self.languageCacheSize(in: root)
      let freed = before > after ? (before - after) : 0
      await MainActor.run { [weak self] in
        guard let self else { return }
        self.langCacheBytes = after
        self.cleaningKind = nil
        self.lastFreedBytes = freed
        self.lastCleanupKind = .langCache
      }
    }
  }

  func cleanURLCache() {
    guard cleaningKind == nil else { return }
    let before = urlCacheBytes
    URLCache.shared.removeAllCachedResponses()
    let after = UInt64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage)
    urlCacheBytes = after
    lastFreedBytes = before > after ? (before - after) : 0
    lastCleanupKind = .urlCache
  }

  /// Reuses daemon ClearLogs RPC (clears network logs & reclaims SQLite disk space; keeps traffic stats & AI ledger).
  func clearHistoryLogs() {
    guard cleaningKind == nil, let telemetry else { return }
    cleaningKind = .historyLogs
    let beforeBytes = sqliteStorage?.logsBytes ?? 0
    Task { @MainActor [weak self] in
      let ok = await telemetry.clearLogs()
      guard let self else { return }
      self.cleaningKind = nil
      if ok {
        let afterBytes = self.sqliteStorage?.logsBytes ?? 0
        self.lastFreedBytes = beforeBytes > afterBytes ? (beforeBytes - afterBytes) : beforeBytes
        self.lastCleanupKind = .historyLogs
      }
    }
  }

  func revealDataDirectory() {
    let url = Self.dataDirectoryURL()
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  private static func cacheRootURL() -> URL? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Pax Connect", isDirectory: true)
  }

  private static func dataDirectoryURL() -> URL {
    if let custom = ProcessInfo.processInfo.environment["PAX_DATA_DIR"], !custom.isEmpty {
      return URL(fileURLWithPath: custom, isDirectory: true)
    }
    let appSupport =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser
    return appSupport.appendingPathComponent("Pax Connect", isDirectory: true)
  }

  nonisolated private static func removeChildren(in dir: URL) {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
      return
    }
    for item in items { try? fm.removeItem(at: item) }
  }

  nonisolated private static func languageCacheSize(in root: URL) -> UInt64 {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
    else { return 0 }
    var total: UInt64 = 0
    for item in items
        where item.lastPathComponent.hasPrefix("lang-")
          && (item.pathExtension == "json" || item.pathExtension == "paxbin")
        {
      if let vals = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
        vals.isRegularFile == true, let size = vals.fileSize, size > 0
      {
        total &+= UInt64(size)
      }
    }
    return total
  }

  nonisolated private static func directorySize(at url: URL) -> UInt64 {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(
      at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
      options: [.skipsHiddenFiles])
    else { return 0 }
    var total: UInt64 = 0
    for case let fileURL as URL in enumerator {
      guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
        vals.isRegularFile == true, let size = vals.fileSize, size > 0
      else { continue }
      total &+= UInt64(size)
    }
    return total
  }

  private static func resource(_ name: String, bundle: Bundle) -> String {
    guard let url = bundle.url(forResource: name, withExtension: "txt"),
      let value = try? String(contentsOf: url, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
    else { return "" }
    return value
  }
}
