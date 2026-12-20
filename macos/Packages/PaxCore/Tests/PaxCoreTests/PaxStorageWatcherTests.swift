import Foundation
import Testing

@testable import PaxCore

@Suite("PaxStorageWatcher (OS kqueue WAL/JSON Reactivity)")
struct PaxStorageWatcherTests {
  @Test("detects traffic.db-wal, logs.db-wal, ai_usage.db-wal, and routes.json changes via kqueue")
  @MainActor
  func detectsWALAndJSONChanges() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-watcher-\(UUID().uuidString)", isDirectory: true)
    let hist = dir.appendingPathComponent("history", isDirectory: true)
    try FileManager.default.createDirectory(at: hist, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let trafficWAL = hist.appendingPathComponent("traffic.db-wal")
    let logsWAL = hist.appendingPathComponent("logs.db-wal")
    let aiWAL = dir.appendingPathComponent("ai_usage.db-wal")
    let routesJSON = dir.appendingPathComponent("routes.json")
    try Data("init".utf8).write(to: trafficWAL)
    try Data("init".utf8).write(to: logsWAL)
    try Data("init".utf8).write(to: aiWAL)
    try Data("{}".utf8).write(to: routesJSON)

    let watcher = PaxStorageWatcher(rootURL: dir)
    watcher.start()
    defer { watcher.stop() }

    #expect(watcher.trafficVersion == 0)
    #expect(watcher.logsVersion == 0)
    #expect(watcher.aiUsageVersion == 0)
    #expect(watcher.routesVersion == 0)

    // Unrelated file write must NOT bump any version.
    try Data("noise".utf8).write(to: dir.appendingPathComponent("unrelated.tmp"))
    try await Task.sleep(for: .milliseconds(80))
    #expect(watcher.trafficVersion == 0)
    #expect(watcher.aiUsageVersion == 0)

    // Mutate traffic.db-wal and ai_usage.db-wal.
    try Data("commit-1-bytes".utf8).write(to: trafficWAL)
    try Data("ai-commit-1".utf8).write(to: aiWAL)
    try Data("log-commit-1".utf8).write(to: logsWAL)
    try Data("{\"v\":2}".utf8).write(to: routesJSON)

    for _ in 0..<20 {
      if watcher.trafficVersion > 0 && watcher.logsVersion > 0
        && watcher.aiUsageVersion > 0 && watcher.routesVersion > 0
      {
        break
      }
      try await Task.sleep(for: .milliseconds(30))
    }

    #expect(watcher.trafficVersion >= 1)
    #expect(watcher.logsVersion >= 1)
    #expect(watcher.aiUsageVersion >= 1)
    #expect(watcher.routesVersion >= 1)

    // Verify route-history.json latency write also bumps routesVersion via kqueue.
    let beforeRoutes = watcher.routesVersion
    try await Task.sleep(for: .milliseconds(550))
    let routeHistory = dir.appendingPathComponent("route-history.json")
    try Data("{\"samples\":[1]}".utf8).write(to: routeHistory)
    for _ in 0..<20 where watcher.routesVersion == beforeRoutes {
      try await Task.sleep(for: .milliseconds(30))
    }
    #expect(watcher.routesVersion > beforeRoutes)
  }

  @Test("resumes kqueue watches after engine push closes them and resets state on stop")
  @MainActor
  func resumesKqueueAfterEnginePushAndStop() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-watcher-resume-\(UUID().uuidString)", isDirectory: true)
    let hist = dir.appendingPathComponent("history", isDirectory: true)
    try FileManager.default.createDirectory(at: hist, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let trafficWAL = hist.appendingPathComponent("traffic.db-wal")
    let aiWAL = dir.appendingPathComponent("ai_usage.db-wal")
    try Data("init".utf8).write(to: trafficWAL)
    try Data("init".utf8).write(to: aiWAL)

    let watcher = PaxStorageWatcher(rootURL: dir)
    watcher.start()
    defer { watcher.stop() }

    // First engine push closes all kqueue descriptors.
    watcher.notifyStoreCommitted(mask: 1 << 3)
    #expect(watcher.routesVersion == 1)

    // While in push-only mode, raw file writes are not observed by kqueue.
    try Data("push-gap-ai".utf8).write(to: aiWAL)
    try await Task.sleep(for: .milliseconds(80))
    #expect(watcher.aiUsageVersion == 0)

    // Disconnecting restores kqueue and catches up the push-gap write via pollNow().
    watcher.resumeFileWatchesIfNeeded()
    #expect(watcher.trafficVersion == 0)
    #expect(watcher.aiUsageVersion == 1)

    // Subsequent writes after resume must wake kqueue directly (past aiUsage minInterval).
    let aiBeforeWrite = watcher.aiUsageVersion
    try await Task.sleep(for: .milliseconds(1550))
    try Data("after-resume-ai".utf8).write(to: aiWAL)
    try Data("after-resume-traffic".utf8).write(to: trafficWAL)
    for _ in 0..<20 {
      if watcher.aiUsageVersion > aiBeforeWrite && watcher.trafficVersion > 0 { break }
      try await Task.sleep(for: .milliseconds(30))
    }
    #expect(watcher.aiUsageVersion > aiBeforeWrite)
    #expect(watcher.trafficVersion >= 1)

    // stop() must reset enginePushActive so restarting re-attaches kqueue cleanly.
    watcher.notifyStoreCommitted(mask: 1 << 3)
    watcher.stop()
    watcher.start()
    let aiBeforeRestart = watcher.aiUsageVersion
    try await Task.sleep(for: .milliseconds(1550))
    try Data("after-restart-ai".utf8).write(to: aiWAL)
    for _ in 0..<20 where watcher.aiUsageVersion == aiBeforeRestart {
      try await Task.sleep(for: .milliseconds(30))
    }
    #expect(watcher.aiUsageVersion > aiBeforeRestart)
  }
}
