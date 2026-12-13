import Foundation
import QuartzCore

/// Dedicated streaming file downloader backed by `URLSessionDownloadDelegate`.
///
/// Unlike `URLSession.shared.download(for:delegate:)` (which only accepts a
/// `URLSessionTaskDelegate` and never forwards `didWriteData`), this creates a dedicated
/// ephemeral session whose `URLSessionDownloadDelegate` receives every chunk callback,
/// writes directly to disk with zero memory spikes, and computes EMA-smoothed transfer speed.
public enum AppUpdateDownloader {
  public static func download(
    from url: URL, to destination: URL, expectedSize: Int64, timeoutInterval: TimeInterval = 120,
    onProgress: @escaping @Sendable (AppUpdateDownloadProgress) -> Void
  ) async throws {
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
    request.setValue("PaxConnect-Updater/1", forHTTPHeaderField: "User-Agent")

    let delegate = SessionDelegate(
      destination: destination, expectedSize: expectedSize, onProgress: onProgress)
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeoutInterval
    config.timeoutIntervalForResource = max(timeoutInterval * 2, 300)
    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    let task = session.downloadTask(with: request)

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        delegate.start(continuation: cont, session: session, task: task)
      }
    } onCancel: {
      task.cancel()
      session.invalidateAndCancel()
    }
  }

  private final class SessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let destination: URL
    private let expectedSize: Int64
    private let onProgress: @Sendable (AppUpdateDownloadProgress) -> Void

    private var continuation: CheckedContinuation<Void, Error>?
    private weak var session: URLSession?
    private var lastReportedFraction: Double = -1
    private var lastReportedTime: CFTimeInterval = 0
    private var lastSampleTime: CFTimeInterval = 0
    private var lastSampleBytes: Int64 = 0
    private var smoothedRate: Double = 0
    private var movedDestination = false

    init(
      destination: URL, expectedSize: Int64,
      onProgress: @escaping @Sendable (AppUpdateDownloadProgress) -> Void
    ) {
      self.destination = destination
      self.expectedSize = expectedSize
      self.onProgress = onProgress
    }

    func start(
      continuation: CheckedContinuation<Void, Error>, session: URLSession,
      task: URLSessionDownloadTask
    ) {
      lock.lock()
      self.continuation = continuation
      self.session = session
      self.lastSampleTime = CACurrentMediaTime()
      lock.unlock()
      task.resume()
    }

    private func finish(_ result: Result<Void, Error>) {
      lock.lock()
      let cont = continuation
      let sess = session
      continuation = nil
      session = nil
      lock.unlock()
      sess?.finishTasksAndInvalidate()
      guard let cont else { return }
      switch result {
      case .success: cont.resume()
      case .failure(let error): cont.resume(throwing: error)
      }
    }

    func urlSession(
      _ session: URLSession, downloadTask: URLSessionDownloadTask,
      didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
      totalBytesExpectedToWrite: Int64
    ) {
      let total = expectedSize > 0 ? expectedSize : totalBytesExpectedToWrite
      guard total > 0 else { return }
      let fraction = min(0.99, Double(totalBytesWritten) / Double(total))
      let now = CACurrentMediaTime()

      lock.lock()
      let dt = now - lastSampleTime
      if dt >= 0.08 {
        let instant = Double(max(0, totalBytesWritten - lastSampleBytes)) / dt
        smoothedRate = smoothedRate > 0 ? (0.35 * instant + 0.65 * smoothedRate) : instant
        lastSampleTime = now
        lastSampleBytes = totalBytesWritten
      }
      let shouldEmit =
        lastReportedFraction < 0
        || (fraction - lastReportedFraction) >= 0.01
        || (now - lastReportedTime) >= 0.1
      let rate = smoothedRate
      if shouldEmit {
        lastReportedFraction = fraction
        lastReportedTime = now
      }
      lock.unlock()

      if shouldEmit {
        onProgress(
          AppUpdateDownloadProgress(
            fraction: fraction, bytesWritten: totalBytesWritten,
            totalBytes: total, bytesPerSecond: rate))
      }
    }

    func urlSession(
      _ session: URLSession, downloadTask: URLSessionDownloadTask,
      didFinishDownloadingTo location: URL
    ) {
      if let http = downloadTask.response as? HTTPURLResponse,
        !(200..<300).contains(http.statusCode)
      {
        try? FileManager.default.removeItem(at: location)
        finish(.failure(AppUpdateError.invalidFeed))
        return
      }
      do {
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: location, to: destination)
        try? FileManager.default.setAttributes(
          [.posixPermissions: 0o600], ofItemAtPath: destination.path)
        lock.lock()
        movedDestination = true
        let total = expectedSize > 0 ? expectedSize : downloadTask.countOfBytesReceived
        let rate = smoothedRate
        lock.unlock()
        onProgress(
          AppUpdateDownloadProgress(
            fraction: 0.99, bytesWritten: total, totalBytes: total, bytesPerSecond: rate))
      } catch {
        finish(.failure(error))
      }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      if let error {
        finish(.failure(error))
        return
      }
      lock.lock()
      let ok = movedDestination
      lock.unlock()
      if ok {
        finish(.success(()))
      } else {
        finish(.failure(AppUpdateError.invalidFeed))
      }
    }
  }
}
