import AppKit

extension PaxTheme {
  public enum MenuBar {
    public static let latencyTabStop: CGFloat = 310
    public static let maximumNameCharacters = 24
    public static let speedSlotWidth: CGFloat = 48
    public static let speedStatusLength: CGFloat = 80
    public static var latencyFont: NSFont {
      .monospacedDigitSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .regular)
    }
    public static var speedFont: NSFont {
      .monospacedDigitSystemFont(ofSize: 9, weight: .medium)
    }
  }
}
