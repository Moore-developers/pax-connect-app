import AppKit
import Darwin
import Features
import PaxCore

extension AppDelegate {
  /// Pre-update explicit shutdown executed inside the normal RunLoop (never inside
  /// AppKit's `.terminateLater` modal RunLoop). Bounded by a hard timeout so a hung
  /// daemon/core can never block an in-app update from exiting.
  func prepareForUpdateExit(timeout: Duration = .seconds(5)) async {
    guard !readyForImmediateTermination else { return }
    menuBar?.content?.isTerminating = true
    _ = await runBoundedTeardown(timeout: timeout, forceOnTimeout: true)
    readyForImmediateTermination = true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if readyForImmediateTermination { return .terminateNow }
    guard !usesWorkbench, debugSocket == nil else { return .terminateNow }
    guard terminationTask == nil else { return .terminateLater }
    menuBar?.content?.isTerminating = true
    terminationTask = Task { [weak self] in
      guard let self else {
        sender.reply(toApplicationShouldTerminate: true)
        return
      }
      let ok = await self.runBoundedTeardown(timeout: .seconds(8), forceOnTimeout: true)
      if ok {
        sender.reply(toApplicationShouldTerminate: true)
      } else {
        sender.reply(toApplicationShouldTerminate: false)
        let context = self.language?.context ?? .chinese
        let alert = NSAlert()
        alert.messageText = AppSessionFailure.shutdownFailed.message(context: context)
        alert.addButton(withTitle: context.text("common.ok"))
        alert.runModal()
      }
      self.terminationTask = nil
      self.menuBar?.content?.isTerminating = false
    }
    return .terminateLater
  }

  /// Runs daemon/core/observer teardown with a hard wall-clock deadline.
  /// When `forceOnTimeout` is true, lingering child processes are terminated after the
  /// deadline so App exit is guaranteed rather than hanging indefinitely.
  @discardableResult
  private func runBoundedTeardown(timeout: Duration, forceOnTimeout: Bool) async -> Bool {
    stableBackendTask?.cancel()
    startupTask?.cancel()
    connectionGeneration &+= 1
    connectionTask?.cancel()
    store.cancelCoreAuthorization()
    authorizationTask?.cancel()
    authorizationController?.dismiss(nil)
    authorizationController = nil

    let gracefulDone = await raceTeardownWithTimeout(timeout)

    if !gracefulDone && forceOnTimeout {
      launcher.forceTerminateNow()
    }
    powerForwarder.stop()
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
        do {
          do { try await self.commandConnection.shutdownAppSession() } catch {
            try await self.coreLauncher.stop()
          }
          try await self.launcher.stop()
          finish(true)
        } catch {
          finish(false)
        }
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
