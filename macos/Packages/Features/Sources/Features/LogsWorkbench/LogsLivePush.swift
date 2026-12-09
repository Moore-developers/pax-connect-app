import Foundation
import PaxCore

extension LogsWorkbenchStore {
  /// True when the page is on the live first page with no active search/loading/invalidation,
  /// allowing incremental Watch `LogLiveDelta` frames to update the UI with 0 RPCs & 0 SQLite reads.
  var canConsumeLivePush: Bool {
    guard let telemetry, telemetry.liveLogPushAvailable,
      initialized, !privacyInvalid,
      followsLatestPage,
      query.isEmpty,
      requestedObject == nil, !isLoading, !pageLoading
    else { return false }
    return true
  }

  /// Merges a real-time `LogLiveDelta` directly into `liveRecords` and `liveObjects` in memory.
  func applyLiveDelta(_ delta: LogLiveDelta) {
    guard canConsumeLivePush, !delta.records.isEmpty else { return }

    var updatedRecords = liveRecords
    var recordIndex: [String: Int] = Dictionary(
      uniqueKeysWithValues: updatedRecords.enumerated().map { ($0.element.id, $0.offset) })
    var updatedObjects = liveObjects
    var objectIndex: [String: Int] = Dictionary(
      uniqueKeysWithValues: updatedObjects.enumerated().map { ($0.element.id, $0.offset) })
    var totalEvents = liveTotal
    var totalRecords = recordTotal
    var recordsChanged = false
    var objectsChanged = false

    for record in delta.records {
      guard matchesLiveScope(record), matchesLiveLevel(record) else { continue }
      let obj = liveObjectIdentity(for: record)
      let isExistingInPage = recordIndex[record.id] != nil
      let isNewRecord = !isExistingInPage && !seenLiveRecordIDs.contains(record.id)
      if isNewRecord {
        if seenLiveRecordIDs.count >= 2048 {
          seenLiveRecordIDs.removeAll(keepingCapacity: true)
        }
        seenLiveRecordIDs.insert(record.id)
        totalEvents &+= 1
        if let idx = objectIndex[obj.id] {
          let prev = updatedObjects[idx]
          updatedObjects[idx] = ObjectRow(
            id: prev.id, title: prev.title, count: prev.count + 1, symbol: prev.symbol)
        } else {
          objectIndex[obj.id] = updatedObjects.count
          updatedObjects.append(
            ObjectRow(id: obj.id, title: obj.title, count: 1, symbol: obj.symbol))
          if !directoryOrder.contains(obj.id) {
            directoryOrder.append(obj.id)
          }
        }
        objectsChanged = true
      }

      if selectedObject == "all" || selectedObject == obj.id {
        if let idx = recordIndex[record.id] {
          if updatedRecords[idx] != record {
            updatedRecords[idx] = record
            recordsChanged = true
          }
        } else {
          // O(1) append + index insert; single sort below restores descending order.
          recordIndex[record.id] = updatedRecords.count
          updatedRecords.append(record)
          totalRecords &+= 1
          recordsChanged = true
        }
      }
    }

    if recordsChanged {
      updatedRecords.sort { a, b in
        let ta = a.lastAt ?? a.firstAt ?? .distantPast
        let tb = b.lastAt ?? b.firstAt ?? .distantPast
        if ta != tb { return ta > tb }
        return a.id > b.id
      }
      if updatedRecords.count > 100 {
        updatedRecords.removeSubrange(100...)
      }
      liveRecords = updatedRecords
      recordTotal = totalRecords
    }
    if objectsChanged {
      liveTotal = totalEvents
      liveObjects = updatedObjects
    }
    if recordsChanged || objectsChanged {
      if let telemetry {
        seenSnapshot = (telemetry.history, rangeStart, telemetry.sessionGeneration)
      }
      saveCurrentTabSnapshot()
    }
  }

  private func matchesLiveScope(_ record: LogRecord) -> Bool {
    if dimension == .system {
      return record.flow == nil
    }
    guard let flow = record.flow else { return false }
    if !includeDNS && isDNSControlFlow(flow) {
      return false
    }
    return true
  }

  private func matchesLiveLevel(_ record: LogRecord) -> Bool {
    switch level {
    case .all: return true
    case .error: return record.level == .error
    case .warning: return record.level == .warning
    case .info: return record.level == .info
    }
  }

  private func isDNSControlFlow(_ flow: FlowFact) -> Bool {
    if flow.purpose == "dns" { return true }
    if flow.rule == "protocol=dns" || flow.rule == "protocol=dns => hijack-dns" { return true }
    if flow.ruleSource.hasPrefix("Pax 包：")
      && (flow.rule == "builtin=DNS 查询" || flow.rule == "builtin=DNS 接管")
    {
      return true
    }
    return false
  }

  private func liveObjectIdentity(for record: LogRecord) -> (id: String, title: String, symbol: String) {
    switch dimension {
    case .application:
      guard let flow = record.flow else {
        return ("unknown", dimension.unknown, "gearshape")
      }
      if record.categorySymbol == "app", !flow.applicationID.isEmpty {
        let title =
          !record.categoryName.isEmpty
          ? record.categoryName
          : (!flow.application.isEmpty ? flow.application : flow.applicationID)
        return (flow.applicationID, title, "app")
      }
      let title = !record.categoryName.isEmpty ? record.categoryName : dimension.unknown
      return ("system", title, "gearshape")
    case .domain:
      let host = record.flow?.primaryDomain.isEmpty == false
        ? record.flow!.primaryDomain : (record.flow?.domain ?? "")
      if host.isEmpty { return ("unknown", dimension.unknown, "") }
      return (host.lowercased(), host, "")
    case .ip:
      let ip = record.flow?.ip ?? ""
      if ip.isEmpty { return ("unknown", dimension.unknown, "") }
      return (ip, ip, "")
    case .system:
      let id = record.systemCategory.isEmpty ? "unknown" : record.systemCategory
      let title = record.categoryName.isEmpty ? dimension.unknown : record.categoryName
      return (id, title, record.categorySymbol)
    }
  }
}
