import PaxClient
import PaxCore
import Testing

struct TrafficExitPresentationTests {
  private func makeExit(
    direction: String, route: String = "", connections: UInt64 = 0,
    upload: UInt64 = 0, download: UInt64 = 0
  ) -> TrafficExit {
    var exit = TrafficExit()
    exit.direction = direction
    exit.routeName = route
    exit.connections = connections
    exit.upload = upload
    exit.download = download
    return exit
  }

  @Test func twoProxiesKeepBackendOrderAndUseCountOverflow() {
    var row = TrafficRow()
    row.exits = [
      makeExit(direction: "proxy", route: "美国 AT&T 12.25.70.220 · 主线", connections: 120, download: 18_400_000),
      makeExit(direction: "proxy", route: "洛杉矶-CF", connections: 12, download: 1_200_000),
    ]
    row.blockedCount = 411

    let summary = TrafficExitSummary.summarize(row, context: .chinese)
    #expect(summary.primary == .init(name: "美国 AT&T 12.25.70.220 · 主线", direction: "proxy"))
    #expect(summary.overflow == .count(1))
    #expect(summary.blockedCount == 411)
    #expect(summary.tooltipLines == [
      "美国 AT&T 12.25.70.220 · 主线 · 120 个连接 · 18.4 MB",
      "洛杉矶-CF · 12 个连接 · 1.2 MB",
      "阻断 411 次",
    ])
  }

  @Test func proxyAndDirectShowsPlusDirectOverflow() throws {
    var row = TrafficRow()
    row.exits = [
      makeExit(direction: "proxy", route: "美国 AT&T 12.25.70.220 · 主线", connections: 40, download: 5_000_000),
      makeExit(direction: "direct", connections: 8, download: 200_000),
    ]

    let zh = TrafficExitSummary.summarize(row, context: .chinese)
    #expect(zh.primary == .init(name: "美国 AT&T 12.25.70.220 · 主线", direction: "proxy"))
    #expect(zh.overflow == .direct("+ 直连"))

    let pack = try #require(LanguageCatalog.bundled().packs[.english])
    let english = PresentationContext(language: .english, messages: pack.messages)
    let en = TrafficExitSummary.summarize(row, context: english)
    #expect(en.overflow == .direct("+ Direct"))
  }

  @Test func directDominantOrderIsPreserved() {
    var row = TrafficRow()
    row.exits = [
      makeExit(direction: "direct", connections: 200, download: 90_000_000),
      makeExit(direction: "proxy", route: "洛杉矶-CF", connections: 2, download: 50_000),
    ]

    let summary = TrafficExitSummary.summarize(row, context: .chinese)
    #expect(summary.primary == .init(name: "直连", direction: "direct"))
    #expect(summary.overflow == .count(1))
  }

  @Test func unknownExitsAreFilteredWhenKnownExists() {
    var row = TrafficRow()
    row.exits = [
      makeExit(direction: "direct", connections: 15, download: 1_000_000),
      makeExit(direction: "unknown", connections: 2),
      makeExit(direction: "", connections: 1),
    ]

    let summary = TrafficExitSummary.summarize(row, context: .chinese)
    #expect(summary.primary == .init(name: "直连", direction: "direct"))
    #expect(summary.overflow == nil)
    #expect(summary.tooltipLines == ["直连 · 15 个连接 · 1 MB"])
  }

  @Test func blockedOnlyAndFallbackEmpty() {
    var blockedRow = TrafficRow()
    blockedRow.blockedCount = 19
    let blocked = TrafficExitSummary.summarize(blockedRow, context: .chinese)
    #expect(blocked.primary == .init(name: "已阻断", direction: "blocked"))
    #expect(blocked.overflow == nil)
    #expect(blocked.blockedCount == 19)
    #expect(blocked.tooltipLines == ["阻断 19 次"])

    var emptyRow = TrafficRow()
    emptyRow.exits = [makeExit(direction: "unknown")]
    let empty = TrafficExitSummary.summarize(emptyRow, context: .chinese)
    #expect(empty.primary == nil)
    #expect(empty.overflow == nil)
    #expect(empty.tooltipLines == ["去向未记录"])
  }
}
