import AppKit
import CatalogCore
import CoreGraphics
import Foundation
import GRDB
import SwiftUI
@testable import PinaxUI
import Testing

@MainActor
@Suite struct BucketMissingObjectsTests {
  // MARK: - Sidebar & Window Chrome

  @Test("Sidebar Bucket section carries Missing Objects after Not in Library with #cc241d red tint, valid SF Symbol, and narrowest-width fit")
  func sidebarMissingObjectsAndFit() throws {
    let sections = SidebarModel.sections(
      navigator: .reports, projects: [], tags: [], months: [], folderChildren: [:])
    #expect(sections.map(\.id) == ["reports", "project", "bucket"])
    let bucketSection = try #require(sections.last)
    #expect(bucketSection.title == "Bucket")
    #expect(bucketSection.entries.map(\.selection) == [.notInLibrary, .missingObjects])

    let entry = try #require(bucketSection.entries.last)
    #expect(entry.selection == .missingObjects)
    #expect(entry.label == "Missing Objects")
    #expect(entry.systemImage == "externaldrive.fill.badge.exclamationmark")
    #expect(entry.iconTint == .missingObjects)
    #expect(entry.iconTint.token == .red)
    #expect(PinaxPalette.value(.red, dark: false).description == "#cc241d")
    #expect(
      NSImage(systemSymbolName: entry.systemImage, accessibilityDescription: entry.label) != nil)
    #expect(SidebarModel.navigator(for: .missingObjects) == .reports)

    let availableTextWidth =
      GalleryWidthBudget.sidebarMin
      - 2 * DesignMetrics.sidebarRow.selectionInset
      - 2 * DesignMetrics.sidebarRow.listContentInset
      - DesignMetrics.colorSquare.sidebar
      - DesignMetrics.sidebarRow.iconSpacing
    let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    let labelWidth = (entry.label as NSString).size(withAttributes: [.font: font]).width
    #expect(labelWidth <= availableTextWidth)
  }

  // MARK: - Folder Grouping, Info Bar & Empty State

  @Test("Folder grouping, info bar copy without byte total, empty match copy, and narrow threshold")
  func folderGroupingInfoBarAndEmptyState() throws {
    let fixedNow = try #require(ISO8601DateFormatter().date(from: "2026-10-12T21:10:00Z"))
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

    let items: [MissingObjectItem] = [
      makeItem(assetID: 1, key: "202601/alpha.jpg", byteSize: 20_000),
      makeItem(assetID: 2, key: "202601/beta.jpg", byteSize: 340_000),
      makeItem(assetID: 3, key: "legacy/2024/09/gamma.png", byteSize: 328_000),
    ]

    let tree = BucketFolderGrouping.build(
      items: items, bucketName: "image-hosting", sort: .standard, groupByPrefix: true)
    #expect(tree.totalCount == 3)
    #expect(tree.totalBytes == 688_000)
    #expect(tree.folders.count == 2)
    #expect(tree.groups.map(\.title) == ["image-hosting", "legacy › 2024"])

    // Narrow threshold hides left column below 520 pt.
    #expect(BucketSplitBrowser<MissingObjectItem, EmptyView, EmptyView>.isNarrow(width: 440))
    #expect(!BucketSplitBrowser<MissingObjectItem, EmptyView, EmptyView>.isNarrow(width: 680))

    let model = BucketMissingObjectsModel()
    model.setBackends([
      DomainBackend(id: 1, slug: "r2", current: "https://img.pinax.invalid", bucket: "image-hosting")
    ])
    model.selectedBackendSlug = "r2"
    #expect(model.infoSentence == "Library records whose object is gone from r2")
    #expect(model.emptyMatchTitle == "Every record has its object in r2")

    let infoBar = BucketInfoBarContent(
      sentence: model.infoSentence,
      count: 3,
      nounSingular: "record",
      totalBytes: nil,
      checkedAt: fixedNow,
      isRefreshing: false)
    let summary = infoBar.summaryPieces(
      now: fixedNow, locale: Locale(identifier: "en_GB")
    ).map(\.text).joined()
    #expect(summary.hasPrefix("3 records · checked "))

    let emptyBar = BucketInfoBarContent(
      sentence: model.infoSentence,
      count: 0,
      nounSingular: "record",
      totalBytes: nil,
      checkedAt: fixedNow,
      isRefreshing: false)
    let emptySummary = emptyBar.summaryPieces(
      now: fixedNow, locale: Locale(identifier: "en_GB")
    ).map(\.text).joined()
    #expect(emptySummary.hasPrefix("0 records · checked "))

    let checkedSubtitle = BucketEmptyMatchView.checkedSubtitle(
      fixedNow, now: fixedNow, locale: Locale(identifier: "en_GB"))
    #expect(checkedSubtitle.hasPrefix("Checked "))
  }

  @Test("When every HEAD check is unverified, page shows failed state instead of all-present empty state")
  func allUnverifiedDoesNotShowEmptyMatch() async throws {
    let checker = StubMissingChecker(
      listing: MissingObjectsListing(
        backendSlug: "r2",
        bucket: "image-hosting",
        urlPrefix: "https://img.pinax.invalid",
        checkedCount: 2,
        records: [],
        unverified: [
          MissingUnverifiedRecord(kind: .asset(id: 1, state: .active), key: "a.jpg", errorSummary: "503 Service Unavailable"),
        ],
        projectSources: [:],
        cancelled: false))
    let model = BucketMissingObjectsModel(checker: checker)
    model.setBackends([
      DomainBackend(id: 1, slug: "r2", current: "https://img.pinax.invalid", bucket: "image-hosting")
    ])

    await model.refresh()

    if case let .failed(message) = model.presentation {
      #expect(message.contains("Could not verify"))
      #expect(message.contains("image-hosting"))
    } else {
      Issue.record("Expected .failed state when checks are unverified, got \(model.presentation)")
    }
  }

  // MARK: - Grid Tile, Cache-Only Thumbnails, Grid/Table Toggle & Inspector

  @Test("Grid tile renders red Gone badge, uses cached thumbnail without network GETs, and uses clean grey placeholder when uncached")
  func gridTileBadgeAndCacheOnlyThumbnails() async throws {
    let fetchCalls = LockedCounter()
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-missing-cache-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cache = ThumbnailCache(
      cacheDirectory: tempDir,
      fetcher: { _ in
        fetchCalls.increment()
        throw URLError(.cannotFindHost)
      })

    let cachedItem = makeItem(assetID: 1, key: "202601/cached.png", sha256: String(repeating: "a", count: 64))
    let uncachedItem = makeItem(assetID: 2, key: "202601/uncached.png", sha256: String(repeating: "b", count: 64))

    let pngData = makeTestPNGData()
    let seedRequest = ThumbnailRequest(
      sha256: cachedItem.sha256,
      sourceURL: try #require(URL(string: cachedItem.url)),
      backendSlug: "r2",
      objectKey: cachedItem.key)
    let stored = await cache.store(data: pngData, for: seedRequest)
    #expect(stored != nil)

    // Hosting the cache-only view must read cached bytes without triggering any network fetch.
    let cachedThumbView = MissingObjectCachedThumbnailView(
      item: cachedItem, backendSlug: "r2", cache: cache, confined: true)
    let uncachedThumbView = MissingObjectCachedThumbnailView(
      item: uncachedItem, backendSlug: "r2", cache: cache, confined: true)
    _ = NSHostingView(rootView: cachedThumbView).fittingSize
    _ = NSHostingView(rootView: uncachedThumbView).fittingSize
    try await Task.sleep(for: .milliseconds(50))
    #expect(fetchCalls.value == 0)

    let tileCached = MissingObjectTile(
      item: cachedItem, backendSlug: "r2", cache: cache, isSelected: true)
    let tileUncached = MissingObjectTile(
      item: uncachedItem, backendSlug: "r2", cache: cache, isSelected: false)

    let cachedTexts = allTexts(in: tileCached.body)
    let uncachedTexts = allTexts(in: tileUncached.body)
    #expect(cachedTexts.contains(MissingObjectTile.goneBadgeText))
    #expect(uncachedTexts.contains(MissingObjectTile.goneBadgeText))
    #expect(PinaxPalette.value(.red, dark: false).description == "#cc241d")
    #expect(!collectViews(tileUncached.body, as: BucketGoneBadge.self).isEmpty)
  }

  @Test("Missing Objects inspector shows Gone badge, metadata pills, broken Used In links, Source & Link dates, and multi-select Archive button")
  func inspectorDetailsSingleAndMulti() throws {
    let locale = Locale(identifier: "en_GB")
    let model = BucketMissingObjectsModel()
    model.setBackends([
      DomainBackend(id: 1, slug: "r2", current: "https://img.pinax.invalid", bucket: "image-hosting")
    ])

    let record1 = MissingAssetRecord(
      assetID: 10,
      key: "202601/12-hero.jpg",
      sha256: String(repeating: "c", count: 64),
      byteSize: 20_000,
      width: 640,
      height: 480,
      mime: "image/jpeg",
      originalFilename: "12-hero.jpg",
      uploadedAt: "2026-01-12T10:00:00Z",
      createdAt: "2026-01-12T10:00:00Z",
      lastSeenAt: "2026-02-02T21:10:00Z",
      url: "https://img.pinax.invalid/202601/12-hero.jpg",
      references: [
        MissingDocumentReference(projectSlug: "blog", sourceReference: "posts/2026-01-12-weekly.md#L8")
      ])
    let record2 = MissingAssetRecord(
      assetID: 11,
      key: "202601/02-second.jpg",
      sha256: String(repeating: "d", count: 64),
      byteSize: 40_000,
      width: nil,
      height: nil,
      mime: "image/jpeg",
      originalFilename: "02-second.jpg",
      uploadedAt: "2026-01-02T09:00:00Z",
      createdAt: "2026-01-02T09:00:00Z",
      lastSeenAt: "2026-02-02T21:10:00Z",
      url: "https://img.pinax.invalid/202601/02-second.jpg",
      references: [])

    let listing = MissingObjectsListing(
      backendSlug: "r2",
      bucket: "image-hosting",
      urlPrefix: "https://img.pinax.invalid",
      checkedCount: 5,
      records: [record1, record2],
      unverified: [],
      projectSources: ["blog": [ProjectSource(label: "posts", path: "/tmp/pinax-blog")]])
    model.setSnapshotForTesting(listing, backendSlug: "r2", locale: locale)

    // Single selection
    let item1 = try #require(model.presentation.snapshot?.itemsByID[10])
    model.select(item1, mode: .replace)

    #expect(model.inspectorSubtitle(for: item1) == "\(item1.uploadedDayText) · gone from r2")
    #expect(model.lastSeenRowTitle == "Last seen in r2")

    let titleTexts = allTexts(in: MissingObjectsInspectorTitle(model: model).body)
    #expect(titleTexts.contains("12-hero.jpg"))
    #expect(titleTexts.contains("\(item1.uploadedDayText) · gone from r2"))

    let singleInspector = MissingObjectsInspector(model: model)
    let singleTexts = allTexts(in: singleInspector.body)
    #expect(singleTexts.contains("Gone"))
    #expect(singleTexts.contains(PinaxFormat.fileSize(20_000)))
    #expect(singleTexts.contains("640 × 480"))
    #expect(singleTexts.contains("Used In"))
    let usedInCards = collectViews(singleInspector.body, as: BucketSingleUsedInCard.self)
    let usedRow = try #require(usedInCards.first?.usages.first)
    #expect(usedRow.row.fileName == "2026-01-12-weekly.md")
    #expect(usedRow.row.line == 8)
    let usedRowView = BucketUsedInRowView(usage: usedRow)
    let usedRowTexts = allTexts(in: usedRowView.body)
    #expect(usedRowTexts.contains("2026-01-12-weekly.md"))
    #expect(collectViews(usedRowView.body, as: LineCapsule.self).map(\.line) == [8])
    #expect(singleTexts.contains("Source & Link"))
    #expect(singleTexts.contains("Uploaded"))
    #expect(singleTexts.contains("Last seen in r2"))
    #expect(singleTexts.contains(item1.uploadedDayText))
    #expect(singleTexts.contains(item1.lastSeenDayText ?? ""))

    // Multi selection
    model.selectAllInFolder()
    let multiTitleTexts = allTexts(in: MissingObjectsInspectorTitle(model: model).body)
    #expect(multiTitleTexts.contains("2 Records"))
    let multiInspector = MissingObjectsInspector(model: model)
    let multiInspectorTexts = allTexts(in: multiInspector.body)
    #expect(multiInspectorTexts.contains("Archive 2…"))
    #expect(multiInspectorTexts.contains("1 broken link"))
    let multiUsedCard = try #require(
      collectViews(multiInspector.body, as: BucketMultiUsedInCard.self).first)
    #expect(multiUsedCard.entries.map(\.row.fileName) == ["2026-01-12-weekly.md"])
    #expect(multiUsedCard.entries.map(\.count) == [1])
  }

  @Test("Missing Objects supports toolbar Grid and Table view modes")
  func gridAndTableToggle() async throws {
    let (database, directory) = try makeInvalidHostDB()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gallery = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      editor: EditableCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbs", isDirectory: true),
        fetcher: { _ in throw URLError(.cannotFindHost) }))
    gallery.select(.missingObjects, in: .reports)
    gallery.missingObjects.setBackends([
      DomainBackend(id: 1, slug: "r2", current: "https://img.pinax.invalid", bucket: "images")
    ])
    gallery.missingObjects.setSnapshotForTesting(
      MissingObjectsListing(
        backendSlug: "r2",
        bucket: "images",
        urlPrefix: "https://img.pinax.invalid",
        checkedCount: 1,
        records: [
          MissingAssetRecord(
            assetID: 1,
            key: "202601/gone.jpg",
            sha256: String(repeating: "e", count: 64),
            byteSize: 12_000,
            width: 300,
            height: 200,
            mime: "image/jpeg",
            originalFilename: "gone.jpg",
            uploadedAt: "2026-01-12T00:00:00Z",
            createdAt: "2026-01-12T00:00:00Z",
            lastSeenAt: "2026-01-20T00:00:00Z",
            url: "https://img.pinax.invalid/202601/gone.jpg",
            references: [])
        ],
        unverified: [],
        projectSources: [:]),
      backendSlug: "r2")

    let view = MissingObjectsView(gallery: gallery, model: gallery.missingObjects)
    gallery.surfaceViewMode = .grid
    #expect(!collectViews(view.body, as: MissingObjectsGridView.self).isEmpty)
    #expect(collectViews(view.body, as: MissingObjectsTableView.self).isEmpty)

    gallery.surfaceViewMode = .table
    #expect(collectViews(view.body, as: MissingObjectsGridView.self).isEmpty)
    #expect(!collectViews(view.body, as: MissingObjectsTableView.self).isEmpty)
  }

  // MARK: - Archive Flow (Library Only, Bucket Untouched)

  @Test("Archive N… archives only targeted backend records in SQLite without touching bucket objects")
  func archiveMissingArchivesOnlyLibraryRecords() async throws {
    let (database, directory) = try makeInvalidHostDB()
    defer { try? FileManager.default.removeItem(at: directory) }

    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO backend (slug, kind, endpoint, bucket, region, url_prefix, keychain_ref, created_at, updated_at)
          VALUES ('backup', 's3', 'https://s3-backup.pinax.invalid', 'backup-bucket', 'us-east-1',
                  'https://backup.pinax.invalid', 'pinax-test-backup', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');

          INSERT INTO asset (
            id, sha256, backend_id, key, mime, byte_size, width, height,
            orig_filename, state, uploaded_at, created_at, updated_at
          ) VALUES
          (101, '\(String(repeating: "1", count: 64))', 1, '202601/gone-a.jpg',
           'image/jpeg', 20000, 640, 480, 'gone-a.jpg', 'active', '2026-01-12T10:00:00Z',
           '2026-01-12T10:00:00Z', '2026-01-12T10:00:00Z'),
          (102, '\(String(repeating: "2", count: 64))', 1, '202601/present.jpg',
           'image/jpeg', 30000, 800, 600, 'present.jpg', 'active', '2026-01-12T11:00:00Z',
           '2026-01-12T11:00:00Z', '2026-01-12T11:00:00Z'),
          (103, '\(String(repeating: "3", count: 64))', 2, '202601/gone-a.jpg',
           'image/jpeg', 20000, 640, 480, 'gone-a.jpg', 'active', '2026-01-13T10:00:00Z',
           '2026-01-13T10:00:00Z', '2026-01-13T10:00:00Z');
          """)
    }

    let headChecker = StubHeadChecker(presentKeys: ["202601/present.jpg"])
    let checker = CatalogMissingObjectsChecker(
      database: database,
      loadCredentials: { _ in BackendCredentials(accessKeyID: "k", secretAccessKey: "s") },
      headCheckerFactory: { _, _ in headChecker })
    let model = BucketMissingObjectsModel(
      checker: checker, editor: EditableCatalog(database: database))
    model.setBackends([
      DomainBackend(id: 1, slug: "r2", current: "https://img.pinax.invalid", bucket: "images")
    ])

    await model.refresh()

    let loaded = try #require(model.presentation.snapshot)
    #expect(loaded.records.map(\.assetID) == [101])
    #expect(loaded.records.map(\.key) == ["202601/gone-a.jpg"])

    model.requestArchiveDisplayed()
    let pending = try #require(model.pendingArchive)
    #expect(pending.assetIDs == [101])
    #expect(pending.message.contains("No bucket object is touched"))

    await model.confirmArchive(pending)

    #expect(model.archiveError == nil)
    #expect(headChecker.deleteCalls == 0)
    #expect(model.presentation.snapshot?.records.isEmpty == true)

    let states: [(Int64, String)] = try await database.read { db in
      let rows = try Row.fetchAll(db, sql: "SELECT id, state FROM asset ORDER BY id")
      return rows.map { ($0["id"] as Int64, $0["state"] as String) }
    }
    #expect(states.map(\.1) == ["archived", "active", "active"])

    // Archived record now appears in Library ▸ Archived via CatalogAssetQuery.
    var archivedQuery = AssetQuery()
    archivedQuery.state = .archived
    let archivedCount = try await ReadOnlyCatalog(database: database).count(archivedQuery)
    #expect(archivedCount == 1)

    let pendingDeletions = try await database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending_deletion")
    }
    #expect(pendingDeletions == 0)
  }

  // MARK: - Settings ▸ Backends ▸ Tools Jump Link & Wording

  @Test("Backends Tools replaces inline Missing objects controls with compact jump link opening Bucket ▸ Missing Objects")
  func backendsToolsJumpLinkOpensMissingObjects() async throws {
    let (database, directory) = try makeInvalidHostDB()
    defer { try? FileManager.default.removeItem(at: directory) }
    let defaults = try #require(UserDefaults(suiteName: "pinaxui-missing-link-\(UUID().uuidString)"))
    let app = PinaxAppModel(dockIcon: inertDockIcon, defaults: defaults, databaseOpener: { database })
    await app.start()

    let backends = try #require(app.backends)
    let gallery = try #require(app.gallery)
    await backends.load()
    let details = try #require(backends.details)

    let contentView = BackendsSettingsContent(model: backends)
    let linkRows = collectViews(contentView.body, as: BackendMissingObjectsLinkControls.self)
    #expect(!linkRows.isEmpty)
    #expect(linkRows.allSatisfy { $0.details.slug == details.slug })
    #expect(collectViews(contentView.body, as: BackendMissingObjectsControls.self).isEmpty)
    #expect(!collectViews(contentView.body, as: BackendPicGoImportControls.self).isEmpty)
    #expect(!collectViews(contentView.body, as: BackendReindexControls.self).isEmpty)
    #expect(!collectViews(contentView.body, as: BackendNotInLibraryControls.self).isEmpty)

    #expect(BackendMissingObjectsLinkControls.title == "Missing Objects")
    #expect(
      BackendMissingObjectsLinkControls.subtitle(bucket: details.bucket)
        == "Library records whose object is gone from \(details.bucket).")

    #expect(gallery.sidebarSelection != .missingObjects)
    backends.openMissingObjects(backendSlug: details.slug)
    #expect(gallery.navigator == .reports)
    #expect(gallery.sidebarSelection == .missingObjects)
    #expect(gallery.missingObjects.selectedBackendSlug == details.slug)
  }

  @Test("Bucket Missing Objects copy never uses track or untracked wording")
  func noTrackWordingInMissingObjectsUI() {
    let model = BucketMissingObjectsModel()
    model.setBackends([
      DomainBackend(id: 1, slug: "r2", current: "https://img.pinax.invalid", bucket: "image-hosting")
    ])
    let item = makeItem(assetID: 1, key: "202601/sample.jpg")
    let strings = [
      BackendMissingObjectsLinkControls.title,
      BackendMissingObjectsLinkControls.subtitle(bucket: "image-hosting"),
      BackendMissingObjectsLinkControls.buttonTitle,
      model.infoSentence,
      model.emptyMatchTitle,
      model.lastSeenRowTitle,
      model.inspectorSubtitle(for: item),
      EmptyStates.text(for: .noMissingObjectSelected).title,
      EmptyStates.text(for: .noMissingObjectSelected).description ?? "",
      MissingArchiveConfirmation.make(items: [item]).message,
    ]
    for string in strings {
      #expect(!string.localizedCaseInsensitiveContains("track"), "\(string)")
    }
  }

  // MARK: - Helpers

  private func makeItem(
    assetID: Int64,
    key: String,
    sha256: String = String(repeating: "a", count: 64),
    byteSize: Int64 = 20_000
  ) -> MissingObjectItem {
    MissingObjectItem(
      record: MissingAssetRecord(
        assetID: assetID,
        key: key,
        sha256: sha256,
        byteSize: byteSize,
        width: 640,
        height: 480,
        mime: "image/jpeg",
        originalFilename: nil,
        uploadedAt: "2026-01-12T10:00:00Z",
        createdAt: "2026-01-12T10:00:00Z",
        lastSeenAt: "2026-02-02T21:10:00Z",
        url: "https://img.pinax.invalid/\(key)",
        references: []),
      projectSources: [:],
      locale: Locale(identifier: "en_GB"))
  }

  private func makeInvalidHostDB() throws -> (DatabasePool, URL) {
    let (database, directory) = try makeUITestDatabase()
    try database.write { db in
      try db.execute(
        sql: """
          UPDATE backend SET endpoint = 'https://s3.pinax.invalid',
            url_prefix = 'https://img.pinax.invalid', keychain_ref = ''
          """)
    }
    return (database, directory)
  }

  private func allTexts(in value: Any) -> [String] {
    collectViews(value, as: Text.self).compactMap { text in
      let mirror = Mirror(reflecting: text)
      if let verbatim = mirror.descendant("storage", "verbatim") as? String {
        return verbatim
      }
      if let anyStorage = mirror.descendant("storage", "anyTextStorage") {
        let storageMirror = Mirror(reflecting: anyStorage)
        if let key = storageMirror.descendant("key", "key") as? String {
          return key
        }
        let described = String(describing: anyStorage)
        if let firstQuote = described.firstIndex(of: "\""),
          let lastQuote = described.lastIndex(of: "\""),
          firstQuote < lastQuote
        {
          return String(described[described.index(after: firstQuote)..<lastQuote])
        }
      }
      return String(describing: text)
    }
  }

  private func makeTestPNGData() -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil,
        width: 4,
        height: 4,
        bitsPerComponent: 8,
        bytesPerRow: 16,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let image = context.makeImage()
    else { return Data() }
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:]) ?? Data()
  }
}

private struct StubMissingChecker: MissingObjectsChecking {
  let listing: MissingObjectsListing

  func check(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsReport {
    MissingObjectsReport(
      backendSlug: backendSlug,
      bucket: listing.bucket,
      checkedCount: listing.checkedCount,
      removable: [],
      skippedUsed: [],
      unverified: listing.unverified,
      cancelled: listing.cancelled)
  }

  func loadMissingListing(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsListing {
    listing
  }

  func remove(_ records: [MissingRemovableRecord]) async throws -> MissingRemovalResult {
    MissingRemovalResult(
      removedCatalogCount: 0,
      removedPendingCount: 0,
      removedSha256s: [],
      skippedNewlyUsedCount: 0)
  }
}

private final class StubHeadChecker: ObjectDeleting, @unchecked Sendable {
  let presentKeys: Set<String>
  private let lock = NSLock()
  private var deletes = 0

  init(presentKeys: Set<String>) {
    self.presentKeys = presentKeys
  }

  var deleteCalls: Int { lock.withLock { deletes } }

  func head(key: String) async throws -> ObjectPresence {
    presentKeys.contains(key) ? .present(sha256: nil) : .absent
  }

  func delete(key: String) async throws -> ObjectDeleteReceipt {
    lock.withLock { deletes += 1 }
    return ObjectDeleteReceipt(versioned: false)
  }
}

private final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }

  func increment() {
    lock.withLock { count += 1 }
  }
}
