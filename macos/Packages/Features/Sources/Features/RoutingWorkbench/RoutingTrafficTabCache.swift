import Foundation
import PaxCore

@MainActor
final class TrafficTabCacheState {
  var cache: [RoutingWorkbenchStore.TrafficTabCacheKey: RoutingWorkbenchStore.TrafficTabSnapshot] = [:]
  var prefetchTask: Task<Void, Never>?
  var lastSwitchFreshHit = false
}

extension RoutingWorkbenchStore {
  struct TrafficTabCacheKey: Hashable {
    let dimension: Dimension
    let direction: Direction
    let period: Period
    let search: String
  }

  struct TrafficTabSnapshot {
    let key: TrafficTabCacheKey
    let page: TrafficPage
    let trafficRevision: UInt64
    let logsRevision: UInt64
    let invalidationGeneration: UInt64
    let sessionGeneration: UInt64
    let day: Date
  }

  func currentTrafficTabCacheKey(
    dimension: Dimension? = nil, direction: Direction? = nil, period: Period? = nil,
    search: String? = nil
  ) -> TrafficTabCacheKey {
    TrafficTabCacheKey(
      dimension: dimension ?? self.dimension,
      direction: direction ?? self.direction,
      period: period ?? self.period,
      search: search ?? self.search)
  }

  func saveCurrentTrafficTabSnapshot() {
    guard let telemetry, !liveNeedsRead, !livePaginated, !livePage.items.isEmpty else { return }
    let key = currentTrafficTabCacheKey()
    let day = Calendar.current.startOfDay(for: Date())
    if tabCacheState.cache.count >= 24 { tabCacheState.cache.removeAll(keepingCapacity: true) }
    tabCacheState.cache[key] = TrafficTabSnapshot(
      key: key,
      page: livePage,
      trafficRevision: telemetry.history.trafficRevision,
      logsRevision: telemetry.history.logsRevision,
      invalidationGeneration: telemetry.trafficInvalidationGeneration,
      sessionGeneration: telemetry.sessionGeneration,
      day: day)
  }

  /// Restores a cached tab snapshot in <1ms (0 white flash, 0 cell teardown).
  /// Returns `(hit, fresh)`.
  func restoreTrafficTabSnapshot(for key: TrafficTabCacheKey) -> (hit: Bool, fresh: Bool) {
    guard let telemetry, let snap = tabCacheState.cache[key] else { return (false, false) }
    let today = Calendar.current.startOfDay(for: Date())
    guard snap.invalidationGeneration == telemetry.trafficInvalidationGeneration,
      snap.sessionGeneration == telemetry.sessionGeneration,
      (key.period != .day || snap.day == today)
    else {
      tabCacheState.cache.removeValue(forKey: key)
      return (false, false)
    }
    livePage = snap.page
    liveError = ""
    liveLoading = false
    let fresh =
      snap.trafficRevision == telemetry.history.trafficRevision
      && snap.logsRevision == telemetry.history.logsRevision
    return (true, fresh)
  }

  func switchTrafficScope(_ mutate: () -> Void) {
    saveCurrentTrafficTabSnapshot()
    mutate()
    let restored = restoreTrafficTabSnapshot(for: currentTrafficTabCacheKey())
    tabCacheState.lastSwitchFreshHit = restored.hit && restored.fresh
    if !restored.hit { liveLoading = true }
  }

  func clearTrafficTabCache() {
    tabCacheState.prefetchTask?.cancel()
    tabCacheState.prefetchTask = nil
    tabCacheState.cache.removeAll()
  }

  /// Quietly prefetches the sibling dimensions (.application / .domain / .system) in the
  /// background so switching tabs hits `tabCacheState` in <1ms with zero RPC wait.
  func schedulePrefetchOtherTrafficTabs() {
    guard let telemetry, telemetry.trafficAvailable, search.isEmpty, !livePaginated else { return }
    let currentDim = dimension
    let dir = direction
    let per = period
    let limit = UInt32(livePageLimit)
    let session = telemetry.sessionGeneration
    let invalidation = telemetry.trafficInvalidationGeneration
    let day = Calendar.current.startOfDay(for: Date())
    let siblings = Dimension.allCases.filter { $0 != currentDim }
    let missing = siblings.filter { dim in
      let key = currentTrafficTabCacheKey(dimension: dim, direction: dir, period: per, search: "")
      guard let snap = tabCacheState.cache[key] else { return true }
      return snap.invalidationGeneration != invalidation
        || snap.sessionGeneration != session
        || snap.trafficRevision != telemetry.history.trafficRevision
        || snap.logsRevision != telemetry.history.logsRevision
        || (per == .day && snap.day != day)
    }
    guard !missing.isEmpty else { return }
    tabCacheState.prefetchTask?.cancel()
    tabCacheState.prefetchTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled, let self, let telemetry = self.telemetry else { return }
      for dim in missing {
        guard !Task.isCancelled, telemetry.connected,
          telemetry.sessionGeneration == session,
          telemetry.trafficInvalidationGeneration == invalidation
        else { return }
        var filter = TrafficFilter()
        filter.limit = limit
        filter.dimension = ["application", "domain", "system"][dim.rawValue]
        filter.direction = ["all", "proxy", "direct"][dir.rawValue]
        filter.window = per.window
        filter.search = ""
        filter.groupApplications = dim == .application
        guard let page = try? await telemetry.traffic(filter, force: false) else { continue }
        guard !Task.isCancelled, telemetry.sessionGeneration == session,
          telemetry.trafficInvalidationGeneration == invalidation
        else { return }
        let key = self.currentTrafficTabCacheKey(
          dimension: dim, direction: dir, period: per, search: "")
        self.tabCacheState.cache[key] = TrafficTabSnapshot(
          key: key,
          page: page,
          trafficRevision: telemetry.history.trafficRevision,
          logsRevision: telemetry.history.logsRevision,
          invalidationGeneration: invalidation,
          sessionGeneration: session,
          day: day)
      }
    }
  }
}
