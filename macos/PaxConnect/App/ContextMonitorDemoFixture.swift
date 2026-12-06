import AppKit
import Features
import PaxCore

/// Isolated demo fixture and preview triggers for `PAX_MODE=demo`.
/// Never touches live daemon sockets, user databases, or the installed release App.
@MainActor
enum ContextMonitorDemoFixture {
  static func makeItems(now: Date = Date()) -> [AISessionMonitorItem] {
    [
      AISessionMonitorItem(
        id: "claude:demo-opus", key: AISessionKey(cli: "claude", session: "demo-opus"),
        cli: "claude", projectName: "超级右键", title: "修改软件系统功能与多屏菜单坐标",
        model: "claude-opus-5-5", contextK: 218, limitK: 200, doubleTier: true,
        stepCost: 0.24, baseStepCost: 0.042, steps: 41, cacheHitPct: 94, rewriteSpend: 0,
        savings20USD: 4.9, compactTicketUSD: 0.36, paybackSteps: 3, severity: .critical,
        badge: "建议立即新开",
        summary: "上下文已超 200k 翻倍线 18k · $0.24/步（5.7 倍），建议立即新开或压缩。",
        action: AISessionMonitorAction(
          kind: .restart, title: "复制 /clear（20 步约省 $4.90）", shortTitle: "复制新开",
          copyText: "/clear"),
        isMuted: false, isLatest: false, lastActivity: now.addingTimeInterval(-90),
        claudePauseMinutes: nil),
      AISessionMonitorItem(
        id: "codex:demo-sol", key: AISessionKey(cli: "codex", session: "demo-sol"),
        cli: "codex", projectName: "pax-connect", title: "会话上下文浮窗与菜单栏入口调整",
        model: "gpt-6.2-sol", contextK: 248, limitK: 272, doubleTier: true,
        stepCost: 0.14, baseStepCost: 0.041, steps: 38, cacheHitPct: 96, rewriteSpend: 0,
        savings20USD: 3.85, compactTicketUSD: 0.19, paybackSteps: 2, severity: .warnNear,
        badge: "建议压缩或新开",
        summary: "上下文已达 248k，即将超过 272k 翻倍线，超过后单步费用将翻倍。",
        action: AISessionMonitorAction(
          kind: .compact, title: "复制 /compact（摘要费约 $0.19 · 2 步回本）", shortTitle: "复制压缩",
          copyText: "/compact"),
        isMuted: false, isLatest: true, lastActivity: now.addingTimeInterval(-12),
        claudePauseMinutes: nil),
      AISessionMonitorItem(
        id: "claude:demo-ttl", key: AISessionKey(cli: "claude", session: "demo-ttl"),
        cli: "claude", projectName: "3D像素风战车", title: "战车炮塔特效与地图碰撞检测",
        model: "claude-sonnet-5-5", contextK: 136, limitK: 250, doubleTier: false,
        stepCost: 0.048, baseStepCost: 0.024, steps: 22, cacheHitPct: 4, rewriteSpend: 0.72,
        savings20USD: 2.15, compactTicketUSD: 0.12, paybackSteps: 5, severity: .warnRewrite,
        badge: "5m 缓存已过期",
        summary: "停顿约 14 分钟触发缓存重写（多花约 $0.72），建议将 Claude 主会话改为 1h 缓存。",
        action: AISessionMonitorAction(
          kind: .claudeTTL1h, title: "查看 1h 缓存配置（只读）", shortTitle: "改 1h 缓存",
          copyText: "\"ANTHROPIC_PROMPT_CACHE_TTL\": \"1h\""),
        isMuted: false, isLatest: false, lastActivity: now.addingTimeInterval(-180),
        claudePauseMinutes: 14),
      AISessionMonitorItem(
        id: "dsh:demo-video", key: AISessionKey(cli: "dsh", session: "demo-video"),
        cli: "dsh", projectName: "自媒体视频协作", title: "长视频脚本大纲拆解与分镜整理",
        model: "gemini-4-neon", contextK: 88, limitK: 350, doubleTier: false,
        stepCost: 0.031, baseStepCost: 0.022, steps: 11, cacheHitPct: 94, rewriteSpend: 0,
        savings20USD: 0.10, compactTicketUSD: 0.08, paybackSteps: 8, severity: .ok,
        badge: "状态正常",
        summary: "上下文 88k 处于合理范围，继续使用即可。",
        action: AISessionMonitorAction(
          kind: .handoff, title: "复制交接摘要提示词", shortTitle: "复制摘要",
          copyText: "请用 10 行总结当前结论、已改文件和剩余待办，我将新开会话继续。"),
        isMuted: false, isLatest: false, lastActivity: now.addingTimeInterval(-360),
        claudePauseMinutes: nil),
      AISessionMonitorItem(
        id: "codex:demo-cheap", key: AISessionKey(cli: "codex", session: "demo-cheap"),
        cli: "codex", projectName: "日志脚本", title: "批量整理本地历史日志格式",
        model: "deepseek-flash", contextK: 315, limitK: 300, doubleTier: false,
        stepCost: 0.002, baseStepCost: 0.0005, steps: 52, cacheHitPct: 91, rewriteSpend: 0,
        savings20USD: 0.08, compactTicketUSD: 0.003, paybackSteps: 9, severity: .ignored,
        badge: "费用较低 · 已忽略",
        summary: "模型单价极低，预计可节省不足 $1，已忽略提醒。",
        action: AISessionMonitorAction(
          kind: .compact, title: "复制 /compact", shortTitle: "复制压缩", copyText: "/compact"),
        isMuted: false, isLatest: false, lastActivity: now.addingTimeInterval(-540),
        claudePauseMinutes: nil),
    ]
  }

  static func makeSnapshot(now: Date = Date()) -> AISessionMonitorSnapshot {
    let items = makeItems(now: now)
    return AISessionMonitorSnapshot(
      items: items, totalActive: items.count, riskCount: 2, rewriteCount: 1,
      totalSave20USD: 10.9, topRiskItem: items.first,
      latestItem: items.first(where: \.isLatest), claudeMainOneHour: false, evaluatedAt: now)
  }
}

extension AppDelegate {
  func setupDemoContextMonitor(window: WorkbenchWindowController) {
    setupContextMonitor()
    contextPanel?.onOpenSessionAnalysis = { [weak window] key in
      window?.openAISessions(selecting: key)
    }
    let snap = ContextMonitorDemoFixture.makeSnapshot()
    aiContextMonitorStore.applyDemoState(snapshot: snap)
    syncContextMonitorMenus()

    if let previewMenu = NSApp.mainMenu?.items.first(where: { $0.title == "预览" })?.submenu {
      previewMenu.addItem(.separator())
      let entries: [(String, Selector)] = [
        ("会话上下文浮窗 · 全部列表（⌥⇧W）", #selector(demoShowContextExpanded)),
        ("模拟提醒 · 即将超过翻倍线 (248k)", #selector(demoTriggerNearDouble)),
        ("模拟提醒 · 已超翻倍线 (218k)", #selector(demoTriggerOverLimit)),
        ("模拟提醒 · Claude 5m 缓存已过期 (136k)", #selector(demoTriggerCacheRewrite)),
        ("模拟恢复 · 压缩完成提示 (46k)", #selector(demoTriggerRecovery)),
      ]
      for (title, sel) in entries {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = self
        previewMenu.addItem(item)
      }
    }
    contextPanel?.showExpanded()
  }

  @objc private func demoShowContextExpanded() {
    aiContextMonitorStore.applyDemoState(snapshot: ContextMonitorDemoFixture.makeSnapshot())
    contextPanel?.showExpanded()
  }

  @objc private func demoTriggerNearDouble() {
    let snap = ContextMonitorDemoFixture.makeSnapshot()
    guard let item = snap.items.first(where: { $0.id == "codex:demo-sol" }) else { return }
    contextPanel?.hide()
    aiContextMonitorStore.applyDemoState(
      snapshot: snap, trigger: AISessionMonitorTrigger(item: item, isUrgent: false))
  }

  @objc private func demoTriggerOverLimit() {
    let snap = ContextMonitorDemoFixture.makeSnapshot()
    guard let item = snap.items.first(where: { $0.id == "claude:demo-opus" }) else { return }
    contextPanel?.hide()
    aiContextMonitorStore.applyDemoState(
      snapshot: snap, trigger: AISessionMonitorTrigger(item: item, isUrgent: true))
  }

  @objc private func demoTriggerCacheRewrite() {
    let snap = ContextMonitorDemoFixture.makeSnapshot()
    guard let item = snap.items.first(where: { $0.id == "claude:demo-ttl" }) else { return }
    contextPanel?.hide()
    aiContextMonitorStore.applyDemoState(
      snapshot: snap, trigger: AISessionMonitorTrigger(item: item, isUrgent: false))
  }

  @objc private func demoTriggerRecovery() {
    let snap = ContextMonitorDemoFixture.makeSnapshot()
    contextPanel?.hide()
    aiContextMonitorStore.applyDemoState(
      snapshot: snap,
      recovery: AISessionMonitorRecovery(
        sessionID: "codex:demo-sol", projectName: "pax-connect",
        title: "会话上下文浮窗与菜单栏入口调整", fromContextK: 248, toContextK: 46,
        fromStepCost: 0.14, toStepCost: 0.03, dropPercent: 79))
  }
}
