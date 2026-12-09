import Foundation
import PaxClient

extension RoutesStore {
  static func filteredMeasurementProgress(
    snapshot: DaemonSnapshot, poolSupported: Bool
  ) -> [String: RouteMeasurementProgress] {
    guard poolSupported, !snapshot.routeMeasurementProgress.isEmpty else { return [:] }
    let testingSet = Set(snapshot.testingRouteIDs)
    let nextByID = Dictionary(
      snapshot.routes.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    let egressNet = snapshot.physicalEgress?.network ?? ""
    return Dictionary(
      uniqueKeysWithValues: snapshot.routeMeasurementProgress.filter { progress in
        testingSet.contains(progress.routeID)
          && nextByID[progress.routeID]?.configRevision == progress.testedConfigRevision
          && (egressNet.isEmpty || progress.network.isEmpty || progress.network == egressNet)
      }.map { ($0.routeID, $0) })
  }

  static func didMeasurementAdvance(previous: [NodeProfile], next: [NodeProfile]) -> Bool {
    guard !previous.isEmpty, !next.isEmpty else { return false }
    let prevByID = Dictionary(
      previous.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    return next.contains { item in
      guard let old = prevByID[item.id] else { return false }
      return (item.testSummary != nil && old.testSummary != item.testSummary)
        || (item.exitSummary != nil && old.exitSummary != item.exitSummary)
        || (item.downloadSummary != nil && old.downloadSummary != item.downloadSummary)
    }
  }
}
