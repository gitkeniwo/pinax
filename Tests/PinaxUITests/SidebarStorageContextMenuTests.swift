import AppKit
import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import SwiftUI
import Testing

@MainActor
@Suite(.serialized) struct SidebarStorageContextMenuTests {
  private final class FakeOptimizeOperator: OptimizeOperating, @unchecked Sendable {
    var backends: [OptimizeBackendOption] = [
      OptimizeBackendOption(id: 1, slug: "r2", kindLabel: "R2"),
    ]
    var summaryByScope: [String: OptimizeSelectionSummary] = [:]
    var measureResult: OptimizeDryRunResult?
    var details = OptimizeMeasurementDetails(selected: [], measured: [])

    func availableBackends() async throws -> [OptimizeBackendOption] { backends }
    func prefixCompletions(backendID: Int64, prefix: String) async throws -> [OptimizePrefixCompletion] {
      [OptimizePrefixCompletion(prefix: "202512/", count: 3)]
    }
    func selectionSummary(
      backendSlug: String, prefix: String, assetIDs: [Int64]
    ) async throws -> OptimizeSelectionSummary? {
      summaryByScope["\(backendSlug):\(prefix)"] ?? summaryByScope[backendSlug]
    }
    func measure(
      backendSlug: String, prefix: String, assetIDs: [Int64], options: CompressionOptions,
      sample: Int?, isCancelled: @escaping @Sendable () -> Bool,
      progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
    ) async throws -> OptimizeDryRunResult {
      measureResult!
    }
    func loadMeasurementDetails(runID: Int64) async throws -> OptimizeMeasurementDetails { details }
    func planApply(fromRunID: Int64, limit: Int) async throws -> OptimizeApplyPlan {
      OptimizeApplyPlan(
        fromRunID: fromRunID,
        params: OptimizeRunParams(
          backend: "r2", prefix: "", names: [], options: .default, sample: nil, seed: 1),
        limit: limit, totalRemaining: 0, candidates: [])
    }
    func apply(
      fromRunID: Int64, originalsDir: URL, limit: Int,
      isCancelled: @escaping @Sendable () -> Bool,
      progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void,
      onCommitted: @escaping @Sendable (_ event: ObjectCommittedEvent) -> Void
    ) async throws -> OptimizeApplyResult {
      fatalError("unused")
    }
    func resumePending() async throws -> OptimizeRecoveryReport {
      OptimizeRecoveryReport(
        runsChecked: 0, committed: 0, alreadyUpdated: 0, notApplied: 0,
        objectChanged: [], deferred: [])
    }
  }

  private struct ProbeStub: PublicLinkProbing {
    let result: PublicLinkCheckResult
    func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult { result }
  }

  private func makeFixture(
    withLinkHealth: Bool = true
  ) async throws -> (GalleryModel, OptimizeModel, DatabasePool, URL) {
    let (database, directory) = try makeUITestDatabase()
    // Seed r2 assets across two folders so Storage tree has both folders and root.
    try await database.write { db in
      let backend = try Backend.filter(Column("slug") == "r2").fetchOne(db)!
      let backendID = backend.id!
      let keys = [
        ("202512/one.jpg", "image/jpeg", 100_000),
        ("202512/two.jpg", "image/jpeg", 200_000),
        ("202601/three.png", "image/png", 50_000),
      ]
      for (index, entry) in keys.enumerated() {
        var asset = Asset(
          sha256: String(format: "%064x", index + 10),
          backendID: backendID,
          key: entry.0,
          byteSize: Int64(entry.2),
          width: 100,
          height: 100,
          mime: entry.1,
          originalFilename: (entry.0 as NSString).lastPathComponent,
          meta: "{}",
          uploadedAt: "2026-01-0\(index + 1)T10:00:00Z",
          createdAt: "2026-01-0\(index + 1)T10:00:00Z",
          updatedAt: "2026-01-0\(index + 1)T10:00:00Z")
        try asset.insert(db)
      }
    }

    let ops = FakeOptimizeOperator()
    ops.summaryByScope["r2:202512/"] = OptimizeSelectionSummary(
      jpegCount: 2, jpegBytes: 300_000, pngCount: 0)
    ops.summaryByScope["r2:"] = OptimizeSelectionSummary(
      jpegCount: 2, jpegBytes: 300_000, pngCount: 1)

    let defaults = try #require(UserDefaults(suiteName: "pinaxui-storagemenu-\(UUID().uuidString)"))
    let optimize = OptimizeModel(operator: ops, defaults: defaults)
    let linkHealth = withLinkHealth
      ? PublicLinkHealthStore(
        prober: ProbeStub(result: .reachable(latencyMs: 12, testedKey: "202512/one.jpg")),
        sampleKeyProvider: { _ in "202512/one.jpg" })
      : nil

    let gallery = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbs"),
        fetcher: { _ in throw URLError(.unsupportedURL) }),
      linkHealth: linkHealth,
      optimize: optimize)
    await gallery.loadInitialData()
    return (gallery, optimize, database, directory)
  }

  @Test("URLResolver builds backend base and percent-encoded folder URLs")
  func urlResolverFolderAndBase() {
    #expect(URLResolver.baseURL(urlPrefix: "https://img.example.com/") == "https://img.example.com")
    #expect(
      URLResolver.folderURL(prefix: "blog/summer 2026", urlPrefix: "https://img.example.com/")
        == "https://img.example.com/blog/summer%202026/")
    #expect(
      URLResolver.folderURL(prefix: "", urlPrefix: "https://img.example.com")
        == "https://img.example.com/")
  }

  @Test("Storage folder and backend context menus list expected actions")
  func menuItemsContract() async throws {
    let (gallery, _, _, dir) = try await makeFixture(withLinkHealth: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    #expect(
      gallery.storageContextMenuItems(for: .keyPrefix("202512", backend: "r2")).map(\.title)
        == ["Optimize Images…", "Copy Folder URL", "Select All in Folder"])
    #expect(
      gallery.storageContextMenuItems(for: .backend("r2")).map(\.title)
        == [
          "Optimize Images…", "Check Public Link", "Copy Base URL",
          "Select All in Backend", "Backend Settings…",
        ])
    #expect(gallery.storageContextMenuItems(for: .all).isEmpty)
    #expect(gallery.storageContextMenuItems(for: .tag("hero")).isEmpty)

    let (noHealthGallery, _, _, dir2) = try await makeFixture(withLinkHealth: false)
    defer { try? FileManager.default.removeItem(at: dir2) }
    #expect(
      noHealthGallery.storageContextMenuItems(for: .backend("r2")).map(\.title)
        == ["Optimize Images…", "Copy Base URL", "Select All in Backend", "Backend Settings…"])
  }

  @Test("Optimize Images… from Storage pre-fills backend and prefix and navigates to Reports ▸ Optimize")
  func optimizeFromStoragePreFillsAndNavigates() async throws {
    let (gallery, optimize, _, dir) = try await makeFixture()
    defer { try? FileManager.default.removeItem(at: dir) }

    let tokenBefore = optimize.focusPrefixToken
    gallery.optimizeFromStorage(backend: "r2", prefix: "202512")

    #expect(gallery.navigator == .reports)
    #expect(gallery.sidebarSelection == .optimize)
    #expect(optimize.selectedBackendSlug == "r2")
    #expect(optimize.prefix == "202512/")
    #expect(optimize.assetIDs.isEmpty)
    #expect(optimize.sourceHint == "Filled in from Storage · r2 · 202512.")
    #expect(optimize.focusPrefixToken == tokenBefore + 1)

    await gallery.reload()
    #expect(gallery.shownSelection == .optimize)
    #expect(optimize.selectionSummary?.jpegCount == 2)
    #expect(optimize.idleMeasureButtonTitle == "Measure 2 Images")

    // Backend row clears prefix and hints backend only
    gallery.optimizeFromStorage(backend: "r2", prefix: "")
    #expect(optimize.prefix == "")
    #expect(optimize.sourceHint == "Filled in from Storage · r2.")
  }

  @Test("Copy Folder URL, Copy Base URL, Backend Settings…, and Check Public Link execute actions")
  func copyURLBackendSettingsAndLinkHealth() async throws {
    let (gallery, _, _, dir) = try await makeFixture()
    defer { try? FileManager.default.removeItem(at: dir) }

    let pasteboard = NSPasteboard(name: NSPasteboard.Name("pinax-storage-menu-\(UUID().uuidString)"))
    gallery.copyFolderURL(prefix: "202512", backend: "r2", to: pasteboard)
    #expect(pasteboard.string(forType: .string) == "https://img.example.com/202512/")

    gallery.copyBaseURL(backend: "r2", to: pasteboard)
    #expect(pasteboard.string(forType: .string) == "https://img.example.com")

    var settingsOpened: String?
    gallery.onOpenBackendSettings = { settingsOpened = $0 }
    if case let .backendSettings(slug)? = gallery.storageContextMenuItems(for: .backend("r2")).last {
      gallery.onOpenBackendSettings?(slug)
    }
    #expect(settingsOpened == "r2")

    await gallery.checkPublicLink(backend: "r2")
    let entry = try #require(gallery.linkHealth?.entry(forBackendSlug: "r2"))
    if case let .checked(result, _) = entry.state {
      #expect(result.isReachable)
    } else {
      Issue.record("expected checked link health state, got \(String(describing: entry.state))")
    }
  }

  @Test("Select All in Folder and Select All in Backend navigate and select loaded rows")
  func selectAllInFolderAndBackend() async throws {
    let (gallery, _, _, dir) = try await makeFixture()
    defer { try? FileManager.default.removeItem(at: dir) }

    await gallery.selectAllInFolder(prefix: "202512", backend: "r2")
    #expect(gallery.navigator == .library)
    #expect(gallery.sidebarSelection == .keyPrefix("202512", backend: "r2"))
    #expect(gallery.rows.count == 2)
    #expect(gallery.selectedIDs == Set(gallery.rows.map(\.id)))

    await gallery.selectAllInBackend("r2")
    #expect(gallery.sidebarSelection == .backend("r2"))
    #expect(gallery.rows.count == 3)
    #expect(gallery.selectedIDs == Set(gallery.rows.map(\.id)))
  }

  @Test("OptimizePageView and status bar render cleanly in pre-measure and measured states")
  func optimizePageViewHostsAtDetailMin() async throws {
    let (gallery, optimize, _, dir) = try await makeFixture()
    defer { try? FileManager.default.removeItem(at: dir) }

    gallery.optimizeFromStorage(backend: "r2", prefix: "202512")
    await gallery.reload()

    let pageHost = NSHostingView(rootView: OptimizePageView(model: gallery))
    pageHost.frame = NSRect(x: 0, y: 0, width: GalleryWidthBudget.detailMin, height: 700)
    pageHost.layoutSubtreeIfNeeded()
    #expect(pageHost.fittingSize.width <= GalleryWidthBudget.detailMin + 1)

    // Pre-measure status bar text
    #expect(GalleryStatusBar(model: gallery).leadingText == "2 JPEG · 300 kB")
    #expect(optimize.statusBarText == "2 JPEG · 300 kB")

    // Measured state at both wide and detailMin widths
    let params = OptimizeRunParams(
      backend: "r2", prefix: "202512/", names: [], options: .default, sample: 50, seed: 1)
    let encodedParams = String(decoding: try JSONEncoder().encode(params), as: UTF8.self)
    let reportJSON = """
      {
        "params": \(encodedParams),
        "seed": 1,
        "selection": {"images": 24, "bytes": 12800000},
        "sampled": 24,
        "savings": {"measured": 24, "bytes_before": 12800000, "bytes_after": 10500000},
        "outcomes": {"smaller": 3, "not_smaller": 21},
        "png": {"images": 7, "bytes": 5900000},
        "other": {"images": 0, "bytes": 0},
        "by_name": [],
        "by_folder": []
      }
      """
    // Measure via a GalleryModel configured with a dry-run report.
    let measuredOps = FakeOptimizeOperator()
    measuredOps.measureResult = OptimizeDryRunResult(
      runID: 1,
      report: try JSONDecoder().decode(OptimizeReport.self, from: Data(reportJSON.utf8)))
    measuredOps.details = OptimizeMeasurementDetails(
      selected: [
        OptimizeSelectedImage(assetID: 1, key: "202512/a.jpg", sha256: "s1", bytes: 1_700_000),
        OptimizeSelectedImage(assetID: 2, key: "202512/b.jpg", sha256: "s2", bytes: 1_100_000),
      ],
      measured: [
        ObjectMeasuredEvent(
          assetID: 1, key: "202512/a.jpg", outcome: .smaller, bytesBefore: 1_700_000, bytesAfter: 421_000),
        ObjectMeasuredEvent(
          assetID: 2, key: "202512/b.jpg", outcome: .notSmaller, bytesBefore: 1_100_000),
      ])
    let defaults = try #require(UserDefaults(suiteName: "pinaxui-optpage-\(UUID().uuidString)"))
    let measuredOptimize = OptimizeModel(operator: measuredOps, defaults: defaults)
    await measuredOptimize.loadBackends()
    measuredOptimize.prefix = "202512/"
    await measuredOptimize.measure()
    gallery.optimize = measuredOptimize

    #expect(
      GalleryStatusBar(model: gallery).leadingText
        == "24 images · 3 will shrink · saves about \(PinaxFormat.fileSize(2_300_000))")
    let narrowMeasuredHost = NSHostingView(rootView: OptimizePageView(model: gallery))
    narrowMeasuredHost.frame = NSRect(x: 0, y: 0, width: GalleryWidthBudget.detailMin, height: 800)
    narrowMeasuredHost.layoutSubtreeIfNeeded()
    #expect(narrowMeasuredHost.fittingSize.width <= GalleryWidthBudget.detailMin + 1)

    let wideMeasuredHost = NSHostingView(rootView: OptimizePageView(model: gallery))
    wideMeasuredHost.frame = NSRect(x: 0, y: 0, width: 920, height: 900)
    wideMeasuredHost.layoutSubtreeIfNeeded()
    #expect(wideMeasuredHost.fittingSize.width <= 920)
  }
}
