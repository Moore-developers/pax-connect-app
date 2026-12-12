import CoreGraphics
import CryptoKit
import Darwin
import Foundation

/// 只读 mmap 共享图集读取器，与 Go `daemon/internal/siteicon/atlas.go` 逐字节对齐。
/// 命中路径完全绕过 gRPC、JSON、Base64 与 PNG 解码，单次查表约 0.5 μs。
public final class SiteIconAtlasReader: @unchecked Sendable {
  public enum LookupResult: Sendable {
    case ready(CGImage, expiresAt: Date)
    case unavailable(expiresAt: Date)
    case miss
  }

  private static let expectedMagic: UInt64 = 0x314E_4F43_4958_4150  // "PAXICON1"
  private static let expectedVersion: UInt32 = 4
  private static let headerBytes = 16384
  private static let tableSlots = 2048
  private static let slotBytes = 32
  private static let tableBytes = tableSlots * slotBytes  // 65536
  private static let arenaSlots = 1024
  private static let pixelBytes = 64 * 64 * 4  // 16384 (BGRA8888 premultipliedFirst)
  private static let tableOffset = headerBytes
  private static let arenaOffset = headerBytes + tableBytes
  private static let totalBytes = arenaOffset + arenaSlots * pixelBytes

  private static let hdrOffMagic = 0
  private static let hdrOffVersion = 8
  private static let hdrOffTableCap = 12
  private static let hdrOffArenaCap = 16
  private static let hdrOffPixelBytes = 20
  private static let hdrOffGeneration = 24
  private static let hdrOffSeed0 = 32
  private static let hdrOffSeed1 = 40

  private static let slotOffSeq = 0
  private static let slotOffState = 4
  private static let slotOffKeyHi = 8
  private static let slotOffKeyLo = 16
  private static let slotOffExpires = 24
  private static let slotOffArena = 28

  private static let stateEmpty: UInt32 = 0
  private static let stateReady: UInt32 = 1
  private static let stateUnavailable: UInt32 = 2

  private static let colorSpace = CGColorSpaceCreateDeviceRGB()
  private static let bitmapInfo = CGBitmapInfo(
    rawValue: CGBitmapInfo.byteOrder32Little.rawValue
      | CGImageAlphaInfo.premultipliedFirst.rawValue
  )

  private let path: String
  private let lock = NSLock()
  private var fd: Int32 = -1
  private var mapped: UnsafeRawPointer?
  private var lastOpenAttempt: UInt64 = 0

  public static func defaultPath() -> String? {
    guard
      let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    else { return nil }
    return cache.appendingPathComponent("Pax Connect/ObjectIcons/v1/site_icons.atlas").path
  }

  public init(path: String) {
    self.path = path
  }

  deinit {
    unmapLocked()
  }

  /// 零锁热路径查询（内部仅在首次 mmap 映射时短暂加锁）。
  public func lookup(host rawHost: String, generation: UInt64, now: Date = Date()) -> LookupResult {
    let host = Self.normalizeHost(rawHost)
    guard !host.isEmpty else { return .miss }
    guard let base = ensureMapped() else { return .miss }

    // 1. 校验 Header 与隐私代际（atomic acquire 等价内存栅栏）。
    OSMemoryBarrier()
    guard
      base.loadUnaligned(fromByteOffset: Self.hdrOffMagic, as: UInt64.self) == Self.expectedMagic,
      base.loadUnaligned(fromByteOffset: Self.hdrOffVersion, as: UInt32.self)
        == Self.expectedVersion,
      base.loadUnaligned(fromByteOffset: Self.hdrOffTableCap, as: UInt32.self)
        == UInt32(Self.tableSlots),
      base.loadUnaligned(fromByteOffset: Self.hdrOffArenaCap, as: UInt32.self)
        == UInt32(Self.arenaSlots),
      base.loadUnaligned(fromByteOffset: Self.hdrOffPixelBytes, as: UInt32.self)
        == UInt32(Self.pixelBytes)
    else { return .miss }

    let gen1 = base.loadUnaligned(fromByteOffset: Self.hdrOffGeneration, as: UInt64.self)
    guard gen1 == generation else { return .miss }

    let seed0 = base.loadUnaligned(fromByteOffset: Self.hdrOffSeed0, as: UInt64.self)
    let seed1 = base.loadUnaligned(fromByteOffset: Self.hdrOffSeed1, as: UInt64.self)
    let (keyHi, keyLo) = Self.hashKey(seed0: seed0, seed1: seed1, host: host)

    let startIdx = Int(keyHi & UInt64(Self.tableSlots - 1))
    let nowUnix = Int64(now.timeIntervalSince1970)

    for probe in 0..<64 {
      let i = (startIdx + probe) & (Self.tableSlots - 1)
      let off = Self.tableOffset + i * Self.slotBytes

      let seq1 = base.loadUnaligned(fromByteOffset: off + Self.slotOffSeq, as: UInt32.self)
      OSMemoryBarrier()
      if seq1 & 1 == 1 {
        // 槽位正在写入，跳过本次查表让上层走异步路径。
        continue
      }
      let state = base.loadUnaligned(fromByteOffset: off + Self.slotOffState, as: UInt32.self)
      if state == Self.stateEmpty {
        return .miss
      }
      let kHi = base.loadUnaligned(fromByteOffset: off + Self.slotOffKeyHi, as: UInt64.self)
      let kLo = base.loadUnaligned(fromByteOffset: off + Self.slotOffKeyLo, as: UInt64.self)
      if kHi != keyHi || kLo != keyLo {
        continue
      }

      let expUnix = Int64(
        base.loadUnaligned(fromByteOffset: off + Self.slotOffExpires, as: UInt32.self))
      if expUnix <= nowUnix {
        return .miss
      }
      let expires = Date(timeIntervalSince1970: TimeInterval(expUnix))

      if state == Self.stateUnavailable {
        OSMemoryBarrier()
        let seq2 = base.loadUnaligned(fromByteOffset: off + Self.slotOffSeq, as: UInt32.self)
        let gen2 = base.loadUnaligned(fromByteOffset: Self.hdrOffGeneration, as: UInt64.self)
        if seq1 == seq2 && gen2 == generation {
          return .unavailable(expiresAt: expires)
        }
        return .miss
      }

      if state == Self.stateReady {
        let arenaSlot = Int(
          base.loadUnaligned(fromByteOffset: off + Self.slotOffArena, as: UInt32.self))
        guard arenaSlot >= 0 && arenaSlot < Self.arenaSlots else { return .miss }
        let arenaPtr = base.advanced(by: Self.arenaOffset + arenaSlot * Self.pixelBytes)
        // 16 KB 对齐拷贝 (~300 ns)，防止跨进程复用槽位造成画面撕裂。
        let pixelData = Data(bytes: arenaPtr, count: Self.pixelBytes)
        OSMemoryBarrier()
        let seq2 = base.loadUnaligned(fromByteOffset: off + Self.slotOffSeq, as: UInt32.self)
        let gen2 = base.loadUnaligned(fromByteOffset: Self.hdrOffGeneration, as: UInt64.self)
        guard seq1 == seq2, gen2 == generation else { return .miss }
        guard let cgImage = Self.makeCGImage(bgra64: pixelData) else { return .miss }
        return .ready(cgImage, expiresAt: expires)
      }
      return .miss
    }
    return .miss
  }

  /// 外部隐私失效或重连时主动重新打开映射（防止文件被重建替换 inode）。
  public func reopen() {
    lock.lock()
    unmapLocked()
    lastOpenAttempt = 0
    lock.unlock()
  }

  /// 后台预热已存在的图集索引页与已分配像素页（不触碰空槽位，消除首次读取缺页中断）。
  public func warmExistingPagesAsync() {
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self, let base = self.ensureMapped() else { return }
      let hdrAndTable = Self.headerBytes + Self.tableBytes
      _ = madvise(UnsafeMutableRawPointer(mutating: base), hdrAndTable, MADV_WILLNEED)
      let nextArena = Int(base.loadUnaligned(fromByteOffset: 48, as: UInt32.self))
      let used = min(Self.arenaSlots, max(0, nextArena))
      if used > 0 {
        let arenaPtr = UnsafeMutableRawPointer(mutating: base.advanced(by: Self.arenaOffset))
        _ = madvise(arenaPtr, used * Self.pixelBytes, MADV_WILLNEED)
      }
    }
  }

  private func ensureMapped() -> UnsafeRawPointer? {
    lock.lock()
    defer { lock.unlock() }
    if let mapped { return mapped }
    let nowNs = DispatchTime.now().uptimeNanoseconds
    if lastOpenAttempt != 0 && nowNs &- lastOpenAttempt < 2_000_000_000 {
      return nil
    }
    lastOpenAttempt = nowNs

    let opened = Darwin.open(path, O_RDONLY | O_NOFOLLOW)
    guard opened >= 0 else { return nil }
    var st = stat()
    guard fstat(opened, &st) == 0,
      (st.st_mode & S_IFMT) == S_IFREG,
      st.st_size == Self.totalBytes
    else {
      Darwin.close(opened)
      return nil
    }
    let ptr = mmap(nil, Self.totalBytes, PROT_READ, MAP_SHARED, opened, 0)
    guard ptr != MAP_FAILED, let ptr else {
      Darwin.close(opened)
      return nil
    }
    fd = opened
    mapped = UnsafeRawPointer(ptr)
    return mapped
  }

  private func unmapLocked() {
    if let mapped {
      munmap(UnsafeMutableRawPointer(mutating: mapped), Self.totalBytes)
      self.mapped = nil
    }
    if fd >= 0 {
      Darwin.close(fd)
      fd = -1
    }
  }

  private static func normalizeHost(_ raw: String) -> String {
    var s = raw.lowercased()
    while s.hasSuffix(".") { s.removeLast() }
    return s
  }

  private static func hashKey(seed0: UInt64, seed1: UInt64, host: String) -> (UInt64, UInt64) {
    var hasher = SHA256()
    var s0 = seed0.littleEndian
    var s1 = seed1.littleEndian
    withUnsafeBytes(of: &s0) { hasher.update(bufferPointer: $0) }
    withUnsafeBytes(of: &s1) { hasher.update(bufferPointer: $0) }
    host.withCString { ptr in
      hasher.update(bufferPointer: UnsafeRawBufferPointer(start: ptr, count: host.utf8.count))
    }
    let digest = hasher.finalize()
    return digest.withUnsafeBytes { raw in
      let hi = raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian
      let lo = raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian
      return (hi, lo)
    }
  }

  public static func makeCGImage(bgra64 data: Data) -> CGImage? {
    guard data.count == pixelBytes,
      let provider = CGDataProvider(data: data as CFData)
    else { return nil }
    return CGImage(
      width: 64, height: 64, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: 64 * 4, space: colorSpace, bitmapInfo: bitmapInfo,
      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
    )
  }
}
