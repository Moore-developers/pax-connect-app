import CoreFoundation
import CryptoKit
import Darwin
import Foundation
import Observation
import PaxCore
import PaxUI

/// UI 阶段隔离的目录与编辑会话；节点复用 NodeProfile，附加数据仅用于本地呈现。
@MainActor @Observable
final class RouteWorkbenchStore {
  struct Measurement: Equatable, Sendable {
    var value: Double?
    var failure: String?
    var historical = false
    var time: String?
    var running = false
    var queued = false
    var samples: [Double] = []
    var text: String { text(context: .chinese) }
    func text(context: PresentationContext) -> String {
      if historical && !running { return context.text("model_copy.4b9de3393d") }
      return running
        ? (queued ? context.text("model_copy.fe0aaa98b9") : context.text("model_copy.105a9082c3"))
        : failure ?? value.map(MeasurementFormatting.number) ?? "—"
    }
    var caption: String { caption(context: .chinese) }
    func caption(context: PresentationContext) -> String {
      if historical && !running {
        return (time.map { $0 + " · " } ?? "") + context.text("model_copy.4b9de3393d")
      }
      return running
        ? (queued ? context.text("model_copy.fe0aaa98b9") : context.text("model_copy.33037aadf0"))
        : time.map {
          $0
            + (failure == nil
              ? context.text("model_copy.ec1a014d5b") : context.text("model_copy.627005de77"))
        } ?? context.text("model_copy.092b520558")
    }
  }
  struct Presentation: Equatable {
    var exitIP: String?
    var exitLocation: ExitLocation?
    var lastExitLocation: ExitLocation?
    var exitMessage: String?
    var exitAt: Date?
    var latencyAt: Date?
    var cfIP: String?
    var cfPreferred = false
    var latency = Measurement()
    var firstConnection = Measurement()
    var speed = Measurement()
    var cfLatency = Measurement()
    var uploadMB: Double?
    var downloadMB: Double?
    var activeConnections: Int?
    /// 所选时间窗内新建的连接总数；与 activeConnections（此刻打开的连接）不同。
    var windowConnections: UInt64?
    var transferSamples: PaxTimeSeries?
    var chain: Chain?
    var override = false
  }
  struct Chain: Equatable {
    var front: String
    var final: String
  }
  struct Group: Equatable, Identifiable {
    enum Kind: Equatable { case custom, subscription }
    let id: String
    var name: String
    var members: Set<String>
    var kind: Kind = .custom
    var displayTitle: String { "\(name.isEmpty ? "新分组" : name)（\(members.count)）" }
  }
  struct Candidate: Equatable, Identifiable, Sendable {
    var id: String { ip }
    let ip: String
    var measurement: Measurement
    var network = ""
    var validUntil: Date?
  }
  struct Draft: Equatable, Sendable {
    var id: String
    var revision: UInt64 = 0
    var name: String
    var server: String
    var port: String
    var host: String
    var sni: String
    var cf = false
    var recordFragment = false
    var preferredIP: String?
    var json: String
    var frontID: String?
    var frozenFront: NodeProfile?
    var frozenFinal: NodeProfile?
    var chainContext = ""
    var chainRevision: UInt64 = 0
  }
  enum Sort: String, CaseIterable {
    case source = "默认顺序"
    case name = "名称"
    case nameDown = "名称 ↓"
    case featureUp = "特性 ↑"
    case featureDown = "特性 ↓"
    case addressUp = "出口地址 ↑"
    case addressDown = "出口地址 ↓"
    case latencyUp = "延迟 ↑"
    case latencyDown = "延迟 ↓"
    case speedUp = "速度 ↑"
    case speedDown = "速度 ↓"
  }
  var sortColumn: Int? {
    switch sort {
    case .source: nil
    case .name, .nameDown: 1
    case .featureUp, .featureDown: 2
    case .addressUp, .addressDown: 3
    case .latencyUp, .latencyDown: 4
    case .speedUp, .speedDown: 5
    }
  }
  var sortAscending: Bool {
    ![Sort.nameDown, .featureDown, .addressDown, .latencyDown, .speedDown].contains(sort)
  }
  func sortByColumn(_ column: Int, ascending: Bool) {
    switch column {
    case 1: perform(.sort(ascending ? .name : .nameDown))
    case 2: perform(.sort(ascending ? .featureUp : .featureDown))
    case 3: perform(.sort(ascending ? .addressUp : .addressDown))
    case 4: perform(.sort(ascending ? .latencyUp : .latencyDown))
    case 5: perform(.sort(sortColumn == 5 && ascending ? .speedUp : .speedDown))
    default: break
    }
  }
  enum Test { case latency, exit, speed, cf }
  enum Intent {
    case search(String)
    case group(String)
    case sort(Sort)
    case use(String)
    case test(String, Test)
    case refresh
    case remove(String)
  }

  private let session: WorkbenchDemoStore?
  let routes: RoutesStore?
  let connectionStore: ConnectionStore?
  private(set) var nodes: [NodeProfile] {
    get { routes?.routes ?? session?.catalog.routes ?? [] }
    set {
      guard routes == nil else { return }
      session?.replaceRouteCatalog(newValue)
    }
  }
  var isLive: Bool { routes != nil }
  var physicalNetwork: String {
    routes?.connected == true ? routes?.physicalEgress?.network ?? "" : ""
  }
  var hasCFDisplayedBatch: Bool { routes != nil }
  var hasCFRegions: Bool { routes != nil }
  var hasCFSingleTests: Bool { routes != nil }
  var hasCFWorkspace: Bool { routes != nil }
  func cfRequest(_ request: MeasurementRequest) async throws -> MeasurementReply {
    guard let routes else { throw EditError(code: "model_copy.b82a89751c") }
    return try await routes.measurement(request)
  }
  func cancelCFOperation(_ id: String) async throws {
    try await routes?.cancelMeasurementOperation(id)
  }
  var hasCFCandidates: Bool { routes != nil }
  func refreshPhysical() async {
    guard let routes else { return }
    _ = try? await routes.measurement(.refreshEgress)
  }
  var currentRouteID: String? { connectionStore?.currentRoute?.id ?? session?.currentRouteID }
  var isRunning: Bool {
    if let connectionStore {
      return connectionStore.status == .protected || connectionStore.status == .degraded
    }
    return session?.isRunning ?? false
  }
  var isStarting: Bool { connectionStore?.proxyStarting == true || session?.scenario == .starting }
  var canSelectRoute: Bool {
    if let connectionStore { return connectionStore.canSelectRoute }
    return session?.canOperate ?? false
  }
  var canEdit: Bool {
    routes.map {
      $0.canWrite && connectionStore?.serviceUpdating == false
    } ?? true
  }
  var canImport: Bool {
    routes.map {
      $0.canWrite && connectionStore?.serviceUpdating == false
    } ?? true
  }
  func makeImportSession() -> RouteImportSession {
    if let routes { return RouteImportSession(routes: routes) }
    return RouteImportSession(
      preview: { [self] text, _, _ in
        let nodes = try importPreview(text)
        return RoutesPreview(
          token: "demo", revision: 0,
          items: nodes.enumerated().map { index, node in
            RoutePreviewItem(
              id: node.id, route: node, errorCode: "", duplicate: false, line: UInt32(index + 1))
          })
      }, cancel: { _ in },
      confirm: { [self] preview, selected in
        commitImport(preview.items.filter { selected.contains($0.id) }.compactMap(\.route))
      })
  }
  func canTest(_ id: String) -> Bool {
    guard let routes else { return true }
    return routes.canWrite
      && !routes.isTesting(id) && node(id)?.hidden == false
      && connectionStore?.serviceUpdating == false
  }
  func canDiagnose(_ id: String) -> Bool {
    canTest(id) && routes != nil
  }
  func diagnose(_ id: String) {
    guard let routes, let node = node(id), canDiagnose(id) else { return }
    Task { await routes.perform(.diagnose(node)) }
  }
  func canDownload(_ id: String) -> Bool {
    guard let routes else { return true }
    return routes.canWrite
      && (routes.downloadOperationID.isEmpty || routes.downloadQueue?.mode == "single")
      && node(id)?.hidden == false
      && connectionStore?.serviceUpdating == false
  }
  func isDownloadQueued(_ id: String) -> Bool {
    routes?.downloadQueue?.queuedRouteIDs.contains(id) == true
  }
  func isDownloading(_ id: String) -> Bool { routes?.downloadingRouteIDs.contains(id) == true }
  var hasLatencyTests: Bool { routes?.hasLatencyTests == true }
  var hasActiveChecks: Bool { hasLatencyTests || hasExitQueries || hasDownload }
  func isChecking(_ id: String) -> Bool { isTestingLatency(id) || isQueryingExit(id) }
  func stopCheck(_ id: String) {
    if isTestingLatency(id) { stopTests(id) }
    if isQueryingExit(id) { stopExitQueries(id) }
  }
  func stopAllChecks() {
    if hasLatencyTests { stopTests() }
    if hasExitQueries { stopExitQueries() }
    if hasDownload { stopDownload() }
  }
  func stopTests(_ id: String? = nil) {
    guard let routes else { return }
    Task { await routes.cancelTests(routeID: id) }
  }
  func stopDownload(_ id: String? = nil) {
    guard let routes, !routes.downloadOperationID.isEmpty else { return }
    Task { await routes.cancelDownload(routeID: id) }
  }
  var certificateFailures: [NodeProfile] { routes?.certificateFailures ?? [] }
  func confirmCertificateFailures(_ frozen: [NodeProfile]) async throws {
    guard let routes else { return }
    try await routes.confirmTLSBatch(frozen)
  }
  var canConfirmCertificateFailures: Bool {
    routes?.canWrite == true && connectionStore?.serviceUpdating == false
  }
  var canManage: Bool { true }
  var canManageGroups: Bool {
    routes.map {
      $0.canWrite && connectionStore?.serviceUpdating == false
    } ?? true
  }
  var catalogRevision: UInt64 { routes?.catalogRevision ?? 0 }
  var canToggleProxy: Bool { connectionStore?.canToggleProxy ?? (session?.canOperate ?? false) }
  var statusMessage: String {
    if let routes {
      // Failures have one owner in the shared header. Keep only non-error task feedback here.
      if !routes.connected { return "" }
      if connectionStore?.unresolvedFeedback.contains(where: { $0.detail == routes.message })
        == true
      {
        return ""
      }
      return message.isEmpty ? routes.message : message
    }
    return message
  }
  func toggleProxy() {
    guard !isLive, canToggleProxy else { return }
    session?.perform(.toggleProxy)
  }

  var canBatchTest: Bool {
    routes.map { $0.canWrite } ?? true
  }
  var canBatchExit: Bool {
    canBatchTest && connectionStore?.serviceUpdating != true
  }
  var canBatchDownload: Bool {
    canBatchTest && (routes.map { $0.downloadOperationID.isEmpty } ?? true)
  }
  var hasDownload: Bool { routes?.downloadOperationID.isEmpty == false }
  var downloadParallel: Int { Int(routes?.measurementPreferences?.download ?? 8) }
  func performTest(_ frozen: [NodeProfile], kind: Test, forceRefresh: Bool = false) {
    guard !frozen.isEmpty else { return }
    if let routes {
      Task {
        if kind == .exit {
          await routes.perform(.queryExitBatch(frozen))
        } else {
          await routes.performBatch(frozen, download: kind == .speed, forceRefresh: forceRefresh)
        }
      }
    } else {
      for route in frozen {
        perform(.test(route.id, kind))
      }
    }
  }
  /// 线路详情的流量信号刷新（`.routeDetail`）；nil（演示 / 测试装配）时只在打开与用户操作时读。
  @ObservationIgnored var refresh: PaxRefresh?
  init(routes: RoutesStore, connection: ConnectionStore, refresh: PaxRefresh? = nil) {
    self.refresh = refresh
    self.routes = routes
    self.connectionStore = connection
    self.session = nil
  }
  private(set) var presentations: [String: Presentation] = [:]
  private(set) var originals: [String: NodeProfile] = [:]
  private var configs: [String: String] = [:]
  private(set) var originalJSON: [String: String] = [:]
  private var demoGroups: [Group] = []
  private(set) var groups: [Group] {
    get {
      routes?.groups.map { Group(id: $0.id, name: $0.name, members: Set($0.memberIDs)) }
        ?? demoGroups
    }
    set { if routes == nil { demoGroups = newValue } }
  }
  private(set) var search = ""
  private(set) var selectedGroup = "all"
  private(set) var sort: Sort = .source
  var message = ""
  private(set) var demoRefreshing = false
  var refreshing: Bool {
    guard let routes else { return demoRefreshing }
    return currentSubscription.map { routes.isRefreshing($0.id) } ?? false
  }
  var currentSubscription: SubscriptionSummary? { subscription(selectedGroup) }
  func subscription(_ groupID: String) -> SubscriptionSummary? {
    guard groupID.hasPrefix("subscription:") else { return nil }
    let id = String(groupID.dropFirst("subscription:".count))
    return routes?.subscription(for: id)
  }
  func canRefreshSubscription(_ groupID: String) -> Bool {
    guard let routes, let source = subscription(groupID) else { return false }
    return routes.canWrite && !routes.isRefreshing(source.id)
  }
  var refreshRoute: NodeProfile? { routes?.selectedRoute }
  var canRefreshViaRoute: Bool {
    routes != nil && refreshRoute != nil
  }
  func refreshSubscription(_ groupID: String, viaRoute: Bool) {
    guard let routes, canRefreshSubscription(groupID), let source = subscription(groupID) else {
      return
    }
    if viaRoute {
      guard canRefreshViaRoute, let route = refreshRoute else { return }
      Task { await routes.perform(.refreshVia(source, route)) }
    } else {
      Task { await routes.perform(.refresh(source)) }
    }
  }
  func refreshSavedSubscription(_ groupID: String) {
    guard let routes, canRefreshSubscription(groupID), let source = subscription(groupID) else {
      return
    }
    Task { await routes.perform(.refreshSaved(source)) }
  }
  func replaceSubscription(_ groupID: String, address: String, agent: String) {
    guard let routes, canRefreshSubscription(groupID), let source = subscription(groupID) else {
      return
    }
    Task { await routes.perform(.replaceSource(source, address, agent)) }
  }
  var canEditSubscriptionSource: Bool { routes != nil }
  let cfEntryTests = RouteCFEntryTests()
  private var refreshTask: Task<Void, Never>?
  private var tasks: [String: Task<Void, Never>] = [:]
  private var testTokens: [String: UUID] = [:]
  init(session: WorkbenchDemoStore) {
    self.session = session
    self.routes = nil
    self.connectionStore = nil
    loadDemoData()
  }
  private func loadDemoData() {
    guard let session else { return }
    let localIDs: Set<String> = ["hk", "jp", "new", "failed", "tls-error", "ss"]
    let fixtureItems = session.qualityItems.filter { !localIDs.contains($0.id) }
    nodes = []
    presentations = [:]
    let en = session.isEnglish
    let t1430 = en ? "Today 14:30" : "今日 14:30"
    let t1418 = en ? "Today 14:18" : "今日 14:18"
    let t1420 = en ? "Today 14:20" : "今日 14:20"
    let t1431 = en ? "Today 14:31" : "今日 14:31"
    for (index, item) in fixtureItems.enumerated() {
      let cf = item.protocolName == "VMess"
      let node = NodeProfile(
        id: item.id, name: item.name, protocolName: item.protocolName.lowercased(),
        server: cf ? "172.64.79.122" : "198.51.100.\(30 + index)", port: 443, group: item.source,
        serverName: "edge.example.net", revision: 1,
        transport: cf ? "ws" : item.protocolName == "Hysteria2" ? "quic" : "tcp", security: "tls",
        sourceID: "rn", origin: "subscription")
      nodes.append(node)
      let transfers = demoRouteTransferSeries()
      presentations[node.id] = Presentation(
        exitIP: "198.51.100.24", cfIP: cf ? node.server : nil, cfPreferred: cf,
        latency: Measurement(
          value: item.samples.last?.milliseconds, time: t1430,
          samples: item.samples.compactMap(\.milliseconds)),
        speed: Measurement(
          value: index == 1 ? 1.9 : 4.1, time: t1418, samples: [3.4, 3.8, 3.6, 4.2, 3.9, 4.1]),
        cfLatency: cf
          ? Measurement(value: 38, time: t1420, samples: [44, 42, 47, 43, 40, 38])
          : Measurement(),
        uploadMB: [220.0, 96.0, 148.0, 64.0, 32.0][index % 5],
        downloadMB: [2180.0, 840.0, 1320.0, 510.0, 190.0][index % 5],
        activeConnections: 24,
        windowConnections: 312, transferSamples: transfers)
    }
    let localGroup = en ? "Local Routes" : "本地线路"
    for (id, name, proto, transport) in [
      ("hk", en ? "Hong Kong · Standard" : "香港 · 标准", "vless", "tcp"),
      ("jp", en ? "Tokyo · Standard" : "东京 · 标准", "trojan", "tcp"),
      ("new", en ? "Taipei · New" : "台北 · 新增", "vless", "ws"),
      ("failed", en ? "Osaka · Download Failed" : "大阪 · 下载失败", "vmess", "ws"),
      ("tls-error", en ? "Seoul · TLS Error" : "首尔 · TLS 异常", "trojan", "tcp"),
      ("ss", en ? "Hong Kong · AEAD" : "香港 · AEAD", "shadowsocks", "tcp"),
    ] {
      nodes.append(
        NodeProfile(
          id: id, name: name, protocolName: proto, server: "203.0.113.\(50 + nodes.count)",
          port: 443, group: localGroup, serverName: "edge.example.net", revision: 1,
          transport: transport, security: proto == "shadowsocks" ? "none" : "tls", origin: "local"))
      presentations[id] =
        id == "new"
        ? Presentation()
        : Presentation(
          exitIP: "203.0.113.60",
          latency: Measurement(
            value: id == "tls-error" ? nil : 68,
            failure: id == "tls-error" ? (en ? "Certificate verification failed" : "证书验证失败") : nil,
            time: t1430),
          speed: Measurement(
            value: id == "failed" || id == "tls-error" ? nil : 6.2,
            failure: id == "failed" ? (en ? "Download timed out" : "下载请求超时") : nil,
            time: id == "failed" ? t1431 : nil))
    }
    groups = [
      Group(id: "work", name: en ? "Work" : "工作", members: ["vless-fast", "hk", "vmess-primary"]),
      Group(id: "media", name: en ? "Media" : "影音", members: ["vmess", "jp"]),
      Group(id: "backup", name: en ? "Backup" : "备用", members: ["hy2", "new", "failed"]),
    ]
    syncSession()
  }
  func refreshDemoLanguage() {
    guard !isLive else { return }
    loadDemoData()
  }
  #if DEBUG
    func createDemoShowcaseChain(front: String, final: String, name: String) -> String? {
      guard let id = try? createChain(front: front, final: final, name: name) else { return nil }
      let t = session?.isEnglish == true ? "Today 14:32" : "今日 14:32"
      presentations[id] = Presentation(
        exitIP: "198.51.100.88",
        latency: Measurement(value: 92, time: t, samples: [98, 94, 92]),
        speed: Measurement(value: 8.6, time: t, samples: [8.2, 8.6]),
        uploadMB: 42, downloadMB: 680, activeConnections: 12,
        chain: Chain(front: front, final: final))
      if let idx = groups.firstIndex(where: { $0.id == "work" }) {
        groups[idx].members.insert(id)
      }
      if let nodeIdx = nodes.firstIndex(where: { $0.id == id }) {
        let created = nodes.remove(at: nodeIdx)
        nodes.insert(created, at: 0)
      }
      syncSession()
      return id
    }
  #endif
  /// 订阅成员由既有来源ID派生，自定义成员仍由用户维护；单遍 O(R) 分桶避免 O(S×R)。
  var subscriptionGroups: [Group] {
    if let routes {
      var bySource: [String: Set<String>] = [:]
      for node in nodes where !node.hidden && !node.sourceID.isEmpty {
        bySource[node.sourceID, default: []].insert(node.id)
      }
      return routes.subscriptions.map { source in
        Group(
          id: "subscription:" + source.id, name: source.name,
          members: bySource[source.id] ?? [],
          kind: .subscription)
      }
    }
    var result: [Group] = []
    var indexByID: [String: Int] = [:]
    for node in nodes where !node.hidden && node.origin == "subscription" && !node.sourceID.isEmpty
    {
      let id = "subscription:" + node.sourceID
      if let index = indexByID[id] {
        result[index].members.insert(node.id)
      } else {
        indexByID[id] = result.count
        result.append(
          Group(
            id: id,
            name: routes.map { $0.sourceName(node.sourceID) }.flatMap { $0.isEmpty ? nil : $0 }
              ?? (node.group.isEmpty ? "订阅" : node.group), members: [node.id],
            kind: .subscription))
      }
    }
    return result
  }
  var canDeleteSubscriptions: Bool {
    routes?.canWrite == true && connectionStore?.serviceUpdating == false
  }
  func deleteSubscriptionGroup(_ id: String, expectedRevision: UInt64) async throws -> UInt64 {
    guard let routes,
      let source = routes.subscriptions.first(where: { "subscription:" + $0.id == id })
    else { throw EditError(code: "model_copy.f75ac3b4d3") }
    let committedRevision = try await routes.deleteSubscription(
      source, expectedCatalogRevision: expectedRevision)
    if selectedGroup == id { selectedGroup = "all" }
    return committedRevision
  }
  var defaultMembers: Set<String> {
    Set(nodes.filter { !$0.hidden && $0.sourceID.isEmpty }.map(\.id))
  }
  var displayGroups: [Group] { subscriptionGroups + groups }
  var visible: [NodeProfile] {
    guard session?.scenario != .empty else { return [] }
    let selectedMembers =
      selectedGroup == "all"
      ? nil
      : selectedGroup == "default"
        ? defaultMembers : displayGroups.first { $0.id == selectedGroup }?.members
    var result = nodes.filter {
      !$0.hidden && (selectedGroup == "all" || selectedMembers?.contains($0.id) == true)
        && (search.isEmpty
          || ($0.name + $0.server + $0.protocolName).localizedCaseInsensitiveContains(search))
    }
    if session?.scenario == .few { result = Array(result.prefix(1)) }
    switch sort {
    case .source: break
    case .name, .nameDown:
      result.sort {
        sort == .name
          ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
          : $0.name.localizedStandardCompare($1.name) == .orderedDescending
      }
    case .featureUp, .featureDown, .addressUp, .addressDown:
      let address = sort == .addressUp || sort == .addressDown
      let ascending = sort == .featureUp || sort == .addressUp
      let keys = Dictionary(
        uniqueKeysWithValues: result.map { node -> (String, String?) in
          let value = rowInfo(node.id)
          if address { return (node.id, value.exitIP) }
          let tags = [value.cfIP == nil ? "" : "CF", value.chain == nil ? "" : "链式"].filter {
            !$0.isEmpty
          }
          return (node.id, tags.isEmpty ? nil : tags.joined(separator: " · "))
        })
      result.sort { a, b in
        let left = keys[a.id] ?? nil
        let right = keys[b.id] ?? nil
        if left == nil || right == nil { return left != nil && right == nil }
        guard let left, let right else { return false }
        let comparison = left.localizedStandardCompare(right)
        if comparison == .orderedSame { return a.id < b.id }
        return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
      }
    default:
      let speed = sort == .speedUp || sort == .speedDown
      let ascending = sort == .latencyUp || sort == .speedUp
      let values = Dictionary(
        uniqueKeysWithValues: result.map { node -> (String, Double?) in
          let p = rowInfo(node.id)
          let metric = speed ? p.speed : p.latency
          return (node.id, metric.historical ? nil : metric.value)
        })
      result.sort { a, b in
        let av = values[a.id] ?? nil
        let bv = values[b.id] ?? nil
        guard let av else { return false }
        guard let bv else { return true }
        return av == bv ? a.id < b.id : ascending ? av < bv : av > bv
      }
    }
    return result
  }
  func node(_ id: String) -> NodeProfile? {
    if let routes { return routes.route(for: id) }
    return nodes.first { $0.id == id }
  }
  func certificateWarning(_ id: String, context: PresentationContext = .chinese) -> String? {
    if let active = connectionStore?.activeTLS, active.routeID == id, active.skipped {
      return context.text("route_readouts.a8ebd80652")
    }
    guard let node = node(id), node.security == "tls" else { return nil }
    return node.tlsPolicy?.mode == .skipVerify ? context.text("route_readouts.a8ebd80652") : nil
  }
  func certificateExplanation(_ id: String, context: PresentationContext = .chinese) -> String {
    if let active = connectionStore?.activeTLS, active.routeID == id, active.skipped {
      return context.text("route_readouts.e1ed7e06e7")
    }
    guard let node = node(id), node.security == "tls", let policy = node.tlsPolicy else {
      return ""
    }
    if isCurrent(id), let active = connectionStore?.activeTLS, active.routeID == id,
      !active.skipped, policy.mode == .skipVerify
    {
      return context.text("route_readouts.141cf4a482")
    }
    if policy.mode == .skipVerify {
      return
        (policy.userOverride
        ? context.text("route_readouts.d7145b50fc") : context.text("route_readouts.d48c4b3f8b"))
        + context.text("route_readouts.66c8471d5a")
    }
    return context.text("route_readouts.645033c1f0")
  }
  /// 列表页轻量投影：跳过历史样本数组过滤与图表序列构建，保持 O(1) 渲染开销。
  func rowInfo(_ id: String, context: PresentationContext = .chinese) -> Presentation {
    guard let routes else { return presentations[id] ?? Presentation() }
    guard let node = node(id) else { return Presentation() }
    var value = Presentation()
    if let chain = node.chain { value.chain = Chain(front: chain.frontID, final: chain.finalID) }
    if node.cfEntry { value.cfIP = node.server }
    return withCFEntry(
      Self.measurementPresentation(node, routes: routes, initial: value, context: context), id: id)
  }

  func info(_ id: String, context: PresentationContext = .chinese) -> Presentation {
    guard let routes else { return presentations[id] ?? Presentation() }
    guard let node = node(id) else { return Presentation() }
    var value = Presentation()
    if let chain = node.chain { value.chain = Chain(front: chain.frontID, final: chain.finalID) }
    if let history = routes.history[id] {
      value.latency.samples = history.filter {
        $0.metric == "latency" && $0.method == "https204-median-v3" && $0.success
          && $0.configRevision == node.configRevision
          && $0.network == physicalNetwork
      }.reversed().map(\.value)
      value.speed.samples = history.filter {
        $0.metric == "download" && $0.success && $0.configRevision == node.configRevision
          && $0.network == physicalNetwork
      }.reversed().map { $0.value / 1_000_000 }
    }
    if let usage = routes.usage[id], usage.error == nil {
      if usage.todayUpload > 0 || usage.todayDownload > 0
        || usage.items.contains(where: { Calendar.current.isDateInToday($0.at) })
      {
        value.uploadMB = Double(usage.from == nil ? usage.todayUpload : usage.upload) / 1_000_000
        value.downloadMB =
          Double(usage.from == nil ? usage.todayDownload : usage.download) / 1_000_000
      }
      if routes.connected, let at = usage.sampledAt, Date().timeIntervalSince(at) >= 0,
        Date().timeIntervalSince(at) <= 3
      {
        value.activeConnections = Int(usage.connections)
      }
      value.windowConnections = usage.windowConnections
      value.transferSamples = routeUsageSeries(usage)
    }
    if node.cfEntry { value.cfIP = node.server }
    return withCFEntry(
      Self.measurementPresentation(node, routes: routes, initial: value, context: context), id: id)
  }

  func canQueryExit(_ id: String) -> Bool {
    guard let routes else { return true }
    return routes.canWrite
      && !isQueryingExit(id) && node(id)?.hidden == false
      && connectionStore?.serviceUpdating == false
  }
  func isQueryingExit(_ id: String) -> Bool { routes?.exitOperationIDs[id] != nil }
  var hasExitQueries: Bool { routes?.exitOperationIDs.isEmpty == false }
  func stopExitQueries(_ id: String? = nil) {
    guard let routes else { return }
    Task { await routes.cancelExitQueries(routeID: id) }
  }
  func isTestingLatency(_ id: String) -> Bool { routes?.isTesting(id) == true }
  func isMeasuring(_ id: String) -> Bool {
    routes?.isTesting(id) == true || routes?.downloadingRouteIDs.contains(id) == true
  }
  func measurementProgressCaption(_ id: String, context: PresentationContext = .chinese) -> String {
    routes?.routeMeasurementProgress[id]?.phase.caption(context: context)
      ?? context.text("route_readouts.9e7b1ab19c")
  }
  func exitRegion(_ id: String, context: PresentationContext = .chinese) -> String {
    guard let value = info(id).exitLocation else { return "" }
    return ExitLocationPresentation.region(value, context: context)
  }
  func exitDetails(_ id: String, context: PresentationContext = .chinese) -> String {
    let p = info(id)
    if let value = p.exitLocation {
      return value.ip + "\n" + ExitLocationPresentation.details(value, context: context)
    }
    if let old = p.lastExitLocation {
      return (p.exitMessage ?? context.text("route_readouts.d919bc11a4"))
        + context.text("route_readouts.5f6a46f845") + old.ip + "\n"
        + ExitLocationPresentation.details(old)
    }
    return p.exitMessage ?? context.text("route_readouts.4d16cc80e0")
  }
  func isSelected(_ id: String) -> Bool {
    (routes?.selectedRouteID ?? session?.selectedRouteID) == id
  }
  func isCurrent(_ id: String) -> Bool { isRunning && currentRouteID == id }
  func perform(_ intent: Intent) {
    message = ""
    if routes != nil {
      switch intent {
      case .search(let value): search = value
      case .group(let id): selectedGroup = id
      case .sort(let value): sort = value
      case .use(let id):
        guard canSelectRoute, let route = node(id), !route.hidden else { return }
        Task { await connectionStore?.selectRoute(route.id) }
      case .test(let id, .speed):
        guard canDownload(id), let route = node(id) else { return }
        Task { await routes?.perform(.download(route)) }
      case .test(let id, .exit):
        guard canQueryExit(id), let route = node(id) else { return }
        Task { await routes?.perform(.queryExit(route)) }
      case .test(let id, .latency):
        guard canTest(id), let route = node(id) else { return }
        Task { await routes?.perform(.test(route)) }
      case .test(let id, .cf): testCFEntry(id)
      case .remove(let id):
        guard canEdit, let route = node(id), !isCurrent(id) else { return }
        Task { await routes?.perform(.delete(route)) }
      case .refresh: refreshSubscription(selectedGroup, viaRoute: false)
      }
      return
    }
    switch intent {
    case .search(let value): search = value
    case .group(let id): selectedGroup = id
    case .sort(let value): sort = value
    case .use(let id):
      guard node(id) != nil, info(id).latency.failure == nil, session?.canOperate ?? false else {
        message = "线路暂不可用"
        return
      }
      if let session, session.scenario == .off {
        Task { await session.connection.selectRoute(id) }
      } else {
        session?.perform(.selectRoute(id))
      }
      message = "已使用此线路"
    case .test(let id, let kind): beginTest(id, kind)
    case .refresh: refreshSubscriptions()
    case .remove(let id):
      guard !isCurrent(id),
        !presentations.values.contains(where: { $0.chain?.front == id || $0.chain?.final == id })
      else {
        message = "当前线路或被组合引用的线路不能删除"
        return
      }
      nodes.removeAll { $0.id == id }
      presentations[id] = nil
      configs[id] = nil
      for index in groups.indices { groups[index].members.remove(id) }
      if selectedGroup != "all" && selectedGroup != "default"
        && !displayGroups.contains(where: { $0.id == selectedGroup })
      {
        selectedGroup = "all"
      }
      syncSession()
      message = "已移除线路"
    }
  }
  func draft(_ id: String) -> Draft? {
    if isLive, let node = node(id), let chain = node.chain {
      return Draft(
        id: id, revision: node.revision, name: node.name, server: node.server,
        port: String(node.port), host: "", sni: node.serverName, json: "{}", frontID: chain.frontID,
        frozenFront: self.node(chain.frontID), frozenFinal: self.node(chain.finalID))
    }
    guard !isLive else { return nil }
    guard let node = node(id) else { return nil }
    let json = configs[id] ?? defaultJSON(node)
    let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    let transport = object?["transport"] as? [String: Any]
    let headers = transport?["headers"] as? [String: String]
    return Draft(
      id: id, name: node.name, server: node.server, port: String(node.port),
      host: headers?["Host"] ?? transport?["host"] as? String ?? "", sni: node.serverName,
      cf: info(id).cfIP != nil,
      recordFragment: (object?["tls"] as? [String: Any])?["record_fragment"] as? Bool ?? false,
      preferredIP: info(id).cfPreferred ? node.server : nil, json: json,
      frontID: info(id).chain?.front)
  }
  func loadDraft(_ id: String) async throws -> Draft {
    guard let routes else {
      guard let draft = draft(id) else { throw EditError(code: "model_copy.9235faf934") }
      return draft
    }
    guard canEdit else { throw EditError(code: "model_copy.b228dcbf05") }
    if node(id)?.chain != nil, let value = draft(id) { return value }
    let edit = try await routes.loadEditor(id)
    guard routes.connected else { throw EditError(code: "model_copy.e3a071a049") }
    let formatted = try encode(parse(edit.documentJSON))
    return Draft(
      id: id, revision: edit.revision, name: edit.name, server: edit.server,
      port: String(edit.port), host: edit.wsHost, sni: edit.serverName,
      cf: node(id)?.cfEntry == true,
      recordFragment: (try parse(formatted)["tls"] as? [String: Any])?["record_fragment"] as? Bool
        ?? false, json: formatted)
  }
  func saveDocument(_ draft: Draft) async throws {
    guard let routes else {
      try save(draft)
      return
    }
    guard canEdit else { throw EditError(code: "model_copy.9e8ae476c2") }
    if let chain = node(draft.id)?.chain, let frontID = draft.frontID,
      let front = draft.frozenFront ?? node(frontID),
      let final = draft.frozenFinal ?? node(chain.finalID), let current = node(draft.id)
    {
      try await routes.saveChain(
        ChainEdit(
          id: current.id, name: draft.name, front: front, final: final, revision: draft.revision))
      return
    }
    var edit = RouteEdit()
    edit.routeID = draft.id
    edit.revision = draft.revision
    edit.name = draft.name
    edit.documentJSON = draft.json
    edit.requestID = UUID().uuidString
    try await routes.saveDocument(edit)
  }
  func synchronizeJSON(_ draft: inout Draft) throws {
    var object = try parse(draft.json)
    object["tag"] = draft.name
    object["server"] = draft.server
    object["server_port"] = UInt32(draft.port) ?? 0
    if var tls = object["tls"] as? [String: Any] {
      if (tls["server_name"] as? String ?? "") != draft.sni { tls["server_name"] = draft.sni }
      if draft.recordFragment || tls["record_fragment"] != nil {
        tls["record_fragment"] = draft.recordFragment
      }
      object["tls"] = tls
    }
    if var transport = object["transport"] as? [String: Any], transport["type"] as? String == "ws" {
      var headers = transport["headers"] as? [String: Any] ?? [:]
      if (headers["Host"] as? String ?? "") != draft.host {
        headers["Host"] = draft.host
        transport["headers"] = headers
      }
      object["transport"] = transport
    }
    if var transport = object["transport"] as? [String: Any],
      transport["type"] as? String == "httpupgrade"
    {
      if (transport["host"] as? String ?? "") != draft.host { transport["host"] = draft.host }
      object["transport"] = transport
    }
    draft.json = try encode(object)
  }
  func acceptJSON(_ draft: inout Draft) throws {
    let object = try validated(draft)
    if let name = object["tag"] as? String { draft.name = name }
    draft.server = object["server"] as? String ?? ""
    draft.port = String((object["server_port"] as? NSNumber)?.uint32Value ?? 0)
    draft.recordFragment = (object["tls"] as? [String: Any])?["record_fragment"] as? Bool ?? false
    draft.sni = (object["tls"] as? [String: Any])?["server_name"] as? String ?? ""
    let transport = object["transport"] as? [String: Any]
    draft.host =
      (transport?["headers"] as? [String: Any])?["Host"] as? String ?? transport?["host"] as? String
      ?? ""
    draft.json = try encode(object)
    if draft.preferredIP != draft.server { draft.preferredIP = nil }
  }
  func sameDraft(_ lhs: Draft?, _ rhs: Draft?) -> Bool {
    if lhs == rhs { return true }
    guard var lhs, var rhs else { return false }
    if lhs.json == rhs.json { return false }
    guard let left = try? encode(parse(lhs.json)), let right = try? encode(parse(rhs.json)) else {
      return false
    }
    lhs.json = left
    rhs.json = right
    return lhs == rhs
  }
  func save(_ draft: Draft) throws {
    guard !isLive else { throw EditError(code: "model_copy.081d60fb80") }
    guard let old = node(draft.id),
      !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw EditError(code: "model_copy.e5c5273039") }
    if var chain = info(draft.id).chain {
      guard let front = draft.frontID else { throw EditError(code: "model_copy.be52e9d5f1") }
      try validateChain(front: front, final: chain.final)
      chain.front = front
      var presentation = Presentation(chain: chain)
      presentation.override = true
      presentations[draft.id] = presentation
      replaceNode(old, name: draft.name, server: old.server, port: old.port, sni: old.serverName)
    } else {
      let object = try validated(draft)
      if draft.cf
        && (!["ws", "httpupgrade"].contains(
          (object["transport"] as? [String: Any])?["type"] as? String ?? "")
          || !Self.validIP(draft.server))
      {
        throw EditError(code: "model_copy.e4b586ac75")
      }
      if old.origin == "subscription", originals[old.id] == nil {
        originals[old.id] = old
        originalJSON[old.id] = configs[old.id] ?? defaultJSON(old)
      }
      configs[old.id] = try encode(object)
      let history = info(old.id)
      presentations[old.id] = Presentation(
        cfIP: draft.cf ? draft.server : nil,
        cfPreferred: draft.cf && draft.preferredIP == draft.server,
        uploadMB: history.uploadMB, downloadMB: history.downloadMB,
        transferSamples: history.transferSamples, override: old.origin == "subscription")
      replaceNode(
        old, name: draft.name, server: draft.server, port: UInt32(draft.port) ?? old.port,
        sni: draft.sni,
        transport: (object["transport"] as? [String: Any])?["type"] as? String
          ?? (old.protocolName == "hysteria2" ? "quic" : "tcp"),
        security: ((object["tls"] as? [String: Any])?["reality"] as? [String: Any])?["enabled"]
          as? Bool == true
          ? "reality"
          : (object["tls"] as? [String: Any])?["enabled"] as? Bool == true ? "tls" : "none")
    }
    cancelTests(draft.id)
    let dependents = nodes.filter {
      info($0.id).chain.map { $0.front == draft.id || $0.final == draft.id } == true
    }
    for dependent in dependents {
      cancelTests(dependent.id)
      let oldInfo = info(dependent.id)
      presentations[dependent.id] = Presentation(
        uploadMB: oldInfo.uploadMB, downloadMB: oldInfo.downloadMB,
        transferSamples: oldInfo.transferSamples, chain: oldInfo.chain, override: oldInfo.override)
      if let final = oldInfo.chain.flatMap({ node($0.final) }) {
        replaceNode(
          dependent, name: dependent.name, server: final.server, port: final.port,
          sni: final.serverName, transport: final.transport, security: final.security)
      }
    }
    syncSession()
    message = "已保存"
  }
  func connection(_ draft: Draft) -> (transport: String, security: String, supportsCF: Bool) {
    let object = try? parse(draft.json)
    let transport =
      (object?["transport"] as? [String: Any])?["type"] as? String
      ?? (node(draft.id)?.protocolName == "hysteria2" ? "quic" : "tcp")
    let tls = object?["tls"] as? [String: Any]
    let security =
      (tls?["reality"] as? [String: Any])?["enabled"] as? Bool == true
      ? "reality" : tls?["enabled"] as? Bool == true ? "tls" : "none"
    let supported =
      ["ws", "httpupgrade"].contains(transport)
      && ["vmess", "vless", "trojan"].contains(node(draft.id)?.protocolName ?? "")
      && info(draft.id).chain == nil
    return (transport, security, supported)
  }
  func supportsCF(_ id: String) -> Bool {
    guard let n = node(id) else { return false }
    return ["ws", "httpupgrade"].contains(n.transport)
      && ["vmess", "vless", "trojan"].contains(n.protocolName) && info(id).chain == nil
  }
  func candidates(for draft: Draft) -> [Candidate] {
    [
      draft.server, "172.64.79.122", "104.16.0.1", "104.17.0.1", "162.159.36.1",
      "2606:4700::6810:1",
    ].reduce(into: []) { rows, ip in
      if Self.validIP(ip), !rows.contains(where: { $0.ip == ip }) {
        rows.append(Candidate(ip: ip, measurement: Measurement()))
      }
    }
  }
  static func validatedGroupName(_ value: String, existing: Set<String>) throws -> String {
    let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.unicodeScalars.count <= 24, name != "全部", !existing.contains(name),
      name.rangeOfCharacter(from: .controlCharacters) == nil
    else {
      throw EditError(code: "model_copy.f7e7f0ae6a")
    }
    return name
  }
  func group(_ id: String, name: String, members: Set<String>) throws {
    guard !isLive else { throw EditError(code: "model_copy.081d60fb80") }
    guard !id.hasPrefix("subscription:") else { throw EditError(code: "model_copy.c9f7b08dcb") }
    let name = try Self.validatedGroupName(
      name, existing: Set(groups.filter { $0.id != id }.map(\.name)))
    let value = Group(id: id, name: name, members: members.intersection(Set(nodes.map(\.id))))
    if let index = groups.firstIndex(where: { $0.id == id }) {
      groups[index] = value
    } else {
      groups.append(value)
    }
  }
  func saveGroups(_ value: [Group], expectedRevision: UInt64) async throws {
    guard let routes else {
      try replaceGroups(value)
      return
    }
    guard canManageGroups else { throw EditError(code: "model_copy.0039fb02aa") }
    guard value.allSatisfy({ $0.kind == .custom }) else {
      throw EditError(code: "model_copy.c9f7b08dcb")
    }
    let edit = RouteGroupsEdit(
      groups: value.map {
        RouteGroup(id: $0.id, name: $0.name, memberIDs: $0.members.sorted())
      }, expectedRevision: expectedRevision)
    try await routes.saveGroups(edit)
    if selectedGroup != "all" && selectedGroup != "default"
      && !displayGroups.contains(where: { $0.id == selectedGroup })
    {
      selectedGroup = "all"
    }
  }
  func replaceGroups(_ value: [Group]) throws {
    guard !isLive else { throw EditError(code: "model_copy.081d60fb80") }
    guard value.allSatisfy({ $0.kind == .custom && !$0.id.hasPrefix("subscription:") }) else {
      throw EditError(code: "model_copy.c9f7b08dcb")
    }
    var seen: Set<String> = []
    let names = try value.map { group in
      let name = try Self.validatedGroupName(group.name, existing: seen)
      seen.insert(name)
      return name
    }
    let ids = Set(nodes.map(\.id))
    groups = zip(value, names).map {
      Group(id: $0.0.id, name: $0.1, members: $0.0.members.intersection(ids))
    }
    if selectedGroup != "all" && selectedGroup != "default"
      && !displayGroups.contains(where: { $0.id == selectedGroup })
    {
      selectedGroup = "all"
    }
  }
  func removeGroup(_ id: String) {
    guard !isLive else { return }
    groups.removeAll { $0.id == id }
    if selectedGroup == id { selectedGroup = "all" }

  }
  func moveGroup(_ id: String, by offset: Int) {
    guard !isLive else { return }
    guard let index = groups.firstIndex(where: { $0.id == id }),
      groups.indices.contains(index + offset)
    else { return }
    groups.swapAt(index, index + offset)
  }
  func eligibleFronts(final: String) -> [NodeProfile] {
    nodes.filter { candidate in
      candidate.id != final && !candidate.hidden && !candidate.sourceRemoved
        && info(candidate.id).chain == nil
        && (node(final)?.transport != "quic"
          || ["shadowsocks", "hysteria2"].contains(candidate.protocolName))
    }
  }
  func createChainLive(
    front: String, final: String, name: String, frozenFront: NodeProfile? = nil,
    frozenFinal: NodeProfile? = nil
  ) async throws -> String {
    guard let routes, let a = node(front), let b = node(final) else {
      return try createChain(front: front, final: final, name: name)
    }
    try await routes.saveChain(
      ChainEdit(name: name, front: frozenFront ?? a, final: frozenFinal ?? b))
    return routes.routes.first {
      $0.chain?.frontID == front && $0.chain?.finalID == final && $0.name == name
    }?.id ?? ""
  }
  func updateChainLive(
    id: String, front: String, final: String, name: String, revision: UInt64,
    frozenFront: NodeProfile? = nil, frozenFinal: NodeProfile? = nil
  ) async throws {
    guard let routes, let a = node(front), let b = node(final) else {
      try updateChain(id: id, front: front, final: final, name: name)
      return
    }
    guard canEdit else { throw EditError(code: "model_copy.9e8ae476c2") }
    try await routes.saveChain(
      ChainEdit(
        id: id, name: name, front: frozenFront ?? a, final: frozenFinal ?? b, revision: revision))
  }
  func updateChain(id: String, front: String, final: String, name: String) throws {
    guard !isLive else { throw EditError(code: "model_copy.081d60fb80") }
    try validateChain(front: front, final: final)
    guard let old = node(id), let finalNode = node(final),
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw EditError(code: "model_copy.e5c5273039") }
    var presentation = Presentation(chain: Chain(front: front, final: final))
    presentation.override = true
    presentations[id] = presentation
    replaceNode(
      old, name: name, server: finalNode.server, port: finalNode.port, sni: finalNode.serverName,
      transport: finalNode.transport, security: finalNode.security)
    cancelTests(id)
    syncSession()
    message = "已保存"
  }
  func setUsageWindow(_ id: String, from: Date?) async {
    await routes?.setUsageWindow(id, from: from)
  }
  struct HistoryRow: Equatable {
    let id: String
    let time: String
    let metric: String
    let result: String
    let status: String
    let failed: Bool
    let stale: Bool
  }
  func historyRows(_ id: String, context: PresentationContext = .chinese) -> [HistoryRow] {
    guard let node = node(id) else { return [] }
    return (routes?.history[id] ?? []).enumerated().map { offset, sample in
      let metric =
        sample.metric == "connect"
        ? context.text("route_readouts.7edb843c83")
        : sample.metric == "latency"
          ? (sample.method == "https204-median-v3"
            ? context.text("route_readouts.31421eb9bd") : context.text("route_readouts.c5a571f36f"))
          : sample.metric == "download"
            ? context.text("route_readouts.56f0864c08") : context.text("route_readouts.4ebb761ac3")
      let result: String
      if !sample.success {
        result =
          sample.error.map { ProductErrorPresentation.message($0, context: context) }
          ?? context.text("route_readouts.77c9e582e8")
      } else if sample.metric == "exit" {
        result =
          sample.exitIP
          + (sample.exitLocation.map {
            " · " + ExitLocationPresentation.region($0, context: context)
          } ?? "")
      } else if sample.metric == "download" {
        result = MeasurementFormatting.speed(bytesPerSecond: sample.value)?.text ?? "—"
      } else {
        result = MeasurementFormatting.latency(sample.value)?.text ?? "—"
      }
      let configChanged = sample.configRevision != node.configRevision
      let networkUnknown = sample.network.isEmpty || physicalNetwork.isEmpty
      let networkChanged = !networkUnknown && sample.network != physicalNetwork
      let stale = configChanged || networkChanged || networkUnknown
      let status =
        !sample.success
        ? (configChanged || networkChanged
          ? context.text("route_readouts.b7c40bcf96") : context.text("route_readouts.28384d7afd"))
        : configChanged
          ? context.text("route_readouts.4342037a32")
          : networkChanged
            ? context.text("route_readouts.0b1ee693c3")
            : networkUnknown
              ? context.text("route_readouts.b0385cfe4b")
              : context.text("route_readouts.053461ce86")
      return HistoryRow(
        id: "\(sample.metric)/\(sample.at.timeIntervalSince1970)/\(offset)",
        time: MeasurementTimestamp.text(sample.at), metric: metric, result: result, status: status,
        failed: !sample.success, stale: stale)
    }
  }
  func measurementHistoryError(_ id: String) -> String? { routes?.historyError(id) }
  func loadMeasurementHistory(_ id: String, more: Bool = false) async {
    await routes?.loadMeasurementHistory(id, more: more)
  }
  func measurementHistoryCaption(_ id: String, context: PresentationContext = .chinese) -> String {
    if let error = routes?.historyError(id) { return error }
    return context.text("route_readouts.d6cfc02a77")
  }
  func loadRouteData(_ id: String, more: Bool = false) async {
    await routes?.loadRouteData(id, more: more)
  }
  func routesUsage(_ id: String) -> RouteUsagePage? { routes?.usage[id] }
  func setUsagePeriod(_ id: String, period: String) async {
    await routes?.setUsagePeriod(id, period: period)
  }
  func refreshRouteUsage(_ id: String, more: Bool = false) async {
    await routes?.refreshRouteUsage(id, more: more)
  }
  func hasMoreHistory(_ id: String) -> Bool { !(routes?.historyCursors[id] ?? "").isEmpty }
  func hasMoreUsage(_ id: String) -> Bool { !(routes?.usageCursors[id] ?? "").isEmpty }
  func dataCaption(_ id: String, context: PresentationContext = .chinese) -> String {
    guard let routes else {
      return context.text("route_readouts.66bd15cf5e")
    }
    if let error = routes.usageError(id) { return error }
    guard let usage = routes.usage[id] else {
      return routes.connected
        ? context.text("route_readouts.349b198940") : context.text("route_readouts.905f3e3aa7")
    }
    if usage.todayUpload == 0 && usage.todayDownload == 0
      && !usage.items.contains(where: { Calendar.current.isDateInToday($0.at) })
    {
      if !usage.items.isEmpty { return context.text("route_readouts.e8583d5c28") }
      return context.text("route_readouts.962c32e67b")
    }
    if usage.basis == "legacy_selected_route" { return context.text("route_readouts.a4af6045f9") }
    return usage.partial
      ? context.text("route_readouts.f948d939b6") : context.text("route_readouts.e21772d9f1")
  }
  func createChain(front: String, final: String, name: String) throws -> String {
    guard !isLive else { throw EditError(code: "model_copy.081d60fb80") }
    try validateChain(front: front, final: final)
    guard let n = node(final), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw EditError(code: "model_copy.3f927f75dd")
    }
    let id = UUID().uuidString
    nodes.append(
      NodeProfile(
        id: id, name: name, protocolName: n.protocolName, server: n.server, port: n.port,
        group: "本地线路", serverName: n.serverName, revision: 1, transport: n.transport,
        security: n.security, origin: "local"))
    presentations[id] = Presentation(chain: Chain(front: front, final: final))
    syncSession()
    message = "已创建链式代理"
    return id
  }
  func importPreview(_ text: String) throws -> [NodeProfile] {
    guard !isLive else { throw EditError(code: "model_copy.081d60fb80") }
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
    guard !lines.isEmpty else { throw EditError(code: "model_copy.c5bd8a3004") }
    if lines.count == 1, let url = URL(string: lines[0]),
      ["http", "https"].contains(url.scheme ?? ""), url.host != nil
    {
      let sourceID =
        "imported-"
        + SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }
        .joined()
      let sourceName = url.host ?? "新订阅"
      return (0..<3).map {
        NodeProfile(
          id: UUID().uuidString, name: "订阅线路 · \($0 + 1)", protocolName: "vless",
          server: "203.0.113.\(90 + $0)", port: 443, group: sourceName, transport: "ws",
          sourceID: sourceID, origin: "subscription")
      }
    }
    return try lines.map { line in
      if line.hasPrefix("vmess://") {
        var payload = String(line.dropFirst(8)).replacingOccurrences(of: "-", with: "+")
          .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let server = object["add"] as? String, !server.isEmpty
        else { throw EditError(code: "model_copy.1fdb9996d0") }
        let port =
          (object["port"] as? String).flatMap(UInt32.init) ?? (object["port"] as? NSNumber)?
          .uint32Value ?? 443
        guard (1...65535).contains(port) else { throw EditError(code: "model_copy.38a465a350") }
        return NodeProfile(
          id: UUID().uuidString, name: object["ps"] as? String ?? "VMess 线路", protocolName: "vmess",
          server: server, port: port, group: "本地线路", serverName: object["sni"] as? String ?? "",
          revision: 1, transport: object["net"] as? String ?? "tcp", origin: "local")
      }

      guard let url = URLComponents(string: line), let scheme = url.scheme,
        ["vless", "trojan", "hysteria2", "hy2", "ss", "anytls"].contains(scheme),
        let host = url.host,
        !host.isEmpty, url.user?.isEmpty == false
      else { throw EditError(code: "model_copy.1c71f8330e") }
      let proto = scheme == "hy2" ? "hysteria2" : scheme == "ss" ? "shadowsocks" : scheme
      let parameters = Dictionary(
        url.queryItems?.map { ($0.name, $0.value ?? "") } ?? [],
        uniquingKeysWith: { _, last in last })
      guard (1...65535).contains(url.port ?? 443) else {
        throw EditError(code: "model_copy.fe5c70e31c")
      }
      return NodeProfile(
        id: UUID().uuidString, name: url.fragment ?? "导入线路", protocolName: proto, server: host,
        port: UInt32(url.port ?? 443), group: "本地线路", serverName: parameters["sni"] ?? "",
        revision: 1, transport: parameters["type"] ?? (proto == "hysteria2" ? "quic" : "tcp"),
        origin: "local")
    }
  }
  func commitImport(_ routes: [NodeProfile]) {
    guard !isLive else { return }
    for n in routes
    where !nodes.contains(where: {
      $0.name == n.name && $0.server == n.server && $0.port == n.port
        && $0.sourceID == n.sourceID
    }
    ) {
      nodes.append(n)
      presentations[n.id] = Presentation()
    }
    selectedGroup = "all"
    syncSession()
    message = "导入完成"
  }
  private func validateChain(front: String, final: String) throws {
    guard front != final, let a = node(front), let b = node(final), !a.hidden, !b.hidden,
      info(front).chain == nil, info(final).chain == nil
    else { throw EditError(code: "model_copy.405456b253") }
  }
  private func replaceNode(
    _ old: NodeProfile, name: String, server: String, port: UInt32, sni: String,
    transport: String? = nil, security: String? = nil
  ) {
    guard let index = nodes.firstIndex(where: { $0.id == old.id }) else { return }
    nodes[index] = NodeProfile(
      id: old.id, name: name, protocolName: old.protocolName, server: server, port: port,
      group: old.group, serverName: sni, revision: old.revision + 1,
      transport: transport ?? old.transport, security: security ?? old.security,
      sourceID: old.sourceID, origin: old.origin)
  }
  private func refreshSubscriptions() {
    guard !demoRefreshing else { return }
    demoRefreshing = true
    refreshTask = Task { [weak self] in
      do { try await Task.sleep(for: PaxTheme.Routes.testDuration) } catch { return }
      guard let self else { return }
      self.demoRefreshing = false
      self.message = "订阅已刷新，保留本地覆盖与分组"
      self.refreshTask = nil
    }
  }
  private func beginTest(_ id: String, _ kind: Test) {
    guard let node = node(id) else { return }
    let key = id + "-\(kind)"
    guard tasks[key] == nil else { return }
    let token = UUID()
    testTokens[key] = token
    var info = info(id)
    switch kind {
    case .exit: info.exitMessage = "正在查询…"
    case .latency: info.latency.running = true
    case .speed: info.speed.running = true
    case .cf:
      guard info.cfIP != nil else { return }
      info.cfLatency.running = true
    }
    presentations[id] = info
    tasks[key] = Task { [weak self] in
      do { try await Task.sleep(for: PaxTheme.Routes.testDuration) } catch { return }
      guard let self, self.testTokens[key] == token, self.node(id)?.revision == node.revision else {
        return
      }
      var p = self.info(id)
      let failure = id == "tls-error" ? "证书验证失败" : id == "failed" && kind == .speed ? "下载请求超时" : nil
      let value: Double = kind == .cf ? 38 : kind == .speed ? 3.8 : 86
      var m = kind == .latency ? p.latency : kind == .speed ? p.speed : p.cfLatency
      m.running = false
      m.value = failure == nil ? value : nil
      m.failure = failure
      m.time = "刚刚"
      if failure == nil { m.samples.append(value) }
      switch kind {
      case .exit:
        p.exitIP = "203.0.113.60"
        p.exitMessage = nil
      case .latency: p.latency = m
      case .speed: p.speed = m
      case .cf: p.cfLatency = m
      }
      self.presentations[id] = p
      self.syncSession()
      self.tasks[key] = nil
      self.testTokens[key] = nil
    }
  }
  private func cancelTests(_ id: String) {
    for key in Array(tasks.keys) where key.hasPrefix(id + "-") {
      tasks[key]?.cancel()
      tasks[key] = nil
      testTokens[key] = nil
    }
  }
  private func syncSession() {
    guard !isLive else { return }
    let histories = Dictionary(
      uniqueKeysWithValues: nodes.map { node in
        (
          node.id,
          info(node.id).latency.samples.enumerated().map {
            PaxRTTSample(time: "第 \($0.offset + 1) 次", outcome: .measured($0.element))
          }
        )
      })
    session?.replaceManagedRoutes(nodes, histories: histories)
  }
  private func defaultJSON(_ n: NodeProfile) -> String {
    var o: [String: Any] = [
      "type": n.protocolName, "tag": n.id, "server": n.server, "server_port": n.port,
    ]
    if ["vless", "vmess"].contains(n.protocolName) {
      o["uuid"] = "b5d54a15-20ef-4107-a54b-936b75b1beae"
    } else {
      o["password"] = "example-password"
    }
    if n.protocolName == "vmess" { o["security"] = "auto" }
    if n.protocolName == "shadowsocks" { o["method"] = "aes-128-gcm" }
    if n.security != "none" { o["tls"] = ["enabled": true, "server_name": n.serverName] }
    if n.transport == "ws" {
      o["transport"] = ["type": "ws", "path": "/ws", "headers": ["Host": "edge.example.net"]]
    }
    return (try? encode(o)) ?? "{}"
  }
  private func parse(_ json: String) throws -> [String: Any] {
    do {
      var syntax = RouteDocumentSyntax(json)
      try syntax.validate()
      guard let result = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
      else { throw EditError(code: "model_copy.d5c106bc1e") }
      return result
    } catch let error as EditError { throw error } catch {
      throw EditError(code: "model_copy.381c28b62f")
    }
  }
  private func encode(_ object: [String: Any]) throws -> String {
    String(
      decoding: try JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
      as: UTF8.self)
  }
  private func validated(_ draft: Draft) throws -> [String: Any] {
    let o = try parse(draft.json)
    guard let n = node(draft.id), o["type"] as? String == n.protocolName else {
      throw EditError(code: "model_copy.3c830c6af5")
    }
    guard let server = o["server"] as? String, !server.trimmingCharacters(in: .whitespaces).isEmpty,
      let port = o["server_port"] as? NSNumber, CFGetTypeID(port) != CFBooleanGetTypeID(),
      port.doubleValue.rounded() == port.doubleValue, (1...65535).contains(port.intValue)
    else { throw EditError(code: "model_copy.917f7786a8") }
    guard !["outbounds", "inbounds", "dns", "route", "detour"].contains(where: { o[$0] != nil })
    else { throw EditError(code: "model_copy.5d52caf032") }
    if ["socks", "http"].contains(n.protocolName) {
      let proxy = try ProxyRouteDraft(document: draft.json, name: draft.name)
      _ = try proxy.document()
      return o
    }
    let credential = ["vless", "vmess"].contains(n.protocolName) ? "uuid" : "password"
    guard (o[credential] as? String)?.isEmpty == false else {
      throw EditError(
        code: "model_copy.c6b26c8f22", params: ["arg0": String(describing: credential)])
    }
    if n.protocolName == "hysteria2" {
      guard (o["tls"] as? [String: Any])?["enabled"] as? Bool == true, o["transport"] == nil else {
        throw EditError(code: "model_copy.5e7acedebd")
      }
    }
    if n.protocolName == "shadowsocks", (o["method"] as? String)?.isEmpty != false {
      throw EditError(code: "model_copy.1788e0be9d")
    }
    return o
  }
  static func validIP(_ text: String) -> Bool {
    var v4 = in_addr()
    var v6 = in6_addr()
    return text.withCString {
      inet_pton(AF_INET, $0, &v4) == 1 || inet_pton(AF_INET6, $0, &v6) == 1
    }
  }

}
