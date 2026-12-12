import Foundation

extension ConnectionStore {
  /// B1/B2: When the user explicitly toggles the proxy while pax-connectd is
  /// still starting or recovering, trigger explicit recovery (breaking any 60s
  /// automatic cooldown) and wait up to `backendRecoveryWaitTimeout` (default 3s)
  /// before seamlessly continuing the proxy intent.
  func ensureBackendReadyForProxyToggle() async -> Bool {
    if connection == .connected { return true }
    if !backendRecoveryInProgress {
      recoverBackend()
    }
    if connection == .connected { return true }
    let timeout = backendRecoveryWaitTimeout
    return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      backendReadyWaiters.append(continuation)
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: timeout)
        self?.resumeBackendReadyWaiters(false)
      }
    }
  }

  /// Shared OFF/running selection admission for Dashboard, Routes and MenuBar.
  /// Allows Latest-Wins superseding while an earlier route switch is still in flight.
  public var canSelectRoute: Bool {
    routesStore?.capabilities.contains("routes.select.off") == true
      && routesStore?.canSelectOrSupersedeRoute == true && connection == .connected
      && (status == .off
        || (status != .starting
          && routesStore?.capabilities.contains("routes.select.running") == true))
      && !serviceUpdating && !requesting && !tlsSaving
      && (pendingOperationID == nil || routesStore?.isSelectionPending(pendingOperationID) == true)
  }

  public func selectRoute(_ id: String) async {
    guard canSelectRoute, let routesStore,
      let route = routesStore.routes.first(where: { $0.id == id && !$0.hidden })
    else { return }
    operationError = nil
    dismissedFeedback.removeValue(forKey: "proxy")
    dismissedFeedback.removeValue(forKey: "selection")
    await routesStore.perform(.select(route))
  }

  func resumeBackendReadyWaiters(_ ready: Bool) {
    guard !backendReadyWaiters.isEmpty else { return }
    let waiters = backendReadyWaiters
    backendReadyWaiters.removeAll()
    for waiter in waiters {
      waiter.resume(returning: ready)
    }
  }
}
