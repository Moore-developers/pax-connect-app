#if DEBUG
  import AppKit
  import PaxCore
  import PaxUI

  @MainActor
  extension WorkbenchShellViewController {
    func captureChainModalSequences(
      win: NSWindow, rootView: NSView, routesVC: RouteWorkbenchViewController, to dir: URL,
      isEnglish: Bool
    ) async {
      let modal = RouteChainController(store: routesVC.store, finalID: "hk") { _, _ in }
      routesVC.presentRouteModal(modal)
      win.layoutIfNeeded()
      try? await Task.sleep(for: .milliseconds(350))
      self.tooltip.close()
      rootView.layoutSubtreeIfNeeded()
      captureWindowSnapshot(
        win: win, rootView: rootView,
        to: dir.appendingPathComponent("connections-chain-modal.png"))

      if ProcessInfo.processInfo.environment["PAX_VERIFY_CHAIN_UI"] == "1" {
        await runChainModalItemByItemVerification(
          win: win, rootView: rootView, routesVC: routesVC, createModal: modal, to: dir)
        return
      }

      routesVC.dismiss(modal)
      try? await Task.sleep(for: .milliseconds(300))

      let chainName = isEnglish ? "HK · 2-Hop Clean Exit" : "香港 · 两跳纯净落地"
      let createdID = routesVC.store.createDemoShowcaseChain(
        front: "vmess-primary", final: "hk", name: chainName)
      win.layoutIfNeeded()
      try? await Task.sleep(for: .milliseconds(350))
      self.tooltip.close()
      rootView.layoutSubtreeIfNeeded()
      captureWindowSnapshot(
        win: win, rootView: rootView,
        to: dir.appendingPathComponent("connections-chain-after.png"))

      if let createdID {
        let edit = RouteChainController(store: routesVC.store, editingID: createdID) {}
        routesVC.presentRouteModal(edit)
        win.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(350))
        self.tooltip.close()
        rootView.layoutSubtreeIfNeeded()
        captureWindowSnapshot(
          win: win, rootView: rootView,
          to: dir.appendingPathComponent("connections-chain-edit-modal.png"))

        edit.selectFrontForDemoCapture("vless-fast")
        win.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        self.tooltip.close()
        rootView.layoutSubtreeIfNeeded()
        captureWindowSnapshot(
          win: win, rootView: rootView,
          to: dir.appendingPathComponent("connections-chain-edit-dirty-modal.png"))
        routesVC.dismiss(edit)
        try? await Task.sleep(for: .milliseconds(250))
      }
    }

    private func runChainModalItemByItemVerification(
      win: NSWindow, rootView: NSView, routesVC: RouteWorkbenchViewController,
      createModal: RouteChainController, to dir: URL
    ) async {
      var results: [(String, Bool, String)] = []
      func check(_ name: String, _ cond: Bool, _ detail: String) {
        results.append((name, cond, detail))
      }

      // 1. Create modal default state
      let initialFront = createModal.frontID ?? ""
      let initialFinal = createModal.finalID ?? ""
      check(
        "1. Create default state",
        !initialFront.isEmpty && initialFinal == "hk" && createModal.activateImmediately
          && createModal.primaryButton.isEnabled && createModal.primaryButton.title == "创建并启用"
          && createModal.resetNameButton.isHidden,
        "front=\(initialFront), final=\(initialFinal), primary=\(createModal.primaryButton.title)")

      // 2. Searchable Front Popover open, search, empty state, disabled same-node, pick
      createModal.frontButton.onTap?()
      try? await Task.sleep(for: .milliseconds(250))
      let frontPopShown = createModal.activePopover?.isShown == true
      let picker =
        createModal.activePopover?.contentViewController as? RouteChainPickerPopoverController
      let allCount = picker?.debugVisibleRowIDs.count ?? 0
      captureWindowSnapshot(
        win: win, rootView: rootView, to: dir.appendingPathComponent("verify-picker-popover.png"))
      let tappedSameFinal = picker?.debugTapOption(id: "hk") ?? true
      picker?.debugApplySearch("CF中转")
      let filteredIDs = picker?.debugVisibleRowIDs ?? []
      picker?.debugApplySearch("zzz-no-match-999")
      let emptyShown = picker?.debugIsEmptyShown == true
      picker?.debugApplySearch("")
      let pickedCF = picker?.debugTapOption(id: "vmess-primary") ?? false
      try? await Task.sleep(for: .milliseconds(200))
      check(
        "2. Searchable Front Popover",
        frontPopShown && allCount >= 5 && !tappedSameFinal && !filteredIDs.isEmpty && emptyShown
          && pickedCF && createModal.frontID == "vmess-primary" && createModal.activePopover == nil,
        "shown=\(frontPopShown), all=\(allCount), blockedSame=\(!tappedSameFinal), filtered=\(filteredIDs.count), empty=\(emptyShown), picked=\(createModal.frontID ?? "nil")"
      )

      // 3. Swap front <-> final
      let beforeSwap = (createModal.frontID, createModal.finalID)
      createModal.debugTapSwap()
      let afterSwap = (createModal.frontID, createModal.finalID)
      createModal.debugTapSwap()
      check(
        "3. Swap front <-> final",
        beforeSwap.0 == afterSwap.1 && beforeSwap.1 == afterSwap.0
          && createModal.frontID == beforeSwap.0,
        "before=\(beforeSwap), after=\(afterSwap)")

      // 4. QUIC / UDP red block & recovery with SS front
      createModal.debugSetFinal("hy2")
      createModal.selectFrontForDemoCapture("vless-fast")
      win.layoutIfNeeded()
      try? await Task.sleep(for: .milliseconds(200))
      rootView.layoutSubtreeIfNeeded()
      captureWindowSnapshot(
        win: win, rootView: rootView, to: dir.appendingPathComponent("verify-udp-blocked.png"))
      let udpBlockedDisabled = !createModal.primaryButton.isEnabled
      createModal.selectFrontForDemoCapture("ss")
      let udpRecoveredEnabled = createModal.primaryButton.isEnabled
      check(
        "4. QUIC/UDP red block & SS recovery",
        udpBlockedDisabled && udpRecoveredEnabled,
        "vless->hy2 disabled=\(udpBlockedDisabled), ss->hy2 enabled=\(udpRecoveredEnabled)")

      // 5. All 6 preflight states via RouteChainPreflight.evaluate
      let sockNode = NodeProfile(
        id: "sock1", name: "香港住宅", protocolName: "socks", server: "203.186.42.19", port: 1080,
        group: "", transport: "tcp", security: "none")
      let reality1 = NodeProfile(
        id: "r1", name: "洛杉矶 Reality", protocolName: "vless", server: "1.1.1.1", port: 443,
        group: "", transport: "tcp", security: "reality")
      let reality2 = NodeProfile(
        id: "r2", name: "日本 Reality", protocolName: "vless", server: "2.2.2.2", port: 443,
        group: "", transport: "tcp", security: "reality")
      let ws1 = NodeProfile(
        id: "w1", name: "香港 WS", protocolName: "vmess", server: "3.3.3.3", port: 443,
        group: "", transport: "ws", security: "tls")
      let ws2 = NodeProfile(
        id: "w2", name: "日本 WS", protocolName: "trojan", server: "4.4.4.4", port: 443,
        group: "", transport: "ws", security: "tls")
      let hy2Node = NodeProfile(
        id: "h2", name: "美国 Hy2", protocolName: "hysteria2", server: "5.5.5.5", port: 443,
        group: "", transport: "quic", security: "tls")
      let p1 = RouteChainPreflight.evaluate(
        front: reality1, frontInfo: nil, final: sockNode, finalInfo: nil, isEnglish: false)
      var cfInfo = RouteWorkbenchStore.Presentation()
      cfInfo.cfIP = "172.64.79.122"
      let p2 = RouteChainPreflight.evaluate(
        front: ws1, frontInfo: cfInfo, final: sockNode, finalInfo: nil, isEnglish: false)
      let p3 = RouteChainPreflight.evaluate(
        front: ws1, frontInfo: nil, final: ws2, finalInfo: nil, isEnglish: false)
      let p4 = RouteChainPreflight.evaluate(
        front: reality1, frontInfo: nil, final: reality2, finalInfo: nil, isEnglish: false)
      let p5 = RouteChainPreflight.evaluate(
        front: reality1, frontInfo: nil, final: hy2Node, finalInfo: nil, isEnglish: false)
      let p6 = RouteChainPreflight.evaluate(
        front: nil, frontInfo: nil, final: sockNode, finalInfo: nil, isEnglish: false)
      check(
        "5. Preflight 6 states",
        p1.level == .ok && p1.text.contains("推荐组合") && p2.level == .ok && p2.text.contains("CF")
          && p3.level == .warn && p3.text.contains("TCP") && p4.level == .warn
          && p4.text.contains("Reality")
          && p5.level == .error && p5.blocked && p6.level == .error && p6.missingFront
          && p6.blocked,
        "enc->sock=\(p1.level), cf=\(p2.level), ws+ws=\(p3.level), real+real=\(p4.level), udpBlock=\(p5.blocked), missing=\(p6.missingFront)"
      )

      // 6. Custom name preservation + Reset button + Checkbox toggle
      createModal.selectFrontForDemoCapture("vmess-primary")
      createModal.debugSetFinal("hk")
      createModal.debugSetName("我的自定义测试链")
      let resetVisible = !createModal.resetNameButton.isHidden
      createModal.selectFrontForDemoCapture("vless-fast")
      let customKept = createModal.nameValue == "我的自定义测试链"
      createModal.debugTapResetName()
      let resetRestored =
        createModal.resetNameButton.isHidden && createModal.nameValue.contains("→")
      createModal.debugToggleActivate()
      let uncheckedTitle = createModal.primaryButton.title == "创建线路"
      createModal.debugToggleActivate()
      let recheckedTitle = createModal.primaryButton.title == "创建并启用"
      check(
        "6. Name edit/reset & activate toggle",
        resetVisible && customKept && resetRestored && uncheckedTitle && recheckedTitle,
        "resetVisible=\(resetVisible), customKept=\(customKept), restored=\(resetRestored), toggle=\(uncheckedTitle)/\(recheckedTitle)"
      )

      // 7. Create submit & real store persistence + probe action
      var createdCallbackID = ""
      var createdActivateFlag = false
      routesVC.dismiss(createModal)
      try? await Task.sleep(for: .milliseconds(250))

      let create2 = RouteChainController(store: routesVC.store, finalID: "hk") { id, act in
        createdCallbackID = id
        createdActivateFlag = act
      }
      routesVC.presentRouteModal(create2)
      win.layoutIfNeeded()
      create2.selectFrontForDemoCapture("vmess-primary")
      create2.debugSetName("验收链 · 初始名")
      create2.debugTapProbe()
      create2.debugTapPrimary()
      try? await Task.sleep(for: .milliseconds(300))
      let createdChain = routesVC.store.info(createdCallbackID).chain
      check(
        "7. Create submit + store persistence",
        !createdCallbackID.isEmpty && createdActivateFlag && createdChain?.front == "vmess-primary"
          && createdChain?.final == "hk"
          && routesVC.store.node(createdCallbackID)?.name == "验收链 · 初始名",
        "id=\(createdCallbackID), activate=\(createdActivateFlag), chain=\(String(describing: createdChain))"
      )

      // 8. Edit modal: clean -> modify front & final -> revert -> modify again + sync name -> save!
      let edit = RouteChainController(store: routesVC.store, editingID: createdCallbackID) {}
      routesVC.presentRouteModal(edit)
      win.layoutIfNeeded()
      let cleanStateOK =
        !edit.isDirty() && !edit.primaryButton.isEnabled && edit.revertButton.isHidden
      edit.selectFrontForDemoCapture("vless-fast")
      edit.debugSetFinal("jp")
      let dirtyStateOK =
        edit.isDirty() && edit.primaryButton.isEnabled && !edit.revertButton.isHidden
        && !edit.syncNameButton.isHidden && edit.nameValue == "验收链 · 初始名"
      edit.debugTapRevert()
      let revertOK =
        !edit.isDirty() && edit.frontID == "vmess-primary" && edit.finalID == "hk"
        && edit.nameValue == "验收链 · 初始名"
      edit.selectFrontForDemoCapture("ss")
      edit.debugSetFinal("jp")
      edit.debugTapSyncName()
      let syncedName = edit.nameValue
      edit.debugTapPrimary()
      try? await Task.sleep(for: .milliseconds(300))
      let updatedChain = routesVC.store.info(createdCallbackID).chain
      let updatedName = routesVC.store.node(createdCallbackID)?.name ?? ""
      check(
        "8. Edit dual-hop (front+final+name) + revert + syncName",
        cleanStateOK && dirtyStateOK && revertOK && updatedChain?.front == "ss"
          && updatedChain?.final == "jp" && updatedName == syncedName && syncedName.contains("→"),
        "clean=\(cleanStateOK), dirty=\(dirtyStateOK), revert=\(revertOK), saved=\(String(describing: updatedChain)) name=\(updatedName)"
      )

      // 9. Broken front recovery banner in Edit modal
      let brokenEdit = RouteChainController(store: routesVC.store, editingID: createdCallbackID) {}
      routesVC.presentRouteModal(brokenEdit)
      win.layoutIfNeeded()
      brokenEdit.origFrontID = "deleted-front-id"
      brokenEdit.frontID = "deleted-front-id"
      brokenEdit.render()
      win.layoutIfNeeded()
      try? await Task.sleep(for: .milliseconds(250))
      rootView.layoutSubtreeIfNeeded()
      captureWindowSnapshot(
        win: win, rootView: rootView, to: dir.appendingPathComponent("verify-broken-front.png"))
      let brokenBannerShown =
        !brokenEdit.brokenBanner.isHidden && !brokenEdit.primaryButton.isEnabled
      brokenEdit.selectFrontForDemoCapture("vless-fast")
      let restoreTitleOK =
        brokenEdit.primaryButton.isEnabled && brokenEdit.primaryButton.title == "保存并恢复"
      routesVC.dismiss(brokenEdit)
      try? await Task.sleep(for: .milliseconds(250))
      check(
        "9. Broken front alert & Save & Restore",
        brokenBannerShown && restoreTitleOK,
        "bannerShown=\(brokenBannerShown), restoreReady=\(restoreTitleOK)")

      // 10. Detail -> Config tab -> openChainEditor()
      let detail = RouteDetailController(
        store: routesVC.store, id: createdCallbackID, editing: true, tooltip: routesVC.tooltip)
      routesVC.presentRouteModal(detail)
      win.layoutIfNeeded()
      try? await Task.sleep(for: .milliseconds(200))
      detail.openChainEditor()
      try? await Task.sleep(for: .milliseconds(250))
      let detailOpenedChain =
        detail.presentedViewControllers?.contains(where: { $0 is RouteChainController }) == true
      if let presented = detail.presentedViewControllers?.first { detail.dismiss(presented) }
      routesVC.dismiss(detail)
      check(
        "10. Detail Config -> Edit Chained Proxy sheet",
        detailOpenedChain,
        "opened=\(detailOpenedChain)")

      let lines = results.map { "[\($0.1 ? "PASS" : "FAIL")] \($0.0) — \($0.2)" }
      let report = lines.joined(separator: "\n") + "\n"
      try? report.write(
        to: dir.appendingPathComponent("verify-report.txt"), atomically: true, encoding: .utf8)
    }
  }
#endif
