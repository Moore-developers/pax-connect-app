import AppKit
import Darwin
import Foundation
import OSLog
import PaxCore

extension MenuBarController {
  var isBusyForQuietHandoff: Bool {
    if isStatusMenuOpen { return true }
    if _updateOverlay?.isPopoverShown == true || _updateOverlay?.isBannerVisible == true {
      return true
    }
    if let state = boundUpdateStore?.state {
      switch state {
      case .downloading, .verifying, .readyToInstall:
        return true
      default:
        break
      }
    }
    return false
  }
}

private let handoffLog = Logger(
  subsystem: "dev.moore.PaxConnect", category: "menubar-quiet-handoff")

/// Parsed CLI options for `--menubar-only` quiet self-relaunch handoff.
struct QuietHandoffLaunchArgs {
  let menuBarOnly: Bool
  let handoffAckSocket: String?
  let handoffParentPID: pid_t?
  let deferUnprivileged: Bool

  static func parse(_ arguments: [String] = CommandLine.arguments) -> Self {
    var menuBarOnly = false
    var ackSocket: String?
    var parentPID: pid_t?
    var deferUnprivileged = false
    var i = 1
    while i < arguments.count {
      let arg = arguments[i]
      if arg == "--menubar-only" {
        menuBarOnly = true
      } else if arg == "--handoff-defer-unprivileged" {
        deferUnprivileged = true
      } else if arg == "--handoff-ack-sock", i + 1 < arguments.count {
        ackSocket = arguments[i + 1]
        i += 1
      } else if arg == "--handoff-parent-pid", i + 1 < arguments.count {
        if let raw = Int32(arguments[i + 1]), raw > 0 {
          parentPID = pid_t(raw)
        }
        i += 1
      }
      i += 1
    }
    return Self(
      menuBarOnly: menuBarOnly, handoffAckSocket: ackSocket, handoffParentPID: parentPID,
      deferUnprivileged: deferUnprivileged)
  }
}

extension AppDelegate {
  private static let defaultQuietHandoffDelayMS: Int = 8_000
  private static let drainElapsedMS: Int = 2_000
  private static let busyDeferIntervalMS: Int = 5_000
  private static let maxBusyDeferrals: Int = 3

  private func configuredQuietHandoffDelayMS() -> Int {
    if let raw = ProcessInfo.processInfo.environment["PAX_MENUBAR_RECLAIM_DELAY_MS"],
      let parsed = Int(raw), parsed >= 200
    {
      return parsed
    }
    return Self.defaultQuietHandoffDelayMS
  }

  func currentQuietHandoffPolicy() -> QuietHandoffPolicy {
    QuietHandoffPolicy(
      hasMaterializedMainWindow: hasMaterializedMainWindow,
      hasOpenWindow: windowController != nil || workbenchWindow != nil,
      usesDemoWorkbench: usesWorkbench,
      isTerminating: terminationTask != nil,
      isAuthorizing: authorizationTask != nil || authorizationController != nil,
      ownsUnprivilegedEngine: unprivilegedEngineProcess != nil,
      isProxyTransitioning: store.requesting || store.proxyStarting || store.engineUpgrading,
      isMenuBarBusy: menuBarController?.isBusyForQuietHandoff == true,
      disabledByEnvironment: ProcessInfo.processInfo.environment["PAX_DISABLE_MENUBAR_RECLAIM"]
        == "1")
  }

  func cancelQuietHandoff() {
    quietHandoffTask?.cancel()
    quietHandoffTask = nil
  }

  /// Schedules a make-before-break `--menubar-only` self-relaunch after the main window has
  /// been closed and quiet so macOS physically reclaims all fragmented UI/GPU pages.
  func scheduleQuietHandoffAfterDrain() {
    cancelQuietHandoff()
    guard currentQuietHandoffPolicy().evaluate() != .skip else { return }

    let totalDelay = configuredQuietHandoffDelayMS()
    let remainingMS = max(200, totalDelay - Self.drainElapsedMS)

    quietHandoffTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(remainingMS))
      } catch {
        return
      }
      guard let self, !Task.isCancelled else { return }

      var deferrals = 0
      while !Task.isCancelled {
        switch self.currentQuietHandoffPolicy().evaluate() {
        case .skip:
          return
        case .deferRetry:
          deferrals += 1
          if deferrals > Self.maxBusyDeferrals {
            handoffLog.info("quiet_handoff_skipped_busy_limit")
            return
          }
          do {
            try await Task.sleep(for: .milliseconds(Self.busyDeferIntervalMS))
          } catch {
            return
          }
        case .proceed:
          await self.performQuietHandoff()
          return
        }
      }
    }
  }

  private func performQuietHandoff() async {
    guard !quietHandoffInFlight else { return }
    guard let executableURL = Bundle.main.executableURL else { return }
    guard let server = QuietHandoffServer() else {
      handoffLog.error("quiet_handoff_server_init_failed")
      return
    }
    quietHandoffInFlight = true
    defer {
      quietHandoffInFlight = false
      server.cleanup()
    }

    let child = Process()
    child.executableURL = executableURL
    var args = [
      "--menubar-only",
      "--handoff-parent-pid", String(getpid()),
      "--handoff-ack-sock", server.socketPath,
    ]
    if unprivilegedEngineProcess != nil {
      args.append("--handoff-defer-unprivileged")
    }
    child.arguments = args
    child.environment = ProcessInfo.processInfo.environment
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice

    do {
      try child.run()
    } catch {
      handoffLog.error(
        "quiet_handoff_spawn_failed error=\(error.localizedDescription, privacy: .public)")
      return
    }

    let ready = await Task.detached(priority: .utility) {
      server.waitForReady(timeoutMS: 5_000)
    }.value

    guard ready else {
      handoffLog.error("quiet_handoff_timeout child_pid=\(child.processIdentifier)")
      if child.isRunning { child.terminate() }
      return
    }

    // Final atomic check right before committing: if user reopened the window or started an
    // interaction during the ~80ms spawn, cleanly roll back the child so parent stays active.
    guard !Task.isCancelled, currentQuietHandoffPolicy().evaluate() == .proceed else {
      _ = server.sendDecision(.abort)
      handoffLog.info("quiet_handoff_aborted_user_active child_pid=\(child.processIdentifier)")
      return
    }

    handoffLog.notice(
      "quiet_handoff_commit parent_pid=\(getpid()) child_pid=\(child.processIdentifier)")
    // Tear down parent's status item & observers WITHOUT shutting down pax-engine.
    menuBarController?.stop()
    menuBarController = nil
    powerForwarder.stop()
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    stableBackendTask?.cancel()
    startupTask?.cancel()
    connectionGeneration &+= 1
    connectionTask?.cancel()

    if let unprivProc = unprivilegedEngineProcess {
      unprivilegedEngineProcess = nil
      let sockPath = unprivilegedEngineSocketPath
      await Task.detached(priority: .userInitiated) {
        if unprivProc.isRunning {
          unprivProc.terminate()
          let deadline = Date().addingTimeInterval(0.6)
          while unprivProc.isRunning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
          }
          if unprivProc.isRunning {
            _ = Darwin.kill(unprivProc.processIdentifier, SIGKILL)
          }
        }
        try? FileManager.default.removeItem(atPath: sockPath)
      }.value
    }

    _ = server.sendDecision(.go)
    server.cleanup()
    Darwin.exit(0)
  }

  /// Executed by a newly spawned `--menubar-only` child to complete two-phase commit with its
  /// parent once its own `NSStatusItem` is live and initial backend sync has settled.
  func completeIncomingQuietHandoffIfNeeded() {
    guard let ackSocket = launchArgs.handoffAckSocket, !ackSocket.isEmpty else { return }
    let parentPID = launchArgs.handoffParentPID
    let deferUnprivileged = launchArgs.deferUnprivileged

    Task { @MainActor [weak self] in
      if !deferUnprivileged {
        // Give backend socket up to 500ms to deliver initial `.ready` snapshot so the new menu bar
        // icon reflects live protection status immediately upon handoff.
        let deadline = ContinuousClock.now + .milliseconds(500)
        while let self, self.store.connection != .connected, ContinuousClock.now < deadline {
          try? await Task.sleep(for: .milliseconds(25))
        }
      }
      guard let self else { return }

      let decision = await Task.detached(priority: .userInitiated) {
        QuietHandoffClient.exchangeReady(socketPath: ackSocket, timeoutMS: 5_000)
      }.value

      switch decision {
      case .go:
        handoffLog.notice("quiet_handoff_child_active pid=\(getpid())")
        if deferUnprivileged { self.recoverBackend() }
      case .abort:
        handoffLog.info("quiet_handoff_child_aborted pid=\(getpid())")
        self.menuBarController?.stop()
        self.powerForwarder.stop()
        Darwin.exit(0)
      case nil:
        // Guarantee zero double icons: stay alive only if parent already died; otherwise exit.
        let parentAlive = parentPID.map { kill($0, 0) == 0 || errno == EPERM } ?? false
        if parentAlive {
          handoffLog.error("quiet_handoff_child_ack_failed_parent_alive pid=\(getpid())")
          self.menuBarController?.stop()
          self.powerForwarder.stop()
          Darwin.exit(0)
        } else {
          handoffLog.notice("quiet_handoff_child_parent_gone_continuing pid=\(getpid())")
          if deferUnprivileged { self.recoverBackend() }
        }
      }
    }
  }
}
