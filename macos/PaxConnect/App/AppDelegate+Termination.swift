import AppKit
import Darwin
import Features
import OSLog
import PaxCore
import PaxUI
import QuartzCore

private let windowLifecycleLog = Logger(
  subsystem: "dev.moore.PaxConnect", category: "window-lifecycle")

extension AppDelegate {
  /// Destroys the main window controller & view tree when closed, closes SQLite read handles,
  /// hides the Dock icon (`.accessory`), relieves free malloc pages, and verifies zero leaks.
  func handleMainWindowClosed() {
    guard terminationTask == nil else { return }
    // Keep the window alive while a modal authorization sheet is still active.
    guard authorizationController == nil else { return }

    windowController?.flushWarmCache()
    weak let leakedController = windowController
    weak let leakedWindow = windowController?.window
    weak let leakedShell = windowController?.shell
    weak let leakedDashboard = windowController?.shell.dashboard
    windowController?.teardownForRelease()
    windowController = nil

    telemetry.setWindowVisible(false)
    telemetry.setAppActive(false)
    telemetry.trimMemory()
    aiUsageStore.trimMemory()
    routesStore.trimDetailMemory()
    refresh.clearBindings()
    refresh.setWindowVisible(false)
    PaxUICaches.trimMemory()
    URLCache.shared.removeAllCachedResponses()
    CATransaction.flush()

    if NSApp.activationPolicy() != .accessory {
      NSApp.setActivationPolicy(.accessory)
    }

    windowDrainTask?.cancel()
    windowDrainTask = Task { @MainActor [weak self] in
      await PaxLogsReadStore.shared.close()
      await PaxTrafficReadStore.shared.close()
      await PaxAIUsageReadStore.shared.close()
      guard !Task.isCancelled, self?.windowController == nil else { return }

      // Stage 1 reclaim once autorelease pools & SQLite handles drain.
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled, self?.windowController == nil else { return }
      CATransaction.flush()
      malloc_zone_pressure_relief(nil, 0)

      // Stage 2 reclaim after AppKit / CoreAnimation deferred window teardown settles.
      try? await Task.sleep(for: .milliseconds(1600))
      guard !Task.isCancelled, self?.windowController == nil else { return }
      CATransaction.flush()
      malloc_zone_pressure_relief(nil, 0)
      let wcAlive = leakedController != nil
      let winAlive = leakedWindow != nil
      let shellAlive = leakedShell != nil
      let dashAlive = leakedDashboard != nil
      if wcAlive || winAlive || shellAlive || dashAlive {
        windowLifecycleLog.error(
          "main_window_leak_detected controller=\(wcAlive) window=\(winAlive) shell=\(shellAlive) dashboard=\(dashAlive)"
        )
        ProxyToggleDiagnostics.record(
          event: "window_leak_detected",
          fields: [
            "controller_alive": wcAlive ? "true" : "false",
            "window_alive": winAlive ? "true" : "false",
            "shell_alive": shellAlive ? "true" : "false",
            "dashboard_alive": dashAlive ? "true" : "false",
          ])
      } else {
        windowLifecycleLog.info("main_window_released_cleanly_all_4")
      }
      self?.scheduleQuietHandoffAfterDrain()
    }
  }

  /// Opens or recreates the main window on demand and navigates to the requested destination.
  func openMainWindow(destination: WorkbenchWindowController.MenuDestination = .openMainWindow) {
    cancelQuietHandoff()
    windowDrainTask?.cancel()
    windowDrainTask = nil
    prepareLiveWindow()
    initialWindowRevealed = true
    windowController?.openMenuDestination(destination)
  }

  /// Single-process proxy toggle from the resident menu bar: runs directly without opening
  /// the main window unless TLS confirmation or administrator authorization is required.
  func toggleProxyFromMenu() {
    let next = !store.proxyEnabled
    if next && store.proxyConfirmationRoute != nil {
      openMainWindow(destination: .toggleProxy)
      return
    }
    Task { @MainActor [weak self] in
      await self?.store.setProxyFromWorkbench(next)
    }
  }

  /// Pre-update explicit shutdown executed inside the normal RunLoop (never inside
  /// AppKit's `.terminateLater` modal RunLoop). Bounded by a hard timeout so a hung
  /// daemon/core can never block an in-app update from exiting.
  func prepareForUpdateExit(keepBackgroundEngine: Bool = false, timeout: Duration = .seconds(5))
    async
  {
    guard !readyForImmediateTermination else { return }
    _ = await runBoundedTeardown(
      timeout: timeout, forceOnTimeout: true, keepBackgroundEngine: keepBackgroundEngine)
    readyForImmediateTermination = true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if readyForImmediateTermination { return .terminateNow }
    guard !usesWorkbench, debugSocket == nil else { return .terminateNow }
    guard terminationTask == nil else { return .terminateLater }
    menuBarController?.markTerminating()
    // Explicit app quit (Cmd+Q / menu "退出 Pax Connect"): cleanly shut down
    // the sole root pax-engine (clearing system proxy / TUN) and exit.
    terminationTask = Task { [weak self] in
      guard let self else {
        sender.reply(toApplicationShouldTerminate: true)
        return
      }
      _ = await self.runBoundedTeardown(timeout: .seconds(5), forceOnTimeout: true)
      self.terminationTask = nil
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  /// Runs full two-process shutdown (UI + root pax-engine + observers)
  /// with a hard wall-clock deadline so quitting never hangs.
  @discardableResult
  private func runBoundedTeardown(
    timeout: Duration, forceOnTimeout: Bool, keepBackgroundEngine: Bool = false
  ) async -> Bool {
    cancelQuietHandoff()
    windowDrainTask?.cancel()
    windowDrainTask = nil
    stableBackendTask?.cancel()
    startupTask?.cancel()
    connectionGeneration &+= 1
    connectionTask?.cancel()
    store.cancelCoreAuthorization()
    authorizationTask?.cancel()
    authorizationController?.dismiss(nil)
    authorizationController = nil

    let gracefulDone = keepBackgroundEngine ? true : await raceTeardownWithTimeout(timeout)
    powerForwarder.stop()
    menuBarController?.stop()
    menuBarController = nil
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    return gracefulDone || forceOnTimeout
  }

  private func raceTeardownWithTimeout(_ timeout: Duration) async -> Bool {
    await withCheckedContinuation { continuation in
      var resumed = false
      let finish: @MainActor (Bool) -> Void = { ok in
        guard !resumed else { return }
        resumed = true
        continuation.resume(returning: ok)
      }
      let work = Task { @MainActor [weak self] in
        guard let self else {
          finish(true)
          return
        }
        try? await self.commandConnection.shutdownAppSession()
        finish(true)
      }
      Task { @MainActor in
        try? await Task.sleep(for: timeout)
        work.cancel()
        finish(false)
      }
    }
  }

  /// Isolated real-process self-update E2E hook. Active ONLY when launched from `/tmp/`
  /// (or `/private/tmp/`).
  func maybeRunSelfUpdateE2EHook() -> Bool {
    let bundlePath = Bundle.main.bundlePath
    guard bundlePath.hasPrefix("/tmp/") || bundlePath.hasPrefix("/private/tmp/") else {
      return false
    }
    let updatedFlag = Bundle.main.bundleURL.appendingPathComponent(
      "Contents/Resources/e2e-updated.txt")
    if let markerPath = try? String(contentsOf: updatedFlag, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines), !markerPath.isEmpty
    {
      let payload = "updated_pid=\(ProcessInfo.processInfo.processIdentifier)\n"
      try? payload.write(toFile: markerPath, atomically: true, encoding: .utf8)
      readyForImmediateTermination = true
      NSApp.perform(
        #selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0, inModes: [.common])
      return true
    }
    let env = ProcessInfo.processInfo.environment
    guard let stagedPath = env["PAX_SELF_UPDATE_E2E_STAGED_APP"], !stagedPath.isEmpty else {
      return false
    }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard let self else { return }
      let stagedURL = URL(fileURLWithPath: stagedPath)
      let logPath = env["PAX_SELF_UPDATE_E2E_LOG"]
      try? await self.updateDriver.performInstallForSelfTest(
        stagedApp: stagedURL, logFileOverride: logPath)
    }
    return true
  }
}
