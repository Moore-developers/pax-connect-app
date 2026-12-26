import PaxClient

extension RoutesStore {
  public func renameSubscription(
    _ source: SubscriptionSummary, name: String, expectedCatalogRevision: UInt64
  ) async throws -> UInt64 {
    try await performAndWait(.renameSubscription(source, name, expectedCatalogRevision))
    message = "已重命名订阅"
    return expectedCatalogRevision + 1
  }
}
