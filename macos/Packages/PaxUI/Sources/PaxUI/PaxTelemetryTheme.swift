import AppKit

extension PaxTheme {
  /// Style B 浅色旗舰版「日光遥测（Daylight Aero Telemetry 3D）」视觉 token。
  /// 所有颜色与几何参数 1:1 对齐定稿原型，兼顾深色外观自适应。
  public enum Telemetry {
    private static func adaptive(_ name: String, light: UInt32, dark: UInt32, alpha: CGFloat = 1)
      -> NSColor
    {
      NSColor(name: NSColor.Name(name)) { appearance in
        let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat((hex >> 16) & 255) / 255,
          green: CGFloat((hex >> 8) & 255) / 255,
          blue: CGFloat(hex & 255) / 255,
          alpha: alpha)
      }
    }

    // MARK: - Geometry
    public static let rowHeight: CGFloat = 58
    public static let headerHeight: CGFloat = 34
    public static let sectionBandHeight: CGFloat = 28
    public static let footerBandHeight: CGFloat = 36
    public static let cellInset: CGFloat = 14
    public static let iconSize: CGFloat = 30
    public static let iconRadius: CGFloat = 8.5
    public static let pillHeight: CGFloat = 21
    public static let pillRadius: CGFloat = 10.5
    public static let wellWidth: CGFloat = 74
    public static let wellHeight: CGFloat = 22
    public static let wellRadius: CGFloat = 6
    public static let grooveHeight: CGFloat = 4.5
    public static let splitGrooveWidth: CGFloat = 30
    public static let splitGrooveHeight: CGFloat = 4.5
    public static let activeRailWidth: CGFloat = 3
    public static let activeRailVerticalInset: CGFloat = 9
    public static let liveBeaconSize: CGFloat = 6.5

    // MARK: - Surfaces & Hairlines (Crisp White Light Mode / Adaptive Dark Mode)
    public static let activeRowFill = adaptive("TelActiveRow", light: 0xffffff, dark: 0x161a24)
    public static let idleRowFill = adaptive("TelIdleRow", light: 0xffffff, dark: 0x161a24)
    public static let subbarTop = adaptive("TelSubbarTop", light: 0xfafafb, dark: 0x141822)
    public static let subbarBottom = adaptive("TelSubbarBottom", light: 0xf7f8fa, dark: 0x11151e)
    public static let subbarFill = adaptive("TelHeaderFill", light: 0xffffff, dark: 0x161a24)
    public static let divider = adaptive("TelDivider", light: 0x000000, dark: 0xffffff, alpha: 0.06)
    public static let tableBorder = adaptive(
      "TelTableBorder", light: 0x000000, dark: 0xffffff, alpha: 0.075)
    public static let hoverSkyStart = adaptive(
      "TelHoverStart", light: 0x0ea5e9, dark: 0x0ea5e9, alpha: 0.072)
    public static let hoverSkyMid = adaptive(
      "TelHoverMid", light: 0x3b82f6, dark: 0x6366f1, alpha: 0.038)
    public static let selectedSkyStart = adaptive(
      "TelSelStart", light: 0x0ea5e9, dark: 0x0ea5e9, alpha: 0.12)
    public static let selectedSkyEnd = adaptive(
      "TelSelEnd", light: 0x3b82f6, dark: 0x6366f1, alpha: 0.055)

    // MARK: - Typography Ink
    public static let textPrimary = adaptive("TelText1", light: 0x0f172a, dark: 0xf1f5f9)
    public static let textSecondary = adaptive("TelText2", light: 0x475569, dark: 0x94a3b8)
    public static let textTertiary = adaptive("TelText3", light: 0x8394ab, dark: 0x64748b)

    // MARK: - Active Rail & Live Beacon
    public static let railTop = adaptive("TelRailTop", light: 0x0ea5e9, dark: 0x38bdf8)
    public static let railBottom = adaptive("TelRailBottom", light: 0x10b981, dark: 0x34d399)
    public static let beaconHighlight = adaptive("TelBeaconHi", light: 0xa7f3d0, dark: 0xa7f3d0)
    public static let beaconCore = adaptive("TelBeaconCore", light: 0x10b981, dark: 0x34d399)
    public static let beaconDeep = adaptive("TelBeaconDeep", light: 0x047857, dark: 0x059669)

    // MARK: - Precision Meter Slot (Ultra-Clean Machined 74pt Recessed Slot)
    public static let slotTop = adaptive("TelSlotTop", light: 0xf7f7f9, dark: 0x101521)
    public static let slotBottom = adaptive("TelSlotBottom", light: 0xfcfcfd, dark: 0x151b2a)
    public static let slotBorder = adaptive(
      "TelSlotBorder", light: 0x000000, dark: 0xffffff, alpha: 0.08)
    public static let slotInnerShadow = adaptive(
      "TelSlotInner", light: 0x000000, dark: 0x000000, alpha: 0.045)
    public static let slotWarnTop = adaptive("TelSlotWarnTop", light: 0xfffbeb, dark: 0x2c220e)
    public static let slotWarnBottom = adaptive("TelSlotWarnBot", light: 0xfffdf5, dark: 0x241c0d)
    public static let slotWarnBorder = adaptive(
      "TelSlotWarnBdr", light: 0xd97706, dark: 0xf59e0b, alpha: 0.24)
    public static let slotErrTop = adaptive("TelSlotErrTop", light: 0xfef2f2, dark: 0x33141c)
    public static let slotErrBottom = adaptive("TelSlotErrBot", light: 0xfff8f8, dark: 0x281017)
    public static let slotErrBorder = adaptive(
      "TelSlotErrBdr", light: 0xe11d48, dark: 0xfb7185, alpha: 0.24)
    public static let satinTrack = adaptive(
      "TelSatinTrack", light: 0x0f172a, dark: 0xffffff, alpha: 0.068)

    // MARK: - Recessed Machined Aluminum Wells (Tabs & Concave Chrome)
    public static let wellTop = adaptive("TelWellTop", light: 0xe5ecf5, dark: 0x080c15)
    public static let wellBottom = adaptive("TelWellBottom", light: 0xeff4fa, dark: 0x111726)
    public static let wellInnerShadow = adaptive(
      "TelWellInnerShadow", light: 0x0f172a, dark: 0x000000, alpha: 0.14)
    public static let wellInnerBorder = adaptive(
      "TelWellInnerBorder", light: 0x0f172a, dark: 0xffffff, alpha: 0.06)
    public static let wellBottomCatchlight = adaptive(
      "TelWellCatchlight", light: 0xffffff, dark: 0xffffff, alpha: 0.94)

    // MARK: - Convex 3D Hardware Route Pills (Proxy Blue / Direct Green / Blocked Rose)
    public static let proxyTop = adaptive("TelProxyTop", light: 0xf0f8ff, dark: 0x113654)
    public static let proxyBottom = adaptive("TelProxyBottom", light: 0xdbeffe, dark: 0x162f52)
    public static let proxyText = adaptive("TelProxyText", light: 0x0369a1, dark: 0x7dd3fc)
    public static let proxyBorder = adaptive(
      "TelProxyBorder", light: 0x0ea5e9, dark: 0x38bdf8, alpha: 0.34)
    public static let proxyShadow = adaptive("TelProxyShadow", light: 0x0ea5e9, dark: 0x0ea5e9)
    public static let proxyBarStart = adaptive("TelProxyBarA", light: 0x0ea5e9, dark: 0x38bdf8)
    public static let proxyBarEnd = adaptive("TelProxyBarB", light: 0x2563eb, dark: 0x3b82f6)
    public static let proxyAltStart = adaptive("TelProxyAltA", light: 0x6366f1, dark: 0x818cf8)
    public static let proxyAltEnd = adaptive("TelProxyAltB", light: 0x818cf8, dark: 0xa5b4fc)
    public static let proxyThirdStart = adaptive("TelProxyThirdA", light: 0x06b6d4, dark: 0x22d3ee)
    public static let proxyThirdEnd = adaptive("TelProxyThirdB", light: 0x38bdf8, dark: 0x67e8f9)

    public static let directTop = adaptive("TelDirectTop", light: 0xecfdf5, dark: 0x0f3b31)
    public static let directBottom = adaptive("TelDirectBottom", light: 0xd1fae5, dark: 0x0c3028)
    public static let directText = adaptive("TelDirectText", light: 0x047857, dark: 0x6ee7b7)
    public static let directBorder = adaptive(
      "TelDirectBorder", light: 0x10b981, dark: 0x34d399, alpha: 0.34)
    public static let directShadow = adaptive("TelDirectShadow", light: 0x10b981, dark: 0x10b981)
    public static let directBarStart = adaptive("TelDirectBarA", light: 0x10b981, dark: 0x34d399)
    public static let directBarEnd = adaptive("TelDirectBarB", light: 0x14b8a6, dark: 0x10b981)

    public static let blockedTop = adaptive("TelBlockedTop", light: 0xfff1f2, dark: 0x451726)
    public static let blockedBottom = adaptive("TelBlockedBottom", light: 0xffe4e6, dark: 0x381220)
    public static let blockedText = adaptive("TelBlockedText", light: 0xbe123c, dark: 0xfda4af)
    public static let blockedBorder = adaptive(
      "TelBlockedBorder", light: 0xf43f5e, dark: 0xfb7185, alpha: 0.34)
    public static let blockedShadow = adaptive("TelBlockedShadow", light: 0xf43f5e, dark: 0xf43f5e)
    public static let blockedBarStart = adaptive("TelBlockedBarA", light: 0xfb7185, dark: 0xfb7185)
    public static let blockedBarEnd = adaptive("TelBlockedBarB", light: 0xe11d48, dark: 0xe11d48)

    public static let unknownTop = adaptive("TelUnknownTop", light: 0xf8fafc, dark: 0x242936)
    public static let unknownBottom = adaptive("TelUnknownBottom", light: 0xeef2f7, dark: 0x1c212c)
    public static let unknownBorder = adaptive(
      "TelUnknownBorder", light: 0x64748b, dark: 0x94a3b8, alpha: 0.25)

    // MARK: - Warning / Error Status
    public static let warnText = adaptive("TelWarnText", light: 0xb45309, dark: 0xfbbf24)
    public static let warnDot = adaptive("TelWarnDot", light: 0xd97706, dark: 0xf59e0b)
    public static let errorText = adaptive("TelErrorText", light: 0xbe123c, dark: 0xfb7185)
    public static let errorDot = adaptive("TelErrorDot", light: 0xe11d48, dark: 0xf43f5e)

    // MARK: - 3D Energy Volume Bar (Upload Solar Amber / Download Electric Emerald-Cyan)
    public static let uploadArrow = adaptive("TelUpArrow", light: 0xea580c, dark: 0xfbbf24)
    public static let uploadStart = adaptive("TelUpStart", light: 0xf59e0b, dark: 0xfbbf24)
    public static let uploadEnd = adaptive("TelUpEnd", light: 0xea580c, dark: 0xf97316)

    public static let downloadArrow = adaptive("TelDownArrow", light: 0x059669, dark: 0x2dd4bf)
    public static let downloadStart = adaptive("TelDownStart", light: 0x10b981, dark: 0x2dd4bf)
    public static let downloadEnd = adaptive("TelDownEnd", light: 0x06b6d4, dark: 0x10b981)

    // MARK: - CLI / System Machined Squircle Pedestal
    public static let cliTop = adaptive("TelCLITop", light: 0xffffff, dark: 0x222b3e)
    public static let cliBottom = adaptive("TelCLIBottom", light: 0xe7eef7, dark: 0x141a27)
    public static let cliGlyph = adaptive("TelCLIGlyph", light: 0x334155, dark: 0xcbd5e1)
    public static let cliBorder = adaptive(
      "TelCLIBorder", light: 0x0f172a, dark: 0xffffff, alpha: 0.09)
  }
}
