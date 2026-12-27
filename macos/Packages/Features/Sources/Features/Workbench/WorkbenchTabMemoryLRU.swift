import AppKit
import Darwin
import PaxCore
import PaxUI

extension WorkbenchShellViewController {
  func releaseHeavyTab(_ idx: Int) {
    guard let host = lazyTabs[idx], host.content != nil else { return }
    if idx == 1 { onboardingRoutes?.trimDetailMemory() }
    host.releaseContent()
    appliedTabLanguage.removeValue(forKey: idx)
    if idx == 1 { _routes = nil }
    if idx == 2 { _routing = nil }
    if idx == 3 { _logs = nil }
    if idx == 4 {
      _onboardingUsage?.contentRefreshers.removeAll(keepingCapacity: false)
      _onboardingUsage = nil
      onboardingData?.trimOffscreenPayload()
    }
    if idx == 5 { _settings = nil }
  }

  /// 切页前先释放其他离屏重页视图树并归还堆页，保证同一时刻内存里最多只有 1 个重页视图树，
  /// 避免多页 Auto Layout / CoreAnimation 叠加把 `Malloc Small` 撑大且无法收缩；
  /// 轻量 Store 数据与快照缓存保持常暖，切回只需原地重建视图。
  func releaseOtherHeavyTabs(except selectedIndex: Int) {
    var releasedAny = false
    var releasedIndices: [Int] = []
    for idx in [1, 2, 3, 4, 5, 6] where idx != selectedIndex {
      if lazyTabs[idx]?.content != nil {
        releaseHeavyTab(idx)
        releasedIndices.append(idx)
        releasedAny = true
      }
    }
    if releasedAny {
      PaxIcon.trimIfNeeded(limit: 96)
    }
    let closeTraffic = selectedIndex != 0 && selectedIndex != 2
    let closeLogs = releasedIndices.contains(3) || (selectedIndex != 3 && selectedIndex != 0)
    let closeAI = releasedIndices.contains(4) || (selectedIndex != 4 && selectedIndex != 0)
    if closeTraffic || closeLogs || closeAI {
      Task.detached(priority: .utility) {
        if closeTraffic { await PaxTrafficReadStore.shared.close() }
        if closeLogs { await PaxLogsReadStore.shared.close() }
        if closeAI { await PaxAIUsageReadStore.shared.close() }
      }
    }
    if releasedAny {
      CATransaction.flush()
      malloc_zone_pressure_relief(nil, 0)
    }
  }

  public func ensureSelectedTabMaterialized() {
    let idx = pages.selectedTabViewItemIndex
    guard idx >= 0, let host = lazyTabs[idx], host.content == nil else { return }
    host.materialize()
    if let context = language?.context {
      let stamp = (context.language, context.revision, context.customVersion)
      if appliedTabLanguage[idx].map({ $0 != stamp }) ?? true {
        appliedTabLanguage[idx] = stamp
        host.content?.applyInterfaceLanguage(context)
      }
    }
  }

  public func trimTransientMemory(includeActive: Bool = false) {
    objectIcons.trimMemory()
    onboardingRoutes?.trimDetailMemory()
    let windowHidden = includeActive || !(view.window?.isVisible ?? false)
    let activeIndex = pages.selectedTabViewItemIndex
    // Release heavy offscreen tab view trees (Routes, Traffic/Rules, Logs, AI Usage, Settings,
    // About) when hidden, occluded, under memory pressure, or trimmed; lightweight Stores stay warm.
    for idx in [1, 2, 3, 4, 5, 6] {
      if !windowHidden && idx == activeIndex { continue }
      releaseHeavyTab(idx)
    }
    if windowHidden {
      dashboard.analysisList.releaseOffscreenRows()
      TrafficTabCacheState.clearAllSharedCaches()
      TelemetryIdentityCell.trimSymbolCache()
      AIClientMark.trimMemory()
      AISessionClaudeConfig.trimCache()
      PaxUICaches.trimMemory()
    }
    Task.detached(priority: .utility) {
      await PaxAIUsageReadStore.shared.shrinkMemory()
      await PaxTrafficReadStore.shared.shrinkMemory()
      await PaxLogsReadStore.shared.shrinkMemory()
    }
    malloc_zone_pressure_relief(nil, 0)
  }

  /// Full teardown executed when the main window closes so `WorkbenchShellViewController`,
  /// `WorkbenchDashboardViewController`, and all tab trees deallocate with zero background CPU.
  public func teardownForWindowClose() {
    for idx in [1, 2, 3, 4, 5, 6] {
      releaseHeavyTab(idx)
    }
    lazyTabs.removeAll()
    tooltip.close()
    objectIcons.trimMemory()
    clipboardMonitor.detach()
    dashboard.analysisList.releaseOffscreenRows()
    TrafficTabCacheState.clearAllSharedCaches()
    TelemetryIdentityCell.trimSymbolCache()
    AIClientMark.trimMemory()
    AISessionClaudeConfig.trimCache()
    PaxUICaches.trimMemory()
    dashboard.teardownForWindowClose()
    onPresentationChange = nil
    navigation.onNavigate = nil
    PaxLiveHub.shared.stop()
    PaxStorageWatcher.shared.setPaused(true)
  }

  #if DEBUG
    /// Debug-only automated capture of all 7 Demo screens (zh + en) using pure simulated
    /// `WorkbenchDemoStore` data — zero real user data, zero Accessibility permission needed.
    public func captureDemoScreenshots(to directory: String) async {
      guard let win = view.window else { return }
      win.setContentSize(NSSize(width: 1280, height: 800))
      win.layoutIfNeeded()
      let fm = FileManager.default
      let forcedLang = ProcessInfo.processInfo.environment["PAX_DEMO_LANG"]
      let languages: [(String, InterfaceLanguageChoice)] =
        forcedLang == "en"
        ? [("en", .english)]
        : forcedLang == "zh"
          ? [("zh", .chinese)]
          : [("zh", .chinese), ("en", .english)]
      let screens: [(String, @MainActor () -> Void)] = [
        (
          "overview",
          {
            self.showDashboardPage()
          }
        ),
        (
          "connections",
          {
            self.dashboard.routeCard.setDemoShieldPopoverVisible(false)
            self.showRoutes()
          }
        ),
        (
          "traffic",
          {
            self.dashboard.routeCard.setDemoShieldPopoverVisible(false)
            self.showTrafficAnalysis()
            self._routing?.store.perform(.tab(.traffic))
          }
        ),
        (
          "routing",
          {
            self.dashboard.routeCard.setDemoShieldPopoverVisible(false)
            self.showTrafficAnalysis()
            self._routing?.store.perform(.tab(.rules))
          }
        ),
        (
          "ai-usage",
          {
            self.dashboard.routeCard.setDemoShieldPopoverVisible(false)
            self.showAIUsage()
            self.onboardingUsage?.store.perform(.page(.overview))
          }
        ),
        (
          "session-detail",
          {
            self.dashboard.routeCard.setDemoShieldPopoverVisible(false)
            self.showAISessions()
          }
        ),
        (
          "profiles",
          {
            self.dashboard.routeCard.setDemoShieldPopoverVisible(false)
            self.showAIUsage()
            self.onboardingUsage?.store.perform(.page(.profiles))
          }
        ),
      ]
      for (code, choice) in languages {
        language?.choose(choice)
        if let ctx = language?.context {
          demoStore?.refreshPresentationLanguage(ctx)
        }
        dashboard.analysisStore.refreshDemoLanguage()
        _routes?.store.refreshDemoLanguage()
        _routing?.store.refreshDemoLanguage()
        let dir = URL(fileURLWithPath: directory).appendingPathComponent(code, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? await Task.sleep(for: .milliseconds(350))
        for (name, navigate) in screens {
          self.tooltip.close()
          navigate()
          win.layoutIfNeeded()
          try? await Task.sleep(for: .milliseconds(450))
          self.tooltip.close()
          if name == "overview" {
            win.layoutIfNeeded()
            self.dashboard.routeCard.setDemoShieldPopoverVisible(true)
            try? await Task.sleep(for: .milliseconds(200))
          }
          guard let rootView = win.contentView?.superview ?? win.contentView else { continue }
          rootView.layoutSubtreeIfNeeded()
          let outURL = dir.appendingPathComponent("\(name).png")
          captureWindowSnapshot(win: win, rootView: rootView, to: outURL)
        }
        await captureV23InteractiveSequences(win: win, to: dir, isEnglish: choice == .english)
        await captureV23ExtraScreenshots(to: dir, isEnglish: choice == .english)
      }
      dashboard.routeCard.setDemoShieldPopoverVisible(false)
      NSApp.terminate(nil)
    }
  #endif
}
