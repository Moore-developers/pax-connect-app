import Foundation
import PaxCore

extension WorkbenchDashboardViewController {
  func startLiveSpeedTimer() {
    tickLiveSpeed()
    let hub = PaxLiveHub.shared
    if hub.connected && hub.tickRevision > 0 {
      stopLiveSpeedTimer()
      return
    }
    guard speedTimer == nil else { return }
    let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        // When Channel A (pax-engine -> PaxLiveHub) is active, observeRegion("liveSpeed")
        // drives tickLiveSpeed() synchronously on every 1Hz frame; timer only serves fallback.
        let hub = PaxLiveHub.shared
        if hub.connected && hub.tickRevision > 0 {
          self.stopLiveSpeedTimer()
          return
        }
        self.tickLiveSpeed()
      }
    }
    timer.tolerance = 0.15
    RunLoop.main.add(timer, forMode: .common)
    speedTimer = timer
  }

  func stopLiveSpeedTimer() {
    speedTimer?.invalidate()
    speedTimer = nil
  }

  func tickLiveSpeed() {
    guard pageVisible, telemetry?.windowVisible != false else { return }
    if let store {
      applyDemoOverview(store)
      return
    }
    let running =
      liveConnection.map { $0.status == .protected || $0.status == .degraded }
      ?? (store?.isRunning == true)
    let switching = liveConnection?.status == .starting
    if switching {
      // Preserve last-known-good speed/peak across transient proxy switch to prevent zero-flash.
      return
    }
    let hub = PaxLiveHub.shared
    if hub.connected && hub.tickRevision > 0 {
      // Single-source 1Hz LiveTick from pax-engine (process-scoped, survives tab switches).
      live.currentUploadBps = hub.currentUploadBps
      live.currentDownloadBps = hub.currentDownloadBps
      live.peakUploadBps = hub.peakUploadBps
      live.peakDownloadBps = hub.peakDownloadBps
      let upTail = Array(hub.uploadSpeedHistory.suffix(24))
      let dnTail = Array(hub.downloadSpeedHistory.suffix(24))
      live.uploadSpeedHistory =
        upTail.count < 24 ? Array(repeating: 0, count: 24 - upTail.count) + upTail : upTail
      live.downloadSpeedHistory =
        dnTail.count < 24 ? Array(repeating: 0, count: 24 - dnTail.count) + dnTail : dnTail
      applyTraffic()
      if live.lastHubActiveConnections != hub.activeConnections
        || live.lastHubConnectionsKnown != hub.connectionsKnown,
        let routes = liveRoutes, let connection = liveConnection
      {
        live.lastHubActiveConnections = hub.activeConnections
        live.lastHubConnectionsKnown = hub.connectionsKnown
        applyRoute(routes: routes, connection: connection, running: running)
      }
      return
    }
    let upBps: Double
    let downBps: Double
    if running {
      let net = speedSampler.sampleNetworkThroughput()
      let rawUp = max(0, net.txBytesPerSec)
      let rawDn = max(0, net.rxBytesPerSec)
      let smoothUp = live.currentUploadBps > 0 ? (rawUp * 0.75 + live.currentUploadBps * 0.25) : rawUp
      let smoothDn =
        live.currentDownloadBps > 0 ? (rawDn * 0.75 + live.currentDownloadBps * 0.25) : rawDn
      upBps = smoothUp < 50 ? 0 : smoothUp
      downBps = smoothDn < 50 ? 0 : smoothDn
      live.peakUploadBps = max(live.peakUploadBps, upBps)
      live.peakDownloadBps = max(live.peakDownloadBps, downBps)
    } else {
      speedSampler.resetFastNetworkBaseline()
      upBps = 0
      downBps = 0
      live.peakUploadBps = 0
      live.peakDownloadBps = 0
    }
    live.currentUploadBps = upBps
    live.currentDownloadBps = downBps
    live.uploadSpeedHistory.append(upBps)
    if live.uploadSpeedHistory.count > 24 { live.uploadSpeedHistory.removeFirst() }
    live.downloadSpeedHistory.append(downBps)
    if live.downloadSpeedHistory.count > 24 { live.downloadSpeedHistory.removeFirst() }
    applyTraffic()
  }

  func applyLiveSpeedCards() {
    let c = interfaceCopy.context
    let running =
      liveConnection.map { $0.status == .protected || $0.status == .degraded }
      ?? (store?.isRunning == true)
    let switching = liveConnection?.status == .starting
    if switching {
      // Preserve last-known-good speed/peak across transient proxy switch to prevent zero-flash.
      return
    }
    uploadSpeedCard.apply(
      DashboardTrafficProjection.speedCard(
        title: c.text("dashboard.upload"), currentBps: live.currentUploadBps,
        peakBps: live.peakUploadBps, history: live.uploadSpeedHistory, active: running,
        context: c))
    downloadSpeedCard.apply(
      DashboardTrafficProjection.speedCard(
        title: c.text("dashboard.download"), currentBps: live.currentDownloadBps,
        peakBps: live.peakDownloadBps, history: live.downloadSpeedHistory, active: running,
        context: c))
  }

  /// Projects today's cumulative bytes by separately anchoring proxy and direct counters against
  /// Channel A (`pax-engine` 1Hz `LiveTick`) so direct traffic never inflates/snaps back `代理`
  /// and session-scoped anchors never double-count across restarts.
  func projectDirectTodayTotals(
    running: Bool, snapBlocked: UInt64
  ) -> (UInt64, UInt64, UInt64, UInt64, UInt64)? {
    guard let t = live.directTodayTotals else { return nil }
    let blocked = max(t.blockedCount, snapBlocked)
    let hub = PaxLiveHub.shared
    guard running && hub.connected && hub.tickRevision > 0 else {
      return (
        t.upload, t.download,
        t.proxyUpload &+ t.proxyDownload,
        t.directUpload &+ t.directDownload,
        blocked
      )
    }
    if hub.hasSplitCounters {
      var pAnchor =
        live.todayProxyAnchor
        ?? PaxLiveCounterAnchor(
          session: hub.session, dbUp: t.proxyUpload, dbDown: t.proxyDownload,
          hubUp: hub.cumulativeProxyUpload, hubDown: hub.cumulativeProxyDownload)
      let pProj = pAnchor.project(
        session: hub.session, dbUp: t.proxyUpload, dbDown: t.proxyDownload,
        hubUp: hub.cumulativeProxyUpload, hubDown: hub.cumulativeProxyDownload)
      live.todayProxyAnchor = pAnchor

      var dAnchor =
        live.todayDirectAnchor
        ?? PaxLiveCounterAnchor(
          session: hub.session, dbUp: t.directUpload, dbDown: t.directDownload,
          hubUp: hub.cumulativeDirectUpload, hubDown: hub.cumulativeDirectDownload)
      let dProj = dAnchor.project(
        session: hub.session, dbUp: t.directUpload, dbDown: t.directDownload,
        hubUp: hub.cumulativeDirectUpload, hubDown: hub.cumulativeDirectDownload)
      live.todayDirectAnchor = dAnchor

      let effUp = max(t.upload, pProj.up &+ dProj.up)
      let effDn = max(t.download, pProj.down &+ dProj.down)
      return (effUp, effDn, pProj.up &+ pProj.down, dProj.up &+ dProj.down, blocked)
    }
    var anchor =
      live.todayTrafficAnchor
      ?? PaxLiveCounterAnchor(
        session: hub.session, dbUp: t.upload, dbDown: t.download,
        hubUp: hub.cumulativeUpload, hubDown: hub.cumulativeDownload)
    let projected = anchor.project(
      session: hub.session, dbUp: t.upload, dbDown: t.download,
      hubUp: hub.cumulativeUpload, hubDown: hub.cumulativeDownload)
    live.todayTrafficAnchor = anchor
    let deltaUp = projected.up >= t.upload ? projected.up - t.upload : 0
    let deltaDn = projected.down >= t.download ? projected.down - t.download : 0
    return (
      projected.up, projected.down,
      (t.proxyUpload &+ t.proxyDownload) &+ deltaUp &+ deltaDn,
      t.directUpload &+ t.directDownload,
      blocked
    )
  }
}
