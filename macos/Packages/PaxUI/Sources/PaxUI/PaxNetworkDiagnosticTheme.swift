import AppKit

extension PaxTheme {
  /// Geometry of the approved workbench. Surfaces and colors remain Pax tokens.
  public enum NetworkDiagnostics {
    /// Palette F: only the diagnostic summary metrics use these colors.
    public static let summaryAccent = Color.adaptive(
      "PaxDiagnosticSummaryAccent", light: 0x208368, dark: 0x71d1b4)
    public static let summaryText = Color.adaptive(
      "PaxDiagnosticSummaryText", light: 0x1a211e, dark: 0xe0e6e3)
    public static let summaryWarning = Color.adaptive(
      "PaxDiagnosticSummaryWarning", light: 0xab6400, dark: 0xffca16)
    public static let summaryClear = Color.adaptive(
      "PaxDiagnosticSummaryClear", light: 0x027864, dark: 0x58d5ba)
    /// Style C six-tier critical risk red (0–29).
    public static let criticalRed = Color.adaptive(
      "PaxDiagnosticCriticalRed", light: 0x9b1c2c, dark: 0xff6b7a)
    /// Style C passport card geometry & typography tokens.
    public static let passportAccentHeight: CGFloat = 3
    public static let verdictQuoteBarWidth: CGFloat = 3
    public static let gaugeSize = NSSize(width: 126, height: 104)
    public static let gaugeStrokeWidth: CGFloat = 9.5
    public static let passportIPFont: CGFloat = 24
    public static let gaugeScoreFont: CGFloat = 32
    public static let sectionIndexFont: CGFloat = 11
    public static let mrzFont: CGFloat = 11
    public static let mrzTracking: CGFloat = 0.8
    public static let billRowHeight: CGFloat = 26
    public static let leaderDotRadius: CGFloat = 0.75
    public static let leaderDotSpacing: CGFloat = 4.5

    /// Maps a 0–100 purity score (or nil for insufficient evidence) to its high-contrast text color.
    public static func purityColor(for score: Int?) -> NSColor {
      guard let score else { return Color.textSecondary }
      switch score {
      case 90...100: return DashboardColor.greenLabel
      case 80...89: return summaryAccent
      case 65...79: return Color.amberLabel
      case 50...64: return DashboardColor.uploadLabel
      case 30...49: return DashboardColor.redLabel
      default: return criticalRed
      }
    }

    /// Luminous 3-stop sweep gradient for the graphical gauge arc (separate from text contrast).
    public static func purityGradient(for score: Int?) -> (start: NSColor, mid: NSColor, end: NSColor) {
      guard let score else {
        let muted = Color.textSecondary.withAlphaComponent(0.35)
        return (muted, muted, muted)
      }
      switch score {
      case 90...100:
        return (
          Color.adaptive("PaxGaugeUltraStart", light: 0x34d399, dark: 0x6ee7b7),
          Color.adaptive("PaxGaugeUltraMid", light: 0x10b981, dark: 0x34d399),
          Color.adaptive("PaxGaugeUltraEnd", light: 0x059669, dark: 0x10b981)
        )
      case 80...89:
        return (
          Color.adaptive("PaxGaugeCleanStart", light: 0x2dd4bf, dark: 0x5eead4),
          Color.adaptive("PaxGaugeCleanMid", light: 0x14b8a6, dark: 0x2dd4bf),
          Color.adaptive("PaxGaugeCleanEnd", light: 0x0d9488, dark: 0x14b8a6)
        )
      case 65...79:
        return (
          Color.adaptive("PaxGaugeNeutralStart", light: 0xfcd34d, dark: 0xfde68a),
          Color.adaptive("PaxGaugeNeutralMid", light: 0xf59e0b, dark: 0xfbbf24),
          Color.adaptive("PaxGaugeNeutralEnd", light: 0xd97706, dark: 0xf59e0b)
        )
      case 50...64:
        return (
          Color.adaptive("PaxGaugeMixedStart", light: 0xfdba74, dark: 0xfed7aa),
          Color.adaptive("PaxGaugeMixedMid", light: 0xf97316, dark: 0xfb923c),
          Color.adaptive("PaxGaugeMixedEnd", light: 0xea580c, dark: 0xf97316)
        )
      case 30...49:
        return (
          Color.adaptive("PaxGaugeRiskyStart", light: 0xfca5a5, dark: 0xfecaca),
          Color.adaptive("PaxGaugeRiskyMid", light: 0xef4444, dark: 0xf87171),
          Color.adaptive("PaxGaugeRiskyEnd", light: 0xdc2626, dark: 0xef4444)
        )
      default:
        return (
          Color.adaptive("PaxGaugeCritStart", light: 0xfb7185, dark: 0xfda4af),
          Color.adaptive("PaxGaugeCritMid", light: 0xe11d48, dark: 0xfb7185),
          Color.adaptive("PaxGaugeCritEnd", light: 0x9f1239, dark: 0xe11d48)
        )
      }
    }

    /// Harmonized luminous accent for the 3pt top edge and quote bar.
    public static func purityAccentEdge(for score: Int?) -> NSColor {
      guard score != nil else { return Color.textSecondary.withAlphaComponent(0.35) }
      return purityGradient(for: score).mid
    }

    public static let pairColumns: [CGFloat] = [0.34, 0.66]
    public static let readingColumns: [CGFloat] = [0.24, 0.46, 0.30]
    public static let sourceColumns: [CGFloat] = [0.26, 0.13, 0.25, 0.14, 0.22]
    public static let serviceColumns: [CGFloat] = [0.30, 0.21, 0.49]
    public static let equalColumnRatio: CGFloat = 0.5
    public static let leftColumnRatio: CGFloat = 0.59
    public static let labelWidth: CGFloat = 138
    public static let sourceNameWidth: CGFloat = 120
    public static let sourceRegionWidth: CGFloat = 210
    public static let sourceASNWidth: CGFloat = 100
    public static let sourceQueryWidth: CGFloat = 210
    public static let sourceRowHeight: CGFloat = 60
    public static let heroExitRatio: CGFloat = 1.35
    public static let ipFont: CGFloat = 20
    public static let metricFont: CGFloat = 24
    public static let rowInset: CGFloat = 8
    public static let cardGap: CGFloat = 5
    public static let summaryCardInsets = NSEdgeInsets(
      top: PaxTheme.Spacing.tight, left: PaxTheme.Spacing.regular,
      bottom: PaxTheme.Spacing.tight, right: PaxTheme.Spacing.regular)
    public static let heroInset: CGFloat = 14
    public static let environmentIPFont: CGFloat = 28
    public static let environmentIcon: CGFloat = 18
    public static let environmentLabel: CGFloat = 58
    public static let environmentRowInset: CGFloat = 3
    public static let environmentHorizontalInset = PaxTheme.Routes.sectionInset / 2
    public static let environmentVerticalInset = PaxTheme.Routes.sectionTop / 2
    public static let environmentTopInset = environmentVerticalInset / 2
    public static let environmentCardInsets = NSEdgeInsets(
      top: environmentTopInset, left: environmentHorizontalInset,
      bottom: environmentVerticalInset, right: environmentHorizontalInset)
    public static let environmentSummaryRatio: CGFloat = 0.42
    public static let environmentScoreRatio: CGFloat = 0.36
    public static let environmentMetricInset: CGFloat = 8
    public static let environmentMetricHeight: CGFloat = 52
    public static let environmentScoreFont: CGFloat = 20
    public static let progressBackground = Color.adaptive(
      "PaxDiagnosticProgress", light: 0xf3f3f5, dark: 0x33353a
    ).withAlphaComponent(0.5)
    public static let progressInset: CGFloat = 14
    public static let expandedProgressVerticalInset: CGFloat = 5
    public static let progressRadius: CGFloat = 12
    public static let progressLabelWidth: CGFloat = 114
    public static let progressTimeWidth: CGFloat = 44
    public static let progressIcon: CGFloat = 16
    public static let progressRowInset: CGFloat = 7
    public static let progressRowHeight: CGFloat = 32
    public static let progressTitleFont: CGFloat = 14
    public static let progressBodyFont: CGFloat = 13
    public static let progressMetaFont: CGFloat = 12
    public static let progressBadgeFont: CGFloat = 11
    public static let progressCollapseSeconds = 10
    public static let progressTick: Duration = .seconds(1)
  }
}
