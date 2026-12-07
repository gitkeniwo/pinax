import Foundation
import GRDB
import Testing

@testable import CatalogCore

/// Filling `domain` from the old columns, by the migration and by restoring
/// a backup written without domains.
@Suite struct DomainBackfillTests {
  private struct Catalog {
    let database: DatabasePool
    let directory: URL
    func remove() { try? FileManager.default.removeItem(at: directory) }
  }

  /// A catalog stopped before the `domain` table, with `backends` as
  /// `(slug, url_prefix)` and `history` as `(backend id, url_prefix)`.
  private func oldCatalog(_ backends: [(String, String)], history: [(Int64, String)] = []) throws
    -> Catalog
  {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-backfill-\(UUID().uuidString)", isDirectory: true)
    let database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrator.migrate(database, upTo: "v6_asset_source_sha256")
    try database.write { db in
      for (slug, prefix) in backends {
        try db.execute(
          sql: """
            INSERT INTO backend (slug, kind, endpoint, bucket, url_prefix, keychain_ref,
              created_at, updated_at)
            VALUES (?, 's3', 'https://s3.example.com', 'b', ?, '', '2026-01-01T00:00:00Z',
              '2026-01-01T00:00:00Z')
            """,
          arguments: [slug, prefix])
      }
      for (index, row) in history.enumerated() {
        try db.execute(
          sql: """
            INSERT INTO backend_prefix_history (backend_id, url_prefix, retired_at)
            VALUES (?, ?, ?)
            """,
          arguments: [row.0, row.1, "2026-02-\(String(format: "%02d", index + 1))T00:00:00Z"])
      }
    }
    return Catalog(database: database, directory: directory)
  }

  /// `rewriteMap(...).retired` as it was read from the history.
  private func retiredBefore(_ slug: String, _ database: DatabasePool) throws -> [String] {
    var seen = Set<String>()
    return try database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT h.url_prefix FROM backend_prefix_history h JOIN backend b ON b.id = h.backend_id
          WHERE b.slug = ? AND h.url_prefix <> b.url_prefix ORDER BY h.id
          """,
        arguments: [slug])
    }.filter { seen.insert($0).inserted }
  }

  private func rows(_ database: DatabasePool) throws -> [String] {
    try database.read { db in
      try CatalogDomain.order(Column("id")).fetchAll(db).map {
        "\($0.backendID) \($0.role.rawValue) \($0.urlPrefix) \($0.oldOrder.map(String.init) ?? "-")"
      }
    }
  }

  struct Case: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let history: [String]
    let rows: [String]
  }

  private static let current = "https://img.a.invalid"

  static let unchanged: [Case] = [
    Case(testDescription: "only the current domain", history: [], rows: [
      "1 current https://img.a.invalid -"
    ]),
    Case(
      testDescription: "two old domains",
      history: ["https://one.a.invalid", "https://two.a.invalid"],
      rows: [
        "1 current https://img.a.invalid -", "1 old https://one.a.invalid 1",
        "1 old https://two.a.invalid 2",
      ]),
    Case(
      testDescription: "repeated rows and the current prefix",
      history: [
        "https://one.a.invalid", "https://img.a.invalid", "https://two.a.invalid",
        "https://one.a.invalid",
      ],
      rows: [
        "1 current https://img.a.invalid 2", "1 old https://one.a.invalid 1",
        "1 old https://two.a.invalid 3",
      ]),
    Case(
      testDescription: "an explicit default port stays its own domain",
      history: ["https://img.a.invalid:443", "https://one.a.invalid", "https://one.a.invalid:443"],
      rows: [
        "1 current https://img.a.invalid -", "1 old https://img.a.invalid:443 1",
        "1 old https://one.a.invalid 2", "1 old https://one.a.invalid:443 3",
      ]),
  ]

  @Test("The domain table's migration lists the same old domains as the history did",
    arguments: unchanged)
  func sameRewriteMap(scenario: Case) throws {
    let catalog = try oldCatalog(
      [("a", Self.current)], history: scenario.history.map { (1, $0) })
    defer { catalog.remove() }
    let before = try retiredBefore("a", catalog.database)

    // Stopped here: the next migration merges two domains that differ only
    // by a default port.
    try Database.migrator.migrate(catalog.database, upTo: "v7_domain")

    #expect(try rows(catalog.database) == scenario.rows)
    #expect(
      try CatalogConfiguration.rewriteMap(backendSlug: "a", in: catalog.database)
        == RewriteMap(current: Self.current, retired: before))
  }

  @Test("Spellings that differ only in the host's case become one line, the earliest")
  func caseVariants() throws {
    let catalog = try oldCatalog(
      [("a", Self.current)],
      history: [
        (1, "https://ONE.a.invalid"), (1, "https://IMG.a.invalid"), (1, "https://one.a.invalid"),
        (1, "https://one.a.invalid/Path"), (1, "https://one.a.invalid/path"),
      ])
    defer { catalog.remove() }
    #expect(try retiredBefore("a", catalog.database).count == 5)

    try Database.migrate(catalog.database)

    // One line fewer for `one`, and the current domain's other spelling goes.
    #expect(
      try CatalogConfiguration.oldDomains(backendSlug: "a", in: catalog.database) == [
        "https://ONE.a.invalid", "https://one.a.invalid/Path", "https://one.a.invalid/path",
      ])
  }

  @Test("A domain another backend holds is left to it; an empty prefix gets no row")
  func takenAndEmpty() throws {
    let shared = "https://shared.invalid"
    let catalog = try oldCatalog(
      [("a", Self.current), ("b", "https://img.b.invalid"), ("twin", Self.current), ("none", "")],
      history: [
        (1, "https://img.b.invalid"), (1, shared), (2, shared), (2, Self.current), (4, ""),
      ])
    defer { catalog.remove() }

    try Database.migrate(catalog.database)

    #expect(
      try rows(catalog.database) == [
        "1 current https://img.a.invalid -", "2 current https://img.b.invalid -",
        "1 old https://shared.invalid 2",
      ])
    // A domain belongs to one backend now, so these two lists differ from
    // what the history held.
    #expect(try CatalogConfiguration.oldDomains(backendSlug: "a", in: catalog.database) == [shared])
    #expect(try CatalogConfiguration.oldDomains(backendSlug: "b", in: catalog.database) == [])
    // The old table is left as it was.
    #expect(
      try catalog.database.read {
        try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM backend_prefix_history")
      } == 5)
  }

  @Test("A current domain already in the history goes back to its place when retired")
  func currentAlreadyInHistory() throws {
    let (x, y) = ("https://x.invalid", "https://y.invalid")
    let catalog = try oldCatalog(
      [("a", Self.current)], history: [(1, x), (1, Self.current), (1, y)])
    defer { catalog.remove() }
    try Database.migrate(catalog.database)

    _ = try CatalogConfiguration.setBackendURLPrefix(
      slug: "a", urlPrefix: "https://next.invalid", in: catalog.database)

    #expect(
      try CatalogConfiguration.oldDomains(backendSlug: "a", in: catalog.database)
        == [x, Self.current, y])
  }

  @Test("Running the backfill again adds nothing")
  func idempotent() throws {
    let catalog = try oldCatalog([("a", Self.current)], history: [(1, "https://one.a.invalid")])
    defer { catalog.remove() }
    try Database.migrate(catalog.database)
    let before = try rows(catalog.database)
    try catalog.database.write { try DomainBackfill.run($0) }
    #expect(try rows(catalog.database) == before)
  }

  @Test("A backup without domains restores to what upgrading gives; one with them round-trips")
  func backups() throws {
    let source = try oldCatalog(
      [("a", Self.current), ("b", "https://img.b.invalid")],
      history: [
        (1, "https://one.a.invalid"), (1, Self.current), (1, "https://one.a.invalid"),
        (2, "https://ONE.b.invalid"), (2, "https://one.b.invalid"),
      ])
    defer { source.remove() }
    try Database.migrate(source.database)
    let backup = try CatalogBackups.create(from: source.database)
    let domains = try #require(backup.tables.domains)
    #expect(domains.count == 4)

    var object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(backup)) as? [String: Any])
    var tables = try #require(object["tables"] as? [String: Any])
    tables["domains"] = nil
    object["tables"] = tables
    object["migrations"] = backup.migrations.filter {
      !["v7_domain", "v8_domain_default_port", "v9_performance_indexes"].contains($0)
    }
    let older = try CatalogBackups.decode(try JSONSerialization.data(withJSONObject: object))
    #expect(older.tables.domains == nil)

    for restored in [older, backup] {
      let target = try oldCatalog([])
      defer { target.remove() }
      try Database.migrate(target.database)
      let counts = try CatalogBackups.restore(restored, into: target.database)
      #expect(counts.domains == 4)
      #expect(try CatalogBackups.create(from: target.database).tables.domains == domains)
    }
  }
}
