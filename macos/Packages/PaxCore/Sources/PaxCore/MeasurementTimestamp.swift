import Foundation

/// Shared wall-clock presentation. Values remain timestamps across IPC/storage.
@MainActor public enum MeasurementTimestamp {
  private static func makeFormatter(_ pattern: String) -> DateFormatter {
    let value = DateFormatter()
    value.calendar = Calendar(identifier: .gregorian)
    value.locale = Locale(identifier: "en_US_POSIX")
    value.dateFormat = pattern
    return value
  }
  private static let fullFormatter = makeFormatter("yyyy-MM-dd HH:mm")
  private static let secondsFormatter = makeFormatter("yyyy-MM-dd HH:mm:ss")
  private static let shortFormatter = makeFormatter("MM-dd HH:mm")

  private static func format(_ date: Date, using formatter: DateFormatter) -> String {
    let tz = TimeZone.current
    if formatter.timeZone != tz { formatter.timeZone = tz }
    return formatter.string(from: date)
  }
  public static func text(_ date: Date?) -> String {
    guard let date else { return "—" }
    return format(date, using: fullFormatter)
  }
  /// 带秒，用于同一分钟内要区分两次操作的位置。
  public static func secondsText(_ date: Date) -> String { format(date, using: secondsFormatter) }
  /// 不带年份，用于列表里的次要行。
  public static func shortText(_ date: Date) -> String { format(date, using: shortFormatter) }
  public static func chartTime(_ date: Date, includesDate: Bool = false) -> String {
    date.formatted(
      includesDate
        ? .dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(
          .twoDigits) : .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
  }

}
