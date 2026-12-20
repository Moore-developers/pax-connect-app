import Foundation
import PaxClient

/// Fixed-size 32-bin logarithmic latency histogram matching Go `stats.LogHistogram32`.
public struct PaxLogHistogram32: Equatable, Sendable {
  public static let bounds: [UInt64] = [
    0, 1, 2, 4, 8, 12, 16, 24,
    36, 45, 56, 70, 87, 109, 136, 170,
    212, 265, 331, 414, 517, 646, 808, 1010,
    1263, 1578, 1973, 2466, 3082, 4815, 9404, UInt64.max,
  ]

  public var bins: [UInt64]

  public init() {
    self.bins = Array(repeating: 0, count: 32)
  }

  public var count: UInt64 {
    bins.reduce(0, +)
  }

  public var isEmpty: Bool {
    !bins.contains(where: { $0 != 0 })
  }

  public mutating func addCount(ms: UInt64, count: UInt64) {
    guard count > 0 else { return }
    let idx = Self.binIndex(for: ms)
    bins[idx] &+= count
  }

  public mutating func merge(_ other: PaxLogHistogram32) {
    for i in 0..<32 {
      bins[i] &+= other.bins[i]
    }
  }

  /// Zero-copy fast path: decodes a binary `0x01` histogram directly from SQLite's column pointer
  /// and merges it into `self` without allocating `Data` or `[UInt8]`.
  public mutating func mergeSQLiteBlob(_ ptr: UnsafeRawPointer, count: Int) {
    guard count > 0 else { return }
    let buf = UnsafeRawBufferPointer(start: ptr, count: count)
    if buf[0] == 0x01 {
      guard count >= 5 else { return }
      var mask: UInt32 =
        UInt32(buf[1])
        | (UInt32(buf[2]) << 8)
        | (UInt32(buf[3]) << 16)
        | (UInt32(buf[4]) << 24)
      var pos = 5
      while mask != 0 {
        let idx = Int(mask.trailingZeroBitCount)
        mask &= mask - 1
        var x: UInt64 = 0
        var s: UInt64 = 0
        var ok = false
        while pos < count {
          let b = buf[pos]
          pos += 1
          if b < 0x80 {
            x |= UInt64(b) << s
            ok = true
            break
          }
          x |= UInt64(b & 0x7f) << s
          s += 7
          if s >= 64 { return }
        }
        guard ok else { return }
        bins[idx] &+= x
      }
      return
    }
    if buf[0] == UInt8(ascii: "{") {
      merge(Self.decode(Data(bytes: ptr, count: count)))
    }
  }

  public func quantile(percentile: UInt64, maximum: UInt64) -> UInt64 {
    let n = count
    guard n > 0 else { return 0 }
    let rank = (n &* percentile &+ 99) / 100
    var seen: UInt64 = 0
    for i in 0..<32 {
      seen &+= bins[i]
      if seen >= rank {
        let bound = Self.bounds[i]
        return bound > maximum ? maximum : bound
      }
    }
    return maximum
  }

  public static func binIndex(for ms: UInt64) -> Int {
    if ms == 0 { return 0 }
    var lo = 1
    var hi = 31
    while lo < hi {
      let mid = (lo + hi) >> 1
      if bounds[mid] < ms {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    return lo
  }

  /// Decodes compact binary (version `0x01`) or legacy JSON `map[int]uint64` format.
  public static func decode(_ data: Data) -> PaxLogHistogram32 {
    var h = PaxLogHistogram32()
    guard !data.isEmpty else { return h }
    let bytes = [UInt8](data)
    if bytes[0] == 0x01 {
      guard bytes.count >= 5 else { return h }
      var mask: UInt32 =
        UInt32(bytes[1])
        | (UInt32(bytes[2]) << 8)
        | (UInt32(bytes[3]) << 16)
        | (UInt32(bytes[4]) << 24)
      var pos = 5
      while mask != 0 {
        let idx = Int(mask.trailingZeroBitCount)
        mask &= mask - 1
        guard let (val, next) = PaxBinaryCodec.readUvarint(bytes, from: pos) else { return h }
        pos = next
        h.bins[idx] = val
      }
      return h
    }
    if bytes[0] == UInt8(ascii: "{") {
      if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        for (k, v) in obj {
          guard let bin = Int(k), let cnt = (v as? NSNumber)?.uint64Value, cnt > 0 else {
            continue
          }
          let bound: UInt64 = bin <= 0 ? 0 : UInt64(ceil(pow(1.25, Double(bin - 1))))
          h.addCount(ms: bound, count: cnt)
        }
      }
    }
    return h
  }
}

/// Binary varint helpers matching Go `encoding/binary`.
enum PaxBinaryCodec {
  static func readUvarint(_ bytes: [UInt8], from start: Int) -> (UInt64, Int)? {
    var x: UInt64 = 0
    var s: UInt64 = 0
    var pos = start
    while pos < bytes.count {
      let b = bytes[pos]
      pos += 1
      if b < 0x80 {
        if pos - start > 10 || (pos - start == 10 && b > 1) { return nil }
        return (x | (UInt64(b) << s), pos)
      }
      x |= UInt64(b & 0x7f) << s
      s += 7
      if s >= 64 { return nil }
    }
    return nil
  }

  static func readVarint(_ bytes: [UInt8], from start: Int) -> (Int64, Int)? {
    guard let (ux, next) = readUvarint(bytes, from: start) else { return nil }
    var x = Int64(bitPattern: ux >> 1)
    if ux & 1 != 0 {
      x = ~x
    }
    return (x, next)
  }

  static func readString(_ bytes: [UInt8], from start: Int) -> (String, Int)? {
    guard let (len, next) = readUvarint(bytes, from: start) else { return nil }
    let count = Int(len)
    guard count >= 0, next + count <= bytes.count else { return nil }
    let str = String(decoding: bytes[next..<(next + count)], as: UTF8.self)
    return (str, next + count)
  }

  static func readBytes(_ bytes: [UInt8], from start: Int) -> (Data, Int)? {
    guard let (len, next) = readUvarint(bytes, from: start) else { return nil }
    let count = Int(len)
    guard count >= 0, next + count <= bytes.count else { return nil }
    return (Data(bytes[next..<(next + count)]), next + count)
  }
}

/// Decoded `rule_basis` summary for one traffic rollup row.
struct PaxDecodedRuleBasis {
  var bases: [TrafficBasis] = []
  var latestMatch: TrafficRoutingMatch? = nil
}

/// Decodes `rule_basis` BLOB (binary version `0x02` or legacy JSON) matching
/// Go `history_aggregate_basis_codec.go`.
enum PaxRuleBasisDecoder {
  static func decode(_ data: Data, direction: String) -> PaxDecodedRuleBasis {
    var result = PaxDecodedRuleBasis()
    guard !data.isEmpty else { return result }
    let bytes = [UInt8](data)
    if bytes[0] == 0x02 {
      var pos = 1
      guard let (count, nextPos) = PaxBinaryCodec.readUvarint(bytes, from: pos),
        count <= 65_536
      else { return result }
      pos = nextPos
      result.bases.reserveCapacity(Int(min(count, 32)))
      for _ in 0..<count {
        guard let (_, p1) = PaxBinaryCodec.readString(bytes, from: pos),
          let (rule, p2) = PaxBinaryCodec.readString(bytes, from: p1),
          let (source, p3) = PaxBinaryCodec.readString(bytes, from: p2),
          let (routeName, p4) = PaxBinaryCodec.readString(bytes, from: p3),
          let (conns, p5) = PaxBinaryCodec.readUvarint(bytes, from: p4),
          let (_, p6) = PaxBinaryCodec.readUvarint(bytes, from: p5),
          p6 < bytes.count
        else { break }
        let flags = bytes[p6]
        pos = p6 + 1

        if !rule.isEmpty || !source.isEmpty {
          var basis = TrafficBasis()
          basis.rule = rule
          basis.source = source
          basis.routeName = routeName
          basis.direction = direction
          basis.connections = conns
          result.bases.append(basis)
        }

        if flags & (1 << 1) != 0 {
          // Contribution block: 6 uvarints + 1 varint + bytes
          guard let (_, c1) = PaxBinaryCodec.readUvarint(bytes, from: pos),
            let (_, c2) = PaxBinaryCodec.readUvarint(bytes, from: c1),
            let (_, c3) = PaxBinaryCodec.readUvarint(bytes, from: c2),
            let (_, c4) = PaxBinaryCodec.readUvarint(bytes, from: c3),
            let (_, c5) = PaxBinaryCodec.readUvarint(bytes, from: c4),
            let (_, c6) = PaxBinaryCodec.readUvarint(bytes, from: c5),
            let (_, c7) = PaxBinaryCodec.readVarint(bytes, from: c6),
            let (_, c8) = PaxBinaryCodec.readBytes(bytes, from: c7)
          else { break }
          pos = c8
        }
        if flags & (1 << 2) != 0 {
          guard let (ns, m1) = PaxBinaryCodec.readVarint(bytes, from: pos),
            let (mRule, m2) = PaxBinaryCodec.readString(bytes, from: m1),
            let (mSource, m3) = PaxBinaryCodec.readString(bytes, from: m2),
            let (mAppID, m4) = PaxBinaryCodec.readString(bytes, from: m3),
            let (mApp, m5) = PaxBinaryCodec.readString(bytes, from: m4),
            let (mIdentity, m6) = PaxBinaryCodec.readString(bytes, from: m5),
            let (mDir, m7) = PaxBinaryCodec.readString(bytes, from: m6),
            let (mRoute, m8) = PaxBinaryCodec.readString(bytes, from: m7)
          else { break }
          pos = m8
          if ns > 0 {
            let at = Date(timeIntervalSince1970: Double(ns) / 1_000_000_000)
            let match = TrafficRoutingMatch(
              at: at, rule: mRule, source: mSource,
              applicationID: mAppID, application: mApp,
              identity: mIdentity, direction: mDir, routeName: mRoute
            )
            if result.latestMatch == nil || at >= result.latestMatch!.at {
              result.latestMatch = match
            }
          }
        }
        if flags & (1 << 3) != 0 {
          guard let (_, u1) = PaxBinaryCodec.readVarint(bytes, from: pos) else { break }
          pos = u1
        }
      }
      return result
    }
    return result
  }
}

/// Time window resolver matching Go `calendarWindow` plus explicit `3h`/`24h`/`7d`/`30d` aliases.
public struct PaxTrafficWindowSpec: Equatable, Sendable {
  public let window: String
  public let from: Date
  public let until: Date
  public let stepSeconds: Int64
  public let preferHourly: Bool
  public let preferDaily: Bool

  public static func resolve(
    window raw: String,
    until rawUntil: Date? = nil,
    calendar: Calendar = .current
  ) -> PaxTrafficWindowSpec {
    let at = rawUntil ?? Date()
    let startOfToday = calendar.startOfDay(for: at)
    switch raw {
    case "3h":
      return PaxTrafficWindowSpec(
        window: "3h", from: at.addingTimeInterval(-3 * 3600), until: at,
        stepSeconds: 300, preferHourly: false, preferDaily: false
      )
    case "hour":
      return PaxTrafficWindowSpec(
        window: "hour", from: at.addingTimeInterval(-3600), until: at,
        stepSeconds: 300, preferHourly: false, preferDaily: false
      )
    case "24h", "day":
      return PaxTrafficWindowSpec(
        window: raw, from: at.addingTimeInterval(-24 * 3600), until: at,
        stepSeconds: 3600, preferHourly: true, preferDaily: false
      )
    case "today", "":
      let elapsed = at.timeIntervalSince(startOfToday)
      let step: Int64 = elapsed > 12 * 3600 ? 900 : (elapsed > 3 * 3600 ? 600 : 300)
      return PaxTrafficWindowSpec(
        window: "today", from: startOfToday, until: at,
        stepSeconds: step, preferHourly: false, preferDaily: false
      )
    case "yesterday":
      let start = calendar.date(byAdding: .day, value: -1, to: startOfToday)
        ?? startOfToday.addingTimeInterval(-86_400)
      return PaxTrafficWindowSpec(
        window: "yesterday", from: start, until: startOfToday,
        stepSeconds: 3600, preferHourly: true, preferDaily: false
      )
    case "7d":
      return PaxTrafficWindowSpec(
        window: "7d", from: at.addingTimeInterval(-7 * 86_400), until: at,
        stepSeconds: 7200, preferHourly: true, preferDaily: false
      )
    case "week":
      let start = calendar.date(byAdding: .day, value: -6, to: startOfToday)
        ?? startOfToday.addingTimeInterval(-6 * 86_400)
      return PaxTrafficWindowSpec(
        window: "week", from: start, until: at,
        stepSeconds: 7200, preferHourly: true, preferDaily: false
      )
    case "30d":
      return PaxTrafficWindowSpec(
        window: "30d", from: at.addingTimeInterval(-30 * 86_400), until: at,
        stepSeconds: 86_400, preferHourly: true, preferDaily: true
      )
    case "month":
      let start = calendar.date(byAdding: .day, value: -29, to: startOfToday)
        ?? startOfToday.addingTimeInterval(-29 * 86_400)
      return PaxTrafficWindowSpec(
        window: "month", from: start, until: at,
        stepSeconds: 86_400, preferHourly: true, preferDaily: true
      )
    default:
      return PaxTrafficWindowSpec(
        window: raw, from: startOfToday, until: at,
        stepSeconds: 600, preferHourly: false, preferDaily: false
      )
    }
  }
}
