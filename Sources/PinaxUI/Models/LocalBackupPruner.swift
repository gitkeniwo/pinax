import CatalogCore
import Foundation

/// Deletes compress backups older than Settings ▸ Drop Zone ▸ Keep
/// originals for: once as the app starts, then once a day while it runs.
@MainActor
final class LocalBackupPruner {
  private let store: LocalBackupStore
  private let retention: @MainActor () -> TimeInterval
  private let interval: TimeInterval
  private let sleep: @Sendable (TimeInterval) async -> Void
  private var task: Task<Void, Never>?
  /// Each pass's deleted runs, for tests.
  private(set) var passes: [[String]] = []

  init(
    store: LocalBackupStore = LocalBackupStore(),
    retention: @escaping @MainActor () -> TimeInterval,
    interval: TimeInterval = 86_400,
    sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
  ) {
    self.store = store
    self.retention = retention
    self.interval = interval
    self.sleep = sleep
  }

  /// Prunes now, then every `interval`, until `stop()`.
  func start() {
    guard task == nil else { return }
    task = Task { [weak self] in
      while !Task.isCancelled {
        await self?.pruneNow()
        guard let interval = self?.interval, let sleep = self?.sleep else { return }
        await sleep(interval)
      }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
  }

  /// One pass, off the main thread.
  @discardableResult
  func pruneNow(now: Date = Date()) async -> [String] {
    let store = self.store
    let age = retention()
    let removed = await Task.detached(priority: .utility) {
      store.prune(olderThan: age, now: now)
    }.value
    passes.append(removed)
    return removed
  }
}
