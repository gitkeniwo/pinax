import Foundation
import GRDB
import Testing

@testable import CatalogCore

@Suite struct CatalogFileTests {
  private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-file-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
  }

  private func snapshot(_ directory: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
      files[name] = try Data(contentsOf: directory.appendingPathComponent(name))
    }
    return files
  }

  @Test("Without permission to create, a missing catalog leaves no file or directory")
  func missing() throws {
    try withDirectory { root in
      let url = root.appendingPathComponent("a/b/catalog.sqlite")
      #expect(throws: CatalogFileError.missing(path: url.path)) {
        try CatalogCore.Database.open(at: url, createIfNeeded: false)
      }
      let left = try snapshot(root)
      #expect(left.isEmpty)
    }
  }

  @Test("An empty file is only used when a catalog may be created")
  func emptyFile() throws {
    try withDirectory { root in
      let url = root.appendingPathComponent("catalog.sqlite")
      try Data().write(to: url)
      #expect(throws: CatalogFileError.notSetUp(path: url.path)) {
        try CatalogCore.Database.open(at: url, createIfNeeded: false)
      }
      #expect(try snapshot(root) == ["catalog.sqlite": Data()])
      try CatalogCore.Database.migrate(CatalogCore.Database.open(at: url))
      #expect(try CatalogFile.state(at: url) == .catalog)
    }
  }

  @Test("Another program's database is refused without changing a byte", arguments: [false, true])
  func foreign(wal: Bool) throws {
    try withDirectory { root in
      let url = root.appendingPathComponent("other #1.sqlite")
      var configuration = Configuration()
      configuration.prepareDatabase { db in
        if wal {
          _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
          // Everything stays in the -wal, as with a program still running.
          try db.execute(sql: "PRAGMA wal_autocheckpoint = 0")
        }
      }
      let queue = try DatabaseQueue(path: url.path, configuration: configuration)
      try queue.write { try $0.execute(sql: "CREATE TABLE song (id INTEGER)") }
      let before = try snapshot(root)
      #expect(before.count == (wal ? 3 : 1))
      for create in [true, false] {
        #expect(throws: CatalogFileError.notPinax(path: url.path)) {
          try CatalogCore.Database.open(at: url, createIfNeeded: create)
        }
      }
      #expect(try snapshot(root) == before)
      try queue.close()
    }
  }

  @Test("Another GRDB program's database is refused too")
  func foreignGRDB() throws {
    try withDirectory { root in
      let url = root.appendingPathComponent("other.sqlite")
      let queue = try DatabaseQueue(path: url.path)
      var migrator = DatabaseMigrator()
      migrator.registerMigration("v1_initial") { try $0.execute(sql: "CREATE TABLE song (id)") }
      try migrator.migrate(queue)
      try queue.close()
      #expect(throws: CatalogFileError.notPinax(path: url.path)) {
        try CatalogCore.Database.open(at: url)
      }
    }
  }

  @Test("A file that is not SQLite, and a directory, get a readable error")
  func notSQLite() throws {
    try withDirectory { root in
      let text = root.appendingPathComponent("notes.txt")
      try Data("just some notes, longer than a header".utf8).write(to: text)
      let before = try snapshot(root)
      #expect(throws: CatalogFileError.notSQLite(path: text.path)) {
        try CatalogCore.Database.open(at: text)
      }
      #expect(try snapshot(root) == before)
      #expect(throws: CatalogFileError.notSQLite(path: root.path)) {
        try CatalogFile.state(at: root)
      }
    }
  }

  @Test("A catalog in use, an older one, and one behind a symbolic link open")
  func catalogs() throws {
    try withDirectory { root in
      let url = root.appendingPathComponent("catalog.sqlite")
      let first = try CatalogCore.Database.open(at: url)
      try CatalogCore.Database.migrator.migrate(first, upTo: "v1_initial")
      // Nothing is checkpointed yet: the tables are only in the -wal.
      #expect(try CatalogFile.state(at: url) == .catalog)
      let link = root.appendingPathComponent("link.sqlite")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
      #expect(try CatalogFile.state(at: link) == .catalog)
      let second = try CatalogCore.Database.open(at: url, createIfNeeded: false)
      try CatalogCore.Database.migrate(second)
      #expect(try second.read { try $0.tableExists("domain") })
    }
  }

  @Test("Zero-copy WAL inspection skips copying when WAL leaves page 1 and grdb_migrations untouched, and falls back when modified")
  func zeroCopyWALFastPathAndFallback() throws {
    try withDirectory { root in
      let url = root.appendingPathComponent("catalog.sqlite")
      // 1. Create and checkpoint a full Pinax catalog so main DB holds v1..v9.
      do {
        let db = try CatalogCore.Database.open(at: url)
        try CatalogCore.Database.migrate(db)
        try db.write { db in
          try db.execute(
            sql: """
              INSERT INTO backend (id, slug, kind, endpoint, bucket, url_prefix, keychain_ref, created_at, updated_at)
              VALUES (1, 'r2', 's3', 'https://s3.pinax.invalid', 'b', 'https://img.pinax.invalid', '', 't', 't')
              """)
        }
        try db.barrierWriteWithoutTransaction { db in
          _ = try db.checkpoint(.truncate)
        }
        try db.close()
      }

      // 2. Open with wal_autocheckpoint=0 and write an asset into WAL only.
      var configuration = Configuration()
      configuration.prepareDatabase { db in
        _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
        try db.execute(sql: "PRAGMA wal_autocheckpoint = 0")
      }
      let writer = try DatabaseQueue(path: url.path, configuration: configuration)
      try writer.write { db in
        try db.execute(
          sql: """
            INSERT INTO asset (sha256, backend_id, key, byte_size, mime, uploaded_at, created_at, updated_at)
            VALUES (?, 1, '2026/a.png', 10, 'image/png', 't', 't', 't')
            """,
          arguments: [String(repeating: "a", count: 64)])
      }

      let rootPageRaw = try writer.read { db in
        try Int.fetchOne(
          db,
          sql: "SELECT rootpage FROM sqlite_master WHERE type = 'table' AND name = 'grdb_migrations'"
        )
      }
      let rootPage = try #require(rootPageRaw)
      let pageSize = try #require(CatalogFile.singleLeafTablePageSize(of: url, rootPage: rootPage))
      let walURL = URL(fileURLWithPath: url.path + "-wal")
      #expect(
        CatalogFile.walTouchesSchemaOrMigrations(
          at: walURL, expectedPageSize: pageSize, grdbMigrationsRootPage: rootPage) == false)

      let beforeAssetWAL = try snapshot(root)
      #expect(beforeAssetWAL["catalog.sqlite-wal"]?.isEmpty == false)
      #expect(
        try CatalogFile.inspect(at: url)
          == .catalog(appliedMigrations: Set(CatalogCore.Database.migrator.migrations)))
      #expect(try snapshot(root) == beforeAssetWAL)

      // 3. Insert a future migration in WAL only -> fast path MUST fall back and detect it.
      try writer.write { db in
        try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v999_future')")
      }
      #expect(
        CatalogFile.walTouchesSchemaOrMigrations(
          at: walURL, expectedPageSize: pageSize, grdbMigrationsRootPage: rootPage) == true)

      let beforeFutureWAL = try snapshot(root)
      let expected = Set(CatalogCore.Database.migrator.migrations + ["v999_future"])
      #expect(try CatalogFile.inspect(at: url) == .catalog(appliedMigrations: expected))
      #expect(throws: NewerCatalogError(unknownMigrations: ["v999_future"])) {
        try CatalogCore.Database.open(at: url)
      }
      #expect(try snapshot(root) == beforeFutureWAL)
      try writer.close()
    }
  }

  @Test("WAL fallback triggers when schema changes or grdb_migrations becomes multi-page")
  func walFallbackForSchemaChangeAndMultiPageMigrations() throws {
    try withDirectory { root in
      let url = root.appendingPathComponent("catalog.sqlite")
      do {
        let db = try CatalogCore.Database.open(at: url)
        try CatalogCore.Database.migrate(db)
        // Force grdb_migrations to span more than a single leaf page.
        try db.write { db in
          for i in 0..<250 {
            let name = String(format: "v0_pad_%03d_%@", i, String(repeating: "x", count: 40))
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: [name])
          }
        }
        try db.barrierWriteWithoutTransaction { db in
          _ = try db.checkpoint(.truncate)
        }
        try db.close()
      }

      var configuration = Configuration()
      configuration.prepareDatabase { db in
        _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
        try db.execute(sql: "PRAGMA wal_autocheckpoint = 0")
      }
      let writer = try DatabaseQueue(path: url.path, configuration: configuration)
      let rootPageRaw = try writer.read { db in
        try Int.fetchOne(
          db,
          sql: "SELECT rootpage FROM sqlite_master WHERE type = 'table' AND name = 'grdb_migrations'"
        )
      }
      let rootPage = try #require(rootPageRaw)
      // Multi-page B-tree has interior page 0x05, so fast-path defers to withCopy.
      #expect(CatalogFile.singleLeafTablePageSize(of: url, rootPage: rootPage) == nil)

      try writer.write { db in
        try db.execute(sql: "CREATE TABLE wal_extra (id INTEGER)")
        try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v998_extra')")
      }
      let walURL = URL(fileURLWithPath: url.path + "-wal")
      #expect(
        CatalogFile.walTouchesSchemaOrMigrations(
          at: walURL, expectedPageSize: 4096, grdbMigrationsRootPage: rootPage) == true)

      let before = try snapshot(root)
      let inspection = try CatalogFile.inspect(at: url)
      if case let .catalog(applied?) = inspection {
        #expect(applied.contains("v998_extra"))
      } else {
        Issue.record("Expected catalog inspection, got \(String(describing: inspection))")
      }
      #expect(try snapshot(root) == before)
      try writer.close()
    }
  }
}
