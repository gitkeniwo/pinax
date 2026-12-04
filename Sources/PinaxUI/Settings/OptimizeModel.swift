import AppKit
import CatalogCore
import Combine
import Foundation
import GRDB

/// A backend with credentials available for in-place JPEG optimization.
public struct OptimizeBackendOption: Identifiable, Equatable, Sendable {
  public let id: Int64
  public let slug: String
  public let kindLabel: String

  public init(id: Int64, slug: String, kindLabel: String) {
    self.id = id
    self.slug = slug
    self.kindLabel = kindLabel
  }
}

/// Raw dry-run events loaded lazily for the Measurement Report sheet.
public struct OptimizeMeasurementDetails: Equatable, Sendable {
  public let selected: [OptimizeSelectedImage]
  public let measured: [ObjectMeasuredEvent]

  public init(selected: [OptimizeSelectedImage], measured: [ObjectMeasuredEvent]) {
    self.selected = selected
    self.measured = measured
  }
}

/// One row in the Measurement Report's collapsible All Images list.
public struct OptimizeReportImageRow: Identifiable, Equatable, Sendable {
  public enum Status: Equatable, Sendable {
    case smaller(bytesAfter: Int64, savedBytes: Int64, savedPercent: Int)
    case skipped(reason: String)
    case notMeasured
  }

  public let id: Int64
  public let key: String
  public let bytesBefore: Int64
  public let status: Status

  public init(id: Int64, key: String, bytesBefore: Int64, status: Status) {
    self.id = id
    self.key = key
    self.bytesBefore = bytesBefore
    self.status = status
  }

  /// Builds up to `limit` rows ordered: smaller (by saved bytes desc) →
  /// skipped (by original size desc) → not measured (by original size desc).
  public static func makeRows(
    selected: [OptimizeSelectedImage],
    measured: [ObjectMeasuredEvent],
    limit: Int = 200
  ) -> [OptimizeReportImageRow] {
    let measuredByID = Dictionary(
      measured.map { ($0.assetID, $0) }, uniquingKeysWith: { _, latest in latest })

    var smaller: [(saved: Int64, row: OptimizeReportImageRow)] = []
    var skipped: [(bytes: Int64, row: OptimizeReportImageRow)] = []
    var unmeasured: [(bytes: Int64, row: OptimizeReportImageRow)] = []

    for image in selected {
      if let event = measuredByID[image.assetID] {
        if event.outcome == .smaller, let after = event.bytesAfter {
          let saved = max(0, event.bytesBefore - after)
          let pct =
            event.bytesBefore > 0
            ? Int((Double(saved) / Double(event.bytesBefore) * 100.0).rounded())
            : 0
          let row = OptimizeReportImageRow(
            id: image.assetID,
            key: image.key,
            bytesBefore: event.bytesBefore,
            status: .smaller(bytesAfter: after, savedBytes: saved, savedPercent: pct))
          smaller.append((saved, row))
        } else {
          let row = OptimizeReportImageRow(
            id: image.assetID,
            key: image.key,
            bytesBefore: event.bytesBefore,
            status: .skipped(reason: event.outcome.label))
          skipped.append((event.bytesBefore, row))
        }
      } else {
        let row = OptimizeReportImageRow(
          id: image.assetID,
          key: image.key,
          bytesBefore: image.bytes,
          status: .notMeasured)
        unmeasured.append((image.bytes, row))
      }
    }

    smaller.sort { lhs, rhs in
      if lhs.saved != rhs.saved { return lhs.saved > rhs.saved }
      return lhs.row.key < rhs.row.key
    }
    skipped.sort { lhs, rhs in
      if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
      return lhs.row.key < rhs.row.key
    }
    unmeasured.sort { lhs, rhs in
      if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
      return lhs.row.key < rhs.row.key
    }

    let ordered = smaller.map(\.row) + skipped.map(\.row) + unmeasured.map(\.row)
    return Array(ordered.prefix(limit))
  }
}

/// Core operations backing `OptimizeModel`; tests inject a stub.
public protocol OptimizeOperating: Sendable {
  func availableBackends() async throws -> [OptimizeBackendOption]
  func prefixCompletions(backendID: Int64, prefix: String) async throws -> [OptimizePrefixCompletion]
  func measure(
    backendSlug: String,
    prefix: String,
    options: CompressionOptions,
    sample: Int?,
    isCancelled: @escaping @Sendable () -> Bool,
    progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
  ) async throws -> OptimizeDryRunResult
  func loadMeasurementDetails(runID: Int64) async throws -> OptimizeMeasurementDetails
  func planApply(fromRunID: Int64, limit: Int) async throws -> OptimizeApplyPlan
  func apply(
    fromRunID: Int64,
    originalsDir: URL,
    limit: Int,
    isCancelled: @escaping @Sendable () -> Bool,
    progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void,
    onCommitted: @escaping @Sendable (_ event: ObjectCommittedEvent) -> Void
  ) async throws -> OptimizeApplyResult
  func resumePending() async throws -> OptimizeRecoveryReport
}

/// Live `CatalogCore` implementation for `OptimizeModel`.
public final class CatalogOptimizeOperator: OptimizeOperating, @unchecked Sendable {
  private let database: CatalogDatabasePool
  private let loadCredentials: @Sendable (_ keychainRef: String) throws -> BackendCredentials?

  public init(
    database: CatalogDatabasePool,
    loadCredentials: @escaping @Sendable (_ keychainRef: String) throws -> BackendCredentials? = { ref in
      guard !ref.isEmpty else { return nil }
      return try Keychain().load(for: ref)
    }
  ) {
    self.database = database
    self.loadCredentials = loadCredentials
  }

  public func availableBackends() async throws -> [OptimizeBackendOption] {
    let all = try await database.read { db in
      try Backend.order(Column("slug")).fetchAll(db)
    }
    var result: [OptimizeBackendOption] = []
    for backend in all {
      guard let id = backend.id else { continue }
      if (try? loadCredentials(backend.keychainRef)) != nil {
        let kindLabel = backend.endpoint.localizedCaseInsensitiveContains("r2.cloudflarestorage.com")
          ? "R2" : "S3"
        result.append(OptimizeBackendOption(id: id, slug: backend.slug, kindLabel: kindLabel))
      }
    }
    return result
  }

  public func prefixCompletions(backendID: Int64, prefix: String) async throws -> [OptimizePrefixCompletion] {
    try await Task.detached { [database] in
      try OptimizeSelection.prefixCompletions(backendID: backendID, prefix: prefix, in: database)
    }.value
  }

  public func measure(
    backendSlug: String,
    prefix: String,
    options: CompressionOptions,
    sample: Int?,
    isCancelled: @escaping @Sendable () -> Bool,
    progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
  ) async throws -> OptimizeDryRunResult {
    let backend = try CatalogConfiguration.backend(slug: backendSlug, in: database)
    guard let credentials = try loadCredentials(backend.keychainRef) else {
      throw CatalogConfigurationError.backendNotFound(backendSlug)
    }
    let session = OptimizeDryRun.uncachedSession()
    let reader = S3ObjectInventory(backend: backend, credentials: credentials, session: session)
    return try await OptimizeDryRun.run(
      backend: backend,
      prefix: prefix,
      options: options,
      sample: sample,
      reader: reader,
      database: database,
      isCancelled: isCancelled,
      progress: progress
    )
  }

  public func loadMeasurementDetails(runID: Int64) async throws -> OptimizeMeasurementDetails {
    try await Task.detached { [database] in
      let records = try RunLog.events(of: runID, in: database)
      var selected: [OptimizeSelectedImage] = []
      var measured: [ObjectMeasuredEvent] = []
      for record in records {
        switch record.event {
        case let .optimizeSelected(event):
          selected = event.images
        case let .objectMeasured(event):
          measured.append(event)
        default:
          break
        }
      }
      return OptimizeMeasurementDetails(selected: selected, measured: measured)
    }.value
  }

  public func planApply(fromRunID: Int64, limit: Int) async throws -> OptimizeApplyPlan {
    try await Task.detached { [database] in
      try CatalogOptimize.plan(fromRunID: fromRunID, limit: limit, in: database)
    }.value
  }

  public func apply(
    fromRunID: Int64,
    originalsDir: URL,
    limit: Int,
    isCancelled: @escaping @Sendable () -> Bool,
    progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void,
    onCommitted: @escaping @Sendable (_ event: ObjectCommittedEvent) -> Void
  ) async throws -> OptimizeApplyResult {
    let plan = try CatalogOptimize.plan(fromRunID: fromRunID, limit: limit, in: database)
    let backend = try CatalogConfiguration.backend(slug: plan.params.backend, in: database)
    guard let credentials = try loadCredentials(backend.keychainRef) else {
      throw CatalogConfigurationError.backendNotFound(backend.slug)
    }
    let session = OptimizeDryRun.uncachedSession()
    let inventory = S3ObjectInventory(backend: backend, credentials: credentials, session: session)
    let uploader = S3Uploader(backend: backend, credentials: credentials, session: session)
    return try await CatalogOptimize.apply(
      fromRunID: fromRunID,
      originalsDir: originalsDir,
      limit: limit,
      reader: inventory,
      uploader: uploader,
      header: inventory,
      database: database,
      isCancelled: isCancelled,
      progress: progress,
      onCommitted: onCommitted
    )
  }

  public func resumePending() async throws -> OptimizeRecoveryReport {
    let session = OptimizeDryRun.uncachedSession()
    return try await OptimizeRecovery.resumePending(
      in: database,
      headClient: { [loadCredentials] backend in
        guard let credentials = try loadCredentials(backend.keychainRef) else {
          throw CatalogConfigurationError.backendNotFound(backend.slug)
        }
        return S3ObjectInventory(backend: backend, credentials: credentials, session: session)
      }
    )
  }
}

/// Thread-safe cooperative cancellation flag used so cancelling an optimize run
/// never interrupts between PUT and the catalog transaction.
final class OptimizeCancellationFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }
}

/// Persists and resolves the user's security-scoped Originals folder bookmark.
public struct OptimizeOriginalsBookmarkStore: Sendable {
  public let createBookmark: @Sendable (URL) throws -> Data
  public let resolveBookmark: @Sendable (Data) throws -> (url: URL, isStale: Bool)
  public let folderExists: @Sendable (URL) -> Bool

  public init(
    createBookmark: @escaping @Sendable (URL) throws -> Data = { url in
      try url.bookmarkData(
        options: .withSecurityScope,
        includingResourceValuesForKeys: nil,
        relativeTo: nil)
    },
    resolveBookmark: @escaping @Sendable (Data) throws -> (url: URL, isStale: Bool) = { data in
      var stale = false
      let url = try URL(
        resolvingBookmarkData: data,
        options: .withSecurityScope,
        relativeTo: nil,
        bookmarkDataIsStale: &stale)
      return (url, stale)
    },
    folderExists: @escaping @Sendable (URL) -> Bool = { url in
      var isDir: ObjCBool = false
      return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
  ) {
    self.createBookmark = createBookmark
    self.resolveBookmark = resolveBookmark
    self.folderExists = folderExists
  }
}

/// View model for Settings ▸ Maintenance ▸ Optimize Images, the Measurement
/// Report sheet, and the Optimize confirmation sheet.
@MainActor
public final class OptimizeModel: ObservableObject {
  public nonisolated static let defaultSampleSize = 50
  public nonisolated static let allImagesRowLimit = 200
  private static let originalsBookmarkKey = LibraryDefaults.optimizeOriginalsBookmarkKey
  private static let qualityKey = "pinax.optimize.quality"

  @Published public private(set) var backends: [OptimizeBackendOption] = []
  @Published public var selectedBackendSlug: String? {
    didSet {
      guard oldValue != selectedBackendSlug else { return }
      isRestoringPrefix = true
      prefix = savedPrefix(for: selectedBackendSlug)
      isRestoringPrefix = false
      clearMeasurement()
      completions = []
    }
  }
  @Published public var prefix: String = "" {
    didSet {
      guard oldValue != prefix else { return }
      if !isRestoringPrefix, let slug = selectedBackendSlug {
        library.set(prefix, forKey: Self.prefixKey(for: slug))
      }
      clearMeasurement()
    }
  }
  @Published public var quality: CompressionQuality {
    didSet {
      guard oldValue != quality else { return }
      defaults.set(quality.percent, forKey: Self.qualityKey)
      clearMeasurement()
    }
  }
  @Published public private(set) var completions: [OptimizePrefixCompletion] = []
  @Published public private(set) var isMeasuring = false
  @Published public private(set) var measureProgress: (completed: Int, total: Int)?
  @Published public private(set) var measurement: OptimizeDryRunResult?
  @Published public private(set) var measuredAt: Date?
  @Published public private(set) var remainingCount: Int = 0
  @Published public private(set) var lastApply: (result: OptimizeApplyResult, finishedAt: Date)?
  @Published public private(set) var errorMessage: String?

  // Measurement Report sheet
  @Published public var isReportPresented = false
  @Published public private(set) var reportDetails: OptimizeMeasurementDetails?
  @Published public var isAllImagesExpanded = false {
    didSet {
      if isAllImagesExpanded, allImagesRows.isEmpty, let details = reportDetails {
        allImagesRows = OptimizeReportImageRow.makeRows(
          selected: details.selected, measured: details.measured, limit: Self.allImagesRowLimit)
      }
    }
  }
  @Published public private(set) var allImagesRows: [OptimizeReportImageRow] = []

  // Confirm sheet & apply
  @Published public var confirmPlan: OptimizeApplyPlan?
  @Published public private(set) var originalsFolderURL: URL?
  @Published public private(set) var isApplying = false
  @Published public private(set) var applyProgress: (completed: Int, total: Int)?
  /// Crash recovery is resolving what an earlier run left behind.
  @Published public private(set) var isRecovering = false

  public let migrationLock: MigrationLock
  private let ops: any OptimizeOperating
  private let defaults: UserDefaults
  /// Prefixes and the Originals folder go with the library, the quality with
  /// this Mac.
  private let library: LibraryDefaults
  private let bookmarkStore: OptimizeOriginalsBookmarkStore
  private let chooseOriginalsFolder: @MainActor () -> URL?
  private let activityCenter: ActivityCenter?
  private let now: () -> Date
  private let onCommittedSHA: ((String) async -> Void)?
  private let onActivityRefresh: (() async -> Void)?

  private var isRestoringPrefix = false
  private var activeCancellation: OptimizeCancellationFlag?
  private var lockCancellable: AnyCancellable?

  public init(
    operator ops: any OptimizeOperating,
    migrationLock: MigrationLock? = nil,
    activityCenter: ActivityCenter? = nil,
    defaults: UserDefaults = .standard,
    library: LibraryDefaults? = nil,
    bookmarkStore: OptimizeOriginalsBookmarkStore = OptimizeOriginalsBookmarkStore(),
    chooseOriginalsFolder: (@MainActor () -> URL?)? = nil,
    now: @escaping () -> Date = Date.init,
    onCommittedSHA: ((String) async -> Void)? = nil,
    onActivityRefresh: (() async -> Void)? = nil
  ) {
    let lock = migrationLock ?? MigrationLock()
    self.ops = ops
    self.migrationLock = lock
    self.activityCenter = activityCenter
    self.defaults = defaults
    let library = library ?? LibraryDefaults(defaults)
    self.library = library
    self.bookmarkStore = bookmarkStore
    self.chooseOriginalsFolder = chooseOriginalsFolder ?? OptimizeModel.presentOriginalsOpenPanel
    self.now = now
    self.onCommittedSHA = onCommittedSHA
    self.onActivityRefresh = onActivityRefresh
    self.originalsFolderURL = Self.restoreOriginalsFolder(defaults: library, store: bookmarkStore)
    if let stored = defaults.object(forKey: Self.qualityKey) as? Int,
      let restored = CompressionQuality(exactly: stored)
    {
      self.quality = restored
    } else {
      self.quality = .default
    }

    lockCancellable = lock.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }

    activityCenter?.setHandler(for: .optimize) { [weak self] link in
      guard link == nil else { return }
      self?.cancelActiveRun()
    }
  }

  public var selectedBackend: OptimizeBackendOption? {
    backends.first { $0.slug == selectedBackendSlug }
  }

  public var measuringText: String {
    if let p = measureProgress, p.total > 0 {
      return "Measuring \(p.completed) of \(p.total)…"
    }
    return "Measuring…"
  }

  /// Title for the primary optimize button, or nil when nothing remains to optimize.
  public var optimizeButtonTitle: String? {
    guard measurement != nil, remainingCount > 0 else { return nil }
    let batch = min(remainingCount, CatalogOptimize.maxPerConfirmation)
    return lastApply == nil ? "Optimize \(batch)…" : "Optimize next \(batch)…"
  }

  public var canConfirmOptimize: Bool {
    originalsFolderURL != nil
      && !migrationLock.isBusy
      && !isApplying
      && (confirmPlan?.candidates.isEmpty == false)
  }

  public var confirmTitle: String {
    guard let plan = confirmPlan else { return "" }
    let n = plan.candidates.count
    let noun = n == 1 ? "image" : "images"
    return "Optimize \(n.formatted()) \(noun) in \(plan.params.backend)?"
  }

  public var confirmExpectedAfterBytes: Int64? {
    guard let plan = confirmPlan,
      let ratio = measurement?.report.savings.savedRatio
    else { return nil }
    let saved = Int64((Double(plan.totalBytes) * ratio).rounded())
    return max(0, plan.totalBytes - saved)
  }

  public var originalsDisplayPath: String {
    guard let url = originalsFolderURL else { return "Not chosen" }
    return (url.path as NSString).abbreviatingWithTildeInPath
  }

  /// Non-zero skip reasons from a dry-run report.
  public static func skippedSummaryItems(from report: OptimizeReport) -> [(count: Int, label: String)] {
    OptimizeOutcome.skipReasons.compactMap { reason in
      let count = report.count(reason)
      guard count > 0 else { return nil }
      return (count, reason.label)
    }
  }

  /// Non-zero skip reasons from an apply report.
  public static func applySkippedSummaryItems(from report: OptimizeApplyReport) -> [(count: Int, label: String)] {
    OptimizeApplySkipReason.allCases.compactMap { reason in
      let count = report.skipped[reason.rawValue] ?? 0
      guard count > 0 else { return nil }
      return (count, reason.label)
    }
  }

  /// Grouped rows for the Measurement Report sheet, sorted by estimated saved
  /// bytes descending, capped at 20 rows + Other.
  public func reportGroups(byFolder: Bool) -> (rows: [OptimizeNameRow], totalGroups: Int) {
    let overallRatio = measurement?.report.savings.savedRatio
    if let details = reportDetails {
      return OptimizeReport.groupedByEstimatedSavings(
        selected: details.selected,
        measured: details.measured,
        overallSavedRatio: overallRatio,
        keyFor: byFolder ? OptimizeSelection.folder(of:) : OptimizeSelection.name(of:)
      )
    }
    guard let report = measurement?.report else { return ([], 0) }
    let fallback = byFolder ? report.byFolder : report.byName
    let total = fallback.reduce(0) { sum, row in
      sum + (row.mergedNames ?? 1)
    }
    return (fallback, total)
  }

  // MARK: - Actions

  public func loadBackends() async {
    do {
      let loaded = try await ops.availableBackends()
      backends = loaded
      if let current = selectedBackendSlug, loaded.contains(where: { $0.slug == current }) {
        return
      }
      selectedBackendSlug = loaded.first?.slug
    } catch {
      errorMessage = UserFacingErrorMessage.resolve(error)
    }
  }

  public func loadPrefixCompletions() async {
    guard let backend = selectedBackend else {
      completions = []
      return
    }
    do {
      completions = try await ops.prefixCompletions(backendID: backend.id, prefix: prefix)
    } catch {
      completions = []
    }
  }

  public func applyCompletion(_ completion: OptimizePrefixCompletion) {
    prefix = completion.prefix
  }

  public func measure(sample: Int? = defaultSampleSize) async {
    guard let slug = selectedBackendSlug, !isMeasuring, !isApplying else { return }
    isMeasuring = true
    errorMessage = nil
    measureProgress = (0, sample ?? 0)
    let flag = OptimizeCancellationFlag()
    activeCancellation = flag

    activityCenter?.report(
      .running("Measuring \(slug)…", fraction: nil, cancel: "Cancel"),
      from: .optimize)
    await onActivityRefresh?()

    do {
      let result = try await ops.measure(
        backendSlug: slug,
        prefix: prefix,
        options: CompressionOptions(quality: quality),
        sample: sample,
        isCancelled: { flag.isCancelled },
        progress: { [weak self] completed, total in
          Task { @MainActor [weak self] in
            guard let self else { return }
            self.measureProgress = (completed, total)
            let fraction = total > 0 ? Double(completed) / Double(total) : nil
            self.activityCenter?.report(
              .running("Measuring \(completed) of \(total)…", fraction: fraction, cancel: "Cancel"),
              from: .optimize)
          }
        }
      )
      measurement = result
      measuredAt = now()
      remainingCount = max(0, result.report.selection.images - result.report.count(.notSmaller))
      lastApply = nil
      reportDetails = nil
      allImagesRows = []
      isAllImagesExpanded = false

      let summaryText: String
      if let saved = result.report.estimatedSavedBytes, saved > 0 {
        summaryText =
          "Measured \(result.report.sampled) of \(result.report.selection.images.formatted()) · est. \(PinaxFormat.fileSize(saved)) saved"
      } else {
        summaryText =
          "Measured \(result.report.sampled) of \(result.report.selection.images.formatted()) JPEGs"
      }
      activityCenter?.report(
        ActivityItem(text: summaryText, phase: .finished, runID: result.runID),
        from: .optimize)
      await onActivityRefresh?()
    } catch is CancellationError {
      activityCenter?.report(nil, from: .optimize)
      await onActivityRefresh?()
    } catch {
      errorMessage = UserFacingErrorMessage.resolve(error)
      activityCenter?.report(
        ActivityItem(text: errorMessage ?? "Measure failed", phase: .failed),
        from: .optimize)
      await onActivityRefresh?()
    }

    activeCancellation = nil
    measureProgress = nil
    isMeasuring = false
  }

  public func openReport() async {
    guard let measurement else { return }
    isAllImagesExpanded = false
    allImagesRows = []
    isReportPresented = true
    do {
      reportDetails = try await ops.loadMeasurementDetails(runID: measurement.runID)
    } catch {
      reportDetails = nil
    }
  }

  public func closeReport() {
    isReportPresented = false
  }

  public func openConfirmSheet() async {
    guard let measurement else { return }
    isReportPresented = false
    errorMessage = nil
    originalsFolderURL = Self.restoreOriginalsFolder(defaults: library, store: bookmarkStore)
    do {
      let plan = try await ops.planApply(
        fromRunID: measurement.runID, limit: CatalogOptimize.maxPerConfirmation)
      remainingCount = plan.totalRemaining
      guard !plan.candidates.isEmpty else { return }
      confirmPlan = plan
    } catch {
      errorMessage = UserFacingErrorMessage.resolve(error)
    }
  }

  public func dismissConfirmSheet() {
    confirmPlan = nil
  }

  public func chooseOriginals() {
    guard let url = chooseOriginalsFolder() else { return }
    do {
      let data = try bookmarkStore.createBookmark(url)
      library.set(data, forKey: Self.originalsBookmarkKey)
      originalsFolderURL = url
    } catch {
      errorMessage = UserFacingErrorMessage.resolve(error)
    }
  }

  public func confirmOptimize() async {
    guard let plan = confirmPlan,
      let originalsURL = originalsFolderURL,
      !isApplying,
      migrationLock.take(.optimize)
    else { return }

    confirmPlan = nil
    isApplying = true
    errorMessage = nil
    let total = plan.candidates.count
    applyProgress = (0, total)
    let flag = OptimizeCancellationFlag()
    activeCancellation = flag

    let didStartScope = originalsURL.startAccessingSecurityScopedResource()
    defer {
      if didStartScope { originalsURL.stopAccessingSecurityScopedResource() }
      migrationLock.release(.optimize)
      activeCancellation = nil
      applyProgress = nil
      isApplying = false
    }

    activityCenter?.report(
      .running("Optimizing 0 of \(total)", fraction: 0, cancel: "Stop after this image"),
      from: .optimize)
    await onActivityRefresh?()

    do {
      let result = try await ops.apply(
        fromRunID: plan.fromRunID,
        originalsDir: originalsURL,
        limit: plan.limit,
        isCancelled: { flag.isCancelled },
        progress: { [weak self] completed, total in
          Task { @MainActor [weak self] in
            guard let self else { return }
            self.applyProgress = (completed, total)
            let fraction = total > 0 ? Double(completed) / Double(total) : nil
            self.activityCenter?.report(
              .running(
                "Optimizing \(completed) of \(total)", fraction: fraction,
                cancel: "Stop after this image"),
              from: .optimize)
          }
        },
        onCommitted: { [weak self] event in
          Task { @MainActor [weak self] in
            await self?.onCommittedSHA?(event.sha256Before)
          }
        }
      )

      lastApply = (result, now())
      if let nextPlan = try? await ops.planApply(
        fromRunID: plan.fromRunID, limit: CatalogOptimize.maxPerConfirmation)
      {
        remainingCount = nextPlan.totalRemaining
      } else {
        remainingCount = max(0, remainingCount - result.report.optimized)
      }

      let report = result.report
      let text =
        "\(report.optimized) optimized · \(PinaxFormat.fileSize(report.bytesBefore)) → \(PinaxFormat.fileSize(report.bytesAfter))"
      let phase: ActivityItem.Phase
      if report.optimized == 0 && report.failed > 0 {
        phase = .failed
      } else if report.failed > 0 || report.totalSkipped > 0 || report.stoppedEarly {
        phase = .warnings
      } else {
        phase = .finished
      }
      let link: ActivityLink? = (phase == .warnings || phase == .failed) ? .showLog : nil
      activityCenter?.report(
        ActivityItem(text: text, phase: phase, runID: result.runID, link: link),
        from: .optimize)
      await onActivityRefresh?()
    } catch {
      errorMessage = UserFacingErrorMessage.resolve(error)
      activityCenter?.report(
        ActivityItem(text: errorMessage ?? "Optimize failed", phase: .failed),
        from: .optimize)
      await onActivityRefresh?()
    }
  }

  public func cancelActiveRun() {
    activeCancellation?.cancel()
  }

  /// Runs crash recovery on app launch; reports a warnings activity item when
  /// any pending optimize objects were resolved or deferred.
  @discardableResult
  public func runStartupRecovery() async -> OptimizeRecoveryReport? {
    isRecovering = true
    defer { isRecovering = false }
    guard let report = try? await ops.resumePending() else { return nil }
    let touched = report.resolvedCount + report.deferred.count
    guard touched > 0 else { return report }
    var parts: [String] = []
    if report.committed > 0 { parts.append("\(report.committed) committed") }
    if report.notApplied > 0 { parts.append("\(report.notApplied) not applied") }
    if !report.objectChanged.isEmpty { parts.append("\(report.objectChanged.count) changed") }
    if !report.deferred.isEmpty { parts.append("\(report.deferred.count) deferred") }
    let detail = parts.isEmpty ? "\(touched) resolved" : parts.joined(separator: ", ")
    activityCenter?.report(
      ActivityItem(
        text: "Recovered interrupted optimize run (\(detail))",
        phase: .warnings,
        link: .showLog),
      from: .optimize)
    await onActivityRefresh?()
    return report
  }

  // MARK: - Helpers

  private func clearMeasurement() {
    measurement = nil
    measuredAt = nil
    remainingCount = 0
    lastApply = nil
    reportDetails = nil
    allImagesRows = []
    isAllImagesExpanded = false
    confirmPlan = nil
    errorMessage = nil
  }

  private func savedPrefix(for slug: String?) -> String {
    guard let slug else { return "" }
    return library.string(forKey: Self.prefixKey(for: slug)) ?? ""
  }

  private static func prefixKey(for slug: String) -> String {
    LibraryDefaults.optimizePrefixKeyPrefix + slug
  }

  private static func restoreOriginalsFolder(
    defaults: LibraryDefaults, store: OptimizeOriginalsBookmarkStore
  ) -> URL? {
    guard let data = defaults.data(forKey: originalsBookmarkKey) else { return nil }
    guard let resolved = try? store.resolveBookmark(data) else { return nil }
    guard store.folderExists(resolved.url) else { return nil }
    if resolved.isStale, let refreshed = try? store.createBookmark(resolved.url) {
      defaults.set(refreshed, forKey: originalsBookmarkKey)
    }
    return resolved.url
  }

  private static func presentOriginalsOpenPanel() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Choose"
    panel.message = "Choose a folder where Pinax saves original images before replacing them."
    return panel.runModal() == .OK ? panel.url : nil
  }
}
