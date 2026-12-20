import Foundation
import Observation
import PaxClient

/// Reactive per-route today usage & dual-layer latency monitor driven by OS `kqueue`
/// (`PaxStorageWatcher.trafficVersion` + `routesVersion`), direct SQLite WAL / JSON reads,
/// and Channel A (`pax-engine -> PaxLiveHub`) 1Hz per-route byte deltas.
@MainActor @Observable
public final class RouteUsageMonitor {
  public private(set) var overview: RouteUsagePage?
  public private(set) var error: String?
  public private(set) var connected = false
  public private(set) var autoLatencyRevision: UInt64 = 0
  @ObservationIgnored private var summaryByID: [String: RouteUsageSummary] = [:]
  @ObservationIgnored private var realLatencyByID: [String: (ms: UInt64, at: Date)] = [:]
  @ObservationIgnored private var autoLatencyByID: [String: PaxRoutesReadStore.AutoLatencySample] = [:]
  @ObservationIgnored private var routeIDByTag: [String: String] = [:]
  @ObservationIgnored private var pageVisible = true
  @ObservationIgnored private var lastRefreshAt: Date?
  @ObservationIgnored private var lastWatchedTrafficVersion: UInt64 = 0
  @ObservationIgnored private var lastWatchedRoutesVersion: UInt64 = 0
  @ObservationIgnored private var primaryAnchor: PaxLiveCounterAnchor?
  @ObservationIgnored private var routeAnchors: [String: PaxLiveCounterAnchor] = [:]
  @ObservationIgnored private var lastAnchorDay: Date?
  @ObservationIgnored private var watching = false
  private let query: (@Sendable (String, String) async throws -> RouteUsagePage)?
  private let directReader: PaxTrafficReadStore?
  private let routesReader: PaxRoutesReadStore?
  private let watcher: PaxStorageWatcher
  private var task: Task<Void, Never>?
  private var generation: UInt64 = 0
  private var reading = false

  public init(
    query: (@Sendable (String, String) async throws -> RouteUsagePage)?,
    directReader: PaxTrafficReadStore? = nil,
    routesReader: PaxRoutesReadStore? = nil,
    watcher: PaxStorageWatcher = .shared
  ) {
    self.query = query
    self.directReader = directReader
    self.routesReader = routesReader ?? (directReader != nil ? .shared : nil)
    self.watcher = watcher
  }
  isolated deinit { task?.cancel() }

  public func setConnected(_ value: Bool) {
    guard connected != value else { return }
    connected = value
    generation &+= 1
    task?.cancel()
    task = nil
    reading = false
    if !value {
      summaryByID.removeAll(keepingCapacity: false)
      realLatencyByID.removeAll(keepingCapacity: false)
      lastRefreshAt = nil
      primaryAnchor = nil
      routeAnchors.removeAll(keepingCapacity: false)
      lastAnchorDay = nil
      watching = false
      return
    }
    reloadLocalRouteMetadata()
    startReactiveRefreshIfNeeded()
  }

  /// Controls visibility of the Routes page: pauses WAL tracking when hidden, catches up on appear.
  public func setPageVisible(_ visible: Bool) {
    guard pageVisible != visible else { return }
    pageVisible = visible
    if !visible {
      task?.cancel()
      task = nil
      watching = false
      return
    }
    reloadLocalRouteMetadata()
    startReactiveRefreshIfNeeded()
  }

  private func reloadLocalRouteMetadata() {
    guard let routesReader else { return }
    routeIDByTag = routesReader.loadRuntimeTagMap()
    let latestAuto = routesReader.loadLatestAutoLatencies()
    if latestAuto != autoLatencyByID {
      autoLatencyByID = latestAuto
      autoLatencyRevision &+= 1
    }
  }

  private func startReactiveRefreshIfNeeded() {
    guard connected, pageVisible else { return }
    scheduleRefresh()
    if !watching {
      watching = true
      observeStorageChanges()
    }
  }

  private func observeStorageChanges() {
    guard connected, pageVisible, watching else {
      watching = false
      return
    }
    withObservationTracking {
      let trafficVer = watcher.trafficVersion
      if trafficVer != lastWatchedTrafficVersion {
        lastWatchedTrafficVersion = trafficVer
        scheduleRefresh()
      }
      let routesVer = watcher.routesVersion
      if routesVer != lastWatchedRoutesVersion {
        lastWatchedRoutesVersion = routesVer
        reloadLocalRouteMetadata()
      }
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observeStorageChanges()
      }
    }
  }

  private func scheduleRefresh() {
    guard connected, pageVisible, !reading else { return }
    task?.cancel()
    task = Task { [weak self] in
      await self?.refresh()
    }
  }

  public func refresh() async {
    guard connected, !reading else { return }
    let current = generation
    reading = true
    defer { if current == generation { reading = false } }
    // Channel B: direct read-only SQLite WAL query (1–2 ms, 0 RPC, 0 polling).
    if let directReader, let snap = await directReader.queryRouteRealtimeSnapshot() {
      guard !Task.isCancelled, connected, current == generation else { return }
      let day = Calendar.current.startOfDay(for: snap.page.from ?? Date())
      if lastAnchorDay != day {
        lastAnchorDay = day
        primaryAnchor = nil
        routeAnchors.removeAll(keepingCapacity: true)
      }
      summaryByID = Dictionary(
        snap.page.routes.map { ($0.routeID, $0) }, uniquingKeysWith: { _, latest in latest })
      realLatencyByID = snap.realLatencyByRouteID
      overview = snap.page
      lastRefreshAt = Date()
      error = nil
      return
    }
    guard let query else { return }
    do {
      let value = try await query("", "today")
      guard !Task.isCancelled, connected, current == generation else { return }
      if let failure = value.error { throw RoutesStore.DocumentSaveError.rejected(failure) }
      summaryByID = Dictionary(
        value.routes.map { ($0.routeID, $0) }, uniquingKeysWith: { _, latest in latest })
      overview = value
      lastRefreshAt = Date()
      error = nil

    } catch {
      guard !Task.isCancelled, connected, current == generation else { return }
      self.error = ProductErrorPresentation.display(error)
    }
  }

  private func captureRouteCountersByRouteID(hub: PaxLiveHub) -> [String: (up: UInt64, down: UInt64)] {
    guard hub.connected && hub.tickRevision > 0 && !hub.routeCountersByTag.isEmpty else { return [:] }
    if routeIDByTag.isEmpty { reloadLocalRouteMetadata() }
    var out: [String: (up: UInt64, down: UInt64)] = [:]
    for (tag, counter) in hub.routeCountersByTag {
      let routeID = routeIDByTag[tag] ?? tag
      if var prev = out[routeID] {
        prev.up &+= counter.up
        prev.down &+= counter.down
        out[routeID] = prev
      } else {
        out[routeID] = counter
      }
    }
    return out
  }

  public func summary(_ id: String) -> RouteUsageSummary? {
    guard overview != nil, connected, error == nil else { return nil }
    return summaryByID[id] ?? .init(routeID: id)
  }

  /// Combines today's SQLite WAL total with Channel A (`pax-engine -> PaxLiveHub`) 1Hz per-route
  /// byte deltas across BOTH the primary route and all active rule-matched routes.
  public func liveSummary(
    for id: String, proxyRunning: Bool, isPrimary: Bool
  ) -> RouteUsageSummary? {
    guard var base = summary(id) else { return nil }
    guard proxyRunning else { return base }
    let hub = PaxLiveHub.shared
    _ = hub.tickRevision
    guard hub.connected && hub.tickRevision > 0 else { return base }

    let currentByRoute = captureRouteCountersByRouteID(hub: hub)
    if let cur = currentByRoute[id] {
      var anchor =
        routeAnchors[id]
        ?? PaxLiveCounterAnchor(
          dbUp: base.todayUpload, dbDown: base.todayDownload, hubUp: cur.up, hubDown: cur.down)
      let projected = anchor.project(
        dbUp: base.todayUpload, dbDown: base.todayDownload, hubUp: cur.up, hubDown: cur.down)
      routeAnchors[id] = anchor
      base.todayUpload = projected.up
      base.todayDownload = projected.down
      return base
    }
    // Fallback when running against an older engine without per-route tick map: primary only.
    if currentByRoute.isEmpty && isPrimary {
      var anchor =
        primaryAnchor
        ?? PaxLiveCounterAnchor(
          dbUp: base.todayUpload, dbDown: base.todayDownload,
          hubUp: hub.cumulativeUpload, hubDown: hub.cumulativeDownload)
      let projected = anchor.project(
        dbUp: base.todayUpload, dbDown: base.todayDownload,
        hubUp: hub.cumulativeUpload, hubDown: hub.cumulativeDownload)
      primaryAnchor = anchor
      base.todayUpload = projected.up
      base.todayDownload = projected.down
    }
    return base
  }

  /// Compatibility overload for primary-route delta callers.
  public func liveSummary(for id: String, activeRunning: Bool) -> RouteUsageSummary? {
    liveSummary(for: id, proxyRunning: activeRunning, isPrimary: activeRunning)
  }

  /// Returns newest `https204-median-v3` background auto-probe latency for `id` (primary or
  /// active rule-matched route) matching the route's current config version and physical network.
  public func latestAutoLatency(
    for id: String, configRevision: UInt64, network: String
  ) -> PaxRoutesReadStore.AutoLatencySample? {
    _ = autoLatencyRevision
    guard let sample = autoLatencyByID[id] else { return nil }
    if configRevision > 0 && sample.configRevision > 0 && sample.configRevision != configRevision {
      return nil
    }
    if !network.isEmpty && !sample.network.isEmpty && sample.network != network {
      return nil
    }
    return sample
  }

  /// Returns the latest observed real-connection response latency (ms) from `traffic_5m`
  /// if the route carried traffic within `maxAge` (default 10 minutes).
  public func recentRealLatency(
    for id: String, maxAge: TimeInterval = 600, now: Date = Date()
  ) -> UInt64? {
    _ = overview
    guard let sample = realLatencyByID[id], sample.ms > 0,
      now.timeIntervalSince(sample.at) <= maxAge
    else { return nil }
    return sample.ms
  }

  public func breakdown(_ id: String) async throws -> RouteUsagePage {
    guard connected, let query else { throw RoutesStore.DocumentSaveError.unavailable }
    let current = generation
    let value = try await query(id, "today")
    guard !Task.isCancelled, connected, current == generation else { throw CancellationError() }
    if let failure = value.error { throw RoutesStore.DocumentSaveError.rejected(failure) }
    return value
  }
}
