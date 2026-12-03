import CatalogCore
import Foundation

/// Adding a backend: the form, the connection check and the save. The main
/// window's first-run flow and the New Backend sheet each have one.
@MainActor
public final class BackendSetupModel: ObservableObject, Identifiable {
  public enum Provider: Hashable, Sendable {
    case r2, otherS3
  }

  public enum Field: Hashable, Sendable {
    case endpoint, bucket, region, publicURL, accessKeyID, secretAccessKey, name
  }

  public enum Step: Equatable, Sendable {
    case form, check
  }

  public enum CheckState: Equatable, Sendable {
    /// With what is settled so far.
    case running([BackendCheckResult])
    case finished(BackendCheckReport)
  }

  @Published public private(set) var step: Step = .form
  @Published public private(set) var check: CheckState?
  @Published public private(set) var provider: Provider = .r2
  @Published private var values: [Field: String] = [:]
  @Published public private(set) var errors: [Field: String] = [:]
  /// The bucket came out of a pasted R2 address and was not changed since.
  @Published public private(set) var isBucketFromEndpoint = false
  @Published public private(set) var isFromPicGo = false
  @Published public var isNameExpanded = false
  /// The field the form should put the cursor in; the view clears it.
  @Published public var focusRequest: Field?
  @Published public private(set) var isSaving = false
  @Published public private(set) var saveError: String?
  /// The name whose keys the Keychain already has, while the alert is up.
  @Published public private(set) var conflictingName: String?

  /// After the backend is saved, before the form counts as done: the caller
  /// reloads and moves on.
  var onAdded: ((_ slug: String, _ report: BackendCheckReport?) async -> Void)?

  private let service: any BackendSetupServing
  /// A name typed by hand no longer follows the bucket.
  private var isNameEdited = false
  private var existingSlugs: [String] = []
  private var backendMeta = "{}"
  private var checkTask: Task<Void, Never>?
  private var generation = 0
  private var leavesAfterSaving = false

  public init(service: any BackendSetupServing) {
    self.service = service
  }

  // MARK: - Form

  public subscript(field: Field) -> String { values[field] ?? "" }

  /// The catalog's names, so the suggested one is free.
  public func prepare() async {
    guard let slugs = try? await service.backendSlugs() else { return }
    existingSlugs = slugs
    followBucket()
  }

  public func choose(_ provider: Provider) {
    guard provider != self.provider else { return }
    self.provider = provider
    errors[.region] = nil
  }

  public func edit(_ field: Field, _ value: String) {
    // SwiftUI writes a field's text back when the focus moves.
    guard value != self[field] else { return }
    let isPaste = value.count - value.commonPrefix(with: self[field]).count > 1
    values[field] = value
    errors[field] = nil
    switch field {
    case .endpoint:
      // Letter by letter, the first letter of the bucket would be taken for it.
      if isPaste { takeBucketFromEndpoint() }
    case .bucket:
      isBucketFromEndpoint = false
      followBucket()
    case .name:
      isNameEdited = true
    default:
      break
    }
  }

  /// The focus left `field`.
  public func endEditing(_ field: Field) {
    if field == .endpoint { takeBucketFromEndpoint() }
    errors[field] = trimmed(field).isEmpty ? nil : problem(in: field)
  }

  private func takeBucketFromEndpoint() {
    guard let pasted = BackendValidation.splitR2Address(self[.endpoint]) else { return }
    values[.endpoint] = pasted.endpoint
    values[.bucket] = pasted.bucket
    errors[.bucket] = nil
    isBucketFromEndpoint = true
    followBucket()
  }

  private func followBucket() {
    guard !isNameEdited else { return }
    let bucket = trimmed(.bucket)
    values[.name] = bucket.isEmpty
      ? "" : BackendValidation.suggestedSlug(forBucket: bucket, existing: existingSlugs)
    errors[.name] = nil
  }

  public var showsName: Bool { !trimmed(.bucket).isEmpty }

  private var requiredFields: [Field] {
    [.endpoint, .bucket] + (provider == .otherS3 ? [.region] : [])
      + [.publicURL, .accessKeyID, .secretAccessKey, .name]
  }

  public var canCheck: Bool {
    requiredFields.allSatisfy { !trimmed($0).isEmpty && errors[$0] == nil }
  }

  private func trimmed(_ field: Field) -> String {
    self[field].trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func problem(in field: Field) -> String? {
    let value = trimmed(field)
    if field == .endpoint || field == .publicURL {
      let lowercased = value.lowercased()
      guard lowercased.hasPrefix("https://") || lowercased.hasPrefix("http://") else {
        return SetupCopy.startWithHTTPS
      }
    }
    do {
      switch field {
      case .endpoint: _ = try BackendValidation.endpoint(value)
      case .bucket: _ = try BackendValidation.bucket(value)
      case .region: _ = try BackendValidation.region(value)
      case .publicURL: _ = try BackendValidation.urlPrefix(value)
      case .name:
        try BackendValidation.slug(value)
        if existingSlugs.contains(value) {
          throw CatalogConfigurationError.backendAlreadyExists(value)
        }
      case .accessKeyID, .secretAccessKey: break
      }
      return nil
    } catch {
      return UserFacingErrorMessage.resolve(error)
    }
  }

  private var connection: BackendConnection {
    BackendConnection(
      endpoint: self[.endpoint], bucket: self[.bucket],
      region: provider == .r2 ? "auto" : self[.region], urlPrefix: self[.publicURL])
  }

  private var credentials: BackendCredentials {
    BackendCredentials(
      accessKeyID: trimmed(.accessKeyID), secretAccessKey: trimmed(.secretAccessKey))
  }

  /// PicGo's connection in the form. It is read without its keys.
  public func fill(from config: PicGoS3Config) {
    cancelCheck()
    step = .form
    let isR2 = BackendValidation.isR2Address(config.endpoint)
    provider = isR2 ? .r2 : .otherS3
    values = [
      .endpoint: config.endpoint, .bucket: config.bucket, .publicURL: config.urlPrefix,
      // `auto` is what a config without a region reads as; elsewhere it is
      // rarely right, so the form asks.
      .region: config.region == "auto" ? "" : config.region,
    ]
    errors = [:]
    saveError = nil
    isBucketFromEndpoint = false
    isNameEdited = false
    isNameExpanded = false
    isFromPicGo = true
    backendMeta = config.backendMeta
    if let split = BackendValidation.splitR2Address(config.endpoint), split.bucket == config.bucket {
      values[.endpoint] = split.endpoint
    }
    followBucket()
    focusRequest = .accessKeyID
  }

  // MARK: - Check

  /// Check Connection: validates every field, then checks.
  public func startCheck() {
    guard step == .form, canCheck else { return }
    takeBucketFromEndpoint()
    for field in requiredFields { errors[field] = problem(in: field) }
    if errors[.name] != nil { isNameExpanded = true }
    if let first = requiredFields.first(where: { errors[$0] != nil }) {
      focusRequest = first
      return
    }
    step = .check
    runCheck()
  }

  public func tryAgain() {
    guard step == .check, case .finished = check, !isSaving else { return }
    runCheck()
  }

  private func runCheck() {
    cancelCheck()
    saveError = nil
    check = .running([])
    let generation = generation
    let connection = connection
    let credentials = credentials
    checkTask = Task { [weak self, service] in
      let report = try? await service.check(connection, credentials: credentials) {
        [weak self] settled in
        await self?.noteProgress(settled, generation: generation)
      }
      guard let self, self.generation == generation, let report else { return }
      self.check = .finished(report)
    }
  }

  private func noteProgress(_ settled: [BackendCheckResult], generation: Int) {
    guard self.generation == generation else { return }
    check = .running(settled)
  }

  private func cancelCheck() {
    generation += 1
    checkTask?.cancel()
    checkTask = nil
    check = nil
  }

  /// From the check to the form; a result is never kept for changed fields.
  public func back() {
    guard step == .check, !isSaving else { return }
    cancelCheck()
    saveError = nil
    step = .form
  }

  public var report: BackendCheckReport? {
    if case let .finished(report) = check { return report }
    return nil
  }

  public var checkRows: [BackendCheckRow] {
    switch check {
    case let .finished(report): return BackendCheckRow.rows(for: report)
    case let .running(settled): return BackendCheckRow.rows(whileRunning: settled)
    case nil: return BackendCheckRow.rows(whileRunning: [])
    }
  }

  public var checkTitle: String {
    guard let report else { return SetupCopy.checking }
    return report.hasFailures ? SetupCopy.checkFailed : SetupCopy.connectionOK
  }

  /// "blog-images on Cloudflare R2"; another store by its host.
  public var checkSubtitle: String {
    let store = provider == .r2
      ? SetupCopy.r2 : URL(string: trimmed(.endpoint))?.host ?? trimmed(.endpoint)
    return "\(trimmed(.bucket)) on \(store)"
  }

  // MARK: - Save

  /// Add Backend and Add Anyway.
  public func add() async {
    await save(replacingExisting: false)
  }

  public func replaceKeys() async {
    conflictingName = nil
    await save(replacingExisting: true)
  }

  public func cancelReplacing() {
    conflictingName = nil
  }

  /// Back to the form with a name that neither the catalog nor the Keychain
  /// has.
  public func useAnotherName(insteadOf name: String) async {
    conflictingName = nil
    do {
      // Numbered from the bucket, or a second conflict would read `x-2-2`.
      let base = isNameEdited ? name : trimmed(.bucket)
      var taken = try await service.backendSlugs() + [name]
      var candidate = BackendValidation.suggestedSlug(forBucket: base, existing: taken)
      while try await service.hasSavedKeys(forBackend: candidate) {
        taken.append(candidate)
        candidate = BackendValidation.suggestedSlug(forBucket: base, existing: taken)
      }
      guard step == .check, !isSaving else { return }
      back()
      values[.name] = candidate
      errors[.name] = nil
      isNameExpanded = true
      focusRequest = .name
    } catch {
      saveError = message(for: error)
    }
  }

  private func save(replacingExisting: Bool) async {
    guard step == .check, let report, !isSaving else { return }
    let slug = trimmed(.name)
    isSaving = true
    saveError = nil
    defer {
      isSaving = false
      if leavesAfterSaving { leave() }
    }
    do {
      try await service.addBackend(
        slug: slug, connection: connection, credentials: credentials,
        replacingExisting: replacingExisting, meta: backendMeta)
    } catch CredentialStorageError.alreadyExists {
      conflictingName = slug
      return
    } catch {
      saveError = message(for: error)
      return
    }
    clearKeys()
    await onAdded?(slug, report)
  }

  /// An error's words, unless they repeat a key.
  private func message(for error: any Error) -> String {
    let message = UserFacingErrorMessage.resolve(error)
    let keys = [credentials.accessKeyID, credentials.secretAccessKey]
    return keys.contains { !$0.isEmpty && message.contains($0) }
      ? SetupCopy.couldNotAdd : message
  }

  // MARK: - Leaving

  /// The flow was left: the check stops and the secret goes. The other
  /// fields wait for the next time. A save under way finishes first.
  public func leave() {
    values[.secretAccessKey] = nil
    leavesAfterSaving = isSaving
    guard !isSaving else { return }
    cancelCheck()
    saveError = nil
    conflictingName = nil
    step = .form
  }

  private func clearKeys() {
    values[.accessKeyID] = nil
    values[.secretAccessKey] = nil
  }
}
