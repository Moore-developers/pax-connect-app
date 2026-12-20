import Darwin
import Foundation
import SwiftProtobuf

/// Wire flags matching Go `daemon/internal/ipc/frame.go`.
public enum PaxFrameFlags {
  public static let request: UInt16 = 0x0000
  public static let response: UInt16 = 0x0001
  public static let error: UInt16 = 0x0002
  public static let push: UInt16 = 0x0004
}

public enum PaxFrameError: Error, Equatable, Sendable {
  case connectFailed(Int32)
  case closed
  case oversizedPayload(UInt32)
  case remote(String)
  case writeFailed(Int32)
  case timedOut

  /// Canonical status prefix parsed from Go `ipc.EncodeFrameError` (`"<code>:<message>"`).
  public var remoteCode: String {
    guard case .remote(let raw) = self else { return "" }
    if let idx = raw.firstIndex(of: ":") {
      let prefix = String(raw[..<idx])
      switch prefix {
      case "unavailable", "deadline_exceeded", "canceled", "permission_denied",
        "unauthenticated", "failed_precondition", "resource_exhausted",
        "invalid_argument", "unimplemented", "not_found", "internal":
        return prefix
      default:
        break
      }
    }
    return ""
  }

  /// Unpacked remote error message without the canonical status prefix.
  public var remoteMessage: String {
    guard case .remote(let raw) = self else { return "" }
    if !remoteCode.isEmpty, let idx = raw.firstIndex(of: ":") {
      return String(raw[raw.index(after: idx)...])
    }
    return raw
  }
}

struct FrameCallOptions: Sendable {
  static let defaults = FrameCallOptions()
  var timeout: Duration = .seconds(5)
}

/// Zero-gRPC, zero-SwiftNIO multiplexed binary frame client over a local Unix Domain Socket
/// (Pax Connect 2.0 M3). Wire format: `[4B Len][2B MsgType][4B ReqID][2B Flags][Payload]` (BE).
public actor PaxFrameClient {
  public static let headerBytes = 12
  public static let maxPayloadBytes: UInt32 = 16 * 1024 * 1024

  /// Derives the sibling raw-frame UDS path matching Go `ipc.FrameSocketPath`.
  /// Stage 2 single-process `engine.sock` / `pax-engine.sock` already speaks raw frames directly.
  public static func frameSocketPath(from socketPath: String) -> String {
    guard !socketPath.isEmpty else { return "" }
    let url = URL(fileURLWithPath: socketPath)
    let dir = url.deletingLastPathComponent().path
    let base = url.lastPathComponent
    if base == "engine.sock" || base == "engine-unpriv.sock" || base == "pax-engine.sock"
      || base.hasSuffix("-frame.sock")
    {
      return socketPath
    }
    let frameBase =
      base.hasSuffix(".sock")
      ? String(base.dropLast(5)) + "-frame.sock"
      : base + "-frame.sock"
    return (dir as NSString).appendingPathComponent(frameBase)
  }

  private var fd: Int32 = -1
  private var nextReqID: UInt32 = 0
  private var pending: [UInt32: CheckedContinuation<Data, Error>] = [:]
  private var closed = false
  private let readQueue = DispatchQueue(label: "dev.moore.pax.frame-read", qos: .userInitiated)
  private let onPush: (@Sendable (UInt16, Data) -> Void)?
  private let onDisconnect: (@Sendable () -> Void)?

  public init(
    socketPath: String,
    onPush: (@Sendable (UInt16, Data) -> Void)? = nil,
    onDisconnect: (@Sendable () -> Void)? = nil
  ) throws {
    self.onPush = onPush
    self.onDisconnect = onDisconnect
    let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard sock >= 0 else {
      throw PaxFrameError.connectFailed(errno)
    }
    var noSigPipe: Int32 = 1
    _ = setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard socketPath.utf8.count < maxLen else {
      Darwin.close(sock)
      throw PaxFrameError.connectFailed(ENAMETOOLONG)
    }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
      ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
        _ = socketPath.withCString { strncpy(dst, $0, maxLen - 1) }
      }
    }
    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let rc = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        Darwin.connect(sock, sa, addrLen)
      }
    }
    guard rc == 0 else {
      let err = errno
      Darwin.close(sock)
      throw PaxFrameError.connectFailed(err)
    }

    self.fd = sock
    startReadLoop(fd: sock)
  }

  /// Sends one multiplexed request frame and awaits its response payload with optional timeout.
  public func call(msgType: UInt16, payload: Data = Data(), timeout: Duration? = nil) async throws
    -> Data
  {
    guard !closed, fd >= 0 else { throw PaxFrameError.closed }
    guard payload.count <= Int(Self.maxPayloadBytes) else {
      throw PaxFrameError.oversizedPayload(UInt32(payload.count))
    }

    nextReqID &+= 1
    if nextReqID == 0 { nextReqID = 1 }
    let reqID = nextReqID
    let currentFD = fd

    var timerTask: Task<Void, Never>?
    if let timeout {
      timerTask = Task {
        try? await Task.sleep(for: timeout)
        if !Task.isCancelled {
          self.failPending(reqID: reqID, error: PaxFrameError.timedOut)
        }
      }
    }
    defer { timerTask?.cancel() }

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
          return
        }
        pending[reqID] = continuation
        do {
          try Self.writeFrame(
            fd: currentFD, msgType: msgType, reqID: reqID, flags: PaxFrameFlags.request,
            payload: payload)
        } catch {
          if let removed = pending.removeValue(forKey: reqID) {
            removed.resume(throwing: error)
          }
        }
      }
    } onCancel: {
      Task { await self.failPending(reqID: reqID, error: CancellationError()) }
    }
  }

  /// Sends a Protobuf request and decodes the Protobuf response over the raw frame transport.
  public func callProto<Req: SwiftProtobuf.Message, Resp: SwiftProtobuf.Message>(
    msgType: UInt16, request: Req, timeout: Duration = .seconds(5)
  ) async throws -> Resp {
    let payload = try request.serializedData()
    let raw = try await call(msgType: msgType, payload: payload, timeout: timeout)
    if raw.isEmpty { return Resp() }
    return try Resp(serializedBytes: raw)
  }

  /// Sends an empty-payload request and decodes the Protobuf response.
  public func callEmptyProto<Resp: SwiftProtobuf.Message>(
    msgType: UInt16, timeout: Duration = .seconds(5)
  ) async throws -> Resp {
    let raw = try await call(msgType: msgType, payload: Data(), timeout: timeout)
    if raw.isEmpty { return Resp() }
    return try Resp(serializedBytes: raw)
  }

  /// Sends a Protobuf request where the server returns an empty response.
  public func callProtoVoid<Req: SwiftProtobuf.Message>(
    msgType: UInt16, request: Req, timeout: Duration = .seconds(5)
  ) async throws {
    let payload = try request.serializedData()
    _ = try await call(msgType: msgType, payload: payload, timeout: timeout)
  }

  private func failPending(reqID: UInt32, error: Error) {
    if let cont = pending.removeValue(forKey: reqID) {
      cont.resume(throwing: error)
    }
  }

  public func close() {
    guard !closed else { return }
    closed = true
    if fd >= 0 {
      Darwin.shutdown(fd, SHUT_RDWR)
      Darwin.close(fd)
      fd = -1
    }
    failAllPending(PaxFrameError.closed)
  }

  private nonisolated func startReadLoop(fd: Int32) {
    readQueue.async { [weak self] in
      var header = [UInt8](repeating: 0, count: Self.headerBytes)
      while true {
        guard Self.readExact(fd: fd, into: &header, count: Self.headerBytes) else { break }
        let len =
          (UInt32(header[0]) << 24) | (UInt32(header[1]) << 16)
          | (UInt32(header[2]) << 8) | UInt32(header[3])
        let msgType = (UInt16(header[4]) << 8) | UInt16(header[5])
        let reqID =
          (UInt32(header[6]) << 24) | (UInt32(header[7]) << 16)
          | (UInt32(header[8]) << 8) | UInt32(header[9])
        let flags = (UInt16(header[10]) << 8) | UInt16(header[11])

        guard len <= Self.maxPayloadBytes else { break }
        var body = Data(count: Int(len))
        if len > 0 {
          let ok = body.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return Self.readExactRaw(fd: fd, into: base, count: Int(len))
          }
          guard ok else { break }
        }

        if (flags & PaxFrameFlags.push) != 0 || reqID == 0 {
          self?.onPush?(msgType, body)
          continue
        }
        guard let client = self else { break }
        Task {
          await client.deliverResponse(reqID: reqID, flags: flags, payload: body)
        }
      }
      guard let client = self else { return }
      Task {
        await client.handleDisconnect()
      }
    }
  }

  private func deliverResponse(reqID: UInt32, flags: UInt16, payload: Data) {
    guard let cont = pending.removeValue(forKey: reqID) else { return }
    if (flags & PaxFrameFlags.error) != 0 {
      let code = String(data: payload, encoding: .utf8) ?? "remote_error"
      cont.resume(throwing: PaxFrameError.remote(code))
    } else {
      cont.resume(returning: payload)
    }
  }

  private func handleDisconnect() {
    let wasOpen = !closed
    close()
    if wasOpen {
      onDisconnect?()
    }
  }

  private func failAllPending(_ error: Error) {
    let waiters = pending
    pending.removeAll()
    for (_, cont) in waiters {
      cont.resume(throwing: error)
    }
  }

  // MARK: - Low-Level POSIX I/O

  static func writeFrame(
    fd: Int32, msgType: UInt16, reqID: UInt32, flags: UInt16, payload: Data
  ) throws {
    let len = UInt32(payload.count)
    var frame = Data(capacity: Self.headerBytes + payload.count)
    var beLen = len.bigEndian
    var beType = msgType.bigEndian
    var beReq = reqID.bigEndian
    var beFlags = flags.bigEndian
    withUnsafeBytes(of: &beLen) { frame.append(contentsOf: $0) }
    withUnsafeBytes(of: &beType) { frame.append(contentsOf: $0) }
    withUnsafeBytes(of: &beReq) { frame.append(contentsOf: $0) }
    withUnsafeBytes(of: &beFlags) { frame.append(contentsOf: $0) }
    frame.append(payload)

    try frame.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var written = 0
      while written < frame.count {
        let n = Darwin.write(fd, base.advanced(by: written), frame.count - written)
        if n > 0 {
          written += n
        } else if n < 0 && errno == EINTR {
          continue
        } else {
          throw PaxFrameError.writeFailed(errno)
        }
      }
    }
  }

  private static func readExact(fd: Int32, into buf: inout [UInt8], count: Int) -> Bool {
    buf.withUnsafeMutableBytes { raw in
      guard let base = raw.baseAddress else { return false }
      return readExactRaw(fd: fd, into: base, count: count)
    }
  }

  private static func readExactRaw(fd: Int32, into base: UnsafeMutableRawPointer, count: Int) -> Bool {
    var offset = 0
    while offset < count {
      let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
      if n > 0 {
        offset += n
      } else if n < 0 && errno == EINTR {
        continue
      } else {
        return false
      }
    }
    return true
  }
}
