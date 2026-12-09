import AppKit
import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import SwiftUI
import Testing

@MainActor
@Suite(.serialized) struct InspectorOptimizeTests {
  // MARK: - Fixtures

  private static let r2 = Backend(
    id: 1, slug: "r2", kind: "s3", endpoint: "https://storage.example.com", bucket: "images",
    urlPrefix: "https://img.example.com", keychainRef: "backend.r2",
    createdAt: "2026-08-01T00:00:00Z", updatedAt: "2026-08-01T00:00:00Z")

  private static func item(
    _ id: Int64 = 7, mime: String = "image/jpeg", state: String = "active", kind: String = "s3"
  ) -> CatalogAssetItem {
    let backend = Backend(
      id: 1, slug: "r2", kind: kind, endpoint: "https://storage.example.com", bucket: "images",
      urlPrefix: "https://img.example.com", keychainRef: "backend.r2",
      createdAt: "2026-08-01T00:00:00Z", updatedAt: "2026-08-01T00:00:00Z")
    let asset = Asset(
      id: id, sha256: String(format: "%064x", id), backendID: 1, key: "202512/IMG_4099.jpeg",
      byteSize: 682_000, mime: mime, state: state, uploadedAt: "2026-08-20T12:00:00Z",
      createdAt: "2026-08-20T12:00:00Z", updatedAt: "2026-08-20T12:00:00Z")
    return CatalogAssetItem(asset: asset, backend: backend)
  }

  /// Opens when the test says so; holds a stubbed run in progress.
  private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        lock.lock()
        if isOpen {
          lock.unlock()
          continuation.resume()
        } else {
          self.continuation = continuation
          lock.unlock()
        }
      }
    }

    func open() {
      lock.lock()
      isOpen = true
      let waiting = continuation
      continuation = nil
      lock.unlock()
      waiting?.resume()
    }
  }

  private final class StubOperator: OptimizeOperating, @unchecked Sendable {
    var measureResult: OptimizeDryRunResult?
    var measuredEvent: ObjectMeasuredEvent?
    var measureGate: Gate?
    var applyGate: Gate?
    var applyProgress: (Int, Int)?
    var plan: OptimizeApplyPlan?
    var applyResult: OptimizeApplyResult?
    var committed: ObjectCommittedEvent?
    var running: OptimizeActiveRun?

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
      await measureGate?.wait()
      return measureResult!
    }

    func loadMeasurementDetails(runID: Int64) async throws -> OptimizeMeasurementDetails {
      OptimizeMeasurementDetails(selected: [], measured: measuredEvent.map { [$0] } ?? [])
    }

    func planApply(fromRunID: Int64, limit: Int) async throws -> OptimizeApplyPlan {
      let empty = OptimizeApplyPlan(
        fromRunID: fromRunID, params: Self.params, limit: limit, totalRemaining: 0, candidates: [])
      guard let plan else { return empty }
      self.plan = nil
      return plan
    }

    func apply(
      fromRunID: Int64, originalsDir: URL, limit: Int,
      isCancelled: @escaping @Sendable () -> Bool,
      progress: @escaping @Sendable (Int, Int) -> Void,
      onCommitted: @escaping @Sendable (ObjectCommittedEvent) -> Void
    ) async throws -> OptimizeApplyResult {
      if let applyProgress { progress(applyProgress.0, applyProgress.1) }
      await applyGate?.wait()
      if let committed { onCommitted(committed) }
      return applyResult!
    }

    func resumePending() async throws -> OptimizeRecoveryReport {
      OptimizeRecoveryReport(
        runsChecked: 0, committed: 0, alreadyUpdated: 0, notApplied: 0, objectChanged: [],
        deferred: [])
    }

    func activeRun() async -> OptimizeActiveRun? { running }

    static let params = OptimizeRunParams(
      backend: "r2", prefix: "", names: [], assetIDs: [7], options: .default, sample: nil,
      seed: 1)
  }

  private static func dryRun(smaller: Int, notSmaller: Int, before: Int64, after: Int64) throws
    -> OptimizeDryRunResult
  {
    let images = smaller + notSmaller
    let json = """
      {
        "params": \(String(decoding: try JSONEncoder().encode(StubOperator.params), as: UTF8.self)),
        "seed": 1,
        "selection": {"images": \(images), "bytes": \(before)},
        "sampled": \(images),
        "savings": {"measured": \(images), "bytes_before": \(before), "bytes_after": \(after)},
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

  /// A stub that measures asset 7 at 682 kB → 512 kB.
  private static func shrinkingStub() throws -> StubOperator {
    let ops = StubOperator()
    ops.measureResult = try dryRun(smaller: 1, notSmaller: 0, before: 682_000, after: 512_000)
    ops.measuredEvent = ObjectMeasuredEvent(
      assetID: 7, key: "202512/IMG_4099.jpeg", outcome: .smaller, bytesBefore: 682_000,
      bytesAfter: 512_000)
    return ops
  }

  private static func isolatedDefaults() -> UserDefaults {
    let suite = "pinax.test.inspector-optimize.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  private static func optimizeModel(
    _ ops: StubOperator, lock: MigrationLock? = nil, now: Date = Date(),
    onCommittedSHA: ((String) async -> Void)? = nil
  ) -> OptimizeModel {
    let folder = URL(fileURLWithPath: "/tmp/pinax-originals-fake", isDirectory: true)
    return OptimizeModel(
      operator: ops, migrationLock: lock ?? MigrationLock(), defaults: isolatedDefaults(),
      bookmarkStore: OptimizeOriginalsBookmarkStore(
        createBookmark: { Data($0.path.utf8) },
        resolveBookmark: { (URL(fileURLWithPath: String(decoding: $0, as: UTF8.self)), false) },
        folderExists: { _ in true }),
      chooseOriginalsFolder: { folder },
      now: { now },
      onCommittedSHA: onCommittedSHA)
  }

  private static func plan(count: Int) -> OptimizeApplyPlan {
    OptimizeApplyPlan(
      fromRunID: 42, params: StubOperator.params, limit: 100, totalRemaining: count,
      candidates: (0..<count).map {
        OptimizeSelectedImage(
          assetID: Int64(7 + $0), key: "202512/\($0).jpeg", sha256: "s\($0)", bytes: 682_000)
      })
  }

  private static func applied(before: Int64, after: Int64) -> OptimizeApplyResult {
    OptimizeApplyResult(
      runID: 43,
      report: OptimizeApplyReport(
        fromRunID: 42, params: StubOperator.params, limit: 100, originalsDir: "/tmp/orig",
        optimized: 1, bytesBefore: before, bytesAfter: after, skipped: [:], failed: 0))
  }

  private typealias Popover = OptimizeSelectionPopover

  private static func state(_ optimize: OptimizeModel, _ key: OptimizeSelectionKey) -> Popover.ImageState {
    Popover.imageState(
      run: optimize.selectionRun(for: key), measurement: optimize.imageMeasurement(for: key),
      replacement: optimize.imageReplacements[key.assetIDs[0]], busy: optimize.imageBusy(for: key))
  }

  private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<500 {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  // MARK: - Eligibility

  @Test("Only an active JPEG or PNG on an S3-compatible backend gets the Optimize row")
  func eligibility() {
    #expect(OptimizeScope(item: Self.item()) == OptimizeScope(backendSlug: "r2", assetIDs: [7]))
    #expect(
      OptimizeScope(item: Self.item(mime: "image/png")) == OptimizeScope(backendSlug: "r2", assetIDs: [7]))
    for mime in ["image/gif", "image/webp", "image/avif"] {
      #expect(OptimizeScope(item: Self.item(mime: mime)) == nil)
    }
    #expect(OptimizeScope(item: Self.item(state: AssetState.archived.rawValue)) == nil)
    #expect(OptimizeScope(item: Self.item(kind: "local")) == nil)
  }

  @Test("The inspector offers Optimize for a selected JPEG or PNG, not a GIF or without a model")
  func galleryEligibility() async throws {
    try await withGallery(optimize: Self.optimizeModel(StubOperator())) { model, database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      try seedAsset(database, index: 1, uploadedAt: "2026-08-20T12:01:00Z")
      try seedAsset(database, index: 2, uploadedAt: "2026-08-20T12:02:00Z")
      try await database.write { db in
        try db.execute(
          sql: "UPDATE asset SET mime = 'image/jpeg' WHERE sha256 = ?",
          arguments: [String(format: "%064x", 1)])
        try db.execute(
          sql: "UPDATE asset SET mime = 'image/gif' WHERE sha256 = ?",
          arguments: [String(format: "%064x", 2)])
      }
      await model.loadInitialData()
      let jpeg = try #require(model.rows.first { $0.item.asset.mime == "image/jpeg" })
      let png = try #require(model.rows.first { $0.item.asset.mime == "image/png" })
      let gif = try #require(model.rows.first { $0.item.asset.mime == "image/gif" })

      model.select(jpeg, mode: .replace)
      await waitUntil { model.selectedDetails?.item.asset.id == jpeg.id }
      #expect(model.singleOptimizeScope == OptimizeScope(backendSlug: "r2", assetIDs: [jpeg.id]))

      model.select(png, mode: .replace)
      await waitUntil { model.selectedDetails?.item.asset.id == png.id }
      #expect(model.singleOptimizeScope == OptimizeScope(backendSlug: "r2", assetIDs: [png.id]))

      model.select(gif, mode: .replace)
      await waitUntil { model.selectedDetails?.item.asset.id == gif.id }
      #expect(model.singleOptimizeScope == nil)

      // Two selected: the selection's own Optimize row, not this one.
      model.select(jpeg, mode: .toggle)
      #expect(model.singleOptimizeScope == nil)
    }
    try await withGallery(optimize: nil) { model, database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      try await database.write { db in
        try db.execute(sql: "UPDATE asset SET mime = 'image/jpeg'")
      }
      await model.loadInitialData()
      model.select(model.rows[0], mode: .replace)
      await waitUntil { model.selectedDetails != nil }
      #expect(model.singleOptimizeScope == nil)
    }
  }

  // MARK: - The seven states

  @Test("Not measured: just Measure")
  func notMeasured() {
    let state = Popover.imageState(run: nil, measurement: nil, replacement: nil, busy: nil)
    #expect(state == .notMeasured)
    #expect(Popover.imageBox(state, quality: 85, pages: 1, now: Date()) == nil)
    #expect(
      Popover.imageButtons(state) == [.init(action: .measure, isPrimary: true, isEnabled: true)])
    #expect(!state.locksQuality)
  }

  @Test("Measuring keeps going with the popover closed, and shows when it reopens")
  func measuringPersists() async throws {
    let ops = try Self.shrinkingStub()
    let gate = Gate()
    ops.measureGate = gate
    let optimize = Self.optimizeModel(ops)
    let key = optimize.imageKey(backendSlug: "r2", assetID: 7)

    let task = Task { await optimize.measureSelection(key) }
    await waitUntil { optimize.selectionRun(for: key) != nil }
    let measuring = Self.state(optimize, key)
    #expect(measuring == .measuring)
    let box = try #require(Popover.imageBox(measuring, quality: 85, pages: nil, now: Date()))
    #expect(box.title == "Measuring…")
    #expect(box.trailing == "keeps going if closed")
    #expect(
      Popover.imageButtons(measuring) == [.init(action: .measure, isPrimary: true, isEnabled: false)])
    #expect(measuring.locksQuality)
    #expect(optimize.imageRowSummary(backendSlug: "r2", assetID: 7) == nil)

    // No popover is open while the run finishes; the model holds the result.
    gate.open()
    await task.value
    guard case let .result(figures) = Self.state(optimize, key) else {
      Issue.record("no result")
      return
    }
    #expect(figures.before == 682_000)
    #expect(figures.after == 512_000)
    #expect(figures.percent == 25)
    #expect(optimize.imageRowSummary(backendSlug: "r2", assetID: 7) == "−25%")
  }

  @Test("Result: sizes, percent, Measure Again and Replace")
  func result() throws {
    let now = Date()
    let measurement = OptimizeImageMeasurement(
      outcome: .smaller, bytesBefore: 682_000, bytesAfter: 512_000, measuredAt: now)
    let outcome = OptimizeSelectionOutcome(
      runID: 42, report: try Self.dryRun(smaller: 1, notSmaller: 0, before: 682_000, after: 512_000).report)
    let state = Popover.imageState(
      run: .measured(outcome), measurement: measurement, replacement: nil, busy: nil)
    let box = try #require(Popover.imageBox(state, quality: 85, pages: 1, now: now))
    #expect(box.title == "682 kB → 512 kB")
    #expect(box.saved == "−25%")
    #expect(box.detail == "Measured just now. Replaces the file at the same URL.")
    #expect(
      Popover.imageButtons(state) == [
        .init(action: .measureAgain, isPrimary: false, isEnabled: true),
        .init(action: .replace, isPrimary: true, isEnabled: true),
      ])
    let png = try #require(Popover.imageBox(state, quality: 85, pages: 1, isPNG: true, now: now))
    #expect(png.title == "682 kB → 512 kB")
    #expect(png.detail == "Measured just now. Stays a PNG at the same URL.")
  }

  @Test("A PNG with too many colors can't be optimized: one line, no buttons")
  func tooManyColors() throws {
    let json = """
      {
        "params": \(String(decoding: try JSONEncoder().encode(StubOperator.params), as: UTF8.self)),
        "seed": 1,
        "selection": {"images": 1, "bytes": 420000},
        "sampled": 1,
        "savings": {"measured": 1, "bytes_before": 420000, "bytes_after": 420000},
        "outcomes": {"too_many_colors": 1},
        "png": {"images": 0, "bytes": 0},
        "other": {"images": 0, "bytes": 0},
        "by_name": []
      }
      """
    let report = try JSONDecoder().decode(OptimizeReport.self, from: Data(json.utf8))
    let state = Popover.imageState(
      run: .measured(OptimizeSelectionOutcome(runID: 42, report: report)),
      measurement: OptimizeImageMeasurement(
        outcome: .tooManyColors, bytesBefore: 420_000, bytesAfter: nil, measuredAt: Date()),
      replacement: nil, busy: nil)
    #expect(state == .skipped(.tooManyColors))
    let box = try #require(
      Popover.imageBox(state, quality: 85, pages: nil, isPNG: true, now: Date()))
    #expect(box.title == "Can’t optimize this image.")
    #expect(box.detail == "Skipped: too many colors.")
    #expect(Popover.imageButtons(state).isEmpty)
  }

  @Test("Not smaller: one reason line, no buttons")
  func notSmaller() async throws {
    let ops = StubOperator()
    ops.measureResult = try Self.dryRun(smaller: 0, notSmaller: 1, before: 20_000, after: 20_000)
    ops.measuredEvent = ObjectMeasuredEvent(
      assetID: 7, key: "a.jpg", outcome: .notSmaller, bytesBefore: 20_000, bytesAfter: 21_000)
    let optimize = Self.optimizeModel(ops)
    optimize.quality = 85
    let key = optimize.imageKey(backendSlug: "r2", assetID: 7)
    await optimize.measureSelection(key)

    let state = Self.state(optimize, key)
    #expect(state == .notSmaller(bytesBefore: 20_000, bytesAfter: 21_000))
    let box = try #require(Popover.imageBox(state, quality: 85, pages: nil, now: Date()))
    #expect(box.title == "Already small enough.")
    #expect(box.detail == "At 85% it would be 21 kB, larger than 20 kB now.")
    #expect(Popover.imageButtons(state).isEmpty)
    #expect(
      Popover.notSmallerReason(quality: 85, before: 640_000, after: 610_000)
        == "At 85% it would be 610 kB, too little saved on 640 kB.")
  }

  @Test("Replacing: the result with a spinner line; both buttons off")
  func replacing() async throws {
    let ops = try Self.shrinkingStub()
    let gate = Gate()
    ops.applyGate = gate
    ops.plan = Self.plan(count: 1)
    ops.applyResult = Self.applied(before: 682_000, after: 512_000)
    let optimize = Self.optimizeModel(ops)
    let key = optimize.imageKey(backendSlug: "r2", assetID: 7)
    await optimize.measureSelection(key)

    let task = Task { await optimize.replaceSelection(key) }
    await waitUntil { optimize.isApplying }
    let state = Self.state(optimize, key)
    guard case .replacing(let figures?) = state else {
      Issue.record("not replacing: \(state)")
      gate.open()
      return
    }
    #expect(figures.percent == 25)
    let box = try #require(Popover.imageBox(state, quality: 85, pages: nil, now: Date()))
    #expect(box.title == "682 kB → 512 kB")
    #expect(box.progress == "Replacing…")
    #expect(
      Popover.imageButtons(state) == [
        .init(action: .measureAgain, isPrimary: false, isEnabled: false),
        .init(action: .replace, isPrimary: true, isEnabled: false),
      ])
    gate.open()
    await task.value
  }

  @Test("Busy with a batch: Reports' run names its scope and progress; Measure is off")
  func busyWithBatch() async throws {
    let ops = try Self.shrinkingStub()
    let gate = Gate()
    ops.applyGate = gate
    ops.applyProgress = (37, 100)
    ops.plan = Self.plan(count: 100)
    ops.applyResult = Self.applied(before: 68_200_000, after: 51_200_000)
    let optimize = Self.optimizeModel(ops)
    await optimize.loadBackends()
    optimize.selectedBackendSlug = "r2"
    optimize.prefix = "202512/"
    await optimize.measure()
    optimize.chooseOriginals()
    await optimize.openConfirmSheet()
    #expect(optimize.confirmPlan != nil)

    let task = Task { await optimize.confirmOptimize() }
    await waitUntil { optimize.applyProgress?.completed == 37 }
    let key = optimize.imageKey(backendSlug: "r2", assetID: 7)
    let busy = try #require(optimize.imageBusy(for: key))
    #expect(busy.title == "Optimize Images is running on 202512/.")
    #expect(busy.detail == "37 of 100. Available when it finishes.")
    let state = Self.state(optimize, key)
    #expect(state == .busy(busy))
    let box = try #require(Popover.imageBox(state, quality: 85, pages: nil, now: Date()))
    #expect(box.title == busy.title)
    #expect(box.detail == busy.detail)
    #expect(
      Popover.imageButtons(state) == [.init(action: .measure, isPrimary: true, isEnabled: false)])
    // Measure does nothing meanwhile.
    await optimize.measureSelection(key)
    #expect(optimize.selectionRun(for: key) == nil)

    gate.open()
    await task.value
    #expect(optimize.imageBusy(for: key) == nil)
  }

  @Test("A migration or another process's run also holds Measure")
  func busyElsewhere() async throws {
    let ops = StubOperator()
    let lock = MigrationLock()
    let optimize = Self.optimizeModel(ops, lock: lock)
    let key = optimize.imageKey(backendSlug: "r2", assetID: 7)

    #expect(lock.take(.externals))
    #expect(optimize.imageBusy(for: key)?.title == "A migration is running.")
    lock.release(.externals)
    #expect(optimize.imageBusy(for: key) == nil)

    ops.running = OptimizeActiveRun(id: 9, kind: "optimize", pid: 4242)
    await optimize.refreshOtherRun()
    #expect(optimize.imageBusy(for: key)?.title == "Optimize is running in another process.")
    #expect(optimize.selectionBusyReason?.hasPrefix("Optimize is running in another process.") == true)
    ops.running = nil
    await optimize.refreshOtherRun()
    #expect(optimize.imageBusy(for: key) == nil)
  }

  @Test("Replaced: new size, saved bytes, time and pages; the row says what it saved")
  func replaced() async throws {
    let ops = try Self.shrinkingStub()
    ops.plan = Self.plan(count: 1)
    ops.applyResult = Self.applied(before: 682_000, after: 512_000)
    let now = Date()
    let optimize = Self.optimizeModel(ops, now: now)
    let key = optimize.imageKey(backendSlug: "r2", assetID: 7)
    await optimize.measureSelection(key)
    await optimize.replaceSelection(key)

    let state = Self.state(optimize, key)
    #expect(state == .replaced(OptimizeImageReplacement(bytesAfter: 512_000, savedBytes: 170_000, at: now)))
    let box = try #require(Popover.imageBox(state, quality: 85, pages: 1, now: now))
    #expect(box.title == "Replaced · 512 kB")
    #expect(box.saved == "−170 kB")
    let time = now.formatted(date: .omitted, time: .shortened)
    #expect(box.detail == "Today at \(time). Same URL, 1 page uses it.")
    #expect(Popover.imageBox(state, quality: 85, pages: 3, now: now)?.detail?.hasSuffix("3 pages use it.") == true)
    #expect(Popover.imageButtons(state).isEmpty)
    #expect(optimize.imageRowSummary(backendSlug: "r2", assetID: 7) == "Saved 170 kB")
  }

  // MARK: - Quality

  @Test("A new quality sends one image back to Measure; a selection's result stays")
  func qualityInvalidates() async throws {
    let ops = try Self.shrinkingStub()
    let optimize = Self.optimizeModel(ops)
    optimize.quality = 85
    let key = optimize.imageKey(backendSlug: "r2", assetID: 7)
    await optimize.measureSelection(key)
    let selection = OptimizeSelectionKey(backendSlug: "r2", assetIDs: [7, 8], quality: 85)
    await optimize.measureSelection(selection)
    #expect(optimize.imageRowSummary(backendSlug: "r2", assetID: 7) == "−25%")

    optimize.quality = 70
    let fresh = optimize.imageKey(backendSlug: "r2", assetID: 7)
    #expect(Self.state(optimize, fresh) == .notMeasured)
    #expect(optimize.selectionRun(for: key) == nil)
    #expect(optimize.imageMeasurement(for: key) == nil)
    #expect(optimize.imageRowSummary(backendSlug: "r2", assetID: 7) == nil)
    // Back at 85, the old result is gone too.
    optimize.quality = 85
    #expect(Self.state(optimize, key) == .notMeasured)
    #expect(optimize.selectionRun(for: selection) != nil)
  }

  // MARK: - Replace

  @Test("Replace reports each committed object through onCommitted")
  func replaceCallsOnCommitted() async throws {
    let ops = try Self.shrinkingStub()
    ops.plan = Self.plan(count: 1)
    ops.applyResult = Self.applied(before: 682_000, after: 512_000)
    ops.committed = ObjectCommittedEvent(
      assetID: 7, key: "202512/IMG_4099.jpeg", sha256Before: "old", sha256After: "new",
      bytesBefore: 682_000, bytesAfter: 512_000)
    final class Recorder: @unchecked Sendable { var shas: [String] = [] }
    let committed = Recorder()
    let optimize = Self.optimizeModel(ops, onCommittedSHA: { committed.shas.append($0) })
    let key = optimize.imageKey(backendSlug: "r2", assetID: 7)
    await optimize.measureSelection(key)
    await optimize.replaceSelection(key)
    await waitUntil { !committed.shas.isEmpty }
    #expect(committed.shas == ["old"])
  }

  @Test("A committed replacement reloads the page so the inspector shows the new size")
  func committedReloads() async throws {
    try await withGallery(optimize: Self.optimizeModel(StubOperator())) { model, database in
      try seedAsset(database, index: 0, uploadedAt: "2026-08-20T12:00:00Z")
      try await database.write { db in try db.execute(sql: "UPDATE asset SET mime = 'image/jpeg'") }
      await model.loadInitialData()
      let row = model.rows[0]
      model.select(row, mode: .replace)
      await waitUntil { model.selectedDetails != nil }
      let old = row.item.asset.sha256
      let new = String(repeating: "b", count: 64)
      try await database.write { db in
        try db.execute(
          sql: "UPDATE asset SET sha256 = ?, byte_size = 512 WHERE sha256 = ?",
          arguments: [new, old])
      }

      // Another image's commit leaves the page alone.
      await model.optimizeCommitted(sha256: String(repeating: "c", count: 64))
      #expect(model.rows[0].item.asset.byteSize == row.item.asset.byteSize)

      await model.optimizeCommitted(sha256: old)
      #expect(model.rows.first?.item.asset.byteSize == 512)
      await waitUntil { model.selectedDetails?.item.asset.sha256 == new }
      #expect(model.selectedDetails?.item.asset.byteSize == 512)
    }
  }

  @Test("Replace is click-only: no shortcut, no default action")
  func replaceHasNoShortcut() throws {
    for action in [Popover.ImageAction.measure, .measureAgain, .replace] {
      #expect(action.keyboardShortcut == nil, "\(action)")
    }
    // The popover's buttons take their shortcut from the action alone.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    for file in ["LibrarySelectionInspector.swift", "InspectorOptimizeBand.swift"] {
      let source = try String(
        contentsOf: root.appendingPathComponent("Sources/PinaxUI/Gallery/\(file)"), encoding: .utf8)
      #expect(!source.contains(".defaultAction"), "\(file)")
      #expect(!source.contains(".keyboardShortcut(.return"), "\(file)")
      #expect(!source.contains(".keyboardShortcut(\""), "\(file)")
    }
  }

  @Test("New symbols resolve")
  func symbols() {
    #expect(NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) != nil)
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
}
