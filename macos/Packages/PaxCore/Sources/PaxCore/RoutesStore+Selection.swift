import Foundation
import PaxClient

extension RoutesStore {
  /// True when idle/writable OR when the only active mutation is an in-flight route
  /// selection that a newer user click is allowed to supersede (Latest-Wins).
  public var canSelectOrSupersedeRoute: Bool {
    guard connected, saveWaiter == nil else { return false }
    if canWrite { return true }
    let onlySelectBusy = !busy || selectingCommandCount > 0
    let onlySelectLocal =
      localPending == nil || localPending == selectionOperationID
      || supersededSelectionIDs.contains(localPending ?? "")
    let onlySelectDaemon =
      pendingID == nil || pendingID == selectionOperationID
      || supersededSelectionIDs.contains(pendingID ?? "")
    return selecting && onlySelectBusy && onlySelectLocal && onlySelectDaemon
  }

  /// Reports whether a daemon pendingOperationID belongs to an active or superseded route switch.
  public func isSelectionPending(_ id: String?) -> Bool {
    guard let id, !id.isEmpty else { return true }
    return id == selectionOperationID || supersededSelectionIDs.contains(id)
  }

  /// Cancellation is a request; only the daemon terminal changes selection.
  public func cancelSelection() async throws {
    guard connected, let id = selectionOperationID else { return }
    try await cancelOperation(id)
  }

  func performSelectLatest(_ route: NodeProfile) async {
    guard canSelectOrSupersedeRoute else { return }
    let generation = sessionGeneration
    if let previous = selectionOperationID {
      supersededSelectionIDs.insert(previous)
    }
    selecting = true
    selectionError = nil
    selectionTargetID = route.id
    message = ""
    selectingCommandCount += 1
    busy = true
    defer {
      if generation == sessionGeneration {
        selectingCommandCount = max(0, selectingCommandCount - 1)
        if selectingCommandCount == 0 { busy = false }
      }
    }
    do {
      let id = try await command(.select(route))
      guard generation == sessionGeneration && connected else { return }
      if selectionTargetID != route.id {
        supersededSelectionIDs.insert(id)
        return
      }
      if let result = results[id] {
        selecting = false
        selectionOperationID = nil
        selectionError = result.error
        message =
          result.ok ? "操作完成" : result.error.map(ProductErrorPresentation.message) ?? "操作失败"
      } else {
        if let previous = selectionOperationID, previous != id {
          supersededSelectionIDs.insert(previous)
        }
        selectionOperationID = id
        localPending = id
        pendingID = id
      }
    } catch {
      guard generation == sessionGeneration && connected else { return }
      if selectionTargetID == route.id {
        selecting = false
        selectionError = (error as? ProductError) ?? ProductError(code: "route_selection_failed")
      }
      if let product = error as? ProductError {
        message = ProductErrorPresentation.message(product)
      } else if let client = error as? ClientError {
        message = client.message
      } else {
        message = "操作未完成，请检查后台连接或线路设置"
      }
    }
  }
}
