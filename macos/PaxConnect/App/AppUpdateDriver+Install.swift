import AppKit
import Darwin
import Foundation
import PaxCore

extension AppUpdateDriver {
  func performInstall(feed: AppUpdateFeed, artifacts: AppUpdateStagedArtifacts)
    async throws -> AppUpdateInstallOutcome
  {
    let context = language()
    let currentApp = Bundle.main.bundleURL
    let parentDir = currentApp.deletingLastPathComponent()
    let canReplaceInPlace =
      artifacts.stagedApp != nil
      && currentApp.pathExtension == "app"
      && FileManager.default.isWritableFile(atPath: parentDir.path)
      && !currentApp.path.hasPrefix("/Volumes/")

    let needsDaemonUpgrade =
      canReplaceInPlace
      && artifacts.stagedApp.map { EngineDaemonInstaller.needsUpgrade(for: $0) } == true

    var verifiedPassword: String?
    if needsDaemonUpgrade {
      guard
        let password = await promptForDaemonUpgradePassword(
          version: feed.version, proxyActive: connection.proxyEnabled, context: context)
      else {
        return .cancelled
      }
      verifiedPassword = password
    } else if connection.proxyEnabled {
      let alert = NSAlert()
      alert.messageText = context.text("about.update.confirm_title", ["version": feed.version])
      alert.informativeText = context.text("about.update.confirm_proxy_detail")
      alert.addButton(withTitle: context.text("about.update.restart_now"))
      alert.addButton(withTitle: context.text("common.cancel"))
      if alert.runModal() != .alertFirstButtonReturn {
        return .cancelled
      }
    }

    guard canReplaceInPlace, let stagedApp = artifacts.stagedApp else {
      NSWorkspace.shared.open(artifacts.verifiedDMG)
      return .openedDMG
    }
    if let password = verifiedPassword {
      await prepareForExit()
      try await EngineDaemonInstaller.installOrUpgrade(bundleURL: stagedApp, password: password)
      try spawnAndTerminate(
        currentApp: currentApp, stagedApp: stagedApp, fallbackDMG: artifacts.verifiedDMG,
        logFileOverride: nil)
      return .terminating
    }
    try await executeAtomicSwapAndExit(
      currentApp: currentApp, stagedApp: stagedApp, fallbackDMG: artifacts.verifiedDMG,
      logFileOverride: nil)
    return .terminating
  }

  /// Combines update confirmation (and proxy notice when active) with one-time sudo
  /// authorization so updating the app and matching `pax-engine` happens in one step.
  private func promptForDaemonUpgradePassword(
    version: String, proxyActive: Bool, context: PresentationContext
  ) async -> String? {
    let en = context.language == .english
    var retryHint = ""
    while true {
      let alert = NSAlert()
      alert.alertStyle = .informational
      alert.messageText = context.text("about.update.confirm_title", ["version": version])
      let baseDetail =
        en
        ? "This update also upgrades the system background engine (pax-engine). Enter your administrator password once to update both together and restart."
        : "本次更新同时包含后台引擎（pax-engine）升级。请输入一次管理员密码，将应用与后台服务一并更新并重启。"
      let proxyNote = proxyActive ? ("\n" + context.text("about.update.confirm_proxy_detail")) : ""
      alert.informativeText = baseDetail + proxyNote + retryHint
      let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
      field.placeholderString = en ? "Administrator password" : "管理员密码"
      alert.accessoryView = field
      alert.addButton(withTitle: context.text("about.update.restart_now"))
      alert.addButton(withTitle: context.text("common.cancel"))
      alert.window.initialFirstResponder = field
      guard alert.runModal() == .alertFirstButtonReturn else { return nil }
      let pwd = field.stringValue
      field.stringValue = ""
      guard !pwd.isEmpty else {
        retryHint = en ? "\n\nPassword is required." : "\n\n请输入管理员密码。"
        continue
      }
      do {
        try await EngineDaemonInstaller.verifySudoPassword(pwd)
        return pwd
      } catch let err as AppSessionLaunchError where err.failure == .authenticationFailed {
        retryHint = en ? "\n\nIncorrect password. Please try again." : "\n\n密码不正确，请重试。"
        continue
      } catch {
        retryHint =
          en
          ? "\n\nAuthorization failed: \(error.localizedDescription)"
          : "\n\n授权校验失败，请重试。"
        continue
      }
    }
  }

  func performInstallForSelfTest(stagedApp: URL, logFileOverride: String?) async throws {
    try await executeAtomicSwapAndExit(
      currentApp: Bundle.main.bundleURL, stagedApp: stagedApp, fallbackDMG: nil,
      logFileOverride: logFileOverride)
  }

  private func executeAtomicSwapAndExit(
    currentApp: URL, stagedApp: URL, fallbackDMG: URL?, logFileOverride: String?
  ) async throws {
    // 1. Explicitly shut down daemon/core/network in the normal RunLoop BEFORE exit,
    //    so AppDelegate.applicationShouldTerminate synchronously returns .terminateNow.
    await prepareForExit()
    // 2. Spawn observable, self-healing swapper and trigger exit.
    try spawnAndTerminate(
      currentApp: currentApp, stagedApp: stagedApp, fallbackDMG: fallbackDMG,
      logFileOverride: logFileOverride)
  }

  private func spawnAndTerminate(
    currentApp: URL, stagedApp: URL, fallbackDMG: URL?, logFileOverride: String?
  ) throws {
    let logPath = logFileOverride ?? Self.defaultUpdaterLogPath()
    try spawnAtomicSwapper(
      pid: ProcessInfo.processInfo.processIdentifier, currentApp: currentApp,
      stagedApp: stagedApp, fallbackDMG: fallbackDMG, logPath: logPath)
    // Trigger synchronous .terminateNow on RunLoop.main (outside DispatchQueue.main),
    // plus a 3s non-main-queue hard fuse since teardown is already complete.
    NSApp.perform(
      #selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0, inModes: [.common])
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3) {
      Darwin._exit(0)
    }
  }

  private static func defaultUpdaterLogPath() -> String {
    let logs = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Logs/Pax Connect", isDirectory: true)
    try? FileManager.default.createDirectory(
      at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return logs.appendingPathComponent("updater.log").path
  }

  private func spawnAtomicSwapper(
    pid: Int32, currentApp: URL, stagedApp: URL, fallbackDMG: URL?, logPath: String
  ) throws {
    let script = """
      PID="$1"
      TARGET="$2"
      STAGED="$3"
      FALLBACK_DMG="$4"
      LOG="$5"
      STAGE_DIR="$(dirname "$STAGED")"
      BACKUP="${TARGET}.pax-update-backup"
      log() { printf '%s [pax-updater] %s\\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$1" >> "$LOG" 2>/dev/null || true; }
      log "start pid=$PID target=$TARGET staged=$STAGED"
      i=0
      while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 150 ]; do
        sleep 0.2
        i=$((i + 1))
      done
      if kill -0 "$PID" 2>/dev/null; then
        log "error=timeout_waiting_pid pid=$PID"
        [ -n "$FALLBACK_DMG" ] && open "$FALLBACK_DMG" >/dev/null 2>&1 || true
        exit 1
      fi
      log "pid_exited after_ticks=$i"
      rm -rf "$BACKUP"
      if ! mv "$TARGET" "$BACKUP" 2>>"$LOG"; then
        log "error=backup_mv_failed"
        open -n "$TARGET" >/dev/null 2>&1 || true
        [ -n "$FALLBACK_DMG" ] && open "$FALLBACK_DMG" >/dev/null 2>&1 || true
        exit 1
      fi
      if ! mv "$STAGED" "$TARGET" 2>>"$LOG"; then
        log "error=stage_mv_failed rolling_back"
        mv "$BACKUP" "$TARGET" 2>>"$LOG" || true
        open -n "$TARGET" >/dev/null 2>&1 || true
        [ -n "$FALLBACK_DMG" ] && open "$FALLBACK_DMG" >/dev/null 2>&1 || true
        exit 1
      fi
      log "swap_ok"
      if open -n "$TARGET" 2>>"$LOG"; then
        log "relaunch_ok"
        rm -rf "$BACKUP" "$STAGE_DIR"
      else
        log "error=relaunch_failed rolling_back"
        rm -rf "$TARGET"
        mv "$BACKUP" "$TARGET" 2>>"$LOG" || true
        open -n "$TARGET" >/dev/null 2>&1 || true
        [ -n "$FALLBACK_DMG" ] && open "$FALLBACK_DMG" >/dev/null 2>&1 || true
        exit 1
      fi
      """
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/sh")
    proc.arguments = [
      "-c", script, "pax-updater",
      String(pid), currentApp.path, stagedApp.path, fallbackDMG?.path ?? "", logPath,
    ]
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    try proc.run()
  }
}
