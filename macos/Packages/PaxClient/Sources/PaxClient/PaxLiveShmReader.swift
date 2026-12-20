import Darwin
import Foundation

/// Zero-copy, lock-free Seqlock reader for `pax-engine`'s 4 KiB `live.shm` scalar page (Stage 3).
///
/// Layout matches Go `daemon/internal/shmring/live_shm.go` (little-endian arm64, 64B aligned).
/// Reading a consistent snapshot takes ~15 ns with zero syscalls, zero JSON parsing, and zero
/// socket wakeups when the network is idle or the screen is locked.
public final class PaxLiveShmReader: @unchecked Sendable {
  public static let pageSize = 4096
  public static let magic: UInt64 = 0x5041_584C_4956_4531  // "PAXLIVE1"
  public static let maxRoutes = 64
  private static let headerSize = 128
  private static let slotSize = 48

  public struct RouteSlot: Equatable, Sendable {
    public let tag: String
    public let routeHash: UInt64
    public let upload: UInt64
    public let download: UInt64
    public let rttMs: UInt32
    public let flags: UInt32

    public init(
      tag: String, routeHash: UInt64, upload: UInt64, download: UInt64,
      rttMs: UInt32, flags: UInt32
    ) {
      self.tag = tag
      self.routeHash = routeHash
      self.upload = upload
      self.download = download
      self.rttMs = rttMs
      self.flags = flags
    }
  }

  public struct Snapshot: Equatable, Sendable {
    public let updatedMs: Int64
    public let status: UInt32
    public let flags: UInt32
    public let sessionHash: UInt64
    public let selectedRouteHash: UInt64
    public let activeConns: UInt64
    public let uploadTotal: UInt64
    public let downloadTotal: UInt64
    public let proxyUpload: UInt64
    public let proxyDownload: UInt64
    public let directUpload: UInt64
    public let directDownload: UInt64
    public let uploadBps: UInt64
    public let downloadBps: UInt64
    public let routes: [RouteSlot]

    public init(
      updatedMs: Int64, status: UInt32, flags: UInt32, sessionHash: UInt64,
      selectedRouteHash: UInt64, activeConns: UInt64, uploadTotal: UInt64,
      downloadTotal: UInt64, proxyUpload: UInt64, proxyDownload: UInt64,
      directUpload: UInt64, directDownload: UInt64, uploadBps: UInt64,
      downloadBps: UInt64, routes: [RouteSlot]
    ) {
      self.updatedMs = updatedMs
      self.status = status
      self.flags = flags
      self.sessionHash = sessionHash
      self.selectedRouteHash = selectedRouteHash
      self.activeConns = activeConns
      self.uploadTotal = uploadTotal
      self.downloadTotal = downloadTotal
      self.proxyUpload = proxyUpload
      self.proxyDownload = proxyDownload
      self.directUpload = directUpload
      self.directDownload = directDownload
      self.uploadBps = uploadBps
      self.downloadBps = downloadBps
      self.routes = routes
    }

    public var isRunning: Bool { status == 2 || status == 3 }
    public var isFatal: Bool { status == 4 }
    public var connsKnown: Bool { (flags & (1 << 0)) != 0 }
    public var hasProblem: Bool { (flags & (1 << 1)) != 0 }
    public var isPaused: Bool { (flags & (1 << 2)) != 0 }
  }

  private let lock = NSLock()
  private let path: String
  private var mapped: UnsafeMutableRawPointer?
  private var mappedInode: ino_t = 0

  public init(path: String) {
    self.path = path
  }

  public convenience init(dataDirectory: String) {
    let p = (dataDirectory as NSString).appendingPathComponent("run/live.shm")
    self.init(path: p)
  }

  deinit {
    close()
  }

  public func close() {
    lock.lock()
    defer { lock.unlock() }
    unmapLocked()
  }

  /// Re-checks the inode on engine reconnect/restart without any periodic stat() polling.
  public func reattach() {
    lock.lock()
    defer { lock.unlock() }
    _ = ensureMappedLocked(forceStat: true)
  }

  private func unmapLocked() {
    if let ptr = mapped {
      munmap(ptr, Self.pageSize)
      mapped = nil
      mappedInode = 0
    }
  }

  private func ensureMappedLocked(forceStat: Bool = false) -> UnsafeRawPointer? {
    if !forceStat, let ptr = mapped {
      return UnsafeRawPointer(ptr)
    }
    var st = stat()
    guard stat(path, &st) == 0, st.st_size >= Self.pageSize else {
      unmapLocked()
      return nil
    }
    if let ptr = mapped, mappedInode == st.st_ino {
      return UnsafeRawPointer(ptr)
    }
    unmapLocked()
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }
    let ptr = mmap(nil, Self.pageSize, PROT_READ, MAP_SHARED, fd, 0)
    guard ptr != MAP_FAILED, let valid = ptr else { return nil }
    mapped = valid
    mappedInode = st.st_ino
    return UnsafeRawPointer(valid)
  }

  /// Reads a consistent scalar snapshot via Seqlock verification (~15 ns, 0 syscalls once mapped).
  public func read() -> Snapshot? {
    lock.lock()
    defer { lock.unlock() }
    guard var base = ensureMappedLocked(forceStat: false) else { return nil }
    if loadUInt64(base, offset: 0) != Self.magic {
      guard let remapped = ensureMappedLocked(forceStat: true),
        loadUInt64(remapped, offset: 0) == Self.magic
      else { return nil }
      base = remapped
    }

    for _ in 0..<8 {
      let s1 = loadAtomicSeq(base)
      if (s1 & 1) != 0 { continue }

      let updatedMs = Int64(bitPattern: loadUInt64(base, offset: 16))
      let status = loadUInt32(base, offset: 24)
      let flags = loadUInt32(base, offset: 28)
      let sessionHash = loadUInt64(base, offset: 32)
      let selectedRouteHash = loadUInt64(base, offset: 40)
      let activeConns = loadUInt64(base, offset: 48)
      let routeCount = min(Int(loadUInt32(base, offset: 56)), Self.maxRoutes)

      let uploadTotal = loadUInt64(base, offset: 64)
      let downloadTotal = loadUInt64(base, offset: 72)
      let proxyUpload = loadUInt64(base, offset: 80)
      let proxyDownload = loadUInt64(base, offset: 88)
      let directUpload = loadUInt64(base, offset: 96)
      let directDownload = loadUInt64(base, offset: 104)
      let uploadBps = loadUInt64(base, offset: 112)
      let downloadBps = loadUInt64(base, offset: 120)

      var routes: [RouteSlot] = []
      if routeCount > 0 {
        routes.reserveCapacity(routeCount)
        for i in 0..<routeCount {
          let off = Self.headerSize + i * Self.slotSize
          let rHash = loadUInt64(base, offset: off)
          let rUp = loadUInt64(base, offset: off + 8)
          let rDown = loadUInt64(base, offset: off + 16)
          let rRtt = loadUInt32(base, offset: off + 24)
          let rFlags = loadUInt32(base, offset: off + 28)
          let tag = loadFixedString(base, offset: off + 32, maxLength: 16)
          routes.append(
            RouteSlot(
              tag: tag, routeHash: rHash, upload: rUp, download: rDown, rttMs: rRtt, flags: rFlags))
        }
      }

      OSMemoryBarrier()
      let s2 = loadAtomicSeq(base)
      if s1 == s2 {
        return Snapshot(
          updatedMs: updatedMs, status: status, flags: flags, sessionHash: sessionHash,
          selectedRouteHash: selectedRouteHash, activeConns: activeConns,
          uploadTotal: uploadTotal, downloadTotal: downloadTotal,
          proxyUpload: proxyUpload, proxyDownload: proxyDownload,
          directUpload: directUpload, directDownload: directDownload,
          uploadBps: uploadBps, downloadBps: downloadBps, routes: routes)
      }
    }
    return nil
  }

  @inline(__always)
  private func loadAtomicSeq(_ base: UnsafeRawPointer) -> UInt64 {
    OSMemoryBarrier()
    return base.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
  }

  @inline(__always)
  private func loadUInt64(_ base: UnsafeRawPointer, offset: Int) -> UInt64 {
    UInt64(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
  }

  @inline(__always)
  private func loadUInt32(_ base: UnsafeRawPointer, offset: Int) -> UInt32 {
    UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
  }

  @inline(__always)
  private func loadFixedString(_ base: UnsafeRawPointer, offset: Int, maxLength: Int) -> String {
    let ptr = base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
    var len = 0
    while len < maxLength && ptr[len] != 0 { len += 1 }
    if len == 0 { return "" }
    return String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
  }
}
