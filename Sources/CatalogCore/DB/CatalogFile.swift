import Foundation
import SQLite3

/// Why the file at a catalog's path cannot be used as one. The file is left
/// exactly as it was.
public enum CatalogFileError: Error, Equatable, LocalizedError, CustomStringConvertible {
  case missing(path: String)
  /// An empty file, or a SQLite database without any table.
  case notSetUp(path: String)
  case notSQLite(path: String)
  /// A SQLite database that belongs to another program.
  case notPinax(path: String)
  case unreadable(path: String, reason: String)

  public var description: String {
    switch self {
    case let .missing(path):
      return "There is no Pinax catalog at \(path). Run: pinax init"
    case let .notSetUp(path):
      return "The file at \(path) is empty, not a Pinax catalog yet. Run: pinax init"
    case let .notSQLite(path):
      return "\(path) is not a SQLite database. Pinax left it unchanged."
    case let .notPinax(path):
      return "\(path) is a database of another program, not a Pinax catalog. Pinax left it unchanged."
    case let .unreadable(path, reason):
      return "Could not read \(path): \(reason). Pinax left it unchanged."
    }
  }

  public var errorDescription: String? { description }
}

/// Looks at a file before it is opened as a catalog. Opening one switches it
/// to WAL, which already writes to the file, so this never opens it normally.
public enum CatalogFile {
  public enum State: Equatable, Sendable {
    case missing
    /// Nothing in it yet: a new catalog can be created there.
    case empty
    case catalog
  }

  public static func state(at databaseURL: URL) throws -> State {
    let path = databaseURL.path
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
      return .missing
    }
    guard !isDirectory.boolValue else { throw CatalogFileError.notSQLite(path: path) }
    let header: Data
    do {
      let file = try FileHandle(forReadingFrom: databaseURL)
      defer { try? file.close() }
      header = try file.read(upToCount: magic.count) ?? Data()
    } catch {
      throw CatalogFileError.unreadable(path: path, reason: error.localizedDescription)
    }
    if header.isEmpty { return .empty }
    guard header == magic else { throw CatalogFileError.notSQLite(path: path) }

    // SQLite names -wal after the file a symbolic link leads to.
    let databaseURL = databaseURL.resolvingSymlinksInPath()
    // `immutable` takes no lock and touches neither -wal nor -shm, but it
    // does not see what is only in the -wal.
    let direct = Result { try contents(of: databaseURL, immutable: true, reportedAs: path) }
    if case .success(.catalog) = direct { return .catalog }
    guard hasWAL(databaseURL) else { return try direct.get().state(path: path) }
    return try contentsOfCopy(of: databaseURL, reportedAs: path).state(path: path)
  }

  private enum Contents {
    case empty, catalog, other

    func state(path: String) throws -> State {
      switch self {
      case .empty: return .empty
      case .catalog: return .catalog
      case .other: throw CatalogFileError.notPinax(path: path)
      }
    }
  }

  private static let magic = Data("SQLite format 3\0".utf8)

  private static func walURL(_ databaseURL: URL) -> URL {
    URL(fileURLWithPath: databaseURL.path + "-wal")
  }

  private static func hasWAL(_ databaseURL: URL) -> Bool {
    let attributes = try? FileManager.default.attributesOfItem(atPath: walURL(databaseURL).path)
    return ((attributes?[.size] as? NSNumber)?.int64Value ?? 0) > 0
  }

  private static func contentsOfCopy(
    of databaseURL: URL, reportedAs path: String
  ) throws -> Contents {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-inspect-\(UUID().uuidString)", isDirectory: true)
    let copy = directory.appendingPathComponent("copy.sqlite")
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try FileManager.default.copyItem(at: databaseURL, to: copy)
      try FileManager.default.copyItem(at: walURL(databaseURL), to: walURL(copy))
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw CatalogFileError.unreadable(path: path, reason: error.localizedDescription)
    }
    defer { try? FileManager.default.removeItem(at: directory) }
    return try contents(of: copy, immutable: false, reportedAs: path)
  }

  private static func contents(
    of url: URL, immutable: Bool, reportedAs path: String
  ) throws -> Contents {
    var connection: OpaquePointer?
    defer { sqlite3_close_v2(connection) }
    func check(_ code: Int32) throws {
      guard code != SQLITE_OK, code != SQLITE_ROW, code != SQLITE_DONE else { return }
      if code & 0xff == SQLITE_NOTADB { throw CatalogFileError.notSQLite(path: path) }
      throw CatalogFileError.unreadable(
        path: path, reason: String(cString: sqlite3_errstr(code)))
    }
    func strings(_ sql: String) throws -> Set<String> {
      var statement: OpaquePointer?
      defer { sqlite3_finalize(statement) }
      try check(sqlite3_prepare_v2(connection, sql, -1, &statement, nil))
      var values: Set<String> = []
      while true {
        let code = sqlite3_step(statement)
        try check(code)
        guard code == SQLITE_ROW else { return values }
        if let text = sqlite3_column_text(statement, 0) { values.insert(String(cString: text)) }
      }
    }

    let flags = (immutable ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_URI
    let name = url.absoluteString + (immutable ? "?immutable=1" : "")
    try check(sqlite3_open_v2(name, &connection, flags, nil))

    let names = try strings("SELECT name FROM sqlite_master WHERE name NOT LIKE 'sqlite^_%' ESCAPE '^'")
    if names.isEmpty { return .empty }
    guard names.contains("grdb_migrations") else { return .other }
    let migrations = try strings("SELECT identifier FROM grdb_migrations")
    // What an `init` that was interrupted before its first migration leaves.
    if names == ["grdb_migrations"], migrations.isEmpty { return .empty }
    // Other GRDB programs have the same migrations table, and may well name
    // their first migration alike.
    let isPinax = migrations.contains("v1_initial") && names.isSuperset(of: ["backend", "asset"])
    return isPinax ? .catalog : .other
  }
}
