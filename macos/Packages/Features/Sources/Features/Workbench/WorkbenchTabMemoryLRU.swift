import AppKit
import Darwin
import PaxCore

extension WorkbenchShellViewController {
  func releaseHeavyTab(_ idx: Int) {
    offscreenTabReleaseTasks[idx]?.cancel()
    offscreenTabReleaseTasks.removeValue(forKey: idx)
    guard let host = lazyTabs[idx], host.content != nil else { return }
    host.releaseContent()
    appliedTabLanguage.removeValue(forKey: idx)
    if idx == 1 { _routes = nil }
    if idx == 2 { _routing = nil }
    if idx == 3 { _logs = nil }
    if idx == 4 {
      _onboardingUsage?.contentRefreshers.removeAll(keepingCapacity: false)
      _onboardingUsage = nil
    }
    if idx == 5 { _settings = nil }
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
    malloc_zone_pressure_relief(nil, 0)
  }

  /// 离屏重页延时自动释放视图树与 CoreAnimation 图层（保留轻量数据 Store 与快照缓存）：
  /// 线路页 10 秒，其余重页（流量/日志/模型用量/设置/关于）30 秒，短时间内切回零重建。
  func handleOffscreenTabRetention(selectedIndex: Int) {
    offscreenTabReleaseTasks[selectedIndex]?.cancel()
    offscreenTabReleaseTasks.removeValue(forKey: selectedIndex)
    for idx in [1, 2, 3, 4, 5, 6] {
      guard idx != selectedIndex, lazyTabs[idx]?.content != nil else { continue }
      guard offscreenTabReleaseTasks[idx] == nil else { continue }
      let delaySeconds = idx == 1 ? 10 : 30
      offscreenTabReleaseTasks[idx] = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .seconds(delaySeconds)) } catch { return }
        guard let self else { return }
        self.offscreenTabReleaseTasks.removeValue(forKey: idx)
        guard self.pages.selectedTabViewItemIndex != idx else { return }
        if idx == 1 { self.onboardingRoutes?.trimDetailMemory() }
        self.releaseHeavyTab(idx)
        malloc_zone_pressure_relief(nil, 0)
      }
    }
  }

  #if DEBUG
    /// Debug-only automated capture of all 7 Demo screens (zh + en) using pure simulated
    /// `WorkbenchDemoStore` data — zero real user data, zero Accessibility permission needed.
    public func captureDemoScreenshots(to directory: String) async {
      guard let win = view.window else { return }
      win.setContentSize(NSSize(width: 1280, height: 788))
      win.layoutIfNeeded()
      let fm = FileManager.default
      let languages: [(String, InterfaceLanguageChoice)] = [("zh", .chinese), ("en", .english)]
      let screens: [(String, @MainActor () -> Void)] = [
        ("overview", { self.showDashboardPage() }),
        ("connections", { self.showRoutes() }),
        ("traffic", {
          self.showTrafficAnalysis()
          self._routing?.store.perform(.tab(.traffic))
        }),
        ("routing", {
          self.showTrafficAnalysis()
          self._routing?.store.perform(.tab(.rules))
        }),
        ("ai-usage", {
          self.showAIUsage()
          self.onboardingUsage?.store.perform(.page(.overview))
        }),
        ("session-detail", {
          self.showAISessions()
        }),
        ("profiles", {
          self.showAIUsage()
          self.onboardingUsage?.store.perform(.page(.profiles))
        }),
      ]
      for (code, choice) in languages {
        language?.choose(choice)
        let dir = URL(fileURLWithPath: directory).appendingPathComponent(code, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? await Task.sleep(for: .milliseconds(300))
        for (name, navigate) in screens {
          navigate()
          win.layoutIfNeeded()
          try? await Task.sleep(for: .milliseconds(450))
          guard let rootView = win.contentView?.superview ?? win.contentView else { continue }
          rootView.layoutSubtreeIfNeeded()
          let bounds = rootView.bounds
          guard let rep = rootView.bitmapImageRepForCachingDisplay(in: bounds) else { continue }
          rootView.cacheDisplay(in: bounds, to: rep)
          if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
          }
        }
      }
      NSApp.terminate(nil)
    }
  #endif
}
