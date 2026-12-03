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
  /// The catalog, or the folder it is in, cannot be written to.
  case readOnly(path: String)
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
    case let .readOnly(path):
      return "\(path) is read-only, so Pinax cannot open the catalog. Pinax left it unchanged."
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
    return try withCopy(of: databaseURL, reportedAs: path) {
      try contents(of: $0, immutable: false, reportedAs: path)
    }.state(path: path)
  }

  /// The Keychain entries the catalog's backends use, without writing to the
  /// file, its -wal or its -shm. Throws when that cannot be read for certain,
  /// also while another program is changing the catalog.
  public static func keychainReferences(at databaseURL: URL) throws -> Set<String> {
    let path = databaseURL.path
    let databaseURL = databaseURL.resolvingSymlinksInPath()
    for _ in 0..<3 {
      let before = try fingerprint(of: databaseURL, reportedAs: path)
      // A rollback journal left behind: the file alone may be half-written.
      guard size(databaseURL, "-journal") == 0 else {
        throw CatalogFileError.unreadable(path: path, reason: "it was not closed properly")
      }
      let references = Result {
        hasWAL(databaseURL)
          ? try withCopy(of: databaseURL, reportedAs: path) {
            try keychainReferences(of: $0, immutable: false, reportedAs: path)
          }
          : try keychainReferences(of: databaseURL, immutable: true, reportedAs: path)
      }
      if try fingerprint(of: databaseURL, reportedAs: path) == before { return try references.get() }
    }
    throw CatalogFileError.unreadable(path: path, reason: "it is being changed")
  }

  /// The migrations a catalog has had, without writing to the file, its -wal
  /// or its -shm; nil when another program keeps changing it.
  static func appliedMigrations(at databaseURL: URL) throws -> Set<String>? {
    let path = databaseURL.path
    let databaseURL = databaseURL.resolvingSymlinksInPath()
    for _ in 0..<3 {
      let before = try checkpointMark(of: databaseURL, reportedAs: path)
      let migrations = Result {
        hasWAL(databaseURL) || size(databaseURL, "-journal") > 0
          ? try withCopy(of: databaseURL, reportedAs: path) {
            try appliedMigrations(of: $0, immutable: false, reportedAs: path)
          }
          : try appliedMigrations(of: databaseURL, immutable: true, reportedAs: path)
      }
      if try checkpointMark(of: databaseURL, reportedAs: path) == before {
        return try migrations.get()
      }
    }
    return nil
  }

  private static func appliedMigrations(
    of url: URL, immutable: Bool, reportedAs path: String
  ) throws -> Set<String> {
    try withStrings(in: url, immutable: immutable, reportedAs: path) { strings in
      guard try contents(strings) == .catalog else { throw CatalogFileError.notPinax(path: path) }
      return try strings("SELECT identifier FROM grdb_migrations")
    }
  }

  /// Changes whenever a copy of the database and then its -wal could mix two
  /// states: after a checkpoint, or once the -wal starts over. Transactions
  /// added to the -wal do no harm, so a catalog in use can be read.
  private static func checkpointMark(
    of databaseURL: URL, reportedAs path: String
  ) throws -> [Data] {
    let file = try fingerprint(of: databaseURL, suffixes: [""], reportedAs: path)
    let wal = try? FileHandle(forReadingFrom: walURL(databaseURL))
    defer { try? wal?.close() }
    return [Data("\(file)".utf8), (try? wal?.read(upToCount: 32)) ?? Data()]
  }

  private static func keychainReferences(
    of url: URL, immutable: Bool, reportedAs path: String
  ) throws -> Set<String> {
    try withStrings(in: url, immutable: immutable, reportedAs: path) { strings in
      guard try contents(strings) == .catalog else { throw CatalogFileError.notPinax(path: path) }
      return try strings("SELECT keychain_ref FROM backend")
    }
  }

  /// Changes whenever the database or its -wal is written or replaced.
  private static func fingerprint(
    of databaseURL: URL, suffixes: [String] = ["", "-wal"], reportedAs path: String
  ) throws -> [Int64] {
    var parts: [Int64] = []
    for suffix in suffixes {
      var info = stat()
      guard stat(databaseURL.path + suffix, &info) == 0 else {
        if suffix.isEmpty { throw CatalogFileError.missing(path: path) }
        parts.append(-1)
        continue
      }
      parts += [
        Int64(info.st_dev), Int64(bitPattern: info.st_ino), Int64(info.st_size),
        Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec),
      ]
    }
    return parts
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
    size(databaseURL, "-wal") > 0
  }

  private static func size(_ databaseURL: URL, _ suffix: String) -> Int64 {
    let attributes = try? FileManager.default.attributesOfItem(atPath: databaseURL.path + suffix)
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
  }

  private static func withCopy<T>(
    of databaseURL: URL, reportedAs path: String, _ body: (URL) throws -> T
  ) throws -> T {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-inspect-\(UUID().uuidString)", isDirectory: true)
    let copy = directory.appendingPathComponent("copy.sqlite")
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      for suffix in ["", "-wal", "-journal"] where suffix.isEmpty || size(databaseURL, suffix) > 0 {
        let target = copy.path + suffix
        try FileManager.default.copyItem(atPath: databaseURL.path + suffix, toPath: target)
        // A locked or read-only original must not make the copy so.
        chflags(target, 0)
        chmod(target, 0o600)
      }
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw CatalogFileError.unreadable(path: path, reason: error.localizedDescription)
    }
    defer { try? FileManager.default.removeItem(at: directory) }
    return try body(copy)
  }

  private static func contents(
    of url: URL, immutable: Bool, reportedAs path: String
  ) throws -> Contents {
    try withStrings(in: url, immutable: immutable, reportedAs: path) { try contents($0) }
  }

  /// Opens `url` and hands over a query for one column of text.
  private static func withStrings<T>(
    in url: URL, immutable: Bool, reportedAs path: String,
    _ body: ((String) throws -> Set<String>) throws -> T
  ) throws -> T {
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
    return try body(strings)
  }

  private static func contents(_ strings: (String) throws -> Set<String>) throws -> Contents {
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
