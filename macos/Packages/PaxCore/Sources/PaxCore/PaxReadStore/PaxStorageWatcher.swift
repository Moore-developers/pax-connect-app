import Darwin
import Foundation
import Observation

/// Unified OS-level (`kqueue` VNODE) file change watcher for all persisted local stores
/// (`traffic.db-wal`, `logs.db-wal`, `ai_usage.db-wal`, `routes*.json`).
///
/// Decouples Swift read-only views from `pax-connectd` Watch revisions: any Go single-writer
/// WAL commit wakes the corresponding `@Observable` domain version with ~2 µs `stat()` gating,
/// automatic inode re-attach across WAL checkpoints/atomic renames, and per-domain throttling.
@MainActor @Observable
public final class PaxStorageWatcher {
  public static let shared = PaxStorageWatcher()

  public enum Domain: CaseIterable, Sendable {
    case traffic
    case logs
    case aiUsage
    case routes

    var minInterval: TimeInterval {
      switch self {
      case .traffic: 1.5
      case .logs: 1.0
      case .aiUsage: 1.5
      case .routes: 0.5
      }
    }
  }

  public private(set) var trafficVersion: UInt64 = 0
  public private(set) var logsVersion: UInt64 = 0
  public private(set) var aiUsageVersion: UInt64 = 0
  public private(set) var routesVersion: UInt64 = 0

  private struct FileStamp: Equatable {
    let ino: ino_t
    let size: off_t
    let mtimeSec: Int
    let mtimeNsec: Int

    static func read(_ path: String) -> FileStamp? {
      var st = stat()
      guard stat(path, &st) == 0 else { return nil }
      return FileStamp(
        ino: st.st_ino,
        size: st.st_size,
        mtimeSec: st.st_mtimespec.tv_sec,
        mtimeNsec: st.st_mtimespec.tv_nsec
      )
    }
  }

  private struct DomainStamp: Equatable {
    let primary: FileStamp?
    let secondary: FileStamp?
    let tertiary: FileStamp?

    init(primary: FileStamp?, secondary: FileStamp?, tertiary: FileStamp? = nil) {
      self.primary = primary
      self.secondary = secondary
      self.tertiary = tertiary
    }
  }

  @ObservationIgnored private let rootURL: URL?
  @ObservationIgnored private let queue = DispatchQueue(
    label: "dev.moore.pax.storage-watcher", qos: .utility)
  @ObservationIgnored private var sources: [String: DispatchSourceFileSystemObject] = [:]
  @ObservationIgnored private var stamps: [Domain: DomainStamp] = [:]
  @ObservationIgnored private var lastFiredAt: [Domain: Date] = [:]
  @ObservationIgnored private var pendingTimers: [Domain: Task<Void, Never>] = [:]
  @ObservationIgnored private var started = false
  @ObservationIgnored private var paused = false
  @ObservationIgnored private var enginePushActive = false

  /// Consumes a 16-byte `StoreCommitted` frame pushed directly by `pax-engine` over
  /// `engine.sock` (Stage 3). On first engine push, closes all OS `kqueue` file descriptors
  /// so WAL commits drive UI refreshes with zero file-system stat() overhead.
  public func notifyStoreCommitted(mask: UInt32) {
    if !enginePushActive {
      enginePushActive = true
      for src in sources.values { src.cancel() }
      sources.removeAll()
    }
    guard !paused else { return }
    if (mask & (1 << 0)) != 0 { scheduleBump(.traffic) }
    if (mask & (1 << 1)) != 0 { scheduleBump(.logs) }
    if (mask & (1 << 2)) != 0 { scheduleBump(.aiUsage) }
    if (mask & (1 << 3)) != 0 { scheduleBump(.routes) }
  }

  /// Restores OS `kqueue` watchers when `pax-engine` disconnects or stops pushing
  /// `StoreCommitted` frames, and checks current file stamps if visible.
  public func resumeFileWatchesIfNeeded() {
    guard started, enginePushActive, let root = rootURL else { return }
    enginePushActive = false
    if !paused {
      attachFileWatches(root: root)
      pollNow()
    }
  }

  /// Directly signals a domain version bump after a local short-lived writer (such as
  /// `pax-ai-helper`) commits to disk, independent of `pax-engine` push frames.
  public func notifyLocalCommit(_ domain: Domain) {
    if let root = rootURL {
      stamps[domain] = captureStamp(for: domain, root: root)
    }
    guard !paused else { return }
    scheduleBump(domain)
  }

  public init(rootURL: URL? = PaxDataDirectory.rootURL()) {
    self.rootURL = rootURL
  }

  /// Starts OS-level `kqueue` VNODE monitoring for all local SQLite WAL & JSON data files.
  public func start() {
    guard !started, let root = rootURL else { return }
    started = true
    enginePushActive = false
    for domain in Domain.allCases {
      stamps[domain] = captureStamp(for: domain, root: root)
    }
    attachFileWatches(root: root)
  }

  private func attachFileWatches(root: URL) {
    for src in sources.values { src.cancel() }
    sources.removeAll()
    let historyDir = root.appendingPathComponent("history", isDirectory: true)
    watchDirectory(root.path, domains: [.aiUsage, .routes])
    watchDirectory(historyDir.path, domains: [.traffic, .logs])
    watchFile(
      historyDir.appendingPathComponent("traffic.db-wal").path, domain: .traffic)
    watchFile(
      historyDir.appendingPathComponent("logs.db-wal").path, domain: .logs)
    watchFile(
      root.appendingPathComponent("ai_usage.db-wal").path, domain: .aiUsage)
    watchFile(
      root.appendingPathComponent("routes.json").path, domain: .routes)
    watchFile(
      root.appendingPathComponent("route-measurements.json").path, domain: .routes)
    watchFile(
      root.appendingPathComponent("route-history.json").path, domain: .routes)
  }

  public func stop() {
    started = false
    enginePushActive = false
    for task in pendingTimers.values { task.cancel() }
    pendingTimers.removeAll()
    for src in sources.values { src.cancel() }
    sources.removeAll()
  }

  /// Suspends dispatching when the main window is hidden, closing any fallback kqueue FDs;
  /// re-attaches fallback watches (if engine push is inactive) and catches up on resume.
  public func setPaused(_ value: Bool) {
    guard paused != value else { return }
    paused = value
    if paused {
      for task in pendingTimers.values { task.cancel() }
      pendingTimers.removeAll()
      for src in sources.values { src.cancel() }
      sources.removeAll()
    } else if started {
      if !enginePushActive, let root = rootURL {
        attachFileWatches(root: root)
      }
      pollNow()
    }
  }

  /// Forces an immediate ~2 µs `stat()` check across all domains.
  public func pollNow() {
    guard let root = rootURL else { return }
    for domain in Domain.allCases {
      checkDomain(domain, root: root)
    }
  }

  private func watchDirectory(_ path: String, domains: [Domain]) {
    guard
      let src = Self.makeDirectorySource(
        path: path, queue: queue,
        onEvent: { [weak self] in
          Task { @MainActor [weak self] in
            guard let self, self.started, !self.paused, let root = self.rootURL else { return }
            for d in domains {
              self.checkDomain(d, root: root)
              self.ensureWALFileWatch(d, root: root)
            }
          }
        })
    else { return }
    sources["dir:" + path] = src
    src.resume()
  }

  private func watchFile(_ path: String, domain: Domain) {
    let key = "file:" + path
    if let existing = sources.removeValue(forKey: key) {
      existing.cancel()
    }
    guard
      let src = Self.makeFileSource(
        path: path, queue: queue,
        onEvent: { [weak self] needsReopen in
          Task { @MainActor [weak self] in
            guard let self, self.started, let root = self.rootURL else { return }
            if needsReopen {
              self.watchFile(path, domain: domain)
            }
            guard !self.paused else { return }
            self.checkDomain(domain, root: root)
          }
        })
    else { return }
    sources[key] = src
    src.resume()
  }

  private nonisolated static func makeDirectorySource(
    path: String,
    queue: DispatchQueue,
    onEvent: @escaping @Sendable () -> Void
  ) -> DispatchSourceFileSystemObject? {
    let fd = open(path, O_EVTONLY)
    guard fd >= 0 else { return nil }
    let src = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd,
      eventMask: [.write, .extend, .rename, .attrib],
      queue: queue
    )
    src.setEventHandler(handler: onEvent)
    src.setCancelHandler { close(fd) }
    return src
  }

  private nonisolated static func makeFileSource(
    path: String,
    queue: DispatchQueue,
    onEvent: @escaping @Sendable (Bool) -> Void
  ) -> DispatchSourceFileSystemObject? {
    let fd = open(path, O_EVTONLY)
    guard fd >= 0 else { return nil }
    let src = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd,
      eventMask: [.write, .extend, .delete, .rename, .attrib],
      queue: queue
    )
    src.setEventHandler { [weak src] in
      let flags = src?.data ?? []
      onEvent(flags.contains(.delete) || flags.contains(.rename))
    }
    src.setCancelHandler { close(fd) }
    return src
  }

  private func ensureWALFileWatch(_ domain: Domain, root: URL) {
    let path: String
    switch domain {
    case .traffic:
      path = root.appendingPathComponent("history/traffic.db-wal").path
    case .logs:
      path = root.appendingPathComponent("history/logs.db-wal").path
    case .aiUsage:
      path = root.appendingPathComponent("ai_usage.db-wal").path
    case .routes:
      for name in ["routes.json", "route-measurements.json", "route-history.json"] {
        let p = root.appendingPathComponent(name).path
        let key = "file:" + p
        if sources[key] == nil, Darwin.access(p, F_OK) == 0 {
          watchFile(p, domain: .routes)
        }
      }
      return
    }
    let key = "file:" + path
    if sources[key] == nil, Darwin.access(path, F_OK) == 0 {
      watchFile(path, domain: domain)
    }
  }

  private func captureStamp(for domain: Domain, root: URL) -> DomainStamp {
    switch domain {
    case .traffic:
      let hist = root.appendingPathComponent("history", isDirectory: true)
      return DomainStamp(
        primary: FileStamp.read(hist.appendingPathComponent("traffic.db-wal").path),
        secondary: FileStamp.read(hist.appendingPathComponent("traffic.db").path)
      )
    case .logs:
      let hist = root.appendingPathComponent("history", isDirectory: true)
      return DomainStamp(
        primary: FileStamp.read(hist.appendingPathComponent("logs.db-wal").path),
        secondary: FileStamp.read(hist.appendingPathComponent("logs.db").path)
      )
    case .aiUsage:
      return DomainStamp(
        primary: FileStamp.read(root.appendingPathComponent("ai_usage.db-wal").path),
        secondary: FileStamp.read(root.appendingPathComponent("ai_usage.db").path)
      )
    case .routes:
      return DomainStamp(
        primary: FileStamp.read(root.appendingPathComponent("routes.json").path),
        secondary: FileStamp.read(root.appendingPathComponent("route-measurements.json").path),
        tertiary: FileStamp.read(root.appendingPathComponent("route-history.json").path)
      )
    }
  }

  private func checkDomain(_ domain: Domain, root: URL) {
    let current = captureStamp(for: domain, root: root)
    guard stamps[domain] != current else { return }
    stamps[domain] = current
    scheduleBump(domain)
  }

  private func scheduleBump(_ domain: Domain) {
    let now = Date()
    let minGap = domain.minInterval
    if let last = lastFiredAt[domain] {
      let elapsed = now.timeIntervalSince(last)
      if elapsed < minGap {
        guard pendingTimers[domain] == nil else { return }
        let wait = minGap - elapsed
        pendingTimers[domain] = Task { [weak self] in
          try? await Task.sleep(for: .seconds(wait))
          guard let self, !Task.isCancelled, self.started, !self.paused else { return }
          self.pendingTimers[domain] = nil
          self.bump(domain)
        }
        return
      }
    }
    pendingTimers[domain]?.cancel()
    pendingTimers[domain] = nil
    bump(domain)
  }

  private func bump(_ domain: Domain) {
    lastFiredAt[domain] = Date()
    switch domain {
    case .traffic: trafficVersion &+= 1
    case .logs: logsVersion &+= 1
    case .aiUsage: aiUsageVersion &+= 1
    case .routes: routesVersion &+= 1
    }
  }
}
