import CryptoKit
import Foundation
import Testing

@testable import PaxCore

@MainActor @Suite("应用自动更新")
struct AppUpdateStoreTests {
  @Test("版本号与构建号比较准确识别更新与回退")
  func versionComparison() {
    #expect(
      AppUpdateVerifier.isNewer(
        remoteVersion: "1.0.1", remoteBuild: "100", currentVersion: "1.0.0", currentBuild: "200"))
    #expect(
      AppUpdateVerifier.isNewer(
        remoteVersion: "1.0.0", remoteBuild: "201", currentVersion: "1.0.0", currentBuild: "200"))
    #expect(
      !AppUpdateVerifier.isNewer(
        remoteVersion: "1.0.0", remoteBuild: "200", currentVersion: "1.0.0", currentBuild: "200"))
    #expect(
      !AppUpdateVerifier.isNewer(
        remoteVersion: "0.9.9", remoteBuild: "999", currentVersion: "1.0.0", currentBuild: "1"))
  }

  @Test("Ed25519 签名验证通过合法清单并拒绝篡改")
  func ed25519Verification() throws {
    let privateKey = Curve25519.Signing.PrivateKey()
    let pubBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
    let unsigned = AppUpdateFeed(
      version: "1.0.2", build: "1250", downloadURL: "https://example.com/PaxConnect.dmg",
      sha256: String(repeating: "a", count: 64), size: 123456)
    let sig = try privateKey.signature(for: AppUpdateVerifier.canonicalPayload(for: unsigned))
    let signed = AppUpdateFeed(
      version: unsigned.version, build: unsigned.build, downloadURL: unsigned.downloadURL,
      sha256: unsigned.sha256, size: unsigned.size, ed25519Signature: sig.base64EncodedString())
    #expect(AppUpdateVerifier.verifySignature(feed: signed, publicKeyBase64: pubBase64))

    let tampered = AppUpdateFeed(
      version: unsigned.version, build: unsigned.build, downloadURL: unsigned.downloadURL,
      sha256: String(repeating: "b", count: 64), size: unsigned.size,
      ed25519Signature: sig.base64EncodedString())
    #expect(!AppUpdateVerifier.verifySignature(feed: tampered, publicKeyBase64: pubBase64))
  }

  @Test("流式 SHA-256 与文件大小校验")
  func fileDigestVerification() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "pax-update-test-\(UUID().uuidString).bin")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let payload = Data("pax-connect-release-payload".utf8)
    try payload.write(to: tmp)
    let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    #expect(
      try AppUpdateVerifier.verifyFileDigest(
        fileURL: tmp, expectedSHA256: digest, expectedSize: Int64(payload.count)))
    #expect(
      !(try AppUpdateVerifier.verifyFileDigest(
        fileURL: tmp, expectedSHA256: digest, expectedSize: Int64(payload.count + 1))))
  }

  @Test("自动检查遵守开关，发现更新后不自动下载，需手动触发下载与安装")
  func autoCheckThenManualDownloadAndInstall() async throws {
    let suiteName = "dev.moore.PaxConnect.test.update.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let feed = AppUpdateFeed(
      version: "1.1.0", build: "1300", singboxVersion: "1.14.8",
      downloadURL: "https://example.com/PaxConnect-1.1.0-arm64.dmg",
      sha256: String(repeating: "c", count: 64), size: 42)
    let dmgURL = URL(fileURLWithPath: "/tmp/PaxConnect-1.1.0-arm64.dmg")
    let stagedApp = URL(fileURLWithPath: "/tmp/PaxConnect.app")
    actor Flag {
      var value = false
      func set() { value = true }
    }
    let downloaded = Flag()
    var installed = false

    let store = AppUpdateStore(
      currentVersion: "1.0.0", currentBuild: "1200", defaults: defaults,
      fetchFeed: { feed },
      downloadAndVerify: { _, progress in
        await downloaded.set()
        progress(0.5)
        progress(1.0)
        return AppUpdateStagedArtifacts(stagedApp: stagedApp, verifiedDMG: dmgURL)
      },
      installUpdate: { _, _ in
        installed = true
        return .terminating
      })

    store.checkIfDue()
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.state == .available(feed))
    #expect(!(await downloaded.value))

    store.downloadAvailableUpdate()
    try await Task.sleep(for: .milliseconds(50))
    #expect(await downloaded.value)
    #expect(store.state == .readyToInstall(feed, stagedApp: stagedApp, verifiedDMG: dmgURL))
    #expect(!installed)

    store.installReadyUpdate()
    try await Task.sleep(for: .milliseconds(50))
    #expect(installed)
    #expect(store.state == .installing(feed))
  }

  private func waitUntil(
    timeout: Duration = .seconds(2), _ condition: @MainActor () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      if ContinuousClock.now >= deadline { break }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test("取消重启确认或回退打开 DMG 时恢复待安装状态，不卡死在准备安装")
  func installCancelOrOpenDMGRestoresReadyState() async throws {
    let suiteName = "dev.moore.PaxConnect.test.update.cancel.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let feed = AppUpdateFeed(
      version: "1.6.2", build: "1660", singboxVersion: "1.14.8",
      downloadURL: "https://example.com/PaxConnect-1.6.2-arm64.dmg",
      sha256: String(repeating: "d", count: 64), size: 42)
    let dmgURL = URL(fileURLWithPath: "/tmp/PaxConnect-1.6.2-arm64.dmg")
    let stagedApp = URL(fileURLWithPath: "/tmp/PaxConnect.app")
    let readyState = AppUpdateState.readyToInstall(feed, stagedApp: stagedApp, verifiedDMG: dmgURL)
    var outcomes: [AppUpdateInstallOutcome] = [.cancelled, .openedDMG, .terminating]
    var installCalls = 0

    let store = AppUpdateStore(
      currentVersion: "1.6.1", currentBuild: "1650", defaults: defaults,
      fetchFeed: { feed },
      downloadAndVerify: { _, _ in
        AppUpdateStagedArtifacts(stagedApp: stagedApp, verifiedDMG: dmgURL)
      },
      installUpdate: { _, _ in
        installCalls += 1
        return outcomes.isEmpty ? .terminating : outcomes.removeFirst()
      })

    store.checkNow()
    try await waitUntil { store.state == .available(feed) }
    store.downloadAvailableUpdate()
    try await waitUntil { store.state == readyState }
    #expect(store.state == readyState)

    store.installReadyUpdate()
    try await waitUntil { installCalls == 1 && store.state == readyState }
    #expect(store.state == readyState)

    store.installReadyUpdate()
    try await waitUntil { installCalls == 2 && store.state == readyState }
    #expect(store.state == readyState)

    store.installReadyUpdate()
    try await waitUntil { installCalls == 3 && store.state == .installing(feed) }
    #expect(store.state == .installing(feed))
  }

  @Test("应用未能正常退出时，看门狗超时后自动恢复待安装状态")
  func installWatchdogRecoversIfTerminationDidNotOccur() async throws {
    let suiteName = "dev.moore.PaxConnect.test.update.watchdog.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let feed = AppUpdateFeed(
      version: "1.6.2", build: "1660", singboxVersion: "1.14.8",
      downloadURL: "https://example.com/PaxConnect-1.6.2-arm64.dmg",
      sha256: String(repeating: "e", count: 64), size: 42)
    let dmgURL = URL(fileURLWithPath: "/tmp/PaxConnect-1.6.2-arm64.dmg")
    let stagedApp = URL(fileURLWithPath: "/tmp/PaxConnect.app")
    let readyState = AppUpdateState.readyToInstall(feed, stagedApp: stagedApp, verifiedDMG: dmgURL)

    let store = AppUpdateStore(
      currentVersion: "1.6.1", currentBuild: "1650", defaults: defaults,
      installTimeout: .milliseconds(80),
      fetchFeed: { feed },
      downloadAndVerify: { _, _ in
        AppUpdateStagedArtifacts(stagedApp: stagedApp, verifiedDMG: dmgURL)
      },
      installUpdate: { _, _ in .terminating })

    store.checkNow()
    try await waitUntil { store.state == .available(feed) }
    store.downloadAvailableUpdate()
    try await waitUntil { store.state == readyState }
    store.installReadyUpdate()
    try await waitUntil { store.state == .installing(feed) }
    #expect(store.state == .installing(feed))

    try await waitUntil { store.state == readyState }
    #expect(store.state == readyState)
  }
}
