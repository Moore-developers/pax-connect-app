import Foundation
import PaxClient
import SQLite3

public struct PaxRouteRealtimeSnapshot: Sendable {
  public let page: RouteUsagePage
  /// Newest observed real-connection response latency (ms, timestamp) per route from `traffic_5m`.
  public let realLatencyByRouteID: [String: (ms: UInt64, at: Date)]

  public init(page: RouteUsagePage, realLatencyByRouteID: [String: (ms: UInt64, at: Date)]) {
    self.page = page
    self.realLatencyByRouteID = realLatencyByRouteID
  }
}

extension PaxTrafficReadStore {
  /// Directly aggregates per-route today & trailing-1h traffic AND newest real-connection latency
  /// from `traffic_5m` (1–2 ms, 0 RPC).
  public func queryRouteRealtimeSnapshot(
    now: Date = Date(), calendar: Calendar = .current
  ) async -> PaxRouteRealtimeSnapshot? {
    guard !PaxDataDirectory.directSQLiteDisabled, let reader else { return nil }
    let startOfToday = calendar.startOfDay(for: now)
    let hourStart = now.addingTimeInterval(-3600)
    let fromMs = Int64((startOfToday.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let hourMs = Int64((hourStart.timeIntervalSince1970 * 1000).rounded(.towardZero))
    let toMs = Int64((now.timeIntervalSince1970 * 1000).rounded(.towardZero))
    guard toMs > fromMs else { return nil }

    return (try? await reader.withDatabase { db -> PaxRouteRealtimeSnapshot? in
      let sql = """
        SELECT object, bucket_ms, up_bytes, down_bytes, new_conns, latency_ms, latency_at_ms
        FROM traffic_5m
        WHERE bucket_ms >= ? AND bucket_ms <= ? AND dimension = 'route';
        """
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_int64(stmt, 1, fromMs)
      sqlite3_bind_int64(stmt, 2, toMs)

      struct Accum {
        var tUp: UInt64 = 0
        var tDn: UInt64 = 0
        var hUp: UInt64 = 0
        var hDn: UInt64 = 0
        var latMs: UInt64 = 0
        var latAtMs: Int64 = 0
      }
      var byRoute: [String: Accum] = [:]
      var totalUp: UInt64 = 0
      var totalDown: UInt64 = 0
      var totalConns: UInt64 = 0

      while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { return nil }
        let routeID = PaxSQLiteColumn.string(stmt, 0)
        guard !routeID.isEmpty, routeID != "direct", routeID != "blocked",
          routeID != "unattributed"
        else { continue }
        let bucketMs = PaxSQLiteColumn.int64(stmt, 1)
        let up = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 2)))
        let dn = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 3)))
        let c = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 4)))
        let latMs = UInt64(max(0, PaxSQLiteColumn.int64(stmt, 5)))
        let latAtMs = PaxSQLiteColumn.int64(stmt, 6)

        totalUp &+= up
        totalDown &+= dn
        totalConns &+= c

        var acc = byRoute[routeID] ?? Accum()
        acc.tUp &+= up
        acc.tDn &+= dn
        if bucketMs >= hourMs {
          acc.hUp &+= up
          acc.hDn &+= dn
        }
        if latMs > 0 {
          let ts = latAtMs > 0 ? latAtMs : bucketMs
          if ts >= acc.latAtMs {
            acc.latAtMs = ts
            acc.latMs = latMs
          }
        }
        byRoute[routeID] = acc
      }

      var routes: [RouteUsageSummary] = []
      routes.reserveCapacity(byRoute.count)
      var realLatencies: [String: (ms: UInt64, at: Date)] = [:]
      for (routeID, acc) in byRoute {
        routes.append(
          RouteUsageSummary(
            routeID: routeID,
            todayUpload: acc.tUp,
            todayDownload: acc.tDn,
            hourUpload: acc.hUp,
            hourDownload: acc.hDn))
        if acc.latMs > 0 && acc.latAtMs > 0 {
          realLatencies[routeID] = (
            ms: acc.latMs, at: Date(timeIntervalSince1970: Double(acc.latAtMs) / 1000.0)
          )
        }
      }
      var page = RouteUsagePage(
        items: [],
        todayUpload: totalUp,
        todayDownload: totalDown,
        connections: totalConns,
        sampledAt: now)
      page.routes = routes
      page.upload = totalUp
      page.download = totalDown
      page.from = startOfToday
      page.until = now
      page.hourFrom = hourStart
      page.windowConnections = totalConns
      return PaxRouteRealtimeSnapshot(page: page, realLatencyByRouteID: realLatencies)
    }) ?? nil
  }

  /// Directly aggregates per-route today & trailing-1h traffic from `traffic_5m` (1–2 ms, 0 RPC).
  public func queryRouteUsageToday(
    now: Date = Date(), calendar: Calendar = .current
  ) async -> RouteUsagePage? {
    await queryRouteRealtimeSnapshot(now: now, calendar: calendar)?.page
  }
}
