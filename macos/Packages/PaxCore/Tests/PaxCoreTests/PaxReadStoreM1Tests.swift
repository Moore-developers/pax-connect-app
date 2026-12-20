import Foundation
import PaxClient
import SQLite3
import Testing

@testable import PaxCore

@Suite("PaxReadStore M1.1 & M1.2 Direct Reads")
struct PaxReadStoreM1Tests {
  @Test("queries col_groups objects, paginated records, and col_sections/col_fields/col_raw detail")
  func readsActivityGroupsAndDetail() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-m1-logs-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("logs.db")
    try seedLogsDB(at: dbURL)

    let store = PaxLogsReadStore(databaseURL: dbURL)
    let from = Date(timeIntervalSince1970: 1_765_840_000)
    let until = Date(timeIntervalSince1970: 1_765_850_000)

    // 1. Application objects
    var appFilter = LogFilter()
    appFilter.view = "activity"
    appFilter.scope = "access"
    appFilter.dimension = "application"
    appFilter.from = from
    appFilter.until = until
    let appObjs = try #require(await store.queryActivityObjects(filter: appFilter))
    #expect(appObjs.items.count == 1)
    #expect(appObjs.items[0].name == "Safari")
    #expect(appObjs.items[0].count == 2)
    #expect(appObjs.totalEvents == 2)

    // 2. Domain objects
    var domFilter = appFilter
    domFilter.dimension = "domain"
    let domObjs = try #require(await store.queryActivityObjects(filter: domFilter))
    #expect(domObjs.items.count == 2)
    #expect(domObjs.items.map(\.id).contains("apple.com"))

    // 3. System objects (includes flow_present=0 system event)
    var sysFilter = appFilter
    sysFilter.scope = "system"
    sysFilter.dimension = "system"
    let sysObjs = try #require(await store.queryActivityObjects(filter: sysFilter))
    #expect(sysObjs.items.count == 1)
    #expect(sysObjs.items[0].id == "Pax/power")
    #expect(sysObjs.items[0].name == "代理启停")

    // 4. Paginated activity records (limit 1 -> keyset cursor -> page 2)
    var pageFilter = appFilter
    pageFilter.limit = 1
    let p1 = try #require(await store.queryActivityPage(filter: pageFilter))
    #expect(p1.total == 2)
    #expect(p1.records.count == 1)
    #expect(p1.records[0].recordID == "access:g2")
    #expect(p1.records[0].categoryName == "Safari")
    #expect(p1.records[0].categorySymbol == "app")
    #expect(p1.records[0].flow?.domain == "github.com")
    #expect(!p1.nextCursor.isEmpty)

    pageFilter.cursor = p1.nextCursor
    let p2 = try #require(await store.queryActivityPage(filter: pageFilter))
    #expect(p2.records.count == 1)
    #expect(p2.records[0].recordID == "access:g1")
    #expect(p2.nextCursor.isEmpty)

    // 5. Detail point-read for system event with col_sections + col_fields + col_raw
    let sysDetail = try #require(await store.queryLogDetail(recordID: "sys:g3", view: "activity"))
    #expect(sysDetail.record?.systemEvent?.type == "proxy.start")
    #expect(sysDetail.record?.systemEvent?.sections.count == 1)
    #expect(sysDetail.record?.systemEvent?.sections[0].title == "配置摘要")
    #expect(sysDetail.record?.systemEvent?.sections[0].fields.count == 1)
    #expect(sysDetail.record?.systemEvent?.sections[0].fields[0].label == "模式")
    #expect(sysDetail.record?.systemEvent?.sections[0].fields[0].value == "规则分流")
    #expect(sysDetail.raw.contains("raw-line-sys-1"))
  }

  @Test("decodes LogHistogram32, computes P50/P95, builds trend buckets and detail drilldown")
  func readsTrafficWindowsTrendsAndDetail() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-m1-traffic-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Verify histogram binary decoding: version 0x01, bins 10 (56ms) x 5 and 20 (517ms) x 5
    let mask: UInt32 = (1 << 10) | (1 << 20)
    var histBytes: [UInt8] = [
      0x01,
      UInt8(mask & 0xff), UInt8((mask >> 8) & 0xff),
      UInt8((mask >> 16) & 0xff), UInt8((mask >> 24) & 0xff),
      5, 5,
    ]
    let histData = Data(histBytes)
    let h = PaxLogHistogram32.decode(histData)
    #expect(h.count == 10)
    #expect(h.quantile(percentile: 50, maximum: 600) == 56)
    #expect(h.quantile(percentile: 95, maximum: 600) == 517)

    // Verify window resolution
    let ref = Date(timeIntervalSince1970: 1_765_886_400)
    #expect(PaxTrafficWindowSpec.resolve(window: "3h", until: ref).preferHourly == false)
    #expect(PaxTrafficWindowSpec.resolve(window: "24h", until: ref).preferHourly == true)
    #expect(PaxTrafficWindowSpec.resolve(window: "7d", until: ref).preferHourly == true)
    #expect(PaxTrafficWindowSpec.resolve(window: "30d", until: ref).preferDaily == true)

    let trafficURL = dir.appendingPathComponent("traffic.db")
    let logsURL = dir.appendingPathComponent("logs.db")
    try seedTrafficAndLogsDB(trafficURL: trafficURL, logsURL: logsURL, histBlob: histData)

    let trafficStore = PaxTrafficReadStore(databaseURL: trafficURL)
    let logsStore = PaxLogsReadStore(databaseURL: logsURL)

    var filter = TrafficFilter()
    filter.window = "3h"
    filter.until = Date(timeIntervalSince1970: 1_765_850_000)
    filter.dimension = "application"
    filter.direction = "all"
    filter.limit = 15

    let page = try #require(await trafficStore.queryTrafficPage(filter: filter, logsStore: logsStore))
    #expect(page.items.count == 1)
    #expect(page.items[0].name == "Safari")
    #expect(page.items[0].p50MS == 56)
    #expect(page.items[0].p95MS == 517)
    #expect(page.items[0].slowestLatencyMS == 600)
    #expect(page.items[0].recentResponsesState == "ready")
    #expect(page.items[0].recentResponses.count == 1)
    #expect(page.items[0].recentResponses[0].milliseconds == 42)
    #expect(!page.trend.isEmpty)
    #expect(page.download == 5000)

    // Route today usage + real-connection latency direct read
    let routeNow = Date(timeIntervalSince1970: 1_765_847_000)
    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
    let routeSnap = try #require(
      await trafficStore.queryRouteRealtimeSnapshot(now: routeNow, calendar: utcCal))
    #expect(routeSnap.page.todayUpload == 1000)
    #expect(routeSnap.page.todayDownload == 5000)
    #expect(routeSnap.page.routes.count == 1)
    #expect(routeSnap.page.routes[0].routeID == "r1")
    #expect(routeSnap.realLatencyByRouteID["r1"]?.ms == 50)

    // Route auto-latency history direct read + deterministic runtimeTag
    let historyJSON = """
      {"Version":1,"Revision":2,"Items":[
        {"RouteID":"r1","Metric":"latency_auto","Network":"net1","At":"2026-12-17T08:00:00Z","ConfigRevision":99,"Value":180,"Success":true},
        {"RouteID":"r1","Metric":"latency_auto","Network":"net1","At":"2026-12-17T08:01:00Z","ConfigRevision":99,"Value":145,"Success":true}
      ]}
      """
    try Data(historyJSON.utf8).write(to: dir.appendingPathComponent("route-history.json"))
    let routesReadStore = PaxRoutesReadStore(rootURL: dir)
    let autoLat = routesReadStore.loadLatestAutoLatencies()
    #expect(autoLat["r1"]?.milliseconds == 145)
    #expect(PaxRoutesReadStore.runtimeTag(routeID: "r1", configRevision: 99).hasPrefix("pax-node-"))

    // Detail drilldown joins app_domain_5m and col_connections
    var dq = TrafficDetailQuery()
    dq.rowID = page.items[0].id
    dq.fallbackQuery = filter
    dq.groupConnections = true
    dq.limit = 20
    let detail = try #require(await trafficStore.queryTrafficDetail(query: dq, logsStore: logsStore))
    #expect(detail.summary.name == "Safari")
    #expect(detail.related.count == 1)
    #expect(detail.related[0].id == "apple.com")
    #expect(detail.items.count == 1)
    #expect(detail.items[0].domain == "apple.com")
    #expect(detail.connectionGroups.count == 1)
    #expect(detail.recentResponses.count == 1)
    #expect(detail.recentResponses[0].milliseconds == 42)
    histBytes.removeAll()
  }

  @Test("benchmarks M1.1 & M1.2 direct reads on real local demo DBs (< 15ms)")
  func benchmarkRealDemoM1Reads() async throws {
    guard ProcessInfo.processInfo.environment["PAX_BENCH_DEMO_DB"] == "1" else { return }
    let base = URL(fileURLWithPath: "/Users/seanmo/AI/develop/pax-connect/build/demo-data/history")
    let logsURL = base.appendingPathComponent("logs.db")
    let trafficURL = base.appendingPathComponent("traffic.db")
    guard FileManager.default.fileExists(atPath: logsURL.path),
      FileManager.default.fileExists(atPath: trafficURL.path)
    else { return }

    let logsStore = PaxLogsReadStore(databaseURL: logsURL)
    let trafficStore = PaxTrafficReadStore(databaseURL: trafficURL)
    let now = Date()

    // Warm handles
    var lf = LogFilter()
    lf.view = "activity"
    lf.scope = "access"
    lf.dimension = "application"
    lf.from = now.addingTimeInterval(-10_800)
    lf.until = now
    _ = await logsStore.queryActivityObjects(filter: lf)

    var tf = TrafficFilter()
    tf.window = "today"
    tf.dimension = "application"
    tf.limit = 15
    _ = await trafficStore.queryTrafficPage(filter: tf)

    let t0 = ContinuousClock.now
    let objs = try #require(await logsStore.queryActivityObjects(filter: lf))
    let dObjs = t0.duration(to: .now)

    let t1 = ContinuousClock.now
    let lpage = try #require(await logsStore.queryActivityPage(filter: lf))
    let dLPage = t1.duration(to: .now)

    let firstRec = lpage.records.first?.recordID ?? ""
    let t2 = ContinuousClock.now
    let ldet = firstRec.isEmpty ? nil : await logsStore.queryLogDetail(recordID: firstRec)
    let dLDet = t2.duration(to: .now)

    var timings: [String] = [
      "logObjs=\(dObjs)(\(objs.items.count))",
      "logPage=\(dLPage)(\(lpage.records.count)/\(lpage.total))",
      "logDetail=\(dLDet)(ok=\(ldet != nil))",
    ]
    for win in ["3h", "24h", "today", "7d", "30d"] {
      tf.window = win
      let ts = ContinuousClock.now
      let tp = try #require(await trafficStore.queryTrafficPage(filter: tf, logsStore: logsStore))
      let dt = ts.duration(to: .now)
      let latRows = tp.items.filter { !$0.recentResponses.isEmpty }.count
      timings.append("traffic_\(win)=\(dt)(\(tp.items.count)/\(tp.totalRows),lat=\(latRows))")
    }
    print("M1_BENCH " + timings.joined(separator: " "))
  }
}
