import Darwin
import Foundation
import SQLite3

/// Shared data directory resolution matching Go daemon & DashboardDigest.
public enum PaxDataDirectory {
  public static func rootURL() -> URL? {
    if let custom = ProcessInfo.processInfo.environment["PAX_DATA_DIR"], !custom.isEmpty {
      return URL(fileURLWithPath: custom, isDirectory: true)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Pax Connect", isDirectory: true)
  }

  public static var directSQLiteDisabled: Bool {
    ProcessInfo.processInfo.environment["PAX_DISABLE_DIRECT_SQLITE"] == "1"
  }
}

/// Short-lived, read-only libsqlite3 WAL connection actor (Pax Connect 2.0 M2).
/// Never holds a transaction open across awaits, preventing WAL checkpoint starvation.
public actor PaxSQLiteReader {
  private final class HandleBox: @unchecked Sendable {
    var pointer: OpaquePointer?
    deinit {
      if let pointer {
        sqlite3_close_v2(pointer)
      }
    }
  }

  private let path: String
  private let mmapBytes: Int
  private let box = HandleBox()
  private var openedInode: ino_t = 0
  private var idleShrinkTask: Task<Void, Never>?

  public init(path: String, mmapBytes: Int = 33_554_432) {
    self.path = path
    self.mmapBytes = mmapBytes
  }

  /// Executes a synchronous, short-lived read closure against the read-only SQLite handle.
  /// Automatically reopens if the underlying database file was replaced (inode change).
  public func withDatabase<T: Sendable>(
    _ body: (OpaquePointer) throws -> T
  ) throws -> T? {
    guard !PaxDataDirectory.directSQLiteDisabled else { return nil }
    // Cold-start WAL guard: when a WAL-mode database exists cleanly on disk without a `-shm`
    // or `-wal` sidecar (e.g. after clean shutdown or sqlite3 .backup before any writer opens
    // it), SQLITE_OPEN_READONLY fails with SQLITE_CANTOPEN (14). Use an uncached one-shot
    // `immutable=1` handle so cold-start UI renders immediately, then automatically switch to
    // the cached WAL handle as soon as a writer creates `-shm`.
    if shouldUseColdStartImmutableRead() {
      close()
      return try withOneShotImmutableDatabase(body)
    }
    guard let handle = openOrRefresh() else { return nil }
    scheduleIdleShrink()
    return try body(handle)
  }

  private func shouldUseColdStartImmutableRead() -> Bool {
    var st = stat()
    guard stat(path, &st) == 0 else { return false }
    let hasSHM = access(path + "-shm", F_OK) == 0
    let hasWAL = access(path + "-wal", F_OK) == 0
    return !hasSHM && !hasWAL
  }

  private func withOneShotImmutableDatabase<T: Sendable>(
    _ body: (OpaquePointer) throws -> T
  ) throws -> T? {
    let uri = URL(fileURLWithPath: path).absoluteString + "?mode=ro&immutable=1"
    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI
    let rc = sqlite3_open_v2(uri, &handle, flags, nil)
    guard rc == SQLITE_OK, let opened = handle else {
      if let handle { sqlite3_close_v2(handle) }
      return nil
    }
    defer { sqlite3_close_v2(opened) }
    _ = sqlite3_exec(opened, "PRAGMA query_only = 1; PRAGMA temp_store = MEMORY;", nil, nil, nil)
    return try body(opened)
  }

  /// Returns unused SQLite page cache memory to macOS (M1/M2 idle budget).
  public func shrinkMemory() {
    idleShrinkTask?.cancel()
    idleShrinkTask = nil
    guard let db = box.pointer else { return }
    _ = sqlite3_exec(db, "PRAGMA shrink_memory;", nil, nil, nil)
  }

  /// Explicitly closes the read-only handle.
  public func close() {
    idleShrinkTask?.cancel()
    idleShrinkTask = nil
    if let db = box.pointer {
      sqlite3_close_v2(db)
      box.pointer = nil
      openedInode = 0
    }
  }

  private func scheduleIdleShrink() {
    idleShrinkTask?.cancel()
    idleShrinkTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(10))
      guard !Task.isCancelled else { return }
      await self?.shrinkMemory()
    }
  }

  private func openOrRefresh() -> OpaquePointer? {
    var st = stat()
    guard stat(path, &st) == 0 else {
      close()
      return nil
    }
    if let db = box.pointer, openedInode == st.st_ino {
      return db
    }
    close()

    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
    let rc = sqlite3_open_v2(path, &handle, flags, nil)
    guard rc == SQLITE_OK, let opened = handle else {
      if let handle { sqlite3_close_v2(handle) }
      return nil
    }

    let pragmas = """
      PRAGMA query_only = 1;
      PRAGMA busy_timeout = 500;
      PRAGMA cache_size = -2048;
      PRAGMA temp_store = MEMORY;
      PRAGMA mmap_size = \(mmapBytes);
      """
    _ = sqlite3_exec(opened, pragmas, nil, nil, nil)

    box.pointer = opened
    openedInode = st.st_ino
    return opened
  }
}

enum PaxSQLiteColumn {
  @inline(__always)
  static func string(_ stmt: OpaquePointer, _ index: Int32) -> String {
    guard let cstr = sqlite3_column_text(stmt, index) else { return "" }
    return String(cString: cstr)
  }

  @inline(__always)
  static func int64(_ stmt: OpaquePointer, _ index: Int32) -> Int64 {
    sqlite3_column_int64(stmt, index)
  }

  @inline(__always)
  static func int(_ stmt: OpaquePointer, _ index: Int32) -> Int {
    Int(sqlite3_column_int64(stmt, index))
  }

  @inline(__always)
  static func double(_ stmt: OpaquePointer, _ index: Int32) -> Double {
    sqlite3_column_double(stmt, index)
  }
}
