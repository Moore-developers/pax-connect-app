import Foundation
import PaxProto

extension DaemonConnection {
  public func renameSubscription(
    _ source: SubscriptionSummary, name: String, catalogRevision: UInt64
  ) async throws -> String {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).renameSubscription(
        .with {
          $0.subscriptionID = source.id
          $0.name = name
          $0.expectedSourceRevision = source.revision
          $0.expectedCatalogRevision = catalogRevision
          $0.clientID = self.clientID
          $0.requestID = UUID().uuidString
        })
      return ack.operationID
    }
  }
}
