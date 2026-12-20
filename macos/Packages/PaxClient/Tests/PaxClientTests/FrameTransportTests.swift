import Darwin
import Foundation
import Testing

@testable import PaxClient

@Suite("PaxFrameClient (M3 Raw UDS Binary Framing)")
struct FrameTransportTests {
  @Test("multiplexed concurrent RPCs, error frames, and server push over raw UDS")
  func roundTripAndPush() async throws {
    let sockPath = "/tmp/pax-frame-test-\(UUID().uuidString.prefix(8)).sock"
    defer { unlink(sockPath) }

    let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    #expect(listenFD >= 0)
    defer { Darwin.close(listenFD) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
      ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
        _ = sockPath.withCString { strncpy(dst, $0, maxLen - 1) }
      }
    }
    let bindRC = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        Darwin.bind(listenFD, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    #expect(bindRC == 0)
    #expect(Darwin.listen(listenFD, 4) == 0)

    // Minimal echo/error/push server on a background queue.
    let serverQueue = DispatchQueue(label: "pax.frame.test.server")
    serverQueue.async {
      let peer = Darwin.accept(listenFD, nil, nil)
      guard peer >= 0 else { return }
      defer { Darwin.close(peer) }
      var hdr = [UInt8](repeating: 0, count: PaxFrameClient.headerBytes)
      // Send one unsolicited push frame right away.
      try? PaxFrameClient.writeFrame(
        fd: peer, msgType: 77, reqID: 0, flags: PaxFrameFlags.push,
        payload: Data("server-push".utf8))
      while true {
        var off = 0
        var ok = true
        let hdrLen = PaxFrameClient.headerBytes
        while off < hdrLen {
          let n = hdr.withUnsafeMutableBytes { Darwin.read(peer, $0.baseAddress!.advanced(by: off), hdrLen - off) }
          if n <= 0 { ok = false; break }
          off += n
        }
        guard ok else { break }
        let len = (UInt32(hdr[0]) << 24) | (UInt32(hdr[1]) << 16) | (UInt32(hdr[2]) << 8) | UInt32(hdr[3])
        let msgType = (UInt16(hdr[4]) << 8) | UInt16(hdr[5])
        let reqID = (UInt32(hdr[6]) << 24) | (UInt32(hdr[7]) << 16) | (UInt32(hdr[8]) << 8) | UInt32(hdr[9])
        var body = Data(count: Int(len))
        if len > 0 {
          var boff = 0
          while boff < Int(len) {
            let n = body.withUnsafeMutableBytes { Darwin.read(peer, $0.baseAddress!.advanced(by: boff), Int(len) - boff) }
            if n <= 0 { ok = false; break }
            boff += n
          }
          guard ok else { break }
        }
        if msgType == 99 {
          try? PaxFrameClient.writeFrame(
            fd: peer, msgType: msgType, reqID: reqID, flags: PaxFrameFlags.error,
            payload: Data("err_99".utf8))
        } else {
          var reply = Data("ok:".utf8)
          reply.append(body)
          try? PaxFrameClient.writeFrame(
            fd: peer, msgType: msgType, reqID: reqID, flags: PaxFrameFlags.response,
            payload: reply)
        }
      }
    }

    let pushBox = PushCapture()
    let client = try PaxFrameClient(socketPath: sockPath) { msgType, data in
      pushBox.record(msgType: msgType, data: data)
    }
    defer { Task { await client.close() } }

    // 16 concurrent multiplexed calls.
    try await withThrowingTaskGroup(of: Void.self) { group in
      for i in 0..<16 {
        group.addTask {
          let resp = try await client.call(msgType: 1, payload: Data("m\(i)".utf8))
          #expect(String(data: resp, encoding: .utf8) == "ok:m\(i)")
        }
      }
      try await group.waitForAll()
    }

    // Error frame.
    do {
      _ = try await client.call(msgType: 99)
      Issue.record("expected remote error")
    } catch let err as PaxFrameError {
      #expect(err == .remote("err_99"))
    }

    // Verify server push arrived.
    let pushed = await pushBox.waitFirst()
    #expect(pushed?.0 == 77)
    #expect(String(data: pushed?.1 ?? Data(), encoding: .utf8) == "server-push")
  }
}

private final class PushCapture: @unchecked Sendable {
  private let lock = NSLock()
  private var item: (UInt16, Data)?

  func record(msgType: UInt16, data: Data) {
    lock.withLock { item = (msgType, data) }
  }

  func waitFirst() async -> (UInt16, Data)? {
    for _ in 0..<50 {
      if let cur = lock.withLock({ item }) { return cur }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return nil
  }
}
