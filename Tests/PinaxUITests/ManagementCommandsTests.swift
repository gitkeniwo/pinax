import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import Testing

// The GUI half of the management commands. It keeps the suite name of the CLI
// half in PinaxCLITests.
@Suite(.timeLimit(.minutes(2))) struct ManagementCommandsTests {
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
