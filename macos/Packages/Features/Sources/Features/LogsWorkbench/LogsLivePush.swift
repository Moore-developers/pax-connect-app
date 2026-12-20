import Foundation
import Network
import PaxCore

extension LogsWorkbenchStore.Dimension {
  var iconKind: WorkbenchObjectIcons.Kind {
    switch self {
    case .domain: .domain
    case .application: .application
    case .ip: .ip
    case .system: .application
    }
  }
  func objectValue(_ event: LogPreviewEvent) -> String? {
    guard let raw = value(event)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
    else { return nil }
    switch self {
    case .system: return nil
    case .application: return ["未识别应用", "未识别的应用", "unknown"].contains(raw) ? nil : raw
    case .ip: return IPv4Address(raw) != nil || IPv6Address(raw) != nil ? raw : nil
    case .domain:
      guard IPv4Address(raw) == nil, IPv6Address(raw) == nil,
        raw.range(of: "^[a-zA-Z0-9_\\-]+(?:\\.[a-zA-Z0-9_\\-]+)*\\.?$", options: .regularExpression)
          != nil
      else { return nil }
      return raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
  }
}

/// Coalesces 250ms `pax-engine` log pushes into a calm 1.0s UI paint cadence and pauses
/// insertions while the pointer hovers over the log table so rows never jump under the cursor.
@MainActor
final class LogLivePushBatcher {
  let minInterval: TimeInterval = 1.0
  private(set) var isPointerHovered = false
  private var lastFlushAt: Date?
  private var buffered: [LogRecord] = []
  private var flushTask: Task<Void, Never>?

  func setPointerHovered(_ hovered: Bool, onFlush: @escaping @MainActor ([LogRecord]) -> Void) {
    guard isPointerHovered != hovered else { return }
    isPointerHovered = hovered
    if !hovered, !buffered.isEmpty {
      scheduleOrFlush(onFlush: onFlush)
    }
  }

  func enqueue(_ records: [LogRecord], onFlush: @escaping @MainActor ([LogRecord]) -> Void) {
    guard !records.isEmpty else { return }
    buffered.append(contentsOf: records)
    if buffered.count > 400 {
      buffered.removeFirst(buffered.count - 400)
    }
    guard !isPointerHovered else { return }
    scheduleOrFlush(onFlush: onFlush)
  }

  func clear() {
    flushTask?.cancel()
    flushTask = nil
    buffered.removeAll(keepingCapacity: true)
  }

  private func scheduleOrFlush(onFlush: @escaping @MainActor ([LogRecord]) -> Void) {
    let now = Date()
    if let last = lastFlushAt {
      let elapsed = now.timeIntervalSince(last)
      if elapsed < minInterval {
        guard flushTask == nil else { return }
        let wait = minInterval - elapsed
        flushTask = Task { [weak self] in
          try? await Task.sleep(for: .seconds(wait))
          guard let self, !Task.isCancelled else { return }
          self.flushTask = nil
          guard !self.isPointerHovered, !self.buffered.isEmpty else { return }
          self.flushNow(onFlush: onFlush)
        }
        return
      }
    }
    flushNow(onFlush: onFlush)
  }

  private func flushNow(onFlush: @escaping @MainActor ([LogRecord]) -> Void) {
    flushTask?.cancel()
    flushTask = nil
    let batch = buffered
    buffered.removeAll(keepingCapacity: true)
    lastFlushAt = Date()
    onFlush(batch)
  }
}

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

  /// Buffers real-time 250ms observation batches pushed directly from `pax-engine` (`PaxLiveHub`)
  /// and flushes into the UI at a calm 1.0s cadence (pausing automatically while hovered).
  func applyDirectLiveRecords(_ records: [LogRecord]) {
    guard !records.isEmpty, initialized, !privacyInvalid, followsLatestPage,
      query.isEmpty, requestedObject == nil, !isLoading, !pageLoading
    else { return }
    livePushBatcher.enqueue(records) { [weak self] batch in
      guard let self, self.initialized, !self.privacyInvalid, self.followsLatestPage,
        self.query.isEmpty, self.requestedObject == nil, !self.isLoading, !self.pageLoading
      else { return }
      self.mergeLiveRecords(batch)
    }
  }

  /// Updates pointer hover freeze on the log table.
  /// While hovered, Channel B (`logs.db-wal`) reloads defer so rows never jump under the cursor.
  func setLiveTableHovered(_ hovered: Bool) {
    guard liveTableHovered != hovered else { return }
    liveTableHovered = hovered
    if !hovered && pendingWALReload {
      pendingWALReload = false
      if followsLatestPage, query.isEmpty, requestedObject == nil, !isLoading, !pageLoading {
        scheduleReload(fresh: false, followsLatest: true, silent: true)
      }
    }
  }

  /// Merges a real-time `LogLiveDelta` directly into `liveRecords` and `liveObjects` in memory.
  func applyLiveDelta(_ delta: LogLiveDelta) {
    guard canConsumeLivePush, !delta.records.isEmpty else { return }
    mergeLiveRecords(delta.records)
  }

  private func mergeLiveRecords(_ incoming: [LogRecord]) {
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

    for var record in incoming {
      normalizeLiveRecordCategory(&record)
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

  private func normalizeLiveRecordCategory(_ record: inout LogRecord) {
    guard let flow = record.flow else { return }
    let effID =
      !flow.applicationID.isEmpty
      ? flow.applicationID : (!flow.process.isEmpty ? "process:" + flow.process : flow.application)
    let cls = PaxProcessClassifier.classify(
      objectID: effID, processPath: flow.process, displayName: flow.application)
    if cls.category == .application {
      record.categoryName = cls.name
      record.categorySymbol = cls.kind == .app ? "app" : "terminal"
    } else {
      record.categoryName = flow.purpose == "dns" ? "域名解析" : cls.name
      record.categorySymbol = "gearshape"
    }
  }

  private func matchesLiveScope(_ record: LogRecord) -> Bool {
    if dimension == .system {
      guard let flow = record.flow else { return true }
      let effID =
        !flow.applicationID.isEmpty
        ? flow.applicationID : (!flow.process.isEmpty ? "process:" + flow.process : flow.application)
      let cls = PaxProcessClassifier.classify(
        objectID: effID, processPath: flow.process, displayName: flow.application)
      return cls.category == .system
    }
    guard let flow = record.flow else { return false }
    if !includeDNS && isDNSControlFlow(flow) {
      return false
    }
    if dimension == .application {
      let effID =
        !flow.applicationID.isEmpty
        ? flow.applicationID : (!flow.process.isEmpty ? "process:" + flow.process : flow.application)
      let cls = PaxProcessClassifier.classify(
        objectID: effID, processPath: flow.process, displayName: flow.application)
      return cls.category == .application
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
      let effID =
        !flow.applicationID.isEmpty
        ? flow.applicationID : (!flow.process.isEmpty ? "process:" + flow.process : flow.application)
      let cls = PaxProcessClassifier.classify(
        objectID: effID, processPath: flow.process, displayName: flow.application)
      return (cls.id, cls.name, cls.kind == .app ? "app" : "terminal")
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
      if let flow = record.flow {
        let effID =
          !flow.applicationID.isEmpty
          ? flow.applicationID : (!flow.process.isEmpty ? "process:" + flow.process : flow.application)
        let cls = PaxProcessClassifier.classify(
          objectID: effID, processPath: flow.process, displayName: flow.application)
        if flow.purpose == "dns" { return ("network/dns", "域名解析", "gearshape") }
        if !flow.process.isEmpty { return ("network/process:" + flow.process, cls.name, "gearshape") }
        if !flow.applicationID.isEmpty { return ("network/" + flow.applicationID, cls.name, "gearshape") }
        return ("network/unknown", "未识别进程", "gearshape")
      }
      let id = record.systemCategory.isEmpty ? "unknown" : record.systemCategory
      let title = record.categoryName.isEmpty ? dimension.unknown : record.categoryName
      return (id, title, record.categorySymbol)
    }
  }
}
