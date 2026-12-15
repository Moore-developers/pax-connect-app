import AppKit
import PaxCore
import PaxUI

extension WorkbenchDashboardViewController {
  func applyDashboardLanguage() {
    let c = interfaceCopy.context
    let isEN = c.language == .english
    analysisList.applyLanguage(c)
    analysis.applyCopy(
      title: c.text("dashboard.analysis_today"),
      dimensions: [
        RoutingWorkbenchStore.Dimension.application.title(context: c),
        RoutingWorkbenchStore.Dimension.domain.title(context: c),
        c.text("dashboard.system"),
      ],
      directions: [c.text("dashboard.all_exits"), c.text("common.proxy"), c.text("common.direct")],
      hint: "")
    renderAnalysis()
    mode.apply(labels: [c.text("common.proxy"), c.text("common.direct")])

    var routeCopy = PaxCurrentRouteCard.Copy()
    routeCopy.latencyTitle = c.text("traffic_details.abe05d4485")
    routeCopy.latencyCopy = timeSeriesCopy(c)
    routeCopy.noSelection = c.text("dashboard.route.none")
    routeCopy.comparison = c.text("dashboard.route.comparison")
    routeCopy.protocolLabel = c.text("dashboard.route.protocol")
    routeCopy.exitLabel = c.text("dashboard.route.exit")
    routeCopy.measuredPrefix = c.text("dashboard.route.measured_prefix")
    routeCopy.region = c.text("dashboard.region")
    routeCopy.switchRoute = c.text("dashboard.switch")
    routeCopy.avgJitterLabel = isEN ? "Avg / Jitter" : "均值 / 抖动"
    routeCopy.activeConnLabel = isEN ? "Active Conns" : "活跃连接"
    routeCopy.connUnit = isEN ? "active" : "条并发"
    routeCopy.standbyMeasuredPrefix = isEN ? "Last tested " : "上次测速 "
    routeCopy.standbyConnLabel = isEN ? "Inactive" : "未接管"
    routeCard.applyCopy(routeCopy)

    var totalCopy = PaxTotalTrafficCard.Copy()
    totalCopy.title = isEN ? "Total Traffic" : "总流量"
    totalCopy.today = isEN ? "Today" : "今日"
    totalCopy.month = isEN ? "Month" : "本月"
    totalCopy.proxy = c.text("common.proxy")
    totalCopy.direct = c.text("common.direct")
    totalCopy.blocked = isEN ? "Blocked" : "阻断"
    totalCopy.clearProxy = isEN ? "× Proxy" : "× 仅看代理"
    totalCopy.clearDirect = isEN ? "× Direct" : "× 仅看直连"
    totalCopy.clearBlocked = isEN ? "× Blocked" : "× 仅看阻断"
    totalTrafficCard.applyCopy(totalCopy)

    changesCard.applyTitle(
      c.text("dashboard.changes"), failedSuffix: c.text("dashboard.update_failed"))
    modeForConnection()
    if let routes = liveRoutes, let connection = liveConnection {
      applyRoute(routes: routes, connection: connection, running: connection.proxyEnabled)
      applyTraffic()
      applyLiveSpeedCards()
      applyActivity()
    }
    if let action = currentAction {
      actionCard.apply(DashboardInsightProjection.actionModel(action, context: c))
    }
  }
}
