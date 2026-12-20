import Foundation
import PaxClient

extension TelemetryStore {
  func acceptDashboardDigest(_ next: DashboardDigest) {
    if let cur = dashboardDigest {
      if cur.dayKey == next.dayKey {
        if cur.hydrated && !next.hydrated { return }
        if next.epoch < cur.epoch && cur.hydrated == next.hydrated { return }
      }
      if cur == next { return }
    }
    dashboardDigest = next
  }

  func acceptLogsDigest(_ next: LogsDigest) {
    if let cur = logsDigest {
      let sameGeneration =
        cur.logDeletionGeneration == next.logDeletionGeneration
        && cur.summaryGeneration == next.summaryGeneration
        && cur.journalGeneration == next.journalGeneration
      if sameGeneration {
        if cur.hydrated && !next.hydrated { return }
        if next.epoch < cur.epoch && cur.hydrated == next.hydrated { return }
      }
      if cur == next { return }
    }
    logsDigest = next
  }

  /// Stage-0 cold boot announces an empty zero `HistoryState` while Stage-1 opens DBs.
  /// Adopting the first zero -> real transition silently prevents a false full-DB wipe storm.
  func isInitialHistoryHydration(_ next: HistoryState) -> Bool {
    history.summaryGeneration.isEmpty
      && history.journalGeneration.isEmpty
      && history.logsRevision == 0
      && history.logDeletionGeneration == 0
      && (!next.summaryGeneration.isEmpty || !next.journalGeneration.isEmpty || next.logsRevision > 0)
  }

  /// Per-domain refresh signals for `PaxRefresh`, combining Watch revisions with
  /// OS-level `kqueue` WAL/JSON file updates (`PaxStorageWatcher`).
  public var signals: [RefreshDomain: RefreshSignal] {
    let w = PaxStorageWatcher.shared
    return [
      .logs: .init(
        version: history.logsRevision &+ w.logsVersion, generation: invalidationGeneration),
      .traffic: .init(
        version: history.trafficRevision &+ w.trafficVersion,
        generation: trafficInvalidationGeneration),
      .trafficData: .init(
        version: history.trafficRevision &+ w.trafficVersion,
        generation: trafficDataInvalidationGeneration),
      .routeHistory: .init(version: history.routeHistoryRevision &+ w.routesVersion),
      .aiUsage: .init(
        version: (aiUsage?.revision ?? 0) &+ w.aiUsageVersion,
        generation: aiUsage?.generation ?? 0),
      .aiSessionCatalog: .init(version: (aiUsage?.catalogRevision ?? 0) &+ w.aiUsageVersion),
    ]
  }
}
