import CatalogCore
import Foundation
import GRDB
import Testing

@Suite struct ManagementOperationsTests {
  private let now = Date(timeIntervalSince1970: 1_700_000_000)

  private func withDatabase(_ body: (DatabasePool) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("catalog-mgmt-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(database)
    try body(database)
  }

  @discardableResult
  private func seedBackend(
    slug: String = "r2",
    endpoint: String = "https://s3.example.com",
    bucket: String = "images",
    region: String = "auto",
    urlPrefix: String = "https://cdn.example.com",
    keychainRef: String = "backend.r2",
    in database: DatabasePool
  ) throws -> Backend {
    try CatalogConfiguration.addBackend(
      slug: slug,
      endpoint: endpoint,
      bucket: bucket,
      region: region,
      urlPrefix: urlPrefix,
      keychainReference: keychainRef,
      to: database,
      now: now
    )
  }

  @discardableResult
  private func seedAsset(
    index: Int,
    backendID: Int64,
    projectID: Int64? = nil,
    in database: DatabasePool
  ) throws -> Asset {
    let sha = String(format: "%064x", index + 1)
    let ts = "2026-08-01T00:00:00Z"
    return try database.write { db in
      let asset = try Asset(
        sha256: sha,
        backendID: backendID,
        key: "img/asset-\(index).png",
        byteSize: Int64(1024 + index),
        width: 800,
        height: 600,
        mime: "image/png",
        originalFilename: "asset-\(index).png",
        uploadedAt: ts,
        createdAt: ts,
        updatedAt: ts
      ).insertAndFetch(db)
      if let projectID, let assetID = asset.id {
        try db.execute(
          sql: "INSERT INTO asset_project (asset_id, project_id, added_at) VALUES (?, ?, ?)",
          arguments: [assetID, projectID, ts]
        )
      }
      return asset
    }
  }

  // MARK: - deleteProject

  @Test("deleteProject removes memberships, scans, and usage while keeping assets untouched")
  func deleteProjectRemovesMetadataAndKeepsAssets() throws {
    try withDatabase { database in
      let backend = try seedBackend(in: database)
      let blog = try CatalogConfiguration.addProject(
        slug: "blog", name: "Blog", keyPrefix: "blog", backendSlug: "r2", to: database, now: now)
      let notes = try CatalogConfiguration.addProject(
        slug: "notes", name: "Notes", keyPrefix: "notes", backendSlug: "r2", to: database, now: now)
      let blogID = try #require(blog.id)
      let notesID = try #require(notes.id)
      let backendID = try #require(backend.id)

      let a1 = try seedAsset(index: 0, backendID: backendID, projectID: blogID, in: database)
      let a2 = try seedAsset(index: 1, backendID: backendID, projectID: blogID, in: database)
      try database.write { db in
        try db.execute(
          sql: "INSERT INTO asset_project (asset_id, project_id, added_at) VALUES (?, ?, '2026-08-01T00:00:00Z')",
          arguments: [a2.id!, notesID]
        )
        try db.execute(
          sql: """
            INSERT INTO scan (project_id, started_at, finished_at, coverage, found_count)
            VALUES (?, '2026-08-02T00:00:00Z', '2026-08-02T00:00:01Z', '[]', 2)
            """,
          arguments: [blogID]
        )
        let scanID = db.lastInsertedRowID
        try db.execute(
          sql: "UPDATE project SET last_scan_id = ? WHERE id = ?",
          arguments: [scanID, blogID]
        )
        try db.execute(
          sql: """
            INSERT INTO usage
              (project_id, asset_id, raw_url, source_ref, first_seen, last_seen, last_scan_id)
            VALUES
              (?, ?, 'https://cdn.example.com/img/asset-0.png', 'posts/a.md',
               '2026-08-02T00:00:00Z', '2026-08-02T00:00:00Z', ?),
              (?, ?, 'https://cdn.example.com/img/asset-1.png', 'posts/b.md',
               '2026-08-02T00:00:00Z', '2026-08-02T00:00:00Z', ?)
            """,
          arguments: [blogID, a1.id!, scanID, blogID, a2.id!, scanID]
        )
      }

      let dryRun = try CatalogConfiguration.deleteProject(slug: "blog", dryRun: true, in: database)
      #expect(
        dryRun
          == ProjectDeletionSummary(
            slug: "blog", name: "Blog", memberAssetCount: 2, scanCount: 1, usageCount: 2))
      #expect(try CatalogConfiguration.projects(in: database).map(\.slug) == ["blog", "notes"])

      let deleted = try CatalogConfiguration.deleteProject(slug: "blog", dryRun: false, in: database)
      #expect(deleted == dryRun)
      #expect(try CatalogConfiguration.projects(in: database).map(\.slug) == ["notes"])

      try database.read { db in
        let assetCount = try Asset.fetchCount(db)
        let blogMembers = try Int.fetchOne(
          db, sql: "SELECT COUNT(*) FROM asset_project WHERE project_id = ?", arguments: [blogID])
        let notesMembers = try Int.fetchOne(
          db, sql: "SELECT COUNT(*) FROM asset_project WHERE project_id = ?", arguments: [notesID])
        let blogScans = try Int.fetchOne(
          db, sql: "SELECT COUNT(*) FROM scan WHERE project_id = ?", arguments: [blogID])
        let blogUsage = try Int.fetchOne(
          db, sql: "SELECT COUNT(*) FROM usage WHERE project_id = ?", arguments: [blogID])
        #expect(assetCount == 2)
        #expect(blogMembers == 0)
        #expect(notesMembers == 1)
        #expect(blogScans == 0)
        #expect(blogUsage == 0)
      }
    }
  }

  @Test("deleteProject throws projectNotFound for missing slug")
  func deleteMissingProjectThrows() throws {
    try withDatabase { database in
      #expect(throws: CatalogConfigurationError.projectNotFound("ghost")) {
        _ = try CatalogConfiguration.deleteProject(slug: "ghost", in: database)
      }
    }
  }

  // MARK: - deleteBackend

  @Test("deleteBackend removes empty backend and cascades domains and history")
  func deleteEmptyBackendCascadesDomains() throws {
    try withDatabase { database in
      let backend = try seedBackend(in: database)
      let backendID = try #require(backend.id)
      try CatalogConfiguration.addOldDomain("https://old.example.com", backendSlug: "r2", in: database, now: now)
      try database.write { db in
        try db.execute(
          sql: """
            INSERT INTO run (kind, backend_id, state, dry_run, started_at, params)
            VALUES ('rewrite', ?, 'finished', 0, '2026-08-01T00:00:00Z', '{}')
            """,
          arguments: [backendID]
        )
      }

      let preview = try CatalogConfiguration.deleteBackend(slug: "r2", dryRun: true, in: database)
      #expect(
        preview
          == BackendDeletionSummary(
            slug: "r2", bucket: "images", domainCount: 2, keychainReference: "backend.r2",
            credentialsMayBeShared: true))
      #expect(try CatalogConfiguration.backends(in: database).count == 1)

      let deleted = try CatalogConfiguration.deleteBackend(slug: "r2", dryRun: false, in: database)
      #expect(deleted == preview)
      #expect(try CatalogConfiguration.backends(in: database).isEmpty)

      try database.read { db in
        let domainCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM domain")
        let historyCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM backend_prefix_history")
        let runCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM run")
        let runBackendID = try Int64.fetchOne(db, sql: "SELECT backend_id FROM run")
        #expect(domainCount == 0)
        #expect(historyCount == 0)
        #expect(runCount == 1)
        #expect(runBackendID == nil)
      }
    }
  }

  @Test("deleteBackend blocks when assets, pending deletions, or projects reference it")
  func deleteBackendBlockedByReferences() throws {
    try withDatabase { database in
      let backend = try seedBackend(in: database)
      let backendID = try #require(backend.id)

      // 1. Project blocker
      _ = try CatalogConfiguration.addProject(
        slug: "blog", name: "Blog", keyPrefix: "blog", backendSlug: "r2", to: database, now: now)
      #expect(
        throws: CatalogConfigurationError.backendInUse(
          slug: "r2",
          blockers: BackendDeletionBlockers(assetCount: 0, pendingDeletionCount: 0, projectSlugs: ["blog"]))
      ) {
        _ = try CatalogConfiguration.deleteBackend(slug: "r2", dryRun: true, in: database)
      }

      // 2. Asset + pending deletion blockers
      _ = try seedAsset(index: 0, backendID: backendID, in: database)
      try database.write { db in
        try db.execute(
          sql: """
            INSERT INTO pending_deletion
              (backend_id, key, sha256, byte_size, keep_remote, phase, snapshot, requested_at, updated_at)
            VALUES
              (?, 'img/gone.png', ?, 100, 0, 'staged', '{}', '2026-08-01T00:00:00Z', '2026-08-01T00:00:00Z')
            """,
          arguments: [backendID, String(repeating: "a", count: 64)]
        )
      }
      #expect(
        throws: CatalogConfigurationError.backendInUse(
          slug: "r2",
          blockers: BackendDeletionBlockers(
            assetCount: 1, pendingDeletionCount: 1, projectSlugs: ["blog"]))
      ) {
        _ = try CatalogConfiguration.deleteBackend(slug: "r2", dryRun: false, in: database)
      }
      #expect(try CatalogConfiguration.backends(in: database).count == 1)
    }
  }

  @Test("deleteBackend throws backendNotFound for missing slug")
  func deleteMissingBackendThrows() throws {
    try withDatabase { database in
      #expect(throws: CatalogConfigurationError.backendNotFound("ghost")) {
        _ = try CatalogConfiguration.deleteBackend(slug: "ghost", in: database)
      }
    }
  }

  // MARK: - setBackendConnection

  @Test("setBackendConnection updates endpoint and region without touching url_prefix or domain")
  func setBackendConnectionUpdatesEndpointAndRegion() throws {
    try withDatabase { database in
      let before = try seedBackend(in: database)
      let backendID = try #require(before.id)
      _ = try seedAsset(index: 0, backendID: backendID, in: database)
      let domainsBefore = try database.read { try CatalogDomains.all(in: $0) }

      let dry = try CatalogConfiguration.setBackendConnection(
        slug: "r2",
        endpoint: "https://new-s3.example.com///",
        region: "us-east-1",
        dryRun: true,
        in: database,
        now: now.addingTimeInterval(60)
      )
      #expect(dry.changed)
      #expect(dry.after.endpoint == "https://new-s3.example.com")
      #expect(dry.after.region == "us-east-1")
      #expect(dry.after.bucket == "images")
      #expect(dry.after.urlPrefix == "https://cdn.example.com")
      #expect(try CatalogConfiguration.backend(slug: "r2", in: database).endpoint == "https://s3.example.com")

      let applied = try CatalogConfiguration.setBackendConnection(
        slug: "r2",
        endpoint: "https://new-s3.example.com///",
        region: "us-east-1",
        dryRun: false,
        in: database,
        now: now.addingTimeInterval(60)
      )
      #expect(applied.changed)
      #expect(applied.after.endpoint == "https://new-s3.example.com")
      #expect(applied.after.region == "us-east-1")
      #expect(applied.after.urlPrefix == "https://cdn.example.com")
      let domainsAfter = try database.read { try CatalogDomains.all(in: $0) }
      #expect(domainsAfter == domainsBefore)

      let noOp = try CatalogConfiguration.setBackendConnection(
        slug: "r2",
        endpoint: "https://new-s3.example.com/",
        in: database,
        now: now.addingTimeInterval(120)
      )
      #expect(!noOp.changed)
      #expect(noOp.after == applied.after)
    }
  }

  @Test("setBackendConnection allows bucket change on empty backend and gates non-empty backend behind confirmed")
  func setBackendConnectionBucketGuard() throws {
    try withDatabase { database in
      let empty = try seedBackend(in: database)
      let emptyUpdated = try CatalogConfiguration.setBackendConnection(
        slug: "r2",
        bucket: "new-bucket",
        in: database,
        now: now.addingTimeInterval(10)
      )
      #expect(emptyUpdated.changed)
      #expect(emptyUpdated.after.bucket == "new-bucket")

      _ = try seedAsset(index: 0, backendID: try #require(empty.id), in: database)

      #expect(
        throws: CatalogConfigurationError.bucketChangeBlocked(
          slug: "r2", assetCount: 1, pendingDeletionCount: 0)
      ) {
        _ = try CatalogConfiguration.setBackendConnection(
          slug: "r2", bucket: "another-bucket", dryRun: true, in: database)
      }

      let confirmed = try CatalogConfiguration.setBackendConnection(
        slug: "r2",
        bucket: "another-bucket",
        confirmed: true,
        in: database,
        now: now.addingTimeInterval(20)
      )
      #expect(confirmed.changed)
      #expect(confirmed.after.bucket == "another-bucket")
      #expect(confirmed.assetCount == 1)
    }
  }

  @Test("setBackendConnection validates inputs")
  func setBackendConnectionValidation() throws {
    try withDatabase { database in
      _ = try seedBackend(in: database)
      #expect(throws: CatalogConfigurationError.noBackendChanges) {
        _ = try CatalogConfiguration.setBackendConnection(slug: "r2", in: database)
      }
      #expect(throws: CatalogConfigurationError.invalidBackendEndpoint("ftp://bad")) {
        _ = try CatalogConfiguration.setBackendConnection(
          slug: "r2", endpoint: "ftp://bad", in: database)
      }
      #expect(throws: CatalogConfigurationError.invalidBackendEndpoint("https://")) {
        _ = try CatalogConfiguration.setBackendConnection(
          slug: "r2", endpoint: "https://", in: database)
      }
      #expect(throws: CatalogConfigurationError.emptyBackendBucket) {
        _ = try CatalogConfiguration.setBackendConnection(slug: "r2", bucket: "   ", in: database)
      }
      #expect(throws: CatalogConfigurationError.emptyBackendRegion) {
        _ = try CatalogConfiguration.setBackendConnection(slug: "r2", region: "\n", in: database)
      }
      #expect(throws: CatalogConfigurationError.backendNotFound("ghost")) {
        _ = try CatalogConfiguration.setBackendConnection(
          slug: "ghost", region: "us-east-1", in: database)
      }
    }
  }

  // MARK: - renameTag & deleteTag

  @Test("renameTag renames, handles same-name no-op, conflicts, and merges overlapping assets")
  func renameTagScenarios() throws {
    try withDatabase { database in
      let backend = try seedBackend(in: database)
      let backendID = try #require(backend.id)
      let a1 = try seedAsset(index: 0, backendID: backendID, in: database)
      let a2 = try seedAsset(index: 1, backendID: backendID, in: database)
      let a3 = try seedAsset(index: 2, backendID: backendID, in: database)

      try CatalogAssets.addTag("cats", to: a1.key, in: database)
      try CatalogAssets.addTag("cats", to: a2.key, in: database)
      try CatalogAssets.addTag("felines", to: a2.key, in: database)
      try CatalogAssets.addTag("felines", to: a3.key, in: database)

      // Dry run rename
      let dry = try CatalogAssets.renameTag(
        from: "cats", to: "kittens", dryRun: true, in: database)
      #expect(
        dry == TagRenameResult(oldName: "cats", newName: "kittens", affectedAssetCount: 2, merged: false))
      #expect(try CatalogAssets.tagSummaries(in: database).map(\.name) == ["cats", "felines"])

      // Normal rename
      let renamed = try CatalogAssets.renameTag(from: "cats", to: "kittens", in: database)
      #expect(renamed == dry)
      #expect(try CatalogAssets.details(a1.key, in: database).tags == ["kittens"])

      // Same name no-op
      let noop = try CatalogAssets.renameTag(from: "kittens", to: " kittens ", in: database)
      #expect(
        noop == TagRenameResult(oldName: "kittens", newName: "kittens", affectedAssetCount: 0, merged: false))

      // Conflict refused without merge
      #expect(throws: AssetCatalogError.tagAlreadyExists("felines")) {
        _ = try CatalogAssets.renameTag(from: "kittens", to: "felines", merge: false, in: database)
      }

      // Conflict merged with overlapping asset (a2 has both kittens & felines)
      let mergedDry = try CatalogAssets.renameTag(
        from: "kittens", to: "felines", merge: true, dryRun: true, in: database)
      #expect(
        mergedDry
          == TagRenameResult(oldName: "kittens", newName: "felines", affectedAssetCount: 2, merged: true))
      #expect(try CatalogAssets.tagSummaries(in: database).map(\.name) == ["felines", "kittens"])

      let merged = try CatalogAssets.renameTag(
        from: "kittens", to: "felines", merge: true, in: database)
      #expect(merged == mergedDry)
      #expect(
        try CatalogAssets.tagSummaries(in: database)
          == [TagSummary(name: "felines", assetCount: 3)])
      #expect(try CatalogAssets.details(a1.key, in: database).tags == ["felines"])
      #expect(try CatalogAssets.details(a2.key, in: database).tags == ["felines"])
      #expect(try CatalogAssets.details(a3.key, in: database).tags == ["felines"])
    }
  }

  @Test("renameTag and deleteTag throw on missing or invalid tags")
  func tagValidationAndMissing() throws {
    try withDatabase { database in
      #expect(throws: AssetCatalogError.invalidTag("  ")) {
        _ = try CatalogAssets.renameTag(from: "  ", to: "b", in: database)
      }
      #expect(throws: AssetCatalogError.invalidTag("")) {
        _ = try CatalogAssets.renameTag(from: "a", to: "", in: database)
      }
      #expect(throws: AssetCatalogError.tagNotFound("missing")) {
        _ = try CatalogAssets.renameTag(from: "missing", to: "new", in: database)
      }
      #expect(throws: AssetCatalogError.invalidTag(" ")) {
        _ = try CatalogAssets.deleteTag(" ", in: database)
      }
      #expect(throws: AssetCatalogError.tagNotFound("missing")) {
        _ = try CatalogAssets.deleteTag("missing", in: database)
      }
    }
  }

  @Test("deleteTag deletes tag and asset_tag rows while leaving assets intact")
  func deleteTagKeepsAssets() throws {
    try withDatabase { database in
      let backend = try seedBackend(in: database)
      let backendID = try #require(backend.id)
      let a1 = try seedAsset(index: 0, backendID: backendID, in: database)
      let a2 = try seedAsset(index: 1, backendID: backendID, in: database)
      try CatalogAssets.addTag("hero", to: a1.key, in: database)
      try CatalogAssets.addTag("hero", to: a2.key, in: database)
      try CatalogAssets.addTag("keep", to: a1.key, in: database)

      let dry = try CatalogAssets.deleteTag("hero", dryRun: true, in: database)
      #expect(dry == TagDeletionResult(name: "hero", affectedAssetCount: 2))
      #expect(try CatalogAssets.tagSummaries(in: database).count == 2)

      let deleted = try CatalogAssets.deleteTag("hero", dryRun: false, in: database)
      #expect(deleted == dry)
      #expect(try CatalogAssets.tagSummaries(in: database) == [TagSummary(name: "keep", assetCount: 1)])
      #expect(try CatalogAssets.details(a1.key, in: database).tags == ["keep"])
      #expect(try CatalogAssets.details(a2.key, in: database).tags.isEmpty)
      try database.read { db in
        let assetCount = try Asset.fetchCount(db)
        #expect(assetCount == 2)
      }
    }
  }
}
