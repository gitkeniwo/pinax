import Foundation
@testable import PinaxUI

/// A sync tool that answers from a script and keeps what it was asked. It
/// starts no process.
final class FakeSyncTool: SyncToolRunning, @unchecked Sendable {
  struct Call: Equatable {
    var arguments: [String]
    var input: String?
  }

  typealias Answer = @Sendable (Call) async throws -> SyncToolOutput

  let isInstalled: Bool
  private let lock = NSLock()
  private var made: [Call] = []
  private let answer: Answer

  init(isInstalled: Bool = true, answer: @escaping Answer) {
    self.isInstalled = isInstalled
    self.answer = answer
  }

  var calls: [Call] { lock.withLock { made } }

  func run(_ arguments: [String], input: Data?, timeout: TimeInterval) async throws
    -> SyncToolOutput
  {
    let call = Call(arguments: arguments, input: input.map { String(decoding: $0, as: UTF8.self) })
    lock.withLock { made.append(call) }
    return try await answer(call)
  }

  /// `status --json` of a library that syncs; `fields` replaces or adds.
  static func status(_ fields: [String: Any?] = [:]) -> SyncToolOutput {
    var status: [String: Any] = [
      "libraryName": "Pinax", "catalogPath": "/tmp/library/catalog.sqlite", "bucket": "pinax-sync",
      "agent": "loaded", "checkedAt": "2026-08-01T10:05:00Z", "waiting": 0,
      "snapshot": ["seq": 7, "byteSize": 12_400_000, "createdAt": "2026-08-01T10:00:00Z"],
    ]
    for (key, value) in fields { status[key] = value }
    let data = try! JSONSerialization.data(withJSONObject: status)
    return SyncToolOutput(status: 0, output: String(decoding: data, as: UTF8.self))
  }

  static func refusal(_ message: String) -> SyncToolOutput {
    SyncToolOutput(status: 1, output: #"{"error":"\#(message)"}"#)
  }
}
