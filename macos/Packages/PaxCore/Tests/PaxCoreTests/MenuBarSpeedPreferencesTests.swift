import Foundation
import PaxCore
import Testing

struct MenuBarSpeedPreferencesTests {
  @Test @MainActor
  func defaultsToEnabledAndPersistsChanges() throws {
    let suite = "pax.menubar.speed.test.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = MenuBarSpeedPreferences(defaults: defaults, key: "show-speed")
    #expect(store.showLiveSpeed == true)

    store.showLiveSpeed = false
    #expect(defaults.object(forKey: "show-speed") as? Bool == false)

    let reloaded = MenuBarSpeedPreferences(defaults: defaults, key: "show-speed")
    #expect(reloaded.showLiveSpeed == false)
  }

  @Test
  func compactFormatterCoversAllUnitsAndBoundaries() {
    #expect(MenuBarSpeedFormatter.compact(0) == "0 B")
    #expect(MenuBarSpeedFormatter.compact(512) == "512 B")
    #expect(MenuBarSpeedFormatter.compact(1023) == "1023 B")
    #expect(MenuBarSpeedFormatter.compact(1024) == "1 K")
    #expect(MenuBarSpeedFormatter.compact(12 * 1024) == "12 K")
    #expect(MenuBarSpeedFormatter.compact(999 * 1024) == "999 K")
    #expect(MenuBarSpeedFormatter.compact(1000 * 1024) == "1.0 M")
    #expect(MenuBarSpeedFormatter.compact(1_500_000) == "1.4 M")
    #expect(MenuBarSpeedFormatter.compact(128 * 1024 * 1024) == "128 M")
    #expect(MenuBarSpeedFormatter.compact(1_288_490_189) == "1.2 G")
    #expect(MenuBarSpeedFormatter.uploadLine(12 * 1024) == "↑ 12 K")
    #expect(MenuBarSpeedFormatter.downloadLine(1_500_000) == "↓ 1.4 M")
  }
}
