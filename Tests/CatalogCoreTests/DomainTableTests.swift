import Foundation
import GRDB
import Testing

@testable import CatalogCore

/// The `domain` table: what the database refuses, the one writer, the two
/// `doctor` checks, and the guard against a newer catalog.
@Suite struct DomainTableTests {
  private func makeCatalog(_ slugs: [String] = ["a"]) throws -> (DatabasePool, URL) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-domain-\(UUID().uuidString)", isDirectory: true)
    let database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(database)
    for slug in slugs {
      _ = try CatalogConfiguration.addBackend(
        slug: slug, endpoint: "https://s3.example.com", bucket: slug, region: "auto",
        urlPrefix: domain(slug), keychainReference: "", to: database)
    }
    return (database, directory)
  }

  private func domain(_ name: String) -> String { "https://\(name).invalid" }

  private func rows(_ database: DatabasePool) throws -> [CatalogDomain] {
    try database.read { try CatalogDomains.all(in: $0) }
  }

  private func old(_ database: DatabasePool) throws -> [String] {
    try CatalogConfiguration.oldDomains(backendSlug: "a", in: database)
  }

  private func history(_ database: DatabasePool) throws -> [String] {
    try database.read {
      try String.fetchAll($0, sql: "SELECT url_prefix FROM backend_prefix_history ORDER BY id")
    }
  }

  private func set(_ name: String, _ database: DatabasePool) throws {
    _ = try CatalogConfiguration.setBackendURLPrefix(
      slug: "a", urlPrefix: domain(name), in: database)
  }

  private func add(_ name: String, _ database: DatabasePool) throws {
    try CatalogConfiguration.addOldDomain(domain(name), backendSlug: "a", in: database)
  }

  @Test("The database refuses a domain twice, a second current, and an unknown role")
  func constraints() throws {
    let (database, directory) = try makeCatalog(["a", "b"])
    defer { try? FileManager.default.removeItem(at: directory) }
    for (backend, key, role) in [
      (2, domain("a"), "old"), (1, domain("second"), "current"), (1, domain("third"), "retired"),
    ] {
      #expect(throws: DatabaseError.self) {
        try database.write {
          try $0.execute(
            sql: """
              INSERT INTO domain (backend_id, url_prefix, match_key, role, added_at)
              VALUES (?, ?, ?, ?, 't')
              """,
            arguments: [backend, key, key, role])
        }
      }
    }
    #expect(try rows(database).count == 2)
  }

  @Test("A new backend has a current domain; one registered on a taken domain still registers")
  func addBackend() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try rows(database).map(\.role) == [.current])
    _ = try CatalogConfiguration.addBackend(
      slug: "twin", endpoint: "https://s3.example.com", bucket: "t", region: "auto",
      urlPrefix: domain("a"), keychainReference: "", to: database)
    #expect(try rows(database).count == 1)
  }

  @Test("url_prefix follows the current domain, and switching back and forth adds no rows")
  func makeCurrent() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    try add("x", database)
    for name in ["x", "a", "x", "a"] {
      try set(name, database)
      let current = try rows(database).filter { $0.role == .current }
      #expect(current.map(\.urlPrefix) == [domain(name)])
      #expect(current.first?.retiredAt == nil)
      #expect(try CatalogConfiguration.backend(slug: "a", in: database).urlPrefix == domain(name))
      #expect(try rows(database).count == 2)
    }
  }

  @Test("Adding an old domain, then switching: the old domains keep the order they retired in")
  func addThenSwitch() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    try add("x", database)
    try set("b", database)
    #expect(try old(database) == [domain("x"), domain("a")])
  }

  @Test("A domain retired a second time returns to its old place")
  func retiredTwice() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    try set("b", database)
    try add("x", database)
    try set("a", database)
    #expect(try old(database) == [domain("x"), domain("b")])
    try set("b", database)
    #expect(try old(database) == [domain("a"), domain("x")])
  }

  /// The old domains as they were read from the history alone: every row in
  /// the order written, the current prefix left out, each once.
  @Test("Any run of add, remove and switch lists what the history alone would")
  func matchesHistoryModel() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    var current = "a"
    var written: [String] = []
    var state: UInt64 = 20_260_101
    func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
    for step in 0..<300 {
      let name = ["a", "b", "c", "d", "e"][next(5)]
      switch next(3) {
      case 0 where name != current:
        try add(name, database)
        if !written.contains(name) { written.append(name) }
      case 1 where name != current && written.contains(name):
        try CatalogConfiguration.removeOldDomain(domain(name), backendSlug: "a", in: database)
        written.removeAll { $0 == name }
      case 2 where name != current:
        try set(name, database)
        written.append(current)
        current = name
      default:
        continue
      }
      var seen: Set<String> = [current]
      let expected = written.filter { seen.insert($0).inserted }.map(domain)
      try #require(try old(database) == expected, "step \(step)")
    }
  }

  @Test("The history is still written, for versions that read only it")
  func writesHistory() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    try add("x", database)
    try set("b", database)
    #expect(try history(database) == [domain("x"), domain("a")])
  }

  @Test("Add compares by key; remove takes every history spelling with it")
  func spellings() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(throws: CatalogConfigurationError.oldDomainIsCurrent("https://A.invalid")) {
      try CatalogConfiguration.addOldDomain("https://A.invalid", backendSlug: "a", in: database)
    }
    try add("x", database)
    try CatalogConfiguration.addOldDomain("https://X.invalid/", backendSlug: "a", in: database)
    #expect(try old(database) == [domain("x")])
    // A switch to another spelling of an old domain, then away: two spellings in the history.
    _ = try CatalogConfiguration.setBackendURLPrefix(
      slug: "a", urlPrefix: "https://X.invalid", in: database)
    try set("b", database)
    #expect(try old(database) == ["https://X.invalid", domain("a")])
    try CatalogConfiguration.removeOldDomain("https://X.invalid", backendSlug: "a", in: database)
    #expect(try history(database) == [domain("a")])
    #expect(throws: CatalogConfigurationError.oldDomainNotFound(backend: "a", prefix: domain("b"))) {
      try CatalogConfiguration.removeOldDomain(domain("b"), backendSlug: "a", in: database)
    }
  }

  /// What a version without the `domain` table writes on `set-prefix`.
  private func olderSetPrefix(_ name: String, _ database: DatabasePool) throws {
    try database.write {
      try $0.execute(
        sql: """
          INSERT INTO backend_prefix_history (backend_id, url_prefix, retired_at)
          SELECT id, url_prefix, 't' FROM backend WHERE slug = 'a';
          """)
      try $0.execute(
        sql: "UPDATE backend SET url_prefix = ? WHERE slug = 'a'", arguments: [domain(name)])
    }
  }

  private func doctor(_ database: DatabasePool, _ directory: URL, _ name: String) throws
    -> DoctorCheck
  {
    let report = try CatalogDoctor.run(
      database: database, databaseURL: directory.appendingPathComponent("catalog.sqlite"),
      credentialExists: { _ in true })
    return try #require(report.checks.first { $0.name == name })
  }

  @Test("doctor: url_prefix that is not the current domain is reported; the next switch repairs it")
  func doctorCurrent() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try doctor(database, directory, "domain-current").status == .pass)
    try olderSetPrefix("b", database)
    let check = try doctor(database, directory, "domain-current")
    #expect(check.status == .warning)
    #expect(
      check.detail == "a: URL prefix https://b.invalid, current domain https://a.invalid")
    try set("c", database)
    #expect(try doctor(database, directory, "domain-current").status == .pass)
    #expect(try old(database) == [domain("a"), domain("b")])
  }

  @Test("doctor: an old domain only the history has is reported with the command that adds it")
  func doctorHistory() throws {
    let (database, directory) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try doctor(database, directory, "domain-history").status == .pass)
    try database.write {
      try $0.execute(
        sql: """
          INSERT INTO backend_prefix_history (backend_id, url_prefix, retired_at)
          VALUES (1, 'https://x.invalid', 't'), (1, 'https://X.invalid', 't')
          """)
    }
    let check = try doctor(database, directory, "domain-history")
    #expect(check.status == .warning)
    #expect(
      check.detail
        == "Old domains an older version of Pinax recorded are not registered. Add them with: "
        + "pinax backend old-domain add a https://x.invalid")
    try add("x", database)
    #expect(try doctor(database, directory, "domain-history").status == .pass)
  }

  @Test("A catalog with an unknown migration is refused before anything is applied")
  func newerCatalog() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-newer-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrator.migrate(database, upTo: "v6_asset_source_sha256")
    try database.write {
      try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99_later')")
    }
    #expect(throws: NewerCatalogError(unknownMigrations: ["v99_later"])) {
      try Database.migrate(database)
    }
    #expect(try database.read { try !$0.tableExists("domain") })
  }
}
