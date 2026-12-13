import Foundation
@testable import PinaxUI
import Testing

@MainActor
@Suite struct HeapReliefTests {
  final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
  }

  @Test("Relieves once after the wait; a later call restarts it")
  func relievesOnceAfterDelay() async throws {
    let counter = Counter()
    let relief = HeapRelief(relieve: { counter.increment() })
    relief.schedule(after: .milliseconds(100))
    relief.schedule(after: .milliseconds(100))
    #expect(counter.count == 0)
    let deadline = ContinuousClock.now + .seconds(5)
    while counter.count == 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(200))
    #expect(counter.count == 1)
  }

  @Test("Coming back before the wait ends relieves nothing")
  func cancelStopsRelief() async throws {
    let counter = Counter()
    let relief = HeapRelief(relieve: { counter.increment() })
    relief.schedule(after: .milliseconds(100))
    relief.cancel()
    try await Task.sleep(for: .milliseconds(300))
    #expect(counter.count == 0)
  }
}
