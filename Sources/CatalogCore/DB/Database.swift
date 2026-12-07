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
    guard let inspection = try CatalogFile.inspect(at: url) else {
      throw CatalogFileError.unreadable(path: url.path, reason: "it is being changed")
    }
    let state: CatalogFile.State
    switch inspection {
    case .missing: state = .missing
    case .empty: state = .empty
    case .catalog: state = .catalog
    }
    let warning = try DatabasePathSafety.prepareToOpen(
      at: url, creating: createIfNeeded && state != .catalog)
    if case let .catalog(appliedMigrations) = inspection {
      try CatalogLibrary.refuseUnusable(at: url, appliedMigrations: appliedMigrations)
    }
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
      if !db.configuration.readonly {
        try db.execute(sql: "PRAGMA synchronous = NORMAL")
      }
      try db.execute(sql: "PRAGMA cache_size = -64000")
      try db.execute(sql: "PRAGMA temp_store = MEMORY")
      try db.execute(sql: "PRAGMA mmap_size = 268435456")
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
    let known = migrator.migrations
    let knownSet = Set(known)
    let (applied, hasNullProjectBackend) = try database.read { db -> (Set<String>, Bool) in
      let applied = try migrator.appliedIdentifiers(db)
      let unknown = applied.subtracting(knownSet)
      guard unknown.isEmpty else {
        throw NewerCatalogError(unknownMigrations: unknown.sorted())
      }
      guard applied == knownSet else {
        return (applied, false)
      }
      let hasNull =
        try Int.fetchOne(db, sql: "SELECT 1 FROM project WHERE backend_id IS NULL LIMIT 1") != nil
      return (applied, hasNull)
    }

    if applied == knownSet {
      if hasNullProjectBackend {
        try CatalogConfiguration.fillMissingProjectBackends(in: database)
      }
      return
    }

    let beforeVersion = schemaVersion(for: applied, in: known)
    try migrator.migrate(database)
    try CatalogConfiguration.fillMissingProjectBackends(in: database)
    let (afterApplied, hasRunTable) = try database.read { db in
      (try migrator.appliedIdentifiers(db), try db.tableExists("run"))
    }
    let afterVersion = schemaVersion(for: afterApplied, in: known)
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
      var events: [RunEvent] = [
        .activityStarted(ActivityStartedEvent(subject: "schema", detail: subject))
      ]
      for identifier in appliedNow {
        events.append(
          .maintenanceItem(MaintenanceItemEvent(verb: "Applied", object: identifier, level: .info)))
      }
      events.append(.activityFinished(ActivityFinishedEvent(detail: subject)))
      try RunLog.append(events, to: runID, in: database, now: now)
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
