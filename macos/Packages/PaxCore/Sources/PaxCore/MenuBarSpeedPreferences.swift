import Foundation
import Observation

/// 本地界面偏好：是否在顶部菜单栏图标旁显示实时上传/下载网速。
@MainActor
@Observable
public final class MenuBarSpeedPreferences {
  public static let shared = MenuBarSpeedPreferences()

  public var showLiveSpeed: Bool {
    didSet {
      guard showLiveSpeed != oldValue else { return }
      defaults.set(showLiveSpeed, forKey: key)
    }
  }

  private let defaults: UserDefaults
  private let key: String

  public init(
    defaults: UserDefaults = .standard,
    key: String = "pax.menubar.show-speed.v1"
  ) {
    self.defaults = defaults
    self.key = key
    self.showLiveSpeed = defaults.object(forKey: key) as? Bool ?? true
  }
}

/// 顶部菜单栏紧凑速率格式化（省去 `/s` 控制刘海屏宽度，配合等宽数字避免抖动）。
public enum MenuBarSpeedFormatter {
  public static func compact(_ bytesPerSecond: UInt64) -> String {
    if bytesPerSecond < 1024 {
      return "\(bytesPerSecond) B"
    }
    let kb = Double(bytesPerSecond) / 1024.0
    if kb < 999.5 {
      return "\(Int(kb.rounded())) K"
    }
    let mb = kb / 1024.0
    if mb < 99.95 {
      return String(format: "%.1f M", mb)
    }
    if mb < 999.5 {
      return "\(Int(mb.rounded())) M"
    }
    let gb = mb / 1024.0
    return String(format: "%.1f G", gb)
  }

  public static func uploadLine(_ bytesPerSecond: UInt64) -> String {
    "↑ " + compact(bytesPerSecond)
  }

  public static func downloadLine(_ bytesPerSecond: UInt64) -> String {
    "↓ " + compact(bytesPerSecond)
  }
}
