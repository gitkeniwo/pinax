import CatalogCore
import Combine
import Foundation
import GRDB

public struct BackendListRow: Identifiable, Equatable, Sendable {
  public var id: String { slug }
  public let slug: String
  public let kind: String
  public let bucket: String
  public let urlPrefix: String
  public let endpoint: String

  public init(slug: String, kind: String, bucket: String, urlPrefix: String, endpoint: String = "") {
    self.slug = slug
    self.kind = kind
    self.bucket = bucket
    self.urlPrefix = urlPrefix
    self.endpoint = endpoint
  }
}

public struct BackendDetails: Equatable, Sendable {
  public let slug: String
  public let kind: String
  public let endpoint: String
  public let bucket: String
  public let region: String
  public let urlPrefix: String
  public let keychainReference: String
  public let credentialsConfigured: Bool
  /// Retired prefixes, oldest first (Old Domains).
  public let oldDomains: [String]

  public init(
    slug: String, kind: String, endpoint: String, bucket: String, region: String,
    urlPrefix: String, keychainReference: String, credentialsConfigured: Bool,
    oldDomains: [String] = []
  ) {
    self.slug = slug
    self.kind = kind
    self.endpoint = endpoint
    self.bucket = bucket
    self.region = region
    self.urlPrefix = urlPrefix
    self.keychainReference = keychainReference
    self.credentialsConfigured = credentialsConfigured
    self.oldDomains = oldDomains
  }
}

public struct BackendPrefixUpdate: Equatable, Sendable {
  public let details: BackendDetails
  public let retiredOldPrefix: Bool
}

public struct BackendConnectionDraft: Equatable, Sendable {
  public let slug: String
  public var endpoint: String
  public var bucket: String
  public var region: String

  public init(slug: String, endpoint: String, bucket: String, region: String) {
    self.slug = slug
    self.endpoint = endpoint
    self.bucket = bucket
    self.region = region
  }
}

public struct BucketChangeConfirmation: Equatable, Sendable {
  public let draft: BackendConnectionDraft
  public let assetCount: Int
  public let pendingDeletionCount: Int
  public let message: String

  public init(
    draft: BackendConnectionDraft,
    assetCount: Int,
    pendingDeletionCount: Int,
    message: String
  ) {
    self.draft = draft
    self.assetCount = assetCount
    self.pendingDeletionCount = pendingDeletionCount
    self.message = message
  }
}

public protocol BackendsReading: Sendable {
  func backends() async throws -> [BackendListRow]
  func backend(slug: String) async throws -> BackendDetails
}

public protocol BackendsWriting: Sendable {
  func setURLPrefix(_ urlPrefix: String, slug: String) async throws -> BackendPrefixUpdate
  func deleteBackend(slug: String, dryRun: Bool) async throws -> BackendDeletionSummary
  func setConnection(
    slug: String, endpoint: String?, bucket: String?, region: String?, confirmed: Bool
  ) async throws -> BackendConnectionUpdate
}

/// Old Domains' + and −; each returns the backend as it now is.
public protocol BackendOldDomainsWriting: Sendable {
  func addOldDomain(_ urlPrefix: String, slug: String) async throws -> BackendDetails
  func removeOldDomain(_ urlPrefix: String, slug: String) async throws -> BackendDetails
  /// Makes one of the backend's domains, as it is stored, its current one.
  func makeCurrent(_ urlPrefix: String, slug: String) async throws -> BackendDetails
}

/// Each domain's links (`domainLinkCounts`).
public protocol BackendDomainLinksReading: Sendable {
  func domainLinkCounts(slug: String) async throws -> DomainLinkCounts
}

/// One row of the Domains list: Current first, then the Old ones.
public struct BackendDomainRow: Identifiable, Equatable, Sendable {
  public let prefix: String
  public let isCurrent: Bool
  /// nil until the counts are read.
  public let links: Int?
  public var id: String { prefix }
  public var host: String { DomainHost.host(prefix) }
  public var isUnused: Bool { !isCurrent && links == 0 }

  /// "268 links"; Unused for an Old one with none.
  public var linksText: String? {
    guard let links else { return nil }
    if isUnused { return "Unused" }
    return PinaxFormat.count(links, singular: "link")
  }

  /// Flow B's button, on an Old row with links.
  public var moveTitle: String? {
    guard !isCurrent, let links, links > 0 else { return nil }
    return "Move \(PinaxFormat.count(links, singular: "Link")) to Current…"
  }
}

public protocol BackendCredentialsWriting: Sendable {
  func storeCredentials(_ credentials: BackendCredentials, forBackend slug: String) async throws
}

public struct CatalogBackendsReader: BackendsReading, BackendsWriting, BackendCredentialsWriting,
  BackendOldDomainsWriting, BackendDomainLinksReading
{
  private let database: DatabasePool
  private let keychain: any CredentialStorage
  /// Whether another library may use a Keychain reference.
  private let mayBeShared: @Sendable (String) -> Bool

  public init(
    database: DatabasePool, keychain: any CredentialStorage = CredentialStore(),
    mayBeShared: @escaping @Sendable (String) -> Bool = {
      CatalogConfiguration.isLegacyKeychainReference($0)
    }
  ) {
    self.database = database
    self.keychain = keychain
    self.mayBeShared = mayBeShared
  }

  public func backends() async throws -> [BackendListRow] {
    let database = database
    return try await Task.detached {
      try CatalogConfiguration.backends(in: database).map {
        BackendListRow(
          slug: $0.slug, kind: $0.kind, bucket: $0.bucket, urlPrefix: $0.urlPrefix,
          endpoint: $0.endpoint)
      }
    }.value
  }

  public func backend(slug: String) async throws -> BackendDetails {
    let database = database
    let keychain = keychain
    return try await Task.detached {
      let backend = try CatalogConfiguration.backend(slug: slug, in: database)
      let configured = !backend.keychainRef.isEmpty
        && (try? keychain.load(for: backend.keychainRef)) != nil
      return BackendDetails(
        slug: backend.slug,
        kind: backend.kind,
        endpoint: backend.endpoint,
        bucket: backend.bucket,
        region: backend.region,
        urlPrefix: backend.urlPrefix,
        keychainReference: backend.keychainRef,
        credentialsConfigured: configured,
        oldDomains: try CatalogConfiguration.oldDomains(backendSlug: slug, in: database))
    }.value
  }

  public func setURLPrefix(
    _ urlPrefix: String, slug: String
  ) async throws -> BackendPrefixUpdate {
    let database = database
    let keychain = keychain
    return try await Task.detached {
      let before = try CatalogConfiguration.backend(slug: slug, in: database)
      let updated = try CatalogConfiguration.setBackendURLPrefix(
        slug: slug, urlPrefix: urlPrefix, in: database)
      let configured = !updated.keychainRef.isEmpty
        && (try? keychain.load(for: updated.keychainRef)) != nil
      return BackendPrefixUpdate(
        details: BackendDetails(
          slug: updated.slug, kind: updated.kind, endpoint: updated.endpoint,
          bucket: updated.bucket, region: updated.region, urlPrefix: updated.urlPrefix,
          keychainReference: updated.keychainRef, credentialsConfigured: configured,
          oldDomains: try CatalogConfiguration.oldDomains(backendSlug: slug, in: database)),
        retiredOldPrefix: before.urlPrefix != updated.urlPrefix)
    }.value
  }

  public func deleteBackend(slug: String, dryRun: Bool) async throws -> BackendDeletionSummary {
    let database = database
    let keychain = keychain
    let mayBeShared = mayBeShared
    return try await Task.detached {
      let summary = try CatalogConfiguration.deleteBackend(
        slug: slug, dryRun: dryRun, mayBeShared: mayBeShared, in: database)
      if !dryRun, !summary.keychainReference.isEmpty, !summary.credentialsMayBeShared {
        try? keychain.delete(for: summary.keychainReference)
      }
      return summary
    }.value
  }

  public func setConnection(
    slug: String, endpoint: String?, bucket: String?, region: String?, confirmed: Bool
  ) async throws -> BackendConnectionUpdate {
    let database = database
    return try await Task.detached {
      try CatalogConfiguration.setBackendConnection(
        slug: slug,
        endpoint: endpoint,
        bucket: bucket,
        region: region,
        confirmed: confirmed,
        dryRun: false,
        in: database
      )
    }.value
  }

  public func domainLinkCounts(slug: String) async throws -> DomainLinkCounts {
    let database = database
    return try await Task.detached {
      try CatalogConfiguration.domainLinkCounts(backendSlug: slug, in: database)
    }.value
  }

  public func storeCredentials(
    _ credentials: BackendCredentials, forBackend slug: String
  ) async throws {
    let database = database
    let keychain = keychain
    let mayBeShared = mayBeShared
    try await Task.detached {
      _ = try CatalogConfiguration.setBackendCredentials(
        slug: slug, credentials: credentials, isShared: mayBeShared, keychain: keychain,
        in: database)
    }.value
  }

  public func addOldDomain(_ urlPrefix: String, slug: String) async throws -> BackendDetails {
    let database = database
    try await Task.detached {
      _ = try CatalogConfiguration.addOldDomain(urlPrefix, backendSlug: slug, in: database)
    }.value
    return try await backend(slug: slug)
  }

  public func removeOldDomain(_ urlPrefix: String, slug: String) async throws -> BackendDetails {
    let database = database
    try await Task.detached {
      _ = try CatalogConfiguration.removeOldDomain(urlPrefix, backendSlug: slug, in: database)
    }.value
    return try await backend(slug: slug)
  }

  public func makeCurrent(_ urlPrefix: String, slug: String) async throws -> BackendDetails {
    let database = database
    try await Task.detached {
      _ = try CatalogDomains.makeCurrent(prefix: urlPrefix, backend: slug, in: database)
    }.value
    return try await backend(slug: slug)
  }
}

@MainActor
public final class BackendsModel: ObservableObject {
  public enum Section: Equatable, Sendable {
    case tools
  }

  @Published public private(set) var rows: [BackendListRow]?
  @Published public private(set) var details: BackendDetails?
  @Published public private(set) var selectedSlug: String?
  @Published public var requestedSection: Section?
  @Published public private(set) var isLoading = false
  @Published public private(set) var loadError: String?
  /// The New Backend sheet's form, while it is up.
  @Published public private(set) var addition: BackendSetupModel?
  @Published public private(set) var pendingDeletion: BackendDeletionSummary?
  @Published public private(set) var deletionError: String?
  @Published public private(set) var isDeletingBackend = false
  @Published public private(set) var connectionDraft: BackendConnectionDraft?
  @Published public private(set) var isSavingConnection = false
  @Published public private(set) var connectionError: String?
  @Published public private(set) var pendingBucketConfirmation: BucketChangeConfirmation?
  @Published public private(set) var pendingPrefix: String?
  @Published public private(set) var operationMessage: String?
  @Published public private(set) var reindexDryRunResult: ReindexResult?
  @Published public private(set) var reindexAppliedResult: ReindexResult?
  @Published public private(set) var isReindexing = false
  @Published public private(set) var reindexError: String?
  @Published public private(set) var picGoSourceURL: URL
  @Published public private(set) var picGoDryRunResult: PicGoImportResult?
  @Published public private(set) var picGoAppliedResult: PicGoImportResult?
  @Published public private(set) var isImportingPicGo = false
  @Published public private(set) var picGoImportError: String?
  @Published public private(set) var isCredentialsFormPresented = false
  @Published public private(set) var credentialAccessKeyID = ""
  @Published public private(set) var credentialSecretAccessKey = ""
  @Published public private(set) var isSavingCredentials = false
  @Published public private(set) var credentialsSaveError: String?
  @Published public private(set) var credentialLocation: CredentialLocation = .keychain
  @Published public private(set) var isMovingCredentials = false
  @Published public private(set) var credentialMoveError: String?
  /// Old Domains' last + or − failure; cleared by the next success.
  @Published public private(set) var oldDomainError: String?
  /// The selected backend's links per domain.
  @Published public private(set) var domainLinks: DomainLinkCounts?
  /// Add Domain: the footer's inline field, while it is open.
  @Published public private(set) var oldDomainDraft: String?
  /// The Old domain Make Current asks about, while the alert is up.
  @Published public private(set) var pendingMakeCurrent: BackendDomainRow?
  /// Shared with the main window's migrations; nil: none run here.
  public var migrationLock: MigrationLock? {
    didSet {
      lockWiring = migrationLock?.$owner.sink { [weak self] _ in self?.objectWillChange.send() }
    }
  }
  private var lockWiring: AnyCancellable?
  private var linkHealthWiring: AnyCancellable?
  /// Flow A's and B's entries: the main window takes over (the app sets
  /// them; nil while the library is not open).
  public var onMoveToNewDomain: ((String) -> Void)?
  public var onMoveToCurrent: ((String, String) -> Void)?
  /// A new Current, or an Old domain added or removed: the main window's
  /// roots and menu read again.
  public var onDomainsChanged: (() async -> Void)?
  /// After a backend is deleted or its connection changes: Projects and the
  /// main window refresh.
  public var onBackendsChanged: (() async -> Void)?
  /// After an added Old domain, Scan Now over the projects that upload to
  /// the backend (the app sets it).
  public var onScanBackend: ((String) -> Void)?
  /// Tools ▸ Not in Library jump row (the app sets it).
  public var onOpenNotInLibrary: ((String) -> Void)?
  /// Tools ▸ Missing Objects jump row (the app sets it).
  public var onOpenMissingObjects: ((String) -> Void)?
  /// Unreferenced Objects under Reindex.
  public let unreferenced: UnreferencedObjectsModel
  /// Missing objects under Unreferenced Objects.
  public let missingObjects: MissingObjectsModel
  /// Shared public link health store; nil in isolated tests.
  public let linkHealth: PublicLinkHealthStore?

  private let reader: BackendsReading
  private let writer: BackendsWriting?
  private let setupService: (any BackendSetupServing)?
  private let reindexer: ReindexRunning?
  private let picGoImporter: PicGoGalleryImporting?
  private let credentialsWriter: BackendCredentialsWriting?
  private let oldDomainsWriter: BackendOldDomainsWriting?
  private let domainLinksReader: BackendDomainLinksReading?
  private let choosePicGoSource: @MainActor (URL) -> URL?
  private let credentialSwitcher: (any CredentialLocationSwitching)?
  private var generation = 0

  public init(
    reader: BackendsReading, writer: BackendsWriting? = nil,
    setupService: (any BackendSetupServing)? = nil,
    reindexer: ReindexRunning? = nil,
    picGoImporter: PicGoGalleryImporting? = nil,
    credentialsWriter: BackendCredentialsWriting? = nil,
    oldDomainsWriter: BackendOldDomainsWriting? = nil,
    bucketImporter: BucketImporting? = nil,
    missingObjectsChecker: (any MissingObjectsChecking)? = nil,
    linkHealth: PublicLinkHealthStore? = nil,
    credentialSwitcher: (any CredentialLocationSwitching)? = nil,
    picGoSourceURL: URL = PicGoGalleryOpenPanel.defaultSource,
    choosePicGoSource: @escaping @MainActor (URL) -> URL? = PicGoGalleryOpenPanel.choose
  ) {
    self.reader = reader
    self.writer = writer ?? reader as? BackendsWriting
    self.setupService = setupService
    self.reindexer = reindexer
    self.picGoImporter = picGoImporter
    self.credentialsWriter = credentialsWriter ?? reader as? BackendCredentialsWriting
    self.oldDomainsWriter = oldDomainsWriter ?? reader as? BackendOldDomainsWriting
    self.domainLinksReader = reader as? BackendDomainLinksReading
    self.linkHealth = linkHealth
    self.credentialSwitcher = credentialSwitcher
    self.credentialLocation = credentialSwitcher?.location ?? .keychain
    self.picGoSourceURL = picGoSourceURL
    self.choosePicGoSource = choosePicGoSource
    unreferenced = UnreferencedObjectsModel(importer: bucketImporter)
    missingObjects = MissingObjectsModel(checker: missingObjectsChecker)
    self.linkHealthWiring = linkHealth?.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
  }

  public var canRunReindex: Bool {
    reindexer != nil && details?.credentialsConfigured == true && !isReindexing
  }

  public var canApplyReindex: Bool {
    canRunReindex && reindexDryRunResult != nil
  }

  public var canRunPicGoImport: Bool {
    picGoImporter != nil && selectedSlug != nil && !isImportingPicGo
  }

  public var canApplyPicGoImport: Bool {
    canRunPicGoImport && picGoDryRunResult != nil
  }

  public var canSubmitCredentials: Bool {
    credentialsWriter != nil && details?.keychainReference.isEmpty == false
      && !credentialAccessKeyID.isEmpty && !credentialSecretAccessKey.isEmpty
      && !isSavingCredentials
  }

  public var canDeleteBackend: Bool {
    writer != nil && selectedSlug != nil && !isDeletingBackend
  }

  public var canEditConnection: Bool {
    writer != nil && details != nil && !isSavingConnection
  }

  public var canSubmitConnectionEdit: Bool {
    guard let draft = connectionDraft, writer != nil, !isSavingConnection else { return false }
    return !draft.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !draft.bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !draft.region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// New Backend: a fresh form each time, so nothing typed outlives the sheet.
  public func beginAddition() {
    guard let setupService else { return }
    let setup = BackendSetupModel(service: setupService)
    setup.onAdded = { [weak self, weak setup] slug, _ in
      await self?.backendAdded(slug)
      if let setup, self?.addition === setup { self?.addition = nil }
    }
    addition = setup
    operationMessage = nil
    Task { await setup.prepare() }
  }

  public func cancelAddition() {
    guard let addition, !addition.isSaving else { return }
    addition.leave()
    self.addition = nil
  }

  /// A backend and its keys were just saved, here or in the main window.
  func backendAdded(_ slug: String) async {
    selectedSlug = slug
    operationMessage = "Backend added."
    await load()
    await onBackendsChanged?()
  }

  // MARK: - Delete Backend

  public func requestDeletion(slug: String) async {
    guard let writer, !isDeletingBackend else { return }
    deletionError = nil
    operationMessage = nil
    do {
      pendingDeletion = try await writer.deleteBackend(slug: slug, dryRun: true)
    } catch {
      deletionError = UserFacingErrorMessage.resolve(error)
    }
  }

  public func cancelDeletion() {
    pendingDeletion = nil
  }

  public func dismissDeletionError() {
    deletionError = nil
  }

  public func confirmDeletion(_ summary: BackendDeletionSummary) async {
    pendingDeletion = nil
    guard let writer, !isDeletingBackend else { return }
    isDeletingBackend = true
    defer { isDeletingBackend = false }
    let nextSlug = Self.nextSlugAfterDeleting(summary.slug, in: rows ?? [])
    do {
      _ = try await writer.deleteBackend(slug: summary.slug, dryRun: false)
      selectedSlug = nextSlug
      operationMessage = "Backend '\(summary.slug)' removed."
      deletionError = nil
      await load()
      await onBackendsChanged?()
    } catch {
      deletionError = UserFacingErrorMessage.resolve(error)
    }
  }

  static func nextSlugAfterDeleting(_ slug: String, in rows: [BackendListRow]) -> String? {
    guard let index = rows.firstIndex(where: { $0.slug == slug }) else { return rows.first?.slug }
    if index + 1 < rows.count { return rows[index + 1].slug }
    if index > 0 { return rows[index - 1].slug }
    return nil
  }

  // MARK: - Edit Connection

  public func beginConnectionEdit() {
    guard let details, writer != nil else { return }
    connectionDraft = BackendConnectionDraft(
      slug: details.slug,
      endpoint: details.endpoint,
      bucket: details.bucket,
      region: details.region
    )
    connectionError = nil
    pendingBucketConfirmation = nil
    operationMessage = nil
  }

  public func updateConnectionDraft(_ update: (inout BackendConnectionDraft) -> Void) {
    guard var draft = connectionDraft else { return }
    update(&draft)
    connectionDraft = draft
    connectionError = nil
  }

  public func cancelConnectionEdit() {
    guard !isSavingConnection else { return }
    connectionDraft = nil
    connectionError = nil
    pendingBucketConfirmation = nil
  }

  public func submitConnectionEdit(confirmed: Bool = false) async {
    guard let draft = connectionDraft, canSubmitConnectionEdit, let writer else { return }
    isSavingConnection = true
    defer { isSavingConnection = false }
    do {
      let update = try await writer.setConnection(
        slug: draft.slug,
        endpoint: draft.endpoint,
        bucket: draft.bucket,
        region: draft.region,
        confirmed: confirmed
      )
      connectionDraft = nil
      connectionError = nil
      pendingBucketConfirmation = nil
      details = try await reader.backend(slug: draft.slug)
      rows = try await reader.backends()
      operationMessage = update.changed
        ? "Connection settings updated."
        : "Connection settings unchanged."
      await onBackendsChanged?()
    } catch let error as CatalogConfigurationError {
      if case let .bucketChangeBlocked(_, assetCount, pendingDeletionCount) = error, !confirmed {
        pendingBucketConfirmation = BucketChangeConfirmation(
          draft: draft,
          assetCount: assetCount,
          pendingDeletionCount: pendingDeletionCount,
          message: error.description
        )
      } else {
        connectionError = error.description
      }
    } catch {
      connectionError = UserFacingErrorMessage.resolve(error)
    }
  }

  public func cancelBucketConfirmation() {
    pendingBucketConfirmation = nil
  }

  public func confirmBucketChange() async {
    pendingBucketConfirmation = nil
    await submitConnectionEdit(confirmed: true)
  }

  public func requestURLPrefixChange(_ urlPrefix: String) {
    guard writer != nil else { return }
    pendingPrefix = urlPrefix
    operationMessage = nil
  }

  public func cancelURLPrefixChange() {
    pendingPrefix = nil
  }

  public func confirmURLPrefixChange() async {
    guard let slug = selectedSlug, let urlPrefix = pendingPrefix, let writer else { return }
    pendingPrefix = nil
    isLoading = true
    defer { isLoading = false }
    do {
      let result = try await writer.setURLPrefix(urlPrefix, slug: slug)
      details = result.details
      linkHealth?.syncBackendPrefix(
        slug: result.details.slug, bucket: result.details.bucket, urlPrefix: result.details.urlPrefix)
      rows = try await reader.backends()
      loadError = nil
      operationMessage = result.retiredOldPrefix
        ? "URL prefix updated; the old prefix was retired."
        : "URL prefix is unchanged; no prefix was retired."
      await loadDomainLinks()
      await onDomainsChanged?()
    } catch {
      loadError = UserFacingErrorMessage.resolve(error)
    }
  }

  // MARK: - Domains

  /// Current first, then each Old domain, with their links.
  public var domainRows: [BackendDomainRow] {
    guard let details else { return [] }
    let counts = domainLinks.flatMap { $0.current.prefix == details.urlPrefix ? $0 : nil }
    var rows = [BackendDomainRow(prefix: details.urlPrefix, isCurrent: true, links: counts?.current.links)]
    for prefix in details.oldDomains {
      rows.append(
        BackendDomainRow(
          prefix: prefix, isCurrent: false, links: counts?.old.first { $0.prefix == prefix }?.links))
    }
    return rows
  }

  public var isMigrationBusy: Bool { migrationLock?.isBusy ?? false }

  /// A, B (and Make Current, Remove): greyed while a migration runs; A and
  /// B also while the main window's library is not open.
  public var canMove: Bool { !isMigrationBusy && onMoveToNewDomain != nil }

  /// The tooltip of a greyed A or B.
  public var moveHelp: String? {
    if isMigrationBusy { return MigrationLock.busyHelp }
    if onMoveToNewDomain == nil { return "The library is not open yet." }
    return nil
  }

  public func moveToNewDomain() {
    guard canMove, let slug = selectedSlug else { return }
    onMoveToNewDomain?(slug)
  }

  public func moveToCurrent(_ oldDomain: String) {
    guard canMove, let slug = selectedSlug else { return }
    onMoveToCurrent?(slug, oldDomain)
  }

  /// Checks the selected backend's Current public domain via the shared
  /// `PublicLinkHealthStore`, letting it resolve the latest asset key.
  public func checkCurrentPublicLink() async {
    guard let details, let linkHealth else { return }
    _ = await linkHealth.checkBackend(
      slug: details.slug,
      bucket: details.bucket,
      urlPrefix: details.urlPrefix,
      sampleKey: nil
    )
  }

  /// The counts, read again (Settings opening, after a move or a scan).
  public func loadDomainLinks() async {
    guard let slug = selectedSlug, let reader = domainLinksReader else {
      domainLinks = nil
      return
    }
    let counts = try? await reader.domainLinkCounts(slug: slug)
    guard selectedSlug == slug else { return }
    domainLinks = counts
  }

  /// Add Domain: the footer becomes a field.
  public func beginOldDomainAddition() {
    guard canEditOldDomains else { return }
    oldDomainDraft = ""
    oldDomainError = nil
  }

  public func updateOldDomainDraft(_ value: String) {
    guard oldDomainDraft != nil else { return }
    oldDomainDraft = value
    oldDomainError = nil
  }

  public func cancelOldDomainAddition() {
    oldDomainDraft = nil
    oldDomainError = nil
  }

  public var canSubmitOldDomain: Bool {
    guard let draft = oldDomainDraft else { return false }
    return canEditOldDomains && !draft.trimmingCharacters(in: .whitespaces).isEmpty && oldDomainError == nil
  }

  public func submitOldDomain() async {
    guard canSubmitOldDomain, let draft = oldDomainDraft else { return }
    await addOldDomain(draft)
    if oldDomainError == nil { oldDomainDraft = nil }
  }

  /// Make Current on an Old row: the alert asks first.
  public func requestMakeCurrent(_ row: BackendDomainRow) {
    guard !row.isCurrent, canEditOldDomains, !isMigrationBusy else { return }
    pendingMakeCurrent = row
    operationMessage = nil
  }

  public func cancelMakeCurrent() {
    pendingMakeCurrent = nil
  }

  /// The alert's Make Current: new links use `row`'s domain and the one it
  /// replaces joins the Old ones. No file changes and nothing is scanned:
  /// links on every registered domain are linked already. Takes the
  /// presented row, since the alert's dismissal clears `pendingMakeCurrent`
  /// before the button's task runs.
  public func confirmMakeCurrent(_ row: BackendDomainRow) async {
    pendingMakeCurrent = nil
    guard !isMigrationBusy, let slug = selectedSlug, let writer = oldDomainsWriter else { return }
    do {
      let updated = try await writer.makeCurrent(row.prefix, slug: slug)
      guard selectedSlug == slug else { return }
      details = updated
      linkHealth?.syncBackendPrefix(
        slug: updated.slug, bucket: updated.bucket, urlPrefix: updated.urlPrefix)
      rows = try await reader.backends()
      oldDomainError = nil
      await loadDomainLinks()
      await onDomainsChanged?()
    } catch {
      operationMessage = DomainCopy.message(error)
    }
  }

  // MARK: - Old Domains

  public var canEditOldDomains: Bool { oldDomainsWriter != nil && details != nil }

  /// +: registers the prefix on the selected backend. Only
  /// `backend_prefix_history` changes; the current prefix stays.
  public func addOldDomain(_ urlPrefix: String) async {
    // The references under it read as old only after a scan; a Remove
    // changes no reference, so it does not scan.
    await editOldDomains(scans: true) { writer, slug in try await writer.addOldDomain(urlPrefix, slug: slug) }
  }

  /// −: removes the registration.
  public func removeOldDomain(_ urlPrefix: String) async {
    await editOldDomains { writer, slug in try await writer.removeOldDomain(urlPrefix, slug: slug) }
  }

  private func editOldDomains(
    scans: Bool = false, _ edit: (BackendOldDomainsWriting, String) async throws -> BackendDetails
  ) async {
    guard let slug = selectedSlug, let writer = oldDomainsWriter else { return }
    do {
      let updated = try await edit(writer, slug)
      guard selectedSlug == slug else { return }
      details = updated
      oldDomainError = nil
      await loadDomainLinks()
      await onDomainsChanged?()
      if scans { onScanBackend?(slug) }
    } catch {
      oldDomainError = DomainCopy.message(error)
    }
  }

  /// Whether there is a switch to offer for where credentials are kept.
  public var canMoveCredentials: Bool { credentialSwitcher != nil }

  /// Moves every backend's credentials, of every library, between the
  /// Keychain and the file.
  public func setCredentialsInFile(_ inFile: Bool) async {
    let destination: CredentialLocation = inFile ? .file : .keychain
    guard let credentialSwitcher, !isMovingCredentials, destination != credentialLocation
    else { return }
    isMovingCredentials = true
    defer { isMovingCredentials = false }
    credentialMoveError = nil
    do {
      // Off the main actor: the Keychain may stop to ask the user.
      let move = try await Task.detached { try credentialSwitcher.move(to: destination) }.value
      if !move.leftInKeychain.isEmpty {
        credentialMoveError =
          "Moved, but these Keychain items could not be removed: "
          + move.leftInKeychain.joined(separator: ", ")
      }
    } catch {
      // These errors name references and files, never a secret.
      credentialMoveError = "Credentials were not moved. \(error)"
    }
    credentialLocation = credentialSwitcher.location
    if let slug = selectedSlug, let refreshed = try? await reader.backend(slug: slug),
      selectedSlug == slug
    {
      details = refreshed
    }
  }

  public func beginCredentialsEntry() {
    guard credentialsWriter != nil, details?.keychainReference.isEmpty == false else { return }
    clearCredentialFields()
    credentialsSaveError = nil
    isCredentialsFormPresented = true
  }

  public func updateCredentialAccessKeyID(_ value: String) {
    credentialAccessKeyID = value
  }

  public func updateCredentialSecretAccessKey(_ value: String) {
    credentialSecretAccessKey = value
  }

  public func cancelCredentialsEntry() {
    guard !isSavingCredentials else { return }
    resetCredentialsEntry()
  }

  public func submitCredentials() async {
    guard canSubmitCredentials, let credentialsWriter, let details else { return }
    let credentials = BackendCredentials(
      accessKeyID: credentialAccessKeyID,
      secretAccessKey: credentialSecretAccessKey)
    clearCredentialFields()
    isSavingCredentials = true
    defer { isSavingCredentials = false }
    do {
      try await credentialsWriter.storeCredentials(credentials, forBackend: details.slug)
      let refreshedDetails = try await reader.backend(slug: details.slug)
      if selectedSlug == details.slug {
        self.details = refreshedDetails
      }
      credentialsSaveError = nil
      isCredentialsFormPresented = false
      operationMessage =
        refreshedDetails.keychainReference == details.keychainReference
        ? "Credentials saved."
        : "Credentials saved under a new name. The old ones were kept for other libraries."
    } catch {
      // Credential-path errors are deliberately opaque: even a localized or
      // printable error may carry the submitted secret as an associated value.
      credentialsSaveError = "Credentials could not be saved."
    }
  }

  public func runReindexDryRun() async {
    guard canRunReindex, let slug = selectedSlug, let reindexer else { return }
    isReindexing = true
    defer { isReindexing = false }
    do {
      reindexDryRunResult = try await reindexer.run(backendSlug: slug, dryRun: true)
      reindexAppliedResult = nil
      reindexError = nil
    } catch {
      reindexError = reindexMessage(for: error)
    }
  }

  public func applyReindex() async {
    guard canApplyReindex, let slug = selectedSlug, let reindexer else { return }
    isReindexing = true
    defer { isReindexing = false }
    do {
      reindexAppliedResult = try await reindexer.run(backendSlug: slug, dryRun: false)
      reindexDryRunResult = nil
      reindexError = nil
    } catch {
      reindexError = reindexMessage(for: error)
    }
  }

  public func choosePicGoGallery() {
    guard !isImportingPicGo, let source = choosePicGoSource(picGoSourceURL) else { return }
    guard source != picGoSourceURL else { return }
    picGoSourceURL = source
    resetPicGoImportResults()
  }

  public func runPicGoDryRun() async {
    guard canRunPicGoImport, let slug = selectedSlug, let picGoImporter else { return }
    isImportingPicGo = true
    defer { isImportingPicGo = false }
    do {
      picGoDryRunResult = try await picGoImporter.run(
        source: picGoSourceURL, backendSlug: slug, dryRun: true)
      picGoAppliedResult = nil
      picGoImportError = nil
    } catch {
      picGoImportError = picGoMessage(for: error)
    }
  }

  public func applyPicGoImport() async {
    guard canApplyPicGoImport, let slug = selectedSlug, let picGoImporter else { return }
    isImportingPicGo = true
    defer { isImportingPicGo = false }
    do {
      picGoAppliedResult = try await picGoImporter.run(
        source: picGoSourceURL, backendSlug: slug, dryRun: false)
      picGoDryRunResult = nil
      picGoImportError = nil
    } catch {
      picGoImportError = picGoMessage(for: error)
    }
  }

  /// Only the list: launching the app must not read a key from the Keychain,
  /// which a backend's details do.
  public func loadRows() async {
    let currentGeneration = generation
    do {
      let rows = try await reader.backends()
      guard generation == currentGeneration else { return }
      self.rows = rows
    } catch {
      guard generation == currentGeneration else { return }
      loadError = UserFacingErrorMessage.resolve(error)
    }
  }

  public func load() async {
    generation += 1
    let currentGeneration = generation
    isLoading = true
    defer { if generation == currentGeneration { isLoading = false } }
    do {
      let rows = try await reader.backends()
      guard generation == currentGeneration else { return }
      self.rows = rows
      loadError = nil
      credentialLocation = credentialSwitcher?.location ?? .keychain
      let slug = selectedSlug.flatMap { selected in
        rows.contains(where: { $0.slug == selected }) ? selected : nil
      } ?? rows.first?.slug
      selectedSlug = slug
      if let slug {
        let loadedDetails = try await reader.backend(slug: slug)
        if details?.slug != loadedDetails.slug {
          resetReindexResults()
          resetPicGoImportResults()
          unreferenced.reset()
          missingObjects.reset()
        }
        details = loadedDetails
        await loadDomainLinks()
      } else {
        details = nil
      }
    } catch {
      guard generation == currentGeneration else { return }
      details = nil
      loadError = UserFacingErrorMessage.resolve(error)
    }
  }

  public func select(_ slug: String) async {
    generation += 1
    let currentGeneration = generation
    selectedSlug = slug
    resetCredentialsEntry()
    resetReindexResults()
    resetPicGoImportResults()
    unreferenced.reset()
    missingObjects.reset()
    oldDomainError = nil
    oldDomainDraft = nil
    pendingMakeCurrent = nil
    pendingDeletion = nil
    deletionError = nil
    connectionDraft = nil
    connectionError = nil
    pendingBucketConfirmation = nil
    operationMessage = nil
    domainLinks = nil
    isLoading = true
    defer { if generation == currentGeneration { isLoading = false } }
    do {
      details = try await reader.backend(slug: slug)
      guard generation == currentGeneration else { return }
      loadError = nil
      await loadDomainLinks()
    } catch {
      guard generation == currentGeneration else { return }
      details = nil
      loadError = UserFacingErrorMessage.resolve(error)
    }
  }

  private func resetReindexResults() {
    reindexDryRunResult = nil
    reindexAppliedResult = nil
    reindexError = nil
  }

  private func resetPicGoImportResults() {
    picGoDryRunResult = nil
    picGoAppliedResult = nil
    picGoImportError = nil
  }

  private func clearCredentialFields() {
    credentialAccessKeyID = ""
    credentialSecretAccessKey = ""
  }

  private func resetCredentialsEntry() {
    clearCredentialFields()
    credentialsSaveError = nil
    isCredentialsFormPresented = false
  }

  private func reindexMessage(for error: Error) -> String {
    if let error = error as? ReindexRunnerError {
      return error.description
    }
    if let error = error as? ReindexError {
      return error.description
    }
    return UserFacingErrorMessage.resolve(error)
  }

  public func openNotInLibrary(backendSlug: String) {
    onOpenNotInLibrary?(backendSlug)
  }

  public func openMissingObjects(backendSlug: String) {
    onOpenMissingObjects?(backendSlug)
  }

  private func picGoMessage(for error: Error) -> String {
    if let error = error as? PicGoGalleryError {
      return error.description
    }
    return UserFacingErrorMessage.resolve(error)
  }
}
