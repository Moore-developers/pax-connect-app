import AppKit
import PaxCore
import PaxUI

extension AIProfileDrawerController {
  func buildConfigTab() -> [NSView] {
    var views: [NSView] = []
    if let p = current { views.append(buildKPIStrip(p)) }

    let isNative = current?.kind == "native" || (current == nil && newNativeCLI != nil)
    let nField = makeRouteField(
      draft.name,
      placeholder: interfaceCopy.text(
        isNative
          ? "profile_wb.drawer_name_placeholder_official"
          : "profile_wb.drawer_name_placeholder_api"),
      id: "draft-name")
    let mField = makeRouteField(draft.multiplier, placeholder: "1", id: "draft-multiplier")

    views.append(labeledField(interfaceCopy.text("profile_editor.name"), nField))
    views.append(labeledField(interfaceCopy.text("profile_wb.drawer_default_multiplier"), mField))

    if !isNative {
      let eField = makeRouteField(
        draft.endpoint, placeholder: "https://api.example.com/v1", id: "draft-endpoint")
      let kField = PaxRouteSecureField(
        placeholder: current?.hasKey == true
          ? interfaceCopy.text("profile_editor.key_saved")
          : interfaceCopy.text("profile_editor.key_input"))
      kField.stringValue = draft.apiKey
      kField.identifier = NSUserInterfaceItemIdentifier("draft-apikey")
      kField.delegate = self
      views.append(labeledField("API Base URL", eField))
      views.append(labeledField("API Key", kField))
    } else {
      views.append(buildOfficialAccountGuide(cli: current?.nativeCLI ?? newNativeCLI))
    }

    if let p = current {
      views.append(buildQuickApplyCard(p))
    }
    return views
  }

  private func buildQuickApplyCard(_ p: AIProfile) -> NSView {
    let heading = PaxText.label(
      interfaceCopy.text("profile_wb.drawer_quick_apply"),
      font: PaxTheme.Typography.label(size: 12, weight: .semibold), secondary: true, wrapping: false
    )
    let clients = store.configurableClients.filter { p.kind != "native" || p.nativeCLI == $0 }
    var rows: [NSView] = [heading]
    for cli in clients {
      let binding = store.bindings[cli]
      let owns = binding?.profileID == p.id
      let isApplied = owns && binding?.state == "applied"
      let mark = AIClientMark.view(cli)
      let name = PaxText.label(
        cli.rawValue, font: PaxTheme.Typography.label(size: 13, weight: .medium), wrapping: false)

      let stateText =
        owns
        ? AIProfilesStore.stateLabel(binding, context: interfaceCopy.context)
        : interfaceCopy.text("profile_section.not_applied")
      let stateTone: PaxToneBadge.Tone = isApplied ? .success : (owns ? .warning : .neutral)
      let badge = PaxToneBadge(stateText, tone: stateTone)
      badge.compact = true

      var items: [NSView] = [mark, name, badge, spacer()]
      if !isApplied {
        let canApply = (store.preview || store.configuration.available) && !isDirty && !saving
        let btn = actions.button(
          interfaceCopy.text("profile_wb.drawer_apply_to_client"), enabled: canApply
        ) { [weak self] in
          self?.onQuickApply?(p, cli)
        }
        btn.capsule = false
        if isDirty { btn.toolTip = interfaceCopy.text("profile_editor.unsaved") }
        items.append(btn)
      }
      let row = AIUsageLayout.stack(items, vertical: false)
      row.spacing = PaxTheme.Spacing.tight
      rows.append(row)
    }
    let stack = AIUsageLayout.stack(rows)
    stack.spacing = PaxTheme.Spacing.tight
    let card = PaxCard(
      insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14), style: .inset)
    card.contentView = stack
    card.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: 24).isActive = true
    return card
  }

  private func buildKPIStrip(_ p: AIProfile) -> NSView {
    let summary = store.usageSummary(profile: p.id, lifetime: true)
    let card = PaxCard(
      insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14), style: .inset)
    let body: NSView
    if summary.count > 0 {
      body = AIUsageLayout.equalRow([
        metricView(
          interfaceCopy.text("profile_wb.drawer_kpi_tokens"),
          AIUsageFormatting.tokens(summary.tokens)),
        metricView(
          interfaceCopy.text("profile_wb.drawer_kpi_official"), summary.officialCostLabel,
          color: AIUsageCostDisplay.officialColor),
        metricView(
          interfaceCopy.text("profile_wb.drawer_kpi_channel"), summary.costLabel,
          color: AIUsageCostDisplay.channelColor),
        metricView(interfaceCopy.text("profile_wb.drawer_kpi_requests"), String(summary.count)),
      ])
    } else {
      body = PaxText.label(
        interfaceCopy.text("profile_section.unattributed_requests"),
        font: PaxTheme.Typography.caption(), secondary: true)
    }
    card.contentView = body
    card.heightAnchor.constraint(equalTo: body.heightAnchor, constant: 24).isActive = true
    return card
  }

  private func makeRouteField(_ value: String, placeholder: String, id: String) -> PaxRouteField {
    let f = PaxRouteField(value)
    f.placeholderString = placeholder
    f.identifier = NSUserInterfaceItemIdentifier(id)
    f.delegate = self
    return f
  }

  private func labeledField(_ label: String, _ control: NSView) -> NSView {
    let title = PaxText.label(
      label, font: PaxTheme.Typography.label(size: 12, weight: .semibold), secondary: true)
    let stack = AIUsageLayout.stack([title, control])
    stack.spacing = 5
    control.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    return stack
  }

  private func metricView(_ title: String, _ value: String, color: NSColor? = nil) -> NSView {
    let v = PaxText.label(
      value, font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .bold), wrapping: false)
    if let color { v.textColor = color }
    let s = AIUsageLayout.stack([AIUsageLayout.label(title, secondary: true), v])
    s.spacing = 3
    return s
  }

  func controlTextDidChange(_ obj: Notification) {
    guard let field = obj.object as? NSTextField, let id = field.identifier?.rawValue else {
      return
    }
    switch id {
    case "draft-name": draft.name = field.stringValue
    case "draft-multiplier": draft.multiplier = field.stringValue
    case "draft-endpoint": draft.endpoint = field.stringValue
    case "draft-apikey": draft.apiKey = field.stringValue
    default:
      if id.hasPrefix("model-rate:") {
        let modelID = String(id.dropFirst("model-rate:".count))
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
          draft.modelMultipliers.removeValue(forKey: modelID)
        } else {
          draft.modelMultipliers[modelID] = field.stringValue
        }
      }
    }
    clearFeedback()
    updateFooterState()
  }

  private static func parseMultiplier(_ raw: String) -> Double? {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let v = Double(t), v.isFinite, v >= 0, v <= 100 else { return nil }
    if let dot = t.firstIndex(of: ".") {
      let decimals = t.distance(from: t.index(after: dot), to: t.endIndex)
      if decimals > 3 { return nil }
    }
    return v
  }

  private static func isValidEndpoint(_ raw: String) -> Bool {
    guard let url = URL(string: raw),
      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = url.host, !host.isEmpty,
      url.user == nil, url.query == nil, url.fragment == nil
    else { return false }
    return true
  }

  func commitSave() {
    guard !saving else { return }
    let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else {
      showFeedback(interfaceCopy.text("profile_wb.err_name_empty"), isError: true)
      return
    }
    guard let mult = Self.parseMultiplier(draft.multiplier) else {
      showFeedback(interfaceCopy.text("profile_wb.err_multiplier_range"), isError: true)
      return
    }
    let base = current
    let isNative = base?.kind == "native" || (base == nil && newNativeCLI != nil)
    let trimmedEndpoint = draft.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    if !isNative {
      guard Self.isValidEndpoint(trimmedEndpoint) else {
        showFeedback(interfaceCopy.text("profile_wb.err_url_invalid"), isError: true)
        return
      }
      if base == nil && !store.preview
        && draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        showFeedback(interfaceCopy.text("profile_wb.err_key_required"), isError: true)
        return
      }
    }
    var overrides: [String: Double] = [:]
    for (k, raw) in draft.modelMultipliers {
      let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if t.isEmpty { continue }
      guard let v = Self.parseMultiplier(t) else {
        showFeedback(
          interfaceCopy.text("profile_wb.err_model_multiplier", ["model": k]), isError: true)
        return
      }
      overrides[k] = v
    }

    let rateChanged =
      base != nil && (mult != base?.multiplier || overrides != base?.modelMultipliers)
    var updated = AIProfile(
      id: base?.id ?? UUID().uuidString, name: trimmedName,
      endpoint: isNative ? "" : trimmedEndpoint,
      multiplier: mult, modelIDs: base?.modelIDs ?? [],
      revision: base?.revision ?? 0,
      hasKey: base?.hasKey ?? false,
      kind: isNative ? "native" : (base?.kind ?? ""),
      nativeCLI: base?.nativeCLI ?? newNativeCLI)
    updated.modelMultipliers = overrides
    let key = draft.apiKey

    saving = true
    clearFeedback()
    updateFooterState()
    Task { [weak self] in
      guard let self else { return }
      let ok =
        self.store.preview
        ? self.store.configuration.savePreview(updated, key: key)
        : await self.store.configuration.save(updated, key: key)
      self.saving = false
      if ok {
        let saved = self.store.profiles.first { $0.id == updated.id } ?? updated
        let synced = AIProfileDraft.from(saved)
        self.baseline = synced
        self.draft = synced
        self.onClose?()
        if rateChanged { self.onMultiplierSaved?(saved) }
      } else {
        self.showFeedback(
          self.store.configuration.error(context: self.interfaceCopy.context)
            ?? self.interfaceCopy.text("profile_editor.save_failed"), isError: true)
        self.updateFooterState()
      }
    }
  }

  func showFeedback(_ text: String, isError: Bool) {
    feedbackLabel.textColor = isError ? PaxTheme.Color.error : PaxTheme.Color.healthy
    feedbackLabel.stringValue = text
    feedbackBanner.effectiveAppearance.performAsCurrentDrawingAppearance {
      let tint = isError ? PaxTheme.Color.error : PaxTheme.Color.healthy
      feedbackBanner.layer?.backgroundColor =
        tint.withAlphaComponent(PaxTheme.Color.noticeFillOpacity).cgColor
    }
    feedbackBanner.isHidden = false
  }

  func clearFeedback() {
    feedbackLabel.stringValue = ""
    feedbackBanner.isHidden = true
  }

  func requestClose() {
    guard isDirty, let window = view.window else {
      onClose?()
      return
    }
    let alert = NSAlert()
    alert.messageText = interfaceCopy.text("profile_wb.drawer_unsaved_title")
    alert.addButton(withTitle: interfaceCopy.text("profile_editor.keep_editing"))
    alert.addButton(withTitle: interfaceCopy.text("profile_wb.drawer_discard_close"))
    alert.beginSheetModal(for: window) { [weak self] resp in
      if resp == .alertSecondButtonReturn { self?.onClose?() }
    }
  }
}
