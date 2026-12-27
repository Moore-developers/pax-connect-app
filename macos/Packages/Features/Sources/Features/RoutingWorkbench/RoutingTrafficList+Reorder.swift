import Foundation
import PaxCore

/// Stabilizes live traffic-table row ordering against the "whack-a-mole" effect:
///
/// 1. **Cell values** (bytes, counts, latency, bars) always update in-place at the 1.5s WAL cadence.
/// 2. **Row reordering** is gated by pointer-hover freeze, a 3.0s minimum reorder cooldown, and a
///    hysteresis deadband (≥3% / ≥32 KB delta or ≥15s recency jump) so two active apps don't
///    ping-pong every tick while the user is reading or aiming a click.
@MainActor
final class TrafficReorderGuard {
  let minReorderInterval: TimeInterval
  let minRelativeMargin: Double
  let minAbsoluteBytes: UInt64
  let minRecencyLeadSeconds: TimeInterval

  private(set) var isPointerHovered = false
  private(set) var lastReorderAt: Date?
  private(set) var hasDeferredReorder = false
  private var previousTotalsByID: [String: UInt64] = [:]

  init(
    minReorderInterval: TimeInterval = 1.8,
    minRelativeMargin: Double = 0.015,
    minAbsoluteBytes: UInt64 = 8_192,
    minRecencyLeadSeconds: TimeInterval = 12.0
  ) {
    self.minReorderInterval = minReorderInterval
    self.minRelativeMargin = minRelativeMargin
    self.minAbsoluteBytes = minAbsoluteBytes
    self.minRecencyLeadSeconds = minRecencyLeadSeconds
  }

  /// Updates pointer hover state. Returns `true` when hover ends with a deferred reorder waiting.
  @discardableResult
  func setPointerHovered(_ hovered: Bool) -> Bool {
    guard isPointerHovered != hovered else { return false }
    isPointerHovered = hovered
    return !hovered && hasDeferredReorder
  }

  /// Resets reorder history when query scope (tab, dimension, period, filter, search) changes.
  func reset(now: Date = Date()) {
    lastReorderAt = now
    hasDeferredReorder = false
    previousTotalsByID.removeAll(keepingCapacity: true)
  }

  /// Returns `incoming` either in its freshly ranked order (if cooldown + hysteresis + hover allow)
  /// or re-projected onto `previous`'s stable row order with all fresh metric values preserved.
  func stabilize(
    incoming: [PaxCore.TrafficRow],
    previous: [PaxCore.TrafficRow],
    scopeChanged: Bool,
    now: Date = Date()
  ) -> [PaxCore.TrafficRow] {
    defer {
      previousTotalsByID = Dictionary(
        uniqueKeysWithValues: incoming.map { ($0.id, $0.upload &+ $0.download) })
    }
    if scopeChanged || previous.isEmpty || incoming.isEmpty {
      lastReorderAt = now
      hasDeferredReorder = false
      return incoming
    }

    let previousIDs = previous.map(\.id)
    let incomingIDs = incoming.map(\.id)
    if previousIDs == incomingIDs {
      hasDeferredReorder = false
      return incoming
    }

    let incomingByID = Dictionary(uniqueKeysWithValues: incoming.map { ($0.id, $0) })
    let preserved = projectOntoPreviousOrder(
      previous: previous, incoming: incoming, incomingByID: incomingByID)

    // Never reorder underneath a hovering pointer.
    if isPointerHovered {
      hasDeferredReorder = true
      return preserved
    }

    // Respect the 3.0s structure reorder cooldown.
    if let last = lastReorderAt, now.timeIntervalSince(last) < minReorderInterval {
      hasDeferredReorder = true
      return preserved
    }

    // Apply hysteresis deadband when the visible set is identical and only relative ranks shifted.
    if Set(previousIDs) == Set(incomingIDs),
      !crossesHysteresisDeadband(previousIDs: previousIDs, incoming: incoming)
    {
      hasDeferredReorder = true
      return preserved
    }

    lastReorderAt = now
    hasDeferredReorder = false
    return incoming
  }

  private func projectOntoPreviousOrder(
    previous: [PaxCore.TrafficRow],
    incoming: [PaxCore.TrafficRow],
    incomingByID: [String: PaxCore.TrafficRow]
  ) -> [PaxCore.TrafficRow] {
    var result: [PaxCore.TrafficRow] = []
    result.reserveCapacity(incoming.count)
    var seen = Set<String>(minimumCapacity: incoming.count)
    for old in previous {
      if let fresh = incomingByID[old.id] {
        result.append(fresh)
        seen.insert(old.id)
      }
    }
    for fresh in incoming where !seen.contains(fresh.id) {
      result.append(fresh)
    }
    return result
  }

  private func crossesHysteresisDeadband(
    previousIDs: [String], incoming: [PaxCore.TrafficRow]
  ) -> Bool {
    let prevPos = Dictionary(uniqueKeysWithValues: previousIDs.enumerated().map { ($0.element, $0.offset) })
    for (newIdx, winner) in incoming.enumerated() {
      guard let oldIdx = prevPos[winner.id], newIdx < oldIdx else { continue }
      let winnerTotal = winner.upload &+ winner.download
      let winnerGrowth = winnerTotal > (previousTotalsByID[winner.id] ?? winnerTotal)
        ? winnerTotal - (previousTotalsByID[winner.id] ?? winnerTotal)
        : 0
      // Check against rows that `winner` overtook.
      for loserIdx in (newIdx + 1)..<incoming.count {
        let loser = incoming[loserIdx]
        guard let loserOldIdx = prevPos[loser.id], loserOldIdx < oldIdx else { continue }
        let loserTotal = loser.upload &+ loser.download
        let byteMargin = max(minAbsoluteBytes, UInt64(Double(loserTotal) * minRelativeMargin))
        if winnerGrowth >= byteMargin {
          return true
        }
        if winnerTotal >= loserTotal &+ byteMargin {
          return true
        }
        if let wAt = winner.lastActiveAt, let lAt = loser.lastActiveAt,
          wAt.timeIntervalSince(lAt) >= minRecencyLeadSeconds
        {
          return true
        }
      }
    }
    return false
  }
}

extension RoutingTrafficList {
  func changedCells(
    in rows: [PaxCore.TrafficRow], columns: [Int], scopeChanged: Bool,
    previousActiveIDs: Set<String>
  ) -> [String: IndexSet] {
    if scopeChanged {
      lastCellKeys.removeAll(keepingCapacity: true)
      let allColumns = IndexSet(integersIn: columns.indices)
      return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, allColumns) })
    }
    let previousRows = Dictionary(uniqueKeysWithValues: renderedRows.map { ($0.id, $0) })
    let currentIDs = Set(rows.map(\.id))
    for oldID in lastCellKeys.keys where !currentIDs.contains(oldID) {
      lastCellKeys.removeValue(forKey: oldID)
    }
    var changes: [String: IndexSet] = [:]
    let dimension = store.dimension
    for row in rows {
      guard let previous = previousRows[row.id] else { continue }
      let nowActive = activeRowIDs.contains(row.id)
      let wasActive = previousActiveIDs.contains(row.id)
      if row == previous && nowActive == wasActive { continue }
      var changed = IndexSet()
      var rowCache = lastCellKeys[row.id] ?? [:]
      for index in columns.indices {
        let column = columns[index]
        guard
          let nextKey = routingTrafficCellKey(
            row, column: column, dimension: dimension, isActive: nowActive,
            referenceNow: referenceNow, store: store, context: context)
        else { continue }
        let prevKey =
          rowCache[column]
          ?? routingTrafficCellKey(
            previous, column: column, dimension: dimension, isActive: wasActive,
            referenceNow: referenceNow, store: store, context: context)
        rowCache[column] = nextKey
        if nextKey != prevKey {
          changed.insert(index)
        }
      }
      lastCellKeys[row.id] = rowCache
      if !changed.isEmpty { changes[row.id] = changed }
    }
    return changes
  }
}
