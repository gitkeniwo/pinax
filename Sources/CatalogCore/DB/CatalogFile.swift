import Darwin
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

  enum Inspection: Equatable, Sendable {
    case missing
    case empty
    case catalog(appliedMigrations: Set<String>?)
  }

  public static func state(at databaseURL: URL) throws -> State {
    guard let inspection = try inspect(at: databaseURL) else {
      throw CatalogFileError.unreadable(path: databaseURL.path, reason: "it is being changed")
    }
    switch inspection {
    case .missing: return .missing
    case .empty: return .empty
    case .catalog: return .catalog
    }
  }

  /// Inspects `databaseURL` in a single pass without modifying the file, its
  /// `-wal`, or its `-shm`. Returns `nil` when another program keeps
  /// checkpointing or modifying the file so no consistent snapshot could be read.
  static func inspect(at databaseURL: URL) throws -> Inspection? {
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
    let resolvedURL = databaseURL.resolvingSymlinksInPath()
    var sawCatalogInImmutable = false

    for _ in 0..<3 {
      let before = try checkpointMark(of: resolvedURL, reportedAs: path)
      let outcome = Result {
        if let fast = try inspectImmutableFastPath(
          resolvedURL: resolvedURL,
          reportedAs: path,
          sawCatalog: &sawCatalogInImmutable
        ) {
          return fast
        }
        return try withCopy(of: resolvedURL, reportedAs: path) { copyURL in
          try inspectCopied(at: copyURL, reportedAs: path)
        }
      }
      if try checkpointMark(of: resolvedURL, reportedAs: path) == before {
        return try outcome.get()
      }
    }
    return sawCatalogInImmutable ? .catalog(appliedMigrations: nil) : nil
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

  private static func inspectImmutableFastPath(
    resolvedURL: URL,
    reportedAs path: String,
    sawCatalog: inout Bool
  ) throws -> Inspection? {
    let hasJournal = size(resolvedURL, "-journal") > 0
    let walSize = size(resolvedURL, "-wal")
    let snapshot = try readSchemaSnapshot(of: resolvedURL, immutable: true, reportedAs: path)

    if !hasJournal && walSize == 0 {
      switch snapshot.contents {
      case .empty: return .empty
      case .other: throw CatalogFileError.notPinax(path: path)
      case .catalog: return .catalog(appliedMigrations: snapshot.migrations)
      }
    }

    guard !hasJournal, snapshot.contents == .catalog else {
      return nil
    }
    sawCatalog = true

    guard let rootPage = snapshot.grdbMigrationsRootPage,
      let pageSize = singleLeafTablePageSize(of: resolvedURL, rootPage: rootPage),
      !walTouchesSchemaOrMigrations(
        at: walURL(resolvedURL),
        expectedPageSize: pageSize,
        grdbMigrationsRootPage: rootPage
      )
    else {
      return nil
    }
    return .catalog(appliedMigrations: snapshot.migrations)
  }

  private static func inspectCopied(at url: URL, reportedAs path: String) throws -> Inspection {
    let snapshot = try readSchemaSnapshot(of: url, immutable: false, reportedAs: path)
    switch snapshot.contents {
    case .empty: return .empty
    case .other: throw CatalogFileError.notPinax(path: path)
    case .catalog: return .catalog(appliedMigrations: snapshot.migrations)
    }
  }

  private static func readSchemaSnapshot(
    of url: URL, immutable: Bool, reportedAs path: String
  ) throws -> SchemaSnapshot {
    try withConnection(in: url, immutable: immutable, reportedAs: path) { db in
      try readSchemaSnapshot(using: db)
    }
  }

  private static func readSchemaSnapshot(using db: SQLiteReader) throws -> SchemaSnapshot {
    var names: Set<String> = []
    var grdbMigrationsRootPage: Int?
    do {
      var statement: OpaquePointer?
      defer { sqlite3_finalize(statement) }
      try db.check(
        sqlite3_prepare_v2(
          db.connection,
          "SELECT name, type, rootpage FROM sqlite_master WHERE name NOT LIKE 'sqlite^_%' ESCAPE '^'",
          -1,
          &statement,
          nil
        ))
      while true {
        let code = sqlite3_step(statement)
        try db.check(code)
        guard code == SQLITE_ROW else { break }
        guard let nameText = sqlite3_column_text(statement, 0) else { continue }
        let name = String(cString: nameText)
        names.insert(name)
        if name == "grdb_migrations",
          let typeText = sqlite3_column_text(statement, 1),
          String(cString: typeText) == "table"
        {
          grdbMigrationsRootPage = Int(sqlite3_column_int64(statement, 2))
        }
      }
    }

    if names.isEmpty {
      return SchemaSnapshot(
        names: names, migrations: [], grdbMigrationsRootPage: nil, contents: .empty)
    }
    guard names.contains("grdb_migrations") else {
      return SchemaSnapshot(
        names: names, migrations: [], grdbMigrationsRootPage: nil, contents: .other)
    }
    let migrations = try db.strings("SELECT identifier FROM grdb_migrations")
    // What an `init` that was interrupted before its first migration leaves.
    if names == ["grdb_migrations"], migrations.isEmpty {
      return SchemaSnapshot(
        names: names, migrations: migrations, grdbMigrationsRootPage: nil, contents: .empty)
    }
    // Other GRDB programs have the same migrations table, and may well name
    // their first migration alike.
    let isPinax = migrations.contains("v1_initial") && names.isSuperset(of: ["backend", "asset"])
    return SchemaSnapshot(
      names: names,
      migrations: migrations,
      grdbMigrationsRootPage: grdbMigrationsRootPage,
      contents: isPinax ? .catalog : .other
    )
  }

  /// Changes whenever a copy of the database and then its -wal could mix two
  /// states: after a checkpoint, or once the -wal starts over. Transactions
  /// added to the -wal do no harm, so a catalog in use can be read.
  private static func checkpointMark(
    of databaseURL: URL, reportedAs path: String
  ) throws -> [Data] {
    let file = try fingerprint(of: databaseURL, suffixes: ["", "-journal"], reportedAs: path)
    let wal = try? FileHandle(forReadingFrom: walURL(databaseURL))
    defer { try? wal?.close() }
    return [Data("\(file)".utf8), (try? wal?.read(upToCount: 32)) ?? Data()]
  }

  private static func keychainReferences(
    of url: URL, immutable: Bool, reportedAs path: String
  ) throws -> Set<String> {
    try withConnection(in: url, immutable: immutable, reportedAs: path) { db in
      let snapshot = try readSchemaSnapshot(using: db)
      guard snapshot.contents == .catalog else { throw CatalogFileError.notPinax(path: path) }
      return try db.strings("SELECT keychain_ref FROM backend")
    }
  }

  /// Reads the database page size from the SQLite header and verifies
  /// `rootPage` is a single leaf table B-tree page (`0x0D`) with no child pages.
  static func singleLeafTablePageSize(of databaseURL: URL, rootPage: Int) -> Int? {
    guard rootPage >= 2 else { return nil }
    let fd = Darwin.open(databaseURL.path, O_RDONLY)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }

    var header = [UInt8](repeating: 0, count: 18)
    guard preadAll(fd: fd, buffer: &header, count: 18, offset: 0) else { return nil }
    let rawSize = (Int(header[16]) << 8) | Int(header[17])
    let pageSize = rawSize == 1 ? 65536 : rawSize
    guard pageSize >= 512, pageSize <= 65536, (pageSize & (pageSize - 1)) == 0 else {
      return nil
    }

    let pageOffset = Int64(rootPage - 1) * Int64(pageSize)
    var pageType: UInt8 = 0
    guard Darwin.pread(fd, &pageType, 1, off_t(pageOffset)) == 1 else { return nil }
    return pageType == 0x0D ? pageSize : nil
  }

  private enum WALFrameDecision {
    case endOfGeneration
    case touchesTarget
    case safe
  }

  /// Scans `-wal` frame headers via a read-only `mmap` (falling back to
  /// strided `pread` if `mmap` fails). Returns `true` if any valid frame in the
  /// current WAL generation touched page 1 (`sqlite_master` / schema cookie) or
  /// `grdbMigrationsRootPage`, or if the WAL header cannot be validated.
  static func walTouchesSchemaOrMigrations(
    at walURL: URL, expectedPageSize: Int, grdbMigrationsRootPage: Int
  ) -> Bool {
    let fd = Darwin.open(walURL.path, O_RDONLY)
    guard fd >= 0 else { return true }
    defer { Darwin.close(fd) }

    var info = stat()
    guard Darwin.fstat(fd, &info) == 0 else { return true }
    let walSize = Int64(info.st_size)
    guard walSize > 0, walSize >= 32 else { return true }

    let targetRootPage = UInt32(grdbMigrationsRootPage)
    if let mappedLength = Int(exactly: walSize) {
      let rawPtr = Darwin.mmap(nil, mappedLength, PROT_READ, MAP_PRIVATE, fd, 0)
      if rawPtr != MAP_FAILED, let ptr = rawPtr {
        defer { Darwin.munmap(ptr, mappedLength) }
        let bytes = UnsafeRawBufferPointer(start: ptr, count: mappedLength)
        return walBufferTouchesSchemaOrMigrations(
          bytes, expectedPageSize: expectedPageSize, targetRootPage: targetRootPage)
      }
    }

    return walPreadTouchesSchemaOrMigrations(
      fd: fd, walSize: walSize, expectedPageSize: expectedPageSize, targetRootPage: targetRootPage)
  }

  private static func walBufferTouchesSchemaOrMigrations(
    _ bytes: UnsafeRawBufferPointer, expectedPageSize: Int, targetRootPage: UInt32
  ) -> Bool {
    guard let header = validateWALHeader(bytes, expectedPageSize: expectedPageSize) else {
      return true
    }
    let frameStride = 24 + header.walPageSize
    var offset = 32
    while offset + frameStride <= bytes.count {
      switch inspectWALFrameHeader(
        bytes,
        at: offset,
        headerSalt1: header.salt1,
        headerSalt2: header.salt2,
        targetRootPage: targetRootPage
      ) {
      case .endOfGeneration: return false
      case .touchesTarget: return true
      case .safe: offset += frameStride
      }
    }
    return false
  }

  private static func walPreadTouchesSchemaOrMigrations(
    fd: Int32, walSize: Int64, expectedPageSize: Int, targetRootPage: UInt32
  ) -> Bool {
    var walHeader = [UInt8](repeating: 0, count: 32)
    guard preadAll(fd: fd, buffer: &walHeader, count: 32, offset: 0) else { return true }
    guard
      let header = walHeader.withUnsafeBytes({
        validateWALHeader($0, expectedPageSize: expectedPageSize)
      })
    else {
      return true
    }

    let frameStride = Int64(24 + header.walPageSize)
    var offset: Int64 = 32
    var frameHeader = [UInt8](repeating: 0, count: 24)
    while offset + frameStride <= walSize {
      guard preadAll(fd: fd, buffer: &frameHeader, count: 24, offset: offset) else { return true }
      let decision = frameHeader.withUnsafeBytes {
        inspectWALFrameHeader(
          $0,
          at: 0,
          headerSalt1: header.salt1,
          headerSalt2: header.salt2,
          targetRootPage: targetRootPage
        )
      }
      switch decision {
      case .endOfGeneration: return false
      case .touchesTarget: return true
      case .safe: offset += frameStride
      }
    }
    return false
  }

  private static func validateWALHeader(
    _ bytes: UnsafeRawBufferPointer, expectedPageSize: Int
  ) -> (walPageSize: Int, salt1: UInt32, salt2: UInt32)? {
    guard bytes.count >= 32 else { return nil }
    let magic = readUInt32BE(bytes, at: 0)
    guard magic == 0x377f_0682 || magic == 0x377f_0683 else { return nil }
    let walPageSize = Int(readUInt32BE(bytes, at: 8))
    guard walPageSize == expectedPageSize else { return nil }
    return (walPageSize, readUInt32BE(bytes, at: 16), readUInt32BE(bytes, at: 20))
  }

  private static func inspectWALFrameHeader(
    _ bytes: UnsafeRawBufferPointer,
    at offset: Int,
    headerSalt1: UInt32,
    headerSalt2: UInt32,
    targetRootPage: UInt32
  ) -> WALFrameDecision {
    let salt1 = readUInt32BE(bytes, at: offset + 8)
    let salt2 = readUInt32BE(bytes, at: offset + 12)
    guard salt1 == headerSalt1 && salt2 == headerSalt2 else {
      return .endOfGeneration
    }
    let pgno = readUInt32BE(bytes, at: offset)
    return (pgno == 1 || pgno == targetRootPage) ? .touchesTarget : .safe
  }

  private static func preadAll(
    fd: Int32, buffer: UnsafeMutablePointer<UInt8>, count: Int, offset: Int64
  ) -> Bool {
    var total = 0
    while total < count {
      let n = Darwin.pread(
        fd, buffer.advanced(by: total), count - total, off_t(offset + Int64(total)))
      if n > 0 {
        total += n
      } else if n == -1 && errno == EINTR {
        continue
      } else {
        return false
      }
    }
    return true
  }

  private static func readUInt32BE(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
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

  private struct SchemaSnapshot {
    let names: Set<String>
    let migrations: Set<String>
    let grdbMigrationsRootPage: Int?
    let contents: Contents
  }

  private enum Contents {
    case empty, catalog, other
  }

  private struct SQLiteReader {
    let connection: OpaquePointer?
    let path: String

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
  }

  private static let magic = Data("SQLite format 3\0".utf8)

  private static func walURL(_ databaseURL: URL) -> URL {
    URL(fileURLWithPath: databaseURL.path + "-wal")
  }

  private static func hasWAL(_ databaseURL: URL) -> Bool {
    size(databaseURL, "-wal") > 0
  }

  private static func size(_ databaseURL: URL, _ suffix: String) -> Int64 {
    var info = stat()
    return stat(databaseURL.path + suffix, &info) == 0 ? Int64(info.st_size) : 0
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
        let source = databaseURL.path + suffix
        let target = copy.path + suffix
        if Darwin.clonefile(source, target, 0) != 0 {
          try FileManager.default.copyItem(atPath: source, toPath: target)
        }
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

  /// Opens `url` and hands over a `SQLiteReader`.
  private static func withConnection<T>(
    in url: URL, immutable: Bool, reportedAs path: String,
    _ body: (SQLiteReader) throws -> T
  ) throws -> T {
    var connection: OpaquePointer?
    defer { sqlite3_close_v2(connection) }
    let reader = SQLiteReader(connection: connection, path: path)
    let flags = (immutable ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_URI
    let name = url.absoluteString + (immutable ? "?immutable=1" : "")
    try reader.check(sqlite3_open_v2(name, &connection, flags, nil))
    let openReader = SQLiteReader(connection: connection, path: path)
    if !immutable {
      var persist: Int32 = 1
      let fcntlResult = sqlite3_file_control(
        connection, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
      if fcntlResult != SQLITE_OK && fcntlResult != SQLITE_NOTFOUND {
        try openReader.check(fcntlResult)
      }
      try openReader.check(
        sqlite3_exec(connection, "PRAGMA synchronous = OFF; PRAGMA wal_autocheckpoint = 0;", nil, nil, nil))
    }
    return try body(openReader)
  }
}
