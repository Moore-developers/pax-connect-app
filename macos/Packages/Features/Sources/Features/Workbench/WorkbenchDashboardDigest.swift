import Foundation
import PaxCore
import PaxUI

extension RoutingWorkbenchStore {
  func applyDigestOrScheduleLive() {
    if let digest = telemetry?.dashboardDigest, digest.hydrated,
      search.isEmpty, period == .day
    {
      applyDashboardDigest(digest)
    } else if autoScheduleLive && !tabCacheState.lastSwitchFreshHit {
      scheduleLive(force: true)
    }
  }

  /// Stateless push-first hydration from daemon's in-memory `DashboardDigest` (or `dashboard.snap`).
  /// Populates all 3 dimensions (`应用 / 域名 / 系统`) in O(1) with 0 SQLite / QueryTraffic RPCs.
  func applyDashboardDigest(_ digest: DashboardDigest) {
    guard search.isEmpty, period == .day, !livePaginated else { return }
    let asOf = digest.asOf.timeIntervalSince1970 > 0 ? digest.asOf : Date()
    let day = Calendar.current.startOfDay(for: asOf)
    let isWarm = !(telemetry?.connected == true && digest.hydrated)
    let history = telemetry?.history ?? HistoryState()
    let trafficRev = telemetry?.history.trafficRevision ?? 0
    let logsRev = telemetry?.history.logsRevision ?? 0
    let invGen = telemetry?.trafficInvalidationGeneration ?? 0
    let sessGen = telemetry?.sessionGeneration ?? 0
    let delGen = telemetry?.history.logDeletionGeneration ?? 0

    let dims: [(Dimension, [PaxCore.TrafficRow], UInt64)] = [
      (.application, digest.topApplications, digest.totalApplications),
      (.domain, digest.topDomains, digest.totalDomains),
      (.system, digest.topSystems, digest.totalSystems),
    ]

    for (dim, rows, totalCount) in dims {
      let page = makeDigestPage(
        dimension: dim, rows: rows, totalCount: totalCount, digest: digest,
        direction: .all, asOf: asOf, from: day, history: history)
      let key = currentTrafficTabCacheKey(dimension: dim, direction: .all, period: .day, search: "")
      let snap = TrafficTabSnapshot(
        key: key,
        page: page,
        trafficRevision: trafficRev,
        logsRevision: logsRev,
        invalidationGeneration: invGen,
        sessionGeneration: sessGen,
        day: day,
        isDiskWarm: isWarm,
        diskDeletionGeneration: delGen)
      tabCacheState.cache[key] = snap
      tabCacheState.publishToShared(telemetry: telemetry, key: key, snapshot: snap)
    }

    let activeRows: [PaxCore.TrafficRow]
    let activeTotal: UInt64
    switch dimension {
    case .application:
      activeRows = digest.topApplications
      activeTotal = digest.totalApplications
    case .domain:
      activeRows = digest.topDomains
      activeTotal = digest.totalDomains
    case .system:
      activeRows = digest.topSystems
      activeTotal = digest.totalSystems
    case .anomaly:
      return
    }
    var activePage = makeDigestPage(
      dimension: dimension, rows: activeRows, totalCount: activeTotal, digest: digest,
      direction: direction, asOf: asOf, from: day, history: history)
    if direction != .all {
      let key = currentTrafficTabCacheKey(
        dimension: dimension, direction: direction, period: .day, search: "")
      let snap = TrafficTabSnapshot(
        key: key,
        page: activePage,
        trafficRevision: trafficRev,
        logsRevision: logsRev,
        invalidationGeneration: invGen,
        sessionGeneration: sessGen,
        day: day,
        isDiskWarm: isWarm,
        diskDeletionGeneration: delGen)
      tabCacheState.cache[key] = snap
    }

    // Preserve row order when user is selecting/scrolling (liveFrozen) so rows never jump under cursor.
    if liveFrozen && !livePage.items.isEmpty {
      let byID = Dictionary(uniqueKeysWithValues: activePage.items.map { ($0.id, $0) })
      activePage.items = livePage.items.map { byID[$0.id] ?? $0 }
    }

    digestBackedActive = true
    warmDiskSnapshotActive = isWarm
    warmDiskDeletionGeneration = delGen
    liveError = ""
    liveLoading = false
    if livePage.items != activePage.items || livePage.window != activePage.window
      || livePage.totalRows != activePage.totalRows
      || livePage.unknownSource != activePage.unknownSource
      || livePage.dnsSummary != activePage.dnsSummary
    {
      livePage = activePage
    }
  }

  private func makeDigestPage(
    dimension: Dimension, rows: [PaxCore.TrafficRow], totalCount: UInt64, digest: DashboardDigest,
    direction: Direction, asOf: Date, from: Date, history: HistoryState
  ) -> TrafficPage {
    let filtered: [PaxCore.TrafficRow]
    switch direction {
    case .all:
      filtered = rows
    case .proxy:
      filtered = rows.filter { row in
        row.direction == "proxy" || row.exits.contains { $0.direction == "proxy" }
      }
    case .direct:
      filtered = rows.filter { row in
        row.direction == "direct" || row.exits.contains { $0.direction == "direct" }
      }
    default:
      filtered = rows
    }
    var page = TrafficPage()
    page.window = "today"
    page.asOf = asOf
    page.from = from
    page.items = Array(filtered.prefix(livePageLimit))
    let effectiveTotal = direction == .all ? max(totalCount, UInt64(filtered.count)) : UInt64(filtered.count)
    page.totalRows = effectiveTotal
    // Non-empty sentinel enables "Load More" on frame 0; loadMoreLive expands via QueryTraffic (TrafficCube RAM).
    if effectiveTotal > UInt64(page.items.count) {
      page.nextCursor = "digest-more"
    }
    if dimension == .application {
      page.unknownSource = digest.unknownSource
      page.systemUpload = digest.systemUpload
      page.systemDownload = digest.systemDownload
      page.otherProcessUpload = digest.otherProcessUpload
      page.otherProcessDownload = digest.otherProcessDownload
      page.otherProcessConnections = digest.otherProcessConnections
    } else if dimension == .system {
      page.dnsSummary = digest.dnsSummary
    }
    page.history = history
    for row in filtered {
      page.upload &+= row.upload
      page.download &+= row.download
      page.connections &+= row.connections
    }
    return page
  }
}

extension WorkbenchDashboardViewController {
  /// Single unidirectional push-first entry point for Dashboard traffic table, recent changes,
  /// and monthly totals. Runs on frame 0 from `dashboard.snap` and on every Watch `DashboardDigest`.
  func applyDashboardDigest(_ digest: DashboardDigest) {
    analysisStore.applyDashboardDigest(digest)
    // `analysisStore.applyDashboardDigest` updates `@Observable` `livePage`, which
    // triggers `observeRegion("analysis")` → `presentAnalysis()` once on the next tick.
    // Avoid synchronous double-rendering of the analysis table in the same frame.

    if !digest.recentOperations.isEmpty || !digest.recentProblems.isEmpty || digest.hydrated {
      live.operations = digest.recentOperations
      live.problems = digest.recentProblems
      live.operationsLoaded = true
      live.problemsLoaded = true
      live.operationsFailed = false
      live.problemsFailed = false
      live.activityInvalidation = telemetry?.invalidationGeneration
      live.activityHistory = telemetry?.history
      applyActivity()
    }

    if digest.monthKnown {
      let snap = liveConnection?.todayTraffic
      live.monthTotals = (
        digest.asOf.timeIntervalSince1970 > 0 ? digest.asOf : Date(),
        digest.monthUploadBytes,
        digest.monthDownloadBytes,
        digest.monthProxiedBytes,
        digest.monthDirectBytes,
        digest.monthBlockedCount,
        snap?.uploadBytes ?? 0,
        snap?.downloadBytes ?? 0,
        snap?.proxiedBytes ?? 0,
        snap?.directBytes ?? 0,
        snap?.blockedCount ?? 0
      )
    }

    if digest.monthKnown || digest.todayKnown {
      applyTraffic()
      if digest.todayKnown,
        live.lastDigestActiveConnections != digest.activeConnections,
        let routes = liveRoutes, let connection = liveConnection
      {
        live.lastDigestActiveConnections = digest.activeConnections
        let running = connection.status == .protected || connection.status == .degraded
        applyRoute(routes: routes, connection: connection, running: running)
      }
    }
  }

  /// Combines `TodayTraffic` with 250ms `DashboardDigest` (and frame-0 `dashboard.snap`) so the
  /// Today Traffic card renders in 0.1ms on cold boot and ticks at 250ms without SQLite polling.
  func effectiveTodaySnapshot() -> TrafficSnapshot? {
    let base = liveConnection?.connection == .connected ? liveConnection?.todayTraffic : nil
    guard let digest = telemetry?.dashboardDigest, digest.todayKnown else { return base }
    var merged =
      base
      ?? TrafficSnapshot(
        uploadBytes: 0, downloadBytes: 0, proxiedBytes: 0, directBytes: 0, unclassifiedBytes: 0,
        activeConnections: 0)
    let digestTotal = digest.todayUploadBytes &+ digest.todayDownloadBytes
    let baseTotal = merged.uploadBytes &+ merged.downloadBytes
    if base == nil || digestTotal >= baseTotal {
      merged.uploadBytes = max(merged.uploadBytes, digest.todayUploadBytes)
      merged.downloadBytes = max(merged.downloadBytes, digest.todayDownloadBytes)
      merged.proxiedBytes = max(merged.proxiedBytes, digest.todayProxiedBytes)
      merged.directBytes = max(merged.directBytes, digest.todayDirectBytes)
      merged.blockedCount = max(merged.blockedCount, digest.todayBlockedCount)
      if digest.asOf.timeIntervalSince1970 > 0 { merged.asOf = digest.asOf }
    }
    merged.activeConnections = max(merged.activeConnections, UInt64(digest.activeConnections))
    merged.activeConnectionsKnown = merged.activeConnectionsKnown || digest.hydrated
    return merged
  }
}
