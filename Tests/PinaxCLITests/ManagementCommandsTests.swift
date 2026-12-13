import ArgumentParser
import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import Testing
@testable import pinax

@Suite(.timeLimit(.minutes(2))) struct ManagementCommandsTests {
  private func parse<T: ParsableCommand>(_ arguments: [String], as: T.Type) throws -> T {
    try #require(try Pinax.parseAsRoot(arguments) as? T)
  }

  private func parseJSON(_ text: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  private func withFixture(
    _ body: (DatabasePool, URL) async throws -> Void
  ) async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(database, directory)
  }

  // MARK: - project rm

  @Test("project rm refuses without --confirm, supports --dry-run, and deletes with --confirm")
  func projectRemoveCLI() async throws {
    try await withFixture { database, directory in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z", projectSlug: "blog")
      try seedLiveUsage(database, projectSlug: "blog", sha256: String(format: "%064x", 1), count: 2)

      // Missing project -> 66
      let missing = try CLIProcess.run(["project", "rm", "ghost"], in: directory)
      #expect(missing.status == 66)

      // Without --confirm -> 77, writes nothing, prints plan + hint
      let refused = try CLIProcess.run(["project", "rm", "blog"], in: directory)
      #expect(refused.status == 77)
      #expect(refused.stdout.contains("slug: blog"))
      #expect(refused.stdout.contains("member-assets: 1"))
      #expect(refused.stdout.contains("scans: 1"))
      #expect(refused.stdout.contains("usage-references: 2"))
      #expect(refused.stderr.contains("--confirm"))
      #expect(try CatalogConfiguration.projects(in: database).count == 2)

      // --dry-run JSON -> 0, stderr note, writes nothing
      let dry = try CLIProcess.run(
        ["project", "rm", "blog", "--dry-run", "--format", "json"], in: directory)
      #expect(dry.status == 0)
      #expect(dry.stderr == "Dry run: nothing was written.\n")
      let dryJSON = try parseJSON(dry.stdout)
      #expect(dryJSON["schema"] as? String == "pinax.project-delete.v1")
      #expect(dryJSON["dry_run"] as? Bool == true)
      let dryProject = try #require(dryJSON["project"] as? [String: Any])
      #expect(dryProject["slug"] as? String == "blog")
      #expect(dryProject["name"] as? String == "Blog")
      #expect(dryProject["member_assets"] as? Int == 1)
      #expect(dryProject["scans"] as? Int == 1)
      #expect(dryProject["usage_references"] as? Int == 2)
      #expect(try CatalogConfiguration.projects(in: database).count == 2)

      // --confirm JSON -> 0, removes project/scan/usage, keeps asset
      let confirmed = try CLIProcess.run(
        ["project", "rm", "blog", "--confirm", "--format", "json"], in: directory)
      #expect(confirmed.status == 0)
      #expect(confirmed.stderr.isEmpty)
      let confirmedJSON = try parseJSON(confirmed.stdout)
      #expect(confirmedJSON["schema"] as? String == "pinax.project-delete.v1")
      #expect(confirmedJSON["dry_run"] as? Bool == false)
      #expect(try CatalogConfiguration.projects(in: database).map(\.slug) == ["notes"])
      let remainingAssets = try await database.read { try Asset.fetchCount($0) }
      #expect(remainingAssets == 1)
    }
  }

  // MARK: - backend rm

  @Test("backend rm enforces blockers, confirmation, dry-run, and keychain cleanup options")
  func backendRemoveCLI() async throws {
    try await withFixture { database, directory in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z", projectSlug: "blog")
      _ = try CatalogConfiguration.addBackend(
        slug: "spare",
        endpoint: "https://spare.example.invalid",
        bucket: "spare-bucket",
        region: "eu-west-1",
        urlPrefix: "https://spare-cdn.example.invalid",
        keychainReference: "",
        to: database
      )
      _ = try CatalogConfiguration.addBackend(
        slug: "spare-creds",
        endpoint: "https://spare2.example.invalid",
        bucket: "spare2-bucket",
        region: "us-east-1",
        urlPrefix: "https://spare2-cdn.example.invalid",
        keychainReference: "backend.spare-creds",
        to: database
      )

      // Missing backend -> 66
      #expect(try CLIProcess.run(["backend", "rm", "ghost"], in: directory).status == 66)

      // In-use backend -> 77 (both without --confirm and with --dry-run / --confirm)
      #expect(try CLIProcess.run(["backend", "rm", "r2"], in: directory).status == 77)
      #expect(try CLIProcess.run(["backend", "rm", "r2", "--dry-run"], in: directory).status == 77)
      #expect(try CLIProcess.run(["backend", "rm", "r2", "--confirm"], in: directory).status == 77)

      // Unused without --confirm -> 77
      let refused = try CLIProcess.run(["backend", "rm", "spare"], in: directory)
      #expect(refused.status == 77)
      #expect(refused.stdout.contains("slug: spare"))
      #expect(refused.stderr.contains("--confirm"))

      // --dry-run JSON -> 0
      let dry = try CLIProcess.run(
        ["backend", "rm", "spare", "--dry-run", "--format", "json"], in: directory)
      #expect(dry.status == 0)
      #expect(dry.stderr == "Dry run: nothing was written.\n")
      let dryJSON = try parseJSON(dry.stdout)
      #expect(dryJSON["schema"] as? String == "pinax.backend-delete.v1")
      #expect(dryJSON["dry_run"] as? Bool == true)
      let dryBackend = try #require(dryJSON["backend"] as? [String: Any])
      #expect(dryBackend["slug"] as? String == "spare")
      #expect(dryBackend["bucket"] as? String == "spare-bucket")
      #expect(dryBackend["domains_removed"] as? Int == 1)
      #expect(dryBackend["credentials_removed"] as? Bool == false)

      // --confirm via binary when keychainRef is empty
      let confirmedEmptyKeychain = try CLIProcess.run(
        ["backend", "rm", "spare", "--confirm", "--format", "json"], in: directory)
      #expect(confirmedEmptyKeychain.status == 0)
      let confirmedEmptyJSON = try parseJSON(confirmedEmptyKeychain.stdout)
      let confirmedEmptyBackend = try #require(confirmedEmptyJSON["backend"] as? [String: Any])
      #expect(confirmedEmptyBackend["credentials_removed"] as? Bool == false)

      // --keep-credentials skips Keychain delete (tested in-process with stubbed Keychain closure)
      var deletedRefs: [String] = []
      let keepReport = try parse(
        ["backend", "rm", "spare-creds", "--confirm", "--keep-credentials", "--format", "json"],
        as: BackendRemove.self
      ).perform(in: database) { ref in
        deletedRefs.append(ref)
      }
      #expect(deletedRefs.isEmpty)
      let keepBackend = try #require(try parseJSON(keepReport.output)["backend"] as? [String: Any])
      #expect(keepBackend["credentials_removed"] as? Bool == false)

      // Default --confirm deletes Keychain entry via injected seam, and warns instead of failing if Keychain throws
      _ = try CatalogConfiguration.addBackend(
        slug: "spare-warn",
        endpoint: "https://spare3.example.invalid",
        bucket: "spare3-bucket",
        region: "us-west-2",
        urlPrefix: "https://spare3-cdn.example.invalid",
        keychainReference: CatalogConfiguration.newKeychainReference(forBackend: "spare-warn"),
        to: database
      )
      let warnReport = try parse(
        ["backend", "rm", "spare-warn", "--confirm", "--format", "json"],
        as: BackendRemove.self
      ).perform(in: database) { _ in
        throw KeychainError.unexpectedStatus(-1)
      }
      #expect(warnReport.notes.contains { $0.contains("warning:") })
      let warnBackend = try #require(try parseJSON(warnReport.output)["backend"] as? [String: Any])
      #expect(warnBackend["credentials_removed"] as? Bool == false)
      #expect(try CatalogConfiguration.backends(in: database).map(\.slug) == ["r2"])

      let clean = try CatalogConfiguration.addBackend(
        slug: "spare-clean",
        endpoint: "https://spare4.example.invalid",
        bucket: "spare4-bucket",
        region: "us-west-2",
        urlPrefix: "https://spare4-cdn.example.invalid",
        keychainReference: CatalogConfiguration.newKeychainReference(forBackend: "spare-clean"),
        to: database
      )
      let cleanReport = try parse(
        ["backend", "rm", "spare-clean", "--confirm", "--format", "json"],
        as: BackendRemove.self
      ).perform(in: database) { ref in
        deletedRefs.append(ref)
      }
      #expect(deletedRefs == [clean.keychainRef])
      let cleanBackend = try #require(try parseJSON(cleanReport.output)["backend"] as? [String: Any])
      #expect(cleanBackend["credentials_removed"] as? Bool == true)

      // An old-format entry may be another library's: kept, and said so
      _ = try CatalogConfiguration.addBackend(
        slug: "spare-old",
        endpoint: "https://spare5.example.invalid",
        bucket: "spare5-bucket",
        region: "us-west-2",
        urlPrefix: "https://spare5-cdn.example.invalid",
        keychainReference: "backend.spare-old",
        to: database
      )
      let oldReport = try parse(
        ["backend", "rm", "spare-old", "--confirm", "--format", "json"], as: BackendRemove.self
      ).perform(in: database) { deletedRefs.append($0) }
      #expect(deletedRefs == [clean.keychainRef])
      #expect(oldReport.notes.contains { $0.contains("'backend.spare-old' are kept") })
      let oldBackend = try #require(try parseJSON(oldReport.output)["backend"] as? [String: Any])
      #expect(oldBackend["credentials_removed"] as? Bool == false)
    }
  }

  // MARK: - backend set

  @Test("backend set validates options, guards bucket changes, and prints table/JSON")
  func backendSetCLI() async throws {
    try await withFixture { database, directory in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z", projectSlug: "blog")

      // Usage errors -> 64
      #expect(try CLIProcess.run(["backend", "set", "r2"], in: directory).status == 64)
      #expect(
        try CLIProcess.run(["backend", "set", "r2", "--endpoint", "ftp://bad"], in: directory).status
          == 64)
      #expect(
        try CLIProcess.run(["backend", "set", "r2", "--bucket", "  "], in: directory).status == 64)
      #expect(
        try CLIProcess.run(["backend", "set", "r2", "--region", ""], in: directory).status == 64)

      // Missing -> 66
      #expect(
        try CLIProcess.run(["backend", "set", "ghost", "--region", "eu"], in: directory).status
          == 66)

      // Bucket change blocked without --confirm -> 77
      #expect(
        try CLIProcess.run(["backend", "set", "r2", "--bucket", "next"], in: directory).status
          == 77)

      // Dry-run endpoint + region JSON -> 0
      let dry = try CLIProcess.run(
        [
          "backend", "set", "r2", "--endpoint", "https://new-s3.example.com/", "--region", "eu",
          "--dry-run", "--format", "json",
        ],
        in: directory
      )
      #expect(dry.status == 0)
      #expect(dry.stderr == "Dry run: nothing was written.\n")
      let dryJSON = try parseJSON(dry.stdout)
      #expect(dryJSON["schema"] as? String == "pinax.backend-set.v1")
      #expect(dryJSON["dry_run"] as? Bool == true)
      #expect(dryJSON["changed"] as? Bool == true)
      let dryBackend = try #require(dryJSON["backend"] as? [String: Any])
      #expect(dryBackend["endpoint"] as? String == "https://new-s3.example.com")
      #expect(dryBackend["region"] as? String == "eu")
      #expect(dryBackend["url_prefix"] as? String == "https://img.example.com")
      #expect(
        try CatalogConfiguration.backend(slug: "r2", in: database).endpoint
          == "https://storage.example.com")

      // Confirmed bucket + endpoint table output -> 0
      let applied = try CLIProcess.run(
        [
          "backend", "set", "r2", "--endpoint", "https://new-s3.example.com/",
          "--bucket", "next-bucket", "--confirm",
        ],
        in: directory
      )
      #expect(applied.status == 0)
      #expect(applied.stdout.contains("bucket: next-bucket"))
      #expect(applied.stdout.contains("changed: yes"))
      let updated = try CatalogConfiguration.backend(slug: "r2", in: database)
      #expect(updated.bucket == "next-bucket")
      #expect(updated.endpoint == "https://new-s3.example.com")
      #expect(updated.urlPrefix == "https://img.example.com")
    }
  }

  // MARK: - tag rename & tag delete

  @Test("tag rename and tag delete handle conflicts, merge, confirmation, dry-run, and exit codes")
  func tagManagementCLI() async throws {
    try await withFixture { database, directory in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z", tag: "cats")
      try seedAsset(database, index: 1, uploadedAt: "2026-08-02T00:00:00Z", tag: "felines")
      try await CatalogAssets.addTag("cats", to: "blog/asset-1.png", in: database)

      // Invalid / missing tag exit codes
      #expect(try CLIProcess.run(["tag", "rename", " ", "dogs"], in: directory).status == 64)
      #expect(try CLIProcess.run(["tag", "rename", "ghost", "dogs"], in: directory).status == 66)
      #expect(try CLIProcess.run(["tag", "delete", " "], in: directory).status == 64)
      #expect(try CLIProcess.run(["tag", "delete", "ghost"], in: directory).status == 66)

      // Conflict without --merge -> 77
      #expect(try CLIProcess.run(["tag", "rename", "cats", "felines"], in: directory).status == 77)

      // Dry-run merge JSON -> 0
      let dryRename = try CLIProcess.run(
        ["tag", "rename", "cats", "felines", "--merge", "--dry-run", "--format", "json"],
        in: directory
      )
      #expect(dryRename.status == 0)
      #expect(dryRename.stderr == "Dry run: nothing was written.\n")
      let dryRenameJSON = try parseJSON(dryRename.stdout)
      #expect(dryRenameJSON["schema"] as? String == "pinax.tag-rename.v1")
      #expect(dryRenameJSON["dry_run"] as? Bool == true)
      #expect(dryRenameJSON["old_name"] as? String == "cats")
      #expect(dryRenameJSON["new_name"] as? String == "felines")
      #expect(dryRenameJSON["affected_assets"] as? Int == 2)
      #expect(dryRenameJSON["merged"] as? Bool == true)
      #expect(try await CatalogAssets.tagSummaries(in: database).count == 2)

      // Merge applied
      let merged = try CLIProcess.run(
        ["tag", "rename", "cats", "felines", "--merge", "--format", "json"], in: directory)
      #expect(merged.status == 0)
      #expect(
        try await CatalogAssets.tagSummaries(in: database)
          == [TagSummary(name: "felines", assetCount: 2)])

      // Rename without conflict
      let renamed = try CLIProcess.run(["tag", "rename", "felines", "animals"], in: directory)
      #expect(renamed.status == 0)
      #expect(renamed.stdout.contains("old-name: felines"))
      #expect(renamed.stdout.contains("new-name: animals"))
      #expect(renamed.stdout.contains("merged: no"))

      // tag delete without --confirm -> 77
      let refusedDelete = try CLIProcess.run(["tag", "delete", "animals"], in: directory)
      #expect(refusedDelete.status == 77)
      #expect(refusedDelete.stdout.contains("name: animals"))
      #expect(refusedDelete.stdout.contains("affected-assets: 2"))
      #expect(refusedDelete.stderr.contains("--confirm"))

      // tag delete --dry-run JSON -> 0
      let dryDelete = try CLIProcess.run(
        ["tag", "delete", "animals", "--dry-run", "--format", "json"], in: directory)
      #expect(dryDelete.status == 0)
      #expect(dryDelete.stderr == "Dry run: nothing was written.\n")
      let dryDeleteJSON = try parseJSON(dryDelete.stdout)
      #expect(dryDeleteJSON["schema"] as? String == "pinax.tag-delete.v1")
      #expect(dryDeleteJSON["dry_run"] as? Bool == true)
      #expect(dryDeleteJSON["name"] as? String == "animals")
      #expect(dryDeleteJSON["affected_assets"] as? Int == 2)

      // tag delete --confirm -> 0, leaves assets intact
      let deleted = try CLIProcess.run(
        ["tag", "delete", "animals", "--confirm", "--format", "json"], in: directory)
      #expect(deleted.status == 0)
      let deletedJSON = try parseJSON(deleted.stdout)
      #expect(deletedJSON["dry_run"] as? Bool == false)
      #expect(try await CatalogAssets.tagSummaries(in: database).isEmpty)
      let assetCount = try await database.read { try Asset.fetchCount($0) }
      #expect(assetCount == 2)
    }
  }

  // MARK: - GUI Integration (GalleryModel + PinaxAppModel)

  @MainActor
  @Test("GalleryModel renames, merges, and deletes tags and updates sidebar selection")
  func galleryTagManagement() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z", tag: "cats")
    try seedAsset(database, index: 1, uploadedAt: "2026-08-02T00:00:00Z", tag: "felines")

    let gallery = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      editor: EditableCatalog(database: database),
      thumbnails: ThumbnailCache()
    )
    await gallery.loadInitialData()
    gallery.select(.tag("cats"), in: .collections)
    await gallery.reload()

    // Rename without conflict
    gallery.beginTagRename("cats")
    gallery.updateTagRenameName("  kittens ")
    await gallery.submitTagRename()
    #expect(gallery.tagRenameDraft == nil)
    #expect(gallery.sidebarSelection == .tag("kittens"))
    #expect(gallery.tags.map(\.name) == ["felines", "kittens"])

    // Conflict triggers merge confirmation, confirming merges and updates selection
    gallery.beginTagRename("kittens")
    gallery.updateTagRenameName("felines")
    await gallery.submitTagRename()
    #expect(gallery.tagRenameDraft?.mergeConfirmationTarget == "felines")
    await gallery.submitTagRename(merge: true)
    #expect(gallery.tagRenameDraft == nil)
    #expect(gallery.sidebarSelection == .tag("felines"))
    #expect(gallery.tags == [TagSummary(name: "felines", assetCount: 2)])

    // Delete selected tag falls back cleanly to .all in .library
    await gallery.requestTagDeletion("felines")
    let confirmation = try #require(gallery.tagDeletionConfirmation)
    #expect(confirmation == GalleryModel.TagDeletionConfirmation(name: "felines", assetCount: 2))
    await gallery.confirmTagDeletion(confirmation)
    #expect(gallery.tags.isEmpty)
    #expect(gallery.sidebarSelection == .all)
    #expect(gallery.navigator == .library)
  }

  @MainActor
  @Test("PinaxAppModel synchronizes project rename and project deletion across gallery, drop zone, and preferences")
  func appProjectRenameAndDeleteSync() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z", projectSlug: "blog")
    try seedLiveUsage(database, projectSlug: "blog", sha256: String(format: "%064x", 1), count: 1)

    let defaults = try #require(UserDefaults(suiteName: "pinaxui-mgmt-\(UUID().uuidString)"))
    let app = PinaxAppModel(dockIcon: inertDockIcon, defaults: defaults, databaseOpener: { database })
    await app.start()

    let settings = try #require(app.projectSettings)
    let gallery = try #require(app.gallery)
    await gallery.loadInitialData()
    app.preferences.currentProjectSlug = "blog"
    gallery.select(.project("blog"), in: .collections)
    await gallery.reload()

    // Rename project via ProjectSettingsModel
    settings.beginRename(forProject: "blog")
    settings.updateRenameName("  Journal ")
    await settings.submitRename()
    #expect(settings.snapshot?.rows.first { $0.slug == "blog" }?.name == "Journal")
    #expect(gallery.projects.first { $0.slug == "blog" }?.name == "Journal")
    #expect(app.projects.first { $0.slug == "blog" }?.name == "Journal")

    // Delete active project via ProjectSettingsModel
    settings.requestDeletion(forProject: "blog")
    let deletion = try #require(settings.pendingDeletion)
    #expect(deletion.memberAssetCount == 1)
    #expect(deletion.scanCount == 1)
    #expect(deletion.usageCount == 1)
    await settings.confirmDeletion(deletion)

    #expect(settings.snapshot?.rows.map(\.slug) == ["notes"])
    #expect(gallery.projects.map(\.slug) == ["notes"])
    #expect(app.projects.map(\.slug) == ["notes"])
    #expect(app.preferences.currentProjectSlug == nil)
    #expect(gallery.sidebarSelection == .project("notes"))
    let assetsKept = try await database.read { try Asset.fetchCount($0) }
    #expect(assetsKept == 1)
  }
}
