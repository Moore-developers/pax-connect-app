import Foundation
import Testing

@testable import PaxCore

@MainActor @Suite("应用更新提示与代次闭环")
struct AppUpdatePromptTests {
  private func waitUntil(
    timeout: Duration = .seconds(8), _ condition: @MainActor () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      if ContinuousClock.now >= deadline { break }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test("24 小时稍后提醒、跳过版本、取消下载与后台就绪提示闭环")
  func snoozeSkipCancelAndReadyPromptFlow() async throws {
    let suiteName = "dev.moore.PaxConnect.test.update.ux.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var clock = Date(timeIntervalSince1970: 1_766_000_000)
    let feed = AppUpdateFeed(
      version: "2.3.0", build: "2000", singboxVersion: "1.14.12",
      downloadURL: "https://example.com/PaxConnect-2.3.0-arm64.dmg",
      sha256: String(repeating: "f", count: 64), size: 2048,
      engineFingerprint: "abc123", engineProtocol: 2)
    let dmgURL = URL(fileURLWithPath: "/tmp/PaxConnect-2.3.0-arm64.dmg")
    actor DownloadAttempt {
      var count = 0
      func next() -> Int {
        count += 1
        return count
      }
    }
    let attempts = DownloadAttempt()

    let store = AppUpdateStore(
      currentVersion: "2.2.0", currentBuild: "1950", defaults: defaults,
      now: { clock },
      fetchFeed: { feed },
      downloadAndVerify: { _, progress in
        let idx = await attempts.next()
        progress(AppUpdateDownloadProgress(fraction: 0.25, bytesWritten: 512, totalBytes: 2048))
        if idx == 1 {
          try await Task.sleep(for: .seconds(5))
        }
        progress(AppUpdateDownloadProgress(fraction: 1.0, bytesWritten: 2048, totalBytes: 2048))
        return AppUpdateStagedArtifacts(stagedApp: nil, verifiedDMG: dmgURL)
      },
      installUpdate: { _, _ in .cancelled },
      previewEngineUpgrade: { _ in .compatibleUpdate })

    store.checkNow()
    try await waitUntil { store.state == .available(feed) }
    #expect(store.shouldPromptForAvailableUpdate() == feed)
    #expect(store.engineUpgradePreview(for: feed) == .compatibleUpdate)

    store.snoozePrompt(for: feed.version, duration: 3600)
    #expect(store.shouldPromptForAvailableUpdate() == nil)
    clock = clock.addingTimeInterval(3601)
    #expect(store.shouldPromptForAvailableUpdate() == feed)

    store.downloadAvailableUpdate()
    try await waitUntil {
      if case .downloading = store.state { return true }
      return false
    }
    store.cancelDownload()
    #expect(store.state == .available(feed))

    store.downloadAvailableUpdate()
    try await waitUntil {
      store.state == .readyToInstall(feed, stagedApp: nil, verifiedDMG: dmgURL)
    }
    #expect(store.shouldPromptForReadyUpdate() == feed)
    store.dismissReadyPrompt(for: feed.version)
    #expect(store.shouldPromptForReadyUpdate() == nil)

    store.skipVersion(feed.version)
    #expect(store.dismissedPromptVersion == feed.version)
  }

  @Test("待升级版本列表只保留高于当前且不高于目标版本的记录")
  func pendingUpgradeEntriesCapAtTargetVersion() async throws {
    let suiteName = "dev.moore.PaxConnect.test.update.cap.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let feed = AppUpdateFeed(
      version: "1.8.2", build: "1690",
      downloadURL: "https://example.com/PaxConnect-1.8.2-arm64.dmg",
      sha256: String(repeating: "a", count: 64), size: 1024,
      headline: "1.8.2 更新", headlineEn: "1.8.2 update")
    let bundled = [
      ReleaseHistoryEntry(
        version: "2.2.0", date: "2026-12-26",
        zh: ReleaseLocaleNotes(headline: "未来本地记录", highlights: []),
        en: ReleaseLocaleNotes(headline: "Future local entry", highlights: [])),
      ReleaseHistoryEntry(
        version: "1.8.2", date: "2026-12-12",
        zh: ReleaseLocaleNotes(headline: "1.8.2", highlights: []),
        en: ReleaseLocaleNotes(headline: "1.8.2", highlights: [])),
      ReleaseHistoryEntry(
        version: "1.8.1", date: "2026-12-10",
        zh: ReleaseLocaleNotes(headline: "当前版本", highlights: []),
        en: ReleaseLocaleNotes(headline: "Current", highlights: [])),
    ]
    let store = AppUpdateStore(
      currentVersion: "1.8.1", currentBuild: "1685", defaults: defaults,
      bundledHistory: bundled,
      fetchFeed: { feed },
      downloadAndVerify: { _, _ in
        AppUpdateStagedArtifacts(stagedApp: nil, verifiedDMG: URL(fileURLWithPath: "/tmp/a.dmg"))
      },
      installUpdate: { _, _ in .cancelled })

    store.checkNow()
    try await waitUntil { store.state == .available(feed) }
    #expect(store.pendingUpgradeEntries().map(\.version) == ["1.8.2"])
  }
}
