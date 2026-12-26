import AppKit
import PaxCore
import PaxUI

extension NetworkDiagnosticView {
  /// Compact multi-AI readiness card with Claude / ChatGPT / Gemini switcher tabs.
  func aiReadinessCard() -> NSView {
    let environment = store.currentEnvironment
    let sample = environment?.report?.browser
    let waiting =
      (environment?.busy == true && (environment?.stale == true || sample?.complete != true))
      || (store.busy && store.stale)
    let freshRouteReport =
      (store.stale && environment?.report != nil && environment?.stale != true) ? nil : report
    let models = EnvironmentAIReadinessPresentation.tabs(
      sample: sample,
      macSample: environment?.report?.mac,
      keychain: environment?.claudeKeychain,
      checkingKeychain: environment?.checkingClaudeKeychain == true,
      routeReport: freshRouteReport,
      waiting: waiting,
      context: context)
    let activeIdx = max(0, min(models.count - 1, store.aiEngineTab))
    let active = models[activeIdx]

    let heading = cardHeading("diagnostic.ai.title", symbol: "sparkles")
    heading.setContentHuggingPriority(.required, for: .horizontal)
    heading.setContentCompressionResistancePriority(.required, for: .horizontal)

    let engineTabs = PaxTabs(models.map(\.label))
    engineTabs.setAccessibilityIdentifier("diagnostic-ai-tabs")
    engineTabs.selectedIndex = activeIdx
    engineTabs.onSelect = { [weak self] idx in
      guard let self, store.aiEngineTab != idx else { return }
      store.aiEngineTab = idx
      apply()
    }
    engineTabs.setContentHuggingPriority(.required, for: .horizontal)

    let badge = PaxToneBadge(active.badge, tone: toneBadge(active.tone))
    badge.setContentHuggingPriority(.required, for: .horizontal)
    badge.setContentCompressionResistancePriority(.required, for: .horizontal)

    let header = horizontal(
      [heading, engineTabs, NSView(), badge], spacing: PaxTheme.Spacing.tight)
    let summary = text(active.summary, secondary: true)

    let regionBtn = action(context.text("diagnostic.claude.regions")) {
      if let url = URL(string: "https://www.anthropic.com/legal/supported-regions") {
        NSWorkspace.shared.open(url)
      }
    }
    regionBtn.setAccessibilityIdentifier("diagnostic-claude-regions")

    let rows: [NSView] = active.rows.map { row in
      diagnosticRow(
        title: row.title, kind: row.id, subtitle: row.verdict,
        symbol: aiSymbol(for: row.id), detail: row.detail, tone: row.tone,
        verdict: row.verdict, basis: row.basis,
        detailAction: row.showRegionLink ? regionBtn : nil)
    }
    let table = diagnosticTable(rows)
    table.setAccessibilityIdentifier("diagnostic-claude")

    let result = card(
      vertical([header, summary, table], spacing: PaxTheme.Spacing.medium))
    result.setAccessibilityIdentifier("diagnostic-ai-card")
    return result
  }

  private func aiSymbol(for id: String) -> String {
    if id == "claude-keychain" { return "key" }
    if id.contains("status") { return "waveform.path.ecg" }
    if id.contains("edge") { return "mappin.and.ellipse" }
    if id.contains("protocol") { return "lock" }
    return "globe"
  }
}
