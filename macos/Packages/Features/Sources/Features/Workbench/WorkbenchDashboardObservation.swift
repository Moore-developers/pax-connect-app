import AppKit
import Observation
import PaxCore

private struct DashboardRouteInput: Equatable {
  var route: NodeProfile?
  var source: String
  var running: Bool
  var status: ProtectionStatus
  var connected: Bool
  var session: UInt64
  var connectionGeneration: UInt64
  var savedPrivacy: NetworkPrivacy?
  var activePrivacy: NetworkPrivacy?
  var externalTUN: ExternalTUN?
  var activeTLS: ActiveTLS?
  var degradedReasonCode: String
  var degradedCodes: [String]
  var pathCheckState: String
  var physicalNetwork: String
  var diagnosticSessionKey: String
  var diagnosticReportAt: Date?
  var envReportAt: Date?
}
private struct DashboardTodayInput: Equatable {
  var snapshot: TrafficSnapshot?
  var available: Bool
  var connected: Bool
  var session: UInt64
  var generation: UInt64
}
private struct DashboardAnalysisInput: Equatable {
  var page: TrafficPage
  var loading: Bool
  var message: String
  var available: Bool
}
private struct DashboardAnalysisFastInput: Equatable {
  var trafficRevision: UInt64
  var todayBytes: UInt64
  var available: Bool
}

private struct DashboardLifecycleInput: Equatable {
  var connected: Bool
  var visible: Bool
  var dashboard: Bool
  var session: UInt64
}
private struct DashboardPowerInput: Equatable {
  var status: ProtectionStatus
  var enabled: Bool
  var message: String
}

extension WorkbenchDashboardViewController {
  /// Read only the region's inputs under Observation. Project/apply outside tracking and
  /// only when the effective input differs; gated regions defer apply while hidden.
  private func observeRegion<Value: Equatable>(
    _ id: String, gated: Bool = true, read: @escaping @MainActor () -> Value,
    apply: @escaping @MainActor (Value?, Value) -> Void
  ) {
    regionObserver.observe(id: id, gated: gated, read: read, apply: apply)
  }

  func observeLiveRegions() {
    guard let telemetry, let connection = liveConnection, let routes = liveRoutes else { return }
    observeRegion("lifecycle", gated: false) {
      DashboardLifecycleInput(
        connected: telemetry.connected, visible: telemetry.windowVisible,
        dashboard: telemetry.visiblePage == .dashboard, session: telemetry.sessionGeneration)
    } apply: { [weak self] _, next in
      guard let self else { return }
      PaxStorageWatcher.shared.setPaused(!next.visible)
      let visible = self.pageVisible && next.visible && next.dashboard
      self.regionObserver.setVisible(visible)
      if visible { self.startLiveSpeedTimer() } else { self.stopLiveSpeedTimer() }
      self.reconcileCalendar()
      self.syncTelemetry()
    }
    observeRegion("liveSpeed") {
      let hub = PaxLiveHub.shared
      return "\(hub.connected ? 1 : 0):\(hub.tickRevision)"
    } apply: { [weak self] _, _ in
      guard let self else { return }
      let hub = PaxLiveHub.shared
      if hub.connected && hub.tickRevision > 0 {
        self.stopLiveSpeedTimer()
      } else if self.pageVisible && self.telemetry?.windowVisible != false {
        self.startLiveSpeedTimer()
      }
      self.tickLiveSpeed()
    }
    observeRegion("power") {
      DashboardPowerInput(
        status: connection.status, enabled: connection.canToggleProxy,
        message: connection.proxyMessage)
    } apply: { [weak self] _, _ in
      guard let self else { return }
      self.modeForConnection()
    }
    observeRegion("route") { [weak self] in
      let running = connection.status == .protected || connection.status == .degraded
      let route = self?.overviewRoute(routes: routes, connection: connection, running: running)
      let diag = connection.trafficPathStore?.network
      return DashboardRouteInput(
        route: route, source: route.map { routes.sourceName($0.sourceID) } ?? "",
        running: running, status: connection.status,
        connected: connection.connection == .connected,
        session: telemetry.sessionGeneration,
        connectionGeneration: connection.connectionGeneration,
        savedPrivacy: connection.savedPrivacy,
        activePrivacy: connection.activePrivacy,
        externalTUN: connection.externalTUN,
        activeTLS: connection.activeTLS,
        degradedReasonCode: connection.degradedReason?.code ?? "",
        degradedCodes: connection.degradedReasons.map(\.code),
        pathCheckState: connection.currentPathCheck.state,
        physicalNetwork: routes.physicalEgress?.network ?? "",
        diagnosticSessionKey: diag?.verifiedSessionKey ?? "",
        diagnosticReportAt: diag?.report?.at,
        envReportAt: diag?.currentEnvironment?.report?.at)
    } apply: { [weak self] old, next in
      guard let self else { return }
      if old?.session != next.session {
        self.live.routeTrendCache.removeAll()
        self.live.prewarmedCatalogRevision = 0
      }
      let changed =
        old?.route?.id != next.route?.id
        || old?.route?.configRevision != next.route?.configRevision
      if changed || old?.session != next.session {
        self.live.trendFailed = false
        if let route = next.route,
          let cached = self.live.routeTrendCache[
            DashboardLiveState.trendCacheKey(id: route.id, revision: route.configRevision)]
        {
          // L1: O(1) 0.01ms 命中内存热字典，切线零闪烁直出完整 30 点曲线！
          self.live.trendHistory = cached
          self.live.trendRouteID = route.id
          self.live.trendConfigRevision = route.configRevision
        } else {
          self.live.trendHistory = []
          self.live.trendRouteID = ""
        }
        if changed { self.requestRead(.route, restart: true) }
      }
      self.applyRoute(routes: routes, connection: connection, running: next.running)
    }
    // L4: 概览可见时，后端探测或本地 route-history.json / route-measurements.json 落盘即直出。
    observeRegion("routeHistoryFast") {
      telemetry.history.routeHistoryRevision &+ PaxStorageWatcher.shared.routesVersion
    } apply: { [weak self] old, next in
      guard let self, let old, old != next else { return }
      self.requestRead(.route, restart: true)
    }
    observeRegion("today") {
      DashboardTodayInput(
        snapshot: connection.todayTraffic, available: telemetry.trafficAvailable,
        connected: telemetry.connected, session: telemetry.sessionGeneration,
        generation: telemetry.trafficDataInvalidationGeneration)
    } apply: { [weak self] old, next in
      guard let self else { return }
      if old?.session != next.session || old?.generation != next.generation {
        self.live.trafficFailed = false
        self.live.trafficTrendPage = nil
        self.live.trafficTrendFailed = false
        self.live.cachedYesterday = nil
        self.live.cachedHourly = nil
        self.live.todayTrafficAnchor = nil
        self.live.todayProxyAnchor = nil
        self.live.todayDirectAnchor = nil
      }
      self.reconcileCalendar()
      self.applyTraffic()
      self.applyRoute(
        routes: routes, connection: connection,
        running: connection.status == .protected || connection.status == .degraded)
      if next.available && (old == nil || old?.available == false) && !self.todayLoaded {
        self.requestRead(.today, restart: true)
      }
    }
    observeRegion("analysis") { [weak self] in
      DashboardAnalysisInput(
        page: self?.analysisStore.livePage ?? TrafficPage(),
        loading: self?.analysisStore.liveLoading ?? false,
        message: self?.analysisStore.stateMessage ?? "", available: telemetry.trafficAvailable)
    } apply: { [weak self] old, next in
      guard let self else { return }
      self.presentAnalysis()
      if !self.live.initialAnalysisRequested && self.analysisStore.livePage.items.isEmpty {
        self.live.initialAnalysisRequested = true
        self.requestRead(.analysis, restart: true)
      }
    }
    // 单一真源 1s WAL 实时刷新：OS 级 kqueue 监听 traffic.db-wal 变化（零依赖 pax-connectd Watch），
    // 同步静默重读今日总流量与流量分析（~4 ms，原子替换，零闪白、零双管线脑裂）。
    observeRegion("analysisFast") {
      let snap = connection.todayTraffic
      return DashboardAnalysisFastInput(
        trafficRevision: telemetry.history.trafficRevision &+ PaxStorageWatcher.shared.trafficVersion,
        todayBytes: snap.uploadBytes &+ snap.downloadBytes,
        available: telemetry.trafficAvailable)
    } apply: { [weak self] old, next in
      guard let self, let old else { return }
      let revMoved = next.trafficRevision != old.trafficRevision
      guard revMoved else { return }
      let now = Date()
      if let last = self.live.lastFastAnalysisAt, now.timeIntervalSince(last) < 1.5 { return }
      self.live.lastFastAnalysisAt = now
      self.requestRead(.today, restart: false)
      if !self.analysisStore.liveLoading {
        self.requestRead(.analysis, restart: false)
      }
    }
    observeRegion("activity") {
      [
        telemetry.sessionGeneration, telemetry.invalidationGeneration,
        PaxStorageWatcher.shared.logsVersion,
        telemetry.available && telemetry.logViewsAvailable ? 1 : 0,
      ]
    } apply: { [weak self] old, next in
      guard let self else { return }
      if let old, old.prefix(2) != next.prefix(2) {
        self.syncOverviewValidity()
      }
      self.applyActivity()
      let logsMoved = old != nil && old?[2] != next[2]
      let ready = next.last == 1
      if logsMoved || !self.live.initialActivityRequested || (ready && old?.last == 0) {
        self.live.initialActivityRequested = true
        self.requestRead(.activity, restart: !logsMoved)
      }
    }
    observeRegion("feedback") {
      connection.feedback
    } apply: { [weak self] _, _ in
      self?.applyActivity(problems: true, operations: false)
    }
    observeRegion("action") {
      DashboardInsightProjection.action(
        hasRoutes: routes.routes.contains { !$0.hidden },
        channelFailed: connection.currentPathSupported && connection.proxyEnabled
          && connection.currentPathCheck.state == "failed",
        needsAuthorization: connection.needsServiceAuthorization
          && !connection.authorizationSheetPresented)
    } apply: { [weak self] _, next in
      self?.applyAction(next)
    }
  }

  func installCalendarNotifications() {
    for name in [
      Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange,
      .NSSystemClockDidChange,
    ] {
      calendarObservers.append(
        NotificationCenter.default.addObserver(
          forName: name, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.reconcileCalendar() } })
    }
    workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in Task { @MainActor [weak self] in self?.reconcileCalendar() } }
  }

  func reconcileCalendar() {
    let next = DashboardCalendarIdentity()
    guard next != calendarIdentity else { return }
    calendarIdentity = next
    todayLoaded = false
    live.trafficFailed = false
    live.trafficTrendPage = nil
    live.trafficTrendFailed = false
    live.todayTrafficAnchor = nil
    live.todayProxyAnchor = nil
    live.todayDirectAnchor = nil
    analysisStore.stopLive()
    analysisStore.livePage = TrafficPage()
    live.problems = []
    live.operations = []
    live.activityInvalidation = nil
    live.activityHistory = nil
    live.problemsLoaded = false
    live.operationsLoaded = false
    live.problemsFailed = false
    live.operationsFailed = false
    live.lastPresentedActivity = nil
    applyTraffic()
    applyActivity()
    presentAnalysis()
    for group in [DashboardReadGroup.today, .analysis, .activity] {
      requestRead(group, restart: true)
    }
  }
}
