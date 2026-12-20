import Darwin
import Foundation

/// Zero-subprocess macOS system-wide CPU (0–100%) sampler using `host_statistics(HOST_CPU_LOAD_INFO)`.
/// Runs in ~0.02 ms with zero process-table scans and zero `/bin/ps` forks.
final class SystemCPUCollector {
  private var lastHostTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?

  init(timebaseNumer: UInt64, timebaseDenom: UInt64) {
    _ = timebaseNumer
    _ = timebaseDenom
  }

  /// Returns normalized whole-Mac CPU usage in 0...100.
  func sample(dtNS: UInt64) -> Double {
    _ = dtNS
    return readHostCPUPercent()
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
}
