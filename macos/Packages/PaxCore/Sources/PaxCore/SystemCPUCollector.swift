import Darwin
import Foundation

/// One top CPU-consuming macOS application or process, normalized to total machine CPU (0–100%).
public struct TopCPUProcess: Equatable, Sendable {
  public let name: String
  public let cpuPercent: Double

  public init(name: String, cpuPercent: Double) {
    self.name = name
    self.cpuPercent = cpuPercent
  }
}

/// macOS system-wide CPU (0–100%) + real-time all-process Top 3 sampler.
/// - System CPU uses `host_statistics(HOST_CPU_LOAD_INFO)` (~0.02 ms, zero subprocess).
/// - Top 3 apps uses `/bin/ps -Aceo pcpu=,comm=` (setuid system binary that sees all macOS apps,
///   including hardened-runtime & root processes like WindowServer/Chrome/Cursor), throttled to
///   once every 2s while the About page is visible.
final class SystemCPUCollector {
  private var lastHostTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
  private var cachedTop: [TopCPUProcess] = []
  private var lastTopSampleTime: TimeInterval = 0
  private let coreCount: Double

  init(timebaseNumer: UInt64, timebaseDenom: UInt64) {
    _ = timebaseNumer
    _ = timebaseDenom
    self.coreCount = Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))
  }

  /// Returns (systemCPUPercent in 0...100, top 3 macOS apps normalized to 0...100).
  func sample(dtNS: UInt64) -> (systemPercent: Double, topProcesses: [TopCPUProcess]) {
    _ = dtNS
    let sysPct = readHostCPUPercent()
    let now = ProcessInfo.processInfo.systemUptime
    if cachedTop.isEmpty || (now - lastTopSampleTime) >= 1.9 {
      lastTopSampleTime = now
      let fresh = readAllProcessTop3()
      if !fresh.isEmpty { cachedTop = fresh }
    }
    return (sysPct, cachedTop)
  }

  private func readHostCPUPercent() -> Double {
    var load = host_cpu_load_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
    let res = withUnsafeMutablePointer(to: &load) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
        host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
      }
    }
    guard res == KERN_SUCCESS else { return 0 }
    let cur = (
      user: UInt64(load.cpu_ticks.0),
      system: UInt64(load.cpu_ticks.1),
      idle: UInt64(load.cpu_ticks.2),
      nice: UInt64(load.cpu_ticks.3)
    )
    defer { lastHostTicks = cur }
    guard let prev = lastHostTicks else { return 0 }
    let du = cur.user >= prev.user ? cur.user - prev.user : 0
    let ds = cur.system >= prev.system ? cur.system - prev.system : 0
    let di = cur.idle >= prev.idle ? cur.idle - prev.idle : 0
    let dn = cur.nice >= prev.nice ? cur.nice - prev.nice : 0
    let total = du + ds + di + dn
    guard total > 0 else { return 0 }
    return min(max(Double(du + ds + dn) / Double(total) * 100.0, 0), 100.0)
  }

  private func readAllProcessTop3() -> [TopCPUProcess] {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/ps")
    proc.arguments = ["-Aceo", "pcpu=,comm="]
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = FileHandle.nullDevice
    do {
      try proc.run()
    } catch {
      return []
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return [] }

    var byApp: [String: Double] = [:]
    for rawLine in text.split(separator: "\n") {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      guard let sepIdx = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
      let pctStr = String(line[..<sepIdx])
      guard let rawPct = Double(pctStr), rawPct > 0 else { continue }
      let comm = line[sepIdx...].trimmingCharacters(in: .whitespaces)
      guard !comm.isEmpty, comm != "ps" else { continue }

      let appName = Self.normalizeAppName(comm)
      byApp[appName, default: 0] += rawPct / coreCount
    }

    guard !byApp.isEmpty else { return [] }
    return byApp
      .sorted { a, b in
        if a.value != b.value { return a.value > b.value }
        return a.key < b.key
      }
      .prefix(3)
      .map { TopCPUProcess(name: $0.key, cpuPercent: min($0.value, 100.0)) }
  }

  /// Merges multi-process helper variants (e.g. "Google Chrome Helper (Renderer)") into "Google Chrome".
  private static func normalizeAppName(_ comm: String) -> String {
    var name = comm
    if let range = name.range(of: " Helper") {
      let prefix = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
      if !prefix.isEmpty { name = prefix }
    }
    if let range = name.range(of: ".app") {
      let prefix = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
      if !prefix.isEmpty { name = prefix }
    }
    return name
  }
}
