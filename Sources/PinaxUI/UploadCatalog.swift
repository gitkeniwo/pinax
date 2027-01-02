import CatalogCore
import Foundation
import GRDB

public enum UploadCatalogError: Error, Equatable, CustomStringConvertible {
  case backendUnresolved
  case missingCredentials(String)
  case notPrepared

  public var description: String {
    switch self {
    case .backendUnresolved:
      return
        "No backend can be resolved: pick a project with a backend, or configure exactly one backend."
    case let .missingCredentials(slug):
      return
        "Credentials for backend '\(slug)' are unavailable. "
        + "Register them with: pinax backend set-credentials --slug \(slug)"
    case .notPrepared:
      return "This upload was not prepared here."
    }
  }
}

/// A file looked up and, when its project asks, recompressed: ready to
/// upload.
public struct PreparedDrop: Sendable {
  /// Tells one preparation of a file from the next.
  let id = UUID()
  /// Why a file can only go up as it is.
  public enum OriginalReason: Equatable, Sendable {
    /// The copy saved too little.
    case notSmaller
    /// Transparent, animated, or a format the compressor leaves alone.
    case notCompressible
    /// The library already has these bytes; nothing is sent.
    case inLibrary
  }

  public let fileURL: URL
  public let projectSlug: String?
  /// The copy that is about to be sent; nil when none was made.
  public let compression: CardCompression?
  /// The original as it is on disk, for a card that shows it before it is
  /// sent; nil when nobody measured it.
  public let sourceByteSize: Int64?
  public let sourceWidth: Int?
  public let sourceHeight: Int?
  /// Whether the project itself would send the copy. A reviewed card's
  /// switch starts from Settings ▸ Drop Zone instead.
  public let compressesByDefault: Bool
  /// Set only when there is no copy to choose.
  public let originalReason: OriginalReason?
  /// What the source is, for a reviewed card to offer converting it; nil
  /// when nobody looked.
  public let traits: ImageCompressor.SourceTraits?
  /// The formats the copy was made to convert.
  public let convertsToJPEG: Set<ConvertibleFormat>
  /// What the copy was made with.
  public let settings: ReviewSettings
  /// The image came from Photos: an original sent as it is loses its GPS
  /// position first.
  public var removesLocation = false
  /// `UploadCatalog`'s own half-done upload; nil from any other service.
  let pending: (pipeline: UploadPipeline, upload: PreparedUpload)?

  public init(
    fileURL: URL, projectSlug: String?, compression: CardCompression? = nil,
    sourceByteSize: Int64? = nil, sourceWidth: Int? = nil, sourceHeight: Int? = nil,
    compressesByDefault: Bool? = nil, originalReason: OriginalReason? = nil,
    traits: ImageCompressor.SourceTraits? = nil,
    convertsToJPEG: Set<ConvertibleFormat> = ConvertibleFormat.defaults,
    settings: ReviewSettings = ReviewSettings()
  ) {
    self.fileURL = fileURL
    self.projectSlug = projectSlug
    self.compression = compression
    self.sourceByteSize = sourceByteSize ?? compression?.sourceByteSize
    self.sourceWidth = sourceWidth ?? compression?.sourceWidth
    self.sourceHeight = sourceHeight ?? compression?.sourceHeight
    self.compressesByDefault = compressesByDefault ?? (compression != nil)
    self.originalReason = compression == nil ? (originalReason ?? .notSmaller) : nil
    self.traits = traits
    self.convertsToJPEG = convertsToJPEG
    self.settings = settings
    self.pending = nil
  }

  init(
    pipeline: UploadPipeline, upload: PreparedUpload, projectSlug: String?,
    compressesByDefault: Bool, reusedCopy: CardCompression? = nil,
    traits: ImageCompressor.SourceTraits? = nil, downscale: Double? = nil
  ) {
    self.fileURL = upload.fileURL
    self.settings = ReviewSettings(upload.compressionOptions ?? .default, downscale: downscale)
    self.projectSlug = projectSlug
    if let image = upload.compression?.compressedImage, let options = upload.compressionOptions {
      self.compression = CardCompression(image: image, options: options)
    } else {
      self.compression = reusedCopy
    }
    // Without a copy the original's own header says how big it is.
    let dimensions = compression == nil ? ImageProbe.dimensions(ofFileAt: upload.fileURL) : nil
    self.sourceByteSize =
      upload.sourceByteSize ?? compression?.sourceByteSize ?? Self.fileSize(upload.fileURL)
    self.sourceWidth = compression?.sourceWidth ?? dimensions?.width
    self.sourceHeight = compression?.sourceHeight ?? dimensions?.height
    self.compressesByDefault = compressesByDefault
    switch (compression, upload.match, upload.compression?.skipReason) {
    case (.some, _, _): self.originalReason = nil
    case (nil, .original, _): self.originalReason = .inLibrary
    case (nil, _, .notSmaller), (nil, _, nil): self.originalReason = .notSmaller
    case (nil, _, .some): self.originalReason = .notCompressible
    }
    self.traits = traits
    self.convertsToJPEG = upload.compressionOptions?.convertsToJPEG ?? ConvertibleFormat.defaults
    self.pending = (pipeline, upload)
  }

  private static func fileSize(_ url: URL) -> Int64? {
    (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
  }
}

/// Lightweight backend metadata resolved for an upload destination, used to
/// report post-upload public link probes into `PublicLinkHealthStore`.
public struct DropZoneBackendInfo: Equatable, Sendable {
  public let slug: String
  public let bucket: String
  public let urlPrefix: String

  public init(slug: String, bucket: String, urlPrefix: String) {
    self.slug = slug
    self.bucket = bucket
    self.urlPrefix = urlPrefix
  }
}

/// The upload operations the drop zone needs, as one injectable seam: the app
/// gets `UploadCatalog`, tests get an in-memory double, and no test ever
/// contacts the network or the keychain.
public protocol DropZoneService: Sendable {
  func projects() throws -> [Project]
  /// Everything before sending: resolves the destination, looks the file up
  /// and recompresses it when the project asks.
  func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop
  /// The same for a file the user reviews before it is sent: a copy is
  /// made even when the project would not send one, so switching
  /// compression on needs no second pass.
  func prepareForReview(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop
  /// The same again after the user changed which formats this file converts.
  func prepareForReview(
    _ fileURL: URL, projectSlug: String?, convertsToJPEG: Set<ConvertibleFormat>
  ) async throws -> PreparedDrop
  /// The same with the settings the user changed during the review;
  /// `convertsToJPEG` nil follows the project.
  func prepareForReview(
    _ fileURL: URL, projectSlug: String?, convertsToJPEG: Set<ConvertibleFormat>?,
    overrides: ReviewOverrides
  ) async throws -> PreparedDrop
  /// Sends a prepared file: its compressed copy when it has one, unless
  /// `useOriginal`.
  func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome
  func moveAsset(
    sha256: String, fromProject: String?, toProject: String?, confirmed: Bool
  ) async throws
  func recordSingleUpload(
    projectSlug: String?, fileURL: URL, result: Result<UploadOutcome, Error>
  )
  func beginUploadBatch(projectSlug: String?, fileCount: Int) -> Int64?
  func recordBatchUploadItem(
    runID: Int64, fileURL: URL, result: Result<UploadOutcome, Error>
  )
  func finishUploadBatch(runID: Int64, uploaded: Int, reused: Int, failed: Int)
  /// Resolves the backend metadata that `projectSlug` uploads into, or `nil`
  /// when unresolved.
  func backendInfo(forProjectSlug projectSlug: String?) -> DropZoneBackendInfo?
}

extension DropZoneService {
  /// A service with nothing to add prepares a reviewed file as any other.
  public func prepareForReview(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    try await prepare(fileURL, projectSlug: projectSlug)
  }

  /// A service that converts nothing prepares it as before.
  public func prepareForReview(
    _ fileURL: URL, projectSlug: String?, convertsToJPEG: Set<ConvertibleFormat>
  ) async throws -> PreparedDrop {
    try await prepareForReview(fileURL, projectSlug: projectSlug)
  }

  /// A service with no settings of its own prepares it as before.
  public func prepareForReview(
    _ fileURL: URL, projectSlug: String?, convertsToJPEG: Set<ConvertibleFormat>?,
    overrides: ReviewOverrides
  ) async throws -> PreparedDrop {
    if let convertsToJPEG {
      return try await prepareForReview(
        fileURL, projectSlug: projectSlug, convertsToJPEG: convertsToJPEG)
    }
    return try await prepareForReview(fileURL, projectSlug: projectSlug)
  }

  public func recordSingleUpload(
    projectSlug: String?, fileURL: URL, result: Result<UploadOutcome, Error>
  ) {}

  public func beginUploadBatch(projectSlug: String?, fileCount: Int) -> Int64? { nil }

  public func recordBatchUploadItem(
    runID: Int64, fileURL: URL, result: Result<UploadOutcome, Error>
  ) {}

  public func finishUploadBatch(runID: Int64, uploaded: Int, reused: Int, failed: Int) {}

  public func backendInfo(forProjectSlug projectSlug: String?) -> DropZoneBackendInfo? { nil }
}

/// The upload write path. The drop zone reaches uploading through this type alone;
/// it mirrors the CLI's resolution rules (the project's backend, else the single
/// configured backend) and keeps the pipeline's pieces out of the view layer.
public struct UploadCatalog: DropZoneService {
  private let database: DatabasePool
  private let credentialsLoader: @Sendable (Backend) throws -> BackendCredentials?
  private let uploaderFactory: @Sendable (Backend, BackendCredentials) -> any Uploader
  /// The app's setting for transparent images, read for each copy.
  private let transparency: @Sendable () -> TransparentImageHandling?

  public init(
    database: DatabasePool,
    credentialsLoader: @escaping @Sendable (Backend) throws -> BackendCredentials? = {
      try CredentialStore().load(for: $0.keychainRef)
    },
    uploaderFactory: @escaping @Sendable (Backend, BackendCredentials) -> any Uploader = {
      S3Uploader(backend: $0, credentials: $1)
    },
    transparency: @escaping @Sendable () -> TransparentImageHandling? = { nil }
  ) {
    self.database = database
    self.credentialsLoader = credentialsLoader
    self.uploaderFactory = uploaderFactory
    self.transparency = transparency
  }

  public func projects() throws -> [Project] {
    try CatalogConfiguration.projects(in: database)
  }

  /// Both steps in one go.
  public func upload(_ fileURL: URL, projectSlug: String?) async throws -> UploadOutcome {
    do {
      let outcome = try await upload(prepare(fileURL, projectSlug: projectSlug), useOriginal: false)
      recordSingleUpload(projectSlug: projectSlug, fileURL: fileURL, result: .success(outcome))
      return outcome
    } catch {
      recordSingleUpload(projectSlug: projectSlug, fileURL: fileURL, result: .failure(error))
      throw error
    }
  }

  /// Compression follows the project's switch; No Project is never
  /// compressed.
  public func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    let (pipeline, project) = try makePipeline(projectSlug: projectSlug)
    var options = CompressionChoice.project.options(for: project)
    options?.transparency = transparency()
    let prepared = try await pipeline.prepare(fileURL: fileURL, compression: options)
    return PreparedDrop(
      pipeline: pipeline, upload: prepared, projectSlug: projectSlug,
      compressesByDefault: options != nil)
  }

  /// A project that does not compress (or No Project) is offered a copy
  /// made with the default options.
  public func prepareForReview(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    try await review(fileURL, projectSlug: projectSlug, convertsToJPEG: nil)
  }

  public func prepareForReview(
    _ fileURL: URL, projectSlug: String?, convertsToJPEG: Set<ConvertibleFormat>
  ) async throws -> PreparedDrop {
    try await review(fileURL, projectSlug: projectSlug, convertsToJPEG: convertsToJPEG)
  }

  public func prepareForReview(
    _ fileURL: URL, projectSlug: String?, convertsToJPEG: Set<ConvertibleFormat>?,
    overrides: ReviewOverrides
  ) async throws -> PreparedDrop {
    try await review(
      fileURL, projectSlug: projectSlug, convertsToJPEG: convertsToJPEG, overrides: overrides)
  }

  private func review(
    _ fileURL: URL, projectSlug: String?, convertsToJPEG: Set<ConvertibleFormat>?,
    overrides: ReviewOverrides = ReviewOverrides()
  ) async throws -> PreparedDrop {
    let (pipeline, project) = try makePipeline(projectSlug: projectSlug)
    let projectOptions = CompressionChoice.project.options(for: project)
    var options = projectOptions ?? .default
    // Switching compression on for one file still converts what its project
    // says to.
    if let formats = convertsToJPEG
      ?? CompressionChoice.on.options(for: project)?.convertsToJPEG
    {
      options.convertsToJPEG = formats
    }
    let dimensions =
      overrides.downscale == nil ? nil : ImageProbe.dimensions(ofFileAt: fileURL)
    options.transparency = transparency()
    overrides.apply(
      to: &options, sourceLongestEdge: dimensions.map { max($0.width, $0.height) })
    let prepared = try await pipeline.prepare(
      fileURL: fileURL, compression: options, includeSourceTraits: true)
    // A copy the library already holds was not made again; a dry run of its
    // reuse reads its sizes back without linking anything.
    var reused: CardCompression?
    if case .compressedCopy = prepared.match {
      let outcome = try await pipeline.upload(prepared, useOriginal: false, dryRun: true)
      reused = CardCompression(outcome: outcome)
    }
    return PreparedDrop(
      pipeline: pipeline, upload: prepared, projectSlug: projectSlug,
      compressesByDefault: projectOptions != nil, reusedCopy: reused,
      traits: prepared.sourceTraits, downscale: overrides.downscale)
  }

  private func makePipeline(projectSlug: String?) throws -> (UploadPipeline, Project?) {
    let (backend, project) = try resolveDestination(projectSlug: projectSlug)
    guard let credentials = try credentialsLoader(backend) else {
      throw UploadCatalogError.missingCredentials(backend.slug)
    }
    let pipeline = UploadPipeline(
      database: database,
      uploader: uploaderFactory(backend, credentials),
      backend: backend,
      project: project
    )
    return (pipeline, project)
  }

  private func resolveDestination(projectSlug: String?) throws -> (backend: Backend, project: Project?) {
    let projects = try CatalogConfiguration.projects(in: database)
    var project: Project?
    if let projectSlug {
      guard let match = projects.first(where: { $0.slug == projectSlug }) else {
        throw CatalogConfigurationError.projectNotFound(projectSlug)
      }
      project = match
    }
    let backends = try CatalogConfiguration.backends(in: database)
    let backend = try resolveBackend(backends: backends, project: project)
    return (backend, project)
  }

  public func recordSingleUpload(
    projectSlug: String?, fileURL: URL, result: Result<UploadOutcome, Error>
  ) {
    guard let (backend, _) = try? resolveDestination(projectSlug: projectSlug) else { return }
    UploadRunLog.recordSingle(backend: backend, fileURL: fileURL, result: result, in: database)
  }

  public func beginUploadBatch(projectSlug: String?, fileCount: Int) -> Int64? {
    guard let (backend, project) = try? resolveDestination(projectSlug: projectSlug) else {
      return nil
    }
    return UploadRunLog.beginBatch(
      backend: backend, project: project, fileCount: fileCount, in: database)
  }

  public func recordBatchUploadItem(
    runID: Int64, fileURL: URL, result: Result<UploadOutcome, Error>
  ) {
    UploadRunLog.recordBatchItem(runID: runID, fileURL: fileURL, result: result, in: database)
  }

  public func finishUploadBatch(runID: Int64, uploaded: Int, reused: Int, failed: Int) {
    UploadRunLog.finishBatch(
      runID: runID, uploaded: uploaded, reused: reused, failed: failed, in: database)
  }

  public func backendInfo(forProjectSlug projectSlug: String?) -> DropZoneBackendInfo? {
    guard let (backend, _) = try? resolveDestination(projectSlug: projectSlug) else {
      return nil
    }
    return DropZoneBackendInfo(
      slug: backend.slug,
      bucket: backend.bucket,
      urlPrefix: backend.urlPrefix
    )
  }

  public func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome {
    guard let pending = prepared.pending else { throw UploadCatalogError.notPrepared }
    return try await pending.pipeline.upload(
      pending.upload, useOriginal: useOriginal, removesLocation: prepared.removesLocation)
  }

  /// Moves an asset's project membership atomically. `nil` sides mean "no
  /// project", so link, unlink, and move are all expressible. The outgoing
  /// side carries the live-usage guard: an unconfirmed move away from a
  /// project that still references the asset is refused, whole.
  public func moveAsset(
    sha256: String, fromProject: String?, toProject: String?, confirmed: Bool = false
  ) async throws {
    try await CatalogAssets.moveAsset(
      sha256,
      fromProject: fromProject,
      toProject: toProject,
      in: database,
      confirmed: confirmed
    )
  }

  private func resolveBackend(backends: [Backend], project: Project?) throws -> Backend {
    if let backendID = project?.backendID,
      let match = backends.first(where: { $0.id == backendID })
    {
      return match
    }
    if backends.count == 1, let only = backends.first {
      return only
    }
    throw UploadCatalogError.backendUnresolved
  }
}
