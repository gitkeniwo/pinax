import Foundation
import GRDB

/// Tells whether another process committed to the catalog since the last time
/// it was asked, by SQLite's `PRAGMA data_version`. The value does not move for
/// commits of the connection that asks, so asking the pool's writer leaves the
/// app's own commits out.
@MainActor
final class CatalogChangeWatcher {
  private let database: DatabasePool
  private var version: Int

  init(database: DatabasePool) throws {
    self.database = database
    version = try database.writeWithoutTransaction(Self.dataVersion)
  }

  /// True once per batch of commits. A failed read is no change.
  func consumeChange() async -> Bool {
    guard let current = try? await database.writeWithoutTransaction(Self.dataVersion),
      current != version
    else { return false }
    version = current
    return true
  }

  private nonisolated static func dataVersion(_ connection: GRDB.Database) throws -> Int {
    try Int.fetchOne(connection, sql: "PRAGMA data_version") ?? 0
  }
}
