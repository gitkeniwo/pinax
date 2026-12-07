import CatalogCore
import Foundation
import GRDB

// MARK: - Service

public enum MissingObjectsError: Error, Equatable, CustomStringConvertible {
  case credentialsNotConfigured(String)

  public var description: String {
    switch self {
    case .credentialsNotConfigured:
      return MissingObjectsRowContent.missingCredentialsText
    }
  }
}

/// Checks a backend's catalog and pending deletions against S3 via `HEAD`
/// only, and removes confirmed-404 unused records from the local catalog.
public protocol MissingObjectsChecking: Sendable {
  func check(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsReport

  func loadMissingListing(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsListing

  func remove(_ records: [MissingRemovableRecord]) async throws -> MissingRemovalResult
}

extension MissingObjectsChecking {
  public func loadMissingListing(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsListing {
    let report = try await check(backendSlug: backendSlug, progress: progress)
    return MissingObjectsListing(
      backendSlug: report.backendSlug,
      bucket: report.bucket,
      urlPrefix: "",
      checkedCount: report.checkedCount,
      records: [],
      unverified: report.unverified,
      projectSources: [:],
      cancelled: report.cancelled
    )
  }
}

public struct CatalogMissingObjectsChecker: MissingObjectsChecking {
  public typealias CredentialsLoader = @Sendable (Backend) throws -> BackendCredentials?
  public typealias HeadCheckerFactory =
    @Sendable (Backend, BackendCredentials) -> any ObjectHeadChecking

  private let database: DatabasePool
  private let loadCredentials: CredentialsLoader
  private let headCheckerFactory: HeadCheckerFactory
  private let maxConcurrency: Int

  public init(
    database: DatabasePool,
    loadCredentials: @escaping CredentialsLoader = { backend in
      backend.keychainRef.isEmpty ? nil : try CredentialStore().load(for: backend.keychainRef)
    },
    headCheckerFactory: @escaping HeadCheckerFactory = { backend, credentials in
      S3MissingObjectChecker(backend: backend, credentials: credentials)
    },
    maxConcurrency: Int = 8
  ) {
    self.database = database
    self.loadCredentials = loadCredentials
    self.headCheckerFactory = headCheckerFactory
    self.maxConcurrency = maxConcurrency
  }

  public func check(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsReport {
    let (backend, credentials) = try await loadBackendAndCredentials(slug: backendSlug)
    let checker = headCheckerFactory(backend, credentials)
    return try await CatalogMissingObjects.check(
      backend: backend,
      checker: checker,
      in: database,
      maxConcurrency: maxConcurrency,
      progress: progress
    )
  }

  public func loadMissingListing(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsListing {
    let (backend, credentials) = try await loadBackendAndCredentials(slug: backendSlug)
    let checker = headCheckerFactory(backend, credentials)
    return try await CatalogMissingObjects.checkActive(
      backend: backend,
      checker: checker,
      in: database,
      maxConcurrency: maxConcurrency,
      progress: progress
    )
  }

  private func loadBackendAndCredentials(slug backendSlug: String) async throws -> (
    Backend, BackendCredentials
  ) {
    let database = database
    let loadCredentials = loadCredentials
    return try await Task.detached {
      let backend = try CatalogConfiguration.backend(slug: backendSlug, in: database)
      guard let credentials = try loadCredentials(backend) else {
        throw MissingObjectsError.credentialsNotConfigured(backendSlug)
      }
      return (backend, credentials)
    }.value
  }

  public func remove(_ records: [MissingRemovableRecord]) async throws -> MissingRemovalResult {
    try await CatalogMissingObjects.remove(records, in: database)
  }
}

// MARK: - State

public enum MissingObjectsState: Equatable, Sendable {
  case notChecked
  case checking(completed: Int, total: Int)
  case checked(MissingObjectsReport)
  case removed(result: MissingRemovalResult, remaining: MissingObjectsReport)
  case failed(String)
}

// MARK: - Pure Row Presentation Data

/// Settings ▸ Backends ▸ <backend> ▸ Tools ▸ Missing objects, as pure data.
public struct MissingObjectsRowContent: Equatable, Sendable {
  public struct StatusLine: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
      case spinner
      case success
      case warning
      case error
      case note
    }

    public let tone: Tone
    public let text: String

    public init(tone: Tone, text: String) {
      self.tone = tone
      self.text = text
    }
  }

  public static let title = "Missing objects"
  public static let subtitle = "Library records whose files are no longer in the bucket."
  public static let missingCredentialsText =
    "Configure credentials before checking objects in this backend."

  public var statusLines: [StatusLine] = []
  /// 0…1 while checking; nil in all other states.
  public var progress: Double?
  public var checkTitle: String?
  public var checkEnabled = false
  public var showsCancel = false
  public var showsReview = false

  public static func make(
    state: MissingObjectsState,
    bucket: String,
    credentialsConfigured: Bool,
    canCheck: Bool
  ) -> Self {
    var content = Self()
    let readyToCheck = canCheck && credentialsConfigured

    switch state {
    case .notChecked:
      content.checkTitle = "Check"
      content.checkEnabled = readyToCheck
      if !credentialsConfigured {
        content.statusLines = [StatusLine(tone: .note, text: missingCredentialsText)]
      }

    case let .checking(completed, total):
      let text =
        total > 0
        ? "Checking \(bucket)… \(completed.formatted()) of \(total.formatted())"
        : "Checking \(bucket)…"
      content.statusLines = [StatusLine(tone: .spinner, text: text)]
      content.progress = total > 0 ? min(1, max(0, Double(completed) / Double(total))) : 0
      content.showsCancel = true

    case let .checked(report):
      content.checkTitle = "Check Again"
      content.checkEnabled = readyToCheck
      if report.hasFindings {
        content.statusLines = [
          StatusLine(tone: .warning, text: findingsSummary(report, bucket: bucket))
        ]
        content.showsReview = true
      } else {
        content.statusLines = [
          StatusLine(tone: .success, text: allPresentSummary(report.checkedCount, bucket: bucket))
        ]
      }

    case let .removed(result, remaining):
      content.checkTitle = "Check Again"
      content.checkEnabled = readyToCheck
      content.statusLines = [
        StatusLine(
          tone: .success,
          text: "Removed \(PinaxFormat.count(result.totalRemoved, singular: "record"))."
        )
      ]
      if let keptLine = keptSummary(remaining) {
        content.statusLines.append(StatusLine(tone: .warning, text: keptLine))
      }
      content.showsReview = remaining.hasFindings

    case let .failed(message):
      content.checkTitle = "Check"
      content.checkEnabled = readyToCheck
      content.statusLines = [StatusLine(tone: .error, text: message)]
    }

    return content
  }

  static func allPresentSummary(_ checkedCount: Int, bucket: String) -> String {
    switch checkedCount {
    case 0:
      return "No library records for \(bucket)."
    case 1:
      return "1 record is in \(bucket)."
    default:
      return "All \(checkedCount.formatted()) records are in \(bucket)."
    }
  }

  static func findingsSummary(_ report: MissingObjectsReport, bucket: String) -> String {
    if report.missingCount > 0 {
      var parts = ["\(report.missingCount.formatted()) missing in \(bucket)"]
      if !report.skippedUsed.isEmpty {
        parts.append("\(report.skippedUsed.count.formatted()) still used in docs")
      } else if !report.unverified.isEmpty {
        parts.append("\(report.unverified.count.formatted()) could not be verified")
      }
      return parts.joined(separator: " · ")
    }
    return "\(report.unverified.count.formatted()) could not be verified in \(bucket)"
  }

  static func keptSummary(_ remaining: MissingObjectsReport) -> String? {
    if !remaining.skippedUsed.isEmpty && !remaining.unverified.isEmpty {
      return
        "Kept \(remaining.skippedUsed.count.formatted()) still used in docs · \(remaining.unverified.count.formatted()) could not be verified."
    }
    if !remaining.skippedUsed.isEmpty {
      return "Kept \(remaining.skippedUsed.count.formatted()) still used in docs."
    }
    if !remaining.unverified.isEmpty {
      return "Kept \(remaining.unverified.count.formatted()) could not be verified."
    }
    if !remaining.removable.isEmpty {
      return "Kept \(PinaxFormat.count(remaining.removable.count, singular: "record"))."
    }
    return nil
  }
}

// MARK: - Review Sheet Pure Presentation Data

/// Pure data derived from a `MissingObjectsReport` for `MissingObjectsReviewSheet`.
public struct MissingObjectsReviewContent: Equatable, Sendable {
  public static let maxCollapsedReferences = 2

  public let title: String
  public let subtitle: String
  public let bucket: String
  public let backendSlug: String
  public let isNothingToRemove: Bool
  public let willRemoveDetail: String?
  public let removeButtonTitle: String?
  public let copyPathsText: String

  public static func make(report: MissingObjectsReport) -> Self {
    let isNothingToRemove = report.removable.isEmpty

    let title: String
    if report.missingCount > 0 {
      title =
        "\(PinaxFormat.count(report.missingCount, singular: "Record")) Missing from \(report.bucket)"
    } else {
      title =
        "Could Not Verify \(PinaxFormat.count(report.unverified.count, singular: "Record")) in \(report.bucket)"
    }

    let subtitle: String
    if !isNothingToRemove {
      subtitle =
        "The bucket says these files are gone (HEAD 404). Removing only cleans up the library; the bucket isn’t touched."
    } else if !report.skippedUsed.isEmpty {
      let subject: String
      switch report.skippedUsed.count {
      case 1: subject = "It is"
      case 2: subject = "Both are"
      default: subject = "All \(report.skippedUsed.count.formatted()) are"
      }
      subtitle =
        "Nothing to remove yet. \(subject) still used in documents; fix those links, then check again."
    } else {
      subtitle =
        "Nothing to remove yet. Pinax couldn’t verify these files in the bucket; check your connection or permissions, then check again."
    }

    var detailParts: [String] = []
    if report.removableCatalogCount > 0 {
      detailParts.append(PinaxFormat.count(report.removableCatalogCount, singular: "record"))
    }
    if report.removablePendingCount > 0 {
      detailParts.append("\(report.removablePendingCount.formatted()) unfinished deletion")
    }
    let willRemoveDetail = detailParts.isEmpty ? nil : detailParts.joined(separator: ", ")

    let removeButtonTitle =
      isNothingToRemove
      ? nil
      : "Remove \(PinaxFormat.count(report.removable.count, singular: "Record"))"

    return Self(
      title: title,
      subtitle: subtitle,
      bucket: report.bucket,
      backendSlug: report.backendSlug,
      isNothingToRemove: isNothingToRemove,
      willRemoveDetail: willRemoveDetail,
      removeButtonTitle: removeButtonTitle,
      copyPathsText: report.affectedCopyPaths.joined(separator: "\n")
    )
  }

  public static func statusBadge(for kind: MissingRemovableRecord.Kind) -> String {
    switch kind {
    case .asset(_, .archived):
      return "Archived"
    case .asset(_, .active):
      return "Active"
    case .pendingDeletion:
      return "Unfinished deletion"
    }
  }

  /// Splits `references` into the visible slice and the hidden overflow count.
  public static func visibleReferences(
    _ references: [MissingDocumentReference],
    expanded: Bool
  ) -> (visible: [MissingDocumentReference], hiddenCount: Int) {
    if expanded || references.count <= maxCollapsedReferences {
      return (references, 0)
    }
    return (
      Array(references.prefix(maxCollapsedReferences)),
      references.count - maxCollapsedReferences
    )
  }
}

// MARK: - Model

@MainActor
public final class MissingObjectsModel: ObservableObject {
  @Published public private(set) var state: MissingObjectsState = .notChecked
  @Published public private(set) var isReviewPresented = false
  @Published public private(set) var isRemoving = false
  @Published public private(set) var removalError: String?

  /// Invoked after local records are removed so the gallery can evict caches
  /// and refresh its views.
  public var onRemoved: ((Set<String>) -> Void)?

  private let checker: (any MissingObjectsChecking)?
  private var checkTask: Task<Void, Never>?
  private var generation = 0
  private var stateBeforeCheck: MissingObjectsState = .notChecked
  private var runs = 0

  /// Whether a check or a removal has not returned yet. `state` forgets one
  /// that was cancelled or left behind for another backend.
  var isRunning: Bool { runs > 0 }

  public init(checker: (any MissingObjectsChecking)?) {
    self.checker = checker
  }

  public var canCheck: Bool { checker != nil }

  public var isBusy: Bool {
    if isRemoving { return true }
    if case .checking = state { return true }
    return false
  }

  public var reviewReport: MissingObjectsReport? {
    switch state {
    case let .checked(report):
      return report.hasFindings ? report : nil
    case let .removed(_, remaining):
      return remaining.hasFindings ? remaining : nil
    default:
      return nil
    }
  }

  public func check(backendSlug: String) async {
    guard let checker, !isBusy else { return }
    isReviewPresented = false
    removalError = nil
    stateBeforeCheck = state
    generation += 1
    let current = generation
    state = .checking(completed: 0, total: 0)
    runs += 1
    defer { runs -= 1 }

    let task = Task { [weak self] in
      guard let self else { return }
      do {
        let report = try await checker.check(
          backendSlug: backendSlug,
          progress: { [weak self] progress in
            Task { @MainActor in
              self?.apply(progress, generation: current)
            }
          }
        )
        guard current == self.generation else { return }
        if report.cancelled || Task.isCancelled {
          self.state = self.stateBeforeCheck
        } else {
          self.state = .checked(report)
        }
      } catch is CancellationError {
        guard current == self.generation else { return }
        self.state = self.stateBeforeCheck
      } catch {
        guard current == self.generation else { return }
        if Task.isCancelled {
          self.state = self.stateBeforeCheck
        } else {
          self.state = .failed(Self.message(for: error))
        }
      }
      if current == self.generation {
        self.checkTask = nil
      }
    }
    checkTask = task
    await task.value
  }

  public func cancelCheck() {
    guard case .checking = state else { return }
    generation += 1
    checkTask?.cancel()
    checkTask = nil
    state = stateBeforeCheck
  }

  public func openReview() {
    guard !isBusy, reviewReport != nil else { return }
    removalError = nil
    isReviewPresented = true
  }

  public func dismissReview() {
    guard !isRemoving else { return }
    isReviewPresented = false
    removalError = nil
  }

  public func removeMissing() async {
    guard let checker, !isRemoving, let report = reviewReport, !report.removable.isEmpty else {
      return
    }
    isRemoving = true
    removalError = nil
    generation += 1
    let current = generation
    runs += 1
    defer {
      runs -= 1
      isRemoving = false
    }

    do {
      let result = try await checker.remove(report.removable)
      guard current == generation else { return }
      let remaining = report.removing(result)
      isReviewPresented = false
      state = .removed(result: result, remaining: remaining)
      if result.totalRemoved > 0 {
        onRemoved?(result.removedSha256s)
      }
    } catch {
      guard current == generation else { return }
      removalError = Self.message(for: error)
    }
  }

  /// Another backend was selected: cancel any check and clear prior results.
  public func reset() {
    checkTask?.cancel()
    checkTask = nil
    generation += 1
    isReviewPresented = false
    isRemoving = false
    removalError = nil
    stateBeforeCheck = .notChecked
    state = .notChecked
  }

  private func apply(_ progress: MissingObjectsProgress, generation current: Int) {
    guard current == generation, case .checking = state else { return }
    state = .checking(completed: progress.completed, total: progress.total)
  }

  static func message(for error: Error) -> String {
    if let error = error as? MissingObjectsError {
      return error.description
    }
    return UserFacingErrorMessage.resolve(error)
  }
}
