import Foundation
import PaxClient

public struct RecentImportBatch: Equatable, Sendable {
  public let id: UUID
  public let routeIDs: [String]
  public let protocols: [String]
  public let skippedDuplicates: Int
  public let failedCount: Int
  public let sourceName: String
  public let importedAt: Date

  public init(
    id: UUID = UUID(), routeIDs: [String], protocols: [String],
    skippedDuplicates: Int = 0, failedCount: Int = 0,
    sourceName: String = "", importedAt: Date = Date()
  ) {
    self.id = id
    self.routeIDs = routeIDs
    self.protocols = protocols
    self.skippedDuplicates = skippedDuplicates
    self.failedCount = failedCount
    self.sourceName = sourceName
    self.importedAt = importedAt
  }
}

extension RoutesStore {
  @discardableResult public func saveDocument(_ edit: RouteEdit) async throws -> RouteSaveResult? {
    try await performAndWait(.save(edit)).routeSave
  }

  public func clearRecentImport() { recentImport = nil }

  /// Wait briefly when a short background operation (e.g. automatic rule-pack update)
  /// temporarily holds `pendingID`, rather than immediately rejecting a user import/delete.
  private func waitUntilWritable(timeout: Duration = .seconds(15)) async throws {
    guard connected else { throw DocumentSaveError.unavailable }
    guard !canWrite else { return }
    let generation = sessionGeneration
    let deadline = ContinuousClock.now + timeout
    while !canWrite {
      guard connected && generation == sessionGeneration else {
        throw DocumentSaveError.unavailable
      }
      try Task.checkCancellation()
      if ContinuousClock.now >= deadline {
        throw DocumentSaveError.unavailable
      }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  private func recordImportBatch(preview: RoutesPreview, beforeIDs: Set<String>) {
    let added = routes.filter { !beforeIDs.contains($0.id) && !$0.hidden }
    guard !added.isEmpty else { return }
    let protos = Array(Set(added.map { $0.protocolName.uppercased() })).sorted()
    recentImport = RecentImportBatch(
      routeIDs: added.map(\.id),
      protocols: protos,
      skippedDuplicates: preview.items.filter(\.duplicate).count,
      failedCount: preview.items.filter { !$0.errorCode.isEmpty }.count,
      sourceName: preview.sourceName
    )
  }

  public func confirmImport(_ preview: RoutesPreview, items: [String]) async throws {
    guard !items.isEmpty else {
      throw DocumentSaveError.rejected(ProductError(code: "empty_import_selection"))
    }
    try await waitUntilWritable()
    let beforeIDs = Set(routes.map(\.id))
    try await performAndWait(.confirm(preview, items))
    recordImportBatch(preview: preview, beforeIDs: beforeIDs)
  }

  public func importAutomatically(_ preview: RoutesPreview, items: [String]) async throws {
    guard capabilities.contains("routes.import.auto") else { throw DocumentSaveError.unavailable }
    try Task.checkCancellation()
    try await waitUntilWritable()
    let beforeIDs = Set(routes.map(\.id))
    try await performAndWait(.automaticImport(preview, items))
    recordImportBatch(preview: preview, beforeIDs: beforeIDs)
    message = preview.sourceHost.isEmpty ? "已自动导入线路" : "已自动创建或更新订阅分组"
  }

  @discardableResult
  public func deleteRoutes(_ ids: [String]) async throws -> (deleted: Int, skipped: Int) {
    let unique = Array(NSOrderedSet(array: ids).compactMap { $0 as? String })
    guard !unique.isEmpty else { return (0, 0) }
    guard capabilities.contains("routes.delete.batch") else {
      throw DocumentSaveError.unavailable
    }
    try await waitUntilWritable()
    let beforeVisible = Set(routes.filter { !$0.hidden }.map(\.id))
    do {
      try await performAndWait(.deleteBatch(unique, catalogRevision))
    } catch {
      message = ProductErrorPresentation.display(error)
      throw error
    }
    let afterVisible = Set(routes.filter { !$0.hidden }.map(\.id))
    let requested = Set(unique).intersection(beforeVisible)
    let deletedCount = requested.subtracting(afterVisible).count
    let skippedCount = max(0, requested.count - deletedCount)
    if let batch = recentImport {
      let remaining = batch.routeIDs.filter { afterVisible.contains($0) }
      recentImport =
        remaining.isEmpty
        ? nil
        : RecentImportBatch(
          id: batch.id, routeIDs: remaining, protocols: batch.protocols,
          skippedDuplicates: batch.skippedDuplicates, failedCount: batch.failedCount,
          sourceName: batch.sourceName, importedAt: batch.importedAt)
    }
    if skippedCount > 0 {
      message = "已删除 \(deletedCount) 条线路（\(skippedCount) 条使用中或被引用已跳过）"
    } else {
      message = "已删除 \(deletedCount) 条线路"
    }
    return (deletedCount, skippedCount)
  }
}
