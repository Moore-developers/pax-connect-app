import CoreGraphics
import CryptoKit
import Darwin
import Foundation

/// 本地应用图标持久化 mmap 图集（64×64 @2x BGRA8888 premultipliedFirst）。
/// App 重启后直接从 mmap 零解码命中，彻底跳过 LaunchServices / IconServices XPC。
public final class AppIconAtlas: @unchecked Sendable {
  private static let magic: UInt64 = 0x3150_5041_5841_5050  // "PPAXAPP1"
  private static let version: UInt32 = 1
  private static let headerBytes = 16384
  private static let tableSlots = 1024
  private static let slotBytes = 32
  private static let tableBytes = tableSlots * slotBytes  // 32768
  private static let arenaSlots = 512
  private static let pixelBytes = 64 * 64 * 4  // 16384
  private static let tableOffset = headerBytes
  private static let arenaOffset = headerBytes + tableBytes
  private static let totalBytes = arenaOffset + arenaSlots * pixelBytes

  private static let hdrOffMagic = 0
  private static let hdrOffVersion = 8
  private static let hdrOffNextArena = 12

  private static let slotOffState = 0
  private static let slotOffArena = 4
  private static let slotOffKeyHi = 8
  private static let slotOffKeyLo = 16
  private static let slotOffMTime = 24

  private let path: String
  private let lock = NSLock()
  private var fd: Int32 = -1
  private var mapped: UnsafeMutableRawPointer?

  public static func defaultPath() -> String? {
    guard
      let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    else { return nil }
    let dir = cache.appendingPathComponent("Pax Connect/ObjectIcons/v1")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("app_icons.atlas").path
  }

  public init(path: String) {
    self.path = path
  }

  deinit {
    closeLocked()
  }

  public func lookup(key: String, expectedMTime: Int64? = nil) -> CGImage? {
    lock.lock()
    defer { lock.unlock() }
    guard let base = ensureMappedLocked() else { return nil }
    let (keyHi, keyLo) = Self.hashKey(key)
    let start = Int(keyHi & UInt64(Self.tableSlots - 1))
    for probe in 0..<32 {
      let i = (start + probe) & (Self.tableSlots - 1)
      let off = Self.tableOffset + i * Self.slotBytes
      let state = base.loadUnaligned(fromByteOffset: off + Self.slotOffState, as: UInt32.self)
      if state == 0 { return nil }
      let kHi = base.loadUnaligned(fromByteOffset: off + Self.slotOffKeyHi, as: UInt64.self)
      let kLo = base.loadUnaligned(fromByteOffset: off + Self.slotOffKeyLo, as: UInt64.self)
      if kHi != keyHi || kLo != keyLo { continue }
      if let expectedMTime {
        let mtime = base.loadUnaligned(fromByteOffset: off + Self.slotOffMTime, as: Int64.self)
        if mtime != expectedMTime { return nil }
      }
      let arenaSlot = Int(
        base.loadUnaligned(fromByteOffset: off + Self.slotOffArena, as: UInt32.self))
      guard arenaSlot >= 0 && arenaSlot < Self.arenaSlots else { return nil }
      let ptr = base.advanced(by: Self.arenaOffset + arenaSlot * Self.pixelBytes)
      let data = Data(bytes: ptr, count: Self.pixelBytes)
      return SiteIconAtlasReader.makeCGImage(bgra64: data)
    }
    return nil
  }

  public func store(key: String, mtime: Int64, bgra64: Data) {
    guard bgra64.count == Self.pixelBytes else { return }
    lock.lock()
    defer { lock.unlock() }
    guard let base = ensureMappedLocked() else { return }
    let (keyHi, keyLo) = Self.hashKey(key)
    let start = Int(keyHi & UInt64(Self.tableSlots - 1))
    var target = start
    var existingArena: UInt32?
    for probe in 0..<32 {
      let i = (start + probe) & (Self.tableSlots - 1)
      let off = Self.tableOffset + i * Self.slotBytes
      let state = base.loadUnaligned(fromByteOffset: off + Self.slotOffState, as: UInt32.self)
      if state == 0 {
        target = i
        break
      }
      let kHi = base.loadUnaligned(fromByteOffset: off + Self.slotOffKeyHi, as: UInt64.self)
      let kLo = base.loadUnaligned(fromByteOffset: off + Self.slotOffKeyLo, as: UInt64.self)
      if kHi == keyHi && kLo == keyLo {
        target = i
        existingArena = base.loadUnaligned(fromByteOffset: off + Self.slotOffArena, as: UInt32.self)
        break
      }
    }

    let arenaSlot: UInt32
    if let existingArena, Int(existingArena) < Self.arenaSlots {
      arenaSlot = existingArena
    } else {
      let next = base.loadUnaligned(fromByteOffset: Self.hdrOffNextArena, as: UInt32.self)
      arenaSlot = next % UInt32(Self.arenaSlots)
      base.storeBytes(of: next &+ 1, toByteOffset: Self.hdrOffNextArena, as: UInt32.self)
    }

    let arenaDst = base.advanced(by: Self.arenaOffset + Int(arenaSlot) * Self.pixelBytes)
    bgra64.withUnsafeBytes { src in
      if let p = src.baseAddress {
        memcpy(arenaDst, p, Self.pixelBytes)
      }
    }

    let off = Self.tableOffset + target * Self.slotBytes
    base.storeBytes(of: keyHi, toByteOffset: off + Self.slotOffKeyHi, as: UInt64.self)
    base.storeBytes(of: keyLo, toByteOffset: off + Self.slotOffKeyLo, as: UInt64.self)
    base.storeBytes(of: mtime, toByteOffset: off + Self.slotOffMTime, as: Int64.self)
    base.storeBytes(of: arenaSlot, toByteOffset: off + Self.slotOffArena, as: UInt32.self)
    base.storeBytes(of: UInt32(1), toByteOffset: off + Self.slotOffState, as: UInt32.self)
  }

  private func ensureMappedLocked() -> UnsafeMutableRawPointer? {
    if let mapped { return mapped }
    let opened = Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
    guard opened >= 0 else { return nil }
    var st = stat()
    guard fstat(opened, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
      Darwin.close(opened)
      return nil
    }
    let fresh = st.st_size != Self.totalBytes
    if fresh {
      guard ftruncate(opened, off_t(Self.totalBytes)) == 0 else {
        Darwin.close(opened)
        return nil
      }
    }
    let ptr = mmap(nil, Self.totalBytes, PROT_READ | PROT_WRITE, MAP_SHARED, opened, 0)
    guard ptr != MAP_FAILED, let ptr else {
      Darwin.close(opened)
      return nil
    }
    fd = opened
    mapped = ptr
    let valid =
      !fresh
      && ptr.loadUnaligned(fromByteOffset: Self.hdrOffMagic, as: UInt64.self) == Self.magic
      && ptr.loadUnaligned(fromByteOffset: Self.hdrOffVersion, as: UInt32.self) == Self.version
    if !valid {
      memset(ptr.advanced(by: Self.tableOffset), 0, Self.tableBytes)
      ptr.storeBytes(of: UInt32(0), toByteOffset: Self.hdrOffNextArena, as: UInt32.self)
      ptr.storeBytes(of: Self.version, toByteOffset: Self.hdrOffVersion, as: UInt32.self)
      ptr.storeBytes(of: Self.magic, toByteOffset: Self.hdrOffMagic, as: UInt64.self)
    }
    return ptr
  }

  private func closeLocked() {
    if let mapped {
      munmap(mapped, Self.totalBytes)
      self.mapped = nil
    }
    if fd >= 0 {
      Darwin.close(fd)
      fd = -1
    }
  }

  private static func hashKey(_ key: String) -> (UInt64, UInt64) {
    let digest = SHA256.hash(data: Data(key.utf8))
    return digest.withUnsafeBytes { raw in
      let hi = raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian
      let lo = raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian
      return (hi, lo)
    }
  }
}
