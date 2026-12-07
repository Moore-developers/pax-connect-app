import AppKit
import Features
import PaxCore

/// Isolated demo fixture and preview triggers for `PAX_MODE=demo`.
/// Never touches live daemon sockets, user databases, or the installed release App.
@MainActor
enum ContextMonitorDemoFixture {
  static func makeItems(now: Date = Date(), english: Bool = false) -> [AISessionMonitorItem] {
    func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    return [
      AISessionMonitorItem(
        id: "claude:demo-opus", key: AISessionKey(cli: "claude", session: "demo-opus"),
        cli: "claude", projectName: "billing-api",
        title: t("支付对账幂等与退款状态机改造", "Idempotent billing & refund state machine"),
        model: "claude-opus-4-6", contextK: 226, limitK: 200, doubleTier: true,
        stepCost: 0.26, baseStepCost: 0.044, steps: 42, cacheHitPct: 94, rewriteSpend: 0,
        savings20USD: 5.1, compactTicketUSD: 0.38, paybackSteps: 3, severity: .critical,
        badge: t("建议立即新开", "Start New Now"),
        summary: t(
          "上下文已超 200k 翻倍线 26k · $0.26/步（5.9 倍），建议立即新开或压缩。",
          "26k past the 200k 2× tier · $0.26/step (5.9×). Start a fresh session or compact now."),
        action: AISessionMonitorAction(
          kind: .restart,
          title: t("复制 /clear（20 步约省 $5.10）", "Copy /clear (~$5.10 saved / 20 steps)"),
          shortTitle: t("复制新开", "New Handoff"),
          copyText: "/clear"),
        isMuted: false, isLatest: false, lastActivity: now.addingTimeInterval(-85),
        claudePauseMinutes: nil, compactCount: 2, compactCostUSD: 0.48, savedCompactUSD: 2.40),
      AISessionMonitorItem(
        id: "codex:demo-gpt", key: AISessionKey(cli: "codex", session: "demo-gpt"),
        cli: "codex", projectName: "order-worker",
        title: t("慢 SQL 排查与分表索引迁移", "Slow query profiling & shard index migration"),
        model: "gpt-5.4", contextK: 254, limitK: 272, doubleTier: true,
        stepCost: 0.28, baseStepCost: 0.052, steps: 26, cacheHitPct: 96, rewriteSpend: 0,
        savings20USD: 4.45, compactTicketUSD: 0.44, paybackSteps: 2, severity: .warnNear,
        badge: t("建议压缩或新开", "Compact or New"),
        summary: t(
          "上下文已达 254k，即将超过 272k 翻倍线，超过后单步费用将翻倍。",
          "At 254k — 2 steps from the 272k 2× tier where per-step spend doubles."),
        action: AISessionMonitorAction(
          kind: .compact,
          title: t("复制 /compact（摘要费约 $0.44 · 2 步回本）", "Copy /compact (~$0.44 · 2-step payback)"),
          shortTitle: t("复制压缩", "Compact"),
          copyText: "/compact"),
        isMuted: false, isLatest: true, lastActivity: now.addingTimeInterval(-12),
        claudePauseMinutes: nil),
      AISessionMonitorItem(
        id: "claude:demo-ttl", key: AISessionKey(cli: "claude", session: "demo-ttl"),
        cli: "claude", projectName: "auth-gateway",
        title: t("OAuth 令牌刷新与多租户权限校验", "OAuth token refresh & tenant RBAC checks"),
        model: "claude-sonnet-4-6", contextK: 148, limitK: 250, doubleTier: false,
        stepCost: 0.052, baseStepCost: 0.025, steps: 21, cacheHitPct: 5, rewriteSpend: 0.84,
        savings20USD: 2.30, compactTicketUSD: 0.14, paybackSteps: 5, severity: .warnRewrite,
        badge: t("5m 缓存已过期", "5m Cache Expired"),
        summary: t(
          "停顿约 16 分钟触发缓存重写（多花约 $0.84），建议将 Claude 主会话改为 1h 缓存。",
          "16m pause triggered a cache rewrite (+$0.84). Switch Claude main session to 1h TTL."),
        action: AISessionMonitorAction(
          kind: .claudeTTL1h,
          title: t("查看 1h 缓存配置（只读）", "View 1h cache config (read-only)"),
          shortTitle: t("改 1h 缓存", "1h TTL"),
          copyText: "\"ANTHROPIC_PROMPT_CACHE_TTL\": \"1h\""),
        isMuted: false, isLatest: false, lastActivity: now.addingTimeInterval(-170),
        claudePauseMinutes: 16),
      AISessionMonitorItem(
        id: "antigravity:demo-ui", key: AISessionKey(cli: "antigravity", session: "demo-ui"),
        cli: "antigravity", projectName: "web-console",
        title: t("暗色模式表格交互与图表微调", "Dark mode table & chart polish"),
        model: "gemini-2.5-pro", contextK: 82, limitK: 350, doubleTier: false,
        stepCost: 0.024, baseStepCost: 0.022, steps: 18, cacheHitPct: 95, rewriteSpend: 0,
        savings20USD: 0.10, compactTicketUSD: 0.08, paybackSteps: 8, severity: .ok,
        badge: t("状态正常", "Healthy"),
        summary: t(
          "已压缩回落至 82k，单步成本降低 76%，当前处于安全区间。",
          "Compacted back to 82k (-76% per step) — comfortably inside the safe zone."),
        action: AISessionMonitorAction(
          kind: .handoff,
          title: t("复制交接摘要提示词", "Copy handoff brief prompt"),
          shortTitle: t("复制摘要", "Handoff"),
          copyText: t(
            "请用 10 行总结当前结论、已改文件和剩余待办，我将新开会话继续。",
            "Summarize current findings, edited files, and next steps in 10 lines for a fresh session."
          )),
        isMuted: false, isLatest: false, lastActivity: now.addingTimeInterval(-320),
        claudePauseMinutes: nil, compactCount: 1, compactCostUSD: 0.11, savedCompactUSD: 1.85),
      AISessionMonitorItem(
        id: "dsh:demo-cheap", key: AISessionKey(cli: "dsh", session: "demo-cheap"),
        cli: "dsh", projectName: "docs-sync",
        title: t("历史 OpenAPI 文档字段批量清洗", "Batch OpenAPI schema normalization"),
        model: "deepseek-v3", contextK: 324, limitK: 300, doubleTier: false,
        stepCost: 0.002, baseStepCost: 0.0005, steps: 54, cacheHitPct: 92, rewriteSpend: 0,
        savings20USD: 0.08, compactTicketUSD: 0.003, paybackSteps: 9, severity: .ignored,
        badge: t("费用较低 · 已忽略", "Low Cost · Ignored"),
        summary: t(
          "模型单价极低，预计可节省不足 $1，已忽略提醒。",
          "Ultra-low model rate (<$1 potential savings) — alert muted."),
        action: AISessionMonitorAction(
          kind: .compact, title: t("复制 /compact", "Copy /compact"),
          shortTitle: t("复制压缩", "Compact"), copyText: "/compact"),
        isMuted: false, isLatest: false, lastActivity: now.addingTimeInterval(-510),
        claudePauseMinutes: nil),
    ]
  }

  static func makeSnapshot(now: Date = Date(), english: Bool = false) -> AISessionMonitorSnapshot {
    let items = makeItems(now: now, english: english)
    return AISessionMonitorSnapshot(
      items: items, totalActive: items.count, riskCount: 2, rewriteCount: 1,
      totalSave20USD: 11.85, topRiskItem: items.first,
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
        ("模拟提醒 · 即将超过翻倍线 (254k)", #selector(demoTriggerNearDouble)),
        ("模拟提醒 · 已超翻倍线 (226k)", #selector(demoTriggerOverLimit)),
        ("模拟提醒 · Claude 5m 缓存已过期 (148k)", #selector(demoTriggerCacheRewrite)),
        ("模拟恢复 · 压缩完成提示 (48k)", #selector(demoTriggerRecovery)),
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
    guard let item = snap.items.first(where: { $0.id == "codex:demo-gpt" }) else { return }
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
        sessionID: "codex:demo-gpt", projectName: "order-worker",
        title: "慢 SQL 排查与分表索引迁移", fromContextK: 254, toContextK: 48,
        fromStepCost: 0.28, toStepCost: 0.05, dropPercent: 82))
  }
}
