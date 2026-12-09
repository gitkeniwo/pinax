import AppKit
import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import Testing

@MainActor
@Suite(.serialized) struct LibrarySelectionInspectorTests {
  // MARK: - Fixtures

  private static let r2 = Backend(
    id: 1, slug: "r2", kind: "s3", endpoint: "https://storage.example.com", bucket: "images",
    urlPrefix: "https://img.example.com", keychainRef: "backend.r2",
    createdAt: "2026-08-01T00:00:00Z", updatedAt: "2026-08-01T00:00:00Z")
  private static let s3 = Backend(
    id: 2, slug: "s3", kind: "s3", endpoint: "https://s3.example.com", bucket: "more",
    urlPrefix: "https://more.example.com", keychainRef: "backend.s3",
    createdAt: "2026-08-01T00:00:00Z", updatedAt: "2026-08-01T00:00:00Z")

  private static func row(
    _ id: Int64, key: String, mime: String = "image/jpeg", bytes: Int64 = 1_000,
    state: String = "active", backend explicitBackend: Backend? = nil
  ) -> GalleryModel.Row {
    let backend = explicitBackend ?? r2
    let asset = Asset(
      id: id, sha256: String(format: "%064x", id), backendID: backend.id ?? 1, key: key,
      byteSize: bytes, mime: mime, state: state, uploadedAt: "2026-08-20T12:00:00Z",
      createdAt: "2026-08-20T12:00:00Z", updatedAt: "2026-08-20T12:00:00Z")
    return GalleryModel.Row(CatalogAssetItem(asset: asset, backend: backend), tags: [])
  }

  private final class StubOperator: OptimizeOperating, @unchecked Sendable {
    var measureResult: OptimizeDryRunResult?
    var measuredIDs: [Int64]?
    var measuredSample: Int?? = .none
    var planQueue: [OptimizeApplyPlan] = []
    var appliedLimits: [Int] = []
    var applyResult: OptimizeApplyResult?

    func availableBackends() async throws -> [OptimizeBackendOption] {
      [OptimizeBackendOption(id: 1, slug: "r2", kindLabel: "R2")]
    }

    func prefixCompletions(backendID: Int64, prefix: String) async throws
      -> [OptimizePrefixCompletion]
    { [] }

    func measure(
      backendSlug: String, prefix: String, assetIDs: [Int64], options: CompressionOptions,
      sample: Int?, isCancelled: @escaping @Sendable () -> Bool,
      progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> OptimizeDryRunResult {
      measuredIDs = assetIDs
      measuredSample = .some(sample)
      progress(assetIDs.count, assetIDs.count)
      return measureResult!
    }

    func loadMeasurementDetails(runID: Int64) async throws -> OptimizeMeasurementDetails {
      OptimizeMeasurementDetails(selected: [], measured: [])
    }

    func planApply(fromRunID: Int64, limit: Int) async throws -> OptimizeApplyPlan {
      planQueue.isEmpty
        ? OptimizeApplyPlan(
          fromRunID: fromRunID, params: Self.params, limit: limit, totalRemaining: 0,
          candidates: [])
        : planQueue.removeFirst()
    }

    func apply(
      fromRunID: Int64, originalsDir: URL, limit: Int,
      isCancelled: @escaping @Sendable () -> Bool,
      progress: @escaping @Sendable (Int, Int) -> Void,
      onCommitted: @escaping @Sendable (ObjectCommittedEvent) -> Void
    ) async throws -> OptimizeApplyResult {
      appliedLimits.append(limit)
      return applyResult!
    }

    func resumePending() async throws -> OptimizeRecoveryReport {
      OptimizeRecoveryReport(
        runsChecked: 0, committed: 0, alreadyUpdated: 0, notApplied: 0, objectChanged: [],
        deferred: [])
    }

    static let params = OptimizeRunParams(
      backend: "r2", prefix: "", names: [], assetIDs: [1, 2], options: .default, sample: nil,
      seed: 1)
  }

  private static func dryRun(images: Int, smaller: Int, notSmaller: Int) throws
    -> OptimizeDryRunResult
  {
    let json = """
      {
        "params": \(String(decoding: try JSONEncoder().encode(StubOperator.params), as: UTF8.self)),
        "seed": 1,
        "selection": {"images": \(images), "bytes": 11000000},
        "sampled": \(images),
        "savings": {"measured": \(images), "bytes_before": 11000000, "bytes_after": 9800000},
        "outcomes": {"smaller": \(smaller), "not_smaller": \(notSmaller)},
        "png": {"images": 0, "bytes": 0},
        "other": {"images": 0, "bytes": 0},
        "by_name": [],
        "by_folder": []
      }
      """
    let report = try JSONDecoder().decode(OptimizeReport.self, from: Data(json.utf8))
    return OptimizeDryRunResult(runID: 42, report: report)
  }

  private static func isolatedDefaults() -> UserDefaults {
    let suite = "pinax.test.selection.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  private static func optimizeModel(
    _ ops: StubOperator, lock: MigrationLock? = nil
  ) -> OptimizeModel {
    let folder = URL(fileURLWithPath: "/tmp/pinax-originals-fake", isDirectory: true)
    return OptimizeModel(
      operator: ops, migrationLock: lock ?? MigrationLock(), defaults: isolatedDefaults(),
      bookmarkStore: OptimizeOriginalsBookmarkStore(
        createBookmark: { Data($0.path.utf8) },
        resolveBookmark: { (URL(fileURLWithPath: String(decoding: $0, as: UTF8.self)), false) },
        folderExists: { _ in true }),
      chooseOriginalsFolder: { folder })
  }

  // MARK: - Summary

  @Test("A selection counts its images, size, folders and formats")
  func summaryCountsAndGrouping() {
    let rows = [
      Self.row(1, key: "202511/a.jpg", bytes: 2_000),
      Self.row(2, key: "202511/b.jpg", bytes: 3_000),
      Self.row(3, key: "202512/c.png", mime: "image/png", bytes: 4_000),
      Self.row(4, key: "root.jpg", bytes: 1_000),
    ]
    let summary = LibrarySelectionSummary(rows: rows)
    #expect(summary.count == 4)
    #expect(summary.title == "4 Images")
    #expect(summary.totalBytes == 10_000)
    #expect(summary.folders.map(\.title) == ["r2", "r2 › 202511", "r2 › 202512"])
    #expect(summary.folders.map(\.count) == [1, 2, 1])
    #expect(summary.facts.hasPrefix("3 folders · "))
    #expect(summary.formatsText == "3 JPEG · 1 PNG")
    #expect(LibrarySelectionSummary.Folder(backend: "r2", path: "a/b", count: 1).title == "r2 › a › b")
  }

  @Test("The grid shows every image while six fit, else five and a +N tile")
  func thumbnailLayout() {
    #expect(LibrarySelectionSummary.thumbnailLayout(count: 2) == (2, 0))
    #expect(LibrarySelectionSummary.thumbnailLayout(count: 6) == (6, 0))
    #expect(LibrarySelectionSummary.thumbnailLayout(count: 7) == (5, 2))
    #expect(LibrarySelectionSummary.thumbnailLayout(count: 15) == (5, 10))
  }

  @Test("Optimize counts the selection's JPEGs and PNGs in the Library on one backend")
  func optimizeEligibility() throws {
    let mixed = [
      Self.row(1, key: "a.jpg"),
      Self.row(2, key: "b.gif", mime: "image/gif"),
      Self.row(3, key: "c.jpg", state: AssetState.archived.rawValue),
      Self.row(4, key: "d.jpg", backend: Self.s3),
      Self.row(5, key: "e.jpg", backend: Self.s3),
      Self.row(6, key: "f.jpg"),
    ]
    let scope = try #require(OptimizeScope(rows: mixed))
    // A tie goes to the backend seen first.
    #expect(scope.backendSlug == "r2")
    #expect(scope.assetIDs == [1, 6])

    let mostlyS3 = mixed + [Self.row(7, key: "g.jpg", backend: Self.s3)]
    #expect(OptimizeScope(rows: mostlyS3)?.backendSlug == "s3")
    #expect(OptimizeScope(rows: mostlyS3)?.count == 3)

    let pngs = [Self.row(1, key: "a.png", mime: "image/png"), Self.row(2, key: "b.png", mime: "image/png")]
    #expect(OptimizeScope(rows: pngs)?.assetIDs == [1, 2])
    let others = [Self.row(1, key: "a.gif", mime: "image/gif"), Self.row(2, key: "b.webp", mime: "image/webp")]
    #expect(OptimizeScope(rows: others) == nil)
    #expect(LibrarySelectionSummary(rows: others).optimize == nil)
  }

  @Test("Used In lists each referencing file once and counts unused images")
  func selectionUsedIn() {
    let item = CatalogAssetItem(
      asset: Self.row(1, key: "a.jpg").item.asset, backend: Self.r2)
    func ref(_ id: Int64, _ project: String, _ source: String) -> LiveUsageReference {
      LiveUsageReference(
        assetID: id, projectSlug: project, sourceReference: source,
        rawURL: "https://img.example.com/a.jpg", kind: "markdown", isOldDomain: false)
    }
    let usage = LiveUsageSet(
      references: [
        ref(1, "blog", "posts/trip.md#L157"), ref(2, "blog", "posts/trip.md#L12"),
        ref(2, "blog", "posts/dam.md#L33"),
      ],
      assets: [1: item], scannedProjects: ["blog"], projectSources: [:])
    let usedIn = SelectionUsedIn(usage: usage, selected: [1, 2, 3, 4])
    #expect(usedIn.files.map(\.fileName) == ["dam.md", "trip.md"])
    #expect(usedIn.files.map(\.line) == [33, 12])
    #expect(usedIn.unusedCount == 2)
    #expect(usedIn.unusedText == "2 images not used in any project")

    let unknown = SelectionUsedIn(
      usage: LiveUsageSet(references: [], assets: [:], scannedProjects: [], projectSources: [:]),
      selected: [1, 2])
    #expect(unknown.isUnknown)
    #expect(unknown.unusedText == nil)
  }

  // MARK: - Model

  @Test("Optimize N Images… sits right above Archive, for selections with JPEGs or PNGs")
  func contextMenuVisibility() async throws {
    try await withGallery(optimize: Self.optimizeModel(StubOperator())) { model, database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      try seedAsset(database, index: 1, uploadedAt: "2026-08-20T12:01:00Z")
      try seedAsset(database, index: 2, uploadedAt: "2026-08-20T12:02:00Z")
      try markGIF(database)
      await model.loadInitialData()
      let rows = model.rows
      #expect(rows.count == 3)

      // All GIF: no item.
      model.select(rows[0], mode: .replace)
      model.select(rows[1], mode: .toggle)
      #expect(!model.contextMenuItems(for: rows[0]).contains { $0.id == "optimize" })

      try markJPEG(database, indexes: [0, 2])
      await model.reload()
      let fresh = model.rows
      model.select(fresh[0], mode: .replace)
      model.select(fresh[1], mode: .toggle)
      model.select(fresh[2], mode: .toggle)
      let ids = model.contextMenuItems(for: fresh[0]).map(\.id)
      let archive = try #require(ids.firstIndex(of: "archive"))
      #expect(ids[archive - 1] == "optimize")
      let count = model.contextMenuItems(for: fresh[0]).compactMap { item -> Int? in
        if case let .optimize(_, count) = item { return count }
        return nil
      }.first
      #expect(count == 2)

      // A right-click outside the selection targets one row: no item.
      model.select(fresh[0], mode: .replace)
      #expect(!model.contextMenuItems(for: fresh[1]).contains { $0.id == "optimize" })
    }
  }

  @Test("No Optimize item without an Optimize model")
  func contextMenuNeedsOptimize() async throws {
    try await withGallery(optimize: nil) { model, database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      try seedAsset(database, index: 1, uploadedAt: "2026-08-20T12:01:00Z")
      try markJPEG(database, indexes: [0, 1])
      await model.loadInitialData()
      model.select(model.rows[0], mode: .replace)
      model.select(model.rows[1], mode: .toggle)
      #expect(!model.contextMenuItems(for: model.rows[0]).contains { $0.id == "optimize" })
    }
  }

  @Test("Open in Reports scopes Optimize to the selected images; × goes back to the prefix")
  func scopeHandOff() async throws {
    let optimize = Self.optimizeModel(StubOperator())
    try await withGallery(optimize: optimize) { model, database in
      for index in 0..<3 {
        try seedAsset(database, index: index, uploadedAt: "2026-08-20T12:0\(index):00Z")
      }
      try markGIF(database)
      try markJPEG(database, indexes: [0, 1])
      await model.loadInitialData()
      for (index, row) in model.rows.enumerated() {
        model.select(row, mode: index == 0 ? .replace : .toggle)
      }
      let summary = try #require(model.librarySelectionSummary)
      #expect(summary.count == 3)
      let scope = try #require(summary.optimize)
      #expect(scope.count == 2)

      let target = try #require(model.selectionTargetIfAny)
      model.openInOptimize(target)
      #expect(model.sidebarSelection == .optimize)
      #expect(optimize.assetIDs == scope.assetIDs.sorted())
      #expect(optimize.selectionScopeTitle == "2 selected images")
      #expect(optimize.effectivePrefix == "")

      optimize.clearAssetSelection()
      #expect(optimize.assetIDs.isEmpty)
    }
  }

  @Test("Used In for a selection loads the files that reference any image")
  func selectionUsedInLoads() async throws {
    try await withGallery(optimize: nil) { model, database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      try seedAsset(database, index: 1, uploadedAt: "2026-08-20T12:01:00Z")
      try seedAsset(database, index: 2, uploadedAt: "2026-08-20T12:02:00Z")
      try seedLiveUsage(database, projectSlug: "blog", sha256: String(format: "%064x", 1), count: 1)
      try seedLiveUsage(database, projectSlug: "notes", sha256: String(format: "%064x", 2), count: 1)
      await model.loadInitialData()
      for (index, row) in model.rows.enumerated() {
        model.select(row, mode: index == 0 ? .replace : .toggle)
      }
      for _ in 0..<200 where model.selectionUsedIn == nil {
        try await Task.sleep(nanoseconds: 10_000_000)
      }
      let usedIn = try #require(model.selectionUsedIn)
      #expect(usedIn.files.count == 2)
      #expect(usedIn.unusedCount == 1)

      model.select(model.rows[0], mode: .replace)
      for _ in 0..<200 where model.selectionUsedIn != nil {
        try await Task.sleep(nanoseconds: 10_000_000)
      }
      #expect(model.selectionUsedIn == nil)
    }
  }

  // MARK: - Optimize state

  @Test("A selection's measurement lives in the model, per scope and quality")
  func measurementPersists() async throws {
    let ops = StubOperator()
    ops.measureResult = try Self.dryRun(images: 11, smaller: 3, notSmaller: 8)
    let optimize = Self.optimizeModel(ops)
    let key = OptimizeSelectionKey(backendSlug: "r2", assetIDs: [2, 1], quality: optimize.quality)
    #expect(key.assetIDs == [1, 2])

    await optimize.measureSelection(key)
    #expect(ops.measuredIDs == [1, 2])
    #expect(ops.measuredSample == .some(nil))
    guard case let .measured(outcome)? = optimize.selectionRun(for: key) else {
      Issue.record("not measured")
      return
    }
    #expect(outcome.willShrink == 3)
    #expect(outcome.alreadySmall == 8)
    #expect(outcome.savedBytes == 1_200_000)
    #expect(outcome.replaceCount == 3)
    // The page's own measurement is untouched.
    #expect(optimize.measurement == nil)

    // The same images in another order are the same measurement…
    let again = OptimizeSelectionKey(backendSlug: "r2", assetIDs: [1, 2], quality: optimize.quality)
    #expect(optimize.selectionRun(for: again) == .measured(outcome))
    // …another quality is not measured.
    optimize.quality = 70
    let other = OptimizeSelectionKey(backendSlug: "r2", assetIDs: [1, 2], quality: optimize.quality)
    #expect(optimize.selectionRun(for: other) == nil)
    #expect(optimize.selectionRun(for: key) == .measured(outcome))
  }

  @Test("Open in Reports brings a matching measurement along")
  func openInReportsAdoptsMeasurement() async throws {
    let ops = StubOperator()
    ops.measureResult = try Self.dryRun(images: 11, smaller: 3, notSmaller: 8)
    let optimize = Self.optimizeModel(ops)
    await optimize.loadBackends()
    let key = OptimizeSelectionKey(backendSlug: "r2", assetIDs: [1, 2], quality: optimize.quality)
    await optimize.measureSelection(key)
    optimize.openForSelection(key)
    #expect(optimize.assetIDs == [1, 2])
    #expect(optimize.measurement?.runID == 42)
    #expect(optimize.remainingCount == 3)
  }

  @Test("Replace uses the apply rules: one confirmation's cap, blocked while busy")
  func replaceRules() async throws {
    let ops = StubOperator()
    ops.measureResult = try Self.dryRun(images: 150, smaller: 140, notSmaller: 10)
    let lock = MigrationLock()
    let optimize = Self.optimizeModel(ops, lock: lock)
    let key = OptimizeSelectionKey(
      backendSlug: "r2", assetIDs: Array(1...150), quality: optimize.quality)
    await optimize.measureSelection(key)
    guard case let .measured(outcome)? = optimize.selectionRun(for: key) else {
      Issue.record("not measured")
      return
    }
    #expect(outcome.replaceCount == CatalogOptimize.maxPerConfirmation)
    #expect(OptimizeSelectionPopover.primaryTitle(.measured(outcome)) == "Replace 100")

    // Another migration holds the lock: nothing runs.
    lock.take(.externals)
    #expect(optimize.selectionBusyReason == MigrationLock.busyHelp)
    await optimize.replaceSelection(key)
    #expect(ops.appliedLimits.isEmpty)
    #expect(optimize.selectionRun(for: key) == .measured(outcome))
    lock.release(.externals)

    let candidates = (1...100).map {
      OptimizeSelectedImage(assetID: Int64($0), key: "\($0).jpg", sha256: "s\($0)", bytes: 1_000)
    }
    ops.planQueue = [
      OptimizeApplyPlan(
        fromRunID: 42, params: StubOperator.params, limit: 100, totalRemaining: 140,
        candidates: candidates),
      OptimizeApplyPlan(
        fromRunID: 42, params: StubOperator.params, limit: 100, totalRemaining: 40,
        candidates: Array(candidates.prefix(40))),
    ]
    ops.applyResult = OptimizeApplyResult(
      runID: 43,
      report: OptimizeApplyReport(
        fromRunID: 42, params: StubOperator.params, limit: 100, originalsDir: "/tmp/orig",
        optimized: 100, bytesBefore: 100_000, bytesAfter: 60_000, skipped: [:], failed: 0))
    await optimize.replaceSelection(key)
    #expect(ops.appliedLimits == [100])
    #expect(!lock.isBusy)
    let run = optimize.selectionRun(for: key)
    #expect(run == .replaced(optimized: 100, savedBytes: 40_000, remaining: 40, runID: 42))
    #expect(OptimizeSelectionPopover.primaryTitle(run) == "Replace next 40")
  }

  @Test("The popover's words for each state")
  func popoverWording() {
    let outcome = OptimizeSelectionOutcome(
      runID: 1, report: try! Self.dryRun(images: 11, smaller: 3, notSmaller: 8).report)
    let measured = OptimizeSelectionPopover.resultBox(run: .measured(outcome), busy: nil)
    #expect(measured?.title == "3 will shrink")
    #expect(measured?.saved?.hasPrefix("−") == true)
    #expect(measured?.detail == "8 are already small enough.")
    #expect(OptimizeSelectionPopover.primaryTitle(nil) == "Measure")
    #expect(OptimizeSelectionPopover.resultBox(run: nil, busy: nil) == nil)
    #expect(
      OptimizeSelectionPopover.resultBox(run: .measuring(completed: 2, total: 11), busy: nil)?.title
        == "Measuring 2 of 11…")
    #expect(OptimizeSelectionPopover.resultBox(run: nil, busy: "Busy.")?.title == "Busy.")
    #expect(OptimizeSelectionPopover.isWorking(.replacing(count: 3)))
  }

  @Test("New symbols resolve")
  func symbolsResolve() {
    for name in ["sparkles", "folder.fill", "cloud.fill", "chevron.right", ExternalsView.selectionSymbol] {
      #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
    }
  }

  // MARK: - Helpers

  private func withGallery(
    optimize: OptimizeModel?,
    _ body: (GalleryModel, DatabasePool) async throws -> Void
  ) async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      editor: EditableCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbnails", isDirectory: true),
        fetcher: { _ in throw URLError(.unsupportedURL) }),
      optimize: optimize)
    try await body(model, database)
  }

  /// Every seeded row becomes a GIF, which Optimize leaves alone.
  private func markGIF(_ database: DatabasePool) throws {
    try database.write { db in try db.execute(sql: "UPDATE asset SET mime = 'image/gif'") }
  }

  private func markJPEG(_ database: DatabasePool, indexes: [Int]) throws {
    try database.write { db in
      for index in indexes {
        try db.execute(
          sql: "UPDATE asset SET mime = 'image/jpeg' WHERE sha256 = ?",
          arguments: [String(format: "%064x", index + 1)])
      }
    }
  }
}
