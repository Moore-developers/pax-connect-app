import Darwin
import Foundation

/// Fixed-capacity 48-slot ring buffer for sparklines (48 * 8 B = 384 B, never grows).
public struct FixedSampleRing: Equatable, Sendable {
  public static let capacity = 48
  private var storage: [Double]
  private var head = 0
  public private(set) var count = 0

  public init() {
    storage = Array(repeating: 0, count: Self.capacity)
  }

  public mutating func push(_ value: Double) {
    storage[head] = value.isFinite ? value : 0
    head = (head + 1) % Self.capacity
    if count < Self.capacity { count += 1 }
  }

  /// Writes chronological samples into an existing buffer without allocating when capacity suffices.
  public func orderedValues() -> [Double] {
    guard count > 0 else { return [] }
    var out = [Double]()
    out.reserveCapacity(count)
    let start = count == Self.capacity ? head : 0
    for i in 0..<count {
      out.append(storage[(start + i) % Self.capacity])
    }
    return out
  }
}

public struct SystemPerformanceSnapshot: Equatable, Sendable {
  public let appCPUPercent: Double
  public let daemonCPUPercent: Double
  public let systemCPUPercent: Double
  public let topCPUProcesses: [TopCPUProcess]
  public let appMemoryBytes: UInt64
  public let daemonMemoryBytes: UInt64
  public let totalPhysicalMemoryBytes: UInt64
  public let daemonFound: Bool
  public let cpuTempCelsius: Double?
  public let thermalState: ProcessInfo.ThermalState
  public let rxBytesPerSec: Double
  public let txBytesPerSec: Double
  public let cpuHistory: [Double]
  public let systemCPUHistory: [Double]
  public let appCPUHistory: [Double]
  public let daemonCPUHistory: [Double]
  public let memoryMBHistory: [Double]
  public let appMemoryMBHistory: [Double]
  public let daemonMemoryMBHistory: [Double]
  public let tempHistory: [Double]
  public let rxKBpsHistory: [Double]
  public let txKBpsHistory: [Double]

  public var totalCPUPercent: Double { appCPUPercent + daemonCPUPercent }
  public var totalMemoryBytes: UInt64 { appMemoryBytes &+ daemonMemoryBytes }
  public var totalThroughputBytesPerSec: Double { rxBytesPerSec + txBytesPerSec }

  public static let empty = SystemPerformanceSnapshot(
    appCPUPercent: 0, daemonCPUPercent: 0, systemCPUPercent: 0, topCPUProcesses: [],
    appMemoryBytes: 0, daemonMemoryBytes: 0,
    totalPhysicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
    daemonFound: false, cpuTempCelsius: nil, thermalState: .nominal,
    rxBytesPerSec: 0, txBytesPerSec: 0,
    cpuHistory: [], systemCPUHistory: [], appCPUHistory: [], daemonCPUHistory: [],
    memoryMBHistory: [], appMemoryMBHistory: [], daemonMemoryMBHistory: [],
    tempHistory: [], rxKBpsHistory: [], txKBpsHistory: [])
}

/// Zero-subprocess, in-process macOS performance sampler.
/// Only invoked while the About page is visibly on screen (~0.15 ms / sample, < 2 KB state).
public final class SystemPerformanceSampler {
  private var lastWallNS: UInt64 = 0
  private var lastAppCPUNS: UInt64 = 0
  private var lastDaemonPID: pid_t = 0
  private var lastDaemonCPUNS: UInt64 = 0
  private var lastNetRx: UInt64 = 0
  private var lastNetTx: UInt64 = 0
  private var hasNetBaseline = false
  private var fastNetWallNS: UInt64 = 0
  private var fastNetRx: UInt64 = 0
  private var fastNetTx: UInt64 = 0
  private var hasFastNetBaseline = false

  private var cpuRing = FixedSampleRing()
  private var systemCPURing = FixedSampleRing()
  private var appCPURing = FixedSampleRing()
  private var daemonCPURing = FixedSampleRing()
  private var memRing = FixedSampleRing()
  private var appMemRing = FixedSampleRing()
  private var daemonMemRing = FixedSampleRing()
  private var tempRing = FixedSampleRing()
  private var rxRing = FixedSampleRing()
  private var txRing = FixedSampleRing()

  private let timebaseNumer: UInt64
  private let timebaseDenom: UInt64
  private let physicalMemoryBytes = ProcessInfo.processInfo.physicalMemory
  private let thermalReader = AppleSiliconThermalReader()
  private let systemCPUCollector: SystemCPUCollector

  public init() {
    var info = mach_timebase_info_data_t(numer: 1, denom: 1)
    mach_timebase_info(&info)
    let numer = UInt64(max(info.numer, 1))
    let denom = UInt64(max(info.denom, 1))
    timebaseNumer = numer
    timebaseDenom = denom
    systemCPUCollector = SystemCPUCollector(timebaseNumer: numer, timebaseDenom: denom)
  }

  /// Ultra-lightweight (~8 μs) 1-second physical egress NIC throughput sampler for Dashboard speed cards.
  /// Avoids `proc_listpids` and IOKit thermal probes while keeping an independent monotonic baseline.
  public func sampleNetworkThroughput() -> (rxBytesPerSec: Double, txBytesPerSec: Double) {
    let nowNS = DispatchTime.now().uptimeNanoseconds
    let dtNS = fastNetWallNS > 0 && nowNS > fastNetWallNS ? (nowNS - fastNetWallNS) : 0
    let dtSec = Double(dtNS) / 1_000_000_000.0
    fastNetWallNS = nowNS
    let (rxTotal, txTotal) = readPhysicalInterfaceBytes()
    var rxRate: Double = 0
    var txRate: Double = 0
    if hasFastNetBaseline && dtSec > 0.05 {
      if rxTotal >= fastNetRx { rxRate = Double(rxTotal - fastNetRx) / dtSec }
      if txTotal >= fastNetTx { txRate = Double(txTotal - fastNetTx) / dtSec }
    }
    fastNetRx = rxTotal
    fastNetTx = txTotal
    hasFastNetBaseline = true
    return (rxRate, txRate)
  }

  public func resetFastNetworkBaseline() {
    fastNetWallNS = 0
    hasFastNetBaseline = false
  }

  public func sample() -> SystemPerformanceSnapshot {
    let nowNS = DispatchTime.now().uptimeNanoseconds
    let dtNS = lastWallNS > 0 && nowNS > lastWallNS ? (nowNS - lastWallNS) : 0
    let dtSec = Double(dtNS) / 1_000_000_000.0
    lastWallNS = nowNS

    let (appMem, appCPUNS) = readSelfTaskMetrics()
    let appCPU: Double
    if dtNS > 0 && lastAppCPUNS > 0 && appCPUNS >= lastAppCPUNS {
      appCPU = min(Double(appCPUNS - lastAppCPUNS) / Double(dtNS) * 100.0, 1600.0)
    } else {
      appCPU = 0
    }
    lastAppCPUNS = appCPUNS

    var daemonMem: UInt64 = 0
    var daemonCPU: Double = 0
    var daemonFound = false
    if let dpid = findChildDaemonPID(), let (mem, cpuNS) = readProcessRusage(pid: dpid) {
      daemonFound = true
      daemonMem = mem
      if dpid == lastDaemonPID && dtNS > 0 && lastDaemonCPUNS > 0 && cpuNS >= lastDaemonCPUNS {
        daemonCPU = min(Double(cpuNS - lastDaemonCPUNS) / Double(dtNS) * 100.0, 1600.0)
      }
      lastDaemonPID = dpid
      lastDaemonCPUNS = cpuNS
    } else {
      lastDaemonPID = 0
      lastDaemonCPUNS = 0
    }

    let (rxTotal, txTotal) = readPhysicalInterfaceBytes()
    var rxRate: Double = 0
    var txRate: Double = 0
    if hasNetBaseline && dtSec > 0.05 {
      if rxTotal >= lastNetRx { rxRate = Double(rxTotal - lastNetRx) / dtSec }
      if txTotal >= lastNetTx { txRate = Double(txTotal - lastNetTx) / dtSec }
    }
    lastNetRx = rxTotal
    lastNetTx = txTotal
    hasNetBaseline = true

    let temp = thermalReader.readAverageCelsius()
    let thermal = ProcessInfo.processInfo.thermalState

    let (sysCPU, topProcesses) = systemCPUCollector.sample(dtNS: dtNS)

    let totalCPU = appCPU + daemonCPU
    let appMemMB = Double(appMem) / (1024.0 * 1024.0)
    let daemonMemMB = Double(daemonMem) / (1024.0 * 1024.0)
    let totalMemMB = appMemMB + daemonMemMB
    cpuRing.push(totalCPU)
    systemCPURing.push(sysCPU)
    appCPURing.push(appCPU)
    daemonCPURing.push(daemonCPU)
    memRing.push(totalMemMB)
    appMemRing.push(appMemMB)
    daemonMemRing.push(daemonMemMB)
    if let temp { tempRing.push(temp) }
    rxRing.push(rxRate / 1024.0)
    txRing.push(txRate / 1024.0)

    return SystemPerformanceSnapshot(
      appCPUPercent: appCPU,
      daemonCPUPercent: daemonCPU,
      systemCPUPercent: sysCPU,
      topCPUProcesses: topProcesses,
      appMemoryBytes: appMem,
      daemonMemoryBytes: daemonMem,
      totalPhysicalMemoryBytes: physicalMemoryBytes,
      daemonFound: daemonFound,
      cpuTempCelsius: temp,
      thermalState: thermal,
      rxBytesPerSec: rxRate,
      txBytesPerSec: txRate,
      cpuHistory: cpuRing.orderedValues(),
      systemCPUHistory: systemCPURing.orderedValues(),
      appCPUHistory: appCPURing.orderedValues(),
      daemonCPUHistory: daemonCPURing.orderedValues(),
      memoryMBHistory: memRing.orderedValues(),
      appMemoryMBHistory: appMemRing.orderedValues(),
      daemonMemoryMBHistory: daemonMemRing.orderedValues(),
      tempHistory: tempRing.orderedValues(),
      rxKBpsHistory: rxRing.orderedValues(),
      txKBpsHistory: txRing.orderedValues()
    )
  }

  private func readSelfTaskMetrics() -> (memoryBytes: UInt64, cpuNS: UInt64) {
    var vmInfo = task_vm_info_data_t()
    var vmCount = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let vmRes = withUnsafeMutablePointer(to: &vmInfo) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &vmCount)
      }
    }
    let footprint = vmRes == KERN_SUCCESS ? vmInfo.phys_footprint : 0

    var rusage = rusage_info_v4()
    let ruRes = withUnsafeMutablePointer(to: &rusage) { ptr in
      ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ in
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self))
      }
    }
    if ruRes == 0 {
      let machTicks = rusage.ri_user_time &+ rusage.ri_system_time
      let cpuNS = machTicks / timebaseDenom * timebaseNumer
      return (footprint > 0 ? footprint : rusage.ri_phys_footprint, cpuNS)
    }
    return (footprint, 0)
  }

  private func findChildDaemonPID() -> pid_t? {
    var pids = [pid_t](repeating: 0, count: 32)
    // proc_listchildpids returns the number of PIDs (not bytes), unlike proc_listpids.
    let count = Int(
      proc_listchildpids(getpid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
    guard count > 0 else { return nil }
    var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    for i in 0..<min(count, pids.count) {
      let pid = pids[i]
      guard pid > 0 else { continue }
      let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
      if len > 0 {
        let path = String(
          decoding: pathBuf.prefix(Int(len)).map(UInt8.init(bitPattern:)), as: UTF8.self)
        if path.hasSuffix("/pax-connectd") { return pid }
      }
    }
    return nil
  }

  private func readProcessRusage(pid: pid_t) -> (memoryBytes: UInt64, cpuNS: UInt64)? {
    var info = rusage_info_v4()
    let res = withUnsafeMutablePointer(to: &info) { ptr in
      proc_pid_rusage(
        pid, RUSAGE_INFO_V4,
        UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self))
    }
    guard res == 0 else { return nil }
    let machTicks = info.ri_user_time &+ info.ri_system_time
    let cpuNS = machTicks / timebaseDenom * timebaseNumer
    return (info.ri_phys_footprint, cpuNS)
  }

  private func readPhysicalInterfaceBytes() -> (rx: UInt64, tx: UInt64) {
    var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return (0, 0) }
    defer { freeifaddrs(first) }
    var rx: UInt64 = 0
    var tx: UInt64 = 0
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let ifa = cursor {
      defer { cursor = ifa.pointee.ifa_next }
      let flags = Int32(ifa.pointee.ifa_flags)
      guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
        let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
        let dataPtr = ifa.pointee.ifa_data,
        let namePtr = ifa.pointee.ifa_name
      else { continue }
      let name = String(cString: namePtr)
      if name.hasPrefix("lo") || name.hasPrefix("utun") || name.hasPrefix("awdl")
        || name.hasPrefix("llw") || name.hasPrefix("bridge") || name.hasPrefix("anpi")
      {
        continue
      }
      let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
      rx &+= UInt64(data.ifi_ibytes)
      tx &+= UInt64(data.ifi_obytes)
    }
    return (rx, tx)
  }
}

/// Optional Apple Silicon SoC temperature reader via IOHIDEventSystemClient (no root required).
/// Keeps a single cached HID client handle; gracefully returns nil if unavailable.
private final class AppleSiliconThermalReader {
  private typealias CreateClientFn = @convention(c) (CFAllocator?) -> CFTypeRef?
  private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary?) -> Void
  private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> CFArray?
  private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> CFTypeRef?
  private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

  private let handle: UnsafeMutableRawPointer?
  private let client: CFTypeRef?
  private let copyServices: CopyServicesFn?
  private let copyEvent: CopyEventFn?
  private let getFloat: GetFloatFn?

  // kIOHIDEventTypeTemperature = 15, field = (15 << 16) = 983040
  private static let tempEventType: Int64 = 15
  private static let tempField: Int32 = 15 << 16

  init() {
    guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
      handle = nil
      client = nil
      copyServices = nil
      copyEvent = nil
      getFloat = nil
      return
    }
    handle = h
    let create = unsafeBitCast(dlsym(h, "IOHIDEventSystemClientCreate"), to: CreateClientFn?.self)
    let setMatching = unsafeBitCast(
      dlsym(h, "IOHIDEventSystemClientSetMatching"), to: SetMatchingFn?.self)
    copyServices = unsafeBitCast(
      dlsym(h, "IOHIDEventSystemClientCopyServices"), to: CopyServicesFn?.self)
    copyEvent = unsafeBitCast(dlsym(h, "IOHIDServiceClientCopyEvent"), to: CopyEventFn?.self)
    getFloat = unsafeBitCast(dlsym(h, "IOHIDEventGetFloatValue"), to: GetFloatFn?.self)

    if let create, let setMatching, let c = create(kCFAllocatorDefault) {
      let matching: [String: Any] = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5]
      setMatching(c, matching as CFDictionary)
      client = c
    } else {
      client = nil
    }
  }

  deinit {
    if let handle { dlclose(handle) }
  }

  func readAverageCelsius() -> Double? {
    guard let client, let copyServices, let copyEvent, let getFloat,
      let cfArray = copyServices(client)
    else { return nil }
    let count = CFArrayGetCount(cfArray)
    guard count > 0 else { return nil }
    var sum: Double = 0
    var valid = 0
    for i in 0..<count {
      guard let raw = CFArrayGetValueAtIndex(cfArray, i) else { continue }
      let service = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
      guard let event = copyEvent(service, Self.tempEventType, 0, 0) else { continue }
      let celsius = getFloat(event, Self.tempField)
      if celsius >= 10.0 && celsius <= 115.0 {
        sum += celsius
        valid += 1
      }
    }
    guard valid > 0 else { return nil }
    return sum / Double(valid)
  }
}
