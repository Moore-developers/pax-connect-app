import Foundation
import PaxClient

public struct AutoFailoverNotice: Sendable, Equatable, Identifiable {
  public let id: String
  public let fromRouteID: String
  public let fromRouteName: String
  public let toRouteID: String
  public let toRouteName: String
  public let cause: String
  public let latencyMS: UInt32
  public let exhausted: Bool
  public let at: Date

  public init(
    id: String, fromRouteID: String, fromRouteName: String,
    toRouteID: String, toRouteName: String, cause: String,
    latencyMS: UInt32, exhausted: Bool, at: Date
  ) {
    self.id = id
    self.fromRouteID = fromRouteID
    self.fromRouteName = fromRouteName
    self.toRouteID = toRouteID
    self.toRouteName = toRouteName
    self.cause = cause
    self.latencyMS = latencyMS
    self.exhausted = exhausted
    self.at = at
  }
}

extension ConnectionStore {
  public func dismissFailoverNotice() {
    latestFailoverNotice = nil
  }

  #if DEBUG
    public func injectDebugFailoverNotice(_ notice: AutoFailoverNotice) {
      latestFailoverNotice = notice
    }
  #endif

  func captureFailoverNotice(_ result: OperationResult) {
    let opID = result.operationID
    if opID.hasPrefix("auto-failover|") {
      let parts = opID.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard parts.count >= 5 else { return }
      let fromID = parts[1]
      let toID = parts[2]
      let cause = parts[3]
      let ms = UInt32(parts[4]) ?? 0
      let fromName = routesStore?.routes.first(where: { $0.id == fromID })?.name ?? fromID
      let toName = routesStore?.routes.first(where: { $0.id == toID })?.name ?? toID
      latestFailoverNotice = AutoFailoverNotice(
        id: opID, fromRouteID: fromID, fromRouteName: fromName,
        toRouteID: toID, toRouteName: toName, cause: cause, latencyMS: ms,
        exhausted: false, at: Date())
    } else if opID.hasPrefix("auto-failover-exhausted|") {
      let parts = opID.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard parts.count >= 3 else { return }
      let fromID = parts[1]
      let cause = parts[2]
      let fromName = routesStore?.routes.first(where: { $0.id == fromID })?.name ?? fromID
      latestFailoverNotice = AutoFailoverNotice(
        id: opID, fromRouteID: fromID, fromRouteName: fromName,
        toRouteID: "", toRouteName: "", cause: cause, latencyMS: 0,
        exhausted: true, at: Date())
    }
  }
}
