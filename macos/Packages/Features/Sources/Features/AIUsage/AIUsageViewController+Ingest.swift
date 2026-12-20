import Foundation
import PaxCore

extension AIUsageViewController {
  /// Runs short-lived `pax-ai-helper --ingest-ai-usage` immediately on page entry and every 15s
  /// while visible, then cancels completely on disappear (zero background residency).
  func startVisibleIngestLoop() {
    ingestLoopTask?.cancel()
    guard !store.preview else { return }
    ingestLoopTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.store.data?.ingestNow()
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
      }
    }
  }

  func stopVisibleIngestLoop() {
    ingestLoopTask?.cancel()
    ingestLoopTask = nil
  }

  func refreshConfiguration() {
    configurationTask?.cancel()
    store.configuration.cancelRefresh()
    configurationTask = Task { [weak self] in
      guard let self else { return }
      await store.configuration.refresh()
      await store.configuration.refreshMissingModels()
    }
  }
}
