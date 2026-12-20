import AppKit
import Observation
import PaxCore
import PaxUI

extension WorkbenchTrafficDetailController {
  struct LiveRefreshState {
    var sourceQuery: TrafficDetailQuery?
    var observing = false
    var inFlightTask: Task<Void, Never>?
    var throttleTask: Task<Void, Never>?
    var lastRefreshAt: Date = .distantPast
    var deferredWhileHovering = false
    var isLiveActive = false
  }

  var supportsLiveRefresh: Bool {
    guard liveTelemetry != nil, pagingUnavailable == nil,
      let agg = snapshot.aggregate, agg.summary.kind != "dns"
    else { return false }
    let w = liveState.sourceQuery?.fallbackQuery?.window ?? agg.window
    return w.isEmpty || w == "today" || w == "hour"
  }

  func startLiveRefresh() {
    guard supportsLiveRefresh, !liveState.observing else { return }
    liveState.observing = true
    liveState.isLiveActive = true
    observeLiveStorageChanges()
  }

  func observeSession() {
    guard let telemetry = liveTelemetry else { return }
    withObservationTracking {
      if session != telemetry.sessionGeneration {
        detailTask?.cancel()
        stopLiveRefresh()
        groupsView?.invalidate()
        pagingUnavailable = self.interfaceCopy.text("interface_detail.701e08d7ec")
        updateActions()
        return
      }
    } onChange: { [weak self] in
      Task { @MainActor in self?.observeSession() }
    }
  }

  func stopLiveRefresh() {
    liveState.observing = false
    liveState.inFlightTask?.cancel()
    liveState.inFlightTask = nil
    liveState.throttleTask?.cancel()
    liveState.throttleTask = nil
  }

  func liveFooterStatusText() -> String {
    if let pagingUnavailable { return pagingUnavailable }
    if liveState.isLiveActive {
      let clock = TrafficFormatting.dateAndClock(snapshot.capturedAt).clock
      let prefix = interfaceCopy.context.language == .chinese ? "实时更新 · " : "Live · "
      return prefix + clock
    }
    return interfaceCopy.text("dashboard_value.as_of")
      + TrafficFormatting.dateMinute(snapshot.capturedAt)
      + interfaceCopy.text("interface_detail.61167ae318")
  }

  private func observeLiveStorageChanges() {
    guard liveState.observing else { return }
    withObservationTracking {
      _ = PaxStorageWatcher.shared.logsVersion
      _ = PaxStorageWatcher.shared.trafficVersion
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.liveState.observing else { return }
        self.scheduleThrottledLiveRefresh()
        self.observeLiveStorageChanges()
      }
    }
  }

  private func scheduleThrottledLiveRefresh() {
    guard liveState.observing, supportsLiveRefresh else { return }
    guard liveState.throttleTask == nil else { return }
    let elapsed = Date().timeIntervalSince(liveState.lastRefreshAt)
    let delay = max(0, 1.5 - elapsed)
    liveState.throttleTask = Task { @MainActor [weak self] in
      if delay > 0.05 {
        do { try await Task.sleep(for: .milliseconds(Int(delay * 1000))) } catch { return }
      }
      guard let self, !Task.isCancelled, self.liveState.observing else { return }
      self.liveState.throttleTask = nil
      self.performLiveRefresh()
    }
  }

  private func performLiveRefresh() {
    guard liveState.observing, let telemetry = liveTelemetry, let current = snapshot.aggregate else {
      return
    }
    // Never interrupt an open hover popover or rule editor; retry cleanly in 1s.
    if groupsView?.isHoveringReadout == true || groupsView?.ruleEditorOpen == true {
      liveState.deferredWhileHovering = true
      scheduleDeferredHoverRetry()
      return
    }
    liveState.deferredWhileHovering = false
    liveState.lastRefreshAt = Date()

    var q = liveState.sourceQuery ?? TrafficDetailQuery()
    q.rowID = current.summary.id
    q.groupConnections = true
    q.readToken = "direct"
    q.cursor = ""
    q.relatedID = relatedID ?? ""
    q.limit = UInt32(max(20, min(200, groupsView?.loaded.count ?? 20)))
    if q.fallbackQuery == nil {
      var fb = TrafficFilter()
      fb.dimension =
        snapshot.dimension == .system
        ? "system" : snapshot.dimension == .domain ? "domain" : "application"
      fb.window = current.window.isEmpty ? "today" : current.window
      fb.direction = "all"
      fb.limit = 200
      q.fallbackQuery = fb
    }
    let capturedSession = session
    liveState.inFlightTask?.cancel()
    liveState.inFlightTask = Task { [weak self] in
      guard
        let next = await PaxTrafficReadStore.shared.queryTrafficDetail(
          query: q, history: telemetry.history)
      else { return }
      await MainActor.run { [weak self] in
        guard let self, !Task.isCancelled, self.liveState.observing,
          capturedSession == telemetry.sessionGeneration
        else { return }
        if self.groupsView?.isHoveringReadout == true || self.groupsView?.ruleEditorOpen == true {
          self.liveState.deferredWhileHovering = true
          self.scheduleDeferredHoverRetry()
          return
        }
        self.applyLiveDetailSnapshot(next)
      }
    }
  }

  private func scheduleDeferredHoverRetry() {
    guard liveState.throttleTask == nil else { return }
    liveState.throttleTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      guard let self, !Task.isCancelled, self.liveState.observing else { return }
      self.liveState.throttleTask = nil
      if self.liveState.deferredWhileHovering {
        self.performLiveRefresh()
      }
    }
  }

  private func applyLiveDetailSnapshot(_ next: TrafficDetail) {
    snapshot = WorkbenchTrafficDetail(
      detail: next, dimension: snapshot.dimension, context: interfaceCopy.context)
    let tabItems = [
      PaxTabBar.Item(id: "overview", title: interfaceCopy.text("ai_page.overview")),
      .init(
        id: "connections",
        title: interfaceCopy.text("interface_detail.2b39320577"),
        count: snapshot.retainedConnectionCount),
    ]
    tabs.apply(tabItems, selected: selectedTab)
    pane.status.stringValue = liveFooterStatusText()

    if selectedTab == "connections", let groupsView {
      _ = groupsView.applyLiveUpdate(next)
    } else if selectedTab == "overview" {
      render()
    }
  }
}
