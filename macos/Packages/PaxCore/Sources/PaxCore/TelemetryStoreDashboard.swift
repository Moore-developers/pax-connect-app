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
}
