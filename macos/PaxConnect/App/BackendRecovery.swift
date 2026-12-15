import AppKit
import OSLog
import PaxCore

private let backendLog = Logger(subsystem: "dev.moore.PaxConnect", category: "backend-recovery")

extension AppDelegate {
  /// Startup and explicit/automatic recovery share one task and one command transport.
  func recoverBackend(automatic: Bool = false) {
    guard terminationTask == nil, startupTask == nil else { return }
    if automatic {
      guard automaticBackendRecoveryAvailable else {
        stopBackendConnection(.unavailable)
        return
      }
      automaticBackendRecoveryAvailable = false
    } else {
      // B2: Explicit user action (e.g. toggling proxy) breaks any 60s auto-recovery cooldown.
      automaticBackendRecoveryAvailable = true
    }
    stableBackendTask?.cancel()
    let previous = connectionTask
    stopBackendConnection(nil)
    let isInitialLaunch = !hasEverConnectedBackend && !automatic
    let fastPassed: Bool
    let prelaunch: PaxdLauncher.FastPrelaunch?
    if debugSocket == nil,
      DaemonInstaller.canFastPassDaemonLaunch(onBackgroundFailure: { [weak self] error in
        guard let self, self.terminationTask == nil else { return }
        self.launcher.forceTerminateNow()
        self.stopBackendConnection(error)
        backendLog.error(
          "deferred_validation_failed reason=\(String(describing: error), privacy: .public)")
      })
    {
      fastPassed = true
      prelaunch = launcher.prelaunchIfFastPath()
    } else {
      fastPassed = false
      prelaunch = nil
    }
    store.setBackendRecoveryInProgress(true)
    if isInitialLaunch {
      store.setInitialBackendLaunchInProgress(true)
    }

    // Ultra-fast off-MainActor path: when daemon was prelaunched before window construction,
    // wait for READY, bind socket, and run Hello+Watch completely off MainActor so gRPC
    // completes concurrently with AppKit's first window layout & paint.
    if let prelaunch, previous == nil {
      let token = connectionGeneration
      let connection = commandConnection
      let session = ConnectionSession(transport: connection)
      let started = ContinuousClock.now
      paxdSocket = prelaunch.socketPath
      connectionTask = Task.detached(priority: .userInitiated) { [weak self] in
        let ready = await prelaunch.waitReady()
        guard !Task.isCancelled else { return }
        if !ready {
          await MainActor.run { [weak self] in
            guard let self, self.connectionGeneration == token, self.terminationTask == nil else {
              return
            }
            self.store.setInitialBackendLaunchInProgress(false)
            self.publishBackend(.failed(.unavailable))
            self.store.setBackendRecoveryInProgress(false)
            self.revealLiveWindow(reason: "recovery_failed")
          }
          return
        }
        await connection.useSocket(prelaunch.socketPath)
        guard !Task.isCancelled else { return }
        backendLog.info(
          "connection_started automatic=\(automatic) fast_pass=true elapsed=\(String(describing: started.duration(to: .now)), privacy: .public)"
        )
        await session.run { [weak self] update in
          await self?.consumeBackend(update, generation: token)
        }
      }
      return
    }

    startupTask = Task { [weak self] in
      guard let self else { return }
      let started = ContinuousClock.now
      defer { self.startupTask = nil }
      await previous?.value
      do {
        try Task.checkCancellation()
        let path: String
        if let debugSocket = self.debugSocket {
          path = debugSocket
        } else {
          if !fastPassed {
            guard await DaemonInstaller.validateForDaemonLaunch() == nil else {
              throw ClientError.installationInvalid
            }
          }
          guard let fingerprint = DaemonInstaller.fingerprint else {
            throw ClientError.installationInvalid
          }
          path = try await self.launcher.start(fingerprint: fingerprint)
        }
        try Task.checkCancellation()
        self.paxdSocket = path
        await self.commandConnection.useSocket(path)
        self.prepareLiveWindow()
        self.connectBackend()
        backendLog.info(
          "connection_started automatic=\(automatic) fast_pass=\(fastPassed) elapsed=\(String(describing: started.duration(to: .now)), privacy: .public)"
        )
      } catch {
        guard !Task.isCancelled else { return }
        let failure = error as? ClientError ?? .unknown
        self.store.setInitialBackendLaunchInProgress(false)
        self.publishBackend(.failed(failure))
        self.store.setBackendRecoveryInProgress(false)
        self.revealLiveWindow(reason: "recovery_failed")
        backendLog.error(
          "recovery_failed automatic=\(automatic) reason=\(String(describing: failure), privacy: .public)"
        )
      }
    }
  }

  func backendExited(_ status: Int32) {
    guard terminationTask == nil else { return }
    backendLog.error("child_exited status=\(status)")
    // A launch that exits before Hello is handled by that launch's error path.
    guard startupTask == nil else { return }
    recoverBackend(automatic: true)
  }

  func stopBackendConnection(_ error: ClientError?) {
    stableBackendTask?.cancel()
    connectionGeneration &+= 1
    connectionTask?.cancel()
    publishBackend(error.map(ConnectionUpdate.failed) ?? .disconnected)
    store.setBackendRecoveryInProgress(false)
  }

  func publishBackend(_ update: ConnectionUpdate) {
    store.consume(update)
    trafficAlertsStore.consume(update)
    telemetry.consume(update)
    aiUsageStore.consume(update)
    aiProfilesStore.consume(update)
    switch update {
    case .retrying, .failed, .disconnected:
      authorizationTask?.cancel()
      authorizationController?.dismiss(nil)
      authorizationController = nil
    case .connecting, .ready, .events: break
    }
    refresh.consume(update)
  }

  private func connectBackend() {
    let token = connectionGeneration
    let session = ConnectionSession(transport: commandConnection)
    connectionTask = Task { [weak self] in
      await session.run { [weak self] update in
        await self?.consumeBackend(update, generation: token)
      }
    }
  }

  private func consumeBackend(_ update: ConnectionUpdate, generation: UInt64) {
    guard connectionGeneration == generation, terminationTask == nil else { return }
    publishBackend(update)
    switch update {
    case .ready:
      hasEverConnectedBackend = true
      store.setInitialBackendLaunchInProgress(false)
      store.setBackendRecoveryInProgress(false)
      revealLiveWindow(reason: "live_ready")
      let elapsed = launchStarted.duration(to: .now)
      let ms =
        elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
      backendLog.notice("connection_ready elapsed_ms=\(ms, privacy: .public)")
      stableBackendTask?.cancel()
      stableBackendTask = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
        guard let self, self.connectionGeneration == generation,
          self.store.connection == .connected
        else { return }
        self.automaticBackendRecoveryAvailable = true
      }
    case .retrying, .failed, .disconnected:
      stableBackendTask?.cancel()
      store.setInitialBackendLaunchInProgress(false)
      store.setBackendRecoveryInProgress(false)
    case .connecting, .events: break
    }
  }
}
