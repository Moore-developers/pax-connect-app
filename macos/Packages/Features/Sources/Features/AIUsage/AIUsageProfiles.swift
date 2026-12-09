import AppKit
import PaxCore
import PaxUI

extension AIUsageViewController {
  func renderProfiles() {
    let workbench = AIProfileSplitWorkbench()
    let rebuild: () -> Void = { [weak self, weak workbench] in
      guard let self, let workbench else { return }
      workbench.update(
        leftViews: self.schemeBLeftCards(),
        rightViews: self.schemeBRightPanel())
    }
    contentRefreshers.append(rebuild)
    rebuild()
    add(workbench)
  }

  private func makeSpacer() -> NSView {
    let s = NSView()
    s.setContentHuggingPriority(.defaultLow, for: .horizontal)
    s.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return s
  }

  private func schemeBLeftCards() -> [NSView] {
    // Only manageable CLI clients appear in the Profile switcher (read-only Antigravity pruned).
    store.configurableClients.map { client in
      let isSelected = selectedProfileClient == client
      let binding = store.bindings[client]
      let bound = store.profiles.first { $0.id == binding?.profileID }
      let activeText = bound?.name ?? interfaceCopy.text("profile_wb.none_title")
      let card = AIProfileSelectableCard(
        selected: isSelected,
        cornerRadius: 12,
        padding: NSEdgeInsets(top: 13, left: 14, bottom: 13, right: 14),
        accessibilityLabel: "\(client.rawValue) · \(activeText)")
      card.onClick = { [weak self] in
        guard let self, self.selectedProfileClient != client else { return }
        self.selectedProfileClient = client
        for refresh in self.contentRefreshers { refresh() }
      }
      card.contextMenuProvider = { [weak self] in self?.clientContextMenu(client) }

      let title = PaxText.tableLabel(client.rawValue, identity: true)
      title.setContentCompressionResistancePriority(.required, for: .horizontal)
      let statusIcon = AIProfileStatusIconView(diagnosis: clientDiagnosis(for: client))
      let moreBtn = AIProfileCircleIconButton(
        symbol: "ellipsis", tooltip: interfaceCopy.text("profile_wb.more_actions")
      ) { [weak self] anchor in
        self?.popMenu(self?.clientContextMenu(client), anchoredTo: anchor)
      }
      let head = AIUsageLayout.stack(
        [AIClientMark.view(client), title, makeSpacer(), statusIcon, moreBtn], vertical: false)
      head.spacing = PaxTheme.Spacing.tight

      let activeLabel = PaxText.label(
        activeText,
        font: PaxTheme.Typography.label(size: 13, weight: .semibold),
        secondary: bound == nil, wrapping: false)
      if let bound {
        activeLabel.textColor =
          bound.kind == "native" ? PaxTheme.Color.healthy : PaxTheme.Color.accent
      } else if binding?.state == "account" {
        activeLabel.stringValue = interfaceCopy.text("profile_wb.local_official_active")
        activeLabel.textColor = PaxTheme.Color.healthy
      }
      activeLabel.lineBreakMode = .byTruncatingTail

      var subItems: [NSView] = []
      let subText: String
      if let bound {
        subText =
          bound.kind == "native"
          ? interfaceCopy.text("profile_wb.official_account")
          : interfaceCopy.text(
            "profile_wb.third_party_rate", ["rate": AIUsageFormatting.multiplier(bound.multiplier)])
      } else if binding?.state == "account" {
        subText = interfaceCopy.text("profile_wb.local_official_unmanaged")
      } else {
        subText = interfaceCopy.text("profile_wb.unselected")
      }
      let subLabel = PaxText.label(subText, font: PaxTheme.Typography.caption(), secondary: true)
      subLabel.lineBreakMode = .byTruncatingTail
      subItems.append(subLabel)
      if let alertBadge = clientStatusBadge(binding: binding) {
        subItems.append(makeSpacer())
        subItems.append(alertBadge)
      }
      let subRow = AIUsageLayout.stack(subItems, vertical: false)
      subRow.spacing = PaxTheme.Spacing.xs

      card.setContent([head, activeLabel, subRow])
      return card
    }
  }

  private func clientStatusBadge(binding: AIBinding?) -> NSView? {
    guard let state = binding?.state else { return nil }
    let tone: PaxToneBadge.Tone
    switch state {
    case "pending", "changed": tone = .warning
    case "invalid", "recovery_required": tone = .error
    default: return nil
    }
    let badge = PaxToneBadge(
      AIProfilesStore.stateLabel(binding, context: interfaceCopy.context), tone: tone)
    badge.compact = true
    return badge
  }

  private func buildSectionHeader(
    symbol: String, tint: NSColor, title: String, badgeText: String, badgeTone: PaxToneBadge.Tone,
    trailing: NSView? = nil
  ) -> NSView {
    let icon = PaxIcon.view(symbol, size: 13.5, weight: .semibold)
    icon.contentTintColor = tint
    let label = PaxText.label(
      title, font: PaxTheme.Typography.label(size: 13, weight: .semibold), wrapping: false)
    label.textColor = PaxTheme.Color.text
    let badge = PaxToneBadge(badgeText, tone: badgeTone)
    badge.compact = true
    var items: [NSView] = [icon, label, badge, makeSpacer()]
    if let trailing { items.append(trailing) }
    let row = AIUsageLayout.stack(items, vertical: false)
    row.spacing = 6
    return row
  }

  private func schemeBRightPanel() -> [NSView] {
    let client = selectedProfileClient
    let writable = store.preview || store.configuration.available
    let heading = PaxText.label(
      interfaceCopy.text("profile_wb.select_for_client", ["client": client.rawValue]),
      font: PaxTheme.Typography.label(size: 15, weight: .semibold), wrapping: false)
    heading.textColor = PaxTheme.Color.text
    let subtitle = PaxText.label(
      interfaceCopy.text("profile_wb.select_subtitle"),
      font: PaxTheme.Typography.caption(), secondary: true, wrapping: false)
    let titleBlock = NSStackView(views: [heading, subtitle])
    titleBlock.orientation = .vertical
    titleBlock.alignment = .leading
    titleBlock.spacing = 3

    var headerItems: [NSView] = [titleBlock, makeSpacer()]
    let addOfficial = PaxButton(
      .secondary, title: interfaceCopy.text("profile_wb.add_official"),
      target: self, action: #selector(handleAddOfficial))
    addOfficial.isEnabled = writable
    addOfficial.setContentCompressionResistancePriority(.required, for: .horizontal)
    headerItems.append(addOfficial)

    let addProfile = PaxButton(
      .prominent, title: interfaceCopy.text("profile_wb.add_api"),
      target: self, action: #selector(handleAddAPI))
    addProfile.isEnabled = writable
    addProfile.setAccessibilityIdentifier("ai-add-profile")
    addProfile.setContentCompressionResistancePriority(.required, for: .horizontal)
    headerItems.append(addProfile)

    let header = AIUsageLayout.stack(headerItems, vertical: false)
    header.spacing = PaxTheme.Spacing.tight

    let binding = store.bindings[client]
    let activeID = binding?.profileID ?? ""
    let officials = store.profiles.filter { $0.kind == "native" && $0.nativeCLI == client }
    let apis = store.profiles.filter { $0.kind != "native" }
    let hasLocalOfficial =
      binding?.state == "account" || binding?.serviceSource == .officialAccount

    var views: [NSView] = [header, AIUsageLayout.separator()]

    if let binding, binding.state == "changed" {
      views.append(buildExternalDiffCard(binding, client: client))
    } else if let detection = detectedLocalConfig(for: client) {
      views.append(buildLocalDetectionBanner(detection, client: client))
    }

    let defaultActive =
      activeID.isEmpty && binding?.state != "invalid" && binding?.state != "recovery_required"
    views.append(schemeBNoneRow(client: client, active: defaultActive, enabled: writable))

    // 2. Official accounts section with semantic emerald color hierarchy & dashed guide card.
    let loginPill: NSView
    if hasLocalOfficial {
      let dot = PaxLegendDot(color: PaxTheme.Color.healthy)
      let txt = PaxText.label(
        interfaceCopy.text("profile_wb.local_login_detected"),
        font: PaxTheme.Typography.caption(), wrapping: false)
      txt.textColor = PaxTheme.Color.healthy
      loginPill = AIUsageLayout.stack([dot, txt], vertical: false)
    } else {
      let txt = PaxText.label(
        interfaceCopy.text("profile_wb.official_vault_hint"),
        font: PaxTheme.Typography.caption(), secondary: true, wrapping: false)
      loginPill = txt
    }
    views.append(
      buildSectionHeader(
        symbol: "person.crop.circle.badge.checkmark",
        tint: PaxTheme.Color.healthy,
        title: interfaceCopy.text("profile_wb.official_account"),
        badgeText: client.rawValue,
        badgeTone: .success,
        trailing: loginPill))

    if officials.isEmpty {
      let emptyTitle = interfaceCopy.text(
        hasLocalOfficial ? "profile_wb.official_empty_detected" : "profile_wb.official_empty_title",
        ["client": client.rawValue])
      let emptySub = interfaceCopy.text("profile_wb.official_empty_desc")
      let ctaKey =
        hasLocalOfficial ? "profile_wb.official_capture_cta" : "profile_wb.official_login_cta"
      let card = AIProfileDashedGuideCard(
        symbol: "person.crop.circle.badge.plus",
        accent: PaxTheme.Color.healthy,
        title: emptyTitle,
        subtitle: emptySub,
        actionTitle: interfaceCopy.text(ctaKey),
        enabled: writable
      ) { [weak self] in
        self?.handleAddOfficial()
      }
      views.append(card)
    } else {
      for p in officials {
        views.append(
          schemeBProfileRow(p, client: client, active: activeID == p.id, enabled: writable))
      }
    }

    // 3. Third-party API section with semantic blue accent hierarchy.
    views.append(
      buildSectionHeader(
        symbol: "network",
        tint: PaxTheme.Color.accent,
        title: interfaceCopy.text("profile_wb.third_party_api"),
        badgeText: interfaceCopy.text("profile_wb.shared_badge"),
        badgeTone: .neutral))
    if apis.isEmpty {
      let card = AIProfileDashedGuideCard(
        symbol: "plus.circle",
        accent: PaxTheme.Color.accent,
        title: interfaceCopy.text("profile_wb.api_empty_title"),
        subtitle: interfaceCopy.text("profile_wb.api_empty"),
        actionTitle: interfaceCopy.text("profile_wb.add_api"),
        enabled: writable
      ) { [weak self] in
        self?.handleAddAPI()
      }
      views.append(card)
    } else {
      for p in apis {
        views.append(
          schemeBProfileRow(p, client: client, active: activeID == p.id, enabled: writable))
      }
    }
    return views
  }

  private func schemeBProfileRow(
    _ p: AIProfile, client: AIClient, active: Bool, enabled: Bool
  ) -> NSView {
    let row = AIProfileSelectableCard(
      selected: active, enabled: enabled,
      cornerRadius: PaxTheme.Radius.control + 2,
      padding: NSEdgeInsets(top: 11, left: 14, bottom: 11, right: 14),
      accessibilityLabel: "\(p.name) · \(p.endpoint)")
    row.contextMenuProvider = { [weak self] in self?.profileMenu(p) }
    row.onClick = { [weak self] in
      guard let self else { return }
      if active {
        self.presentProfileDrawer(p)
      } else {
        self.switchProfileDirectly(p, to: client)
      }
    }

    let radio = AIProfileRadioIndicator(active: active, enabled: enabled)
    let nameLabel = PaxText.label(
      p.name, font: PaxTheme.Typography.label(size: 13.5, weight: .semibold), wrapping: false)
    nameLabel.textColor = PaxTheme.Color.text
    nameLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    var titleItems: [NSView] = [nameLabel]
    if p.kind == "native" {
      let offBadge = PaxToneBadge(interfaceCopy.text("profile_wb.official_badge"), tone: .success)
      offBadge.compact = true
      titleItems.append(offBadge)
    } else {
      let rateBadge = PaxToneBadge(AIUsageFormatting.multiplier(p.multiplier), tone: .neutral)
      rateBadge.compact = true
      titleItems.append(rateBadge)
    }
    if p.kind != "native" && !p.hasKey {
      let warnBadge = PaxToneBadge(interfaceCopy.text("profile_wb.missing_key"), tone: .warning)
      warnBadge.compact = true
      titleItems.append(warnBadge)
    }
    if p.kind != "native" && Self.isLikelyProtocolMismatch(endpoint: p.endpoint, for: client) {
      let protoBadge = PaxToneBadge(
        interfaceCopy.text("profile_wb.protocol_mismatch"), tone: .warning)
      protoBadge.compact = true
      titleItems.append(protoBadge)
    }
    let titleRow = AIUsageLayout.stack(titleItems, vertical: false)
    titleRow.spacing = PaxTheme.Spacing.tight

    let subText =
      p.kind == "native"
      ? interfaceCopy.text("profile_wb.official_native_sub")
      : (p.endpoint.isEmpty ? interfaceCopy.text("profile_wb.third_party_api") : p.endpoint)
    let subLabel = PaxText.label(subText, font: PaxTheme.Typography.caption(), secondary: true)
    if p.kind == "native" { subLabel.textColor = PaxTheme.Color.healthy.withAlphaComponent(0.85) }
    subLabel.lineBreakMode = .byTruncatingMiddle

    let info = NSStackView(views: [titleRow, subLabel])
    info.orientation = .vertical
    info.alignment = .leading
    info.spacing = 2

    let isSwitching = switchingProfileID == p.id
    let summary = store.usageSummary(profile: p.id, lifetime: true)
    let hintText =
      isSwitching
      ? interfaceCopy.text("profile_wb.switching")
      : (summary.count > 0
        ? "\(AIUsageFormatting.tokens(summary.tokens)) · \(summary.costLabel)"
        : interfaceCopy.text("profile_wb.unused"))
    let hintLabel = PaxText.label(
      hintText, font: PaxTheme.Typography.time, secondary: !isSwitching, wrapping: false)
    if isSwitching { hintLabel.textColor = PaxTheme.Color.accent }
    hintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let detailBtn = actions.button(interfaceCopy.text("profile_wb.details")) { [weak self] in
      self?.presentProfileDrawer(p)
    }
    detailBtn.compactStyle = .text
    detailBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

    let deleteBtn = AIProfileCircleIconButton(
      symbol: "trash", tooltip: interfaceCopy.text("profile_wb.delete_profile")
    ) { [weak self] _ in
      self?.requestDeleteProfile(p)
    }

    var rowItems: [NSView] = [radio, info, makeSpacer(), hintLabel]
    if active {
      let activePill = PaxToneBadge(
        interfaceCopy.text("profile_wb.active_badge"),
        tone: p.kind == "native" ? .success : .neutral)
      activePill.compact = true
      rowItems.append(activePill)
    } else {
      let switchBtn = actions.button(
        interfaceCopy.text("profile_wb.switch_action"),
        enabled: enabled && switchingProfileID == nil
      ) { [weak self] in
        self?.switchProfileDirectly(p, to: client)
      }
      switchBtn.capsule = false
      switchBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
      rowItems.append(switchBtn)
    }
    rowItems.append(detailBtn)
    rowItems.append(deleteBtn)

    let line = AIUsageLayout.stack(rowItems, vertical: false)
    line.spacing = 8
    row.setContent([line])
    return row
  }

  @objc private func handleAddOfficial() {
    presentProfileDrawer(nil, newNativeCLI: selectedProfileClient)
  }

  @objc private func handleAddAPI() { presentProfileDrawer(nil) }

  private func schemeBNoneRow(client: AIClient, active: Bool, enabled: Bool) -> NSView {
    let row = AIProfileSelectableCard(
      selected: active, enabled: enabled,
      cornerRadius: PaxTheme.Radius.control + 2,
      padding: NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14),
      accessibilityLabel: interfaceCopy.text("profile_wb.none_title"))
    row.onClick = { [weak self] in
      guard let self, !active else { return }
      self.restoreNativeProfile(for: client)
    }
    let radio = AIProfileRadioIndicator(active: active, enabled: enabled)
    let nameLabel = PaxText.label(
      interfaceCopy.text("profile_wb.none_title"),
      font: PaxTheme.Typography.label(size: 13.5, weight: .semibold), wrapping: false)
    nameLabel.textColor = PaxTheme.Color.text
    let subLabel = PaxText.label(
      interfaceCopy.text("profile_wb.none_subtitle"),
      font: PaxTheme.Typography.caption(), secondary: true)
    let info = NSStackView(views: [nameLabel, subLabel])
    info.orientation = .vertical
    info.alignment = .leading
    info.spacing = 2

    let stateText =
      switchingProfileID == "__native__" || switchingProfileID == "__clear__"
      ? interfaceCopy.text("profile_wb.switching")
      : interfaceCopy.text(active ? "profile_wb.none_active" : "profile_wb.none_action")
    let stateLabel = PaxText.label(
      stateText, font: PaxTheme.Typography.caption(), secondary: false, wrapping: false)
    stateLabel.textColor =
      (active || switchingProfileID == "__native__" || switchingProfileID == "__clear__")
      ? PaxTheme.Color.accent : PaxTheme.Color.healthy
    stateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let clearBtn = actions.button(
      interfaceCopy.text("profile_wb.clear_local_action"),
      enabled: enabled && switchingProfileID == nil
    ) { [weak self] in
      self?.confirmAndClearLocalConfig(for: client)
    }
    clearBtn.compactStyle = .text
    clearBtn.contentTintColor = PaxTheme.Color.error
    clearBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

    let line = AIUsageLayout.stack(
      [radio, info, makeSpacer(), stateLabel, clearBtn], vertical: false)
    line.spacing = 12
    row.setContent([line])
    return row
  }
}
