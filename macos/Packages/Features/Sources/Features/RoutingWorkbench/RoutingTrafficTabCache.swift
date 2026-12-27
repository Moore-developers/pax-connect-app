import Foundation
import PaxCore

@MainActor
final class TrafficTabCacheState {
  /// 同一个 TelemetryStore 下，网络概览与流量监控共享今日读缓存，消除数据错位与重复 RPC。
  private static var sharedCaches: [ObjectIdentifier: [RoutingWorkbenchStore.TrafficTabCacheKey: RoutingWorkbenchStore.TrafficTabSnapshot]] = [:]

  var cache: [RoutingWorkbenchStore.TrafficTabCacheKey: RoutingWorkbenchStore.TrafficTabSnapshot] = [:]
  var prefetchTask: Task<Void, Never>?
  var lastSwitchFreshHit = false
  var warmDiskActive = false
  var warmDiskDeletionGeneration: UInt64 = 0
  var digestBacked = false

  func syncFromShared(telemetry: TelemetryStore?) {
    guard let telemetry else { return }
    if let shared = Self.sharedCaches[ObjectIdentifier(telemetry)] {
      for (k, v) in shared {
        if cache[k] == nil || (!v.isDiskWarm && cache[k]?.isDiskWarm == true)
          || v.trafficRevision > (cache[k]?.trafficRevision ?? 0)
        {
          cache[k] = v
        }
      }
    }
  }

  func publishToShared(
    telemetry: TelemetryStore?,
    key: RoutingWorkbenchStore.TrafficTabCacheKey,
    snapshot: RoutingWorkbenchStore.TrafficTabSnapshot
  ) {
    guard let telemetry else { return }
    let id = ObjectIdentifier(telemetry)
    var bucket = Self.sharedCaches[id] ?? [:]
    if bucket.count >= 24 { bucket.removeAll(keepingCapacity: true) }
    bucket[key] = snapshot
    Self.sharedCaches[id] = bucket
  }

  func clearShared(telemetry: TelemetryStore?) {
    guard let telemetry else { return }
    Self.sharedCaches.removeValue(forKey: ObjectIdentifier(telemetry))
  }

  static func clearAllSharedCaches() {
    sharedCaches.removeAll(keepingCapacity: false)
  }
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
    let isDiskWarm: Bool
    let diskDeletionGeneration: UInt64
  }

  var warmDiskSnapshotActive: Bool {
    get { tabCacheState.warmDiskActive }
    set { tabCacheState.warmDiskActive = newValue }
  }
  var warmDiskDeletionGeneration: UInt64 {
    get { tabCacheState.warmDiskDeletionGeneration }
    set { tabCacheState.warmDiskDeletionGeneration = newValue }
  }
  var digestBackedActive: Bool {
    get { tabCacheState.digestBacked }
    set { tabCacheState.digestBacked = newValue }
  }

  func computeLiveDataInvalid(
    dayChanged: Bool, dataGen: UInt64, session: UInt64
  ) -> Bool {
    if dayChanged { return true }
    if digestBackedActive { return false }
    if warmDiskSnapshotActive {
      guard let t = telemetry else { return false }
      if t.connected && t.history.logDeletionGeneration != warmDiskDeletionGeneration {
        let todayStartMs = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 * 1000)
        let safePrefixPrune =
          t.history.logRemovalBeforeMs > 0 && t.history.logRemovalBeforeMs <= todayStartMs
        if !safePrefixPrune { return true }
      }
      // 冷启动 Watch 尚未连接时 dataGen 初值为 0；Watch 首帧同步基准代数不应误杀 80μs 预烘焙热快照，
      // 仅当热快照建于已知非零代数且后续真正发生清理/删除失效时才作废。
      return dataGen > 0 && t.trafficDataInvalidationGeneration != dataGen
    }
    return telemetry.map {
      $0.trafficDataInvalidationGeneration != dataGen || ($0.connected && $0.sessionGeneration != session)
    } ?? false
  }

  /// 冷启动同步直读本地 `history/traffic.db`（2–4 ms，0 RPC，在 loadView 前就位），
  /// 彻底消灭冷启动空帧闪白；其余维度在后台静默预热。
  func seedFromDiskWarmSnapshot() {
    guard let telemetry else { return }
    tabCacheState.syncFromShared(telemetry: telemetry)
    if restoreTrafficTabSnapshot(for: currentTrafficTabCacheKey()).hit {
      return
    }
    let today = Calendar.current.startOfDay(for: Date())
    let invGen = telemetry.trafficInvalidationGeneration
    let sessGen = telemetry.sessionGeneration
    let delGen = telemetry.history.logDeletionGeneration
    let curDim = dimension
    var filter = TrafficFilter()
    filter.window = "today"
    filter.dimension = curDim.wireName
    filter.direction = ["all", "proxy", "direct"][direction.rawValue]
    filter.limit = UInt32(max(livePageLimit, 15))
    if let page = PaxTrafficReadStore.shared.queryTrafficPageSync(
      filter: filter, history: telemetry.history),
      !page.items.isEmpty
    {
      let key = currentTrafficTabCacheKey()
      let snap = TrafficTabSnapshot(
        key: key,
        page: page,
        trafficRevision: telemetry.history.trafficRevision,
        logsRevision: telemetry.history.logsRevision,
        invalidationGeneration: invGen,
        sessionGeneration: sessGen,
        day: today,
        isDiskWarm: false,
        diskDeletionGeneration: delGen)
      tabCacheState.cache[key] = snap
      tabCacheState.publishToShared(telemetry: telemetry, key: key, snapshot: snap)
      livePage = page
      warmDiskSnapshotActive = false
      liveLoading = false
    }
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
    let snap = TrafficTabSnapshot(
      key: key,
      page: livePage,
      trafficRevision: telemetry.history.trafficRevision,
      logsRevision: telemetry.history.logsRevision,
      invalidationGeneration: telemetry.trafficInvalidationGeneration,
      sessionGeneration: telemetry.sessionGeneration,
      day: day,
      isDiskWarm: false,
      diskDeletionGeneration: telemetry.history.logDeletionGeneration)
    tabCacheState.cache[key] = snap
    tabCacheState.publishToShared(telemetry: telemetry, key: key, snapshot: snap)
  }

  /// Restores a cached tab snapshot in <1ms (0 white flash, 0 cell teardown).
  /// Returns `(hit, fresh)`.
  func restoreTrafficTabSnapshot(for key: TrafficTabCacheKey) -> (hit: Bool, fresh: Bool) {
    tabCacheState.syncFromShared(telemetry: telemetry)
    guard let telemetry, let snap = tabCacheState.cache[key] else { return (false, false) }
    let today = Calendar.current.startOfDay(for: Date())
    if snap.isDiskWarm {
      let todayStartMs = Int64(today.timeIntervalSince1970 * 1000)
      let safePrefixPrune =
        telemetry.history.logRemovalBeforeMs > 0
        && telemetry.history.logRemovalBeforeMs <= todayStartMs
      guard snap.day == today,
        !telemetry.connected || telemetry.history.logDeletionGeneration == snap.diskDeletionGeneration
          || safePrefixPrune
      else {
        tabCacheState.cache.removeValue(forKey: key)
        return (false, false)
      }
      livePage = snap.page
      warmDiskSnapshotActive = true
      warmDiskDeletionGeneration = snap.diskDeletionGeneration
      liveError = ""
      liveLoading = false
      // 磁盘热快照立即可见，返回 fresh=false 让后台静默触发一次实时 SWR 对账刷新。
      return (true, false)
    }
    guard snap.invalidationGeneration == telemetry.trafficInvalidationGeneration,
      snap.sessionGeneration == telemetry.sessionGeneration,
      (key.period != .day || snap.day == today)
    else {
      tabCacheState.cache.removeValue(forKey: key)
      return (false, false)
    }
    livePage = snap.page
    warmDiskSnapshotActive = false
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
    tabCacheState.clearShared(telemetry: telemetry)
    warmDiskSnapshotActive = false
    digestBackedActive = false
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
        filter.dimension = dim.wireName
        filter.direction = ["all", "proxy", "direct"][dir.rawValue]
        filter.window = per.window
        filter.search = ""
        filter.groupApplications = dim == .application
        guard let page = try? await self.fetchTraffic(filter, force: false) else { continue }
        guard !Task.isCancelled, telemetry.sessionGeneration == session,
          telemetry.trafficInvalidationGeneration == invalidation
        else { return }
        let key = self.currentTrafficTabCacheKey(
          dimension: dim, direction: dir, period: per, search: "")
        let snap = TrafficTabSnapshot(
          key: key,
          page: page,
          trafficRevision: telemetry.history.trafficRevision,
          logsRevision: telemetry.history.logsRevision,
          invalidationGeneration: invalidation,
          sessionGeneration: session,
          day: day,
          isDiskWarm: false,
          diskDeletionGeneration: telemetry.history.logDeletionGeneration)
        self.tabCacheState.cache[key] = snap
        self.tabCacheState.publishToShared(telemetry: telemetry, key: key, snapshot: snap)
      }
    }
  }
}
