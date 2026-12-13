import Foundation

/// 「实际去向」单元格的纯展示投影：按后端流量/连接主次选出唯一主去向，
/// 合并溢出角标与阻断计数，并生成原生 Tooltip 证据行。
public struct TrafficExitSummary: Equatable, Sendable {
  public struct Primary: Equatable, Sendable {
    public let name: String
    public let direction: String
    public init(name: String, direction: String) {
      self.name = name
      self.direction = direction
    }
  }

  public enum Overflow: Equatable, Sendable {
    case direct(String)
    case count(Int)
  }

  public let primary: Primary?
  public let overflow: Overflow?
  public let blockedCount: UInt64
  public let tooltipLines: [String]

  public static func summarize(
    _ row: TrafficRow, context: PresentationContext = .chinese
  ) -> TrafficExitSummary {
    let known: [TrafficExit]
    if !row.exits.isEmpty {
      known = row.exits.filter { isKnownDirection($0.direction) }
    } else if isKnownDirection(row.direction) {
      var single = TrafficExit()
      single.direction = row.direction
      single.routeID = row.routeID
      single.routeName = row.routeName
      single.connections = row.connections
      single.upload = row.upload
      single.download = row.download
      known = [single]
    } else {
      known = []
    }

    let primary: Primary?
    let overflow: Overflow?
    if let first = known.first {
      primary = Primary(
        name: TrafficFormatting.actualConnection(
          direction: first.direction, route: first.routeName, context: context),
        direction: first.direction)
      if known.count == 2 && known[1].direction == "direct" {
        overflow = .direct("+ " + context.text("common.direct"))
      } else if known.count > 1 {
        overflow = .count(known.count - 1)
      } else {
        overflow = nil
      }
    } else if row.blockedCount > 0 {
      primary = Primary(name: context.text("flow.blocked"), direction: "blocked")
      overflow = nil
    } else {
      primary = nil
      overflow = nil
    }

    var tooltipLines = known.map { exit -> String in
      var line = TrafficFormatting.actualConnection(
        direction: exit.direction, route: exit.routeName, context: context)
      if exit.connections > 0 {
        line += context.text(
          "traffic_format.d3e2074222", ["arg0": String(describing: exit.connections)])
      }
      let bytes = exit.upload &+ exit.download
      if bytes > 0 {
        line += " · " + TrafficFormatting.bytes(bytes)
      }
      return line
    }
    if row.blockedCount > 0 {
      let count = String(row.blockedCount.formatted())
      tooltipLines.append(
        context.text("traffic_details.application_blocked_count", ["count": count]))
    }
    if tooltipLines.isEmpty {
      tooltipLines.append(context.text("traffic.direction_missing"))
    }

    return TrafficExitSummary(
      primary: primary, overflow: overflow, blockedCount: row.blockedCount,
      tooltipLines: tooltipLines)
  }

  public static func summarize(
    names: [String], context: PresentationContext = .chinese
  ) -> TrafficExitSummary {
    let directLabel = context.text("common.direct")
    let blockedLabel = context.text("flow.blocked")
    let missingLabel = context.text("traffic.direction_missing")
    let known: [(name: String, direction: String)] = names.compactMap { raw in
      let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, name != missingLabel, name != blockedLabel else { return nil }
      return (name, name == directLabel ? "direct" : "proxy")
    }
    guard let first = known.first else {
      return TrafficExitSummary(
        primary: nil, overflow: nil, blockedCount: 0,
        tooltipLines: [missingLabel])
    }
    let overflow: Overflow?
    if known.count == 2 && known[1].direction == "direct" {
      overflow = .direct("+ " + directLabel)
    } else if known.count > 1 {
      overflow = .count(known.count - 1)
    } else {
      overflow = nil
    }
    return TrafficExitSummary(
      primary: Primary(name: first.name, direction: first.direction),
      overflow: overflow, blockedCount: 0,
      tooltipLines: known.map(\.name))
  }

  private static func isKnownDirection(_ direction: String) -> Bool {
    direction == "proxy" || direction == "direct"
  }
}
