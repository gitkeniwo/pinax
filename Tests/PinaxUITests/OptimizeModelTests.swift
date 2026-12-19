import CatalogCore
import Foundation
@testable import PinaxUI
import Testing

@Suite(.serialized) struct OptimizeModelTests {
  private final class StubOptimizeOperator: OptimizeOperating, @unchecked Sendable {
    var backends: [OptimizeBackendOption] = [
      OptimizeBackendOption(id: 1, slug: "pipeline", kindLabel: "R2"),
      OptimizeBackendOption(id: 2, slug: "archive", kindLabel: "S3"),
    ]
    var completionsByPrefix: [String: [OptimizePrefixCompletion]] = [
      "": [
        OptimizePrefixCompletion(prefix: "media/", count: 120),
        OptimizePrefixCompletion(prefix: "status/", count: 40),
      ],
      "media/": [
        OptimizePrefixCompletion(prefix: "media/2026/", count: 80),
        OptimizePrefixCompletion(prefix: "media/2025/", count: 40),
      ],
    ]
    var summaryByScope: [String: OptimizeSelectionSummary] = [:]
    var measureResult: OptimizeDryRunResult?
    var lastMeasurePrefix: String?
    var lastMeasureAssetIDs: [Int64]?
    var lastMeasureSample: Int?
    var lastMeasureOptions: CompressionOptions?
    var measureDetails = OptimizeMeasurementDetails(selected: [], measured: [])
    var loadDetailsCalls = 0
    var planQueue: [OptimizeApplyPlan] = []
    var applyResult: OptimizeApplyResult?
    var committedEvents: [ObjectCommittedEvent] = []
    var recoveryReport = OptimizeRecoveryReport(
      runsChecked: 0, committed: 0, alreadyUpdated: 0, notApplied: 0,
      objectChanged: [], deferred: [])
    var lockBusyDuringApply: Bool?

    func availableBackends() async throws -> [OptimizeBackendOption] { backends }

    func prefixCompletions(backendID: Int64, prefix: String) async throws -> [OptimizePrefixCompletion] {
      completionsByPrefix[prefix] ?? []
    }

    func selectionSummary(
      backendSlug: String,
      prefix: String,
      assetIDs: [Int64]
    ) async throws -> OptimizeSelectionSummary? {
      if !assetIDs.isEmpty {
        return summaryByScope["ids:\(assetIDs.count)"] ?? summaryByScope[backendSlug]
      }
      return summaryByScope["\(backendSlug):\(prefix)"] ?? summaryByScope[backendSlug]
    }

    func measure(
      backendSlug: String,
      prefix: String,
      assetIDs: [Int64],
      options: CompressionOptions,
      sample: Int?,
      isCancelled: @escaping @Sendable () -> Bool,
      progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
    ) async throws -> OptimizeDryRunResult {
      lastMeasurePrefix = prefix
      lastMeasureAssetIDs = assetIDs
      lastMeasureSample = sample
      lastMeasureOptions = options
      progress(0, 5)
      progress(2, 5)
      progress(5, 5)
      if isCancelled() { throw CancellationError() }
      return measureResult!
    }

    func loadMeasurementDetails(runID: Int64) async throws -> OptimizeMeasurementDetails {
      loadDetailsCalls += 1
      return measureDetails
    }

    func planApply(fromRunID: Int64, limit: Int) async throws -> OptimizeApplyPlan {
      if !planQueue.isEmpty {
        return planQueue.removeFirst()
      }
      let params = OptimizeRunParams(
        backend: "pipeline", prefix: "media/", names: [], options: .default, sample: 50, seed: 1)
      return OptimizeApplyPlan(
        fromRunID: fromRunID, params: params, limit: limit, totalRemaining: 0, candidates: [])
    }

    func apply(
      fromRunID: Int64,
      originalsDir: URL,
      limit: Int,
      isCancelled: @escaping @Sendable () -> Bool,
      progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void,
      onCommitted: @escaping @Sendable (_ event: ObjectCommittedEvent) -> Void
    ) async throws -> OptimizeApplyResult {
      progress(0, committedEvents.count)
      for (idx, ev) in committedEvents.enumerated() {
        onCommitted(ev)
        progress(idx + 1, committedEvents.count)
      }
      return applyResult!
    }

    func resumePending() async throws -> OptimizeRecoveryReport {
      recoveryReport
    }
  }

  private static func makeIsolatedDefaults() -> UserDefaults {
    let suite = "pinax.test.optimize.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  private static func makeDryRunResult(
    backend: String = "pipeline",
    prefix: String = "media/",
    assetIDs: [Int64] = [],
    options: CompressionOptions = .default,
    totalImages: Int = 137,
    totalBytes: Int64 = 137_000_000
  ) throws -> OptimizeDryRunResult {
    let params = OptimizeRunParams(
      backend: backend, prefix: prefix, names: [], assetIDs: assetIDs, options: options,
      sample: 50, seed: 1)
    let json = """
      {
        "params": \(String(decoding: try JSONEncoder().encode(params), as: UTF8.self)),
        "seed": 1,
        "selection": {"images": \(totalImages), "bytes": \(totalBytes)},
        "sampled": 50,
        "savings": {"measured": 50, "bytes_before": 50000000, "bytes_after": 12000000},
        "outcomes": {"smaller": 41, "not_smaller": 7, "format_would_change": 2},
        "png": {"images": 12, "bytes": 4000000},
        "other": {"images": 0, "bytes": 0},
        "by_name": [],
        "by_folder": []
      }
      """
    let report = try JSONDecoder().decode(OptimizeReport.self, from: Data(json.utf8))
    return OptimizeDryRunResult(runID: 10, report: report)
  }

  @Test @MainActor func stateFlowPrefixPersistenceAndButtonCounts() async throws {
    let ops = StubOptimizeOperator()
    ops.measureResult = try Self.makeDryRunResult(totalImages: 137)
    let params = ops.measureResult!.report.params

    let firstBatch = (1...100).map {
      OptimizeSelectedImage(assetID: Int64($0), key: "media/\($0).jpg", sha256: "s\($0)", bytes: 1_000_000)
    }
    let secondBatch = (101...137).map {
      OptimizeSelectedImage(assetID: Int64($0), key: "media/\($0).jpg", sha256: "s\($0)", bytes: 1_000_000)
    }
    ops.planQueue = [
      OptimizeApplyPlan(fromRunID: 10, params: params, limit: 100, totalRemaining: 137, candidates: firstBatch),
      OptimizeApplyPlan(fromRunID: 10, params: params, limit: 100, totalRemaining: 37, candidates: secondBatch),
      OptimizeApplyPlan(fromRunID: 10, params: params, limit: 100, totalRemaining: 37, candidates: secondBatch),
      OptimizeApplyPlan(fromRunID: 10, params: params, limit: 100, totalRemaining: 0, candidates: []),
    ]
    ops.committedEvents = [
      ObjectCommittedEvent(
        assetID: 1, key: "media/1.jpg", sha256Before: "old-sha-1", sha256After: "new-sha-1",
        bytesBefore: 1_000_000, bytesAfter: 250_000),
      ObjectCommittedEvent(
        assetID: 2, key: "media/2.jpg", sha256Before: "old-sha-2", sha256After: "new-sha-2",
        bytesBefore: 1_000_000, bytesAfter: 250_000),
    ]
    ops.applyResult = OptimizeApplyResult(
      runID: 11,
      report: OptimizeApplyReport(
        fromRunID: 10, params: params, limit: 100, originalsDir: "/tmp/orig",
        optimized: 91, bytesBefore: 112_000_000, bytesAfter: 25_600_000,
        skipped: [OptimizeApplySkipReason.changedInBucket.rawValue: 6, OptimizeApplySkipReason.notSmaller.rawValue: 2],
        failed: 1))

    let defaults = Self.makeIsolatedDefaults()
    let lock = MigrationLock()
    let activity = ActivityCenter()
    var forgottenSHAs: [String] = []
    let fakeFolder = URL(fileURLWithPath: "/tmp/pinax-originals-fake", isDirectory: true)
    let bookmarkStore = OptimizeOriginalsBookmarkStore(
      createBookmark: { url in Data(url.path.utf8) },
      resolveBookmark: { data in (URL(fileURLWithPath: String(decoding: data, as: UTF8.self)), false) },
      folderExists: { _ in true }
    )

    let model = OptimizeModel(
      operator: ops,
      migrationLock: lock,
      activityCenter: activity,
      defaults: defaults,
      bookmarkStore: bookmarkStore,
      chooseOriginalsFolder: { fakeFolder },
      onCommittedSHA: { sha in forgottenSHAs.append(sha) }
    )

    await model.loadBackends()
    #expect(model.selectedBackendSlug == "pipeline")

    // Prefix completion & persistence
    await model.loadPrefixCompletions()
    #expect(model.completions.map(\.prefix) == ["media/", "status/"])
    model.applyCompletion(model.completions[0])
    #expect(model.prefix == "media/")
    await model.loadPrefixCompletions()
    #expect(model.completions.map(\.prefix) == ["media/2026/", "media/2025/"])

    // Measure
    await model.measure()
    #expect(model.measurement?.runID == 10)
    #expect(model.optimizeButtonTitle == "Optimize 100 Images…")
    let skipped = OptimizeModel.skippedSummaryItems(from: model.measurement!.report)
    #expect(skipped.map(\.label) == ["not smaller", "format would change"])
    #expect(skipped.map(\.count) == [7, 2])

    // Open confirm sheet without originals folder -> disabled
    await model.openConfirmSheet()
    #expect(model.confirmPlan != nil)
    #expect(!model.canConfirmOptimize)

    // Choose originals folder -> enabled
    model.chooseOriginals()
    #expect(model.originalsFolderURL == fakeFolder)
    #expect(model.canConfirmOptimize)

    // Lock busy -> disabled
    lock.take(.externals)
    #expect(!model.canConfirmOptimize)
    lock.release(.externals)
    #expect(model.canConfirmOptimize)

    // Apply
    await model.confirmOptimize()
    #expect(!lock.isBusy)
    #expect(model.lastApply?.result.runID == 11)
    #expect(model.optimizeButtonTitle == "Optimize next 37 Images…")
    // Cache forget called for every committed old sha
    #expect(forgottenSHAs == ["old-sha-1", "old-sha-2"])
    // Activity warnings link is Show Log (optimize exception)
    #expect(activity.currentSource == .optimize)
    #expect(activity.current?.phase == .warnings)
    #expect(activity.currentShownLink == .showLog)

    // Second apply leaves 0 remaining -> button hidden
    await model.openConfirmSheet()
    await model.confirmOptimize()
    #expect(model.remainingCount == 0)
    #expect(model.optimizeButtonTitle == nil)

    // Switching backend remembers prefix per backend and clears measurement
    model.selectedBackendSlug = "archive"
    #expect(model.measurement == nil)
    #expect(model.prefix == "")
    model.selectedBackendSlug = "pipeline"
    #expect(model.prefix == "media/")
  }

  @Test @MainActor func brokenBookmarkCountsAsUnchosenOriginalsFolder() throws {
    let defaults = Self.makeIsolatedDefaults()
    defaults.set(Data("corrupt-bookmark".utf8), forKey: "pinax.optimize.originalsBookmark")
    let store = OptimizeOriginalsBookmarkStore(
      createBookmark: { _ in Data() },
      resolveBookmark: { _ in throw CocoaError(.fileReadCorruptFile) },
      folderExists: { _ in true }
    )
    let model = OptimizeModel(
      operator: StubOptimizeOperator(),
      defaults: defaults,
      bookmarkStore: store
    )
    #expect(model.originalsFolderURL == nil)
    #expect(model.originalsDisplayPath == "Not chosen")
    #expect(!model.canConfirmOptimize)
  }

  @Test @MainActor func reportGroupingUnsampledGreyEstimateAndAllImagesOrdering() async throws {
    let ops = StubOptimizeOperator()
    ops.measureResult = try Self.makeDryRunResult(totalImages: 250, totalBytes: 250_000_000)

    var selected: [OptimizeSelectedImage] = []
    var measured: [ObjectMeasuredEvent] = []
    // 25 distinct filenames & folders, only first 5 sampled.
    for i in 1...250 {
      let group = (i % 25) + 1
      let key = "top/f\(String(format: "%02d", group))/name\(group).jpg"
      let bytes = Int64(100_000 + i * 1000)
      selected.append(OptimizeSelectedImage(assetID: Int64(i), key: key, sha256: "sha\(i)", bytes: bytes))
      if i <= 3 {
        // Smaller, with distinct savings so we can verify descending saved bytes order.
        let saved = Int64(i * 40_000)
        measured.append(
          ObjectMeasuredEvent(
            assetID: Int64(i), key: key, outcome: .smaller,
            bytesBefore: bytes, bytesAfter: bytes - saved))
      } else if i == 4 {
        measured.append(
          ObjectMeasuredEvent(
            assetID: Int64(i), key: key, outcome: .notSmaller, bytesBefore: bytes))
      } else if i == 5 {
        measured.append(
          ObjectMeasuredEvent(
            assetID: Int64(i), key: key, outcome: .formatWouldChange, bytesBefore: bytes))
      }
    }
    ops.measureDetails = OptimizeMeasurementDetails(selected: selected, measured: measured)

    let model = OptimizeModel(operator: ops, defaults: Self.makeIsolatedDefaults())
    await model.loadBackends()
    await model.measure()

    let byName = model.reportGroups(byFolder: false)
    #expect(byName.totalGroups == 25)
    #expect(byName.rows.count == 21) // 20 + Other
    #expect(byName.rows.last?.mergedNames == 5)
    let displayByName = model.reportDisplayRows(byFolder: false)
    #expect(displayByName.rows.last?.label == "Other · 5 names")

    let byFolder = model.reportGroups(byFolder: true)
    #expect(byFolder.totalGroups == 25)
    #expect(byFolder.rows.count == 21)
    #expect(byFolder.rows.last?.mergedNames == 5)
    let displayByFolder = model.reportDisplayRows(byFolder: true)
    #expect(displayByFolder.rows.last?.label == "Other · 5 folders")

    // Unsampled group uses overall rate (grey estimate)
    let unsampledRow = try #require(byName.rows.first { $0.sampled == 0 && $0.mergedNames == nil })
    let est = OptimizeReport.estimatedSavings(
      for: unsampledRow, overallSavedRatio: model.measurement?.report.savings.savedRatio)
    #expect(est.usesOverallRate == true)
    #expect(est.bytes > 0)

    // All Images starts collapsed & empty, lazily populates capped at 200 on expand
    #expect(!model.isAllImagesExpanded)
    #expect(model.allImagesRows.isEmpty)
    model.isAllImagesExpanded = true
    #expect(model.allImagesRows.count == 200)

    // First 3 rows are the smaller ones sorted by saved bytes descending (id 3, 2, 1)
    #expect(model.allImagesRows[0].id == 3)
    #expect(model.allImagesRows[1].id == 2)
    #expect(model.allImagesRows[2].id == 1)
    // Next 2 rows are the skipped ones sorted by original bytes descending (id 5, 4)
    #expect(model.allImagesRows[3].id == 5)
    #expect(model.allImagesRows[4].id == 4)
    // Remaining are unmeasured sorted by original bytes descending (id 250, 249, …)
    #expect(model.allImagesRows[5].id == 250)
    #expect(model.allImagesRows[6].id == 249)
  }

  @Test @MainActor func startupRecoveryReportsWarningsToActivityCenter() async {
    let ops = StubOptimizeOperator()
    ops.recoveryReport = OptimizeRecoveryReport(
      runsChecked: 1, committed: 2, alreadyUpdated: 0, notApplied: 1,
      objectChanged: [], deferred: [])
    let activity = ActivityCenter()
    let model = OptimizeModel(
      operator: ops, activityCenter: activity, defaults: Self.makeIsolatedDefaults())

    let report = await model.runStartupRecovery()
    #expect(report?.resolvedCount == 3)
    #expect(activity.currentSource == .optimize)
    #expect(activity.current?.phase == .warnings)
    #expect(activity.currentShownLink == .showLog)
  }

  @Test @MainActor func qualityClearsMeasurementPersistsAndFormatsConditionLine() async throws {
    let ops = StubOptimizeOperator()
    ops.measureResult = try Self.makeDryRunResult(options: CompressionOptions(quality: 30))
    let defaults = Self.makeIsolatedDefaults()

    let model = OptimizeModel(operator: ops, defaults: defaults)
    #expect(model.quality == .default)
    await model.loadBackends()
    await model.measure()
    #expect(ops.lastMeasureOptions?.quality == 30)
    #expect(model.measurement != nil)

    // Changing quality clears the current measurement and persists to defaults
    model.quality = 64
    #expect(model.measurement == nil)
    #expect(defaults.integer(forKey: "pinax.optimize.compression") == 64)

    // Subsequent measure forwards the selected quality
    ops.measureResult = try Self.makeDryRunResult(options: CompressionOptions(quality: 64))
    await model.measure()
    #expect(ops.lastMeasureOptions?.quality == 64)

    // Restores persisted quality in a new model instance
    let restored = OptimizeModel(operator: ops, defaults: defaults)
    #expect(restored.quality == 64)

    // Out-of-range stored value falls back to default (30%)
    let badDefaults = Self.makeIsolatedDefaults()
    badDefaults.set(2, forKey: "pinax.optimize.compression")
    let fallback = OptimizeModel(operator: ops, defaults: badDefaults)
    #expect(fallback.quality == .default)

    // Legacy stored quality migrates once via CompressionQuality.fromLegacyQuality
    let legacyDefaults = Self.makeIsolatedDefaults()
    legacyDefaults.set(85, forKey: "pinax.optimize.quality")
    let migrated = OptimizeModel(operator: ops, defaults: legacyDefaults)
    #expect(migrated.quality == 30)
    #expect(legacyDefaults.integer(forKey: "pinax.optimize.compression") == 30)
  }

  @Test @MainActor func measureExcludesNotSmallerFromRemainingCountAndButtonTitle() async throws {
    let ops = StubOptimizeOperator()
    let params = OptimizeRunParams(
      backend: "pipeline", prefix: "media/", names: [], options: .default, sample: 50, seed: 1)
    let encodedParams = String(decoding: try JSONEncoder().encode(params), as: UTF8.self)

    // 24 selected/measured with 21 not_smaller -> remainingCount 3, button "Optimize 3 Images…".
    let partialJSON = """
      {
        "params": \(encodedParams),
        "seed": 1,
        "selection": {"images": 24, "bytes": 24000000},
        "sampled": 24,
        "savings": {"measured": 24, "bytes_before": 24000000, "bytes_after": 21700000},
        "outcomes": {"smaller": 3, "not_smaller": 21},
        "png": {"images": 0, "bytes": 0},
        "other": {"images": 0, "bytes": 0},
        "by_name": [],
        "by_folder": []
      }
      """
    ops.measureResult = OptimizeDryRunResult(
      runID: 10, report: try JSONDecoder().decode(OptimizeReport.self, from: Data(partialJSON.utf8)))
    let model = OptimizeModel(operator: ops, defaults: Self.makeIsolatedDefaults())
    await model.loadBackends()
    await model.measure()
    #expect(model.remainingCount == 3)
    #expect(model.optimizeButtonTitle == "Optimize 3 Images…")
    #expect(model.statusBarText == "24 images · 3 will shrink · saves about \(PinaxFormat.fileSize(2_300_000))")

    // All 24 not_smaller -> remainingCount 0, optimizeButtonTitle nil.
    let noneSmallerJSON = """
      {
        "params": \(encodedParams),
        "seed": 1,
        "selection": {"images": 24, "bytes": 24000000},
        "sampled": 24,
        "savings": {"measured": 24, "bytes_before": 24000000, "bytes_after": 24000000},
        "outcomes": {"not_smaller": 24},
        "png": {"images": 0, "bytes": 0},
        "other": {"images": 0, "bytes": 0},
        "by_name": [],
        "by_folder": []
      }
      """
    ops.measureResult = OptimizeDryRunResult(
      runID: 11,
      report: try JSONDecoder().decode(OptimizeReport.self, from: Data(noneSmallerJSON.utf8)))
    await model.measure()
    #expect(model.remainingCount == 0)
    #expect(model.optimizeButtonTitle == nil)
    #expect(model.statusBarText == "24 images · none will shrink")
  }

  @Test @MainActor func assetIDScopeMeasureAndReset() async throws {
    let ops = StubOptimizeOperator()
    ops.summaryByScope["pipeline:media/"] = OptimizeSelectionSummary(
      jpegCount: 31, jpegBytes: 18_400_000, pngCount: 8)
    ops.summaryByScope["ids:2"] = OptimizeSelectionSummary(
      jpegCount: 2, jpegBytes: 3_000_000, pngCount: 0)
    ops.measureResult = try Self.makeDryRunResult(
      backend: "pipeline", prefix: "", assetIDs: [10, 20], totalImages: 2, totalBytes: 3_000_000)

    let model = OptimizeModel(operator: ops, defaults: Self.makeIsolatedDefaults())
    await model.loadBackends()
    model.openFromStorage(backendSlug: "pipeline", prefix: "media")
    await model.refreshSelectionSummary()
    #expect(model.prefix == "media/")
    #expect(model.sourceHint == "Filled in from Storage · pipeline · media.")
    #expect(model.idleMeasureButtonTitle == "Measure 39 Images")
    #expect(model.idleMeasurePrompt == "Measures every image first. Nothing changes until you confirm.")

    // Quality change resets measurement but preserves Storage source hint until prefix/backend changes
    await model.measure()
    #expect(model.measurement != nil)
    model.quality = 75
    #expect(model.measurement == nil)
    #expect(model.sourceHint == "Filled in from Storage · pipeline · media.")

    // Prefix edit clears source hint and measurement
    model.prefix = "other/"
    #expect(model.sourceHint == nil)

    // Scoped to explicit asset IDs -> clears prefix from measure call and uses sample nil
    ops.measureResult = try Self.makeDryRunResult(
      backend: "pipeline", prefix: "", assetIDs: [10, 20],
      options: CompressionOptions(quality: 75), totalImages: 2, totalBytes: 3_000_000)
    model.openForSelection(backendSlug: "pipeline", assetIDs: [10, 20], sourceHint: "Selected in Gallery")
    await model.refreshSelectionSummary()
    #expect(model.assetIDs == [10, 20])
    #expect(model.effectivePrefix == "")
    #expect(model.idleMeasureButtonTitle == "Measure 2 Images")

    await model.measure()
    #expect(ops.lastMeasurePrefix == "")
    #expect(ops.lastMeasureAssetIDs == [10, 20])
    #expect(ops.lastMeasureSample == nil)
    #expect(
      model.headerLine == "pipeline · 2 selected · 2 JPEG · \(PinaxFormat.fileSize(3_000_000))")
    #expect(model.measuredPrompt == "Measured just now.")

    // Clearing asset selection returns to Prefix scope and resets measurement
    model.clearAssetSelection()
    #expect(model.assetIDs.isEmpty)
    #expect(model.measurement == nil)
  }

  @Test @MainActor func pageKeepsOneLayoutBeforeAndAfterMeasuring() async throws {
    let ops = StubOptimizeOperator()
    let selected = [
      OptimizeSelectedImage(assetID: 1, key: "202512/a.jpeg", sha256: "s1", bytes: 1_800_000),
      OptimizeSelectedImage(assetID: 2, key: "202512/shot.png", sha256: "s2", bytes: 1_200_000),
      OptimizeSelectedImage(assetID: 3, key: "202512/photo.png", sha256: "s3", bytes: 420_000),
      OptimizeSelectedImage(assetID: 4, key: "202512/b.jpeg", sha256: "s4", bytes: 1_300_000),
    ]
    ops.summaryByScope["pipeline:202512/"] = OptimizeSelectionSummary(
      jpegCount: 2, jpegBytes: 3_100_000, pngCount: 2, pngBytes: 1_620_000, otherCount: 3,
      notIncluded: [
        "gif": OptimizeTotals(images: 2, bytes: 90_000), "webp": OptimizeTotals(images: 1, bytes: 40_000),
      ],
      selected: selected)
    let defaults = Self.makeIsolatedDefaults()
    let model = OptimizeModel(operator: ops, defaults: defaults, now: { Date() })
    await model.loadBackends()
    model.prefix = "202512/"
    await model.refreshSelectionSummary()

    // Before measuring: the selection, dashes and "not measured".
    let total = PinaxFormat.fileSize(4_720_000)
    #expect(model.headerLine == "pipeline · 202512/ · 2 JPEG · 2 PNG · \(total)")
    #expect(model.statusBarText == "2 JPEG · 2 PNG · \(total)")
    #expect(model.idleMeasureButtonTitle == "Measure 4 Images")
    #expect(model.measuredPrompt == nil)
    let before = try #require(model.summaryTable)
    #expect(before.rows.map(\.label) == ["JPEG", "PNG", "All"])
    #expect(before.rows.map(\.selectedText) == [
      "2 · \(PinaxFormat.fileSize(3_100_000))", "2 · \(PinaxFormat.fileSize(1_620_000))", "4 · \(total)",
    ])
    #expect(before.rows.allSatisfy {
      $0.measuredText == "—" && $0.willShrinkText == "—" && $0.estimateText == "—" && $0.savedPercent == nil
    })
    #expect(before.leftAloneText == "—")
    #expect(before.notIncludedText == "2 GIF · 1 WebP")
    let pending = model.reportDisplayRows(byFolder: false)
    #expect(pending.totalGroups == 4)
    #expect(pending.rows.map(\.label) == ["a.jpeg", "b.jpeg", "shot.png", "photo.png"])
    #expect(pending.rows.allSatisfy {
      $0.isPending && $0.measuredText == "not measured" && $0.estSavingsText == "—" && $0.sampledText == "—"
    })
    #expect(model.reportDisplayRows(byFolder: true).rows.map(\.label) == ["202512/"])

    // After: per-format numbers, left-alone reasons, rows by savings.
    let params = OptimizeRunParams(
      backend: "pipeline", prefix: "202512/", names: [], options: .default, sample: 50, seed: 1)
    let part = { (images: Int, bytes: Int64, after: Int64, outcomes: String) in
      """
      {"selection": {"images": \(images), "bytes": \(bytes)}, "sampled": \(images),
       "savings": {"measured": \(images), "bytes_before": \(bytes), "bytes_after": \(after)},
       "outcomes": \(outcomes)}
      """
    }
    let json = """
      {
        "params": \(String(decoding: try JSONEncoder().encode(params), as: UTF8.self)),
        "seed": 1,
        "selection": {"images": 4, "bytes": 4720000},
        "sampled": 4,
        "savings": {"measured": 4, "bytes_before": 4720000, "bytes_after": 4110000},
        "outcomes": {"smaller": 2, "not_smaller": 1, "too_many_colors": 1},
        "png": {"images": 0, "bytes": 0},
        "other": {"images": 3, "bytes": 130000},
        "formats": {
          "jpeg": \(part(2, 3_100_000, 2_900_000, #"{"smaller": 1, "not_smaller": 1}"#)),
          "png": \(part(2, 1_620_000, 1_210_000, #"{"smaller": 1, "too_many_colors": 1}"#))
        },
        "not_included": {"gif": {"images": 2, "bytes": 90000}, "webp": {"images": 1, "bytes": 40000}},
        "by_name": [],
        "by_folder": []
      }
      """
    ops.measureResult = OptimizeDryRunResult(
      runID: 12, report: try JSONDecoder().decode(OptimizeReport.self, from: Data(json.utf8)))
    ops.measureDetails = OptimizeMeasurementDetails(
      selected: selected,
      measured: [
        ObjectMeasuredEvent(
          assetID: 1, key: "202512/a.jpeg", outcome: .smaller, bytesBefore: 1_800_000,
          bytesAfter: 1_600_000),
        ObjectMeasuredEvent(
          assetID: 2, key: "202512/shot.png", outcome: .smaller, bytesBefore: 1_200_000,
          bytesAfter: 790_000),
        ObjectMeasuredEvent(
          assetID: 3, key: "202512/photo.png", outcome: .tooManyColors, bytesBefore: 420_000),
        ObjectMeasuredEvent(
          assetID: 4, key: "202512/b.jpeg", outcome: .notSmaller, bytesBefore: 1_300_000,
          bytesAfter: 1_290_000),
      ])
    await model.measure()

    #expect(model.headerLine == "pipeline · 202512/ · 2 JPEG · 2 PNG · \(total)")
    #expect(model.measuredPrompt == "Measured just now.")
    #expect(model.remainingCount == 2)
    #expect(model.optimizeButtonTitle == "Optimize 2 Images…")
    #expect(
      model.statusBarText == "4 images · 2 will shrink · saves about \(PinaxFormat.fileSize(610_000))")
    let after = try #require(model.summaryTable)
    #expect(after.rows.map(\.label) == ["JPEG", "PNG", "All"])
    #expect(after.rows.map(\.selectedText) == before.rows.map(\.selectedText))
    #expect(after.rows.map(\.measuredText) == ["2 of 2", "2 of 2", "4 of 4"])
    #expect(after.rows.map(\.willShrinkText) == ["1", "1", "2"])
    #expect(
      after.rows[1].estimateText
        == "\(PinaxFormat.fileSize(1_620_000)) → about \(PinaxFormat.fileSize(1_210_000))")
    #expect(after.rows.map(\.savedPercent) == [6, 25, 13])
    #expect(after.leftAloneText == "1 not smaller · 1 too many colors")
    #expect(after.notIncludedText == "2 GIF · 1 WebP")

    let rows = model.reportDisplayRows(byFolder: false).rows
    #expect(rows.map(\.label) == ["shot.png", "a.jpeg", "b.jpeg", "photo.png"])
    #expect(rows.allSatisfy { !$0.isPending })
    let photo = try #require(rows.first { $0.label == "photo.png" })
    #expect(photo.isDimmed && photo.measuredText == "too many colors" && photo.estSavingsText == "—")
    let notSmaller = try #require(rows.first { $0.label == "b.jpeg" })
    #expect(notSmaller.isDimmed && notSmaller.measuredText == "not smaller")
    #expect(rows.first?.measuredText == "\(PinaxFormat.fileSize(1_200_000)) → \(PinaxFormat.fileSize(790_000))")
  }

  @Test("Format names read as the app writes them; nothing left out reads None")
  @MainActor func notIncludedText() {
    #expect(OptimizeModel.notIncludedText([:]) == "None")
    #expect(
      OptimizeModel.notIncludedText([
        "avif": OptimizeTotals(images: 1, bytes: 1), "webp": OptimizeTotals(images: 1, bytes: 1),
        "gif": OptimizeTotals(images: 3, bytes: 1), "png": OptimizeTotals(images: 0, bytes: 0),
      ]) == "3 GIF · 1 AVIF · 1 WebP")
    #expect(
      OptimizeModel.countsText(jpeg: OptimizeTotals(), png: OptimizeTotals(images: 9, bytes: 4_200_000))
        == "9 PNG · \(PinaxFormat.fileSize(4_200_000))")
    #expect(OptimizeModel.countsText(jpeg: OptimizeTotals(), png: OptimizeTotals()) == "0 images")
  }

  @Test @MainActor func lazyEachImageFetchWhenDetailsAbsent() async throws {
    let ops = StubOptimizeOperator()
    ops.measureResult = try Self.makeDryRunResult(totalImages: 2, totalBytes: 2_000_000)
    ops.measureDetails = OptimizeMeasurementDetails(
      selected: [
        OptimizeSelectedImage(assetID: 1, key: "a.jpg", sha256: "s1", bytes: 1_000_000),
        OptimizeSelectedImage(assetID: 2, key: "b.jpg", sha256: "s2", bytes: 1_000_000),
      ],
      measured: [
        ObjectMeasuredEvent(
          assetID: 1, key: "a.jpg", outcome: .smaller, bytesBefore: 1_000_000, bytesAfter: 400_000),
        ObjectMeasuredEvent(assetID: 2, key: "b.jpg", outcome: .notSmaller, bytesBefore: 1_000_000),
      ])

    let model = OptimizeModel(operator: ops, defaults: Self.makeIsolatedDefaults())
    await model.loadBackends()
    await model.measure()
    #expect(ops.loadDetailsCalls == 1)
    #expect(!model.isAllImagesExpanded)
    #expect(model.allImagesRows.isEmpty)

    // Opening Each Image lazily builds per-image rows without issuing an extra query if cached.
    model.isAllImagesExpanded = true
    #expect(model.allImagesRows.count == 2)
    #expect(ops.loadDetailsCalls == 1)
  }

  @Test @MainActor func notSmallerRowsAreDimmedWithEmDashAndSortPinnedOtherLast() async throws {
    let ops = StubOptimizeOperator()
    let params = OptimizeRunParams(
      backend: "pipeline", prefix: "202511/", names: [], options: .default, sample: 50, seed: 1)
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
    ops.measureResult = OptimizeDryRunResult(
      runID: 20, report: try JSONDecoder().decode(OptimizeReport.self, from: Data(reportJSON.utf8)))

    var selected: [OptimizeSelectedImage] = []
    var measured: [ObjectMeasuredEvent] = []
    for i in 1...24 {
      let key = String(format: "202511/img-%02d.jpg", i)
      let before = Int64(2_000_000 - i * 40_000)
      selected.append(OptimizeSelectedImage(assetID: Int64(i), key: key, sha256: "s\(i)", bytes: before))
      if i <= 3 {
        let saved = Int64((4 - i) * 300_000)
        measured.append(
          ObjectMeasuredEvent(
            assetID: Int64(i), key: key, outcome: .smaller,
            bytesBefore: before, bytesAfter: before - saved))
      } else {
        measured.append(
          ObjectMeasuredEvent(
            assetID: Int64(i), key: key, outcome: .notSmaller, bytesBefore: before))
      }
    }
    ops.measureDetails = OptimizeMeasurementDetails(selected: selected, measured: measured)

    let model = OptimizeModel(operator: ops, defaults: Self.makeIsolatedDefaults())
    await model.loadBackends()
    await model.measure()

    let desc = model.reportDisplayRows(byFolder: false, sortOrder: .descending)
    #expect(desc.totalGroups == 24)
    #expect(desc.rows.count == 21) // 20 names + Other
    #expect(desc.rows[0].label == "img-01.jpg")
    #expect(!desc.rows[0].isNotSmaller && !desc.rows[0].isDimmed)
    #expect(desc.rows[3].label == "img-04.jpg")
    #expect(desc.rows[3].isNotSmaller && desc.rows[3].isDimmed)
    #expect(desc.rows[3].measuredText == "not smaller")
    #expect(desc.rows[3].estSavingsText == "—")
    let otherRow = try #require(desc.rows.last)
    #expect(otherRow.isOther)
    #expect(otherRow.label == "Other · 4 names")
    #expect(otherRow.measuredText == "not smaller")
    #expect(otherRow.estSavingsText == "—")

    // Ascending order keeps Other pinned last while reversing savings order
    let asc = model.reportDisplayRows(byFolder: false, sortOrder: .ascending)
    #expect(asc.rows.last?.label == "Other · 4 names")
    #expect(asc.rows[0].isNotSmaller)
    let firstShrunkIndex = try #require(asc.rows.firstIndex { !$0.isNotSmaller && !$0.isOther })
    #expect(asc.rows[firstShrunkIndex].label == "img-03.jpg")
  }
}
