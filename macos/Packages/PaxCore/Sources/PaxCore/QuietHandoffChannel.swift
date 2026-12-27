import Darwin
import Foundation

/// Two-phase commit decision returned by the parent `PaxConnect` process during quiet
/// `--menubar-only` self-relaunch handoff.
public enum QuietHandoffDecision: String, Equatable, Sendable {
  case go = "GO"
  case abort = "ABORT"
}

/// Pure policy inputs deciding whether a closed-window `PaxConnect` process may safely hand off
/// to a fresh `--menubar-only` instance without interrupting the user or background traffic.
public struct QuietHandoffPolicy: Equatable, Sendable {
  public var hasMaterializedMainWindow: Bool
  public var hasOpenWindow: Bool
  public var usesDemoWorkbench: Bool
  public var isTerminating: Bool
  public var isAuthorizing: Bool
  public var ownsUnprivilegedEngine: Bool
  public var isProxyTransitioning: Bool
  public var isMenuBarBusy: Bool
  public var disabledByEnvironment: Bool

  public init(
    hasMaterializedMainWindow: Bool,
    hasOpenWindow: Bool,
    usesDemoWorkbench: Bool,
    isTerminating: Bool,
    isAuthorizing: Bool,
    ownsUnprivilegedEngine: Bool,
    isProxyTransitioning: Bool,
    isMenuBarBusy: Bool,
    disabledByEnvironment: Bool
  ) {
    self.hasMaterializedMainWindow = hasMaterializedMainWindow
    self.hasOpenWindow = hasOpenWindow
    self.usesDemoWorkbench = usesDemoWorkbench
    self.isTerminating = isTerminating
    self.isAuthorizing = isAuthorizing
    self.ownsUnprivilegedEngine = ownsUnprivilegedEngine
    self.isProxyTransitioning = isProxyTransitioning
    self.isMenuBarBusy = isMenuBarBusy
    self.disabledByEnvironment = disabledByEnvironment
  }

  public enum Outcome: Equatable, Sendable {
    case proceed
    case deferRetry
    case skip
  }

  public func evaluate() -> Outcome {
    if disabledByEnvironment || !hasMaterializedMainWindow || hasOpenWindow || usesDemoWorkbench
      || isTerminating
    {
      return .skip
    }
    if isAuthorizing || isProxyTransitioning || isMenuBarBusy {
      return .deferRetry
    }
    return .proceed
  }
}

/// Single-use private `0o600` Unix stream socket for deterministic make-before-break handoff
/// (`child -> "READY\n"` → `parent -> "GO\n" | "ABORT\n"`). Zero polling, hard timeout bounded.
public final class QuietHandoffServer: @unchecked Sendable {
  public let socketPath: String
  private var listenFD: Int32
  private var acceptedFD: Int32 = -1

  public init?() {
    let dir = NSTemporaryDirectory()
    let nonce = String(UUID().uuidString.prefix(8)).lowercased()
    let path = (dir as NSString).appendingPathComponent("pax-ho-\(getpid())-\(nonce).sock")
    guard path.utf8.count < 100 else { return nil }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
      raw.initializeMemory(as: UInt8.self, repeating: 0)
      for (i, b) in pathBytes.enumerated() where i < raw.count - 1 {
        raw[i] = b
      }
    }
    _ = Darwin.unlink(path)
    let bound = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0 else {
      Darwin.close(fd)
      return nil
    }
    _ = Darwin.chmod(path, 0o600)
    guard Darwin.listen(fd, 2) == 0 else {
      Darwin.close(fd)
      _ = Darwin.unlink(path)
      return nil
    }
    self.socketPath = path
    self.listenFD = fd
  }

  deinit {
    cleanup()
  }

  /// Blocks the calling background thread until the child sends `"READY\n"` or `timeoutMS` elapses.
  public func waitForReady(timeoutMS: Int32) -> Bool {
    guard listenFD >= 0 else { return false }
    guard waitReadable(fd: listenFD, timeoutMS: timeoutMS) else { return false }
    let client = Darwin.accept(listenFD, nil, nil)
    guard client >= 0 else { return false }
    acceptedFD = client
    guard let line = readLine(fd: client, timeoutMS: max(500, timeoutMS)) else {
      closeAccepted()
      return false
    }
    return line == "READY"
  }

  /// Delivers the final commit (`GO`) or rollback (`ABORT`) decision to the connected child.
  @discardableResult
  public func sendDecision(_ decision: QuietHandoffDecision) -> Bool {
    guard acceptedFD >= 0 else { return false }
    let payload = Array((decision.rawValue + "\n").utf8)
    let written = payload.withUnsafeBytes { raw in
      Darwin.write(acceptedFD, raw.baseAddress, raw.count)
    }
    closeAccepted()
    return written == payload.count
  }

  public func cleanup() {
    closeAccepted()
    if listenFD >= 0 {
      Darwin.close(listenFD)
      listenFD = -1
    }
    _ = Darwin.unlink(socketPath)
  }

  private func closeAccepted() {
    if acceptedFD >= 0 {
      Darwin.close(acceptedFD)
      acceptedFD = -1
    }
  }
}

public enum QuietHandoffClient {
  /// Connects to the parent handoff socket, sends `"READY\n"`, and awaits `"GO\n"` or `"ABORT\n"`.
  public static func exchangeReady(
    socketPath: String, timeoutMS: Int32 = 5_000
  ) -> QuietHandoffDecision? {
    guard socketPath.utf8.count < 100 else { return nil }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
      raw.initializeMemory(as: UInt8.self, repeating: 0)
      for (i, b) in pathBytes.enumerated() where i < raw.count - 1 {
        raw[i] = b
      }
    }
    let connected = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { return nil }

    let ready = Array("READY\n".utf8)
    let sent = ready.withUnsafeBytes { raw in
      Darwin.write(fd, raw.baseAddress, raw.count)
    }
    guard sent == ready.count else { return nil }
    guard let reply = readLine(fd: fd, timeoutMS: timeoutMS) else { return nil }
    return QuietHandoffDecision(rawValue: reply)
  }
}

private func waitReadable(fd: Int32, timeoutMS: Int32) -> Bool {
  var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
  while true {
    let rc = Darwin.poll(&pfd, 1, timeoutMS)
    if rc < 0 && errno == EINTR { continue }
    return rc > 0 && (pfd.revents & Int16(POLLIN | POLLHUP)) != 0
  }
}

private func readLine(fd: Int32, timeoutMS: Int32) -> String? {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(16)
  var byte: UInt8 = 0
  let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(1, timeoutMS)) * 1_000_000
  while bytes.count < 32 {
    let now = DispatchTime.now().uptimeNanoseconds
    if now >= deadline { return nil }
    let remainMS = Int32(min(Int64(timeoutMS), Int64((deadline - now) / 1_000_000) + 1))
    guard waitReadable(fd: fd, timeoutMS: remainMS) else { return nil }
    let n = Darwin.read(fd, &byte, 1)
    if n < 0 && errno == EINTR { continue }
    if n <= 0 { break }
    if byte == 0x0A { break }
    bytes.append(byte)
  }
  guard !bytes.isEmpty else { return nil }
  return String(decoding: bytes, as: UTF8.self)
}
