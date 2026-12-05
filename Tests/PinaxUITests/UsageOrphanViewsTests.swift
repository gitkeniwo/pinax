import AppKit
import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import SwiftUI
import Testing

/// The usage and orphan surfaces. The views are thin; everything worth
/// pinning lives here — scan-health derivation, report segmentation, and the
/// gallery model's selection-driven loading.
@MainActor
@Suite struct UsageOrphanViewsTests {
  private func makeModel(_ database: DatabasePool) -> GalleryModel {
    GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: FileManager.default.temporaryDirectory
          .appendingPathComponent("pinaxui-thumbs-\(UUID().uuidString)"),
        fetcher: { _ in throw URLError(.unsupportedURL) }
      )
    )
  }

  @Test("OrphanScanHealth classifies never-scanned, under-scanned, and scanned projects")
  func scanHealthClassification() {
    let projects = [
      ProjectSummary(
        slug: "notes", name: "Notes", assetCount: 3, liveUsageCount: 0, lastScanAt: nil),
      ProjectSummary(
        slug: "blog", name: "Blog", assetCount: 5, liveUsageCount: 4,
        lastScanAt: "2026-08-20T13:00:00Z"),
      ProjectSummary(
        slug: "docs", name: "Docs", assetCount: 2, liveUsageCount: 2,
        lastScanAt: "2026-08-21T09:00:00Z"),
    ]
    let health = OrphanScanHealth.assess(
      projects: projects, underScannedSlugs: ["notes", "blog"])
    #expect(health.map(\.slug) == ["blog", "docs", "notes"])
    #expect(health[0].status == .underScanned)
    #expect(health[0].lastScanAt == "2026-08-20T13:00:00Z")
    #expect(health[1].status == .scanned)
    #expect(health[2].status == .neverScanned)
    #expect(health[2].lastScanAt == nil)
  }

  @Test("Orphan selection loads the report and derives scan health from summaries")
  func orphanSelectionLoadsReport() async throws {
    try await withTempDatabase { database in
      // Live-used, unused, and in a never-scanned project respectively.
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      try seedAsset(database, index: 1, uploadedAt: "2026-08-20T12:01:00Z")
      try seedAsset(database, index: 2, uploadedAt: "2026-08-20T12:02:00Z", projectSlug: "notes")
      try seedLiveUsage(database, projectSlug: "blog", sha256: String(format: "%064x", 1), count: 1)

      let model = makeModel(database)
      await model.loadInitialData()
      model.sidebarSelection = .orphans
      await model.reload()

      let report = try #require(model.orphanReport)
      // The notes asset appears orphaned only because notes was never scanned —
      // exactly the false positive the caveat header must explain.
      #expect(report.assets.map(\.asset.key) == ["blog/asset-1.png", "notes/asset-2.png"])
      let statuses = Dictionary(
        uniqueKeysWithValues: model.orphanHealth.map { ($0.slug, $0.status) })
      // blog has exactly one completed scan (the minimum is two).
      #expect(statuses["blog"] == .underScanned)
      #expect(statuses["notes"] == .neverScanned)
      #expect(model.canLoadMore == false)

      model.sidebarSelection = .all
      await model.reload()
      #expect(model.orphanReport == nil)
      #expect(model.rows.count == 3)
    }
  }

  @Test("Selecting an orphan loads inspector details through the fallback path")
  func orphanSelectionDetails() async throws {
    try await withTempDatabase { database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      let model = makeModel(database)
      await model.loadInitialData()
      model.sidebarSelection = .orphans
      await model.reload()
      let report = try #require(model.orphanReport)
      #expect(report.assets.count == 1)

      let row = GalleryModel.Row(report.assets[0])
      model.select(row)
      for _ in 0..<50 where model.selectedDetails == nil {
        try await Task.sleep(nanoseconds: 10_000_000)
      }
      let details = try #require(model.selectedDetails)
      #expect(details.item.asset.key == "blog/asset-0.png")
    }
  }

  @Test("Usage selection loads the latest scan's matched references; the external one is Externals'")
  func usageSelectionLoadsReport() async throws {
    try await withTempDatabase { database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      let document = UsageDocument(
        project: "blog",
        refs: [
          UsageReference(
            rawURL: "https://img.example.com/blog/asset-0.png", sourceReference: "posts/hello.md"),
          UsageReference(
            rawURL: "https://cdn.other.example.com/cover.png", sourceReference: "posts/hello.md"),
        ]
      )
      _ = try CatalogUsage.sync(document, project: "blog", in: database)

      let model = makeModel(database)
      await model.loadInitialData()
      model.currentProjectSlug = "blog"
      model.sidebarSelection = .usage
      await model.reload()

      let browser = try #require(model.usageBrowser)
      #expect(browser.usage.scannedProjects == ["blog"])
      #expect(browser.usage.references.count == 1)
      let matched = try #require(browser.images.first)
      #expect(browser.usage.assets[matched.assetID]?.asset.key == "blog/asset-0.png")

      // The sidebar aggregate the usage row displays agrees with the report.
      let blog = try #require(model.projects.first { $0.slug == "blog" })
      #expect(blog.liveUsageCount == 2)
    }
  }

  @Test("A never-scanned project yields an explicit unknown-usage report, not an error")
  func usageWithoutScan() async throws {
    try await withTempDatabase { database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z", projectSlug: "notes")
      let model = makeModel(database)
      await model.loadInitialData()
      model.currentProjectSlug = "notes"
      model.sidebarSelection = .usage
      await model.reload()

      let browser = try #require(model.usageBrowser)
      #expect(browser.usage.scannedProjects.isEmpty)
      #expect(browser.usage.references.isEmpty)
      #expect(model.errorMessage == nil)
    }
  }

  @Test("An unknown usage project surfaces the error instead of a stale report")
  func usageUnknownProject() async throws {
    try await withTempDatabase { database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      let model = makeModel(database)
      await model.loadInitialData()
      model.currentProjectSlug = "ghost"
      model.sidebarSelection = .usage
      await model.reload()

      #expect(model.errorMessage != nil)
      #expect(model.usageBrowser == nil)
    }
  }

  @Test("Externals project filtering changes the reader argument and an empty result is an empty state")
  func externalsFilteringAndEmptyState() async {
    let reader = RecordingExternalUsageReader()
    let externals = ExternalsModel(reader: reader)

    await externals.load()
    await externals.selectProject("blog")
    await externals.selectProject("notes")

    #expect(reader.calls.count == 3)
    #expect(reader.calls[0] == nil)
    #expect(reader.calls[1] == "blog")
    #expect(reader.calls[2] == "notes")
    #expect(externals.items?.isEmpty == true)
    #expect(externals.loadError == nil)
    #expect(externals.presentation == .empty)
    // The empty externals report's words come from `EmptyStates`.
    #expect(EmptyStates.text(for: .noExternalReferences).title == "No External References")
  }

  @Test("Unused Images naming matches across sidebar, commands, window title, jump bar, and view")
  func unusedImagesNamingAcrossSurfaces() async throws {
    try await withTempDatabase { database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      let projects = [
        ProjectSummary(
          slug: "blog", name: "Blog", assetCount: 1, liveUsageCount: 0,
          lastScanAt: "2026-08-20T13:00:00Z")
      ]
      let sections = SidebarModel.sections(
        navigator: .reports, projects: projects, tags: [], months: [], folderChildren: [:])
      #expect(sections.map(\.title) == ["Reports", "Project", "Bucket"])
      #expect(sections[0].entries.map(\.label) == ["Overview", "Optimize"])
      #expect(sections[1].entries.map(\.label) == ["Usage", "Unused Images", "Externals"])
      #expect(sections[2].entries.map(\.label) == ["Not in Library", "Missing Objects"])

      #expect(PinaxCommands.unusedImagesTitle == "Unused Images")
      #expect(
        WindowTitle.compose(selection: .orphans, projects: projects, currentProjectSlug: nil).title
          == "Unused Images")
      #expect(
        JumpBar.components(
          selection: .orphans, navigator: .reports, projects: projects, tags: [], months: [],
          folderChildren: [:], selectedName: nil
        ).map(\.label) == ["Project", "Unused Images"])
      #expect(
        NSImage(
          systemSymbolName: UnusedImagesInfoButton.symbol,
          accessibilityDescription: "About Unused Images") != nil)

      let model = makeModel(database)
      await model.loadInitialData()
      model.select(.orphans, in: .reports)
      await model.reload()

      let strip = try #require(
        firstView(in: OrphanView(model: model).body, typePrefix: "UnusedImagesControlStrip")
          as? UnusedImagesControlStrip)
      #expect(strip.header.info.title == "Unused Images")
    }
  }

  @Test("Unused Images strip and info popover compose singular, plural, unknown-usage, and scan lines")
  func unusedImagesControlStripAndInfo() {
    let scannedHealth = OrphanScanHealth(
      status: .scanned, name: "Astro", slug: "astro", lastScanAt: "2026-11-14T00:28:00Z")
    let neverHealth = OrphanScanHealth(
      status: .neverScanned, name: "Notes", slug: "notes", lastScanAt: nil)
    let astroProject = ProjectSummary(
      slug: "astro", name: "Astro", assetCount: 4, liveUsageCount: 3,
      lastScanAt: "2026-11-14T00:28:00Z")
    let notesProject = ProjectSummary(
      slug: "notes", name: "Notes", assetCount: 2, liveUsageCount: 0, lastScanAt: nil)

    let single = ReportHeaderModel.composeUnusedImages(
      orphanCandidates: 1, health: [scannedHealth], projects: [astroProject])
    #expect(single.countLabel == "1 image")
    #expect(single.summary == "No scanned project uses it. Nothing here is deleted.")
    #expect(single.info.title == "Unused Images")
    let expectedDate = PinaxFormat.date("2026-11-14T00:28:00Z", style: .dayTime)
    #expect(
      single.info.message == "Based on each project's last scan. Last scan: Astro, \(expectedDate).")

    let plural = ReportHeaderModel.composeUnusedImages(
      orphanCandidates: 3, health: [scannedHealth, neverHealth],
      projects: [astroProject, notesProject], untracked: 1)
    #expect(plural.countLabel == "3 images")
    #expect(plural.summary == "No scanned project uses them. Nothing here is deleted.")
    #expect(plural.info.message.contains("Last scan: Astro, \(expectedDate)."))
    #expect(plural.info.message.contains("Never scanned: Notes."))
    #expect(plural.info.message.contains("1 asset in not-tracked projects is not listed."))

    let unknown = ReportHeaderModel.composeUnusedImages(
      orphanCandidates: 2, health: [neverHealth], projects: [notesProject])
    #expect(unknown.content == .usageUnknown(projectNames: ["Notes"]))
    #expect(unknown.countLabel == nil)
    #expect(unknown.summary == "Notes never scanned")
  }

  @Test("Unused Images info popover keeps Scan Now wired to scoped sourced projects")
  func unusedImagesInfoPopoverScanNow() async throws {
    try await withTempDatabase { database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      try CatalogConfiguration.setProjectSources(
        slug: "blog", [ProjectSource(label: "src", path: "/tmp/blog")], in: database)
      let model = makeModel(database)
      await model.loadInitialData()
      model.select(.orphans, in: .reports)
      await model.reload()

      var scanned: [[String]] = []
      var dismissed = false
      model.onScanNow = { scanned.append($0) }

      let infoView = UnusedImagesInfoView(
        model: model,
        info: UnusedImagesInfo(message: "Based on each project's last scan."),
        dismiss: { dismissed = true })
      let button = try #require(
        firstView(in: infoView.body, typePrefix: "ScanNowButton") as? ScanNowButton)
      button.action()
      #expect(dismissed)
      #expect(scanned == [["blog"]])
    }
  }

  private func withTempDatabase(_ body: (DatabasePool) async throws -> Void) async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(database)
  }
}

private final class RecordingExternalUsageReader: ExternalUsageReading, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedCalls: [String?] = []

  var calls: [String?] {
    lock.withLock { recordedCalls }
  }

  func externalReferences(project: String?) async throws -> ExternalReferenceSet {
    lock.withLock { recordedCalls.append(project) }
    return ExternalReferenceSet(references: [], projectSources: [:])
  }
}
