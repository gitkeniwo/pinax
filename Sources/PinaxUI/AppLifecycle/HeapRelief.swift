import Darwin
import Foundation

/// Hands the allocator's free pages back to the system a moment after the
/// app drops to menu-bar-only. Closing the windows frees their view graphs,
/// but the allocator keeps the emptied pages dirty, and they count against
/// the app's footprint until memory pressure asks for them; this asks
/// first. Only free memory is returned, so nothing is lost.
@MainActor
final class HeapRelief {
  /// Long enough for the closed windows' content to be torn down.
  nonisolated static let delay: Duration = .seconds(3)

  private var pending: Task<Void, Never>?
  private let relieve: @Sendable () -> Void

  init(relieve: @escaping @Sendable () -> Void = { _ = malloc_zone_pressure_relief(nil, 0) }) {
    self.relieve = relieve
  }

  /// Relieves once after `delay`; a later call restarts the wait.
  func schedule(after delay: Duration = HeapRelief.delay) {
    pending?.cancel()
    pending = Task { [relieve] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      relieve()
    }
  }

  /// The app came back to the front before the wait ended.
  func cancel() {
    pending?.cancel()
    pending = nil
  }
}
