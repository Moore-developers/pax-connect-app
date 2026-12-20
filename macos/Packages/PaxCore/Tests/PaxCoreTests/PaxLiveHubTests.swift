import Foundation
import PaxClient
import Testing

@testable import PaxCore

@Suite("PaxLiveHub (M2 Direct Core Live Pipeline)")
struct PaxLiveHubTests {
  @Test("preserves peak and speed history across transient proxy switches without flashing to zero")
  @MainActor
  func zeroFlashAcrossProxySwitch() {
    let hub = PaxLiveHub(socketPath: "/tmp/nonexistent-pax-live-test.sock")
    hub.applyLiveTick(
      .init(
        at_ms: 1_000, status: "STARTED", selected_tag: "hk-1",
        up_total: 1000, down_total: 5000, up_bps: 1000, down_bps: 5000,
        active_conns: 12, conns_known: true,
        routes: [
          "hk-1": .init(up: 700, down: 3500),
          "cf-rule": .init(up: 300, down: 1500),
        ]))
    #expect(hub.currentDownloadBps == 5000)
    #expect(hub.peakDownloadBps == 5000)
    #expect(hub.activeConnections == 12)
    #expect(hub.routeCountersByTag["hk-1"]?.up == 700)
    #expect(hub.routeCountersByTag["cf-rule"]?.down == 1500)

    // Transient switch status keeps last-known-good speed/peak instead of wiping to 0.
    hub.applyLiveTick(
      .init(
        at_ms: 2_000, status: "STARTING", selected_tag: "us-1",
        up_total: 1000, down_total: 5000, up_bps: 0, down_bps: 0,
        active_conns: 0, conns_known: true))
    #expect(hub.currentDownloadBps == 5000)
    #expect(hub.peakDownloadBps == 5000)
    #expect(hub.selectedTag == "us-1")
    #expect(hub.downloadSpeedHistory.count == 2)
  }

  @Test("classifies live observations into real app names, deduplicates ring, and accumulates hot deltas")
  @MainActor
  func classifiesLiveObservationsAndHotDeltas() {
    let hub = PaxLiveHub(socketPath: "/tmp/nonexistent-pax-live-test.sock")
    var pushed: [[LogRecord]] = []
    hub.onLiveLogRecords = { pushed.append($0) }

    let item = PaxLiveHub.LiveObservationPayload(
      session: "s1", seq: 42, at_ns: 1_765_846_800_000_000_000,
      kind: "started", level: "info", code: nil, flow_key: "fk-live-1",
      app_id: "com.apple.Safari", app: "Safari",
      process: "/Applications/Safari.app/Contents/MacOS/Safari",
      domain: "apple.com", ip: "17.0.0.1", port: 443, transport: "tcp",
      route_id: "r1", route_name: "US", direction: "proxy",
      rule: "domain:apple.com", rule_source: "rules", purpose: "",
      up: 256, down: 2048, lat_ms: 35, lat_known: true, failure: nil, raw: nil)

    hub.applyLiveObservations(.init(session: "s1", high_water: 42, items: [item]))
    #expect(pushed.count == 1)
    #expect(hub.liveLogRing.count == 1)
    #expect(hub.liveLogRing[0].categoryName == "Safari")
    #expect(hub.liveLogRing[0].categorySymbol == "app")

    // Updating the same flow_key deduplicates in liveLogRing instead of duplicating.
    let closed = PaxLiveHub.LiveObservationPayload(
      session: "s1", seq: 43, at_ns: 1_765_846_805_000_000_000,
      kind: "closed", level: "info", code: nil, flow_key: "fk-live-1",
      app_id: "com.apple.Safari", app: "Safari",
      process: "/Applications/Safari.app/Contents/MacOS/Safari",
      domain: "apple.com", ip: "17.0.0.1", port: 443, transport: "tcp",
      route_id: "r1", route_name: "US", direction: "proxy",
      rule: "domain:apple.com", rule_source: "rules", purpose: "",
      up: 100, down: 500, lat_ms: 35, lat_known: true, failure: nil, raw: nil)
    hub.applyLiveObservations(.init(session: "s1", high_water: 43, items: [closed]))
    #expect(hub.liveLogRing.count == 1)
    #expect(hub.liveLogRing[0].title == "连接结束")
  }

  @Test("PaxLiveCounterAnchor avoids 5s bucket swallow, double-counting, and core-restart snap-back")
  func liveCounterAnchorMonotonicity() {
    var anchor = PaxLiveCounterAnchor(dbUp: 700_000, dbDown: 200_000, hubUp: 100_000, hubDown: 50_000)

    // 1. Live +70KB upload & +30KB download arrive in pax-core before 5s bucket flushes to SQLite.
    let t1 = anchor.project(dbUp: 700_000, dbDown: 200_000, hubUp: 170_000, hubDown: 80_000)
    #expect(t1.up == 770_000)
    #expect(t1.down == 230_000)

    // 2. Unrelated WAL commit refreshes DB (still 700_000 / 200_000): must NOT swallow delta!
    let t2 = anchor.project(dbUp: 700_000, dbDown: 200_000, hubUp: 170_000, hubDown: 80_000)
    #expect(t2.up == 770_000)
    #expect(t2.down == 230_000)

    // 3. 5s bucket flushes +70KB/+30KB into SQLite: exact match, zero double-counting!
    let t3 = anchor.project(dbUp: 770_000, dbDown: 230_000, hubUp: 170_000, hubDown: 80_000)
    #expect(t3.up == 770_000)
    #expect(t3.down == 230_000)

    // 4. Pre-attach in-flight +25KB arrives in SQLite later: self-calibrates upward cleanly.
    let t4 = anchor.project(dbUp: 795_000, dbDown: 230_000, hubUp: 170_000, hubDown: 80_000)
    #expect(t4.up == 795_000)

    // 5. pax-core restarts (hub resets to 0 then climbs +10KB): preserves continuity with zero dip.
    let t5 = anchor.project(dbUp: 795_000, dbDown: 230_000, hubUp: 10_000, hubDown: 5_000)
    #expect(t5.up == 805_000)
    #expect(t5.down == 235_000)
  }

  @Test("PaxLiveHub tracks split proxy/direct counters, session changes, and non-zero low rates")
  @MainActor
  func splitCountersAndSessionAnchorNoDoubleCount() {
    let hub = PaxLiveHub(socketPath: "/tmp/nonexistent-pax-live-test.sock")
    hub.applyLiveTick(
      .init(
        at_ms: 1_000, session: "sess-a", status: "STARTED", selected_tag: "us-1",
        up_total: 10_000, down_total: 50_000,
        proxy_up: 8_000, proxy_down: 30_000,
        direct_up: 2_000, direct_down: 20_000,
        up_bps: 15, down_bps: 30, active_conns: 5, conns_known: true))
    #expect(hub.session == "sess-a")
    #expect(hub.hasSplitCounters)
    #expect(hub.cumulativeProxyUpload == 8_000)
    #expect(hub.cumulativeDirectDownload == 20_000)
    // Low non-zero byte activity (15 B/s) must remain > 0 instead of being zeroed out.
    #expect(hub.currentUploadBps == 15)
    #expect(hub.currentDownloadBps == 30)

    // Session handoff with non-zero hub counters re-anchors cleanly without double-counting.
    var anchor = PaxLiveCounterAnchor(
      session: "sess-a", dbUp: 500_000, dbDown: 100_000, hubUp: 8_000, hubDown: 30_000)
    let p1 = anchor.project(
      session: "sess-a", dbUp: 500_000, dbDown: 100_000, hubUp: 18_000, hubDown: 40_000)
    #expect(p1 == (510_000, 110_000))
    let p2 = anchor.project(
      session: "sess-b", dbUp: 510_000, dbDown: 110_000, hubUp: 50_000, hubDown: 20_000)
    #expect(p2 == (510_000, 110_000))
    let p3 = anchor.project(
      session: "sess-b", dbUp: 510_000, dbDown: 110_000, hubUp: 55_000, hubDown: 24_000)
    #expect(p3 == (515_000, 114_000))
  }

  @Test("PaxLiveHub maps 4KB live.shm Snapshot with split counters and route slots")
  @MainActor
  func applyLiveShmSnapshotMapsScalarsAndRoutes() {
    let hub = PaxLiveHub(socketPath: "/tmp/nonexistent-pax-live-test.sock", liveShmPath: nil)
    let snap = PaxLiveShmReader.Snapshot(
      updatedMs: 1_700_000_000_000,
      status: 2,
      flags: 1,
      sessionHash: 0xDEAD_BEEF,
      selectedRouteHash: 0x1234,
      activeConns: 14,
      uploadTotal: 120_000,
      downloadTotal: 540_000,
      proxyUpload: 100_000,
      proxyDownload: 500_000,
      directUpload: 20_000,
      directDownload: 40_000,
      uploadBps: 4_096,
      downloadBps: 81_920,
      routes: [
        .init(tag: "jp-edge", routeHash: 0x1234, upload: 100_000, download: 500_000, rttMs: 32, flags: 0),
        .init(tag: "direct", routeHash: 0x5678, upload: 20_000, download: 40_000, rttMs: 5, flags: 0),
      ]
    )
    hub.applyLiveShmSnapshot(snap)
    #expect(hub.serviceStatus == "STARTED")
    #expect(hub.session == "deadbeef")
    #expect(hub.selectedTag == "jp-edge")
    #expect(hub.activeConnections == 14)
    #expect(hub.connectionsKnown)
    #expect(hub.hasSplitCounters)
    #expect(hub.cumulativeProxyUpload == 100_000)
    #expect(hub.cumulativeDirectDownload == 40_000)
    #expect(hub.currentUploadBps == 4_096)
    #expect(hub.currentDownloadBps == 81_920)
    #expect(hub.routeCountersByTag["jp-edge"]?.down == 500_000)
    #expect(hub.routeCountersByTag["direct"]?.up == 20_000)
  }
}
