import Foundation
import GRDB

/// Tells whether the catalog was committed to since the last time it was
/// asked, by SQLite's `PRAGMA data_version`. The value belongs to one
/// connection and moves for every other connection's commits — the app's own
/// included — so this keeps a read-only connection of its own open.
@MainActor
final class CatalogChangeWatcher {
  private let connection: DatabaseQueue
  private var version: Int

  init(path: String) throws {
    var configuration = GRDB.Configuration()
    configuration.readonly = true
    connection = try DatabaseQueue(path: path, configuration: configuration)
    version = try Self.dataVersion(connection)
  }

  /// True once per batch of commits. A failed read is no change.
  func consumeChange() -> Bool {
    guard let current = try? Self.dataVersion(connection), current != version else { return false }
    version = current
    return true
  }

  private static func dataVersion(_ connection: DatabaseQueue) throws -> Int {
    try connection.inDatabase { try Int.fetchOne($0, sql: "PRAGMA data_version") ?? 0 }
  }
}
