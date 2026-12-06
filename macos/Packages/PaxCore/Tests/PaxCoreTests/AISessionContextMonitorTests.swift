import Foundation
import PaxClient
import PaxCore
import Testing

@Suite("AISessionContextMonitor")
struct AISessionContextMonitorTests {
  private func makeItem(
    id: String = "codex:s1",
    cli: String = "codex",
    project: String = "pax-connect",
    contextK: Int,
    limitK: Int = 272,
    stepCost: Double = 0.14,
    rewriteSpend: Double = 0,
    severity: AISessionMonitorSeverity,
    isMuted: Bool = false
  ) -> AISessionMonitorItem {
    AISessionMonitorItem(
      id: id, key: AISessionKey(cli: cli, session: "s1"), cli: cli, projectName: project,
      title: "会话测试", model: "gpt-6.2-sol", contextK: contextK, limitK: limitK,
      doubleTier: true, stepCost: stepCost, baseStepCost: 0.03, steps: 20, cacheHitPct: 95,
      rewriteSpend: rewriteSpend, savings20USD: 3.2, compactTicketUSD: 0.18, paybackSteps: 2,
      severity: severity, badge: "测试", summary: "测试结论",
      action: AISessionMonitorAction(
        kind: .compact, title: "复制 /compact", shortTitle: "复制压缩", copyText: "/compact"),
      isMuted: isMuted, isLatest: true, lastActivity: Date(), claudePauseMinutes: nil)
  }

  private func makeSnap(_ items: [AISessionMonitorItem]) -> AISessionMonitorSnapshot {
    AISessionMonitorSnapshot(
      items: items, totalActive: items.count, riskCount: 1, rewriteCount: 0, totalSave20USD: 3.2,
      topRiskItem: items.first, latestItem: items.first, claudeMainOneHour: false,
      evaluatedAt: Date())
  }

  @Test func seedsInitialBaselineWithoutStartupPopupThenDeduplicatesAndEscalates() {
    var engine = AISessionMonitorEngine()

    // 1. Initial seed at 120k (safe) -> never triggers on startup.
    let s0 = engine.process(
      makeSnap([makeItem(contextK: 120, severity: .ok)]), autoAlertEnabled: true)
    #expect(s0.trigger == nil)
    #expect(s0.recovery == nil)

    // 2. Approaching double tier (248k / 272k) -> fires once, non-urgent (2.5s debounce).
    let s1 = engine.process(
      makeSnap([makeItem(contextK: 248, severity: .warnNear)]), autoAlertEnabled: true)
    #expect(s1.trigger?.item.contextK == 248)
    #expect(s1.trigger?.isUrgent == false)

    // 3. Another step still in warnNear (260k) -> deduplicated, no repeat popup.
    let s2 = engine.process(
      makeSnap([makeItem(contextK: 260, severity: .warnNear)]), autoAlertEnabled: true)
    #expect(s2.trigger == nil)

    // 4. Crosses 272k double tier (280k) -> escalates and fires urgently.
    let s3 = engine.process(
      makeSnap([makeItem(contextK: 280, stepCost: 0.28, severity: .critical)]),
      autoAlertEnabled: true)
    #expect(s3.trigger?.item.severity == .critical)
    #expect(s3.trigger?.isUrgent == true)

    // 5. Continues at 292k -> deduplicated again.
    let s4 = engine.process(
      makeSnap([makeItem(contextK: 292, stepCost: 0.30, severity: .critical)]),
      autoAlertEnabled: true)
    #expect(s4.trigger == nil)

    // 6. Compacts back down to 48k (< 70% of 272k) -> emits recovery and resets episode.
    let s5 = engine.process(
      makeSnap([makeItem(contextK: 48, stepCost: 0.03, severity: .ok)]), autoAlertEnabled: true)
    #expect(s5.trigger == nil)
    #expect(s5.recovery?.fromContextK == 292)
    #expect(s5.recovery?.toContextK == 48)
    #expect((s5.recovery?.dropPercent ?? 0) >= 85)

    // 7. Growing back to 248k after reset -> fires again cleanly.
    let s6 = engine.process(
      makeSnap([makeItem(contextK: 248, severity: .warnNear)]), autoAlertEnabled: true)
    #expect(s6.trigger?.item.severity == .warnNear)
  }

  @Test func mutedSessionSuppressesUntilCompressedAndIgnoredModelsNeverPopup() {
    var engine = AISessionMonitorEngine()
    _ = engine.process(makeSnap([makeItem(contextK: 100, severity: .ok)]), autoAlertEnabled: true)

    engine.setMuted("codex:s1", muted: true)
    let suppressed = engine.process(
      makeSnap([makeItem(contextK: 285, severity: .critical, isMuted: true)]),
      autoAlertEnabled: true)
    #expect(suppressed.trigger == nil)

    // Compression below 70% clears mute and emits recovery.
    let recovered = engine.process(
      makeSnap([makeItem(contextK: 50, stepCost: 0.03, severity: .ok, isMuted: true)]),
      autoAlertEnabled: true)
    #expect(recovered.recovery != nil)
    #expect(!engine.mutedSessionIDs.contains("codex:s1"))

    // Cheap/ignored and ambient hint severities never trigger auto popups.
    let hintOut = engine.process(
      makeSnap([makeItem(id: "claude:s2", cli: "claude", contextK: 180, severity: .hint)]),
      autoAlertEnabled: true)
    #expect(hintOut.trigger == nil)
    let ignoredOut = engine.process(
      makeSnap([makeItem(id: "codex:cheap", contextK: 310, severity: .ignored)]),
      autoAlertEnabled: true)
    #expect(ignoredOut.trigger == nil)
  }

  @Test func promptTemplatesProvideStructuredCompactAndHandoffByCLI() {
    let claudeCompact = AISessionPromptTemplates.compactPrompt(for: "claude")
    #expect(claudeCompact.copyText.hasPrefix("/compact "))
    #expect(claudeCompact.copiedNotice.contains("/compact"))

    let codexCompact = AISessionPromptTemplates.compactPrompt(for: "codex")
    #expect(codexCompact.copyText.hasPrefix("/compact "))

    let agCompact = AISessionPromptTemplates.compactPrompt(for: "antigravity")
    #expect(!agCompact.copyText.hasPrefix("/compact"))
    #expect(agCompact.copyText.contains("当前状态基准"))

    let handoff = AISessionPromptTemplates.handoffPrompt(for: "antigravity")
    #expect(handoff.copyText.contains("Markdown 代码块"))
    #expect(handoff.copyText.contains("【任务与红线】"))
    #expect(handoff.copyText.contains("【下一步指令】"))
    #expect(handoff.copiedNotice.contains("粘贴到会话中"))
  }
}
