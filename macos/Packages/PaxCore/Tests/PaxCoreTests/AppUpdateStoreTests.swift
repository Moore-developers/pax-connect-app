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
        progress(AppUpdateDownloadProgress(fraction: 0.5, bytesWritten: 21, totalBytes: 42))
        progress(AppUpdateDownloadProgress(fraction: 1.0, bytesWritten: 42, totalBytes: 42))
        return AppUpdateStagedArtifacts(stagedApp: stagedApp, verifiedDMG: dmgURL)
      },
      installUpdate: { _, _ in
        installed = true
        return .terminating
      })

    store.checkIfDue()
    try await waitUntil { store.state == .available(feed) }
    #expect(store.state == .available(feed))
    #expect(!(await downloaded.value))

    store.downloadAvailableUpdate()
    try await waitUntil {
      store.state == .readyToInstall(feed, stagedApp: stagedApp, verifiedDMG: dmgURL)
    }
    #expect(await downloaded.value)
    #expect(store.state == .readyToInstall(feed, stagedApp: stagedApp, verifiedDMG: dmgURL))
    #expect(!installed)

    store.installReadyUpdate()
    try await waitUntil { installed && store.state == .installing(feed) }
    #expect(installed)
    #expect(store.state == .installing(feed))
  }

  private func waitUntil(
    timeout: Duration = .seconds(8), _ condition: @MainActor () -> Bool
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

  @Test("迟到的下载进度回调不能把已就绪状态倒退回下载中")
  func outOfOrderProgressCannotOverwriteReadyState() async throws {
    let suiteName = "dev.moore.PaxConnect.test.update.ooo.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let feed = AppUpdateFeed(
      version: "1.8.1", build: "1690", singboxVersion: "1.14.8",
      downloadURL: "https://example.com/PaxConnect-1.8.1-arm64.dmg",
      sha256: String(repeating: "f", count: 64), size: 1000)
    let dmgURL = URL(fileURLWithPath: "/tmp/PaxConnect-1.8.1-arm64.dmg")
    let stagedApp = URL(fileURLWithPath: "/tmp/PaxConnect.app")
    let readyState = AppUpdateState.readyToInstall(feed, stagedApp: stagedApp, verifiedDMG: dmgURL)

    let store = AppUpdateStore(
      currentVersion: "1.8.0", currentBuild: "1680", defaults: defaults,
      fetchFeed: { feed },
      downloadAndVerify: { _, progress in
        // Simulate a late progress callback arriving after return.
        Task {
          try? await Task.sleep(for: .milliseconds(30))
          progress(AppUpdateDownloadProgress(fraction: 0.4, bytesWritten: 400, totalBytes: 1000))
        }
        return AppUpdateStagedArtifacts(stagedApp: stagedApp, verifiedDMG: dmgURL)
      },
      installUpdate: { _, _ in .terminating })

    store.checkNow()
    try await waitUntil { store.state == .available(feed) }
    store.downloadAvailableUpdate()
    try await waitUntil { store.state == readyState }
    try await Task.sleep(for: .milliseconds(80))
    #expect(store.state == readyState)
  }

  @Test("AppUpdateDownloader 通过真实 URLSessionDownloadDelegate 上报递增下载进度")
  func realStreamingDownloaderEmitsIncreasingProgress() async throws {
    let chunkSize = 64 * 1024
    let chunkCount = 6
    let totalBytes = Int64(chunkSize * chunkCount)

    // Tiny loopback POSIX TCP server streaming 6 chunks with 30ms pauses.
    let listenFD = socket(AF_INET, SOCK_STREAM, 0)
    try #require(listenFD >= 0)
    var one: Int32 = 1
    setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bindRes = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    try #require(bindRes == 0)
    try #require(listen(listenFD, 4) == 0)
    var bound = sockaddr_in()
    var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &bound) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(listenFD, $0, &boundLen)
      }
    }
    let port = UInt16(bigEndian: bound.sin_port)

    let serverTask = Task.detached {
      defer { close(listenFD) }
      let clientFD = accept(listenFD, nil, nil)
      guard clientFD >= 0 else { return }
      defer { close(clientFD) }
      var reqBuf = [UInt8](repeating: 0, count: 1024)
      _ = read(clientFD, &reqBuf, reqBuf.count)
      let header =
        "HTTP/1.1 200 OK\r\nContent-Length: \(totalBytes)\r\nConnection: close\r\n\r\n"
      _ = header.withCString { write(clientFD, $0, strlen($0)) }
      let chunk = [UInt8](repeating: 0x41, count: chunkSize)
      for _ in 0..<chunkCount {
        chunk.withUnsafeBytes { raw in
          if let base = raw.baseAddress {
            _ = write(clientFD, base, chunkSize)
          }
        }
        usleep(30_000)
      }
    }

    actor Collector {
      var items: [AppUpdateDownloadProgress] = []
      func add(_ item: AppUpdateDownloadProgress) { items.append(item) }
      func all() -> [AppUpdateDownloadProgress] { items }
    }
    let collector = Collector()
    let dest = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-dl-test-\(UUID().uuidString).bin")
    defer { try? FileManager.default.removeItem(at: dest) }

    let url = try #require(URL(string: "http://127.0.0.1:\(port)/update.dmg"))
    try await AppUpdateDownloader.download(
      from: url, to: dest, expectedSize: totalBytes, timeoutInterval: 15
    ) { progress in
      Task { await collector.add(progress) }
    }
    await serverTask.value
    try await Task.sleep(for: .milliseconds(30))

    let samples = await collector.all()
    let uniqueFractions = Set(samples.map { Int(($0.fraction * 100).rounded()) })
    #expect(uniqueFractions.count >= 3)
    #expect(samples.contains { $0.fraction > 0 && $0.fraction < 0.99 })
    let savedSize = try FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64
    #expect(savedSize == totalBytes)
  }

  @Test("下载或安装失败后保留目标版本 feed 上下文，不回退为当前版本")
  func failedDownloadAndInstallPreserveTargetFeed() async throws {
    let suiteName = "dev.moore.PaxConnect.test.update.failed.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let feed = AppUpdateFeed(
      version: "2.1.0", build: "1900", singboxVersion: "1.14.10",
      downloadURL: "https://example.com/PaxConnect-2.1.0-arm64.dmg",
      releaseNotesURL: "https://github.com/Moore-developers/pax-connect-app/releases/tag/v2.1.0",
      sha256: String(repeating: "b", count: 64), size: 128,
      publishedAt: "2026-12-20T00:00:00Z",
      headline: "新版本特性", headlineEn: "New features")
    let localEntry = ReleaseHistoryEntry(
      version: "2.0.0", date: "2026-12-19",
      zh: ReleaseLocaleNotes(headline: "本地版本", highlights: []),
      en: ReleaseLocaleNotes(headline: "Local version", highlights: []))

    let dlStore = AppUpdateStore(
      currentVersion: "2.0.0", currentBuild: "1851", defaults: defaults,
      bundledHistory: [localEntry],
      fetchFeed: { feed },
      downloadAndVerify: { _, _ in throw AppUpdateError.bundleInvalid },
      installUpdate: { _, _ in .cancelled })

    dlStore.checkNow()
    try await waitUntil { dlStore.state == .available(feed) }
    dlStore.downloadAvailableUpdate()
    try await waitUntil { dlStore.state == .failed("about.update.error_bundle", feed: feed) }
    #expect(dlStore.activeFeed() == feed)
    #expect(dlStore.pendingUpgradeEntries().map(\.version) == ["2.1.0"])

    let dmgURL = URL(fileURLWithPath: "/tmp/PaxConnect-2.1.0-arm64.dmg")
    let installStore = AppUpdateStore(
      currentVersion: "2.0.0", currentBuild: "1851", defaults: defaults,
      bundledHistory: [localEntry],
      fetchFeed: { feed },
      downloadAndVerify: { _, _ in AppUpdateStagedArtifacts(stagedApp: nil, verifiedDMG: dmgURL) },
      installUpdate: { _, _ in throw AppUpdateError.installFailed })

    installStore.checkNow()
    try await waitUntil { installStore.state == .available(feed) }
    installStore.downloadAvailableUpdate()
    try await waitUntil {
      installStore.state == .readyToInstall(feed, stagedApp: nil, verifiedDMG: dmgURL)
    }
    installStore.installReadyUpdate()
    try await waitUntil { installStore.state == .failed("about.update.error_install", feed: feed) }
    #expect(installStore.activeFeed() == feed)
    #expect(installStore.pendingUpgradeEntries().map(\.version) == ["2.1.0"])
  }
}
