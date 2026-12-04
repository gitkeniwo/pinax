import AppKit
import CatalogCore
import Foundation
import GRDB
import SwiftUI
@testable import PinaxUI
import Testing

@MainActor
@Suite struct BucketNotInLibraryTests {
  // MARK: - Sidebar & Window Chrome

  @Test("Sidebar Bucket section carries Not in Library with yellow tint, valid SF Symbol, and narrowest-width fit")
  func sidebarBucketSectionAndFit() throws {
    let sections = SidebarModel.sections(
      navigator: .reports, projects: [], tags: [], months: [], folderChildren: [:])
    #expect(sections.map(\.id) == ["reports", "project", "bucket"])
    let bucketSection = try #require(sections.last)
    #expect(bucketSection.title == "Bucket")
    #expect(bucketSection.entries.count == 2)
    let entry = try #require(bucketSection.entries.first)
    #expect(entry.selection == .notInLibrary)
    #expect(entry.label == "Not in Library")
    #expect(entry.systemImage == "externaldrive.fill.badge.plus")
    #expect(entry.iconTint == .notInLibrary)
    #expect(entry.iconTint.token == .yellow)
    #expect(PinaxPalette.value(.yellow, dark: false).description == "#d79921")
    #expect(
      NSImage(systemSymbolName: entry.systemImage, accessibilityDescription: entry.label) != nil)
    #expect(SidebarModel.navigator(for: .notInLibrary) == .reports)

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

  // MARK: - Folder Grouping, Sorting, Narrow Mode & Empty State

  @Test("Folder grouping summarizes All folders, builds path prefix groups, sorts, and handles empty state")
  func folderGroupingAndEmptyState() throws {
    let items: [NotInLibraryObject] = [
      makeObject(key: "202409/a.jpg", byteSize: 400_000),
      makeObject(key: "202409/b.jpg", byteSize: 600_000),
      makeObject(key: "202410/c.jpg", byteSize: 200_000),
      makeObject(key: "legacy/2024/09/old.jpg", byteSize: 500_000),
      makeObject(key: "legacy/2024/11/old2.jpg", byteSize: 800_000),
      makeObject(key: "top.png", byteSize: 100_000),
    ]

    let tree = BucketFolderGrouping.build(
      items: items, bucketName: "image-hosting", sort: .standard, groupByPrefix: true)
    #expect(tree.totalCount == 6)
    #expect(tree.totalBytes == 2_600_000)
    #expect(tree.folders.count == 5)
    #expect(tree.groups.map(\.title) == ["image-hosting", "legacy › 2024"])

    let rootGroup = try #require(tree.groups.first)
    #expect(rootGroup.folders.map(\.label) == ["/", "202409/", "202410/"])
    #expect(rootGroup.totalCount == 4)

    let folder09 = try #require(tree.folders.first(where: { $0.id == "202409" }))
    #expect(folder09.label == "202409/")
    #expect(folder09.items.count == 2)
    #expect(folder09.totalBytes == 1_000_000)

    let legacyGroup = try #require(tree.groups.last)
    #expect(legacyGroup.folders.map(\.label) == ["09/", "11/"])
    #expect(legacyGroup.totalCount == 2)

    let bySize = BucketFolderGrouping.build(
      items: items, bucketName: "image-hosting", sort: .picking(.size), groupByPrefix: false)
    #expect(bySize.folders.first?.id == "202409")
    #expect(bySize.folders.first?.totalBytes == 1_000_000)

    // Narrow threshold hides left column below 520 pt.
    #expect(BucketSplitBrowser<NotInLibraryObject, EmptyView, EmptyView>.isNarrow(width: 440))
    #expect(!BucketSplitBrowser<NotInLibraryObject, EmptyView, EmptyView>.isNarrow(width: 680))

    // Empty state text & checked timestamp.
    let model = NotInLibraryModel(importer: nil)
    let backend = DomainBackend(
      id: 1, slug: "r2", current: "https://img.pinax.invalid", bucket: "image-hosting")
    model.setBackends([backend])
    model.selectedBackendSlug = "r2"
    #expect(
      model.infoText
        == "Objects in r2 that the library doesn't have. Add them to manage them in Pinax.")
    #expect(model.emptyMatchTitle == "r2 and the library match")

    let fixedNow = try #require(ISO8601DateFormatter().date(from: "2026-10-12T21:10:00Z"))
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
    let checkedToday = PinaxFormat.checkedTime(
      fixedNow, now: fixedNow, locale: Locale(identifier: "en_GB"), calendar: utc)
    #expect(checkedToday == "today at 21:10")
    #expect(
      BucketEmptyMatchView.checkedSubtitle(
        fixedNow, now: fixedNow, locale: Locale(identifier: "en_GB"))
        .hasPrefix("Checked "))
  }

  @Test("The bar's counts and Checked capsule text")
  func infoBarTexts() throws {
    let en = Locale(identifier: "en_GB")
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
    let now = try #require(ISO8601DateFormatter().date(from: "2026-12-04T22:30:00Z"))
    func bar(_ checked: Date?, refreshing: Bool = false, count: Int = 261) -> BucketInfoBarContent {
      BucketInfoBarContent(
        info: "", count: count, nounSingular: "object", totalBytes: 123_100_000,
        checkedAt: checked, isRefreshing: refreshing)
    }
    let today = try #require(ISO8601DateFormatter().date(from: "2026-12-04T22:04:00Z"))
    let yesterday = try #require(ISO8601DateFormatter().date(from: "2026-12-03T09:00:00Z"))
    let older = try #require(ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z"))
    let lastYear = try #require(ISO8601DateFormatter().date(from: "2025-12-01T09:00:00Z"))
    #expect(bar(today).checkedText(now: now, locale: en, calendar: utc) == "Checked 22:04")
    #expect(bar(yesterday).checkedText(now: now, locale: en, calendar: utc) == "Checked yesterday")
    #expect(bar(older).checkedText(now: now, locale: en, calendar: utc) == "Checked 1 Dec")
    #expect(bar(lastYear).checkedText(now: now, locale: en, calendar: utc) == "Checked 1 Dec 2025")
    #expect(bar(today, refreshing: true).checkedText(now: now, locale: en, calendar: utc) == "Checking…")

    let groups = bar(today).summaryGroups()
    #expect(groups.count == 2)
    #expect(groups[0].map(\.text) == ["261", " objects"])
    #expect(groups[0].map(\.isFigure) == [true, false])
    #expect(groups[1].first?.isFigure == true)
    #expect(!groups.flatMap { $0.map(\.text) }.contains { $0.contains("·") })
    #expect(bar(today, count: 0).summaryGroups().count == 1)
  }

  @Test("The scope capsule gives way to the icon and the pill, then the pill alone")
  func scopeCapsuleStyles() {
    #expect(ScopeCapsule.Style.full.showsText())
    #expect(!ScopeCapsule.Style.icon.showsText())
    #expect(ScopeCapsule.Style.icon.showsIcon(hasPill: true))
    #expect(!ScopeCapsule.Style.bare.showsIcon(hasPill: true))
    #expect(ScopeCapsule.Style.bare.showsIcon(hasPill: false))
    for symbol in [BucketInfoBar.checkSymbol, ScopeInfoButton.symbol, ExternalImportCapsuleView.symbol] {
      #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
    }
  }

  @Test("Import All capsule text and its nothing-to-import state")
  func importCapsuleText() {
    #expect(ExternalImportCapsuleView.text(count: 189) == "189 links on your domains")
    #expect(ExternalImportCapsuleView.text(count: 1) == "1 link on your domains")
    #expect(ExternalImportCapsuleView.text(count: 0) == "All in Library")
  }

  // MARK: - Grid Badge Rule

  @Test("Grid tiles badge Used in N only for referenced objects and never show Needs download badges")
  func gridBadgeRule() {
    let referenced = makeObject(
      key: "202409/used.jpg",
      byteSize: 2_400_000,
      usages: [
        BucketObjectUsage(
          projectID: 1, projectSlug: "blog", sourceReference: "posts/autumn.md#L14",
          rawURL: "https://img.pinax.invalid/202409/used.jpg"),
        BucketObjectUsage(
          projectID: 1, projectSlug: "blog", sourceReference: "posts/autumn.md#L52",
          rawURL: "https://img.pinax.invalid/202409/used.jpg"),
      ])
    let unreferenced = makeObject(key: "202409/plain.jpg", byteSize: 1_900_000)

    #expect(NotInLibraryTile.usedInChipText(for: referenced) == "Used in 2")
    #expect(NotInLibraryTile.usedInChipText(for: unreferenced) == nil)

    let tileUsed = NotInLibraryTile(
      item: referenced, backendSlug: "r2", cache: nil, isSelected: true)
    let tilePlain = NotInLibraryTile(
      item: unreferenced, backendSlug: "r2", cache: nil, isSelected: false)

    let usedTexts = allTexts(in: tileUsed.body)
    let plainTexts = allTexts(in: tilePlain.body)
    #expect(usedTexts.contains("Used in 2"))
    #expect(!usedTexts.contains { $0.localizedCaseInsensitiveContains("download") })
    #expect(!plainTexts.contains { $0.hasPrefix("Used in") })
    #expect(!plainTexts.contains { $0.localizedCaseInsensitiveContains("download") })
  }

  // MARK: - Add Sheet Counts & Actions

  @Test("Add sheet separates instant objects from downloads and exposes matching action buttons")
  func addSheetCountsAndButtons() {
    let instantCandidate = ReindexCandidate(
      key: "202409/instant.jpg",
      sha256: String(repeating: "a", count: 64),
      byteSize: 120_000,
      width: 800,
      height: 600,
      mime: "image/jpeg",
      originalFilename: "instant.jpg",
      uploadedAt: "2026-09-23T00:45:00Z",
      sourceSHA256: nil)
    let items = [
      makeObject(key: "202409/instant.jpg", byteSize: 120_000),
      makeObject(key: "202409/raw-1.jpg", byteSize: 2_000_000),
      makeObject(key: "202409/raw-2.jpg", byteSize: 3_000_000),
    ]
    let metadata: [String: BucketObjectMetadata] = [
      "202409/instant.jpg": .instant(instantCandidate),
      "202409/raw-1.jpg": .needsDownload(mime: nil, lastModified: nil, byteSize: 2_000_000),
      "202409/raw-2.jpg": .needsDownload(mime: nil, lastModified: nil, byteSize: 3_000_000),
    ]

    let mixed = AddToLibrarySheetState.make(
      targetLabel: "202409/", items: items, metadataByKey: metadata)
    #expect(mixed.title == "Add 202409/ to the Library")
    #expect(mixed.instantCount == 1)
    #expect(mixed.downloadCount == 2)
    #expect(mixed.totalCount == 3)
    #expect(mixed.instantLine == "1 add instantly")
    #expect(mixed.downloadLine.contains("2 need one download each"))
    #expect(mixed.downloadLine.contains(PinaxFormat.fileSize(5_000_000)))
    #expect(mixed.downloadLine.hasSuffix("to read size and hash"))
    #expect(mixed.instantButtonTitle == "Add 1")
    #expect(mixed.allButtonTitle == "Add All 3")

    let downloadOnly = AddToLibrarySheetState.make(
      targetLabel: "202410/",
      items: Array(items.dropFirst()),
      metadataByKey: metadata)
    #expect(downloadOnly.instantCount == 0)
    #expect(downloadOnly.instantButtonTitle == nil)
    #expect(downloadOnly.allButtonTitle == "Add All 2")

    let instantOnly = AddToLibrarySheetState.make(
      targetLabel: "instant-folder/",
      items: [items[0]],
      metadataByKey: metadata)
    #expect(instantOnly.downloadCount == 0)
    #expect(instantOnly.instantButtonTitle == nil)
    #expect(instantOnly.allButtonTitle == "Add 1")
  }

  @Test("Add sheet instant-only adds HEAD-reconstructed items with zero GETs and relinks referenced usage; Add All claims the rest")
  func instantAndFullAddFlowThroughProductionImporter() async throws {
    let (database, directory) = try makeInvalidHostDB()
    defer { try? FileManager.default.removeItem(at: directory) }

    // Seed an unmatched usage row pointing to one of the bucket objects.
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO scan (id, project_id, started_at, finished_at, coverage, found_count)
          VALUES (1, 1, '2026-09-23T01:00:00Z', '2026-09-23T01:00:00Z', '[]', 1);
          UPDATE project SET last_scan_id = 1 WHERE id = 1;
          INSERT INTO usage (project_id, asset_id, raw_url, source_ref, kind, first_seen, last_seen, last_scan_id)
          VALUES (1, NULL, 'https://img.pinax.invalid/202409/instant.jpg', 'posts/autumn.md#L14', 'markdown',
                  '2026-09-23T01:00:00Z', '2026-09-23T01:00:00Z', 1);
          """)
    }

    let instantData = Data("instant-jpeg-payload".utf8)
    let instantSHA = Hashing.sha256(of: instantData)
    let instantURL = try #require(URL(string: "https://img.pinax.invalid/202409/instant.jpg"))

    let validHead = S3ObjectHead(
      key: "202409/instant.jpg",
      byteSize: Int64(instantData.count),
      mime: "image/jpeg",
      lastModified: "2026-09-23T00:45:00Z",
      metadata: [
        "sha256": instantSHA,
        "orig-filename": MetadataValueCodec.encode("instant.jpg"),
        "width": "1200",
        "height": "900",
      ])
    let rawHead = S3ObjectHead(
      key: "202409/raw.png",
      byteSize: 400,
      mime: "image/png",
      lastModified: "2026-09-23T00:46:00Z",
      metadata: [:])

    let inventory = StubBucketInventory(
      summaries: [
        S3ObjectSummary(
          key: "202409/instant.jpg", byteSize: Int64(instantData.count),
          lastModified: "2026-09-23T00:45:00Z"),
        S3ObjectSummary(key: "202409/raw.png", byteSize: 400, lastModified: "2026-09-23T00:46:00Z"),
      ],
      heads: [
        "202409/instant.jpg": validHead,
        "202409/raw.png": rawHead,
      ])
    let fetcher = StubPublicFetcher(byURL: [instantURL: instantData])
    let credentials = BackendCredentials(accessKeyID: "test", secretAccessKey: "test")
    let importer = CatalogBucketImporter(
      database: database,
      loadCredentials: { _ in credentials },
      inventoryFactory: { _, _ in inventory },
      fetcher: fetcher)

    let model = NotInLibraryModel(importer: importer)
    let backend = DomainBackend(
      id: 1, slug: "r2", current: "https://img.pinax.invalid", bucket: "images")
    model.setBackends([backend])
    model.selectedBackendSlug = "r2"
    await model.refresh()

    let snapshot = try #require(model.presentation.snapshot)
    #expect(snapshot.objects.count == 2)
    let usedObject = try #require(snapshot.itemsByKey["202409/instant.jpg"])
    #expect(usedObject.usedInCount == 1)
    #expect(usedObject.usedIn.first?.row.line == 14)

    // Probe folder via HEAD metadata before confirming instant-only.
    model.selectFolder("202409")
    model.requestAddFolder()
    for _ in 0..<200 where model.addSheet?.isProbingMetadata == true {
      try await Task.sleep(for: .milliseconds(10))
    }
    let sheet = try #require(model.addSheet)
    #expect(sheet.instantCount == 1)
    #expect(sheet.downloadCount == 1)
    #expect(sheet.instantButtonTitle == "Add 1")
    #expect(sheet.allButtonTitle == "Add All 2")

    // Instant-only inserts instant.jpg with 0 GETs and relinks its usage row.
    await model.confirmAddInstantOnly()
    #expect(fetcher.count == 0)

    let afterInstantKeys = try await database.read { db in
      try String.fetchAll(db, sql: "SELECT key FROM asset ORDER BY key")
    }
    #expect(afterInstantKeys == ["202409/instant.jpg"])
    let unmatchedAfterInstant = try await database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM usage WHERE asset_id IS NULL")
    }
    #expect(unmatchedAfterInstant == 0)

    // Reload left only 202409/raw.png. Now Add All 1 runs CDN verification on
    // instant.jpg and downloads raw.png via GET.
    let remaining = try #require(model.presentation.snapshot)
    #expect(remaining.objects.map(\.key) == ["202409/raw.png"])
    model.requestAddFolder()
    for _ in 0..<200 where model.addSheet?.isProbingMetadata == true {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.addSheet?.instantButtonTitle == nil)
    #expect(model.addSheet?.allButtonTitle == "Add 1")
    await model.confirmAddAll()
    #expect(model.importError == nil)
    #expect(fetcher.count == 2)

    let finalKeys = try await database.read { db in
      try String.fetchAll(db, sql: "SELECT key FROM asset ORDER BY key")
    }
    #expect(finalKeys == ["202409/instant.jpg", "202409/raw.png"])
    let finalSnapshot = try #require(model.presentation.snapshot)
    #expect(finalSnapshot.objects.isEmpty)
  }

  // MARK: - Settings ▸ Backends ▸ Tools Jump Link & Terminology

  @Test("Backends Tools replaces inline Unreferenced section with compact jump link opening Bucket ▸ Not in Library")
  func backendsToolsJumpLinkOpensNotInLibrary() async throws {
    let (database, directory) = try makeInvalidHostDB()
    defer { try? FileManager.default.removeItem(at: directory) }
    let defaults = try #require(UserDefaults(suiteName: "pinaxui-bucket-tools-\(UUID().uuidString)"))
    let app = PinaxAppModel(dockIcon: inertDockIcon, defaults: defaults, databaseOpener: { database })
    await app.start()

    let backends = try #require(app.backends)
    let gallery = try #require(app.gallery)
    await backends.load()
    let details = try #require(backends.details)

    // BackendsSettingsContent renders the compact Not in Library jump row instead
    // of the old inline Unreferenced objects controls.
    let contentView = BackendsSettingsContent(model: backends)
    let jumpRows = collectViews(contentView.body, as: BackendNotInLibraryControls.self)
    #expect(!jumpRows.isEmpty)
    #expect(jumpRows.allSatisfy { $0.details.slug == details.slug })
    #expect(collectViews(contentView.body, as: BackendUnreferencedObjectsControls.self).isEmpty)
    #expect(!collectViews(contentView.body, as: BackendPicGoImportControls.self).isEmpty)
    #expect(!collectViews(contentView.body, as: BackendReindexControls.self).isEmpty)
    #expect(collectViews(contentView.body, as: BackendMissingObjectsControls.self).isEmpty)
    #expect(!collectViews(contentView.body, as: BackendMissingObjectsLinkControls.self).isEmpty)

    #expect(BackendNotInLibraryControls.title == "Not in Library")
    #expect(BackendNotInLibraryControls.subtitle(bucket: details.bucket) == "Objects in \(details.bucket) not in this library.")

    // Jump link opens Bucket ▸ Not in Library in the main window for that backend.
    #expect(gallery.sidebarSelection != .notInLibrary)
    backends.openNotInLibrary(backendSlug: details.slug)
    #expect(gallery.navigator == .reports)
    #expect(gallery.sidebarSelection == .notInLibrary)
    #expect(gallery.notInLibrary.selectedBackendSlug == details.slug)
  }

  @Test("Bucket Not in Library copy never uses track or untracked wording")
  func noTrackWordingInBucketUI() {
    let strings = [
      BackendNotInLibraryControls.title,
      BackendNotInLibraryControls.subtitle(bucket: "image-hosting"),
      BackendNotInLibraryControls.buttonTitle,
      EmptyStates.text(for: .noBucketObjectSelected).title,
      EmptyStates.text(for: .noBucketObjectSelected).description ?? "",
    ]
    for string in strings {
      #expect(!string.localizedCaseInsensitiveContains("track"), "\(string)")
    }
  }

  // MARK: - Helpers

  private func makeObject(
    key: String, byteSize: Int64, usages: [BucketObjectUsage] = []
  ) -> NotInLibraryObject {
    NotInLibraryObject(
      summary: S3ObjectSummary(key: key, byteSize: byteSize, lastModified: "2026-09-23T00:45:00Z"),
      backendSlug: "r2",
      urlPrefix: "https://img.pinax.invalid",
      usages: usages,
      projectSources: [:])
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
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .class { return [] }
    if let text = value as? Text {
      if let verbatim = Mirror(reflecting: text).descendant("storage", "verbatim") as? String {
        return [verbatim]
      }
      return [String(describing: text)]
    }
    return mirror.children.flatMap { allTexts(in: $0.value) }
  }
}

private struct StubBucketInventory: ObjectInventory {
  let summaries: [S3ObjectSummary]
  let heads: [String: S3ObjectHead]

  func listObjects() async throws -> [S3ObjectSummary] { summaries }

  func headObject(key: String) async throws -> S3ObjectHead {
    if let head = heads[key] { return head }
    return S3ObjectHead(key: key, byteSize: 0, mime: nil, lastModified: nil, metadata: [:])
  }
}

private final class StubPublicFetcher: PublicObjectFetching, @unchecked Sendable {
  private let lock = NSLock()
  private let byURL: [URL: Data]
  private var requests = 0

  init(byURL: [URL: Data] = [:]) {
    self.byURL = byURL
  }

  var count: Int { lock.withLock { requests } }

  func fetch(_ url: URL) async throws -> (data: Data, mime: String?, contentLength: Int64?) {
    lock.withLock { requests += 1 }
    let data = byURL[url] ?? Data(url.absoluteString.utf8)
    return (data, "image/png", Int64(data.count))
  }
}
