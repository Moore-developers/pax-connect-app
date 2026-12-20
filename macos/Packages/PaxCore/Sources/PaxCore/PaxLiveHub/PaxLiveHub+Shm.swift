import Foundation
import PaxClient

extension PaxLiveHub {
  /// Starts 1Hz zero-copy `live.shm` scalar polling when the engine's 4 KiB page exists.
  /// Returns true if `live.shm` is immediately readable (skipping `core-frame.sock` entirely).
  @MainActor
  internal func startLiveShmLoopIfAvailable() -> Bool {
    guard let path = liveShmPath, !path.isEmpty else { return false }
    let reader = liveShmReader ?? PaxLiveShmReader(path: path)
    liveShmReader = reader
    guard let first = reader.read() else { return false }

    shmActive = true
    markShmConnected(true)
    applyLiveShmSnapshot(first)

    shmLoopTask?.cancel()
    shmLoopTask = Task { @MainActor [weak self] in
      var missCount = 0
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self, self.started, !Task.isCancelled else { break }
        if let snap = self.liveShmReader?.read() {
          missCount = 0
          self.markShmConnected(true)
          self.applyLiveShmSnapshot(snap)
        } else {
          missCount += 1
          if missCount >= 3 {
            self.shmActive = false
            self.fallbackToSocketFromShm()
            break
          }
        }
      }
      self?.shmLoopTask = nil
    }
    return true
  }

  @MainActor
  internal func stopLiveShmLoop() {
    shmLoopTask?.cancel()
    shmLoopTask = nil
    shmActive = false
    liveShmReader?.close()
    liveShmReader = nil
  }

  /// Maps a 4 KiB Seqlock `PaxLiveShmReader.Snapshot` directly into `PaxLiveHub` state
  /// with zero JSON decoding and zero UDS round-trips.
  @MainActor
  public func applyLiveShmSnapshot(_ snap: PaxLiveShmReader.Snapshot) {
    let statusString: String
    switch snap.status {
    case 1: statusString = "STARTING"
    case 2, 3: statusString = "STARTED"
    case 4: statusString = "FATAL"
    default: statusString = "IDLE"
    }

    var routeMap: [String: RouteCounterPayload]?
    var selectedTag: String?
    if !snap.routes.isEmpty {
      var map: [String: RouteCounterPayload] = Dictionary(minimumCapacity: snap.routes.count)
      for slot in snap.routes where !slot.tag.isEmpty {
        map[slot.tag] = RouteCounterPayload(up: slot.upload, down: slot.download)
        if snap.selectedRouteHash != 0 && slot.routeHash == snap.selectedRouteHash {
          selectedTag = slot.tag
        }
      }
      routeMap = map
    }

    let sessionStr = snap.sessionHash != 0 ? String(snap.sessionHash, radix: 16) : nil
    let hasSplit =
      snap.proxyUpload > 0 || snap.proxyDownload > 0
      || snap.directUpload > 0 || snap.directDownload > 0

    let tick = LiveTickPayload(
      at_ms: snap.updatedMs,
      session: sessionStr,
      status: statusString,
      selected_tag: selectedTag,
      up_total: snap.uploadTotal,
      down_total: snap.downloadTotal,
      proxy_up: hasSplit ? snap.proxyUpload : nil,
      proxy_down: hasSplit ? snap.proxyDownload : nil,
      direct_up: hasSplit ? snap.directUpload : nil,
      direct_down: hasSplit ? snap.directDownload : nil,
      up_bps: snap.uploadBps,
      down_bps: snap.downloadBps,
      active_conns: snap.activeConns,
      conns_known: snap.connsKnown,
      routes: routeMap
    )
    applyLiveTick(tick)
  }
}
