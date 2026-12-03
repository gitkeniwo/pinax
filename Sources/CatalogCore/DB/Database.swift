import Foundation
import GRDB

public typealias CatalogDatabasePool = DatabasePool

public enum Database {
  /// - Parameter createIfNeeded: false refuses a missing or empty file with
  ///   `CatalogFileError`, creating neither it nor its directory.
  ///
  /// A file that is something other than a Pinax catalog, one a newer version
  /// made and one that cannot be written to are always refused, before
  /// anything is written.
  public static func open(
    at databaseURL: URL? = nil,
    createIfNeeded: Bool = true,
    onLocationWarning: (DatabaseLocationWarning) -> Void = { _ in }
  ) throws -> DatabasePool {
    let url = (databaseURL ?? DBLocation.locate()).standardizedFileURL
    let state = try CatalogFile.state(at: url)
    let warning = try DatabasePathSafety.prepareToOpen(
      at: url, creating: createIfNeeded && state != .catalog)
    if state == .catalog { try CatalogLibrary.refuseUnusable(at: url) }
    if !createIfNeeded {
      switch state {
      case .missing: throw CatalogFileError.missing(path: url.path)
      case .empty: throw CatalogFileError.notSetUp(path: url.path)
      case .catalog: break
      }
    }
    if let warning { onLocationWarning(warning) }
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
    let beforeVersion = schemaVersion(for: applied, in: migrator.migrations)
    try migrator.migrate(database)
    try CatalogConfiguration.fillMissingProjectBackends(in: database)
    let (afterApplied, hasRunTable) = try database.read { db in
      (try migrator.appliedIdentifiers(db), try db.tableExists("run"))
    }
    let afterVersion = schemaVersion(for: afterApplied, in: migrator.migrations)
    if beforeVersion > 0 && afterVersion > beforeVersion && hasRunTable {
      let appliedNow = migrator.migrations.filter { !applied.contains($0) && afterApplied.contains($0) }
      let subject = "v\(beforeVersion) → v\(afterVersion)"
      let now = Date()
      let runID = try RunLog.start(
        kind: .dbUpgrade,
        dryRun: false,
        params: ActivityRunParams(subject: subject),
        in: database,
        now: now
      )
      try RunLog.append(
        .activityStarted(ActivityStartedEvent(subject: "schema", detail: subject)),
        to: runID,
        in: database,
        now: now
      )
      for identifier in appliedNow {
        try RunLog.append(
          .maintenanceItem(MaintenanceItemEvent(verb: "Applied", object: identifier, level: .info)),
          to: runID,
          in: database,
          now: now
        )
      }
      try RunLog.append(
        .activityFinished(ActivityFinishedEvent(detail: subject)),
        to: runID,
        in: database,
        now: now
      )
      try RunLog.finish(
        runID,
        state: .finished,
        summary: MaintenanceRunSummary(ok: appliedNow.count, detail: subject),
        in: database,
        now: now
      )
    }
  }

  private static func schemaVersion(for applied: Set<String>, in migrations: [String]) -> Int {
    guard let index = migrations.lastIndex(where: { applied.contains($0) }) else {
      return 0
    }
    return index + 1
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
