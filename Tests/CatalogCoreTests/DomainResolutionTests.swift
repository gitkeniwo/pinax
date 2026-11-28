import Foundation
import GRDB
import Testing

@testable import CatalogCore

/// Which asset a scanned link is: any backend's, by any of its domains.
/// Then what follows from it: every project has an upload backend, and a
/// project's images are its members and what its latest scan references.
@Suite struct DomainResolutionTests {
  private let one = "https://img.one.invalid"
  private let two = "https://img.two.invalid"

  private struct Catalog {
    let database: DatabasePool
    let directory: URL
    func remove() { try? FileManager.default.removeItem(at: directory) }
  }

  private func emptyCatalog(upTo migration: String? = nil) throws -> Catalog {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-resolution-\(UUID().uuidString)", isDirectory: true)
    let database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    if let migration {
      try Database.migrator.migrate(database, upTo: migration)
    } else {
      try Database.migrate(database)
    }
    return Catalog(database: database, directory: directory)
  }

  private func addBackend(_ slug: String, _ prefix: String, _ catalog: Catalog) throws {
    _ = try CatalogConfiguration.addBackend(
      slug: slug, endpoint: "https://s3.example.invalid", bucket: slug, region: "auto",
      urlPrefix: prefix, keychainReference: "", to: catalog.database)
  }

  private func addProject(_ slug: String, backend: String, _ catalog: Catalog) throws {
    _ = try CatalogConfiguration.addProject(
      slug: slug, name: slug, keyPrefix: slug, backendSlug: backend, to: catalog.database)
  }

  @discardableResult
  private func addAsset(
    _ number: Int, backend: Int64, key: String, member project: String? = nil, _ catalog: Catalog
  ) throws -> Int64 {
    try catalog.database.write { db in
      let asset = try Asset(
        sha256: String(format: "%064x", number), backendID: backend, key: key, byteSize: 1,
        mime: "image/png", uploadedAt: "2026-01-0\(number)T00:00:00Z",
        createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z"
      ).insertAndFetch(db)
      let id = try #require(asset.id)
      if let project {
        try db.execute(
          sql: """
            INSERT INTO asset_project (asset_id, project_id, added_at)
            SELECT ?, id, '2026-01-01T00:00:00Z' FROM project WHERE slug = ?
            """,
          arguments: [id, project])
      }
      return id
    }
  }

  private func scan(_ project: String, _ urls: [String], _ catalog: Catalog) throws {
    _ = try CatalogUsage.sync(
      UsageDocument(
        project: project,
        refs: urls.enumerated().map {
          UsageReference(rawURL: $0.element, sourceReference: "page.md#L\($0.offset + 1)")
        }),
      project: project, in: catalog.database, allowEmpty: true)
  }

  private func linked(_ catalog: Catalog) throws -> [Int64?] {
    try catalog.database.read {
      try Optional<Int64>.fetchAll(
        $0,
        sql: """
          SELECT u.asset_id FROM usage u JOIN project p ON p.id = u.project_id
          WHERE u.last_scan_id = p.last_scan_id ORDER BY u.source_ref
          """)
    }
  }

  private func projectBackends(_ catalog: Catalog) throws -> [Int64?] {
    try CatalogConfiguration.projects(in: catalog.database)
      .sorted { $0.slug < $1.slug }.map(\.backendID)
  }

  private func clearBackends(_ catalog: Catalog) throws {
    try catalog.database.write {
      try $0.execute(sql: "UPDATE project SET backend_id = NULL")
    }
  }

  // MARK: - Scans

  @Test("A scan links another backend's images, by any of its domains")
  func twoBackends() throws {
    let catalog = try emptyCatalog()
    defer { catalog.remove() }
    try addBackend("one", one, catalog)
    try addBackend("two", two, catalog)
    try CatalogConfiguration.addOldDomain(
      "https://was.two.invalid", backendSlug: "two", in: catalog.database)
    try addProject("blog", backend: "one", catalog)
    let first = try addAsset(1, backend: 1, key: "a.png", catalog)
    let second = try addAsset(2, backend: 2, key: "b.png", catalog)

    try scan(
      "blog",
      ["\(one)/a.png", "\(two)/b.png", "https://was.two.invalid:443/b.png", "\(two)/a.png"],
      catalog)

    #expect(try linked(catalog) == [first, second, second, nil])
  }

  @Test("A backend registered on a taken domain still resolves the links Pinax writes for it")
  func sharedDomain() throws {
    let catalog = try emptyCatalog()
    defer { catalog.remove() }
    try addBackend("one", one, catalog)
    try addBackend("twin", one, catalog)
    try addProject("blog", backend: "twin", catalog)
    let first = try addAsset(1, backend: 1, key: "a.png", catalog)
    let second = try addAsset(2, backend: 2, key: "b.png", catalog)

    try scan("blog", ["\(one)/a.png", "\(one)/b.png"], catalog)

    #expect(try linked(catalog) == [first, second])
  }

  @Test("The longest domain wins, so a prefix with a path is its own domain")
  func longestPrefix() {
    func domain(_ id: Int64, _ prefix: String) -> CatalogDomain {
      CatalogDomain(
        backendID: id, urlPrefix: prefix, matchKey: DomainKey.make(prefix)!, role: .current,
        addedAt: "t")
    }
    let host = domain(1, "https://img.one.invalid:443")
    let path = domain(2, "https://img.one.invalid/site")
    for domains in [[host, path], [path, host]] {
      let nested = URLResolver.resolve("https://IMG.one.invalid/site/k.png", domains: domains)
      #expect(nested?.backendID == 2)
      #expect(nested?.key == "k.png")
      let beside = URLResolver.resolve("https://img.one.invalid/sites/k.png", domains: domains)
      #expect(beside?.backendID == 1)
      #expect(beside?.key == "sites/k.png")
    }
    #expect(URLResolver.resolve("https://img.one.invalid:8443/k.png", domains: [host]) == nil)
    #expect(URLResolver.resolve("k.png", domains: [host]) == nil)
  }

  @Test("Rows left unmatched are linked across backends once the asset exists")
  func relink() async throws {
    let catalog = try emptyCatalog()
    defer { catalog.remove() }
    try addBackend("one", one, catalog)
    try addBackend("two", two, catalog)
    try addProject("blog", backend: "one", catalog)
    try scan("blog", ["\(two)/b.png"], catalog)
    #expect(try linked(catalog) == [nil])
    let asset = try addAsset(1, backend: 2, key: "b.png", catalog)

    #expect(try await CatalogUsage.relinkUnmatched(in: catalog.database) == 1)
    #expect(try linked(catalog) == [asset])
  }

  // MARK: - Project backends

  @Test("Adding the second backend gives projects without one the first; a third changes nothing")
  func secondBackendFills() throws {
    let catalog = try emptyCatalog()
    defer { catalog.remove() }
    try addBackend("one", one, catalog)
    try addProject("blog", backend: "one", catalog)
    try addProject("notes", backend: "one", catalog)
    _ = try CatalogConfiguration.clearProjectBackend(slug: "notes", in: catalog.database)

    try addBackend("two", two, catalog)
    #expect(try projectBackends(catalog) == [1, 1])

    try clearBackends(catalog)
    try addBackend("three", "https://img.three.invalid", catalog)
    #expect(try projectBackends(catalog) == [nil, nil])
  }

  @Test("Opening fills empty project backends only when there is one backend, and only once")
  func openFills() throws {
    let catalog = try emptyCatalog()
    defer { catalog.remove() }
    try addBackend("one", one, catalog)
    try addProject("blog", backend: "one", catalog)
    try clearBackends(catalog)

    try Database.migrate(catalog.database)
    #expect(try projectBackends(catalog) == [1])

    let after = try CatalogConfiguration.projects(in: catalog.database).map(\.updatedAt)
    try CatalogConfiguration.fillMissingProjectBackends(
      in: catalog.database, now: Date(timeIntervalSince1970: 4_000_000_000))
    #expect(try CatalogConfiguration.projects(in: catalog.database).map(\.updatedAt) == after)

    try addBackend("two", two, catalog)
    try clearBackends(catalog)
    try Database.migrate(catalog.database)
    #expect(try projectBackends(catalog) == [nil])
  }

  @Test("Doctor names projects without a backend once there are several")
  func doctor() throws {
    let catalog = try emptyCatalog()
    defer { catalog.remove() }
    func check() throws -> DoctorCheck? {
      try CatalogDoctor.run(
        database: catalog.database,
        databaseURL: catalog.directory.appendingPathComponent("catalog.sqlite"),
        credentialExists: { _ in true }
      ).checks.first { $0.name == "project-backend" }
    }
    try addBackend("one", one, catalog)
    try addProject("blog", backend: "one", catalog)
    try addProject("notes", backend: "one", catalog)
    try clearBackends(catalog)
    #expect(try check() == nil)

    try addBackend("two", two, catalog)
    #expect(try check() == nil)

    _ = try CatalogConfiguration.clearProjectBackend(slug: "notes", in: catalog.database)
    let warning = try #require(try check())
    #expect(warning.status == .warning)
    #expect(warning.detail.hasSuffix(": notes"))
  }

  // MARK: - Project scope

  /// `blog` has one member and references another project's image.
  private func scopeCatalog() throws -> (Catalog, member: Int64, referenced: Int64) {
    let catalog = try emptyCatalog()
    try addBackend("one", one, catalog)
    try addProject("blog", backend: "one", catalog)
    try addProject("shared", backend: "one", catalog)
    let member = try addAsset(1, backend: 1, key: "a.png", member: "blog", catalog)
    let referenced = try addAsset(2, backend: 1, key: "b.png", member: "shared", catalog)
    return (catalog, member, referenced)
  }

  private func listed(membersOnly: Bool = false, _ catalog: Catalog) throws -> Set<Int64> {
    var query = AssetQuery()
    query.project = "blog"
    query.membersOnly = membersOnly
    let ids = try CatalogAssets.page(query, in: catalog.database).items.compactMap(\.asset.id)
    #expect(try CatalogAssets.count(query, in: catalog.database) == ids.count)
    return Set(ids)
  }

  private func blogCount(_ catalog: Catalog) throws -> Int? {
    try CatalogConfiguration.projectSummaries(in: catalog.database)
      .first { $0.slug == "blog" }?.assetCount
  }

  @Test("A referenced non-member is in the project until the latest scan stops referencing it")
  func scope() throws {
    let (catalog, member, referenced) = try scopeCatalog()
    defer { catalog.remove() }
    #expect(try listed(catalog) == [member])

    // Referencing the member too counts it once.
    try scan("blog", ["\(one)/a.png", "\(one)/b.png", "\(one)/b.png"], catalog)
    #expect(try listed(catalog) == [member, referenced])
    #expect(try blogCount(catalog) == 2)
    #expect(try listed(membersOnly: true, catalog) == [member])

    try scan("blog", [], catalog)
    #expect(try listed(catalog) == [member])
    #expect(try blogCount(catalog) == 1)
  }

  @Test("Orphans and deletion read membership, not the wider project scope")
  func destructivePathsKeepMembership() throws {
    let (catalog, member, referenced) = try scopeCatalog()
    defer { catalog.remove() }
    try scan("blog", ["\(one)/b.png"], catalog)
    #expect(try listed(catalog) == [member, referenced])

    let orphans = try CatalogUsage.orphans(project: "blog", minimumScans: 1, in: catalog.database)
    #expect(orphans.assets.map(\.asset.id) == [member])

    try catalog.database.write {
      try $0.execute(sql: "UPDATE asset SET state = 'archived' WHERE id = ?", arguments: [referenced])
    }
    let sha = String(format: "%064x", 2)
    #expect(throws: (any Error).self) {
      try CatalogDeletion.plan([sha], in: catalog.database)
    }
    let plan = try CatalogDeletion.plan([sha], in: catalog.database, includeUsed: true)
    #expect(plan.map(\.projects) == [["shared"]])
  }

  // MARK: - Default ports

  @Test("Counting and rewriting take a default port as no port, in either spelling")
  func portsInCountsAndRewrites() throws {
    let catalog = try emptyCatalog()
    defer { catalog.remove() }
    try addBackend("one", one, catalog)
    try addProject("blog", backend: "one", catalog)
    try scan("blog", ["\(one):443/a.png", "\(one)/b.png", "\(one):8443/c.png"], catalog)

    for prefix in [one, "\(one):443"] {
      #expect(try DomainLinks.counts(prefixes: [prefix], in: catalog.database)[prefix] == 2)
    }
    let rule = RewriteRule.prefix(from: one, to: two)
    #expect(rule.rewrite("HTTPS://IMG.one.invalid:443/a.png?v=1") == "\(two)/a.png?v=1")
    #expect(rule.rewrite("\(one):8443/c.png") == nil)
    #expect(
      RewriteRules.validate([rule, .prefix(from: "\(one):443/", to: two)])
        == [.duplicateFrom("\(one):443/")])
    #expect(
      RewriteRules.validate([.prefix(from: "\(one):443", to: one)]) == [.unchanged(index: 0)])
  }

  // MARK: - Re-keying stored domains

  private let keyMigration = "v8_domain_default_port"

  private func keys(_ catalog: Catalog) throws -> [String] {
    try catalog.database.read {
      try String.fetchAll($0, sql: "SELECT match_key FROM domain ORDER BY id")
    }
  }

  private static let ported = [
    Stored("https://a.invalid:443"), Stored("http://b.invalid:80/site", old: 1),
    Stored("https://c.invalid:8443", old: 2), Stored("http://d.invalid:443", old: 3),
    Stored("https://e.invalid/x:443", old: 4),
  ]
  private static let rekeyed = [
    "https://a.invalid", "http://b.invalid/site", "https://c.invalid:8443",
    "http://d.invalid:443", "https://e.invalid/x:443",
  ]

  @Test("The migration drops default ports from stored keys and nothing else")
  func rekey() throws {
    let catalog = try catalogBeforeRekey(Self.ported)
    defer { catalog.remove() }
    try Database.migrate(catalog.database)

    #expect(try keys(catalog) == Self.rekeyed)
    #expect(
      try CatalogConfiguration.backend(slug: "one", in: catalog.database).urlPrefix
        == "https://a.invalid:443")
  }

  /// A row of a catalog stopped before the re-keying.
  private struct Stored {
    let backend: Int64
    let prefix: String
    let order: Int64?

    /// A current domain without `order`, an old one with it.
    init(_ prefix: String, backend: Int64 = 1, old order: Int64? = nil) {
      self.backend = backend
      self.prefix = prefix
      self.order = order
    }
  }

  /// Backends `one` and `two` with `domains`, inserted in that order, each
  /// old one also in the prefix history.
  private func catalogBeforeRekey(_ domains: [Stored]) throws -> Catalog {
    let catalog = try emptyCatalog(upTo: "v7_domain")
    try catalog.database.write { db in
      for (id, slug) in [(Int64(1), "one"), (2, "two")] {
        let current = domains.first { $0.backend == id && $0.order == nil }
        try db.execute(
          sql: """
            INSERT INTO backend (id, slug, kind, endpoint, bucket, url_prefix, keychain_ref,
              created_at, updated_at)
            VALUES (?, ?, 's3', 'https://s3.example.invalid', 'b', ?, '', 't', 't')
            """,
          arguments: [id, slug, current?.prefix ?? ""])
      }
      for domain in domains {
        try db.execute(
          sql: """
            INSERT INTO domain (backend_id, url_prefix, match_key, role, added_at, old_order)
            VALUES (?, ?, ?, ?, 't', ?)
            """,
          arguments: [
            domain.backend, domain.prefix, domain.prefix,
            domain.order == nil ? "current" : "old", domain.order,
          ])
        if domain.order != nil {
          try db.execute(
            sql: """
              INSERT INTO backend_prefix_history (backend_id, url_prefix, retired_at)
              VALUES (?, ?, 't')
              """,
            arguments: [domain.backend, domain.prefix])
        }
      }
    }
    return catalog
  }

  private func stored(_ catalog: Catalog) throws -> [String] {
    try catalog.database.read { db in
      try CatalogDomain.order(Column("id")).fetchAll(db).map {
        "\($0.backendID) \($0.role.rawValue) \($0.urlPrefix) \($0.matchKey) "
          + ($0.oldOrder.map(String.init) ?? "-")
      }
    }
  }

  private func history(_ catalog: Catalog) throws -> [String] {
    try catalog.database.read {
      try String.fetchAll($0, sql: "SELECT url_prefix FROM backend_prefix_history ORDER BY id")
    }
  }

  struct Merge: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// `(prefix, old_order)`; nil is the current domain.
    let domains: [(String, Int64?)]
    let kept: [String]
  }

  static let merges: [Merge] = [
    Merge(
      testDescription: "the current domain stays over an old one",
      domains: [("https://a.invalid", 1), ("https://a.invalid:443", nil)],
      kept: ["1 current https://a.invalid:443 https://a.invalid -"]),
    Merge(
      testDescription: "of two old domains, the lower old_order stays",
      domains: [
        ("https://a.invalid", nil), ("https://b.invalid", 5), ("https://b.invalid:443", 2),
      ],
      kept: [
        "1 current https://a.invalid https://a.invalid -",
        "1 old https://b.invalid:443 https://b.invalid 2",
      ]),
  ]

  private func domainHistory(_ catalog: Catalog) throws -> DoctorStatus? {
    try CatalogDoctor.run(
      database: catalog.database,
      databaseURL: catalog.directory.appendingPathComponent("catalog.sqlite"),
      credentialExists: { _ in true }
    ).checks.first { $0.name == "domain-history" }?.status
  }

  @Test("One backend's domains that become one are merged, the history left alone",
    arguments: merges)
  func merge(scenario: Merge) throws {
    let catalog = try catalogBeforeRekey(
      scenario.domains.map { Stored($0.0, old: $0.1) })
    defer { catalog.remove() }
    let before = try history(catalog)

    try Database.migrate(catalog.database)

    #expect(try stored(catalog) == scenario.kept)
    #expect(try history(catalog) == before)
    #expect(try domainHistory(catalog) == .pass)
  }

  private static let acrossBackends = [
    Stored("https://a.invalid"), Stored("https://b.invalid", old: 1),
    Stored("https://two.invalid", backend: 2),
    Stored("https://b.invalid:443", backend: 2, old: 2),
  ]
  private let collision =
    "These domains of two backends are the same one, because a default port is the same as "
    + "no port: domain row 2 (backend 'one', old, https://b.invalid) and "
    + "domain row 4 (backend 'two', old, https://b.invalid:443). "
    + "Pinax does not merge domains of different backends; the catalog was left as it was."

  @Test("Two backends' domains that become one stop the migration, which names both")
  func collisionStopsTheMigration() throws {
    // Backend `one` also has a pair of its own, which must survive the failure.
    let catalog = try catalogBeforeRekey(
      [Stored("https://a.invalid:443", old: 3)] + Self.acrossBackends)
    defer { catalog.remove() }
    let before = try stored(catalog)

    #expect {
      try Database.migrate(catalog.database)
    } throws: {
      ($0 as? DomainKeyCollisionError)?.description
        == collision.replacingOccurrences(of: "row 4", with: "row 5")
        .replacingOccurrences(of: "row 2", with: "row 3")
    }

    #expect(try stored(catalog) == before)
    let applied = try catalog.database.read { try Database.migrator.appliedMigrations($0) }
    #expect(applied.last == "v7_domain")
  }

  private func backup(_ domains: [Stored]) throws -> CatalogBackup {
    let source = try catalogBeforeRekey(domains)
    defer { source.remove() }
    let backup = try CatalogBackups.create(from: source.database)
    #expect(!backup.migrations.contains(keyMigration))
    return backup
  }

  @Test("Restoring a backup from before the re-keying re-keys and merges the same way",
    arguments: merges)
  func restoreMerges(scenario: Merge) throws {
    let backup = try backup(scenario.domains.map { Stored($0.0, old: $0.1) })
    let target = try emptyCatalog()
    defer { target.remove() }

    let counts = try CatalogBackups.restore(backup, into: target.database)

    #expect(counts.domains == scenario.kept.count)
    #expect(try stored(target) == scenario.kept)
    #expect(try history(target) == backup.tables.backendPrefixHistory.map(\.urlPrefix))
    #expect(try domainHistory(target) == .pass)
  }

  @Test("A backup in which two backends' domains become one restores nothing")
  func restoreCollision() throws {
    let backup = try backup(Self.acrossBackends)
    let target = try emptyCatalog()
    defer { target.remove() }

    #expect {
      _ = try CatalogBackups.restore(backup, into: target.database)
    } throws: {
      ($0 as? DomainKeyCollisionError)?.description == collision
    }

    #expect(try CatalogConfiguration.backends(in: target.database).isEmpty)
    #expect(try keys(target).isEmpty)
  }
}
