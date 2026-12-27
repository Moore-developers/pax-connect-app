import Darwin
import Foundation

/// Read-only `mmap`-backed binary string table for bundled language packs (`PAXLANG1`).
/// Replaces the ~475 KB `Dictionary<String, LanguageMessage>` + ~1 MB `Swift.StringStorage`
/// dirty heap footprint with 0 KB dirty memory (clean page-cache-backed VM pages) and
/// ~150 ns zero-allocation UTF-8 binary search.
public final class LanguagePackMmapTable: @unchecked Sendable {
  private static let magic: UInt64 = 0x3147_4E41_4C58_4150  // "PAXLANG1"
  private static let formatVersion: UInt32 = 1
  private static let headerBytes = 24
  private static let entryBytes = 24

  private let mapped: UnsafeRawPointer
  private let byteCount: Int
  public let entryCount: Int

  private init(mapped: UnsafeRawPointer, byteCount: Int, entryCount: Int) {
    self.mapped = mapped
    self.byteCount = byteCount
    self.entryCount = entryCount
  }

  deinit {
    munmap(UnsafeMutableRawPointer(mutating: mapped), byteCount)
  }

  /// Maps an existing `.paxbin` file read-only if header and entry bounds are valid.
  public static func open(at url: URL) -> LanguagePackMmapTable? {
    let fd = Darwin.open(url.path, O_RDONLY)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }

    var st = stat()
    guard fstat(fd, &st) == 0 else { return nil }
    let size = Int(st.st_size)
    guard size >= headerBytes, size <= 16 * 1024 * 1024 else { return nil }

    let ptr = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0)
    guard ptr != MAP_FAILED, let ptr else { return nil }
    let raw = UnsafeRawPointer(ptr)

    let magic = raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian
    let version = raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian
    let count = Int(raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian)
    let tableEnd = headerBytes + count * entryBytes
    guard magic == Self.magic, version == Self.formatVersion, count > 0, tableEnd <= size else {
      munmap(ptr, size)
      return nil
    }
    // Validate last entry offsets to guard against truncated cache files.
    let lastOff = headerBytes + (count - 1) * entryBytes
    let lastKeyEnd =
      Int(raw.loadUnaligned(fromByteOffset: lastOff, as: UInt32.self).littleEndian)
      + Int(raw.loadUnaligned(fromByteOffset: lastOff + 4, as: UInt16.self).littleEndian)
    let lastValEnd =
      Int(raw.loadUnaligned(fromByteOffset: lastOff + 8, as: UInt32.self).littleEndian)
      + Int(raw.loadUnaligned(fromByteOffset: lastOff + 12, as: UInt32.self).littleEndian)
    let lastOneEnd =
      Int(raw.loadUnaligned(fromByteOffset: lastOff + 16, as: UInt32.self).littleEndian)
      + Int(raw.loadUnaligned(fromByteOffset: lastOff + 20, as: UInt32.self).littleEndian)
    guard lastKeyEnd <= size, lastValEnd <= size, lastOneEnd <= size else {
      munmap(ptr, size)
      return nil
    }
    return LanguagePackMmapTable(mapped: raw, byteCount: size, entryCount: count)
  }

  /// Serializes `messages` into a compact sorted binary file atomically, then maps it read-only.
  public static func writeAndOpen(
    messages: [String: LanguageMessage], to url: URL
  ) -> LanguagePackMmapTable? {
    guard !messages.isEmpty else { return nil }
    let sorted = messages.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
    let count = sorted.count
    let stringPoolStart = headerBytes + count * entryBytes

    var estimatedPool = 0
    for (k, v) in sorted {
      estimatedPool += k.utf8.count
      switch v {
      case .text(let s): estimatedPool += s.utf8.count
      case .plural(let one, let other):
        estimatedPool += other.utf8.count + (one?.utf8.count ?? 0)
      }
    }

    var buf = Data()
    buf.reserveCapacity(stringPoolStart + estimatedPool)

    func appendLE<T: FixedWidthInteger>(_ value: T) {
      var le = value.littleEndian
      withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
    }

    // Header (24 bytes)
    appendLE(Self.magic)
    appendLE(Self.formatVersion)
    appendLE(UInt32(count))
    appendLE(UInt64(0))

    var pool = Data()
    pool.reserveCapacity(estimatedPool)

    // Sorted entry directory (24 bytes each)
    for (key, value) in sorted {
      let keyUTF8 = key.utf8
      guard keyUTF8.count <= Int(UInt16.max) else { return nil }
      let keyOff = UInt32(stringPoolStart + pool.count)
      pool.append(contentsOf: keyUTF8)

      switch value {
      case .text(let text):
        let valUTF8 = text.utf8
        let valOff = UInt32(stringPoolStart + pool.count)
        pool.append(contentsOf: valUTF8)
        appendLE(keyOff)
        appendLE(UInt16(keyUTF8.count))
        appendLE(UInt8(0))
        appendLE(UInt8(0))
        appendLE(valOff)
        appendLE(UInt32(valUTF8.count))
        appendLE(UInt32(0))
        appendLE(UInt32(0))
      case .plural(let one, let other):
        let otherUTF8 = other.utf8
        let valOff = UInt32(stringPoolStart + pool.count)
        pool.append(contentsOf: otherUTF8)
        let oneOff: UInt32
        let oneLen: UInt32
        if let one {
          let oneUTF8 = one.utf8
          oneOff = UInt32(stringPoolStart + pool.count)
          oneLen = UInt32(oneUTF8.count)
          pool.append(contentsOf: oneUTF8)
        } else {
          oneOff = 0
          oneLen = 0
        }
        appendLE(keyOff)
        appendLE(UInt16(keyUTF8.count))
        appendLE(UInt8(1))
        appendLE(UInt8(0))
        appendLE(valOff)
        appendLE(UInt32(otherUTF8.count))
        appendLE(oneOff)
        appendLE(oneLen)
      }
    }
    buf.append(pool)

    let dir = url.deletingLastPathComponent()
    try? FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let tmp = dir.appendingPathComponent(".lang-\(UUID().uuidString).paxbin.tmp")
    guard
      FileManager.default.createFile(
        atPath: tmp.path, contents: buf, attributes: [.posixPermissions: 0o600])
    else { return nil }
    do {
      _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    } catch {
      try? FileManager.default.removeItem(at: tmp)
      return nil
    }
    return open(at: url)
  }

  /// O(log N) UTF-8 byte-order binary search directly over read-only mapped bytes.
  public func lookup(_ key: String) -> LanguageMessage? {
    var mutableKey = key
    return mutableKey.withUTF8 { target in
      var lo = 0
      var hi = entryCount - 1
      let targetCount = target.count
      let targetBase = target.baseAddress
      while lo <= hi {
        let mid = lo + ((hi - lo) >> 1)
        let off = Self.headerBytes + mid * Self.entryBytes
        let keyOff = Int(mapped.loadUnaligned(fromByteOffset: off, as: UInt32.self).littleEndian)
        let keyLen = Int(
          mapped.loadUnaligned(fromByteOffset: off + 4, as: UInt16.self).littleEndian)
        guard keyOff + keyLen <= byteCount else { return nil }
        let cmpLen = min(keyLen, targetCount)
        let cmp: Int32
        if cmpLen == 0 {
          cmp = 0
        } else if let targetBase {
          cmp = memcmp(mapped.advanced(by: keyOff), targetBase, cmpLen)
        } else {
          cmp = 0
        }
        if cmp == 0 {
          if keyLen == targetCount {
            return decodeValue(atEntryOffset: off)
          }
          if keyLen < targetCount {
            lo = mid + 1
          } else {
            hi = mid - 1
          }
        } else if cmp < 0 {
          lo = mid + 1
        } else {
          hi = mid - 1
        }
      }
      return nil
    }
  }

  public func toDictionary() -> [String: LanguageMessage] {
    var out = [String: LanguageMessage]()
    out.reserveCapacity(entryCount)
    for i in 0..<entryCount {
      let off = Self.headerBytes + i * Self.entryBytes
      guard let key = decodeKey(atEntryOffset: off), let val = decodeValue(atEntryOffset: off)
      else { continue }
      out[key] = val
    }
    return out
  }

  public func browserSubset() -> [String: String] {
    var out: [String: String] = [:]
    let prefix = "browser."
    for i in 0..<entryCount {
      let off = Self.headerBytes + i * Self.entryBytes
      let keyOff = Int(mapped.loadUnaligned(fromByteOffset: off, as: UInt32.self).littleEndian)
      let keyLen = Int(mapped.loadUnaligned(fromByteOffset: off + 4, as: UInt16.self).littleEndian)
      guard keyLen > 8, keyOff + keyLen <= byteCount else { continue }
      // Fast check first byte 'b' before allocating Swift String.
      if mapped.load(fromByteOffset: keyOff, as: UInt8.self) != 0x62 { continue }
      guard let key = decodeKey(atEntryOffset: off), key.hasPrefix(prefix),
        case .text(let template)? = decodeValue(atEntryOffset: off)
      else { continue }
      out[key] = template
    }
    return out
  }

  private func decodeKey(atEntryOffset off: Int) -> String? {
    let keyOff = Int(mapped.loadUnaligned(fromByteOffset: off, as: UInt32.self).littleEndian)
    let keyLen = Int(mapped.loadUnaligned(fromByteOffset: off + 4, as: UInt16.self).littleEndian)
    guard keyOff + keyLen <= byteCount else { return nil }
    return decodeUTF8(offset: keyOff, length: keyLen)
  }

  private func decodeValue(atEntryOffset off: Int) -> LanguageMessage? {
    let kind = mapped.load(fromByteOffset: off + 6, as: UInt8.self)
    let valOff = Int(mapped.loadUnaligned(fromByteOffset: off + 8, as: UInt32.self).littleEndian)
    let valLen = Int(mapped.loadUnaligned(fromByteOffset: off + 12, as: UInt32.self).littleEndian)
    guard valOff + valLen <= byteCount, let main = decodeUTF8(offset: valOff, length: valLen) else {
      return nil
    }
    if kind == 0 {
      return .text(main)
    }
    let oneOff = Int(mapped.loadUnaligned(fromByteOffset: off + 16, as: UInt32.self).littleEndian)
    let oneLen = Int(mapped.loadUnaligned(fromByteOffset: off + 20, as: UInt32.self).littleEndian)
    if oneLen > 0, oneOff + oneLen <= byteCount,
      let one = decodeUTF8(offset: oneOff, length: oneLen)
    {
      return .plural(one: one, other: main)
    }
    return .plural(one: nil, other: main)
  }

  private func decodeUTF8(offset: Int, length: Int) -> String? {
    let buf = UnsafeBufferPointer(
      start: mapped.advanced(by: offset).assumingMemoryBound(to: UInt8.self),
      count: length)
    return String(decoding: buf, as: UTF8.self)
  }
}
