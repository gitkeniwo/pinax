import CatalogCore
import Combine
import Foundation

/// Whether there is anywhere to upload to. Not yet read counts as `some`
/// wherever a wrong guess would flash.
public enum BackendPresence: Equatable, Sendable {
  case unknown, none, some
}

/// The main window's first-run flow: No Bucket Connected, the backend form
/// and check, then an optional first project.
@MainActor
public final class FirstRunModel: ObservableObject {
  public struct AddedBackend: Equatable, Sendable {
    public let slug: String
    public let hasImages: Bool
    public let isFromPicGo: Bool
  }

  public enum Stage: Equatable, Sendable {
    /// No Bucket Connected, in the gallery's own empty place.
    case start
    case connect
    case project(AddedBackend)
  }

  @Published public private(set) var stage: Stage = .start
  @Published public private(set) var picGoConfig: PicGoS3Config?
  @Published public var projectName = "" { didSet { projectError = nil } }
  @Published public var projectKeyPrefix = "" { didSet { projectError = nil } }
  @Published public private(set) var projectError: String?
  @Published public private(set) var isCreatingProject = false

  public let setup: BackendSetupModel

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
  /// The slugs of the catalog's projects.
  var projectSlugs: (() -> [String])?
  var createProject: ((NewProjectDraft) async throws -> Void)?
  /// Settings ▸ Backends on this backend (the view opens the window).
  var onShowBackend: ((String) -> Void)?

  private let loadPicGoConfig: @Sendable () -> PicGoS3Config?

  public init(
    setup: BackendSetupModel,
    loadPicGoConfig: @escaping @Sendable () -> PicGoS3Config? = FirstRunModel.homePicGoConfig
  ) {
    self.setup = setup
    self.loadPicGoConfig = loadPicGoConfig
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

  /// Saving a backend or creating the first project: the sheet stays open.
  public var isBusy: Bool {
    setup.isSaving || isCreatingProject
  }

  /// Cancel on the form: closes the sheet, clears the secret, and keeps the
  /// other fields for the next time.
  public func cancel() {
    guard stage == .connect, setup.step == .form, !isBusy else { return }
    leave()
  }

  /// Closing the sheet: refused while a backend or project is being saved.
  public func dismiss() {
    guard !isBusy else { return }
    leave()
  }

  /// Another place was chosen, or the window closed.
  public func leave() {
    setup.leave()
    stage = .start
  }

  // MARK: - First project

  private func backendAdded(_ slug: String, _ report: BackendCheckReport?) async {
    let added = AddedBackend(
      slug: slug, hasImages: report?.bucketHasImages == true, isFromPicGo: setup.isFromPicGo)
    projectName = ""
    projectKeyPrefix = ""
    // The next page first, so that the gallery never shows between the two.
    let offersProject = stage == .connect && projectSlugs?().isEmpty == true
    if offersProject { stage = .project(added) }
    await onBackendAdded?(slug)
    if !offersProject { stage = .start }
    setup.leave()
  }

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
