import AppKit
import Observation
import PaxCore
import PaxUI

/// 本机/内置/后台网站图标的共享有界缓存；不根据 IP 猜应用归属。
@MainActor
@Observable public final class WorkbenchObjectIcons {
  enum Kind: String, Hashable { case application, domain, ip }
  private struct Key: Hashable {
    let kind: Kind
    let id: String
    let name: String
  }
  private struct WaitingFetch {
    let id: UUID
    let continuation: CheckedContinuation<Void, Error>
  }
  @ObservationIgnored private var fetching: Set<UUID> = []
  @ObservationIgnored private var waitingFetches: [WaitingFetch] = []
  @ObservationIgnored private let cache: NSCache<NSString, NSImage> = {
    let c = NSCache<NSString, NSImage>()
    c.countLimit = 512
    c.totalCostLimit = 8 * 1024 * 1024
    return c
  }()
  @ObservationIgnored private let bundledImages: NSCache<NSString, NSImage> = {
    let c = NSCache<NSString, NSImage>()
    c.countLimit = 128
    c.totalCostLimit = 4 * 1024 * 1024
    return c
  }()
  fileprivate var iconRevision: UInt64 = 0
  private var presentations: [WeakIconView] = []
  private var onlineImages: [String: (image: NSImage, expires: Date)] = [:]
  private var unavailableHosts: [String: Date] = [:]
  private var seenSession: UInt64 = 0
  private var seenInvalidation: UInt64 = 0
  let telemetry: TelemetryStore?
  private let catalog: ObjectIconCatalog
  private let customApplicationIcon: (@MainActor (String, String) -> NSImage?)?
  private let appIconEngine = AppIconEngine()
  private let siteAtlas: SiteIconAtlasReader?
  @ObservationIgnored private var pendingBatchHosts: Set<String> = []
  @ObservationIgnored private var batchFlushTask: Task<Void, Never>?

  public convenience init(telemetry: TelemetryStore? = nil) {
    self.init(applicationIcon: nil, telemetry: telemetry)
    // 应用图标改由 cachedImage()（0.5 µs mmap 图集）与 resolveAsync() 纯按需加载，
    // 不再在启动期预扫 /Applications 下 96 个无关 .app 造成 Info.plist / CGImage 分配峰值。
    siteAtlas?.warmExistingPagesAsync()
  }
  init(
    applicationIcon: (@MainActor (String, String) -> NSImage?)?,
    catalog: ObjectIconCatalog = .bundled(), telemetry: TelemetryStore? = nil,
    siteAtlas: SiteIconAtlasReader? = SiteIconAtlasReader.defaultPath().map {
      SiteIconAtlasReader(path: $0)
    }
  ) {
    self.customApplicationIcon = applicationIcon
    self.catalog = catalog
    self.telemetry = telemetry
    self.siteAtlas = telemetry == nil ? nil : siteAtlas
  }

  /// 统一主域归一：非合法域名（如 "仅记录 IP（域名未识别）"）返回 nil。
  private func canonicalDomain(_ raw: String) -> String? {
    DomainIconCanonicalizer.canonicalDomain(for: raw)
  }

  func image(kind: Kind, id: String, name: String) -> NSImage {
    syncPrivacyGenerationIfNeeded()
    if kind == .domain {
      // 非合法域名占位（例如 "仅记录 IP（域名未识别）"）显示原生 network 图标，不入表不抓取。
      guard let canonical = canonicalDomain(name) else {
        return PaxIcon.image("network", size: 32) ?? NSImage()
      }
      // 优先查内置高清透明品牌图集（15 ns 零网络、零黑角），未命中再查远程共享 mmap 图集。
      if let asset = catalog.asset(kind: .domain, id: id, name: name)
        ?? catalog.asset(kind: .domain, id: canonical, name: canonical),
        let brand = bundledImage(asset)
      {
        return brand
      }
      if let cached = cachedOnlineImage(host: canonical) {
        return cached
      }
      return PaxIcon.image("globe", size: 32) ?? NSImage()
    }
    let key = Key(kind: kind, id: id, name: name)
    if let image = cache.object(forKey: Self.cacheStringKey(key)) { return image }
    let native: NSImage?
    if kind == .application {
      if let customApplicationIcon {
        native = customApplicationIcon(id, name)
      } else {
        native = appIconEngine.cachedImage(id: id, name: name)
      }
    } else {
      native = nil
    }
    let asset = catalog.asset(kind: kind, id: id, name: name)
    let image = native ?? asset.flatMap { bundledImage($0) }
    let symbol =
      kind == .application
      ? catalog.symbol(id: id, name: name) ?? "app.dashed" : "network"
    let result = image ?? PaxIcon.image(symbol, size: 32) ?? NSImage()
    if kind != .application || native != nil || customApplicationIcon != nil
      || appIconEngine.isKnownMissing(id: id, name: name)
    {
      insertCache(key: key, image: result)
    }
    return result
  }

  private func syncPrivacyGenerationIfNeeded() {
    let inv = telemetry?.invalidationGeneration ?? 0
    let ses = telemetry?.sessionGeneration ?? 0
    if seenInvalidation != inv || seenSession != ses {
      onlineImages.removeAll()
      unavailableHosts.removeAll()
      pendingBatchHosts.removeAll()
      batchFlushTask?.cancel()
      batchFlushTask = nil
      siteAtlas?.reopen()
      seenInvalidation = inv
      seenSession = ses
    }
  }

  private static func cacheStringKey(_ key: Key) -> NSString {
    "\(key.kind.rawValue)\u{0}\(key.id)\u{0}\(key.name)" as NSString
  }

  private func insertCache(key: Key, image: NSImage) {
    let cost = max(4096, Int(image.size.width * image.size.height) * 16)
    cache.setObject(image, forKey: Self.cacheStringKey(key), cost: cost)
  }

  func trimMemory() {
    cache.removeAllObjects()
    bundledImages.removeAllObjects()
    onlineImages.removeAll(keepingCapacity: false)
    unavailableHosts.removeAll(keepingCapacity: false)
    appIconEngine.trimMemory()
    presentations.removeAll { $0.value == nil }
  }

  func canFetch(kind: Kind, id: String, name: String) -> Bool {
    guard kind == .domain, telemetry?.iconsAvailable == true,
      let canonical = canonicalDomain(name)
    else { return false }
    return catalog.asset(kind: .domain, id: id, name: name) == nil
      && catalog.asset(kind: .domain, id: canonical, name: canonical) == nil
  }

  /// SWR 软过期阈值：剩余有效期 < 23 天（即已缓存满 7 天）时继续 O(1) 返回旧图，同时后台静默刷新。
  private static let swrRemainingThreshold: TimeInterval = 23 * 86400

  func cachedOnlineImage(host: String) -> NSImage? {
    syncPrivacyGenerationIfNeeded()
    guard let canonical = canonicalDomain(host) else { return nil }
    let now = Date()
    if let value = onlineImages[canonical], value.expires > now {
      if value.expires.timeIntervalSince(now) < Self.swrRemainingThreshold {
        enqueueBatchFetch(host: canonical, allowStaleRefresh: true)
      }
      return value.image
    }
    if let exp = unavailableHosts[canonical], exp > now {
      return nil
    }
    if let telemetry, let siteAtlas {
      switch siteAtlas.lookup(
        host: canonical, generation: telemetry.history.logDeletionGeneration, now: now)
      {
      case .ready(let cgImage, let expires):
        let img = NSImage(cgImage: cgImage, size: NSSize(width: 32, height: 32))
        img.isTemplate = false
        storeOnlineImage(canonical, image: img, expires: expires)
        if expires.timeIntervalSince(now) < Self.swrRemainingThreshold {
          enqueueBatchFetch(host: canonical, allowStaleRefresh: true)
        }
        return img
      case .unavailable(let expires):
        unavailableHosts[canonical] = expires
        return nil
      case .miss:
        break
      }
    }
    return nil
  }

  private func isKnownUnavailable(host: String) -> Bool {
    guard let canonical = canonicalDomain(host) else { return true }
    if let exp = unavailableHosts[canonical], exp > Date() { return true }
    return false
  }

  private func storeOnlineImage(_ canonical: String, image: NSImage, expires: Date) {
    if onlineImages.count >= 512 {
      for k in onlineImages.keys.prefix(128) { onlineImages.removeValue(forKey: k) }
    }
    onlineImages[canonical] = (image, expires)
    unavailableHosts.removeValue(forKey: canonical)
  }

  /// 将可视区多个冷主域在 12ms 窗口内合并为一次 BatchQueryObjectIcons RPC。
  func enqueueBatchFetch(host: String, allowStaleRefresh: Bool = false) {
    syncPrivacyGenerationIfNeeded()
    guard let canonical = canonicalDomain(host) else { return }
    if !allowStaleRefresh
      && (onlineImages[canonical].map { $0.expires > Date() } == true
        || isKnownUnavailable(host: canonical))
    {
      return
    }
    pendingBatchHosts.insert(canonical)
    guard batchFlushTask == nil else { return }
    batchFlushTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 12_000_000)
      guard let self, !Task.isCancelled else { return }
      self.batchFlushTask = nil
      let batch = Array(self.pendingBatchHosts.prefix(12))
      for h in batch { self.pendingBatchHosts.remove(h) }
      guard !batch.isEmpty, let telemetry = self.telemetry, telemetry.iconsAvailable else { return }
      do {
        let items = try await telemetry.batchObjectIcons(hosts: batch, fetch: true)
        var stillMissing: [String] = []
        for value in items {
          let key = self.canonicalDomain(value.host) ?? value.host.lowercased()
          if value.state == "ready", value.png.count <= 32768, let raw = NSImage(data: value.png) {
            let img: NSImage
            if let cg = AppIconEngine.predecodeToBGRA64(raw) {
              img = NSImage(cgImage: cg, size: NSSize(width: 32, height: 32))
            } else {
              img = raw
            }
            img.isTemplate = false
            self.storeOnlineImage(
              key, image: img, expires: value.expiresAt ?? Date().addingTimeInterval(30 * 86400))
            self.notifyHostLoaded(key, image: img)
          } else if value.state == "unavailable" {
            self.unavailableHosts[key] =
              value.expiresAt ?? Date().addingTimeInterval(24 * 3600)
          } else {
            stillMissing.append(key)
          }
        }
        if !stillMissing.isEmpty {
          self.scheduleAtlasRecheck(hosts: stillMissing)
        }
      } catch {
        self.scheduleAtlasRecheck(hosts: batch)
      }
      if !self.pendingBatchHosts.isEmpty {
        if let next = self.pendingBatchHosts.first {
          self.enqueueBatchFetch(host: next)
        }
      }
    }
  }

  private func scheduleAtlasRecheck(hosts: [String]) {
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      guard let self, !Task.isCancelled else { return }
      for host in hosts {
        if let img = self.cachedOnlineImage(host: host) {
          self.notifyHostLoaded(host, image: img)
        }
      }
    }
  }

  func load(host: String, fetch: Bool) async throws -> (NSImage?, String) {
    guard let canonical = canonicalDomain(host) else {
      return (nil, "该对象不是可获取图标的域名")
    }
    if !fetch, let cached = cachedOnlineImage(host: canonical) {
      return (cached, "网站图标已缓存")
    }
    guard let telemetry else { throw ClientError.unavailable }
    let slot = try await acquireFetchSlot()
    defer { releaseFetchSlot(slot) }
    try Task.checkCancellation()
    let value = try await telemetry.objectIcon(host: canonical, fetch: fetch)
    if value.state == "ready", value.png.count <= 32768, let raw = NSImage(data: value.png) {
      let image: NSImage
      if let cg = AppIconEngine.predecodeToBGRA64(raw) {
        image = NSImage(cgImage: cg, size: NSSize(width: 32, height: 32))
      } else {
        image = raw
      }
      image.isTemplate = false
      storeOnlineImage(
        canonical, image: image,
        expires: value.expiresAt ?? Date().addingTimeInterval(30 * 86400))
      notifyHostLoaded(canonical, image: image)
      return (image, "网站图标已缓存")
    }
    if value.state == "unavailable" {
      unavailableHosts[canonical] = value.expiresAt ?? Date().addingTimeInterval(24 * 3600)
    }
    return (nil, value.state == "unavailable" ? "该站点暂无可用图标，24小时后可重试" : "正在后台补齐网站图标")
  }
  // Presentation admission is separate from daemon network slots: don't drop
  // visible objects merely because a previous pair is still downloading.
  private final class HostObserverBox {
    weak var view: OnlineIdentityView?
    init(_ view: OnlineIdentityView) { self.view = view }
  }
  private var hostObservers: [String: [HostObserverBox]] = [:]

  fileprivate func registerObserver(_ view: OnlineIdentityView, for host: String) {
    let key = canonicalDomain(host) ?? host.lowercased()
    var list = hostObservers[key] ?? []
    list.removeAll { $0.view == nil || $0.view === view }
    list.append(HostObserverBox(view))
    hostObservers[key] = list
  }

  private func notifyHostLoaded(_ canonicalHost: String, image: NSImage) {
    guard var list = hostObservers[canonicalHost] else { return }
    list.removeAll { $0.view == nil }
    for box in list { box.view?.applyLoadedImage(image) }
    hostObservers[canonicalHost] = list.isEmpty ? nil : list
  }

  private func acquireFetchSlot() async throws -> UUID {
    try Task.checkCancellation()
    let id = UUID()
    if fetching.count < 12 {
      fetching.insert(id)
      return id
    }
    guard waitingFetches.count < 256 else { throw ProductError(code: "icon_busy") }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        waitingFetches.append(WaitingFetch(id: id, continuation: continuation))
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancelWaitingFetch(id) }
    }
    return id
  }
  private func cancelWaitingFetch(_ id: UUID) {
    guard let index = waitingFetches.firstIndex(where: { $0.id == id }) else { return }
    waitingFetches.remove(at: index).continuation.resume(throwing: CancellationError())
  }
  private func releaseFetchSlot(_ id: UUID) {
    guard fetching.remove(id) != nil else { return }
    if !waitingFetches.isEmpty {
      let next = waitingFetches.removeFirst()
      fetching.insert(next.id)
      next.continuation.resume()
    }
  }
  func identityView(
    kind: Kind, id: String, name: String, content: NSView,
    size: CGFloat, gap: CGFloat = PaxTheme.Spacing.tight, tint: NSColor? = nil
  ) -> NSView {
    let row = PaxObjectIdentityView(
      image: image(kind: kind, id: id, name: name), content: content,
      iconSize: size, gap: gap, tint: tint, circularIcon: kind == .domain)
    if kind == .application, customApplicationIcon == nil,
      appIconEngine.cachedImage(id: id, name: name) == nil,
      !appIconEngine.isKnownMissing(id: id, name: name)
    {
      let key = Key(kind: kind, id: id, name: name)
      appIconEngine.resolveAsync(id: id, name: name) { [weak self, weak row] loaded in
        guard let self, let loaded else { return }
        self.insertCache(key: key, image: loaded)
        row?.setImage(loaded)
      }
      return row
    }
    guard canFetch(kind: kind, id: id, name: name) else { return row }
    let view = OnlineIdentityView(row: row, icons: self, host: name)
    presentations.removeAll { $0.value == nil }
    if presentations.count >= 256 { presentations.removeFirst() }
    presentations.append(WeakIconView(view))
    return view
  }
  func menu(host: String) -> NSMenu? {
    presentations.first { $0.value?.host == host && $0.value?.window != nil }?.value?.menu
  }
  private func bundledImage(_ name: String) -> NSImage? {
    let key = name as NSString
    if let image = bundledImages.object(forKey: key) { return image }
    guard let file = catalog.assets[name]?.file, file == "brands/" + name + ".png",
      let url = ObjectIconCatalog.resourceURL(name),
      let image = ImageIODownsampler.load(url: url, pointSize: 32, maxPixels: 64)
    else { return nil }
    bundledImages.setObject(image, forKey: key, cost: 64 * 64 * 4)
    return image
  }
  static func recordedApplicationURL(_ raw: String) -> URL? {
    AppIconEngine.recordedApplicationURL(raw)
  }
}

/// One visible object owns one presentation task; cancellation never blocks table rendering.
@MainActor fileprivate final class OnlineIdentityView: NSView {
  private let row: PaxObjectIdentityView
  private let icons: WorkbenchObjectIcons
  let host: String
  private var task: Task<Void, Never>?
  private let page: TelemetryPage?
  private var wasVisible = false
  private var lastSession: UInt64 = 0
  private var lastGeneration: UInt64 = 0
  init(row: PaxObjectIdentityView, icons: WorkbenchObjectIcons, host: String) {
    self.row = row
    self.icons = icons
    self.host = host
    self.page = icons.telemetry?.visiblePage
    super.init(frame: .zero)
    addSubview(row)
    let menu = NSMenu()
    let item = NSMenuItem(title: "获取网站图标", action: #selector(fetchIcon), keyEquivalent: "")
    item.target = self
    menu.addItem(item)
    self.menu = menu
    toolTip = "缺图时后台自动补齐；仅匿名访问该站点"
    observePrivacy()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var intrinsicContentSize: NSSize { row.intrinsicContentSize }
  override func layout() {
    super.layout()
    row.frame = bounds
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    task?.cancel()
    wasVisible =
      window != nil && icons.telemetry?.windowVisible == true && icons.telemetry?.appActive == true
      && icons.telemetry?.visiblePage == page
    if wasVisible { request(fetch: true) }
  }
  func applyLoadedImage(_ image: NSImage) {
    row.setImage(image)
  }

  private func observePrivacy() {
    icons.registerObserver(self, for: host)
    withObservationTracking {
      let next = icons.telemetry?.invalidationGeneration ?? 0
      if next != lastGeneration {
        lastGeneration = next
        task?.cancel()
        row.setImage(icons.image(kind: .domain, id: host, name: host))
      }
      let session = icons.telemetry?.sessionGeneration ?? 0
      let sessionChanged = session != lastSession
      if sessionChanged {
        lastSession = session
        task?.cancel()
      }
      let windowVisible = icons.telemetry?.windowVisible == true
      let appActive = icons.telemetry?.appActive == true
      let visiblePage = icons.telemetry?.visiblePage
      let visible = window != nil && windowVisible && appActive && visiblePage == page
      if !visible { task?.cancel() }
      let returning = visible && (!wasVisible || sessionChanged)
      wasVisible = visible
      if returning { request(fetch: true) }
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observePrivacy()
      }
    }
  }
  @objc private func fetchIcon() { request(fetch: true, immediate: true) }
  private func request(fetch: Bool, immediate: Bool = false) {
    task?.cancel()
    if let cached = icons.cachedOnlineImage(host: host) {
      row.setImage(cached)
      return
    }
    guard icons.telemetry?.windowVisible == true, icons.telemetry?.appActive == true,
      icons.telemetry?.visiblePage == page
    else { return }
    if fetch && !immediate {
      icons.enqueueBatchFetch(host: host)
      return
    }
    task = Task { [weak self] in
      guard let self else { return }
      do {
        let (image, message) = try await icons.load(host: host, fetch: fetch)
        guard !Task.isCancelled, window != nil else { return }
        if let image { row.setImage(image) }
        toolTip = message
      } catch {
        if !Task.isCancelled { toolTip = "图标暂不可用，请稍后重试" }
      }
    }
  }
}

@MainActor private final class WeakIconView {
  weak var value: OnlineIdentityView?
  init(_ value: OnlineIdentityView) { self.value = value }
}
