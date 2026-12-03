import CatalogCore
import Combine
import Foundation

/// Whether there is anywhere to upload to. Not yet read counts as `some`
/// wherever a wrong guess would flash.
public enum BackendPresence: Equatable, Sendable {
  case unknown, none, some
}

/// One group of skipped PicGo records, keyed by `PicGoSkipReason`.
public struct PicGoSkippedGroup: Identifiable, Equatable, Sendable {
  public let reason: String
  public let title: String
  public let subtitle: String
  public let count: Int
  public var id: String { reason }

  public static func groups(
    from skipped: [PicGoImportSkipped], publicURL: String
  ) -> [PicGoSkippedGroup] {
    guard !skipped.isEmpty else { return [] }
    let byReason = Dictionary(grouping: skipped, by: \.reason)
    let knownOrder = [
      PicGoSkipReason.prefixMismatch,
      PicGoSkipReason.notFound,
      PicGoSkipReason.forbidden,
      PicGoSkipReason.fetchFailed,
      PicGoSkipReason.lengthMismatch,
    ]
    let unknownReasons = byReason.keys.filter { !knownOrder.contains($0) }.sorted()
    var result: [PicGoSkippedGroup] = []
    for reason in knownOrder + unknownReasons {
      guard let items = byReason[reason], !items.isEmpty else { continue }
      result.append(
        PicGoSkippedGroup(
          reason: reason,
          title: title(for: reason, publicURL: publicURL),
          subtitle: sampleNames(for: items),
          count: items.count))
    }
    return result
  }

  private static func title(for reason: String, publicURL: String) -> String {
    switch reason {
    case PicGoSkipReason.prefixMismatch:
      return publicURL.isEmpty ? "Not under the public URL" : "Not under \(publicURL)"
    case PicGoSkipReason.notFound:
      return "Not in the bucket"
    case PicGoSkipReason.forbidden:
      return "Access denied"
    case PicGoSkipReason.fetchFailed:
      return "Couldn’t download"
    case PicGoSkipReason.lengthMismatch:
      return "Size doesn’t match"
    default:
      return reason
    }
  }

  private static func sampleNames(for items: [PicGoImportSkipped]) -> String {
    let names = items.prefix(2).map { displayName(for: $0.url) }
    switch items.count {
    case 1:
      return names[0]
    case 2:
      return "\(names[0]), \(names[1])"
    default:
      return "\(names[0]), \(names[1]) and \(items.count - 2) more"
    }
  }

  static func displayName(for urlString: String) -> String {
    guard let url = URL(string: urlString) else { return urlString }
    let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return path.isEmpty ? urlString : path
  }
}

/// State of the PicGo gallery import page inside the first-run setup sheet.
public struct PicGoGalleryState: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case checking(PicGoImportProgress?)
    case ready(PicGoImportResult)
    case importing(PicGoImportProgress?, expectedTotal: Int)
    case done(PicGoImportResult)
    case readError(String)
    case importError(String, previousDryRun: PicGoImportResult)
  }

  public var source: URL
  public var phase: Phase = .checking(nil)
  public var isSkippedExpanded = false

  public init(source: URL, phase: Phase = .checking(nil), isSkippedExpanded: Bool = false) {
    self.source = source
    self.phase = phase
    self.isSkippedExpanded = isSkippedExpanded
  }

  public var isImporting: Bool {
    if case .importing = phase { return true }
    return false
  }

  public var isDone: Bool {
    if case .done = phase { return true }
    return false
  }
}

/// The main window's first-run flow: No Bucket Connected, the backend form
/// and check, an optional PicGo gallery import, then an optional first project.
@MainActor
public final class FirstRunModel: ObservableObject {
  public struct AddedBackend: Equatable, Sendable {
    public let slug: String
    public let hasImages: Bool
    public let isFromPicGo: Bool
    public let publicURL: String
    public let hasExistingProjects: Bool
    public let didImportPicGo: Bool

    public init(
      slug: String,
      hasImages: Bool,
      isFromPicGo: Bool,
      publicURL: String = "",
      hasExistingProjects: Bool = false,
      didImportPicGo: Bool = false
    ) {
      self.slug = slug
      self.hasImages = hasImages
      self.isFromPicGo = isFromPicGo
      self.publicURL = publicURL
      self.hasExistingProjects = hasExistingProjects
      self.didImportPicGo = didImportPicGo
    }

    func withDidImportPicGo(_ imported: Bool) -> AddedBackend {
      AddedBackend(
        slug: slug,
        hasImages: hasImages,
        isFromPicGo: isFromPicGo,
        publicURL: publicURL,
        hasExistingProjects: hasExistingProjects,
        didImportPicGo: imported)
    }
  }

  public enum Stage: Equatable, Sendable {
    /// No Bucket Connected, in the gallery's own empty place.
    case start
    case connect
    case picGoGallery(AddedBackend)
    case project(AddedBackend)
  }

  @Published public private(set) var stage: Stage = .start
  @Published public private(set) var picGoConfig: PicGoS3Config?
  @Published public private(set) var picGoGallery: PicGoGalleryState?
  @Published public private(set) var picGoImportActivity: ActivityItem?
  @Published public var projectName = "" { didSet { projectError = nil } }
  @Published public var projectKeyPrefix = "" { didSet { projectError = nil } }
  @Published public private(set) var projectError: String?
  @Published public private(set) var isCreatingProject = false

  public let setup: BackendSetupModel
  public let defaultPicGoGallerySource: URL

  var presence: BackendPresence = .unknown {
    didSet {
      guard presence != oldValue else { return }
      // Added in Settings meanwhile, or removed there again.
      if presence == .some, stage == .connect, !setup.isSaving { leave() }
      if presence == .none, stage != .connect { leave() }
    }
  }

  /// The app's readers of the backends read them again.
  var onBackendAdded: ((String) async -> Void)?
  /// After a PicGo gallery import writes assets, reload the gallery and activity panel.
  var onPicGoImported: (() async -> Void)?
  /// The slugs of the catalog's projects.
  var projectSlugs: (() -> [String])?
  var createProject: ((NewProjectDraft) async throws -> Void)?
  /// Settings ▸ Backends on this backend (the view opens the window).
  var onShowBackend: ((String) -> Void)?

  private let loadPicGoConfig: @Sendable () -> PicGoS3Config?
  private let picGoImporter: (any PicGoGalleryImporting)?
  private let picGoGalleryExists: @Sendable (URL) -> Bool
  private let choosePicGoGallerySource: @MainActor (URL) -> URL?
  private var picGoGalleryTask: Task<Void, Never>?
  private var picGoGalleryGeneration = 0

  public init(
    setup: BackendSetupModel,
    loadPicGoConfig: @escaping @Sendable () -> PicGoS3Config? = FirstRunModel.homePicGoConfig,
    picGoImporter: (any PicGoGalleryImporting)? = nil,
    picGoGallerySource: URL = PicGoGalleryOpenPanel.defaultSource,
    picGoGalleryExists: @escaping @Sendable (URL) -> Bool = {
      FileManager.default.fileExists(atPath: $0.path)
    },
    choosePicGoGallerySource: @escaping @MainActor (URL) -> URL? = PicGoGalleryOpenPanel.choose
  ) {
    self.setup = setup
    self.loadPicGoConfig = loadPicGoConfig
    self.picGoImporter = picGoImporter
    self.defaultPicGoGallerySource = picGoGallerySource
    self.picGoGalleryExists = picGoGalleryExists
    self.choosePicGoGallerySource = choosePicGoGallerySource
    setup.onAdded = { [weak self] slug, report in await self?.backendAdded(slug, report) }
  }

  /// `~/.picgo/config.json`, if it has an S3 store.
  @Sendable nonisolated public static func homePicGoConfig() -> PicGoS3Config? {
    try? PicGoS3Config(
      contentsOf: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".picgo/config.json"))
  }

  // MARK: - Start

  public func lookForPicGo() async {
    let load = loadPicGoConfig
    picGoConfig = await Task.detached { load() }.value
  }

  public func connect() {
    guard presence == .none, stage != .connect else { return }
    if setup.isFromPicGo { setup.reset() }
    openConnect()
  }

  public func importFromPicGo() {
    guard let picGoConfig, presence == .none else { return }
    setup.fill(from: picGoConfig)
    openConnect()
  }

  private func openConnect() {
    guard presence == .none, stage != .connect else { return }
    stage = .connect
    if setup[.endpoint].isEmpty { setup.focusRequest = .endpoint }
    Task { await setup.prepare() }
  }

  public var isImportingPicGo: Bool {
    picGoGallery?.isImporting == true
  }

  /// Saving a backend, importing PicGo's gallery, or creating the first
  /// project: the sheet stays open.
  public var isBusy: Bool {
    setup.isSaving || isImportingPicGo || isCreatingProject
  }

  /// Cancel on the form: closes the sheet, clears the secret, and keeps the
  /// other fields for the next time.
  public func cancel() {
    guard stage == .connect, setup.step == .form, !isBusy else { return }
    leave()
  }

  /// Closing the sheet: refused while a backend, gallery import, or project
  /// is in flight.
  public func dismiss() {
    guard !isBusy else { return }
    leave()
  }

  /// Another place was chosen, or the window closed.
  public func leave() {
    cancelPicGoGalleryTask()
    picGoGallery = nil
    setup.leave()
    stage = .start
  }

  // MARK: - PicGo gallery

  private func backendAdded(_ slug: String, _ report: BackendCheckReport?) async {
    let publicURL = setup[.publicURL]
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let hasExistingProjects = projectSlugs?().isEmpty == false
    let added = AddedBackend(
      slug: slug,
      hasImages: report?.bucketHasImages == true,
      isFromPicGo: setup.isFromPicGo,
      publicURL: publicURL,
      hasExistingProjects: hasExistingProjects,
      didImportPicGo: false)
    projectName = ""
    projectKeyPrefix = ""
    // Decide the next page before reloading backends so the gallery behind the
    // sheet never flashes between pages.
    let offersPicGoGallery =
      stage == .connect
      && added.isFromPicGo
      && picGoImporter != nil
      && picGoGalleryExists(defaultPicGoGallerySource)
    let offersProject = stage == .connect && !hasExistingProjects
    if offersPicGoGallery {
      picGoGallery = PicGoGalleryState(source: defaultPicGoGallerySource)
      stage = .picGoGallery(added)
    } else if offersProject {
      stage = .project(added)
    }
    await onBackendAdded?(slug)
    if !offersPicGoGallery && !offersProject { stage = .start }
    setup.leave()
    if offersPicGoGallery {
      startPicGoDryRun()
    }
  }

  public func togglePicGoSkippedExpanded() {
    picGoGallery?.isSkippedExpanded.toggle()
  }

  public func choosePicGoGallery() {
    guard case .picGoGallery = stage, let current = picGoGallery,
      !current.isImporting, !current.isDone
    else { return }
    guard let chosen = choosePicGoGallerySource(current.source) else { return }
    picGoGallery = PicGoGalleryState(source: chosen)
    startPicGoDryRun()
  }

  public func startPicGoDryRun() {
    guard case let .picGoGallery(added) = stage,
      let importer = picGoImporter,
      let source = picGoGallery?.source
    else { return }
    cancelPicGoGalleryTask()
    let generation = picGoGalleryGeneration
    picGoGallery?.phase = .checking(nil)
    picGoGallery?.isSkippedExpanded = false
    picGoGalleryTask = Task { [weak self] in
      do {
        let result = try await importer.run(
          source: source, backendSlug: added.slug, dryRun: true, recordRun: false
        ) { [weak self] progress in
          Task { @MainActor [weak self] in
            self?.notePicGoDryRunProgress(progress, generation: generation)
          }
        }
        guard let self, self.picGoGalleryGeneration == generation else { return }
        self.picGoGallery?.phase = .ready(result)
      } catch is CancellationError {
        return
      } catch {
        guard let self, self.picGoGalleryGeneration == generation else { return }
        self.picGoGallery?.phase = .readError(Self.readErrorMessage(for: error))
      }
    }
  }

  private func notePicGoDryRunProgress(_ progress: PicGoImportProgress, generation: Int) {
    guard picGoGalleryGeneration == generation else { return }
    if case .checking = picGoGallery?.phase {
      picGoGallery?.phase = .checking(progress)
    }
  }

  public func startPicGoImport() {
    guard case .picGoGallery = stage, !isImportingPicGo else { return }
    picGoGalleryTask = Task { [weak self] in
      await self?.runPicGoImport()
    }
  }

  public func runPicGoImport() async {
    guard case let .picGoGallery(added) = stage,
      let importer = picGoImporter,
      let state = picGoGallery,
      !state.isImporting
    else { return }
    let previousDryRun: PicGoImportResult
    switch state.phase {
    case let .ready(result) where result.imported > 0:
      previousDryRun = result
    case let .importError(_, dryRun):
      previousDryRun = dryRun
    default:
      return
    }
    picGoGalleryGeneration += 1
    let generation = picGoGalleryGeneration
    let expectedTotal = previousDryRun.imported
    picGoGallery?.phase = .importing(nil, expectedTotal: expectedTotal)
    picGoImportActivity = .running(
      Self.importActivityText(completed: 0, total: expectedTotal),
      fraction: expectedTotal > 0 ? 0 : nil)
    do {
      let result = try await importer.run(
        source: state.source, backendSlug: added.slug, dryRun: false, recordRun: true
      ) { [weak self] progress in
        Task { @MainActor [weak self] in
          self?.notePicGoImportProgress(
            progress, expectedTotal: expectedTotal, generation: generation)
        }
      }
      guard picGoGalleryGeneration == generation else { return }
      picGoGallery?.phase = .done(result)
      picGoImportActivity = ActivityItem(
        text: Self.importedActivityText(result.imported), phase: .finished)
      await onPicGoImported?()
    } catch {
      guard picGoGalleryGeneration == generation else { return }
      let message = UserFacingErrorMessage.resolve(error)
      picGoGallery?.phase = .importError(message, previousDryRun: previousDryRun)
      picGoImportActivity = ActivityItem(text: message, phase: .failed)
    }
  }

  private func notePicGoImportProgress(
    _ progress: PicGoImportProgress, expectedTotal: Int, generation: Int
  ) {
    guard picGoGalleryGeneration == generation else { return }
    if case .importing = picGoGallery?.phase {
      picGoGallery?.phase = .importing(progress, expectedTotal: expectedTotal)
      let fraction = progress.total > 0 ? Double(progress.completed) / Double(progress.total) : nil
      picGoImportActivity = .running(
        Self.importActivityText(completed: progress.completed, total: progress.total),
        fraction: fraction)
    }
  }

  public func retryPicGoGallery() {
    guard case .picGoGallery = stage, let phase = picGoGallery?.phase else { return }
    switch phase {
    case .readError:
      startPicGoDryRun()
    case .importError:
      startPicGoImport()
    default:
      break
    }
  }

  public func skipPicGoGallery() {
    guard case let .picGoGallery(added) = stage, !isImportingPicGo else { return }
    cancelPicGoGalleryTask()
    picGoGallery = nil
    if added.hasExistingProjects {
      leave()
    } else {
      stage = .project(added.withDidImportPicGo(false))
    }
  }

  public func continueAfterPicGoGallery() {
    guard case let .picGoGallery(added) = stage, !isImportingPicGo else { return }
    let didImport = picGoGallery?.isDone == true
    cancelPicGoGalleryTask()
    picGoGallery = nil
    if added.hasExistingProjects {
      leave()
    } else {
      stage = .project(added.withDidImportPicGo(didImport))
    }
  }

  private func cancelPicGoGalleryTask() {
    picGoGalleryGeneration += 1
    picGoGalleryTask?.cancel()
    picGoGalleryTask = nil
  }

  private static func readErrorMessage(for error: any Error) -> String {
    if error is PicGoGalleryError {
      return SetupCopy.picGoGalleryNotAGallery
    }
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain && nsError.code == 3840 {
      return SetupCopy.picGoGalleryNotAGallery
    }
    return UserFacingErrorMessage.resolve(error)
  }

  static func importActivityText(completed: Int, total: Int) -> String {
    guard total > 0 else { return "Importing from PicGo…" }
    return "Importing from PicGo · \(completed) of \(total)"
  }

  static func importedActivityText(_ count: Int) -> String {
    let noun = count == 1 ? "image" : "images"
    return "Imported \(count) \(noun) from PicGo"
  }

  // MARK: - First project

  public var canCreateProject: Bool {
    !projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isCreatingProject
  }

  public func submitProject() async {
    guard case let .project(added) = stage, canCreateProject else { return }
    let name = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    isCreatingProject = true
    defer { isCreatingProject = false }
    do {
      try await createProject?(
        NewProjectDraft(
          slug: BackendValidation.suggestedSlug(
            forBucket: name, existing: projectSlugs?() ?? [], fallback: "project"),
          name: name, keyPrefix: projectKeyPrefix, backendSlug: added.slug))
      if stage == .project(added) { stage = .start }
    } catch {
      projectError = UserFacingErrorMessage.resolve(error)
    }
  }

  public func skipProject() {
    guard !isCreatingProject else { return }
    leave()
  }

  public func showBackend() {
    if case let .project(added) = stage { onShowBackend?(added.slug) }
  }
}
