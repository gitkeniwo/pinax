import AppKit
import CatalogCore
import Combine
import Foundation
import GRDB

/// A backend with credentials available for in-place optimization.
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

/// Local catalog counts before running a remote measurement.
public struct OptimizeSelectionSummary: Equatable, Sendable {
  public let jpegCount: Int
  public let jpegBytes: Int64
  public let pngCount: Int
  public let pngBytes: Int64
  /// Matching images of other formats, which are left alone.
  public let otherCount: Int
  /// The images left alone, by `OptimizeSelection.formatName`.
  public let notIncluded: [String: OptimizeTotals]
  /// The selected images, for the table before anything is measured.
  public let selected: [OptimizeSelectedImage]

  public init(
    jpegCount: Int, jpegBytes: Int64, pngCount: Int = 0, pngBytes: Int64 = 0,
    otherCount: Int = 0, notIncluded: [String: OptimizeTotals] = [:],
    selected: [OptimizeSelectedImage] = []
  ) {
    self.jpegCount = jpegCount
    self.jpegBytes = jpegBytes
    self.pngCount = pngCount
    self.pngBytes = pngBytes
    self.otherCount = otherCount
    self.notIncluded = notIncluded
    self.selected = selected
  }

  /// The JPEGs and PNGs Optimize works on.
  public var imageCount: Int { jpegCount + pngCount }
  public var imageBytes: Int64 { jpegBytes + pngBytes }
  public var totalAssetCount: Int { imageCount + otherCount }

  public func totals(of format: OptimizeFormat) -> OptimizeTotals {
    switch format {
    case .jpeg: return OptimizeTotals(images: jpegCount, bytes: jpegBytes)
    case .png: return OptimizeTotals(images: pngCount, bytes: pngBytes)
    }
  }
}

/// One row of the Optimize page's summary card: a format, or all of them.
public struct OptimizeSummaryRow: Identifiable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let selectedText: String
  /// "—" until measured.
  public let measuredText: String
  public let willShrinkText: String
  public let estimateText: String
  /// The estimate's saving, for the green pill; nil when there is none.
  public let savedPercent: Int?
}

/// The Optimize page's summary card, the same shape before and after
/// measuring.
public struct OptimizeSummaryTable: Equatable, Sendable {
  public let rows: [OptimizeSummaryRow]
  /// "36 not smaller · 3 too many colors"; "—" until measured.
  public let leftAloneText: String
  /// "2 GIF · 1 WebP".
  public let notIncludedText: String
}

/// Sort direction for the grouped Optimize report table.
public enum OptimizeGroupSortOrder: Equatable, Sendable {
  case descending
  case ascending
}

/// Formatted grouped row shown in the Reports ▸ Optimize table.
public struct OptimizeGroupedRowDisplay: Identifiable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let isOther: Bool
  public let isNotSmaller: Bool
  public let isDimmed: Bool
  public let isEstimatedGrey: Bool
  public let selectedText: String
  public let sampledText: String
  public let measuredText: String
  public let estSavingsText: String
  public let estSavingsBytes: Int64
  /// Nothing measured yet: the figures are placeholders.
  public var isPending: Bool = false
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
  func selectionSummary(
    backendSlug: String,
    prefix: String,
    assetIDs: [Int64]
  ) async throws -> OptimizeSelectionSummary?
  func measure(
    backendSlug: String,
    prefix: String,
    assetIDs: [Int64],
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
  /// An optimize or migration run another process is doing now, if any.
  func activeRun() async -> OptimizeActiveRun?
}

extension OptimizeOperating {
  public func activeRun() async -> OptimizeActiveRun? { nil }

  public func selectionSummary(
    backendSlug: String,
    prefix: String,
    assetIDs: [Int64]
  ) async throws -> OptimizeSelectionSummary? {
    nil
  }
}

/// Live `CatalogCore` implementation for `OptimizeModel`.
public final class CatalogOptimizeOperator: OptimizeOperating, @unchecked Sendable {
  private let database: CatalogDatabasePool
  private let loadCredentials: @Sendable (_ keychainRef: String) throws -> BackendCredentials?

  public init(
    database: CatalogDatabasePool,
    loadCredentials: @escaping @Sendable (_ keychainRef: String) throws -> BackendCredentials? = { ref in
      guard !ref.isEmpty else { return nil }
      return try CredentialStore().load(for: ref)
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

  public func selectionSummary(
    backendSlug: String,
    prefix: String,
    assetIDs: [Int64]
  ) async throws -> OptimizeSelectionSummary? {
    try await Task.detached { [database] in
      let backend = try CatalogConfiguration.backend(slug: backendSlug, in: database)
      guard let backendID = backend.id else { return nil }
      let selection = try OptimizeSelection.read(
        backendID: backendID,
        prefix: assetIDs.isEmpty ? prefix : "",
        names: [],
        assetIDs: assetIDs,
        in: database)
      let jpeg = selection.totals(of: .jpeg)
      let png = selection.totals(of: .png)
      return OptimizeSelectionSummary(
        jpegCount: jpeg.images,
        jpegBytes: jpeg.bytes,
        pngCount: png.images,
        pngBytes: png.bytes,
        otherCount: selection.other.images + selection.png.images,
        notIncluded: selection.notIncluded,
        selected: selection.images.compactMap { asset in
          asset.id.map {
            OptimizeSelectedImage(
              assetID: $0, key: asset.key, sha256: asset.sha256, bytes: asset.byteSize)
          }
        })
    }.value
  }

  public func measure(
    backendSlug: String,
    prefix: String,
    assetIDs: [Int64],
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
      assetIDs: assetIDs,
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

  public func activeRun() async -> OptimizeActiveRun? {
    try? await Task.detached { [database] in
      try CatalogOptimize.activeRun(in: database, excludingPID: getpid())
    }.value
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

/// View model for Reports ▸ Optimize and the Optimize confirmation sheet.
@MainActor
public final class OptimizeModel: ObservableObject {
  public nonisolated static let defaultSampleSize = 50
  public nonisolated static let allImagesRowLimit = 200
  private static let originalsBookmarkKey = LibraryDefaults.optimizeOriginalsBookmarkKey
  private static let compressionKey = "pinax.optimize.compression"
  private static let legacyQualityKey = "pinax.optimize.quality"

  @Published public private(set) var backends: [OptimizeBackendOption] = []
  @Published public var selectedBackendSlug: String? {
    didSet {
      guard oldValue != selectedBackendSlug else { return }
      if !isProgrammaticScopeUpdate {
        assetIDs = []
        sourceHint = nil
      }
      isRestoringPrefix = true
      prefix = savedPrefix(for: selectedBackendSlug)
      isRestoringPrefix = false
      clearMeasurement()
      completions = []
      scheduleSelectionSummaryRefresh()
    }
  }
  @Published public var prefix: String = "" {
    didSet {
      guard oldValue != prefix else { return }
      if !isRestoringPrefix, let slug = selectedBackendSlug {
        library.set(prefix, forKey: Self.prefixKey(for: slug))
      }
      if !isProgrammaticScopeUpdate {
        sourceHint = nil
      }
      clearMeasurement()
      scheduleSelectionSummaryRefresh()
    }
  }
  /// Explicit asset IDs when optimizing selected gallery images instead of a key prefix.
  @Published public var assetIDs: [Int64] = [] {
    didSet {
      guard oldValue != assetIDs else { return }
      if !isProgrammaticScopeUpdate {
        sourceHint = nil
      }
      clearMeasurement()
      scheduleSelectionSummaryRefresh()
    }
  }
  @Published public var quality: CompressionQuality {
    didSet {
      guard oldValue != quality else { return }
      defaults.set(quality.percent, forKey: Self.compressionKey)
      clearMeasurement()
      forgetImageMeasurements(otherThan: quality)
    }
  }
  @Published public private(set) var selectionSummary: OptimizeSelectionSummary?
  @Published public private(set) var sourceHint: String?
  @Published public private(set) var focusPrefixToken: Int = 0
  @Published public private(set) var completions: [OptimizePrefixCompletion] = []
  @Published public private(set) var isMeasuring = false
  @Published public private(set) var measureProgress: (completed: Int, total: Int)?
  @Published public private(set) var measurement: OptimizeDryRunResult?
  @Published public private(set) var measuredAt: Date?
  @Published public private(set) var remainingCount: Int = 0
  @Published public private(set) var lastApply: (result: OptimizeApplyResult, finishedAt: Date)?
  @Published public private(set) var errorMessage: String?
  /// The inspector's measurements of a Library selection, by scope. Kept
  /// here rather than in the popover so closing it loses nothing.
  @Published public private(set) var selectionRuns: [OptimizeSelectionKey: OptimizeSelectionRun] = [:]
  /// The dry runs behind `selectionRuns`, so Reports ▸ Optimize can show a
  /// selection's measurement without measuring it again.
  private var selectionResults: [OptimizeSelectionKey: OptimizeDryRunResult] = [:]
  /// One image's sizes behind its measurement, for the single-image
  /// inspector's words.
  @Published public private(set) var imageMeasurements: [OptimizeSelectionKey: OptimizeImageMeasurement] =
    [:]
  /// Images replaced in this app run, by asset ID. Not kept across launches.
  @Published public private(set) var imageReplacements: [Int64: OptimizeImageReplacement] = [:]
  /// What a replace in progress covers ("202512/", "3 images"), or nil.
  @Published public private(set) var applyScope: String?
  /// An optimize or migration run another process is doing, as last checked.
  @Published public private(set) var otherRun: OptimizeActiveRun?

  // Grouped details & lazy Each Image expansion
  @Published public private(set) var reportDetails: OptimizeMeasurementDetails?
  @Published public var isAllImagesExpanded = false {
    didSet {
      if isAllImagesExpanded {
        populateAllImagesRowsIfReady()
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
  private var isProgrammaticScopeUpdate = false
  private var activeCancellation: OptimizeCancellationFlag?
  private var lockCancellable: AnyCancellable?
  private var summaryTask: Task<Void, Never>?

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
    if let stored = Self.integer(forKey: Self.compressionKey, in: defaults),
      let restored = CompressionQuality(exactly: stored)
    {
      self.quality = restored
    } else if let legacy = Self.integer(forKey: Self.legacyQualityKey, in: defaults) {
      let migrated = CompressionQuality.fromLegacyQuality(legacy)
      self.quality = migrated
      defaults.set(migrated.percent, forKey: Self.compressionKey)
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

  public var effectivePrefix: String {
    assetIDs.isEmpty ? prefix : ""
  }

  /// The scope capsule in place of the prefix: "11 selected images".
  public var selectionScopeTitle: String {
    PinaxFormat.count(assetIDs.count, singular: "selected image")
  }

  public var effectiveSampleSize: Int? {
    assetIDs.isEmpty ? Self.defaultSampleSize : nil
  }

  private static func integer(forKey key: String, in defaults: UserDefaults) -> Int? {
    guard let number = defaults.object(forKey: key) as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      !CFNumberIsFloatType(number)
    else { return nil }
    return number.intValue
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
    let noun = batch == 1 ? "Image" : "Images"
    return lastApply == nil ? "Optimize \(batch) \(noun)…" : "Optimize next \(batch) \(noun)…"
  }

  public var idleMeasureButtonTitle: String {
    guard let summary = selectionSummary else { return "Measure…" }
    let count = summary.imageCount
    if !assetIDs.isEmpty || count <= Self.defaultSampleSize {
      return "Measure \(count.formatted()) \(count == 1 ? "Image" : "Images")"
    }
    return "Measure \(Self.defaultSampleSize) of \(count.formatted()) Images"
  }

  public var idleMeasurePrompt: String {
    if let summary = selectionSummary, assetIDs.isEmpty, summary.imageCount > Self.defaultSampleSize {
      return "Measures a \(Self.defaultSampleSize)-image sample first. Nothing changes until you confirm."
    }
    return "Measures every image first. Nothing changes until you confirm."
  }

  /// The settings card's last row once measured: "Measured today at 21:51."
  public var measuredPrompt: String? {
    guard measurement != nil, let measuredAt else { return nil }
    return "Measured \(OptimizeSelectionPopover.measuredText(measuredAt, now: now()))."
  }

  public var canMeasure: Bool {
    guard selectedBackendSlug != nil, !isMeasuring, !isApplying, !isMeasuringSelection else { return false }
    if let summary = selectionSummary, summary.imageCount == 0 { return false }
    return true
  }

  /// The title line, the same before and after measuring: the selection
  /// alone, "r2 · 202512/ · 39 JPEG · 9 PNG · 31,7 MB".
  public var headerLine: String? {
    guard let slug = selectedBackendSlug else { return nil }
    var parts: [String] = [slug]
    if !assetIDs.isEmpty {
      parts.append("\(assetIDs.count.formatted()) selected")
    } else if !prefix.isEmpty {
      parts.append(prefix)
    }
    if let counts = selectionCountsText { parts.append(counts) }
    return parts.joined(separator: " · ")
  }

  /// "39 JPEG · 9 PNG · 31,7 MB", from the catalog or else the measurement.
  var selectionCountsText: String? {
    if let summary = selectionSummary {
      return Self.countsText(jpeg: summary.totals(of: .jpeg), png: summary.totals(of: .png))
    }
    guard let report = measurement?.report else { return nil }
    return Self.countsText(
      jpeg: report.format(.jpeg).selection, png: report.format(.png).selection)
  }

  static func countsText(jpeg: OptimizeTotals, png: OptimizeTotals) -> String {
    var parts: [String] = []
    if jpeg.images > 0 { parts.append("\(jpeg.images.formatted()) JPEG") }
    if png.images > 0 { parts.append("\(png.images.formatted()) PNG") }
    guard !parts.isEmpty else { return "0 images" }
    parts.append(PinaxFormat.fileSize(jpeg.bytes + png.bytes))
    return parts.joined(separator: " · ")
  }

  public var statusBarText: String? {
    if let report = measurement?.report {
      let totalText = PinaxFormat.count(report.selection.images, singular: "image")
      guard remainingCount > 0 else {
        if let lastApply {
          return "\(totalText) · \(PinaxFormat.count(lastApply.result.report.optimized, singular: "image")) optimized"
        }
        return "\(totalText) · none will shrink"
      }
      var parts = [totalText, "\(remainingCount.formatted()) will shrink"]
      if lastApply == nil, let saved = report.estimatedSavedBytes, saved > 0 {
        parts.append("saves about \(PinaxFormat.fileSize(saved))")
      }
      return parts.joined(separator: " · ")
    }
    return selectionCountsText
  }

  /// The summary card: JPEG, PNG and All, with "—" until measured.
  public var summaryTable: OptimizeSummaryTable? {
    let report = measurement?.report
    guard selectionSummary != nil || report != nil else { return nil }
    func selected(_ format: OptimizeFormat) -> OptimizeTotals {
      selectionSummary?.totals(of: format) ?? report?.format(format).selection ?? OptimizeTotals()
    }
    func selectedText(_ totals: OptimizeTotals) -> String {
      "\(totals.images.formatted()) · \(PinaxFormat.fileSize(totals.bytes))"
    }
    func estimate(before: Int64, after: Int64?) -> (text: String, percent: Int?) {
      guard let after, before > 0 else { return ("—", nil) }
      let percent = Int((Double(before - after) / Double(before) * 100).rounded())
      return ("\(PinaxFormat.fileSize(before)) → about \(PinaxFormat.fileSize(after))", percent > 0 ? percent : nil)
    }
    func row(
      id: String, label: String, selection: OptimizeTotals, measured: (
        selection: OptimizeTotals, read: Int, smaller: Int, after: Int64?
      )?
    ) -> OptimizeSummaryRow {
      guard let measured, measured.selection.images > 0 else {
        return OptimizeSummaryRow(
          id: id, label: label, selectedText: selectedText(selection), measuredText: "—",
          willShrinkText: "—", estimateText: "—", savedPercent: nil)
      }
      let est = estimate(before: measured.selection.bytes, after: measured.after)
      return OptimizeSummaryRow(
        id: id, label: label, selectedText: selectedText(selection),
        measuredText: "\(measured.read.formatted()) of \(measured.selection.images.formatted())",
        willShrinkText: measured.smaller.formatted(), estimateText: est.text,
        savedPercent: est.percent)
    }

    var rows: [OptimizeSummaryRow] = OptimizeFormat.allCases.map { format in
      let part = report?.format(format)
      return row(
        id: format.rawValue, label: format.label, selection: selected(format),
        measured: part.map {
          ($0.selection, $0.savings.measured, $0.count(.smaller), $0.estimatedBytesAfter)
        })
    }
    let all = OptimizeFormat.allCases.map(selected).reduce(into: OptimizeTotals()) {
      $0.images += $1.images
      $0.bytes += $1.bytes
    }
    rows.append(
      row(
        id: "all", label: "All", selection: all,
        measured: report.map {
          ($0.selection, $0.savings.measured, $0.count(.smaller), $0.estimatedBytesAfter)
        }))

    let leftAlone: String
    if let report {
      let items = Self.skippedSummaryItems(from: report)
      leftAlone =
        items.isEmpty
        ? "None" : items.map { "\($0.count.formatted()) \($0.label)" }.joined(separator: " · ")
    } else {
      leftAlone = "—"
    }
    let notIncluded = selectionSummary?.notIncluded ?? report?.notIncluded ?? [:]
    return OptimizeSummaryTable(
      rows: rows, leftAloneText: leftAlone, notIncludedText: Self.notIncludedText(notIncluded))
  }

  /// "2 GIF · 1 WebP", most first; "None" when nothing was left out.
  static func notIncludedText(_ formats: [String: OptimizeTotals]) -> String {
    let items = formats.filter { $0.value.images > 0 }.sorted {
      ($1.value.images, $0.key) < ($0.value.images, $1.key)
    }
    guard !items.isEmpty else { return "None" }
    return items.map { "\($0.value.images.formatted()) \(formatLabel($0.key))" }
      .joined(separator: " · ")
  }

  /// How a format name reads: "GIF", "WebP".
  static func formatLabel(_ name: String) -> String {
    switch name {
    case "webp": return "WebP"
    case "other": return "other"
    default: return name.uppercased()
    }
  }

  public var compressionSummaryText: String {
    let options = CompressionOptions(quality: quality)
    var parts: [String] = []
    if let edge = options.longestEdge {
      parts.append("\(edge) px")
    }
    parts.append(options.removesMetadata ? "strip metadata" : "keep metadata")
    return parts.joined(separator: " · ")
  }

  public static func lastRunTimeText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter.string(from: date)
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

  /// Grouped rows for Reports ▸ Optimize, sorted by estimated saved bytes descending,
  /// capped at 20 rows + Other.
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
    guard let report = measurement?.report else {
      // Before measuring: the catalog's selection, largest first.
      guard let selected = selectionSummary?.selected, !selected.isEmpty else { return ([], 0) }
      return OptimizeReport.groupedByEstimatedSavings(
        selected: selected, measured: [], overallSavedRatio: nil,
        keyFor: byFolder ? OptimizeSelection.folder(of:) : OptimizeSelection.name(of:))
    }
    let fallback = byFolder ? report.byFolder : report.byName
    let total = fallback.reduce(0) { sum, row in
      sum + (row.mergedNames ?? 1)
    }
    return (fallback, total)
  }

  private func pendingRows(
    _ rows: [OptimizeNameRow], byFolder: Bool, sortOrder: OptimizeGroupSortOrder
  ) -> [OptimizeGroupedRowDisplay] {
    var display = rows.enumerated().map { index, row in
      let isOther = row.mergedNames != nil
      let unit = byFolder
        ? ((row.mergedNames ?? 0) == 1 ? "folder" : "folders")
        : ((row.mergedNames ?? 0) == 1 ? "name" : "names")
      return OptimizeGroupedRowDisplay(
        id: isOther ? "other:\(index)" : "group:\(row.name):\(index)",
        label: row.mergedNames.map { "Other · \($0.formatted()) \(unit)" } ?? row.name,
        isOther: isOther, isNotSmaller: false, isDimmed: false, isEstimatedGrey: false,
        selectedText: "\(row.selection.images.formatted()) · \(PinaxFormat.fileSize(row.selection.bytes))",
        sampledText: "—", measuredText: "not measured", estSavingsText: "—", estSavingsBytes: 0,
        isPending: true)
    }
    if sortOrder == .ascending {
      let other = display.filter(\.isOther)
      display = display.filter { !$0.isOther }.reversed() + other
    }
    return display
  }

  /// Formatted display rows for the grouped table, capping at 20 individual rows + `Other`,
  /// dimming rows left alone with their reason and `"—"`, and keeping `Other` pinned last.
  /// Before measuring, every row reads "not measured".
  public func reportDisplayRows(
    byFolder: Bool,
    sortOrder: OptimizeGroupSortOrder = .descending
  ) -> (rows: [OptimizeGroupedRowDisplay], totalGroups: Int) {
    let grouped = reportGroups(byFolder: byFolder)
    guard let report = measurement?.report else {
      return (pendingRows(grouped.rows, byFolder: byFolder, sortOrder: sortOrder), grouped.totalGroups)
    }
    let overallRatio = report.savings.savedRatio
    // Why a group was left alone, when all its measured images agree.
    var reasons: [String: Set<OptimizeOutcome>] = [:]
    for event in reportDetails?.measured ?? [] where event.outcome.wasRead {
      let label = byFolder ? OptimizeSelection.folder(of: event.key) : OptimizeSelection.name(of: event.key)
      reasons[label, default: []].insert(event.outcome)
    }

    var regular: [(selectionBytes: Int64, row: OptimizeGroupedRowDisplay)] = []
    var other: [OptimizeGroupedRowDisplay] = []

    for (index, row) in grouped.rows.enumerated() {
      let isOther = row.mergedNames != nil
      let label: String = {
        if let merged = row.mergedNames {
          let unit = byFolder
            ? (merged == 1 ? "folder" : "folders")
            : (merged == 1 ? "name" : "names")
          return "Other · \(merged.formatted()) \(unit)"
        }
        return row.name
      }()
      let est = OptimizeReport.estimatedSavings(for: row, overallSavedRatio: overallRatio)
      let isNotSmaller =
        row.savings.measured > 0 && row.savings.bytesAfter >= row.savings.bytesBefore
      let hadUnreadSample = row.sampled > 0 && row.savings.measured == 0
      let isEstimatedGrey = row.sampled == 0 && est.usesOverallRate

      let measuredText: String
      let estSavingsText: String
      let estSavingsBytes: Int64
      if isNotSmaller {
        let outcomes = isOther ? [] : reasons[row.name] ?? []
        measuredText = outcomes.count == 1 ? outcomes.first!.label : OptimizeOutcome.notSmaller.label
        estSavingsText = "—"
        estSavingsBytes = 0
      } else if hadUnreadSample {
        measuredText = "skipped"
        estSavingsText = "—"
        estSavingsBytes = 0
      } else if row.savings.measured > 0 {
        measuredText =
          "\(PinaxFormat.fileSize(row.savings.bytesBefore)) → \(PinaxFormat.fileSize(row.savings.bytesAfter))"
        estSavingsText = PinaxFormat.fileSize(est.bytes)
        estSavingsBytes = est.bytes
      } else {
        measuredText = "not sampled"
        estSavingsText = est.bytes > 0 ? PinaxFormat.fileSize(est.bytes) : "—"
        estSavingsBytes = est.bytes
      }

      let display = OptimizeGroupedRowDisplay(
        id: isOther ? "other:\(index)" : "group:\(row.name):\(index)",
        label: label,
        isOther: isOther,
        isNotSmaller: isNotSmaller,
        isDimmed: (isNotSmaller || hadUnreadSample) && !isOther,
        isEstimatedGrey: isEstimatedGrey,
        selectedText: "\(row.selection.images.formatted()) · \(PinaxFormat.fileSize(row.selection.bytes))",
        sampledText: "\(row.sampled.formatted())",
        measuredText: measuredText,
        estSavingsText: estSavingsText,
        estSavingsBytes: estSavingsBytes)
      if isOther {
        other.append(display)
      } else {
        regular.append((row.selection.bytes, display))
      }
    }

    if sortOrder == .ascending {
      regular.sort { lhs, rhs in
        if lhs.row.estSavingsBytes != rhs.row.estSavingsBytes {
          return lhs.row.estSavingsBytes < rhs.row.estSavingsBytes
        }
        if lhs.selectionBytes != rhs.selectionBytes {
          return lhs.selectionBytes < rhs.selectionBytes
        }
        return lhs.row.label < rhs.row.label
      }
    }

    return (regular.map(\.row) + other, grouped.totalGroups)
  }

  // MARK: - Actions

  public func loadBackends() async {
    do {
      let loaded = try await ops.availableBackends()
      backends = loaded
      if let current = selectedBackendSlug, loaded.contains(where: { $0.slug == current }) {
        await refreshSelectionSummary()
        return
      }
      isProgrammaticScopeUpdate = true
      let hadExplicitIDs = !assetIDs.isEmpty
      selectedBackendSlug = loaded.first?.slug
      if !hadExplicitIDs {
        assetIDs = []
      }
      isProgrammaticScopeUpdate = false
      await refreshSelectionSummary()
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

  /// Opens Reports ▸ Optimize from Storage with a backend and optional folder prefix pre-filled.
  public func openFromStorage(backendSlug: String, prefix rawPrefix: String) {
    let normalized =
      rawPrefix.isEmpty ? "" : (rawPrefix.hasSuffix("/") ? rawPrefix : rawPrefix + "/")
    let hintPrefix = normalized.hasSuffix("/") ? String(normalized.dropLast()) : normalized
    isProgrammaticScopeUpdate = true
    defer { isProgrammaticScopeUpdate = false }
    if selectedBackendSlug != backendSlug {
      selectedBackendSlug = backendSlug
    }
    assetIDs = []
    prefix = normalized
    library.set(normalized, forKey: Self.prefixKey(for: backendSlug))
    sourceHint =
      hintPrefix.isEmpty
      ? "Filled in from Storage · \(backendSlug)."
      : "Filled in from Storage · \(backendSlug) · \(hintPrefix)."
    clearMeasurement()
    completions = []
    focusPrefixToken += 1
    scheduleSelectionSummaryRefresh()
  }

  /// Configures Optimize to target an explicit set of asset IDs instead of a prefix.
  public func openForSelection(
    backendSlug: String,
    assetIDs: [Int64],
    sourceHint: String? = nil
  ) {
    isProgrammaticScopeUpdate = true
    defer { isProgrammaticScopeUpdate = false }
    if selectedBackendSlug != backendSlug {
      selectedBackendSlug = backendSlug
    }
    self.assetIDs = assetIDs
    self.sourceHint = sourceHint
    clearMeasurement()
    completions = []
    scheduleSelectionSummaryRefresh()
  }

  public func clearAssetSelection() {
    assetIDs = []
  }

  public func refreshSelectionSummary() async {
    guard let slug = selectedBackendSlug else {
      selectionSummary = nil
      return
    }
    let currentPrefix = effectivePrefix
    let currentIDs = assetIDs
    let summary = try? await ops.selectionSummary(
      backendSlug: slug,
      prefix: currentPrefix,
      assetIDs: currentIDs)
    guard selectedBackendSlug == slug,
      effectivePrefix == currentPrefix,
      assetIDs == currentIDs
    else { return }
    selectionSummary = summary
  }

  public func measure() async {
    await measure(sample: effectiveSampleSize)
  }

  public func measure(sample: Int?) async {
    guard let slug = selectedBackendSlug, !isMeasuring, !isApplying, !isMeasuringSelection else { return }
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
        prefix: effectivePrefix,
        assetIDs: assetIDs,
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
      remainingCount = max(
        0,
        result.report.selection.images - result.report.count(.notSmaller)
          - result.report.count(.tooManyColors))
      lastApply = nil
      allImagesRows = []
      isAllImagesExpanded = false
      reportDetails = try? await ops.loadMeasurementDetails(runID: result.runID)

      let summaryText: String
      if let saved = result.report.estimatedSavedBytes, saved > 0 {
        summaryText =
          "Measured \(result.report.sampled) of \(result.report.selection.images.formatted()) · est. \(PinaxFormat.fileSize(saved)) saved"
      } else {
        summaryText =
          "Measured \(result.report.sampled) of \(result.report.selection.images.formatted()) images"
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

  public func openConfirmSheet() async {
    guard let measurement else { return }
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
    guard let plan = confirmPlan, let originalsURL = originalsFolderURL, !isApplying,
      !migrationLock.isBusy
    else { return }
    confirmPlan = nil
    let scope =
      assetIDs.isEmpty
      ? (prefix.isEmpty ? (selectedBackendSlug ?? "") : prefix)
      : PinaxFormat.count(assetIDs.count, singular: "selected image")
    guard let result = await runApply(plan: plan, originalsURL: originalsURL, scope: scope)
    else { return }
    lastApply = (result, now())
    if let nextPlan = try? await ops.planApply(
      fromRunID: plan.fromRunID, limit: CatalogOptimize.maxPerConfirmation)
    {
      remainingCount = nextPlan.totalRemaining
    } else {
      remainingCount = max(0, remainingCount - result.report.optimized)
    }
  }

  /// Replaces up to one confirmation's worth of `plan`'s images, holding the
  /// migration lock for the run; nil when the lock is taken or the run fails
  /// (`errorMessage` then says why). The page's Optimize button and the
  /// inspector's Replace share it, so both keep the same rules.
  func runApply(
    plan: OptimizeApplyPlan, originalsURL: URL, scope: String? = nil
  ) async -> OptimizeApplyResult? {
    guard !isApplying, migrationLock.take(.optimize) else { return nil }
    isApplying = true
    applyScope = scope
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
      applyScope = nil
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
      return result
    } catch {
      errorMessage = UserFacingErrorMessage.resolve(error)
      activityCenter?.report(
        ActivityItem(text: errorMessage ?? "Optimize failed", phase: .failed),
        from: .optimize)
      await onActivityRefresh?()
      return nil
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

  private func scheduleSelectionSummaryRefresh() {
    summaryTask?.cancel()
    summaryTask = Task { @MainActor [weak self] in
      await self?.refreshSelectionSummary()
    }
  }

  private func populateAllImagesRowsIfReady() {
    guard allImagesRows.isEmpty else { return }
    if let details = reportDetails {
      allImagesRows = OptimizeReportImageRow.makeRows(
        selected: details.selected, measured: details.measured, limit: Self.allImagesRowLimit)
      return
    }
    guard let runID = measurement?.runID else { return }
    Task { @MainActor [weak self] in
      guard let self, let details = try? await self.ops.loadMeasurementDetails(runID: runID) else {
        return
      }
      guard self.measurement?.runID == runID else { return }
      self.reportDetails = details
      if self.isAllImagesExpanded, self.allImagesRows.isEmpty {
        self.allImagesRows = OptimizeReportImageRow.makeRows(
          selected: details.selected, measured: details.measured, limit: Self.allImagesRowLimit)
      }
    }
  }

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

  // MARK: - Library selection

  /// A selection is being measured; Reports ▸ Optimize waits for it.
  public var isMeasuringSelection: Bool {
    selectionRuns.values.contains {
      if case .measuring = $0 { return true }
      return false
    }
  }

  /// Why the popover's Measure and Replace are unavailable now, or nil.
  public var selectionBusyReason: String? {
    if isApplying {
      if let progress = applyProgress, progress.total > 0 {
        return "Optimize is running · \(progress.completed) of \(progress.total). Available when it finishes."
      }
      return "Optimize is running. Available when it finishes."
    }
    if isMeasuring { return "Measuring in Reports. Available when it finishes." }
    if migrationLock.isBusy { return MigrationLock.busyHelp }
    if let otherRun { return Self.otherRunText(otherRun) + " Available when it finishes." }
    return nil
  }

  /// "Optimize is running in another process." or a migration.
  static func otherRunText(_ run: OptimizeActiveRun) -> String {
    run.kind == "optimize"
      ? "Optimize is running in another process." : "A migration is running in another process."
  }

  /// Asks the catalog whether another process is optimizing or migrating.
  public func refreshOtherRun() async {
    let run = await ops.activeRun()
    if otherRun != run { otherRun = run }
  }

  public func selectionRun(for key: OptimizeSelectionKey) -> OptimizeSelectionRun? {
    selectionRuns[key]
  }

  /// Dry-runs every image in `key` — the core's measure, scoped by asset ID.
  /// Nothing in the bucket changes.
  public func measureSelection(_ key: OptimizeSelectionKey) async {
    guard !key.assetIDs.isEmpty, !isMeasuring, !isApplying, !isMeasuringSelection else { return }
    if case .replacing = selectionRuns[key] { return }
    selectionRuns[key] = .measuring(completed: 0, total: key.assetIDs.count)
    selectionResults[key] = nil
    let flag = OptimizeCancellationFlag()
    activeCancellation = flag
    activityCenter?.report(
      .running("Measuring \(key.backendSlug)…", fraction: nil, cancel: "Cancel"),
      from: .optimize)
    await onActivityRefresh?()

    do {
      let result = try await ops.measure(
        backendSlug: key.backendSlug,
        prefix: "",
        assetIDs: key.assetIDs,
        options: CompressionOptions(quality: key.quality),
        sample: nil,
        isCancelled: { flag.isCancelled },
        progress: { [weak self] completed, total in
          Task { @MainActor [weak self] in
            guard let self, case .measuring = self.selectionRuns[key] else { return }
            self.selectionRuns[key] = .measuring(completed: completed, total: total)
          }
        }
      )
      selectionResults[key] = result
      if key.assetIDs.count == 1 {
        imageMeasurements[key] = await imageMeasurement(of: result)
      }
      let outcome = OptimizeSelectionOutcome(runID: result.runID, report: result.report)
      selectionRuns[key] = .measured(outcome)
      activityCenter?.report(
        ActivityItem(
          text: "Measured \(PinaxFormat.count(result.report.selection.images, singular: "image"))",
          phase: .finished, runID: result.runID),
        from: .optimize)
      await onActivityRefresh?()
    } catch is CancellationError {
      selectionRuns[key] = nil
      activityCenter?.report(nil, from: .optimize)
      await onActivityRefresh?()
    } catch {
      let message = UserFacingErrorMessage.resolve(error)
      selectionRuns[key] = .failed(message)
      activityCenter?.report(ActivityItem(text: message, phase: .failed), from: .optimize)
      await onActivityRefresh?()
    }
    activeCancellation = nil
  }

  /// Replaces the measured images that shrink, at most one confirmation's
  /// worth, through the same apply as the page: the Originals folder, the
  /// migration lock and the core's check for a run in another process all
  /// hold.
  public func replaceSelection(_ key: OptimizeSelectionKey) async {
    let runID: Int64
    switch selectionRuns[key] {
    case let .measured(outcome) where outcome.willShrink > 0:
      runID = outcome.runID
    case let .replaced(_, _, remaining, id) where remaining > 0:
      runID = id
    default:
      return
    }
    guard selectionBusyReason == nil, !isMeasuringSelection else { return }
    let previous = selectionRuns[key]
    originalsFolderURL = Self.restoreOriginalsFolder(defaults: library, store: bookmarkStore)
    if originalsFolderURL == nil { chooseOriginals() }
    guard let originals = originalsFolderURL else { return }

    let plan: OptimizeApplyPlan
    do {
      plan = try await ops.planApply(fromRunID: runID, limit: CatalogOptimize.maxPerConfirmation)
    } catch {
      selectionRuns[key] = .failed(UserFacingErrorMessage.resolve(error))
      return
    }
    guard !plan.candidates.isEmpty else {
      selectionRuns[key] = .replaced(optimized: 0, savedBytes: 0, remaining: 0, runID: runID)
      return
    }
    selectionRuns[key] = .replacing(count: plan.candidates.count)
    errorMessage = nil
    let scope = PinaxFormat.count(plan.candidates.count, singular: "image")
    guard let result = await runApply(plan: plan, originalsURL: originals, scope: scope) else {
      selectionRuns[key] = errorMessage.map { .failed($0) } ?? previous
      return
    }
    let report = result.report
    let remaining =
      (try? await ops.planApply(fromRunID: runID, limit: CatalogOptimize.maxPerConfirmation))?
      .totalRemaining ?? max(0, plan.totalRemaining - report.optimized)
    selectionRuns[key] = .replaced(
      optimized: report.optimized, savedBytes: max(0, report.bytesBefore - report.bytesAfter),
      remaining: remaining, runID: runID)
    if key.assetIDs.count == 1, report.optimized > 0, let id = key.assetIDs.first {
      imageReplacements[id] = OptimizeImageReplacement(
        bytesAfter: report.bytesAfter, savedBytes: max(0, report.bytesBefore - report.bytesAfter),
        at: now())
    }
  }

  /// Reports ▸ Optimize scoped to the selection's images, in place of the
  /// prefix. A measurement the popover made at this quality comes along.
  public func openForSelection(_ key: OptimizeSelectionKey) {
    openForSelection(backendSlug: key.backendSlug, assetIDs: key.assetIDs)
    guard quality == key.quality, case .measured = selectionRuns[key],
      let result = selectionResults[key]
    else { return }
    measurement = result
    measuredAt = now()
    remainingCount = max(0, result.report.selection.images - result.report.count(.notSmaller))
    Task { @MainActor [weak self] in
      guard let self, let details = try? await self.ops.loadMeasurementDetails(runID: result.runID),
        self.measurement?.runID == result.runID
      else { return }
      self.reportDetails = details
    }
  }
}

// MARK: - Single image

extension OptimizeModel {
  /// The popover's key for one image at the current quality.
  public func imageKey(backendSlug: String, assetID: Int64) -> OptimizeSelectionKey {
    OptimizeSelectionKey(backendSlug: backendSlug, assetIDs: [assetID], quality: quality)
  }

  public func imageMeasurement(for key: OptimizeSelectionKey) -> OptimizeImageMeasurement? {
    imageMeasurements[key]
  }

  /// Why the image's Measure is unavailable now: another measurement, a
  /// replace of other images, Reports measuring, a migration, or a run in
  /// another process. Nil while this image's own work runs.
  public func imageBusy(for key: OptimizeSelectionKey) -> OptimizeImageBusy? {
    switch selectionRuns[key] {
    case .measuring?, .replacing?: return nil
    default: break
    }
    let wait = "Available when it finishes."
    if isApplying {
      let fromInspector = selectionRuns.values.contains {
        if case .replacing = $0 { return true }
        return false
      }
      let title =
        fromInspector
        ? "Replacing \(applyScope ?? "other images")."
        : applyScope.map { "Optimize Images is running on \($0)." } ?? "Optimize Images is running."
      if let progress = applyProgress, progress.total > 0 {
        return OptimizeImageBusy(
          title: title,
          detail: "\(progress.completed.formatted()) of \(progress.total.formatted()). \(wait)")
      }
      return OptimizeImageBusy(title: title, detail: wait)
    }
    if isMeasuring { return OptimizeImageBusy(title: "Measuring in Reports.", detail: wait) }
    if isMeasuringSelection { return OptimizeImageBusy(title: "Measuring other images.", detail: wait) }
    if migrationLock.isBusy { return OptimizeImageBusy(title: "A migration is running.", detail: wait) }
    if let otherRun { return OptimizeImageBusy(title: Self.otherRunText(otherRun), detail: wait) }
    return nil
  }

  /// The inspector row's trailing words: "Saved 170 kB" once replaced in
  /// this app run, "−25%" once measured at the current quality, else nil.
  public func imageRowSummary(backendSlug: String, assetID: Int64) -> String? {
    if let replaced = imageReplacements[assetID] {
      return "Saved \(PinaxFormat.fileSize(replaced.savedBytes))"
    }
    let key = imageKey(backendSlug: backendSlug, assetID: assetID)
    guard case let .measured(outcome)? = selectionRuns[key], outcome.willShrink > 0,
      let figures = imageMeasurements[key], let percent = figures.savedPercent
    else { return nil }
    return "−\(percent)%"
  }

  /// The one measured event behind a single image's dry run.
  func imageMeasurement(of result: OptimizeDryRunResult) async -> OptimizeImageMeasurement {
    let event = (try? await ops.loadMeasurementDetails(runID: result.runID))?.measured.last
    let savings = result.report.savings
    let before = event?.bytesBefore ?? savings.bytesBefore
    let after: Int64?
    if let event {
      after = event.bytesAfter
    } else {
      after = result.report.count(.smaller) > 0 ? savings.bytesAfter : nil
    }
    let outcome =
      event?.outcome ?? OptimizeOutcome.allCases.first { result.report.count($0) > 0 } ?? .notSmaller
    return OptimizeImageMeasurement(
      outcome: outcome, bytesBefore: before, bytesAfter: after, measuredAt: now())
  }

  /// A new quality makes one image's old measurement wrong: it goes, and
  /// the popover is back to Measure. Work in progress and replacements stay.
  func forgetImageMeasurements(otherThan quality: CompressionQuality) {
    for (key, run) in selectionRuns where key.assetIDs.count == 1 && key.quality != quality {
      switch run {
      case .measured, .failed:
        selectionRuns[key] = nil
        selectionResults[key] = nil
        imageMeasurements[key] = nil
      case .measuring, .replacing, .replaced:
        break
      }
    }
  }
}

/// One image's measurement: what the copy would weigh and why it would or
/// would not replace the file.
public struct OptimizeImageMeasurement: Equatable, Sendable {
  public let outcome: OptimizeOutcome
  public let bytesBefore: Int64
  /// The copy's size; nil when it was never made.
  public let bytesAfter: Int64?
  public let measuredAt: Date

  public init(
    outcome: OptimizeOutcome, bytesBefore: Int64, bytesAfter: Int64?, measuredAt: Date
  ) {
    self.outcome = outcome
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
    self.measuredAt = measuredAt
  }

  /// The share saved, rounded: 25 for a quarter.
  public var savedPercent: Int? {
    guard let bytesAfter, bytesBefore > 0 else { return nil }
    return Int((Double(bytesBefore - bytesAfter) / Double(bytesBefore) * 100).rounded())
  }
}

/// One image replaced in this app run.
public struct OptimizeImageReplacement: Equatable, Sendable {
  public let bytesAfter: Int64
  public let savedBytes: Int64
  public let at: Date

  public init(bytesAfter: Int64, savedBytes: Int64, at: Date) {
    self.bytesAfter = bytesAfter
    self.savedBytes = savedBytes
    self.at = at
  }
}

/// Why one image's Measure waits: a title and a quiet line.
public struct OptimizeImageBusy: Equatable, Sendable {
  public let title: String
  public let detail: String
}

// MARK: - Library selection scope

/// What the inspector's Optimize popover measures: one backend's images in a
/// Library selection, at one quality. A new quality is a new key, so an old
/// result never stands for it.
public struct OptimizeSelectionKey: Hashable, Sendable {
  public let backendSlug: String
  /// Sorted, so the same images in another order are the same key.
  public let assetIDs: [Int64]
  public let quality: CompressionQuality

  public init(backendSlug: String, assetIDs: [Int64], quality: CompressionQuality) {
    self.backendSlug = backendSlug
    self.assetIDs = assetIDs.sorted()
    self.quality = quality
  }
}

/// A selection's measurement, as the popover words it.
public struct OptimizeSelectionOutcome: Equatable, Sendable {
  public let runID: Int64
  public let willShrink: Int
  public let savedBytes: Int64
  public let alreadySmall: Int
  /// Measured images left alone for another reason (unreadable, missing, …).
  public let skipped: Int

  public init(runID: Int64, report: OptimizeReport) {
    self.runID = runID
    willShrink = report.count(.smaller)
    savedBytes = max(0, report.savings.bytesBefore - report.savings.bytesAfter)
    alreadySmall = report.count(.notSmaller)
    skipped = max(0, report.selection.images - willShrink - alreadySmall)
  }

  /// The Replace button's figure: at most one confirmation's worth.
  public var replaceCount: Int { min(willShrink, CatalogOptimize.maxPerConfirmation) }
}

/// Where a selection's measurement stands.
public enum OptimizeSelectionRun: Equatable, Sendable {
  case measuring(completed: Int, total: Int)
  case measured(OptimizeSelectionOutcome)
  case replacing(count: Int)
  /// `remaining` still shrink after this confirmation (over the per-run cap).
  case replaced(optimized: Int, savedBytes: Int64, remaining: Int, runID: Int64)
  case failed(String)
}
