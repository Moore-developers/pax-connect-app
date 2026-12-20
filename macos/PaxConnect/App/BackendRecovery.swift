import AppKit
import Features
import OSLog
import PaxCore

private let backendLog = Logger(subsystem: "dev.moore.PaxConnect", category: "backend-recovery")

extension AppDelegate {
  func makeCoreAuthorization() -> AppSessionStore {
    AppSessionStore(
      isPersistentInstall: (ProcessInfo.processInfo.environment["PAX_DATA_DIR"] ?? "").isEmpty,
      start: { [weak self] password in
        guard let self, await DaemonInstaller.validateFull() == nil else {
          throw AppSessionLaunchError(
            .invalidBundle, detail: "bundle signature or fingerprint mismatch")
        }
        // Make-before-break: install/launch the root engine and confirm a real UDS handshake
        // BEFORE touching the running pre-auth unprivileged engine.
        let customDataDir = ProcessInfo.processInfo.environment["PAX_DATA_DIR"] ?? ""
        let targetSocket: String
        if customDataDir.isEmpty {
          try await EngineDaemonInstaller.installOrUpgrade(
            bundleURL: Bundle.main.bundleURL, password: password)
          targetSocket = EngineDaemonInstaller.engineSocketPath
        } else {
          let rootSock = EngineDaemonInstaller.isolatedRootSocketPath(dataDir: customDataDir)
          try await EngineDaemonInstaller.startIsolatedRootEngine(
            bundleURL: Bundle.main.bundleURL,
            dataDir: customDataDir,
            socketPath: rootSock,
            password: password)
          targetSocket = rootSock
        }
        let connected = await self.handoverToRootEngine(socketPath: targetSocket)
        guard connected else {
          throw AppSessionLaunchError(
            .launchFailed, detail: "root engine started but session handover timed out")
        }
      }, stop: {})
  }

  func authorizeCore(forInitialEngineInstall: Bool = false) {
    guard terminationTask == nil, authorizationTask == nil, authorizationController == nil
    else { return }
    let token = store.coreAuthorizationToken
    store.authorizationSheetPresented = true
    ProxyToggleDiagnostics.record(
      event: "auth_started",
      fields: ["initial_install": forInitialEngineInstall ? "true" : "false"])
    authorizationTask = Task { [weak self] in
      guard let self else { return }
      self.coreAuthorization.markUnavailable()
      await self.coreAuthorization.start()
      guard !Task.isCancelled, self.terminationTask == nil,
        forInitialEngineInstall
          || (token == self.store.coreAuthorizationToken && self.store.needsServiceAuthorization)
      else {
        self.store.authorizationSheetPresented = false
        self.authorizationTask = nil
        return
      }
      if self.coreAuthorization.state == .running {
        self.store.authorizationSheetPresented = false
        ProxyToggleDiagnostics.record(event: "auth_succeeded", fields: ["cached": "true"])
        if !forInitialEngineInstall {
          await self.resumeAfterRootHandover(token: token)
        }
      } else {
        // Only materialize/show the main window when user password input is actually needed.
        self.openMainWindow(destination: .openMainWindow)
        guard let window = self.windowController?.window else {
          self.store.authorizationSheetPresented = false
          self.authorizationTask = nil
          return
        }
        let controller = AppSessionAuthorizationController(
          store: self.coreAuthorization,
          context: self.language?.context ?? .chinese,
          onReady: { [weak self] in
            guard let self else { return }
            self.store.authorizationSheetPresented = false
            self.authorizationController?.dismiss(nil)
            self.authorizationController = nil
            ProxyToggleDiagnostics.record(event: "auth_succeeded", fields: ["cached": "false"])
            if !forInitialEngineInstall {
              Task { await self.resumeAfterRootHandover(token: token) }
            }
          },
          onCancel: { [weak self] in
            self?.store.authorizationSheetPresented = false
            self?.store.cancelCoreAuthorization()
            self?.authorizationController = nil
            ProxyToggleDiagnostics.record(event: "auth_canceled")
          })
        self.authorizationController = controller
        window.contentViewController?.presentAsSheet(controller)
      }
      self.authorizationTask = nil
    }
  }

  var resolvedDataDirectory: String {
    let customDataDir = ProcessInfo.processInfo.environment["PAX_DATA_DIR"] ?? ""
    if !customDataDir.isEmpty { return customDataDir }
    return (NSHomeDirectory() as NSString)
      .appendingPathComponent("Library/Application Support/Pax Connect")
  }

  var targetRootSocketPath: String {
    if let debugSocket { return debugSocket }
    let customDataDir = ProcessInfo.processInfo.environment["PAX_DATA_DIR"] ?? ""
    if !customDataDir.isEmpty {
      return EngineDaemonInstaller.isolatedRootSocketPath(dataDir: customDataDir)
    }
    return EngineDaemonInstaller.engineSocketPath
  }

  func stopUnprivilegedEngineAsync() {
    guard let proc = unprivilegedEngineProcess else { return }
    unprivilegedEngineProcess = nil
    EngineDaemonInstaller.terminateUnprivilegedProcess(
      proc, socketPath: unprivilegedEngineSocketPath)
  }

  /// Make-before-break handover from the temporary `--unprivileged` engine to the newly verified
  /// root `pax-engine`. Suppresses disconnect banners and preserves `coreAuthorizationToken`.
  func handoverToRootEngine(socketPath: String, timeout: Duration = .seconds(5)) async -> Bool {
    let started = ContinuousClock.now
    ProxyToggleDiagnostics.record(
      event: "handover_start", fields: ["socket": socketPath])
    store.setEngineUpgrading(true)
    defer { store.setEngineUpgrading(false) }

    stableBackendTask?.cancel()
    let previous = connectionTask
    stopBackendConnection(nil)
    startSessionConnection(
      socketPath: socketPath,
      mode: "root_handover",
      previous: previous,
      isInitialLaunch: false,
      automatic: false
    )

    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if store.connection == .connected {
        stopUnprivilegedEngineAsync()
        PaxLiveHub.shared.ensureLiveShmAttached()
        let elapsed = started.duration(to: .now)
        let ms =
          elapsed.components.seconds * 1000
          + elapsed.components.attoseconds / 1_000_000_000_000_000
        ProxyToggleDiagnostics.record(
          event: "handover_ready", fields: ["elapsed_ms": String(ms), "socket": socketPath])
        return true
      }
      try? await Task.sleep(for: .milliseconds(30))
    }

    ProxyToggleDiagnostics.record(
      event: "handover_timeout",
      fields: ["socket": socketPath, "connection": String(describing: store.connection)])
    return false
  }

  /// Resumes the user's pending proxy ON intent after root handover completes.
  func resumeAfterRootHandover(token: UInt64) async {
    if store.connection == .connected {
      if store.needsServiceAuthorization && store.coreAuthorizationToken == token {
        await store.resumeProxyAfterAuthorization(token: token)
      }
      return
    }
    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
      if store.connection == .connected {
        await store.resumeProxyAfterAuthorization(token: token)
        return
      }
      try? await Task.sleep(for: .milliseconds(40))
    }
    ProxyToggleDiagnostics.record(
      event: "resume_after_handover_disconnected",
      fields: ["connection": String(describing: store.connection)])
  }

  /// Connects directly to the sole root `pax-engine` socket when installed/running;
  /// otherwise launches a temporary pre-auth `--unprivileged` `pax-engine` on its dedicated
  /// `engine-unpriv.sock` so cold start requires ZERO password prompt and handover is make-before-break.
  func recoverBackend(automatic: Bool = false) {
    guard terminationTask == nil, startupTask == nil else { return }
    if !automatic && rootDaemonRepairRequired {
      consecutiveRootConnectFailures = 0
      authorizeCore(forInitialEngineInstall: true)
      return
    }
    if automatic {
      guard automaticBackendRecoveryAvailable else {
        stopBackendConnection(.unavailable)
        return
      }
      automaticBackendRecoveryAvailable = false
    } else {
      automaticBackendRecoveryAvailable = true
    }
    stableBackendTask?.cancel()
    let previous = connectionTask
    stopBackendConnection(nil)
    let isInitialLaunch = !hasEverConnectedBackend && !automatic
    let customDataDir = ProcessInfo.processInfo.environment["PAX_DATA_DIR"] ?? ""
    let existingRootSocket: String?
    if let debugSocket {
      existingRootSocket = debugSocket
    } else if customDataDir.isEmpty && EngineDaemonInstaller.isSocketAvailable() {
      existingRootSocket = EngineDaemonInstaller.engineSocketPath
    } else if !customDataDir.isEmpty
      && EngineDaemonInstaller.isSocketAvailable(
        at: EngineDaemonInstaller.isolatedRootSocketPath(dataDir: customDataDir))
    {
      existingRootSocket = EngineDaemonInstaller.isolatedRootSocketPath(dataDir: customDataDir)
    } else {
      existingRootSocket = nil
    }

    if let targetSocket = existingRootSocket {
      consecutiveRootConnectFailures = 0
      currentAttemptReachedReady = false
      stopUnprivilegedEngineAsync()
      startSessionConnection(
        socketPath: targetSocket,
        mode: "single_root_engine",
        previous: previous,
        isInitialLaunch: isInitialLaunch,
        automatic: automatic
      )
      return
    }

    launchUnprivilegedEngineSession(
      previous: previous,
      isInitialLaunch: isInitialLaunch,
      automatic: automatic
    )
  }

  private func launchUnprivilegedEngineSession(
    previous: Task<Void, Never>?,
    isInitialLaunch: Bool,
    automatic: Bool
  ) {
    // Pre-auth cold start: launch temporary --unprivileged pax-engine on engine-unpriv.sock.
    let customDataDir = ProcessInfo.processInfo.environment["PAX_DATA_DIR"] ?? ""
    store.setBackendRecoveryInProgress(true)
    if isInitialLaunch {
      store.setInitialBackendLaunchInProgress(true)
    }
    let token = connectionGeneration
    let sock = unprivilegedEngineSocketPath
    let dataDirArg: String? = customDataDir.isEmpty ? nil : customDataDir
    let started = ContinuousClock.now
    stopUnprivilegedEngineAsync()
    do {
      let launched = try EngineDaemonInstaller.launchUnprivilegedEngine(
        bundleURL: Bundle.main.bundleURL,
        dataDir: dataDirArg,
        socketPath: sock,
        ownerPID: ProcessInfo.processInfo.processIdentifier
      )
      unprivilegedEngineProcess = launched.process
      let connection = commandConnection
      let session = ConnectionSession(transport: connection)
      paxdSocket = sock
      connectionTask = Task.detached(priority: .userInitiated) { [weak self] in
        await previous?.value
        let ready = await EngineDaemonInstaller.waitUntilUnprivilegedReady(launched.readyPipe)
        guard !Task.isCancelled else { return }
        if !ready {
          await MainActor.run { [weak self] in
            guard let self, self.connectionGeneration == token, self.terminationTask == nil else {
              return
            }
            self.store.setInitialBackendLaunchInProgress(false)
            self.publishBackend(.failed(.unavailable))
            self.store.setBackendRecoveryInProgress(false)
            self.revealInitialWindowIfNeeded(reason: "unprivileged_launch_failed")
          }
          return
        }
        await connection.useSocket(sock)
        guard !Task.isCancelled else { return }
        backendLog.info(
          "connection_started mode=pre_auth_unprivileged automatic=\(automatic) elapsed=\(String(describing: started.duration(to: .now)), privacy: .public)"
        )
        await session.run { [weak self] update in
          await self?.consumeBackend(update, generation: token)
        }
      }
    } catch {
      store.setInitialBackendLaunchInProgress(false)
      publishBackend(.failed(.unavailable))
      store.setBackendRecoveryInProgress(false)
      revealInitialWindowIfNeeded(reason: "unprivileged_spawn_failed")
    }
  }

  private func startSessionConnection(
    socketPath: String,
    mode: String,
    previous: Task<Void, Never>?,
    isInitialLaunch: Bool,
    automatic: Bool
  ) {
    currentAttemptReachedReady = false
    store.setBackendRecoveryInProgress(true)
    if isInitialLaunch {
      store.setInitialBackendLaunchInProgress(true)
    }
    let token = connectionGeneration
    let connection = commandConnection
    let session = ConnectionSession(transport: connection)
    let started = ContinuousClock.now
    paxdSocket = socketPath
    connectionTask = Task.detached(priority: .userInitiated) { [weak self] in
      await previous?.value
      guard !Task.isCancelled else { return }
      await connection.useSocket(socketPath)
      guard !Task.isCancelled else { return }
      backendLog.info(
        "connection_started mode=\(mode, privacy: .public) automatic=\(automatic) elapsed=\(String(describing: started.duration(to: .now)), privacy: .public)"
      )
      await session.run { [weak self] update in
        await self?.consumeBackend(update, generation: token)
      }
    }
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
    switch update {
    case .retrying, .failed, .disconnected:
      PaxStorageWatcher.shared.resumeFileWatchesIfNeeded()
      if authorizationController == nil && !store.engineUpgrading {
        authorizationTask?.cancel()
      }
    case .connecting, .ready, .events: break
    }
    refresh.consume(update)
  }

  private func consumeBackend(_ update: ConnectionUpdate, generation: UInt64) {
    guard connectionGeneration == generation, terminationTask == nil else { return }
    publishBackend(update)
    switch update {
    case .ready:
      hasEverConnectedBackend = true
      currentAttemptReachedReady = true
      consecutiveRootConnectFailures = 0
      if paxdSocket == EngineDaemonInstaller.engineSocketPath {
        rootDaemonRepairRequired = false
      }
      menuBarController?.reattachLiveShm()
      store.setInitialBackendLaunchInProgress(false)
      store.setBackendRecoveryInProgress(false)
      revealInitialWindowIfNeeded(reason: "live_ready")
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
    case .retrying:
      stableBackendTask?.cancel()
      store.setInitialBackendLaunchInProgress(false)
      store.setBackendRecoveryInProgress(false)
      if paxdSocket == EngineDaemonInstaller.engineSocketPath && !currentAttemptReachedReady {
        consecutiveRootConnectFailures += 1
        if consecutiveRootConnectFailures >= 4 {
          rootDaemonRepairRequired = true
          backendLog.error(
            "root_engine_circuit_open failures=\(self.consecutiveRootConnectFailures) socket=\(EngineDaemonInstaller.engineSocketPath, privacy: .public)"
          )
          if !hasEverConnectedBackend {
            let prev = connectionTask
            stopBackendConnection(nil)
            launchUnprivilegedEngineSession(
              previous: prev, isInitialLaunch: false, automatic: true)
          } else {
            stopBackendConnection(.unavailable)
          }
        }
      }
    case .failed, .disconnected:
      stableBackendTask?.cancel()
      store.setInitialBackendLaunchInProgress(false)
      store.setBackendRecoveryInProgress(false)
    case .connecting, .events: break
    }
  }
}
