import CryptoKit
import Darwin
import Features
import Foundation
import PaxClient
import PaxCore

/// Zero-certificate macOS `/Library/LaunchDaemons` installer, upgrader, and uninstaller
/// for the unified single-process `pax-engine`.
///
/// Works cleanly under Ad-hoc signing (`codesign -s -`) with zero Apple Developer account,
/// zero `SMAppService`, and zero `NetworkExtension` entitlements: macOS `launchd` verifies
/// `root:wheel` ownership on the plist and helper binary and wakes `pax-engine` on demand
/// via Socket Activation (`/private/var/run/pax-engine.sock`).
@MainActor
enum EngineDaemonInstaller {
  static let label = "dev.moore.pax-engine"
  static let plistPath = "/Library/LaunchDaemons/dev.moore.pax-engine.plist"
  static let helperDir = "/Library/PrivilegedHelperTools"
  static let helperPath = "/Library/PrivilegedHelperTools/dev.moore.pax-engine"
  static let rulesetsPath = "/Library/PrivilegedHelperTools/dev.moore.pax-engine.rulesets"
  static let engineSocketPath = "/private/var/run/pax-engine.sock"
  static let logPath = "/private/var/run/pax-engine.log"

  /// Dedicated socket path for the temporary pre-auth `--unprivileged` engine so
  /// make-before-break handover never collides with the root `engine.sock`.
  static func unprivilegedSocketPath(dataDir: String) -> String {
    (dataDir as NSString).appendingPathComponent("run/engine-unpriv.sock")
  }

  /// Dedicated socket path for an isolated root engine (`PAX_DATA_DIR` / `make demo`).
  static func isolatedRootSocketPath(dataDir: String) -> String {
    (dataDir as NSString).appendingPathComponent("run/engine.sock")
  }

  /// True when the given Unix socket exists on disk.
  static func isSocketAvailable(at path: String = engineSocketPath) -> Bool {
    var st = stat()
    guard lstat(path, &st) == 0 else { return false }
    return (st.st_mode & S_IFMT) == S_IFSOCK
  }

  /// True when `/Library/LaunchDaemons` plist and `/Library/PrivilegedHelperTools` binary
  /// exist and match the SHA-256 digest of the bundled `pax-engine` executable.
  static func isInstalledAndCurrent(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
    guard FileManager.default.fileExists(atPath: plistPath),
      FileManager.default.fileExists(atPath: helperPath)
    else { return false }
    let bundled = bundleURL.appendingPathComponent("Contents/MacOS/pax-engine").path
    guard let want = sha256Hex(ofFileAt: bundled),
      let have = sha256Hex(ofFileAt: helperPath)
    else { return false }
    return want == have
  }

  /// True when a system LaunchDaemon is already installed and its helper binary differs
  /// from the `pax-engine` executable inside `bundleURL`.
  static func needsUpgrade(for bundleURL: URL) -> Bool {
    FileManager.default.fileExists(atPath: plistPath)
      && !isInstalledAndCurrent(bundleURL: bundleURL)
  }

  /// Validates the administrator password via `sudo` without mutating system state.
  static func verifySudoPassword(_ password: String) async throws {
    try await runSudoScript("true", password: password)
  }

  static func plistXML(mixedPort: Int = 17890) -> String {
    let adminGID: UInt32 = getgrnam("admin")?.pointee.gr_gid ?? 80
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Label</key>
      <string>\(label)</string>
      <key>ProgramArguments</key>
      <array>
        <string>\(helperPath)</string>
        <string>--engine</string>
        <string>--resources</string>
        <string>\(rulesetsPath)</string>
        <string>--mixed-port</string>
        <string>\(mixedPort)</string>
      </array>
      <key>Sockets</key>
      <dict>
        <key>EngineSocket</key>
        <dict>
          <key>SockPathName</key>
          <string>\(engineSocketPath)</string>
          <key>SockPathGroup</key>
          <integer>\(adminGID)</integer>
          <key>SockPathMode</key>
          <integer>432</integer>
          <key>SockType</key>
          <string>stream</string>
        </dict>
      </dict>
      <key>KeepAlive</key>
      <dict>
        <key>SuccessfulExit</key>
        <false/>
      </dict>
      <key>ProcessType</key>
      <string>Interactive</string>
      <key>StandardErrorPath</key>
      <string>\(logPath)</string>
    </dict>
    </plist>
    """
  }

  /// Atomically installs or upgrades `pax-engine` under `/Library/PrivilegedHelperTools` and
  /// bootstraps `/Library/LaunchDaemons/dev.moore.pax-engine.plist` using a single `sudo` pass,
  /// then confirms a live UDS `Hello` + `GetSnapshot` handshake before returning.
  static func installOrUpgrade(
    bundleURL: URL = Bundle.main.bundleURL,
    password: String?
  ) async throws {
    if password == nil && isInstalledAndCurrent(bundleURL: bundleURL) && isSocketAvailable() {
      if await probeEngineReady(socketPath: engineSocketPath) {
        return
      }
    }
    let bundledBin = bundleURL.appendingPathComponent("Contents/MacOS/pax-engine").path
    let bundledRules = bundleURL.appendingPathComponent("Contents/Resources/rulesets").path
    guard FileManager.default.isExecutableFile(atPath: bundledBin) else {
      throw AppSessionLaunchError(.invalidBundle, detail: "missing Contents/MacOS/pax-engine")
    }
    let tempPlist = FileManager.default.temporaryDirectory
      .appendingPathComponent("dev.moore.pax-engine.\(UUID().uuidString).plist")
    try plistXML().write(to: tempPlist, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: tempPlist) }

    let script = """
      set -eu
      mkdir -p -m 755 "\(helperDir)"
      install -o root -g wheel -m 755 "\(bundledBin)" "\(helperPath).tmp"
      mv -f "\(helperPath).tmp" "\(helperPath)"
      rm -rf "\(rulesetsPath).tmp"
      if [ -d "\(bundledRules)" ]; then
        cp -Rp "\(bundledRules)" "\(rulesetsPath).tmp"
        chown -R root:wheel "\(rulesetsPath).tmp"
        chmod -R a+rX,go-w "\(rulesetsPath).tmp"
        rm -rf "\(rulesetsPath)"
        mv -f "\(rulesetsPath).tmp" "\(rulesetsPath)"
      fi
      install -o root -g wheel -m 644 "\(tempPlist.path)" "\(plistPath)"
      launchctl bootout system/\(label) 2>/dev/null || true
      i=0
      while launchctl print system/\(label) >/dev/null 2>&1 && [ "$i" -lt 20 ]; do
        sleep 0.1
        i=$((i + 1))
      done
      launchctl bootstrap system "\(plistPath)"
      """
    try await runSudoScript(script, password: password)
    try await waitForEngineHandshake(socketPath: engineSocketPath, logPath: logPath)
  }

  /// Launches a temporary pre-auth unprivileged `pax-engine --unprivileged` child on its own
  /// `engine-unpriv.sock` so cold start requires ZERO password prompt and handover is make-before-break.
  static func launchUnprivilegedEngine(
    bundleURL: URL = Bundle.main.bundleURL,
    dataDir: String?,
    socketPath: String,
    ownerPID: Int32
  ) throws -> (process: Process, readyPipe: Pipe) {
    let bundledBin = bundleURL.appendingPathComponent("Contents/MacOS/pax-engine")
    let bundledRules = bundleURL.appendingPathComponent("Contents/Resources/rulesets").path
    guard FileManager.default.isExecutableFile(atPath: bundledBin.path) else {
      throw AppSessionLaunchError(.invalidBundle, detail: "missing Contents/MacOS/pax-engine")
    }
    let runDir = (socketPath as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(
      atPath: runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? FileManager.default.removeItem(atPath: socketPath)

    var args = [
      "--engine", "--unprivileged", "--ready-stdout",
      "--owner-pid", String(ownerPID),
      "--socket", socketPath,
      "--resources", bundledRules,
    ]
    if let dataDir, !dataDir.isEmpty {
      args += ["--data-dir", dataDir]
    }
    let readyPipe = Pipe()
    let proc = Process()
    proc.executableURL = bundledBin
    proc.arguments = args
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = readyPipe
    proc.standardError = FileHandle.nullDevice
    try proc.run()
    try? readyPipe.fileHandleForWriting.close()
    return (proc, readyPipe)
  }

  nonisolated static func waitUntilUnprivilegedReady(_ pipe: Pipe) async -> Bool {
    let readHandle = pipe.fileHandleForReading
    return await Task.detached(priority: .userInitiated) {
      let data = (try? readHandle.readToEnd()) ?? Data()
      try? readHandle.close()
      guard let text = String(data: data, encoding: .utf8) else { return false }
      return text.contains("READY")
    }.value
  }

  /// Gracefully terminates a superseded unprivileged engine off the MainActor (never blocking UI).
  nonisolated static func terminateUnprivilegedProcess(_ proc: Process, socketPath: String) {
    Task.detached(priority: .utility) {
      if proc.isRunning {
        proc.terminate()
        let deadline = Date().addingTimeInterval(0.6)
        while proc.isRunning && Date() < deadline {
          try? await Task.sleep(for: .milliseconds(25))
        }
        if proc.isRunning {
          _ = Darwin.kill(proc.processIdentifier, SIGKILL)
        }
      }
      try? FileManager.default.removeItem(atPath: socketPath)
    }
  }

  /// Starts a single isolated root `pax-engine` for `make demo` / `PAX_DATA_DIR` on `engine.sock`
  /// without touching `/Library/LaunchDaemons`, production user data, or the running unprivileged
  /// `engine-unpriv.sock` process. Verifies real UDS handshake before returning.
  static func startIsolatedRootEngine(
    bundleURL: URL = Bundle.main.bundleURL,
    dataDir: String,
    socketPath: String,
    password: String?
  ) async throws {
    let bundledBin = bundleURL.appendingPathComponent("Contents/MacOS/pax-engine").path
    let bundledRules = bundleURL.appendingPathComponent("Contents/Resources/rulesets").path
    guard FileManager.default.isExecutableFile(atPath: bundledBin) else {
      throw AppSessionLaunchError(.invalidBundle, detail: "missing Contents/MacOS/pax-engine")
    }
    let uid = getuid()
    let runDir = (socketPath as NSString).deletingLastPathComponent
    let logFile = (runDir as NSString).appendingPathComponent("engine.log")
    let script = """
      set -eu
      mkdir -p -m 755 "\(runDir)"
      chown \(uid):staff "\(runDir)" 2>/dev/null || true
      pkill -f "pax-engine --engine.*--socket \(socketPath) " 2>/dev/null || true
      rm -f "\(socketPath)"
      nohup "\(bundledBin)" --engine --owner-uid \(uid) --data-dir "\(dataDir)" --socket "\(socketPath)" --resources "\(bundledRules)" --mixed-port 17890 </dev/null >>"\(logFile)" 2>&1 &
      """
    try await runSudoScript(script, password: password)
    try await waitForEngineHandshake(socketPath: socketPath, logPath: logFile)
  }

  /// Cleanly removes `/Library/LaunchDaemons/dev.moore.pax-engine.plist` and helper files.
  static func uninstall(password: String?) async throws {
    let script = """
      set -eu
      launchctl bootout system/\(label) 2>/dev/null || true
      rm -f "\(plistPath)" "\(helperPath)" "\(engineSocketPath)" "\(logPath)"
      rm -rf "\(rulesetsPath)"
      """
    try await runSudoScript(script, password: password)
  }

  /// Builds native Settings UI actions for inspecting, installing, and uninstalling `pax-engine`.
  static func settingsActions(
    commandConnection: DaemonConnection,
    onAfterChange: @escaping @MainActor () -> Void
  ) -> EngineServiceActions {
    EngineServiceActions(
      status: {
        EngineServiceStatus(
          installed: FileManager.default.fileExists(atPath: plistPath),
          current: isInstalledAndCurrent(),
          socketAvailable: isSocketAvailable(),
          plistPath: plistPath
        )
      },
      installOrUpgrade: { password in
        try await installOrUpgrade(password: password)
        onAfterChange()
      },
      uninstall: { password in
        try? await commandConnection.shutdownAppSession()
        try await uninstall(password: password)
        onAfterChange()
      }
    )
  }

  private static func waitForEngineHandshake(
    socketPath: String,
    logPath: String,
    timeout: Duration = .seconds(5)
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if isSocketAvailable(at: socketPath), await probeEngineReady(socketPath: socketPath) {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    let tail = readTailLines(atPath: logPath, maxLines: 6)
    let summary =
      tail.isEmpty
      ? "engine handshake timed out on \(socketPath)"
      : "engine handshake timed out: \(tail)"
    ProxyToggleDiagnostics.record(
      event: "engine_handshake_timeout",
      fields: ["socket": socketPath, "detail": summary])
    throw AppSessionLaunchError(.launchFailed, detail: summary)
  }

  private static func probeEngineReady(socketPath: String) async -> Bool {
    let probe = DaemonConnection(socketPath: socketPath, clientVersion: "pax-probe/1.0")
    do {
      _ = try await probe.getSnapshot()
      return true
    } catch {
      return false
    }
  }

  private struct SudoResult: Sendable {
    let status: Int32
    let stderr: String
  }

  private static func runSudoScript(_ script: String, password: String?) async throws {
    if let password,
      password.utf8.count > 1024 || password.contains("\n") || password.contains("\r")
    {
      throw AppSessionLaunchError(.authenticationFailed, detail: "invalid password format")
    }
    let result: SudoResult = try await Task.detached(priority: .userInitiated) {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
      proc.arguments =
        (password == nil ? ["-n"] : ["-S", "-p", ""]) + ["--", "/bin/sh", "-c", script]
      let input = Pipe()
      let errPipe = Pipe()
      proc.standardInput = input
      proc.standardOutput = FileHandle.nullDevice
      proc.standardError = errPipe
      try proc.run()
      defer { try? input.fileHandleForWriting.close() }
      if let password {
        var data = Data((password + "\n").utf8)
        defer { data.resetBytes(in: data.startIndex..<data.endIndex) }
        try input.fileHandleForWriting.write(contentsOf: data)
      }
      try? input.fileHandleForWriting.close()
      let errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
      try? errPipe.fileHandleForReading.close()
      proc.waitUntilExit()
      let clipped = errData.prefix(4096)
      let text =
        String(data: clipped, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return SudoResult(status: proc.terminationStatus, stderr: text)
    }.value

    guard result.status == 0 else {
      let failure = classifySudoFailure(
        status: result.status, stderr: result.stderr, hadPassword: password != nil)
      let detail = sanitizeDiagnostic(
        status: result.status, stderr: result.stderr, password: password)
      if failure != .passwordRequired {
        ProxyToggleDiagnostics.record(
          event: "sudo_failed",
          fields: [
            "status": String(result.status),
            "failure": String(describing: failure),
            "detail": detail ?? "",
          ])
      }
      throw AppSessionLaunchError(failure, detail: failure == .passwordRequired ? nil : detail)
    }
  }

  private static func classifySudoFailure(
    status: Int32, stderr: String, hadPassword: Bool
  ) -> AppSessionFailure {
    let lower = stderr.lowercased()
    if lower.contains("not in the sudoers") || lower.contains("may not run sudo")
      || lower.contains("is not allowed to execute")
    {
      return .notAdministrator
    }
    if !hadPassword && status == 1 {
      return .passwordRequired
    }
    if hadPassword
      && (lower.contains("sorry, try again") || lower.contains("incorrect password")
        || lower.contains("authentication failure") || lower.contains("1 incorrect password"))
    {
      return .authenticationFailed
    }
    if status == 1 && hadPassword && stderr.isEmpty {
      return .authenticationFailed
    }
    return .launchFailed
  }

  private static func sanitizeDiagnostic(
    status: Int32, stderr: String, password: String?
  ) -> String? {
    var text = stderr
    if let password, !password.isEmpty {
      text = text.replacingOccurrences(of: password, with: "***")
    }
    let singleLine = text.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .prefix(4)
      .joined(separator: " | ")
    if singleLine.isEmpty {
      return "sudo exit=\(status)"
    }
    return "exit=\(status): \(String(singleLine.prefix(280)))"
  }

  private static func readTailLines(atPath path: String, maxLines: Int) -> String {
    guard let data = FileManager.default.contents(atPath: path),
      let text = String(data: data.suffix(8192), encoding: .utf8)
    else { return "" }
    return text.split(whereSeparator: \.isNewline)
      .suffix(maxLines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " | ")
  }

  private static func sha256Hex(ofFileAt path: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = handle.readData(ofLength: 65536)
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
