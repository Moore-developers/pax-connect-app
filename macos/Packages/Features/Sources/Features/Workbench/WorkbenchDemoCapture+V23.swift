#if DEBUG
  import AppKit
  import PaxCore
  import PaxUI

  @MainActor
  extension WorkbenchShellViewController {
    /// Captures v2.2/v2.3 showcase cards (`purity-passport.png` & `menubar-update.png`) using
    /// real AppKit views (`PaxDiagnosticShareCardView` & `MenuBarUpdatePopoverView`) at 2× Retina.
    func captureV23ExtraScreenshots(to dir: URL, isEnglish: Bool) async {
      let context = self.language?.context ?? .chinese
      capturePurityPassportDemo(
        to: dir.appendingPathComponent("purity-passport.png"), isEnglish: isEnglish)
      await captureMenuBarUpdateDemo(
        to: dir.appendingPathComponent("menubar-update.png"), context: context, isEnglish: isEnglish
      )
    }

    private func capturePurityPassportDemo(to url: URL, isEnglish: Bool) {
      let model = PaxDiagnosticShareCardModel(
        cardTitle: isEnglish ? "Network Purity Passport" : "网络纯净度护照",
        metaText: isEnglish
          ? "3 independent sources · Just now"
          : "3 个独立权威源核验 · 刚刚",
        score: 96,
        tierLabel: isEnglish ? "Clean ISP" : "纯净原生",
        riskCaption: isEnglish ? "Risk 4 · Very Low" : "风险 4 · 极低风险",
        displayIP: "203.0.***.8",
        redactionBadge: isEnglish ? "Redacted" : "已脱敏",
        locationASN: isEnglish
          ? "United States · Los Angeles · AS15169 Clean ISP"
          : "美国 · 洛杉矶 · AS15169 原生 ISP",
        verdictLine: isEnglish
          ? "Native ISP exit with zero blacklist hits, aligned Mac/browser egress, and active pf bypass guard."
          : "纯净原生出口，零黑名单命中，Mac 与浏览器出口一致，物理网卡防绕过已生效。",
        facts: isEnglish
          ? [
            .init(title: "IP Type", value: "ISP / Native", tone: .success),
            .init(title: "ASN Trust", value: "Clean Carrier", tone: .success),
            .init(title: "Blacklist", value: "0 / 12 Hits", tone: .success),
            .init(title: "Abuse Score", value: "0% Clean", tone: .success),
            .init(title: "Cloudflare", value: "LAX · Los Angeles", tone: .neutral),
            .init(title: "IPv6 Guard", value: "AAAA Blocked", tone: .success),
          ]
          : [
            .init(title: "IP 属性", value: "原生 ISP", tone: .success),
            .init(title: "ASN 信誉", value: "干净运营商", tone: .success),
            .init(title: "黑名单命中", value: "0 / 12 源", tone: .success),
            .init(title: "滥用评分", value: "0% 无风险", tone: .success),
            .init(title: "CF 边缘节点", value: "LAX · 洛杉矶", tone: .neutral),
            .init(title: "IPv6 防护", value: "AAAA 已拦截", tone: .success),
          ],
        splitExit: .init(
          title: isEnglish ? "Split-Exit Consistency" : "双出口一致性",
          badge: isEnglish ? "Aligned" : "完全一致",
          detail: isEnglish
            ? "Mac & default browser share the same Los Angeles exit"
            : "Mac 系统与默认浏览器共享同一洛杉矶出口",
          rows: [
            .init(name: "Mac TUN", status: "203.0.***.8", tone: .success),
            .init(
              name: isEnglish ? "Browser" : "默认浏览器",
              status: "203.0.***.8",
              tone: .success),
          ],
          tone: .success),
        leakGuard: .init(
          title: isEnglish ? "Leak & Bypass Guard" : "防漏与防绕过",
          badge: isEnglish ? "Protected" : "全面生效",
          detail: isEnglish
            ? "macOS pf physical-NIC guard + DoH + RFC 5389 STUN"
            : "macOS pf 物理网卡防绕过 + DoH + RFC 5389 STUN",
          rows: [
            .init(
              name: isEnglish ? "pf Bypass Guard" : "物理网卡防绕过",
              status: isEnglish ? "Active" : "已拦截",
              tone: .success),
            .init(
              name: "DNS / WebRTC",
              status: isEnglish ? "0 Leaks" : "零泄露",
              tone: .success),
          ],
          tone: .success),
        aiTitle: isEnglish ? "AI Platform Reachability" : "多 AI 平台连通性",
        aiItems: [
          .init(name: "Claude", badge: "200 · 142 ms", tone: .success),
          .init(name: "OpenAI", badge: "200 · 118 ms", tone: .success),
          .init(name: "Gemini", badge: "200 · 131 ms", tone: .success),
          .init(name: "GitHub", badge: "200 · 94 ms", tone: .success),
        ],
        billTitle: isEnglish ? "White-Box Score Breakdown" : "白盒评分明细",
        billItems: isEnglish
          ? [
            .init(title: "Base purity score", deltaText: "100", capBadge: nil, tone: .neutral),
            .init(
              title: "Minor datacenter neighbor range", deltaText: "-4", capBadge: nil,
              tone: .neutral),
            .init(
              title: "Final Purity Passport Score", deltaText: "96 / 100", capBadge: nil,
              tone: .success),
          ]
          : [
            .init(title: "基准满分", deltaText: "100", capBadge: nil, tone: .neutral),
            .init(title: "邻近网段轻度商业托管权重", deltaText: "-4", capBadge: nil, tone: .neutral),
            .init(title: "最终纯净度评分", deltaText: "96 / 100", capBadge: nil, tone: .success),
          ],
        footerBrand: "Pax Connect",
        footerCommand: "brew install --cask moore-developers/tap/pax-connect",
        footerURL: "paxproxy.org")

      let card = PaxDiagnosticShareCardView(model: model)
      card.translatesAutoresizingMaskIntoConstraints = false
      renderOnStudioCanvas(
        card,
        cardWidth: 660,
        canvasPadding: NSEdgeInsets(top: 32, left: 40, bottom: 32, right: 40),
        backgroundTop: NSColor(calibratedRed: 0.955, green: 0.968, blue: 0.985, alpha: 1),
        backgroundBottom: NSColor(calibratedRed: 0.925, green: 0.945, blue: 0.972, alpha: 1),
        to: url)
    }

    private func captureMenuBarUpdateDemo(
      to url: URL, context: PresentationContext, isEnglish: Bool
    ) async {
      let feed = AppUpdateFeed(
        version: "2.3.0",
        build: "1893",
        minMacOS: "15.0",
        singboxVersion: "1.14.10",
        downloadURL: "https://github.com/Moore-developers/pax-connect-app/releases/latest",
        releaseNotesURL: "https://github.com/Moore-developers/pax-connect-app/releases/latest",
        releaseNotes: "",
        sha256: "8b41e44e500eadf9511134c7f6cd512894e20bf8aa6acc58d2449b395c103fc0",
        size: 23_183_024,
        publishedAt: "2026-12-26T07:11:00Z",
        ed25519Signature: "demo",
        headline: "重设计三阶浅色磨砂自动更新弹层与后台下载闭环，新增网络诊断脱敏分享卡片",
        headlineEn:
          "Redesigned three-tier frosted-light auto-update overlay and redacted diagnostic share cards",
        highlights: [
          ReleaseHighlightItem(
            title: "三阶浅色磨砂自动更新浮层与后台下载闭环",
            detail: "10 秒悬停自动收拢胶囊（全屏自动退让）、可展开要点的确认浮层与后台静默下载。"),
          ReleaseHighlightItem(
            title: "网络纯净度护照脱敏分享卡片与探测校准",
            detail: "支持 2× 高清 PNG 与 Markdown 一键导出，新增 RFC 5389 UDP STUN 与 Gemini 稳态探测。"),
          ReleaseHighlightItem(
            title: "AI 会话分析亚毫秒级 mmap 直读",
            detail: "物化落盘会话基线与累计汇总，大账本加载提速至亚毫秒级。"),
        ],
        highlightsEn: [
          ReleaseHighlightItem(
            title: "Three-Tier Frosted-Light Update Overlay & Background Download",
            detail:
              "10s hover-pausable glass pill (full-screen aware), expandable editorial popover, and cancellable background download."
          ),
          ReleaseHighlightItem(
            title: "Redacted Purity Passport Share Card & Probe Calibration",
            detail:
              "Export 2x PNG or Markdown in 1 click, plus native RFC 5389 UDP STUN and Gemini steady probes."
          ),
          ReleaseHighlightItem(
            title: "Sub-Millisecond AI Session Direct Reads",
            detail:
              "Materialized session caches read via in-process mmap SQLite, eliminating 1000-1400ms stalls."
          ),
        ],
        engineFingerprint: "5756a42a4db58816",
        engineProtocol: 2)

      let suiteName = "dev.moore.PaxConnect.DemoUpdateCapture.\(UUID().uuidString)"
      let defaults = UserDefaults(suiteName: suiteName) ?? .standard
      let store = AppUpdateStore(
        currentVersion: "2.2.0",
        currentBuild: "1883",
        defaults: defaults,
        bundledHistory: [],
        fetchFeed: { feed },
        downloadAndVerify: { _, _ in throw CancellationError() },
        installUpdate: { _, _ in throw CancellationError() },
        previewEngineUpgrade: { _ in .upToDate })
      store.setDemoAvailableFeed(feed)

      let popover = MenuBarUpdatePopoverView(onDismissPopover: {}, onRequestResize: {})
      popover.apply(store: store, context: context)
      popover.layoutSubtreeIfNeeded()

      let cardShell = NSView()
      cardShell.wantsLayer = true
      cardShell.layer?.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 0.96).cgColor
      cardShell.layer?.cornerRadius = 16
      cardShell.layer?.borderWidth = 1
      cardShell.layer?.borderColor = NSColor.black.withAlphaComponent(0.08).cgColor
      cardShell.translatesAutoresizingMaskIntoConstraints = false
      cardShell.addSubview(popover)
      NSLayoutConstraint.activate([
        popover.topAnchor.constraint(equalTo: cardShell.topAnchor, constant: 16),
        popover.bottomAnchor.constraint(equalTo: cardShell.bottomAnchor, constant: -16),
        popover.leadingAnchor.constraint(equalTo: cardShell.leadingAnchor, constant: 18),
        popover.trailingAnchor.constraint(equalTo: cardShell.trailingAnchor, constant: -18),
      ])

      renderOnStudioCanvas(
        cardShell,
        cardWidth: MenuBarUpdatePopoverView.popoverWidth,
        canvasPadding: NSEdgeInsets(top: 40, left: 64, bottom: 40, right: 64),
        backgroundTop: NSColor(calibratedRed: 0.93, green: 0.955, blue: 0.99, alpha: 1),
        backgroundBottom: NSColor(calibratedRed: 0.89, green: 0.925, blue: 0.975, alpha: 1),
        to: url)
      defaults.removePersistentDomain(forName: suiteName)
    }

    private func renderOnStudioCanvas(
      _ content: NSView,
      cardWidth: CGFloat,
      canvasPadding: NSEdgeInsets,
      backgroundTop: NSColor,
      backgroundBottom: NSColor,
      to url: URL
    ) {
      let canvas = GradientStudioCanvasView(topColor: backgroundTop, bottomColor: backgroundBottom)
      canvas.appearance = NSAppearance(named: .aqua)

      let shadowHost = NSView()
      shadowHost.wantsLayer = true
      shadowHost.layer?.masksToBounds = false
      shadowHost.layer?.shadowColor = NSColor.black.cgColor
      shadowHost.layer?.shadowOpacity = 0.14
      shadowHost.layer?.shadowRadius = 24
      shadowHost.layer?.shadowOffset = NSSize(width: 0, height: -10)
      shadowHost.translatesAutoresizingMaskIntoConstraints = false
      shadowHost.addSubview(content)
      canvas.addSubview(shadowHost)

      NSLayoutConstraint.activate([
        content.widthAnchor.constraint(equalToConstant: cardWidth),
        content.topAnchor.constraint(equalTo: shadowHost.topAnchor),
        content.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor),
        content.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor),
        content.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor),
        shadowHost.topAnchor.constraint(equalTo: canvas.topAnchor, constant: canvasPadding.top),
        shadowHost.bottomAnchor.constraint(
          equalTo: canvas.bottomAnchor, constant: -canvasPadding.bottom),
        shadowHost.leadingAnchor.constraint(
          equalTo: canvas.leadingAnchor, constant: canvasPadding.left),
        shadowHost.trailingAnchor.constraint(
          equalTo: canvas.trailingAnchor, constant: -canvasPadding.right),
      ])

      let fitting = canvas.fittingSize
      let size = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))
      canvas.frame = NSRect(origin: .zero, size: size)
      canvas.layoutSubtreeIfNeeded()

      let scale: CGFloat = 2.0
      let pixelW = Int(size.width * scale)
      let pixelH = Int(size.height * scale)
      guard
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: pixelW,
          pixelsHigh: pixelH,
          bitsPerSample: 8,
          samplesPerPixel: 4,
          hasAlpha: true,
          isPlanar: false,
          colorSpaceName: .deviceRGB,
          bytesPerRow: 0,
          bitsPerPixel: 0)
      else { return }
      rep.size = size
      canvas.cacheDisplay(in: canvas.bounds, to: rep)
      if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: url)
      }
    }
  }

  private final class GradientStudioCanvasView: NSView {
    private let topColor: NSColor
    private let bottomColor: NSColor

    init(topColor: NSColor, bottomColor: NSColor) {
      self.topColor = topColor
      self.bottomColor = bottomColor
      super.init(frame: .zero)
      wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("代码构建") }

    override func draw(_ dirtyRect: NSRect) {
      NSGradient(starting: topColor, ending: bottomColor)?.draw(in: bounds, angle: -90)
    }
  }
#endif
