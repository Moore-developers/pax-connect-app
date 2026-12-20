import Foundation

/// Structured JSONL diagnostics log for proxy toggles, privilege handover,
/// watchdog timeouts, and main-window release verification.
///
/// Writes to `<dataDir>/diagnostics/proxy-toggle.jsonl` (rotated at 512 KiB, 0600).
/// Never logs credentials or secrets.
public enum ProxyToggleDiagnostics {
  private static let maxBytes: UInt64 = 512 * 1024
  private static let queue = DispatchQueue(label: "dev.moore.pax.proxy-toggle-diag", qos: .utility)

  public static func record(
    event: String,
    toggleID: UInt64 = 0,
    fields: [String: String] = [:]
  ) {
    guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
    guard let root = PaxDataDirectory.rootURL() else { return }
    var entry = fields
    entry["event"] = event
    entry["ts"] = ISO8601DateFormatter().string(from: Date())
    if toggleID > 0 {
      entry["toggle_id"] = String(toggleID)
    }
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: entry, options: [.sortedKeys]),
      let line = String(data: data, encoding: .utf8)
    else { return }
    let dir = root.appendingPathComponent("diagnostics", isDirectory: true)
    let file = dir.appendingPathComponent("proxy-toggle.jsonl", isDirectory: false)
    let backup = dir.appendingPathComponent("proxy-toggle.jsonl.1", isDirectory: false)
    queue.async {
      let fm = FileManager.default
      try? fm.createDirectory(
        at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      if let attrs = try? fm.attributesOfItem(atPath: file.path),
        let size = attrs[.size] as? UInt64, size >= maxBytes
      {
        try? fm.removeItem(at: backup)
        try? fm.moveItem(at: file, to: backup)
      }
      let payload = Data((line + "\n").utf8)
      if !fm.fileExists(atPath: file.path) {
        fm.createFile(atPath: file.path, contents: payload, attributes: [.posixPermissions: 0o600])
        return
      }
      if let handle = try? FileHandle(forWritingTo: file) {
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: payload)
      }
    }
  }
}
