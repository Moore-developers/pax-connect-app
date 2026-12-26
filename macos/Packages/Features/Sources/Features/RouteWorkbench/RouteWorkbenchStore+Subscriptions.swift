import Foundation
import PaxCore

extension RouteWorkbenchStore {
  var canRenameSubscriptions: Bool {
    routes?.canWrite == true && connectionStore?.serviceUpdating == false
      && routes?.capabilities.contains("subscriptions.rename") == true
  }

  static func validatedSubscriptionName(_ value: String, existing: Set<String>) throws -> String {
    let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.unicodeScalars.count <= 64, name.utf8.count <= 128,
      name != "全部", !existing.contains(name),
      name.rangeOfCharacter(from: .controlCharacters) == nil
    else {
      throw EditError(code: "model_copy.f7e7f0ae6a")
    }
    return name
  }

  func renameSubscriptionGroup(_ id: String, name: String, expectedRevision: UInt64) async throws
    -> UInt64
  {
    guard let routes,
      let source = routes.subscriptions.first(where: { "subscription:" + $0.id == id })
    else { throw EditError(code: "model_copy.f75ac3b4d3") }
    let others = Set(routes.subscriptions.filter { $0.id != source.id }.map(\.name))
    let validated = try Self.validatedSubscriptionName(name, existing: others)
    return try await routes.renameSubscription(
      source, name: validated, expectedCatalogRevision: expectedRevision)
  }
}
