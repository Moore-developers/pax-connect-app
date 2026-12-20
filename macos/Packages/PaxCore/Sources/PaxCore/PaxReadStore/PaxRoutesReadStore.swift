import CryptoKit
import Foundation
import PaxClient

/// Direct local reader for `routes.json` and `route-measurements.json` (Pax Connect 2.0).
/// Hydrates `RoutesStore` in <1ms on cold launch with zero daemon RPC round-trips.
public final class PaxRoutesReadStore: Sendable {
  public static let shared = PaxRoutesReadStore()

  public struct Snapshot: Sendable, Equatable {
    public let selectedRouteID: String
    public let revision: UInt64
    public let routes: [NodeProfile]

    public init(selectedRouteID: String, revision: UInt64, routes: [NodeProfile]) {
      self.selectedRouteID = selectedRouteID
      self.revision = revision
      self.routes = routes
    }
  }

  public struct AutoLatencySample: Equatable, Sendable {
    public let routeID: String
    public let milliseconds: Double
    public let at: Date
    public let configRevision: UInt64
    public let network: String
  }

  /// Computes the exact same `pax-node-<32hex>` runtime outbound tag as Go `config.RuntimeTag`.
  public static func runtimeTag(routeID: String, configRevision: UInt64) -> String {
    let input = "\(routeID)\u{0}\(configRevision)"
    let digest = SHA256.hash(data: Data(input.utf8))
    let prefix = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    return "pax-node-\(prefix)"
  }

  /// Builds a deterministic `runtimeTag -> routeID` lookup directly from local `routes.json`
  /// and `route-measurements.json` (< 1 ms, zero daemon RPC).
  public func loadRuntimeTagMap() -> [String: String] {
    guard let rootURL else { return [:] }
    let routesURL = rootURL.appendingPathComponent("routes.json")
    let measURL = rootURL.appendingPathComponent("route-measurements.json")
    guard let routesData = try? Data(contentsOf: routesURL) else { return [:] }
    let decoder = JSONDecoder()
    guard let rawCatalog = try? decoder.decode(RawRoutesCatalog.self, from: routesData) else {
      return [:]
    }
    var measCfgByID: [String: (rev: UInt64, cfgRev: UInt64)] = [:]
    if let measData = try? Data(contentsOf: measURL),
      let rawMeas = try? decoder.decode(RawMeasurementsDoc.self, from: measData)
    {
      for (id, rec) in rawMeas.records {
        if let lat = rec.latency, lat.configRevision > 0 {
          measCfgByID[id] = (lat.revision, lat.configRevision)
        }
      }
    }
    var byTag: [String: String] = Dictionary(minimumCapacity: rawCatalog.routes.count * 2)
    for rec in rawCatalog.routes {
      let id = rec.resolvedID
      guard !id.isEmpty else { continue }
      let rev = rec.revision ?? 0
      let rawCfgRev = rec.configRevision ?? 0
      let effectiveCfgRev: UInt64
      if let m = measCfgByID[id], m.rev > 0, m.rev == rev {
        effectiveCfgRev = m.cfgRev
      } else {
        effectiveCfgRev = rawCfgRev
      }
      let resolvedTagRev = effectiveCfgRev > 0 ? effectiveCfgRev : rev
      byTag[Self.runtimeTag(routeID: id, configRevision: resolvedTagRev)] = id
      if rawCfgRev != resolvedTagRev {
        byTag[Self.runtimeTag(routeID: id, configRevision: rawCfgRev)] = id
      }
      if rev != resolvedTagRev {
        byTag[Self.runtimeTag(routeID: id, configRevision: rev)] = id
      }
    }
    return byTag
  }

  /// Reads the newest successful `latency_auto` (`https204-median-v3`) sample per route
  /// directly from `route-history.json` (< 2 ms, zero daemon RPC).
  public func loadLatestAutoLatencies() -> [String: AutoLatencySample] {
    guard let rootURL else { return [:] }
    let historyURL = rootURL.appendingPathComponent("route-history.json")
    guard let data = try? Data(contentsOf: historyURL),
      let doc = try? JSONDecoder().decode(RawRouteHistoryDoc.self, from: data)
    else { return [:] }
    let frac = ISO8601DateFormatter()
    frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]

    var latest: [String: AutoLatencySample] = [:]
    for item in doc.items {
      guard item.metric == "latency_auto", item.success, item.value > 0, !item.routeID.isEmpty
      else { continue }
      guard let at = frac.date(from: item.at) ?? plain.date(from: item.at) else { continue }
      if let existing = latest[item.routeID], existing.at >= at { continue }
      latest[item.routeID] = AutoLatencySample(
        routeID: item.routeID,
        milliseconds: item.value,
        at: at,
        configRevision: item.configRevision,
        network: item.network)
    }
    return latest
  }

  private let rootURL: URL?

  public init(rootURL: URL? = PaxDataDirectory.rootURL()) {
    self.rootURL = rootURL
  }

  public func loadSnapshot() -> Snapshot? {
    guard let rootURL else { return nil }
    let routesURL = rootURL.appendingPathComponent("routes.json")
    let measURL = rootURL.appendingPathComponent("route-measurements.json")
    guard let routesData = try? Data(contentsOf: routesURL) else { return nil }
    let decoder = JSONDecoder()
    guard let rawCatalog = try? decoder.decode(RawRoutesCatalog.self, from: routesData) else {
      return nil
    }

    var latencyByID: [String: RawLatencyMeasurement] = [:]
    if let measData = try? Data(contentsOf: measURL),
      let rawMeas = try? decoder.decode(RawMeasurementsDoc.self, from: measData)
    {
      for (id, rec) in rawMeas.records {
        if let lat = rec.latency {
          latencyByID[id] = lat
        }
      }
    }

    var profiles: [NodeProfile] = []
    profiles.reserveCapacity(rawCatalog.routes.count)
    for rec in rawCatalog.routes {
      let id = rec.resolvedID
      guard !id.isEmpty else { continue }
      let rev = rec.revision ?? 0
      let rawCfgRev = rec.configRevision ?? 0
      let rawLat = latencyByID[id]
      let effectiveCfgRev: UInt64
      if let rawLat, rawLat.revision > 0, rawLat.revision == rev, rawLat.configRevision > 0 {
        effectiveCfgRev = rawLat.configRevision
      } else {
        effectiveCfgRev = rawCfgRev
      }
      profiles.append(
        NodeProfile(
          id: id,
          name: rec.resolvedName,
          protocolName: rec.config?.protocolName ?? rec.kind ?? "",
          server: rec.config?.server ?? "",
          port: UInt32(rec.config?.port ?? 0),
          group: "",
          revision: rev,
          sourceID: rec.sourceID ?? "",
          origin: rec.origin ?? "",
          hidden: rec.hidden ?? false,
          sourceRemoved: rec.sourceRemoved ?? false,
          testSummary: rawLat?.toTestSummary(),
          configRevision: effectiveCfgRev
        ))
    }

    return Snapshot(
      selectedRouteID: rawCatalog.selectedID ?? "",
      revision: rawCatalog.revision ?? 0,
      routes: profiles
    )
  }
}

private struct RawRoutesCatalog: Decodable {
  let revision: UInt64?
  let selectedID: String?
  let routes: [RawRouteEntry]

  enum CodingKeys: String, CodingKey {
    case revision
    case selectedID = "selected_id"
    case routes
  }
}

private struct RawRouteEntry: Decodable {
  let id: String?
  let name: String?
  let nameOverride: String?
  let kind: String?
  let revision: UInt64?
  let configRevision: UInt64?
  let origin: String?
  let sourceID: String?
  let hidden: Bool?
  let sourceRemoved: Bool?
  let config: RawRouteConfig?

  enum CodingKeys: String, CodingKey {
    case id, name, kind, revision, origin, hidden, config
    case nameOverride = "name_override"
    case configRevision = "config_revision"
    case sourceID = "source_id"
    case sourceRemoved = "source_removed"
  }

  var resolvedID: String {
    if let id, !id.isEmpty { return id }
    return config?.id ?? ""
  }

  var resolvedName: String {
    if let nameOverride, !nameOverride.isEmpty { return nameOverride }
    if let name, !name.isEmpty { return name }
    return config?.name ?? resolvedID
  }
}

private struct RawRouteConfig: Decodable {
  let id: String?
  let name: String?
  let protocolName: String?
  let server: String?
  let port: UInt16?

  enum CodingKeys: String, CodingKey {
    case id, name, server, port
    case protocolName = "protocol"
  }
}

private struct RawMeasurementsDoc: Decodable {
  let records: [String: RawMeasurementEntry]
}

private struct RawRouteHistoryDoc: Decodable {
  let items: [RawRouteHistoryItem]
  enum CodingKeys: String, CodingKey { case items = "Items" }
}

private struct RawRouteHistoryItem: Decodable {
  let routeID: String
  let metric: String
  let network: String
  let at: String
  let configRevision: UInt64
  let value: Double
  let success: Bool

  enum CodingKeys: String, CodingKey {
    case routeID = "RouteID"
    case metric = "Metric"
    case network = "Network"
    case at = "At"
    case configRevision = "ConfigRevision"
    case value = "Value"
    case success = "Success"
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    routeID = (try? c.decode(String.self, forKey: .routeID)) ?? ""
    metric = (try? c.decode(String.self, forKey: .metric)) ?? ""
    network = (try? c.decode(String.self, forKey: .network)) ?? ""
    at = (try? c.decode(String.self, forKey: .at)) ?? ""
    configRevision = (try? c.decode(UInt64.self, forKey: .configRevision)) ?? 0
    value = (try? c.decode(Double.self, forKey: .value)) ?? 0
    success = (try? c.decode(Bool.self, forKey: .success)) ?? false
  }
}

private struct RawMeasurementEntry: Decodable {
  let latency: RawLatencyMeasurement?
}

private struct RawLatencyMeasurement: Decodable {
  let stableMS: UInt32
  let stableSamples: UInt32
  let stableError: String
  let coldMS: UInt32
  let secondMS: UInt32
  let reused: Bool
  let method: String
  let firstError: String
  let secondError: String
  let testTarget: String
  let at: Date
  let configRevision: UInt64
  let revision: UInt64
  let success: Bool
  let durationMS: UInt32
  let errorCode: String
  let exitIP: String

  enum CodingKeys: String, CodingKey {
    case stableMS = "StableMS"
    case stableSamples = "StableSamples"
    case stableError = "StableError"
    case coldMS = "ColdMS"
    case secondMS = "SecondMS"
    case reused = "Reused"
    case method
    case firstError = "FirstError"
    case secondError = "SecondError"
    case testTarget = "TestTarget"
    case at
    case configRevision = "config_revision"
    case revision
    case success
    case durationMS = "duration_ms"
    case errorCode = "error"
    case exitIP = "exit_ip"
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    stableMS = (try? c.decode(UInt32.self, forKey: .stableMS)) ?? 0
    stableSamples = (try? c.decode(UInt32.self, forKey: .stableSamples)) ?? 0
    stableError = (try? c.decode(String.self, forKey: .stableError)) ?? ""
    coldMS = (try? c.decode(UInt32.self, forKey: .coldMS)) ?? 0
    secondMS = (try? c.decode(UInt32.self, forKey: .secondMS)) ?? 0
    reused = (try? c.decode(Bool.self, forKey: .reused)) ?? false
    method = (try? c.decode(String.self, forKey: .method)) ?? ""
    firstError = (try? c.decode(String.self, forKey: .firstError)) ?? ""
    secondError = (try? c.decode(String.self, forKey: .secondError)) ?? ""
    testTarget = (try? c.decode(String.self, forKey: .testTarget)) ?? ""
    configRevision = (try? c.decode(UInt64.self, forKey: .configRevision)) ?? 0
    revision = (try? c.decode(UInt64.self, forKey: .revision)) ?? 0
    success = (try? c.decode(Bool.self, forKey: .success)) ?? false
    durationMS = (try? c.decode(UInt32.self, forKey: .durationMS)) ?? 0
    errorCode = (try? c.decode(String.self, forKey: .errorCode)) ?? ""
    exitIP = (try? c.decode(String.self, forKey: .exitIP)) ?? ""
    if let raw = try? c.decode(String.self, forKey: .at) {
      let frac = ISO8601DateFormatter()
      frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      let plain = ISO8601DateFormatter()
      plain.formatOptions = [.withInternetDateTime]
      at = frac.date(from: raw) ?? plain.date(from: raw) ?? .distantPast
    } else {
      at = .distantPast
    }
  }

  func toTestSummary() -> RouteTestSummary {
    RouteTestSummary(
      at: at,
      success: success,
      durationMS: durationMS,
      error: errorCode.isEmpty ? nil : ProductError(code: errorCode),
      testedRevision: revision,
      testedConfigRevision: configRevision,
      exitIP: exitIP,
      coldMS: coldMS,
      secondMS: secondMS,
      reused: reused,
      method: method,
      firstError: firstError,
      secondError: secondError,
      stableMS: stableMS,
      stableSamples: stableSamples,
      stableError: stableError,
      testTarget: testTarget
    )
  }
}
