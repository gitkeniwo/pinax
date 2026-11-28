import Foundation
import GRDB

public typealias CatalogDatabasePool = DatabasePool

public enum Database {
  public static func open(
    at databaseURL: URL? = nil,
    onLocationWarning: (DatabaseLocationWarning) -> Void = { _ in }
  ) throws -> DatabasePool {
    let url = (databaseURL ?? DBLocation.locate()).standardizedFileURL
    if let warning = try DatabasePathSafety.prepareToOpen(at: url) {
      onLocationWarning(warning)
    }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    var configuration = Configuration()
    configuration.busyMode = .timeout(5)
    configuration.foreignKeysEnabled = true
    configuration.journalMode = .wal
    configuration.prepareDatabase { db in
      db.add(function: AssetSource.sqlFunction)
      db.add(function: DomainLinks.sqlFunction)
    }
    return try DatabasePool(path: url.path, configuration: configuration)
  }

  /// Brings the schema up to date, then fills in what a catalog with one
  /// backend leaves no choice about. A catalog that a newer version of Pinax
  /// migrated is refused with `NewerCatalogError` before anything is
  /// written to it: this version does not know what its writes would leave
  /// out. Every caller migrates before it reads or writes.
  public static func migrate(_ database: DatabasePool) throws {
    let applied = try database.read { try migrator.appliedIdentifiers($0) }
    let unknown = applied.subtracting(migrator.migrations)
    guard unknown.isEmpty else {
      throw NewerCatalogError(unknownMigrations: unknown.sorted())
    }
    try migrator.migrate(database)
    try CatalogConfiguration.fillMissingProjectBackends(in: database)
  }
}

/// The catalog holds migrations this version of Pinax does not have.
public struct NewerCatalogError: Error, Equatable, LocalizedError, CustomStringConvertible {
  public let unknownMigrations: [String]

  public var description: String {
    "This catalog was created by a newer version of Pinax "
      + "(\(unknownMigrations.joined(separator: ", "))). Update Pinax to use it."
  }

  public var errorDescription: String? { description }
}
