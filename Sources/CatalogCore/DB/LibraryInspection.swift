import Foundation

/// What is at a library's path, found out without opening it as one.
public struct LibraryInspection: Equatable, Sendable {
  public enum Condition: Equatable, Sendable {
    case current
    /// Opening applies these migrations, after which older versions of Pinax
    /// refuse the library.
    case older(pendingMigrations: [String])
    case newer(unknownMigrations: [String])
    case missing
    case notLibrary(NotLibrary)
    /// The folder that holds the database.
    case readOnlyFolder
    /// The database, or the -wal or -shm next to it, by name.
    case readOnlyFile(name: String)
    case unreadable(reason: String)
  }

  public enum NotLibrary: Equatable, Sendable {
    /// The folder is there, but has no `catalog.sqlite`.
    case noCatalog
    /// An empty file, or a SQLite database without any table.
    case empty
    case notSQLite
    /// A SQLite database that belongs to another program.
    case otherDatabase
  }

  /// The library's database: the file that was chosen, or `catalog.sqlite` in
  /// the folder that was.
  public let databaseURL: URL
  public let condition: Condition
  /// Why a new library is refused there. An existing one opens after a warning.
  public let hazard: LibraryLocationHazard?

  /// Whether Pinax can open it, perhaps after asking.
  public var canOpen: Bool {
    switch condition {
    case .current, .older: return true
    default: return false
    }
  }
}

public enum CatalogLibrary {
  /// Looks at a folder, meaning its `catalog.sqlite`, or at a database file.
  ///
  /// Writes nothing there: not to the database, its -wal or its -shm, and no
  /// new file. A database with a -wal is read from a temporary copy, so this
  /// may take a moment; do not call it on the main thread. Do not use it on a
  /// library this process has open either: reading the file and closing it
  /// again drops the locks SQLite holds on it, as POSIX locks work.
  public static func inspect(
    _ url: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    probe: LocationProbe = .system
  ) -> LibraryInspection {
    let databaseURL = DBLocation.databaseURL(inLibrary: url)
    var condition = condition(of: databaseURL)
    if condition == .missing, isDirectory(url) { condition = .notLibrary(.noCatalog) }
    return LibraryInspection(
      databaseURL: databaseURL,
      condition: condition,
      hazard: DatabasePathSafety.hazard(
        at: databaseURL, homeDirectory: homeDirectory, probe: probe))
  }

  /// Throws what makes an existing catalog impossible to open, before
  /// anything there is written to.
  static func refuseUnusable(
    at databaseURL: URL,
    appliedMigrations: Set<String>?
  ) throws {
    // While another program keeps changing the catalog, `migrate` still
    // refuses a newer one.
    let applied = appliedMigrations ?? []
    let unknown = applied.subtracting(Database.migrator.migrations)
    guard unknown.isEmpty else { throw NewerCatalogError(unknownMigrations: unknown.sorted()) }
    if let item = readOnlyItem(of: databaseURL) {
      throw CatalogFileError.readOnly(path: item.url.path)
    }
  }

  private static func condition(of databaseURL: URL) -> LibraryInspection.Condition {
    do {
      guard let inspection = try CatalogFile.inspect(at: databaseURL) else {
        return .unreadable(reason: "it is being changed")
      }
      let applied: Set<String>
      switch inspection {
      case .missing: return .missing
      case .empty: return .notLibrary(.empty)
      case let .catalog(migrations):
        guard let migrations else { return .unreadable(reason: "it is being changed") }
        applied = migrations
      }
      let known = Database.migrator.migrations
      let unknown = applied.subtracting(known)
      if !unknown.isEmpty { return .newer(unknownMigrations: unknown.sorted()) }
      if let item = readOnlyItem(of: databaseURL) {
        return item.isFolder
          ? .readOnlyFolder : .readOnlyFile(name: item.url.lastPathComponent)
      }
      let pending = known.filter { !applied.contains($0) }
      return pending.isEmpty ? .current : .older(pendingMigrations: pending)
    } catch let error as CatalogFileError {
      switch error {
      case .missing: return .missing
      case .notSetUp: return .notLibrary(.empty)
      case .notSQLite: return .notLibrary(.notSQLite)
      case .notPinax: return .notLibrary(.otherDatabase)
      case let .readOnly(path):
        return .readOnlyFile(name: URL(fileURLWithPath: path).lastPathComponent)
      case let .unreadable(_, reason): return .unreadable(reason: reason)
      }
    } catch {
      return .unreadable(reason: error.localizedDescription)
    }
  }

  /// What keeps a catalog from being written. SQLite puts the -wal and -shm
  /// next to the file a symbolic link leads to.
  private static func readOnlyItem(of databaseURL: URL) -> (url: URL, isFolder: Bool)? {
    let file = databaseURL.resolvingSymlinksInPath()
    let folder = file.deletingLastPathComponent()
    let manager = FileManager.default
    guard manager.isWritableFile(atPath: folder.path) else { return (folder, true) }
    for suffix in ["", "-wal", "-shm"] {
      let path = file.path + suffix
      if manager.fileExists(atPath: path), !manager.isWritableFile(atPath: path) {
        return (URL(fileURLWithPath: path), false)
      }
    }
    return nil
  }

  private static func isDirectory(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
      && isDirectory.boolValue
  }
}
