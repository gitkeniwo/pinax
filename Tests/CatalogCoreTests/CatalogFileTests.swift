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
}
