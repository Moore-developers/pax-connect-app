import AppKit
import PaxCore
import PaxUI

extension RouteChainController {
  func render() {
    let front = resolvedFront()
    let final = resolvedFinal()
    let frontInfo = front.map { store.info($0.id, context: interfaceCopy.context) }
    let finalInfo = final.map { store.info($0.id, context: interfaceCopy.context) }
    let preflight = RouteChainPreflight.evaluate(
      front: front, frontInfo: frontInfo, final: final, finalInfo: finalInfo, isEnglish: isEnglish)

    let dirty = isDirty()
    let frontChanged = isEditMode && frontID != origFrontID
    let finalChanged = isEditMode && finalID != origFinalID
    let hopsChanged = frontChanged || finalChanged

    renderHeaderStatus(preflight: preflight, dirty: dirty)
    renderSelectors(
      front: front, frontInfo: frontInfo, final: final, finalInfo: finalInfo,
      preflight: preflight, frontChanged: frontChanged, finalChanged: finalChanged)
    renderTopology(
      front: front, frontInfo: frontInfo, final: final, finalInfo: finalInfo,
      preflight: preflight, frontChanged: frontChanged, finalChanged: finalChanged,
      hopsChanged: hopsChanged)
    renderNameAndFooter(preflight: preflight, dirty: dirty, hopsChanged: hopsChanged)

    frontButton.isPopoverOpen = activePopoverSlot == "front"
    finalButton.isPopoverOpen = activePopoverSlot == "final"
    pane.invalidateContentSize()
  }

  private func renderHeaderStatus(preflight: RouteChainPreflight, dirty: Bool) {
    for v in statusPillsRow.arrangedSubviews {
      statusPillsRow.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    if isEditMode && isCurrentRoute {
      statusPillsRow.addArrangedSubview(
        RouteChainPill(
          isEnglish ? "✓ Active" : "✓ 当前使用中",
          textColor: RouteChainPalette.blue, fillColor: RouteChainPalette.blueSoft))
    }
    if isEditMode && preflight.missingFront {
      statusPillsRow.addArrangedSubview(
        RouteChainPill(
          isEnglish ? "Relay Missing" : "前置已失效",
          textColor: RouteChainPalette.amber, fillColor: RouteChainPalette.amberSoft))
    } else if isEditMode && dirty {
      statusPillsRow.addArrangedSubview(
        RouteChainPill(
          isEnglish ? "Unsaved" : "未保存",
          textColor: RouteChainPalette.amber, fillColor: RouteChainPalette.amberSoft))
    }

    brokenBanner.isHidden = !(isEditMode && preflight.missingFront)
    if !brokenBanner.isHidden {
      brokenBanner.apply(
        message: isEnglish
          ? "! Original front relay is unavailable. Select a replacement relay to restore this chain."
          : "! 原前置中转已不可用，请重新选择前置中转以恢复此链式线路。",
        buttonTitle: isEnglish ? "Pick Relay" : "立即选择前置")
    }
  }

  private func renderSelectors(
    front: NodeProfile?, frontInfo: RouteWorkbenchStore.Presentation?,
    final: NodeProfile?, finalInfo: RouteWorkbenchStore.Presentation?,
    preflight: RouteChainPreflight, frontChanged: Bool, finalChanged: Bool
  ) {
    if isEditMode && preflight.missingFront {
      frontDiffPill.isHidden = false
      frontDiffPill.update(
        isEnglish ? "Missing" : "失效",
        textColor: RouteChainPalette.amber, fillColor: RouteChainPalette.amberSoft)
    } else if frontChanged {
      frontDiffPill.isHidden = false
      frontDiffPill.update(
        isEnglish ? "Edited" : "已改",
        textColor: RouteChainPalette.blue, fillColor: RouteChainPalette.blueSoft)
    } else {
      frontDiffPill.isHidden = true
    }

    if finalChanged {
      finalDiffPill.isHidden = false
      finalDiffPill.update(
        isEnglish ? "Edited" : "已改",
        textColor: RouteChainPalette.purple, fillColor: RouteChainPalette.purpleSoft)
    } else {
      finalDiffPill.isHidden = true
    }

    if let front, !preflight.missingFront {
      let liveMS = frontInfo?.latency.historical == true ? nil : frontInfo?.latency.value
      let trailing = liveMS.map { "\(Int($0.rounded())) ms" } ?? (isEnglish ? "Untested" : "未测速")
      frontButton.apply(
        leading: .dot(RouteChainPreflight.rttColor(ms: liveMS)),
        title: front.name, showCF: frontInfo?.cfIP != nil, trailing: trailing, invalid: false)
    } else {
      frontButton.apply(
        leading: .pill(
          isEnglish ? "! Missing" : "! 失效", RouteChainPalette.amber, RouteChainPalette.amberSoft),
        title: isEnglish ? "Original front relay removed" : "原前置中转已移除",
        titleColor: RouteChainPalette.amber,
        trailing: isEnglish ? "Replace" : "点击替换",
        trailingColor: RouteChainPalette.amber, invalid: true)
    }

    if let final, !preflight.missingFinal {
      let region =
        finalInfo.map {
          RouteChainPreflight.regionSummary(for: final, info: $0, context: interfaceCopy.context)
        } ?? ""
      finalButton.apply(
        leading: .pill(
          ProxyRoutePresentation.protocolLabel(final),
          RouteChainPalette.chipText, RouteChainPalette.chipBg),
        title: final.name, trailing: region, invalid: false)
    } else {
      finalButton.apply(
        leading: .pill(
          isEnglish ? "! Missing" : "! 失效", RouteChainPalette.amber, RouteChainPalette.amberSoft),
        title: isEnglish ? "Final exit unavailable" : "最终出口已失效",
        titleColor: RouteChainPalette.amber,
        trailing: isEnglish ? "Select" : "点击选择",
        trailingColor: RouteChainPalette.amber, invalid: true)
    }

    let canSwap = !preflight.missingFront && !preflight.missingFinal
    swapButton.isEnabled = canSwap
    swapButton.alphaValue = canSwap ? 1.0 : 0.36
  }

  private func renderTopology(
    front: NodeProfile?, frontInfo: RouteWorkbenchStore.Presentation?,
    final: NodeProfile?, finalInfo: RouteWorkbenchStore.Presentation?,
    preflight: RouteChainPreflight, frontChanged: Bool, finalChanged: Bool, hopsChanged: Bool
  ) {
    let localStatus: String = {
      guard store.isRunning else { return isEnglish ? "Proxy Off" : "代理未开启" }
      if let ip = store.routes?.physicalEgress?.ipv4, !ip.isEmpty { return ip }
      return isEnglish ? "Protected" : "已保护"
    }()

    let frontMS = frontInfo?.latency.historical == true ? nil : frontInfo?.latency.value
    let frontProbing = front.map { store.isChecking($0.id) } ?? false
    let frontStatusText: String = {
      if preflight.missingFront { return isEnglish ? "Select new relay" : "请重新选择前置" }
      if frontProbing { return isEnglish ? "Probing…" : "探测中…" }
      if let ms = frontMS {
        return isEnglish ? "\(Int(ms.rounded())) ms · Direct" : "\(Int(ms.rounded())) ms · 直连"
      }
      return isEnglish ? "Untested" : "待测速"
    }()

    let chainInfo = editingRouteID.map { store.info($0, context: interfaceCopy.context) }
    let chainMS = chainInfo?.latency.historical == true ? nil : chainInfo?.latency.value
    let chainProbing = editingRouteID.map { store.isChecking($0) } ?? false

    let (finalStatusText, finalStatusColor): (String, NSColor) = {
      if chainProbing { return (isEnglish ? "Probing chain…" : "两跳实测中…", RouteChainPalette.purple) }
      if preflight.blocked {
        return preflight.missingFront
          ? (isEnglish ? "Awaiting relay fix" : "等待修复前置", RouteChainPalette.amber)
          : (isEnglish ? "Incompatible" : "协议不兼容", RouteChainPalette.red)
      }
      if isEditMode && !hopsChanged, let ms = chainMS {
        return (
          isEnglish ? "\(Int(ms.rounded())) ms · Verified" : "\(Int(ms.rounded())) ms · 已实测",
          RouteChainPalette.green
        )
      }
      if isEditMode && hopsChanged {
        return (isEnglish ? "Re-probe after save" : "变更待实测", RouteChainPalette.amber)
      }
      return (isEnglish ? "Probes on create" : "待链上实测", RouteChainPalette.textTertiary)
    }()

    let exitSuffix: String = {
      guard isEditMode && !hopsChanged && !preflight.missingFront,
        let ip = chainInfo?.exitIP, !ip.isEmpty
      else { return "" }
      return isEnglish ? " · Exit \(ip)" : " · 出口 \(ip)"
    }()

    let probeTitle: String = {
      if chainProbing || frontProbing { return isEnglish ? "Probing…" : "探测中…" }
      if isEditMode && !hopsChanged { return isEnglish ? "Probe Chain" : "检测连通性" }
      return isEnglish ? "Probe Relay" : "检测前置"
    }()
    let probeTargetID = (isEditMode && !hopsChanged) ? editingRouteID : front?.id
    let canProbe =
      !preflight.blocked && !chainProbing && !frontProbing
      && probeTargetID.map { store.canTest($0) } == true

    topologyView.apply(
      .init(
        localSubtitle: isEnglish ? "Local Entry" : "本机入口",
        localStatus: localStatus,
        frontTitle: front?.name ?? (isEnglish ? "Removed Relay" : "前置已移除"),
        frontBadge: frontChanged
          ? (isEnglish ? "New" : "新前置")
          : preflight.missingFront
            ? (isEnglish ? "Removed" : "已移除")
            : (frontInfo?.cfIP != nil
              ? "CF" : front.map { ProxyRoutePresentation.protocolLabel($0) } ?? ""),
        frontBadgeSolid: frontChanged,
        frontProto: front.map { RouteChainPreflight.stackSummary(for: $0) }
          ?? (isEnglish ? "Removed by source" : "订阅刷新已移除"),
        frontStatus: frontStatusText,
        frontChanged: frontChanged, frontMissing: preflight.missingFront,
        frontProbing: frontProbing,
        finalTitle: final?.name ?? (isEnglish ? "Final Exit" : "最终出口"),
        finalBadge: finalChanged
          ? (isEnglish ? "New" : "新出口")
          : (final.map { ProxyRoutePresentation.protocolLabel($0) } ?? ""),
        finalBadgeSolid: finalChanged,
        finalMeta: final.flatMap { f in
          finalInfo.map {
            RouteChainPreflight.regionSummary(for: f, info: $0, context: interfaceCopy.context)
          }
        } ?? "—",
        finalStatus: finalStatusText, finalStatusColor: finalStatusColor,
        finalChanged: finalChanged, finalProbing: chainProbing,
        preflight: preflight, exitIPSuffix: exitSuffix,
        probeButtonTitle: probeTitle, probeButtonEnabled: canProbe))
  }

  private func renderNameAndFooter(
    preflight: RouteChainPreflight, dirty: Bool, hopsChanged: Bool
  ) {
    let suggested = suggestedName()
    if !isEditMode && !userEditedNameInCreate { nameValue = suggested }
    if nameField.stringValue != nameValue { nameField.stringValue = nameValue }
    nameField.placeholderString = suggested

    syncNameButton.isHidden =
      !(isEditMode && hopsChanged && !preflight.missingFront
      && !suggested.isEmpty
      && nameValue.trimmingCharacters(in: .whitespacesAndNewlines) != suggested)
    resetNameButton.isHidden = !(!isEditMode && userEditedNameInCreate)

    footerDivider.layer?.backgroundColor = RouteChainPalette.divider.cgColor
    if isEditMode {
      if preflight.missingFront {
        editStatusDot.isHidden = true
        editStatusLabel.stringValue =
          isEnglish ? "Select a new front relay to restore" : "修复前置后保存即可恢复可用状态"
        editStatusLabel.textColor = RouteChainPalette.amber
      } else if !dirty {
        editStatusDot.isHidden = true
        editStatusLabel.stringValue =
          isEnglish ? "No unsaved changes" : "当前无未保存改动 · 调整前后跳或名称即可修改"
        editStatusLabel.textColor = RouteChainPalette.textTertiary
      } else if isCurrentRoute {
        editStatusDot.isHidden = false
        editStatusLabel.stringValue =
          isEnglish ? "Active route · saves with live switch" : "当前使用中，保存后将热切换生效"
        editStatusLabel.textColor = RouteChainPalette.blue
      } else {
        editStatusDot.isHidden = true
        editStatusLabel.stringValue =
          isEnglish ? "Updates chain without switching route" : "保存将更新组合配置，不切换当前线路"
        editStatusLabel.textColor = RouteChainPalette.textSecondary
      }
      revertButton.isHidden = !dirty || saving
    }

    let primaryDisabled = saving || preflight.blocked || (isEditMode && !dirty)
    primaryButton.isEnabled = !primaryDisabled
    primaryButton.alphaValue = primaryDisabled ? 0.55 : 1.0
    primaryButton.isLoading = saving
    let origFrontUnavailable =
      origFrontID.flatMap({ store.node($0) }).map({ $0.hidden || $0.sourceRemoved }) ?? true
    if !isEditMode {
      primaryButton.title =
        activateImmediately && store.canSelectRoute
        ? (isEnglish ? "Create & Use" : "创建并启用")
        : (isEnglish ? "Create Route" : "创建线路")
    } else if origFrontUnavailable && !preflight.missingFront {
      primaryButton.title = isEnglish ? "Save & Restore" : "保存并恢复"
    } else if isCurrentRoute && dirty {
      primaryButton.title = isEnglish ? "Save & Switch" : "保存并热切换"
    } else {
      primaryButton.title = isEnglish ? "Save Changes" : "保存修改"
    }
  }

  func openPicker(for slot: String) {
    if activePopoverSlot == slot {
      activePopover?.performClose(nil)
      return
    }
    activePopover?.performClose(nil)

    let isFront = slot == "front"
    let anchor = isFront ? frontButton : finalButton
    let otherID = isFront ? finalID : frontID
    let selectedID = isFront ? frontID : finalID
    let originalID = isEditMode ? (isFront ? origFrontID : origFinalID) : nil
    let currentFinal = resolvedFinal()

    let options: [RouteChainPickerPopoverController.Option] = allNormalNodes().map { node in
      let info = store.info(node.id, context: interfaceCopy.context)
      let liveMS = info.latency.historical ? nil : info.latency.value
      let sameAsOther = node.id == otherID
      let udpIncompatible =
        isFront && currentFinal?.transport == "quic"
        && !RouteChainPreflight.canCarryQUIC(node)
      let reason: String? =
        sameAsOther
        ? (isFront
          ? (isEnglish ? "Final Exit" : "已是最终出口")
          : (isEnglish ? "Front Relay" : "已是前置中转"))
        : (udpIncompatible ? (isEnglish ? "No UDP" : "不支持 UDP") : nil)
      let stack = RouteChainPreflight.stackSummary(for: node)
      let region = RouteChainPreflight.regionSummary(
        for: node, info: info, context: interfaceCopy.context)
      return .init(
        node: node,
        subtitle: "\(ProxyRoutePresentation.protocolLabel(node)) · \(stack) · \(region)",
        rttMS: liveMS, showCF: info.cfIP != nil, isOriginal: node.id == originalID,
        isSelected: node.id == selectedID, disabledReason: reason, isErrorReason: udpIncompatible)
    }

    let picker = RouteChainPickerPopoverController(
      options: options, width: anchor.bounds.width, isEnglish: isEnglish
    ) { [weak self] chosen in
      guard let self else { return }
      if isFront {
        self.frontID = chosen.id
        self.frozenFront = chosen
      } else {
        self.finalID = chosen.id
        self.frozenFinal = chosen
      }
      self.inlineErrorLabel.isHidden = true
      let pop = self.activePopover
      self.activePopover = nil
      self.activePopoverSlot = nil
      pop?.close()
      self.render()
    }

    let popover = NSPopover()
    popover.behavior = .transient
    popover.applyMotionPreference()
    popover.contentViewController = picker
    popover.delegate = self
    activePopover = popover
    activePopoverSlot = slot
    render()
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
  }

  func submitChain() {
    guard !saving, let front = resolvedFront(), let final = resolvedFinal() else { return }
    let resolvedName =
      nameValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? suggestedName() : nameValue.trimmingCharacters(in: .whitespacesAndNewlines)

    switch mode {
    case .create(_, let onCreated):
      let shouldActivate = activateImmediately && store.canSelectRoute
      if store.isLive {
        saving = true
        inlineErrorLabel.isHidden = true
        render()
        Task { [weak self] in
          guard let self else { return }
          do {
            let id = try await self.store.createChainLive(
              front: front.id, final: final.id, name: resolvedName,
              frozenFront: self.frozenFront ?? front, frozenFinal: self.frozenFinal ?? final)
            self.close()
            onCreated(id, shouldActivate)
          } catch {
            self.saving = false
            self.render()
            self.showError(error)
          }
        }
        return
      }
      do {
        let id = try store.createChain(front: front.id, final: final.id, name: resolvedName)
        close()
        onCreated(id, shouldActivate)
      } catch { showError(error) }

    case .edit(let routeID, let onSaved):
      guard isDirty() else { return }
      if store.isLive {
        saving = true
        inlineErrorLabel.isHidden = true
        render()
        Task { [weak self] in
          guard let self else { return }
          do {
            try await self.store.updateChainLive(
              id: routeID, front: front.id, final: final.id, name: resolvedName,
              revision: self.origRevision,
              frozenFront: self.frozenFront ?? front, frozenFinal: self.frozenFinal ?? final)
            self.close()
            onSaved()
          } catch {
            self.saving = false
            self.render()
            self.showError(error)
          }
        }
        return
      }
      do {
        try store.updateChain(id: routeID, front: front.id, final: final.id, name: resolvedName)
        close()
        onSaved()
      } catch { showError(error) }
    }
  }

  #if DEBUG
    func selectFrontForDemoCapture(_ id: String) {
      frontID = id
      frozenFront = store.node(id)
      render()
    }
    func debugSetFinal(_ id: String) {
      finalID = id
      frozenFinal = store.node(id)
      render()
    }
    func debugSetName(_ text: String) {
      nameField.stringValue = text
      controlTextDidChange(
        Notification(name: NSControl.textDidChangeNotification, object: nameField))
    }
    func debugTapSwap() { swapButton.performClick(nil) }
    func debugTapSyncName() { syncNameButton.performClick(nil) }
    func debugTapResetName() { resetNameButton.performClick(nil) }
    func debugTapRevert() { revertButton.performClick(nil) }
    func debugTapPrimary() { primaryButton.performClick(nil) }
    func debugToggleActivate() { activateCheckbox.performClick(nil) }
    func debugTapProbe() { topologyView.onProbe?() }
  #endif
}
