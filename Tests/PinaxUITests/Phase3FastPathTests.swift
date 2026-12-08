import AppKit
import CatalogCore
import Combine
import Foundation
import GRDB
@testable import PinaxUI
import Testing

@MainActor
@Suite(.serialized) struct Phase3FastPathTests {
  private func makeModel(
    _ database: DatabasePool,
    writable: Bool = true
  ) -> (model: GalleryModel, thumbsDir: URL) {
    let thumbsDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-p3-\(UUID().uuidString)", isDirectory: true)
    let thumbnails = ThumbnailCache(
      cacheDirectory: thumbsDir,
      fetcher: { _ in throw URLError(.unsupportedURL) })
    let model = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      editor: writable ? EditableCatalog(database: database) : nil,
      thumbnails: thumbnails,
      quickLook: QuickLookController(thumbnails: thumbnails))
    return (model, thumbsDir)
  }

  @Test("GalleryModel isolates hover, editor query, and scan ticks from monolithic objectWillChange")
  func observerIsolationAndMetadataPruning() async throws {
    let (database, dbDir) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: dbDir) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T10:00:00Z", projectSlug: "blog", tag: "alpha")
    try seedAsset(database, index: 1, uploadedAt: "2026-08-02T10:00:00Z", projectSlug: "notes", tag: "beta")

    let (model, thumbsDir) = makeModel(database)
    defer { try? FileManager.default.removeItem(at: thumbsDir) }

    await model.loadInitialData()
    model.select(.project("blog"), in: .collections)
    await model.reload()
    #expect(model.rows.count == 1)
    #expect(model.rowsByID.count == 1)
    let firstSHA = try #require(model.rows.first?.item.asset.sha256)
    let firstID = try #require(model.rows.first?.id)
    #expect(model.rowsByID[firstID]?.item.asset.sha256 == firstSHA)
    #expect(model.contextMenuMetadataCount == 1)

    // Switching scope prunes stale contextMenuMetadata entries from the old scope.
    model.select(.project("notes"), in: .collections)
    await model.reload()
    #expect(model.rows.count == 1)
    let secondSHA = try #require(model.rows.first?.item.asset.sha256)
    #expect(firstSHA != secondSHA)
    #expect(model.contextMenuMetadataEntry(for: firstSHA) == nil)
    #expect(model.contextMenuMetadataEntry(for: secondSHA) != nil)

    var modelNotifications = 0
    let cancellable = model.objectWillChange.sink { _ in modelNotifications += 1 }
    defer { cancellable.cancel() }

    model.overviewHoveredDay = Date(timeIntervalSince1970: 1_750_000_000)
    #expect(model.overviewHoverState.hoveredDay == Date(timeIntervalSince1970: 1_750_000_000))
    model.contextTagQuery = "hero"
    #expect(model.contextEditorState.contextTagQuery == "hero")
    model.usageScanActivity = .running(project: "blog", files: 42)
    #expect(model.usageScanActivity == .running(project: "blog", files: 42))
    #expect(modelNotifications == 0)
  }

  @Test("Search reload debounce applies only to non-empty search text changes")
  func searchDebouncePredicate() {
    let base = GalleryView.ReloadToken(
      selection: .all,
      timeFilter: .all,
      searchText: "",
      searchScope: .all,
      searchMatch: .contains,
      searchCaseSensitive: false,
      sourceFilter: nil,
      sort: AssetSort())

    var typing = base
    typing = GalleryView.ReloadToken(
      selection: .all, timeFilter: .all, searchText: "hero", searchScope: .all,
      searchMatch: .contains, searchCaseSensitive: false, sourceFilter: nil, sort: AssetSort())
    #expect(GalleryView.shouldDebounceSearch(from: base, to: typing))

    // Clearing search must reload immediately without debounce.
    #expect(!GalleryView.shouldDebounceSearch(from: typing, to: base))

    // Changing any non-search field must reload immediately.
    let scopeChanged = GalleryView.ReloadToken(
      selection: .favorites, timeFilter: .all, searchText: "hero", searchScope: .all,
      searchMatch: .contains, searchCaseSensitive: false, sourceFilter: nil, sort: AssetSort())
    #expect(!GalleryView.shouldDebounceSearch(from: typing, to: scopeChanged))

    let filterChanged = GalleryView.ReloadToken(
      selection: .all, timeFilter: .last7Days, searchText: "hero", searchScope: .all,
      searchMatch: .contains, searchCaseSensitive: false, sourceFilter: nil, sort: AssetSort())
    #expect(!GalleryView.shouldDebounceSearch(from: typing, to: filterChanged))
  }

  @Test("Reload skips folder tree re-fetch when changeStamp has not moved and re-fetches after mutation")
  func stampGatedFolderRefresh() async throws {
    let (database, dbDir) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: dbDir) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T10:00:00Z", origFilename: "alpha.png")
    try seedAsset(database, index: 1, uploadedAt: "2026-08-02T10:00:00Z", origFilename: "beta.png")

    let (model, thumbsDir) = makeModel(database)
    defer { try? FileManager.default.removeItem(at: thumbsDir) }

    await model.loadInitialData()
    let fetchesAfterLaunch = model.folderChildrenFetchCount

    // Search changes must not re-query the Catalog folder tree when changeStamp is unchanged.
    model.searchText = "alpha"
    await model.reload()
    #expect(model.folderChildrenFetchCount == fetchesAfterLaunch)

    // Adding a new asset bumps changeStamp and refreshes loaded folder levels once.
    try seedAsset(database, index: 2, uploadedAt: "2026-08-03T10:00:00Z", origFilename: "gamma.png")
    await model.reload()
    #expect(model.folderChildrenFetchCount > fetchesAfterLaunch)
  }

  @Test("Batched multi-select edits update all members in one transaction and sync context menu state")
  func batchedMultiSelectCuration() async throws {
    let (database, dbDir) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: dbDir) }
    for index in 0..<3 {
      try seedAsset(
        database, index: index, uploadedAt: "2026-08-0\(index + 1)T10:00:00Z",
        origFilename: "multi-\(index).png", projectSlug: "blog")
    }

    let (model, thumbsDir) = makeModel(database)
    defer { try? FileManager.default.removeItem(at: thumbsDir) }
    await model.loadInitialData()
    model.select(.all, in: .library)
    await model.reload()
    #expect(model.rows.count == 3)

    let ids = model.rows.map(\.id)
    let target = GalleryModel.ContextMenuTarget.selection(ids)
    await model.addTag("batch-ui", to: target)
    model.noteDraft = "Shared caption"
    await model.saveNote(for: target)
    await model.setProjectMembership(true, slug: "notes", for: target)

    for row in model.rows {
      let sha = row.item.asset.sha256
      let details = try await CatalogAssets.details(sha, in: database)
      #expect(details.tags == ["batch-ui"])
      #expect(details.item.asset.note == "Shared caption")
      #expect(Set(details.memberSlugs) == ["blog", "notes"])
      #expect(model.contextMenuMetadataEntry(for: sha)?.note == "Shared caption")
      #expect(model.contextMenuMetadataEntry(for: sha)?.memberSlugs == ["blog", "notes"])
    }
  }

  @Test("moveTarget fast paths match visual lines in ungrouped and grouped grids")
  func moveTargetParityGroupedAndUngrouped() async throws {
    let (database, dbDir) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: dbDir) }
    // Month 1 (Aug): 5 rows; Month 2 (Jul): 4 rows -> at 3 columns, trailing row of Aug has 2 items.
    for index in 0..<5 {
      try seedAsset(
        database, index: index, uploadedAt: "2026-08-0\(index + 1)T10:00:00Z", projectSlug: "blog")
    }
    for index in 5..<9 {
      try seedAsset(
        database, index: index, uploadedAt: "2026-07-0\(index)T10:00:00Z", projectSlug: "blog")
    }

    let (model, thumbsDir) = makeModel(database)
    defer { try? FileManager.default.removeItem(at: thumbsDir) }
    await model.loadInitialData()
    model.setGridColumns(3)

    // Grouped (.all): sections 2026-08 (5 items -> rows of [3, 2]) and 2026-07 (4 items -> rows of [3, 1]).
    model.select(.all, in: .library)
    await model.reload()
    #expect(model.showsRowSections)
    let aug = model.groupedRows[0].rows
    let jul = model.groupedRows[1].rows
    model.select(aug[2], mode: .replace)  // top row column 2
    // Moving down in Aug lands on shorter second row's last cell (aug[4], column 1).
    #expect(model.moveTarget(.down)?.id == aug[4].id)
    model.select(aug[4], mode: .replace)
    // Moving down across section boundary from aug[4] (col 1) lands on jul[1] (col 1).
    #expect(model.moveTarget(.down)?.id == jul[1].id)
    model.select(jul[2], mode: .replace)
    // Moving up across section boundary from jul[2] (col 2) clamps to aug's short last row aug[4].
    #expect(model.moveTarget(.up)?.id == aug[4].id)

    // Ungrouped (.project("blog")): flat 9 rows -> rows of [3, 3, 3].
    model.select(.project("blog"), in: .collections)
    await model.reload()
    #expect(!model.showsRowSections)
    model.select(model.rows[1], mode: .replace)
    #expect(model.moveTarget(.down)?.id == model.rows[4].id)
    #expect(model.moveTarget(.up) == nil)
    model.select(model.rows[7], mode: .replace)
    #expect(model.moveTarget(.up)?.id == model.rows[4].id)
  }

  @Test("Overview, OrphanRowCache, and UsageFileList caches invalidate accurately on input changes")
  func cachedModelsAndUsageGrouping() async throws {
    let (database, dbDir) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: dbDir) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T10:00:00Z", projectSlug: "blog")
    try seedAsset(database, index: 1, uploadedAt: "2026-08-02T10:00:00Z", projectSlug: "notes")

    let (model, thumbsDir) = makeModel(database)
    defer { try? FileManager.default.removeItem(at: thumbsDir) }
    let fixedNow = ISO8601DateFormatter().date(from: "2026-08-10T12:00:00Z")!
    model.overviewNow = { fixedNow }
    await model.loadInitialData()

    model.select(.overview, in: .reports)
    await model.reload()
    let weekOverview = try #require(model.overview)
    #expect(model.overview == weekOverview)
    model.setOverviewPeriodKind(.month)
    let monthOverview = try #require(model.overview)
    #expect(monthOverview.uploads.title != weekOverview.uploads.title)

    model.select(.orphans, in: .reports)
    await model.reload()
    let split = model.orphanSplitRows
    #expect(split.scanned.isEmpty)
    #expect(split.notYetScanned.count == 2)
    #expect(model.selectableRows.count == 2)
    #expect(model.selectableRow(id: split.notYetScanned[0].id)?.id == split.notYetScanned[0].id)

    model.select(.all, in: .library)
    await model.reload()
    let assetItem = try #require(model.rows.first?.item)
    let assetID = try #require(assetItem.asset.id)
    let browser = UsageBrowser(
      LiveUsageSet(
        references: [
          LiveUsageReference(
            assetID: assetID, projectSlug: "blog", sourceReference: "src/posts/a.md#L1",
            rawURL: assetItem.url, kind: "markdown", isOldDomain: false),
          LiveUsageReference(
            assetID: assetID, projectSlug: "blog", sourceReference: "src/posts/b.md#L2",
            rawURL: assetItem.url, kind: "markdown", isOldDomain: false),
          LiveUsageReference(
            assetID: assetID, projectSlug: "blog", sourceReference: "src/pages/index.md#L3",
            rawURL: assetItem.url, kind: "markdown", isOldDomain: false),
        ],
        assets: [assetID: assetItem],
        scannedProjects: ["blog"],
        projectSources: [:]))
    let grouped = browser.fileListGroups(sort: .picking(.name), dates: [:], scope: nil)
    #expect(grouped.map(\.directory) == [["src", "pages"], ["src", "posts"]])
    #expect(grouped[1].files.map(\.name) == ["a.md", "b.md"])
  }

  @Test("ExternalsModel caches groups across reads, invalidates on inputs, and refcounts thumbnail cancellation")
  func externalsCachingAndCancellation() async throws {
    let ref = ExternalReference(
      projectSlug: "blog", sourceReference: "posts/a.md#L1",
      rawURL: "https://img.example.com/blog/missing.png", kind: "markdown",
      domain: .yours,
      match: ExternalDomainMatch(backendSlug: "r2", prefix: "https://img.example.com", isCurrent: true))
    let set = ExternalReferenceSet(references: [ref], projectSources: [:])
    struct StubReader: ExternalUsageReading {
      let set: ExternalReferenceSet
      func externalReferences(project: String?) async throws -> ExternalReferenceSet { set }
    }
    let thumbsDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-ext-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: thumbsDir) }
    let cache = ThumbnailCache(
      cacheDirectory: thumbsDir,
      fetcher: { _ in
        try await Task.sleep(for: .milliseconds(250))
        throw URLError(.cannotLoadFromNetwork)
      })
    let model = ExternalsModel(reader: StubReader(set: set), thumbnails: cache)
    await model.load()
    #expect(model.groups.count == 1)
    #expect(model.groups.first?.rows == [ref])

    model.groupsByFile = true
    #expect(model.groups.first?.isFile == true)
    model.sort = ExternalSort(field: .refs, direction: .ascending)
    #expect(model.groups.first?.rows.count == 1)

    // Cancelling the sole in-flight task resets state from .loading back to nil.
    let task1 = Task { await model.loadThumbnailTask(ref) }
    await Task.yield()
    #expect(model.thumbnailStates[ref.rawURL] == .loading)
    task1.cancel()
    await task1.value
    try? await Task.sleep(for: .milliseconds(20))
    #expect(model.thumbnailStates[ref.rawURL] == nil)

    // When two cells share a URL, cancelling one keeps the shared request alive for the second.
    let taskA = Task { await model.loadThumbnailTask(ref) }
    await Task.yield()
    let taskB = Task { await model.loadThumbnailTask(ref) }
    await Task.yield()
    taskA.cancel()
    await taskA.value
    try? await Task.sleep(for: .milliseconds(20))
    #expect(model.thumbnailStates[ref.rawURL] == .loading)
    await taskB.value
    if case .failed = model.thumbnailStates[ref.rawURL] {
    } else {
      Issue.record("Expected shared load to finish with .failed once network fetcher threw")
    }
  }

  @Test("ActivityPanelModel caches run groups and QuickLookController lazily prunes transition anchors")
  func activityCacheAndQuickLookAnchorPrune() throws {
    let now = ISO8601DateFormatter().date(from: "2026-08-10T15:00:00Z")!
    var currentNow = now
    let model = ActivityPanelModel(reader: nil, now: { currentNow })
    #expect(model.groups.isEmpty)
    // Next calendar day changes cached boundary cleanly without losing reactivity.
    currentNow = now.addingTimeInterval(86_400)
    #expect(model.groups.isEmpty)

    let thumbsDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-ql-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: thumbsDir) }
    let cache = ThumbnailCache(cacheDirectory: thumbsDir, fetcher: { _ in throw URLError(.unsupportedURL) })
    let controller = QuickLookController(thumbnails: cache)
    let anchor = NSView()
    controller.registerTransitionAnchor(anchor, for: "same", sizing: .fillGrid)
    controller.registerTransitionAnchor(anchor, for: "same", sizing: .fillGrid)
    #expect(controller.transitionAnchorCount == 1)

    // Register 70 distinct ephemeral views; at 64 unique insertions dead weak boxes are pruned.
    for i in 0..<70 {
      autoreleasepool {
        let ephemeral = NSView()
        controller.registerTransitionAnchor(ephemeral, for: "dead-\(i)", sizing: .originalAspect)
      }
    }
    #expect(controller.transitionAnchorCount < 70)
    #expect(controller.transitionAnchorCount > 0)
  }
}
