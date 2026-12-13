import CatalogCore
import Foundation
import GRDB
import Testing

@testable import pinax

@Suite(.timeLimit(.minutes(2)), .serialized) struct MissingCommandTests {
  // MARK: - Dry run (table & JSON)

  @Test("Dry run table output reports A/B/C sections, dry-run hint, and leaves DB untouched")
  func dryRunTable() async throws {
    let f = try MissingCommandFixture()
    defer { f.remove() }
    try f.seedMixedScenario()

    let before = try f.snapshotCounts()
    let result = try await MissingCommandOperations.run(
      backendSlug: nil,
      apply: false,
      format: .table,
      checkerFactory: { _ in f.mixedChecker() },
      in: f.database
    )

    #expect(result.removal == nil)
    #expect(result.report.checkedCount == 6)
    #expect(result.report.removable.count == 3)
    #expect(result.report.skippedUsed.count == 1)
    #expect(result.report.unverified.count == 1)

    let out = result.output
    #expect(out.contains("Backend: r2 (image-hosting) — checked 6 records"))
    #expect(out.contains("Removable (3):"))
    #expect(out.contains("blog/gone-active.png\tActive\t120 B"))
    #expect(out.contains("blog/gone-archived.png\tArchived\t240 B"))
    #expect(out.contains("blog/stuck-pending.png\tUnfinished deletion\t360 B"))
    #expect(out.contains("Skipped — still used in documents (1 record, 1 file):"))
    #expect(out.contains("blog/used-missing.png"))
    #expect(out.contains("docs / guide.md (L42)"))
    #expect(out.contains("Could not verify (1):"))
    #expect(out.contains("blog/forbidden.png\t403 Forbidden"))
    #expect(out.contains("Dry run: pass --apply to remove 3 records."))

    #expect(try f.snapshotCounts() == before)
  }

  @Test("Dry run JSON output has schema, structured A/B/C, null removed, and leaves DB untouched")
  func dryRunJSON() async throws {
    let f = try MissingCommandFixture()
    defer { f.remove() }
    try f.seedMixedScenario()

    let before = try f.snapshotCounts()
    let result = try await MissingCommandOperations.run(
      backendSlug: "r2",
      apply: false,
      format: .json,
      checkerFactory: { _ in f.mixedChecker() },
      in: f.database
    )

    let root = try parseJSON(result.output)
    #expect(root["schema"] as? String == "pinax.missing.v1")
    #expect(root["backend"] as? String == "r2")
    #expect(root["bucket"] as? String == "image-hosting")
    #expect(root["dry_run"] as? Bool == true)
    #expect(root["checked"] as? Int == 6)
    #expect(root["removed"] is NSNull)

    let removable = try #require(root["removable"] as? [[String: Any]])
    #expect(removable.count == 3)
    #expect(
      removable.map { $0["key"] as? String }
        == ["blog/gone-active.png", "blog/gone-archived.png", "blog/stuck-pending.png"]
    )
    #expect(
      removable.map { $0["kind"] as? String }
        == ["asset", "asset", "pending-deletion"]
    )
    #expect(
      removable.map { $0["status"] as? String }
        == ["active", "archived", "unfinished-deletion"]
    )

    let skippedUsed = try #require(root["skipped_used"] as? [[String: Any]])
    #expect(skippedUsed.count == 1)
    #expect(skippedUsed[0]["key"] as? String == "blog/used-missing.png")
    #expect(skippedUsed[0]["file_count"] as? Int == 1)
    let refs = try #require(skippedUsed[0]["references"] as? [[String: Any]])
    #expect(refs.count == 1)
    #expect(refs[0]["project"] as? String == "docs")
    #expect(refs[0]["path"] as? String == "guide.md")
    #expect(refs[0]["line"] as? Int == 42)
    #expect(refs[0]["source_ref"] as? String == "guide.md#L42")

    let unverified = try #require(root["unverified"] as? [[String: Any]])
    #expect(unverified.count == 1)
    #expect(unverified[0]["key"] as? String == "blog/forbidden.png")
    #expect(unverified[0]["error"] as? String == "403 Forbidden")

    #expect(try f.snapshotCounts() == before)
  }

  // MARK: - --apply

  @Test("--apply removes only removable A records and preserves B (used), C (unverified), and present assets")
  func applyRemovesOnlyA() async throws {
    let f = try MissingCommandFixture()
    defer { f.remove() }
    try f.seedMixedScenario()

    let result = try await MissingCommandOperations.run(
      backendSlug: nil,
      apply: true,
      format: .json,
      checkerFactory: { _ in f.mixedChecker() },
      in: f.database
    )

    let removal = try #require(result.removal)
    #expect(removal.totalRemoved == 3)
    #expect(removal.removedCatalogCount == 2)
    #expect(removal.removedPendingCount == 1)
    #expect(removal.skippedNewlyUsedCount == 0)

    let root = try parseJSON(result.output)
    #expect(root["schema"] as? String == "pinax.missing.v1")
    #expect(root["dry_run"] as? Bool == false)
    let removed = try #require(root["removed"] as? [String: Any])
    #expect(removed["total"] as? Int == 3)
    #expect(removed["catalog"] as? Int == 2)
    #expect(removed["pending_deletion"] as? Int == 1)
    #expect(removed["skipped_newly_used"] as? Int == 0)

    // Verify DB state: present, used-missing (B), and forbidden (C) remain;
    // gone-active, gone-archived, and stuck-pending (A) are gone; no new tombstones written.
    let remainingAssets = try f.assetKeys()
    #expect(
      remainingAssets
        == ["blog/forbidden.png", "blog/ok.png", "blog/used-missing.png"]
    )
    let remainingPending = try f.pendingKeys()
    #expect(remainingPending.isEmpty)
  }

  @Test("--apply table output prints removed summary and kept counts")
  func applyTableOutput() async throws {
    let f = try MissingCommandFixture()
    defer { f.remove() }
    try f.seedMixedScenario()

    let result = try await MissingCommandOperations.run(
      backendSlug: nil,
      apply: true,
      format: .table,
      checkerFactory: { _ in f.mixedChecker() },
      in: f.database
    )

    let out = result.output
    #expect(out.contains("Removed (3):"))
    #expect(out.contains("Removed 3 records (2 catalog, 1 unfinished deletion)."))
    #expect(out.contains("Kept 1 still used in documents."))
    #expect(out.contains("Left 1 unverified."))
    #expect(!out.contains("Dry run:"))
  }

  // MARK: - 0 missing

  @Test("0-missing output reports all records present in table and empty arrays in JSON")
  func zeroMissing() async throws {
    let f = try MissingCommandFixture()
    defer { f.remove() }
    try f.seedAsset("blog/ok-1.png", sha: f.sha("1"), state: .active, byteSize: 100)
    try f.seedAsset("blog/ok-2.png", sha: f.sha("2"), state: .archived, byteSize: 200)

    let checker = StubHeadChecker { _ in .present(sha256: nil) }

    let tableResult = try await MissingCommandOperations.run(
      backendSlug: nil,
      apply: false,
      format: .table,
      checkerFactory: { _ in checker },
      in: f.database
    )
    #expect(tableResult.output == "All 2 records are in image-hosting (r2).")

    let jsonResult = try await MissingCommandOperations.run(
      backendSlug: nil,
      apply: false,
      format: .json,
      checkerFactory: { _ in checker },
      in: f.database
    )
    let root = try parseJSON(jsonResult.output)
    #expect(root["schema"] as? String == "pinax.missing.v1")
    #expect(root["checked"] as? Int == 2)
    #expect((root["removable"] as? [Any])?.isEmpty == true)
    #expect((root["skipped_used"] as? [Any])?.isEmpty == true)
    #expect((root["unverified"] as? [Any])?.isEmpty == true)
    #expect(root["removed"] is NSNull)
  }

  // MARK: - Backend resolution & missing credentials

  @Test("Backend resolution errors cleanly for 0 backends, multiple backends without flag, and unknown slug")
  func backendResolution() async throws {
    let f = try MissingCommandFixture(seedDefaultBackend: false)
    defer { f.remove() }

    // 0 backends
    do {
      _ = try MissingCommandOperations.resolveBackend(slug: nil, in: f.database)
      Issue.record("Expected CLIError for 0 backends")
    } catch let error as CLIError {
      #expect(error.exitCode == CLIExit.notFound)
    }

    // 1 backend -> auto-selected
    let first = try f.addBackend(slug: "r2", bucket: "image-hosting")
    let autoSelected = try MissingCommandOperations.resolveBackend(slug: nil, in: f.database)
    #expect(autoSelected.slug == first.slug)

    // 2 backends -> requires --backend
    _ = try f.addBackend(slug: "b2", bucket: "backup-bucket")
    do {
      _ = try MissingCommandOperations.resolveBackend(slug: nil, in: f.database)
      Issue.record("Expected CLIError for multiple backends")
    } catch let error as CLIError {
      #expect(error.exitCode == CLIExit.usage)
      #expect(error.description.contains("--backend"))
    }

    // Explicit --backend works
    let explicit = try MissingCommandOperations.resolveBackend(slug: "b2", in: f.database)
    #expect(explicit.slug == "b2")

    // Unknown slug -> CatalogConfigurationError.backendNotFound (exit 66)
    do {
      _ = try MissingCommandOperations.resolveBackend(slug: "nope", in: f.database)
      Issue.record("Expected backendNotFound")
    } catch let error as CatalogConfigurationError {
      #expect(CLIExit.code(for: error) == CLIExit.notFound)
    }
  }

  @Test("CLI exits 78 when backend credentials are missing")
  func missingCredentialsExits78() throws {
    let f = try MissingCommandFixture()
    defer { f.remove() }

    // Use a backend with an empty keychain_ref and no env vars so Keychain is not touched.
    try f.database.write { db in
      try db.execute(sql: "UPDATE backend SET keychain_ref = '' WHERE slug = 'r2'")
    }

    let result = try CLIProcess.run(["missing"], in: f.directory)
    #expect(result.status == CLIExit.credentials)
    #expect(result.stderr.contains("Error:"))
  }
}

// MARK: - Helpers

private func parseJSON(_ text: String) throws -> [String: Any] {
  try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

private actor StubHeadChecker: ObjectHeadChecking {
  private let handler: @Sendable (String) async throws -> ObjectPresence

  init(handler: @escaping @Sendable (String) async throws -> ObjectPresence) {
    self.handler = handler
  }

  func head(key: String) async throws -> ObjectPresence {
    try await handler(key)
  }
}

private struct MissingCommandFixture {
  let directory: URL
  let database: CatalogDatabasePool
  var defaultBackendID: Int64?

  init(seedDefaultBackend: Bool = true) throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-missing-cmd-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let dbURL = directory.appendingPathComponent("catalog.sqlite")
    database = try Database.open(at: dbURL)
    try Database.migrate(database)
    if seedDefaultBackend {
      let backend = try addBackend(slug: "r2", bucket: "image-hosting")
      defaultBackendID = backend.id
    }
  }

  func remove() {
    try? FileManager.default.removeItem(at: directory)
  }

  @discardableResult
  func addBackend(slug: String, bucket: String) throws -> Backend {
    try CatalogConfiguration.addBackend(
      slug: slug,
      endpoint: "https://example.invalid",
      bucket: bucket,
      region: "auto",
      urlPrefix: "https://cdn.example.invalid",
      keychainReference: "test.\(slug).\(UUID().uuidString)",
      to: database
    )
  }

  func sha(_ seed: String) -> String {
    let hex = Data(seed.utf8).map { String(format: "%02x", $0) }.joined()
    return String((hex + String(repeating: "0", count: 64)).prefix(64))
  }

  @discardableResult
  func seedAsset(
    _ key: String,
    sha: String,
    state: AssetState,
    byteSize: Int64
  ) throws -> Int64 {
    let backendID = try #require(defaultBackendID)
    return try database.write { db in
      try Asset(
        sha256: sha,
        backendID: backendID,
        key: key,
        byteSize: byteSize,
        mime: "image/png",
        state: state.rawValue,
        meta: "{}",
        uploadedAt: "2026-01-01T00:00:00Z",
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z"
      ).insertAndFetch(db).id!
    }
  }

  func seedPendingDeletion(
    _ key: String,
    sha: String,
    byteSize: Int64,
    keepRemote: Bool = false
  ) throws {
    let backendID = try #require(defaultBackendID)
    try database.write { db in
      try db.execute(
        sql: """
          INSERT INTO pending_deletion
            (backend_id, key, sha256, byte_size, keep_remote, phase, snapshot, requested_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')
          """,
        arguments: [
          backendID,
          key,
          sha,
          byteSize,
          keepRemote ? 1 : 0,
          keepRemote ? DeletionPhase.kept.rawValue : DeletionPhase.staged.rawValue,
        ]
      )
    }
  }

  func seedLiveUsage(assetID: Int64, key: String, projectSlug: String, sourceRef: String) throws {
    let backendID = try #require(defaultBackendID)
    try database.write { db in
      try db.execute(
        sql: """
          INSERT INTO project (slug, name, backend_id, created_at, updated_at)
          VALUES (?, ?, ?, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')
          """,
        arguments: [projectSlug, projectSlug, backendID]
      )
      let projectID = db.lastInsertedRowID
      try db.execute(
        sql: "INSERT INTO scan (project_id, started_at, finished_at) VALUES (?, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')",
        arguments: [projectID]
      )
      let scanID = db.lastInsertedRowID
      try db.execute(
        sql: "UPDATE project SET last_scan_id = ? WHERE id = ?",
        arguments: [scanID, projectID]
      )
      try db.execute(
        sql: """
          INSERT INTO usage (project_id, asset_id, raw_url, source_ref, first_seen, last_seen, last_scan_id)
          VALUES (?, ?, ?, ?, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', ?)
          """,
        arguments: [projectID, assetID, "https://cdn.example.invalid/\(key)", sourceRef, scanID]
      )
    }
  }

  func seedMixedScenario() throws {
    try seedAsset("blog/ok.png", sha: sha("ok"), state: .active, byteSize: 100)
    try seedAsset("blog/gone-active.png", sha: sha("ga"), state: .active, byteSize: 120)
    try seedAsset("blog/gone-archived.png", sha: sha("gar"), state: .archived, byteSize: 240)
    try seedPendingDeletion("blog/stuck-pending.png", sha: sha("sp"), byteSize: 360)
    let usedID = try seedAsset("blog/used-missing.png", sha: sha("used"), state: .active, byteSize: 480)
    try seedLiveUsage(assetID: usedID, key: "blog/used-missing.png", projectSlug: "docs", sourceRef: "guide.md#L42")
    try seedAsset("blog/forbidden.png", sha: sha("403"), state: .active, byteSize: 600)
  }

  func mixedChecker() -> StubHeadChecker {
    StubHeadChecker { key in
      switch key {
      case "blog/ok.png":
        return .present(sha256: nil)
      case "blog/gone-active.png", "blog/gone-archived.png", "blog/stuck-pending.png",
        "blog/used-missing.png":
        return .absent
      case "blog/forbidden.png":
        throw ObjectDeleteError.permissionDenied(backend: "r2", operation: "HeadObject")
      default:
        return .present(sha256: nil)
      }
    }
  }

  func snapshotCounts() throws -> (assets: Int, pending: Int) {
    try database.read { db in
      let assets = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset") ?? 0
      let pending = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending_deletion") ?? 0
      return (assets, pending)
    }
  }

  func assetKeys() throws -> [String] {
    try database.read { db in
      try String.fetchAll(db, sql: "SELECT key FROM asset ORDER BY key")
    }
  }

  func pendingKeys() throws -> [String] {
    try database.read { db in
      try String.fetchAll(db, sql: "SELECT key FROM pending_deletion ORDER BY key")
    }
  }
}
