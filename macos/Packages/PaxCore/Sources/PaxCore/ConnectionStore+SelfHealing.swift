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

  func resumeBackendReadyWaiters(_ ready: Bool) {
    guard !backendReadyWaiters.isEmpty else { return }
    let waiters = backendReadyWaiters
    backendReadyWaiters.removeAll()
    for waiter in waiters {
      waiter.resume(returning: ready)
    }
  }
}
