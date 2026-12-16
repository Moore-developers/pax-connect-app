import AppKit
import PaxClient
import PaxCore
import PaxUI

/// Formal live entry: connects the virtualized Style-3 `AISessionAdvisorView` to live daemon
/// `AISessionLimits` with O(1) incremental detail patching (no O(N) rebuilds on selection!).
@MainActor final class AISessionLiveLimitsView: NSView {
  let interfaceCopy: InterfaceCopyBindings
  var context: PresentationContext { interfaceCopy.context }

  private let store: AIUsageStore
  private var data: AISessionStore? { store.data?.sessions }
  private let status = PaxInlineStatus()
  private let advisor: AISessionAdvisorView
  private var claudeConfig = AISessionClaudeConfig.detectLocal()

  private var renderedAll: AISessionLimits?
  private var renderedFullRetained: AISessionLimits?
  private var renderedDetail: AISessionLimits?
  private var renderedKey: AISessionKey?
  private var renderedPeriod: AIUsagePeriod?
  private var renderedCatalogRev: UInt64 = 0
  private struct PeriodSnapKey: Hashable {
    let period: AIUsagePeriod
    let range: Range<Date>
    let allRev: UInt64
    let allGen: UInt64
    let fullRev: UInt64
    let catalogRev: UInt64
    let claudeTTL: Int
    let claudeFound: Bool
    let language: InterfaceLanguage
  }

  private var renderedRange: Range<Date>?
  private var renderedLanguage: InterfaceLanguage?
  private var renderedClaudeConfig: AISessionClaudeConfig?
  private var cachedBaseSnapshot: AISessionAdvisorSnapshot?
  private var periodSnapCache: [PeriodSnapKey: AISessionAdvisorSnapshot] = [:]
  private var mapTask: Task<Void, Never>?
  private var mapTicket: UInt64 = 0
  private var cachedCatalogByKey: [AISessionKey: AISessionCatalogEntry] = [:]
  private var cachedDetailByKey: [AISessionKey: AISessionLimits] = [:]
  private var needsAutoSelect = true

  init(store: AIUsageStore, interfaceCopy: InterfaceCopyBindings = InterfaceCopyBindings()) {
    self.interfaceCopy = interfaceCopy
    self.store = store
    advisor = AISessionAdvisorView(
      period: store.period, demoMode: false, interfaceCopy: interfaceCopy)
    super.init(frame: .zero)
    setAccessibilityIdentifier("ai-session-analysis")

    advisor.onSelect = { [weak self] id in
      guard let self else { return }
      self.needsAutoSelect = false
      guard
        let row = data?.current?.limits?.primary.first(where: {
          "\($0.cli):\($0.sessionID)" == id
        })
      else { return }
      data?.choose([.init(cli: row.cli, session: row.sessionID)])
      refresh()
    }
    advisor.onClaudeConfigChange = { [weak self] config in
      self?.claudeConfig = config
      self?.renderedAll = nil
      self?.cachedBaseSnapshot = nil
      self?.refresh()
    }
    status.onAction = { [weak self] in self?.data?.refresh() }

    let body = AIUsageLayout.stack([status, advisor])
    body.spacing = PaxTheme.Spacing.medium
    body.setContentHuggingPriority(.init(1), for: .vertical)
    body.translatesAutoresizingMaskIntoConstraints = false
    setContentHuggingPriority(.init(1), for: .vertical)
    addSubview(body)
    NSLayoutConstraint.activate([
      body.leadingAnchor.constraint(equalTo: leadingAnchor),
      body.trailingAnchor.constraint(equalTo: trailingAnchor),
      body.topAnchor.constraint(equalTo: topAnchor),
      body.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    refresh()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  isolated deinit { mapTask?.cancel() }

  func invalidateLanguage() {
    mapTask?.cancel()
    periodSnapCache.removeAll(keepingCapacity: true)
    renderedAll = nil
    renderedDetail = nil
    cachedBaseSnapshot = nil
    advisor.invalidateLanguage()
    refresh()
  }

  func refresh() {
    guard let data else { return }
    let range = store.period.interval(
      now: store.now, start: store.start, end: store.end, calendar: store.calendar)
    if renderedRange != range {
      renderedRange = range
      needsAutoSelect = true
    }

    let all = data.current?.limits
    if data.limitsSupported { data.ensureFullRetained(now: store.now) }
    let fullRetained = data.fullRetained?.limits
    let catalogRev = data.catalog.revision
    let loading = all == nil || !data.limitsSupported

    let fullRetainedChanged =
      renderedFullRetained != fullRetained
      && Self.fullRetainedAffects(
        all: all, previous: renderedFullRetained, current: fullRetained)
    let baseChanged =
      renderedAll != all || fullRetainedChanged
      || renderedPeriod != store.period
      || renderedCatalogRev != catalogRev || renderedClaudeConfig != claudeConfig
      || renderedLanguage != context.language

    if baseChanged {
      renderedAll = all
      renderedFullRetained = fullRetained
      renderedPeriod = store.period
      renderedCatalogRev = catalogRev
      renderedLanguage = context.language
      renderedClaudeConfig = claudeConfig
      cachedCatalogByKey = Dictionary(uniqueKeysWithValues: data.catalog.items.map { ($0.key, $0) })
      mapTicket &+= 1
      mapTask?.cancel()
      mapTask = nil

      if let all {
        let snapKey = PeriodSnapKey(
          period: store.period, range: range,
          allRev: data.current?.state.revision ?? 0,
          allGen: data.current?.state.generation ?? 0,
          fullRev: data.fullRetained?.state.revision ?? 0,
          catalogRev: catalogRev,
          claudeTTL: claudeConfig.mainTTLMinutes,
          claudeFound: claudeConfig.status != .notFound,
          language: context.language)
        if let hit = periodSnapCache[snapKey] {
          cachedBaseSnapshot = patchCachedDetails(in: hit, all: all, fullRetained: fullRetained)
        } else if all.primary.count <= 12 {
          let snap = AISessionAdvisorMapper.snapshot(
            all: all, fullRetained: fullRetained, selectedKey: nil, detail: nil,
            catalog: data.catalog.items, period: store.period,
            claudeConfig: claudeConfig, now: store.now, context: context)
          storePeriodSnap(snap, for: snapKey)
          cachedBaseSnapshot = patchCachedDetails(in: snap, all: all, fullRetained: fullRetained)
        } else {
          // Off-main-thread mapping for large periods (7d/Month/93d) to keep 120fps smooth.
          let ticket = mapTicket
          let catalogItems = data.catalog.items
          let period = store.period
          let claude = claudeConfig
          let now = store.now
          let ctx = context
          mapTask = Task.detached(priority: .userInitiated) { [weak self] in
            let snap = AISessionAdvisorMapper.snapshot(
              all: all, fullRetained: fullRetained, selectedKey: nil, detail: nil,
              catalog: catalogItems, period: period,
              claudeConfig: claude, now: now, context: ctx)
            await MainActor.run { [weak self] in
              guard let self, self.mapTicket == ticket else { return }
              self.mapTask = nil
              self.storePeriodSnap(snap, for: snapKey)
              self.cachedBaseSnapshot = self.patchCachedDetails(
                in: snap, all: all, fullRetained: fullRetained)
              self.finishApplyAfterBase(all: all, fullRetained: fullRetained)
            }
          }
          return
        }
      } else {
        cachedBaseSnapshot = nil
      }
    }

    if data.limitsSupported, let all, needsAutoSelect || data.selected.isEmpty {
      needsAutoSelect = false
      let preferredID = cachedBaseSnapshot?.items.first?.id
      let chosenRow =
        preferredID.flatMap { id in all.primary.first { "\($0.cli):\($0.sessionID)" == id } }
        ?? all.primary.first
      if let chosenRow {
        let firstKey = AISessionKey(cli: chosenRow.cli, session: chosenRow.sessionID)
        if data.selected.first != firstKey {
          data.choose([firstKey])
        }
      } else if !data.selected.isEmpty {
        data.choose([])
      }
    }

    let key = data.selected.first
    let detailLimits = key == nil ? nil : data.detail?.limits
    let activeAnalysis = key == nil ? data.current : (data.detail ?? data.current)

    var notices: [String] = []
    if activeAnalysis?.truncated == true {
      notices.append(context.text("session_limits.d41ba7e60d"))
    }
    if let retained = activeAnalysis?.retainedFrom, range.lowerBound < retained {
      notices.append(
        context.text("session_limits.c6de01a319") + AIUsageFormatting.date(retained)
          + context.text("session_limits.0b88c067e2"))
    }
    let message =
      data.error
      ?? (!data.limitsSupported
        ? context.text("session_limits.c7a455453e")
        : notices.isEmpty ? nil : notices.joined(separator: "；"))
    status.isHidden = message == nil
    status.apply(
      data.error == nil ? .idle : .failure, text: message ?? "",
      action: data.error == nil ? nil : context.text("session_limits.b8784c8dd5"))

    let detailChanged = renderedDetail != detailLimits || renderedKey != key
    if baseChanged || detailChanged {
      renderedDetail = detailLimits
      renderedKey = key

      if let key, let detailLimits {
        if cachedDetailByKey[key] == nil && cachedDetailByKey.count >= 16 {
          cachedDetailByKey.removeAll(keepingCapacity: true)
        }
        cachedDetailByKey[key] = detailLimits
        if let base = cachedBaseSnapshot, let all {
          cachedBaseSnapshot = AISessionAdvisorMapper.patchSelected(
            in: base, all: all, fullRetained: fullRetained, selectedKey: key,
            detail: detailLimits, catalogByKey: cachedCatalogByKey, now: store.now,
            context: context)
        }
      }
      advisor.applyLive(
        snapshot: cachedBaseSnapshot, selectedID: key?.id, loading: loading,
        detailOnly: !baseChanged && detailChanged)
    } else if renderedFullRetained != fullRetained {
      renderedFullRetained = fullRetained
    }
  }

  private func storePeriodSnap(_ snap: AISessionAdvisorSnapshot, for key: PeriodSnapKey) {
    if periodSnapCache[key] == nil && periodSnapCache.count >= 6 {
      periodSnapCache.removeAll(keepingCapacity: true)
    }
    periodSnapCache[key] = snap
  }

  private func patchCachedDetails(
    in snap: AISessionAdvisorSnapshot, all: AISessionLimits, fullRetained: AISessionLimits?
  ) -> AISessionAdvisorSnapshot {
    guard !cachedDetailByKey.isEmpty else { return snap }
    var out = snap
    for (k, det) in cachedDetailByKey {
      out = AISessionAdvisorMapper.patchSelected(
        in: out, all: all, fullRetained: fullRetained, selectedKey: k, detail: det,
        catalogByKey: cachedCatalogByKey, now: store.now, context: context)
    }
    return out
  }

  private func finishApplyAfterBase(all: AISessionLimits, fullRetained: AISessionLimits?) {
    guard let data else { return }
    if data.limitsSupported, needsAutoSelect || data.selected.isEmpty {
      needsAutoSelect = false
      let preferredID = cachedBaseSnapshot?.items.first?.id
      let chosenRow =
        preferredID.flatMap { id in all.primary.first { "\($0.cli):\($0.sessionID)" == id } }
        ?? all.primary.first
      if let chosenRow {
        let firstKey = AISessionKey(cli: chosenRow.cli, session: chosenRow.sessionID)
        if data.selected.first != firstKey { data.choose([firstKey]) }
      } else if !data.selected.isEmpty {
        data.choose([])
      }
    }
    let key = data.selected.first
    let detailLimits = key == nil ? nil : data.detail?.limits
    renderedDetail = detailLimits
    renderedKey = key
    if let key, let detailLimits, let base = cachedBaseSnapshot {
      cachedDetailByKey[key] = detailLimits
      cachedBaseSnapshot = AISessionAdvisorMapper.patchSelected(
        in: base, all: all, fullRetained: fullRetained, selectedKey: key,
        detail: detailLimits, catalogByKey: cachedCatalogByKey, now: store.now, context: context)
    }
    advisor.applyLive(
      snapshot: cachedBaseSnapshot, selectedID: key?.id, loading: false, detailOnly: false)
  }

  private static func fullRetainedAffects(
    all: AISessionLimits?, previous: AISessionLimits?, current: AISessionLimits?
  ) -> Bool {
    guard let all, !all.primary.isEmpty else { return false }
    let prevByKey = Dictionary(
      (previous?.primary ?? []).map { (AISessionKey(cli: $0.cli, session: $0.sessionID), $0) },
      uniquingKeysWith: { first, _ in first })
    let currByKey = Dictionary(
      (current?.primary ?? []).map { (AISessionKey(cli: $0.cli, session: $0.sessionID), $0) },
      uniquingKeysWith: { first, _ in first })
    for row in all.primary {
      let key = AISessionKey(cli: row.cli, session: row.sessionID)
      if (prevByKey[key] ?? row) != (currByKey[key] ?? row) {
        return true
      }
    }
    return false
  }
}
