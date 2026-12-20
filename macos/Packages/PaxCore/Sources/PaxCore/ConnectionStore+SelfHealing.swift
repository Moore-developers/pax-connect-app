import Foundation

extension ConnectionStore {
  public var proxyMessage: String { proxyMessage(context: .chinese) }
  public func proxyMessage(context: PresentationContext) -> String {
    if engineUpgrading {
      return context.text("network_controls.enabling_service")
    }
    if connection != .connected {
      return clientError.map { ProductErrorPresentation.message($0, context: context) }
        ?? context.text("network_controls.d2d1752a0b")
    }
    if let operationError {
      return ProductErrorPresentation.message(operationError, context: context)
    }
    if let degradedReason {
      if status == .degraded && activeTLS?.skipped == true {
        let others = degradedReasons.filter { $0.code != "tls_unverified" }
        let suffix =
          others.isEmpty && degradedReason.code != "tls_unverified"
          ? " · " + ProductErrorPresentation.message(degradedReason, context: context)
          : others.map { " · " + ProductErrorPresentation.message($0, context: context) }.joined()
        return context.text("dashboard.proxy_tls_skipped") + suffix
      }
      return ProductErrorPresentation.message(degradedReason, context: context)
    }
    if let clientError { return ProductErrorPresentation.message(clientError, context: context) }
    if proxyStarting { return context.text("dashboard.proxy_connecting") }
    if status == .protected { return context.text("network_controls.94dcb4778e") }
    if proxyConfirmationRoute != nil { return context.text("dashboard.proxy_confirm_tls") }
    return routesStore?.selectedRoute == nil
      ? context.text("dashboard.proxy_choose_route") : context.text("network_controls.29a31f33c0")
  }

  public func setProxyFromWorkbench(_ enabled: Bool) async {
    let toggleID = beginProxyToggleTrace(enabled: enabled)
    if connection != .connected, !serviceUpdating, requestBackendRecovery != nil {
      guard await ensureBackendReadyForProxyToggle() else {
        ProxyToggleDiagnostics.record(
          event: "backend_wait_timeout", toggleID: toggleID,
          fields: ["target": enabled ? "on" : "off", "connection": String(describing: connection)])
        return
      }
    }
    if !enabled && needsServiceAuthorization {
      ProxyToggleDiagnostics.record(event: "auth_canceled_by_off", toggleID: toggleID)
      cancelCoreAuthorization()
      await perform(.setProxyEnabled(false))
      return
    }
    if enabled && needsServiceAuthorization {
      ProxyToggleDiagnostics.record(event: "auth_prompt_requested", toggleID: toggleID)
      requestAuthorization?()
      return
    }
    guard canRequestProxy(enabled),
      !enabled || proxyConfirmationRoute == nil
    else { return }
    routesStore?.clearSelectionFeedback()
    await perform(.setProxyEnabled(enabled))
  }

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
    routesStore?.canSelectOrSupersedeRoute == true && connection == .connected
      && status != .starting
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

  // MARK: - End-to-End Proxy Toggle Trace & Watchdog

  func beginProxyToggleTrace(enabled: Bool) -> UInt64 {
    toggleSequence &+= 1
    activeToggleID = toggleSequence
    ProxyToggleDiagnostics.record(
      event: "clicked",
      toggleID: activeToggleID,
      fields: [
        "target": enabled ? "on" : "off",
        "connection": String(describing: connection),
        "status": String(describing: status),
        "route_id": routesStore?.selectedRoute?.id ?? "",
        "needs_auth": needsServiceAuthorization ? "true" : "false",
        "upgrading": engineUpgrading ? "true" : "false",
      ])
    return activeToggleID
  }

  func armProxyToggleWatchdog(operationID: String) {
    toggleWatchdogTask?.cancel()
    let toggleID = activeToggleID
    let timeout = proxyToggleWatchdogTimeout
    ProxyToggleDiagnostics.record(
      event: "operation_ack", toggleID: toggleID, fields: ["operation_id": operationID])
    toggleWatchdogTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: timeout) } catch { return }
      guard let self, !Task.isCancelled else { return }
      guard self.activeToggleID == toggleID,
        self.status == .off || self.status == .starting,
        !self.needsServiceAuthorization,
        !self.authorizationSheetPresented,
        !self.engineUpgrading,
        self.operationError == nil
      else { return }
      ProxyToggleDiagnostics.record(
        event: "watchdog_timeout",
        toggleID: toggleID,
        fields: [
          "operation_id": operationID,
          "connection": String(describing: self.connection),
          "status": String(describing: self.status),
          "pending_op": self.pendingOperationID ?? "",
          "route_id": self.routesStore?.selectedRoute?.id ?? "",
        ])
      self.operationError = ProductError(code: "proxy_toggle_timeout")
      self.toggleWatchdogTask = nil
    }
  }

  func recordProxyOperationResult(_ result: OperationResult) {
    ProxyToggleDiagnostics.record(
      event: "operation_result",
      toggleID: activeToggleID,
      fields: [
        "operation_id": result.operationID,
        "ok": result.ok ? "true" : "false",
        "error_code": result.error?.code ?? "",
      ])
    if !result.ok || result.error != nil {
      cancelProxyToggleWatchdog()
    }
  }

  func settleProxyToggleWatchdog(status: ProtectionStatus) {
    guard toggleWatchdogTask != nil || activeToggleID > 0 else { return }
    cancelProxyToggleWatchdog()
    ProxyToggleDiagnostics.record(
      event: "settled",
      toggleID: activeToggleID,
      fields: ["status": String(describing: status)])
  }

  func cancelProxyToggleWatchdog() {
    toggleWatchdogTask?.cancel()
    toggleWatchdogTask = nil
  }
}
