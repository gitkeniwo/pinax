import ArgumentParser
import CatalogCore
import Foundation

// The `--format json` documents of the commands, and what they share.
// Each document carries a `schema` string, `pinax.<name>.v1`; keys are
// snake_case; a missing value is `null`, never an absent key. Standard output
// holds the document only.
//
// Some older documents differ and keep their shape, because scripts and other
// commands read them: those with an integer `schema` (docs/CLI.md lists them)
// and the bare array of `project source ls`.

enum OutputFormat: String, ExpressibleByArgument, CaseIterable {
  case table
  case json
}

func encodedJSON<T: Encodable>(_ value: T) throws -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  return String(decoding: try encoder.encode(value), as: UTF8.self)
}

/// An optional that encodes as `null` when empty; synthesized `Encodable`
/// would leave the key out.
@propertyWrapper
struct ExplicitNull<Value: Encodable>: Encodable {
  var wrappedValue: Value?

  init(wrappedValue: Value?) {
    self.wrappedValue = wrappedValue
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    if let wrappedValue {
      try container.encode(wrappedValue)
    } else {
      try container.encodeNil()
    }
  }
}

// MARK: - pinax show

struct AssetDocument: Encodable {
  let schema = "pinax.asset.v1"
  let asset: AssetRecordJSON

  init(_ details: CatalogAssetDetails) {
    asset = AssetRecordJSON(details)
  }
}

/// The fields `show` prints as a table; `source` is the source line's kind.
struct AssetRecordJSON: Encodable {
  @ExplicitNull var id: Int64?
  let sha256: String
  let backend: String
  let key: String
  let url: String
  let bytes: Int64
  @ExplicitNull var width: Int?
  @ExplicitNull var height: Int?
  let mime: String
  @ExplicitNull var originalFilename: String?
  let state: String
  let pinned: Bool
  let favorite: Bool
  let labels: [String]
  @ExplicitNull var note: String?
  /// An `AssetSource`, in its command-line spelling.
  let source: String
  /// The stored string, not parsed.
  let meta: String
  let uploadedAt: String
  let createdAt: String
  let updatedAt: String
  let tags: [String]
  let projects: [ProjectUsageJSON]

  init(_ details: CatalogAssetDetails) {
    let asset = details.item.asset
    id = asset.id
    sha256 = asset.sha256
    backend = details.item.backend.slug
    key = asset.key
    url = details.item.url
    bytes = asset.byteSize
    width = asset.width
    height = asset.height
    mime = asset.mime
    originalFilename = asset.originalFilename
    state = asset.state
    pinned = asset.pinned
    favorite = details.favorite
    labels = details.labels.map(\.rawValue)
    source = AssetSource.of(meta: asset.meta).commandLineName
    note = asset.note
    meta = asset.meta
    uploadedAt = asset.uploadedAt
    createdAt = asset.createdAt
    updatedAt = asset.updatedAt
    tags = details.tags
    projects = details.projects.map {
      ProjectUsageJSON(slug: $0.slug, name: $0.name, liveUsage: $0.liveUsageCount)
    }
  }

  enum CodingKeys: String, CodingKey {
    case id, sha256, backend, key, url, bytes, width, height, mime, state, pinned, note, meta
    case favorite, labels, source, tags, projects
    case originalFilename = "original_filename"
    case uploadedAt = "uploaded_at"
    case createdAt = "created_at"
    case updatedAt = "updated_at"
  }
}

struct ProjectUsageJSON: Encodable {
  let slug: String
  let name: String
  let liveUsage: Int

  enum CodingKeys: String, CodingKey {
    case slug, name
    case liveUsage = "live_usage"
  }
}

// MARK: - pinax doctor

/// A `DoctorReport`'s checks. The report's own integer `schema` stays in
/// CatalogCore.
struct DoctorDocument: Encodable {
  let schema = "pinax.doctor.v1"
  let checks: [DoctorCheck]

  init(_ report: DoctorReport) {
    checks = report.checks
  }
}

// MARK: - pinax object head

struct ObjectDocument: Encodable {
  let schema = "pinax.object.v1"
  let backend: String
  let key: String
  let bytes: Int64
  @ExplicitNull var contentType: String?
  /// As sent, quotes included.
  @ExplicitNull var etag: String?
  @ExplicitNull var cacheControl: String?
  @ExplicitNull var lastModified: String?
  let metadata: [String: String]

  init(_ head: S3ObjectHead, backend: String) {
    self.backend = backend
    key = head.key
    bytes = head.byteSize
    contentType = head.mime
    etag = head.etag
    cacheControl = head.cacheControl
    lastModified = head.lastModified
    metadata = head.metadata
  }

  enum CodingKeys: String, CodingKey {
    case schema, backend, key, bytes, etag, metadata
    case contentType = "content_type"
    case cacheControl = "cache_control"
    case lastModified = "last_modified"
  }
}

// MARK: - pinax archive, unarchive, favorite, label, project link, unlink, move

/// Each asset the command resolved, before and after; the two are equal when
/// it was already there. In a dry run `after` is what would be written.
struct CurationDocument: Encodable {
  let schema = "pinax.curation.v1"
  let action: String
  let dryRun: Bool
  let assets: [CurationAssetJSON]

  init(action: String, dryRun: Bool, changes: [CurationChange]) {
    self.action = action
    self.dryRun = dryRun
    assets = changes.map {
      CurationAssetJSON(
        sha256: $0.sha256, key: $0.key, before: CurationStateJSON($0.before),
        after: CurationStateJSON($0.after))
    }
  }

  enum CodingKeys: String, CodingKey {
    case schema, action, assets
    case dryRun = "dry_run"
  }
}

struct CurationAssetJSON: Encodable {
  let sha256: String
  let key: String
  let before: CurationStateJSON
  let after: CurationStateJSON
}

struct CurationStateJSON: Encodable {
  let state: String
  let favorite: Bool
  let labels: [String]
  let projects: [String]

  init(_ state: CurationState) {
    self.state = state.state
    favorite = state.favorite
    labels = state.labels.map(\.rawValue)
    projects = state.projects
  }
}

// MARK: - pinax note show

struct NoteDocument: Encodable {
  let schema = "pinax.note.v1"
  let sha256: String
  let key: String
  @ExplicitNull var note: String?

  init(_ asset: Asset) {
    sha256 = asset.sha256
    key = asset.key
    note = asset.note
  }
}

// MARK: - pinax project ls, show

struct ProjectDocument: Encodable {
  let schema = "pinax.project.v1"
  let project: ProjectJSON
}

struct ProjectListDocument: Encodable {
  let schema = "pinax.projects.v1"
  let projects: [ProjectJSON]
}

struct ProjectJSON: Encodable {
  let slug: String
  let name: String
  let keyPrefix: String
  /// Null for the default template.
  @ExplicitNull var keyTemplate: String?
  /// The backend's slug.
  @ExplicitNull var backend: String?
  /// `tracked` or `not-tracked`, as `--usage-tracking` takes it.
  let usageTracking: String
  /// The formats a compressed upload converts, as `--convert-to-jpeg` takes
  /// them. Empty for none.
  let convertToJPEG: [String]
  let autoScan: AutoScanJSON
  /// Each as `project source ls --format json` prints it.
  let sources: [ProjectSource]
  @ExplicitNull var lastScanAt: String?
  let liveReferences: Int
  /// Active assets.
  let assets: Int

  init(_ project: Project, backend: String?, settings: ProjectSettings, summary: ProjectSummary?) {
    slug = project.slug
    name = project.name
    keyPrefix = project.keyPrefix
    keyTemplate = project.keyTemplate
    self.backend = backend
    usageTracking = UsageTrackingArgument(settings.usageTracking).rawValue
    convertToJPEG = ConvertibleFormat.ordered(settings.compression.options.convertsToJPEG)
      .map(\.rawValue)
    autoScan = AutoScanJSON(
      watch: settings.autoScan.watch, schedule: settings.autoScan.schedule.rawValue)
    sources = settings.sources
    lastScanAt = summary?.lastScanAt
    liveReferences = summary?.liveUsageCount ?? 0
    assets = summary?.assetCount ?? 0
  }

  enum CodingKeys: String, CodingKey {
    case slug, name, backend, sources, assets
    case keyPrefix = "key_prefix"
    case keyTemplate = "key_template"
    case usageTracking = "usage_tracking"
    case convertToJPEG = "convert_to_jpeg"
    case autoScan = "auto_scan"
    case lastScanAt = "last_scan_at"
    case liveReferences = "live_references"
  }
}

struct AutoScanJSON: Encodable {
  let watch: Bool
  let schedule: String
}

// MARK: - pinax backend ls, show

/// A backend without its keychain reference; nothing about credentials is
/// ever output.
struct BackendJSON: Encodable {
  let slug: String
  let kind: String
  let endpoint: String
  let bucket: String
  let region: String
  let urlPrefix: String

  init(_ backend: Backend) {
    slug = backend.slug
    kind = backend.kind
    endpoint = backend.endpoint
    bucket = backend.bucket
    region = backend.region
    urlPrefix = backend.urlPrefix
  }

  enum CodingKeys: String, CodingKey {
    case slug, kind, endpoint, bucket, region
    case urlPrefix = "url_prefix"
  }
}

struct BackendListDocument: Encodable {
  let schema = "pinax.backends.v1"
  let backends: [BackendJSON]
}

struct BackendDocument: Encodable {
  let schema = "pinax.backend.v1"
  let backend: BackendJSON
  let urlPrefixLinks: Int

  enum CodingKeys: String, CodingKey {
    case schema, backend
    case urlPrefixLinks = "url_prefix_links"
  }
}

// MARK: - pinax orphans

/// The candidates, the assets left out because their every project is not
/// tracked, and the under-scanned projects, each in its own list.
struct OrphanDocument: Encodable {
  let schema = "pinax.orphans.v1"
  @ExplicitNull var project: String?
  let minimumScans: Int
  let assets: [OrphanAssetJSON]
  let untracked: [OrphanAssetJSON]
  let untrackedProjects: [String]
  let unscannedProjects: [String]

  init(_ report: OrphanReport, project: String?, minimumScans: Int) {
    func entry(_ item: CatalogAssetItem) -> OrphanAssetJSON {
      OrphanAssetJSON(item, projects: item.asset.id.flatMap { report.projectSlugs[$0] } ?? [])
    }
    self.project = project
    self.minimumScans = minimumScans
    assets = report.assets.map(entry)
    untracked = report.untracked.map(entry)
    untrackedProjects = report.untrackedProjects
    unscannedProjects = report.unscannedProjects
  }

  enum CodingKeys: String, CodingKey {
    case schema, project, assets, untracked
    case minimumScans = "minimum_scans"
    case untrackedProjects = "untracked_projects"
    case unscannedProjects = "unscanned_projects"
  }
}

/// The keys of an asset in `ls` and `upload` JSON, and its projects.
struct OrphanAssetJSON: Encodable {
  let sha256: String
  let key: String
  let url: String
  @ExplicitNull var width: Int?
  @ExplicitNull var height: Int?
  let bytes: Int64
  let mime: String
  let filename: String
  let uploadedAt: String
  let projects: [String]

  init(_ item: CatalogAssetItem, projects: [String]) {
    let asset = PublicAsset(asset: item.asset, backend: item.backend)
    sha256 = asset.sha256
    key = asset.key
    url = asset.url
    width = asset.width
    height = asset.height
    bytes = asset.bytes
    mime = asset.mime
    filename = asset.filename
    uploadedAt = asset.uploadedAt
    self.projects = projects
  }

  enum CodingKeys: String, CodingKey {
    case sha256, key, url, width, height, bytes, mime, filename, projects
    case uploadedAt = "uploaded_at"
  }
}

// MARK: - pinax externals

/// In the table's order.
struct ExternalListDocument: Encodable {
  let schema = "pinax.externals.v1"
  @ExplicitNull var project: String?
  let items: [ExternalJSON]
}

struct ExternalJSON: Encodable {
  let project: String
  let kind: String
  let sourceReference: String
  let rawURL: String
  /// `yours` or `other`.
  let domain: String
  /// The prefix that makes it `yours`.
  @ExplicitNull var match: ExternalMatchJSON?

  init(_ reference: ExternalReference) {
    project = reference.projectSlug
    kind = reference.kind
    sourceReference = reference.sourceReference
    rawURL = reference.rawURL
    domain = reference.domain.rawValue
    match = reference.match.map {
      ExternalMatchJSON(backend: $0.backendSlug, prefix: $0.prefix, current: $0.isCurrent)
    }
  }

  enum CodingKeys: String, CodingKey {
    case project, kind, domain, match
    case sourceReference = "source_ref"
    case rawURL = "raw_url"
  }
}

struct ExternalMatchJSON: Encodable {
  let backend: String
  let prefix: String
  /// False when the prefix is one of the backend's old domains.
  let current: Bool
}

// MARK: - pinax restore

/// The rows restored per table and the two follow-ups.
struct RestoreDocument: Encodable {
  let schema = "pinax.restore.v1"
  let tables: [String: Int]
  let favorites: Int
  let backendsWithoutCredentials: [String]
  let projectsWithMissingSources: [MissingSourcesJSON]
  let compressHistoryImported: Int

  init(
    counts: CatalogTableCounts,
    followUps: CatalogRestoreFollowUps,
    compressHistoryImported: Int = 0
  ) {
    tables = Dictionary(uniqueKeysWithValues: counts.tables.map { ($0.name, $0.count) })
    favorites = counts.favorites
    backendsWithoutCredentials = followUps.backendsWithoutCredentials
    projectsWithMissingSources = followUps.projectsWithMissingSources.map {
      MissingSourcesJSON(project: $0.projectSlug, name: $0.projectName, paths: $0.paths)
    }
    self.compressHistoryImported = compressHistoryImported
  }

  enum CodingKeys: String, CodingKey {
    case schema, tables, favorites
    case backendsWithoutCredentials = "backends_without_credentials"
    case projectsWithMissingSources = "projects_with_missing_sources"
    case compressHistoryImported = "compress_history_imported"
  }
}

struct MissingSourcesJSON: Encodable {
  let project: String
  let name: String
  let paths: [String]
}

// MARK: - pinax delete

/// The plan of the named assets and, once confirmed or resumed, what became
/// of each. `--resume` has no plan.
struct DeleteDocument: Encodable {
  let schema = "pinax.delete.v1"
  let plan: [DeletePlanJSON]
  let results: [DeleteResultJSON]
}

struct DeletePlanJSON: Encodable {
  let sha256: String
  let key: String
  let backend: String
  let bytes: Int64
  /// False for an imported asset: its object stays in the bucket.
  let deletesRemote: Bool
  let liveUsage: Int

  init(_ candidate: DeletionCandidate, deletesRemote: Bool) {
    sha256 = candidate.sha256
    key = candidate.key
    backend = candidate.backendSlug
    bytes = candidate.byteSize
    self.deletesRemote = deletesRemote
    liveUsage = candidate.liveUsage
  }

  enum CodingKeys: String, CodingKey {
    case sha256, key, backend, bytes
    case deletesRemote = "deletes_remote"
    case liveUsage = "live_usage"
  }
}

struct DeleteResultJSON: Encodable {
  let key: String
  /// `deleted`, `already_gone`, `superseded`, `refused_mismatch`, `failed`,
  /// or `removed_from_catalog`.
  let outcome: String
  @ExplicitNull var error: String?

  init(key: String, outcome: String, error: String?) {
    self.key = key
    self.outcome = outcome
    self.error = error
  }

  enum CodingKeys: String, CodingKey {
    case key, outcome, error
  }
}

// MARK: - pinax delete --pending

struct PendingDeletionsDocument: Encodable {
  let schema = "pinax.pending-deletions.v1"
  let pending: [PendingDeletionJSON]
}

struct PendingDeletionJSON: Encodable {
  let backend: String
  let key: String
  let sha256: String
  let bytes: Int64
  /// `staged`, `refused` or `delete_sent`.
  let phase: String
  let attempts: Int
  @ExplicitNull var lastError: String?
  let requestedAt: String
  let updatedAt: String

  init(_ deletion: PendingDeletion) {
    backend = deletion.backendSlug
    key = deletion.key
    sha256 = deletion.sha256
    bytes = deletion.byteSize
    phase = deletion.phase.rawValue
    attempts = deletion.attempts
    lastError = deletion.lastError
    requestedAt = deletion.requestedAt
    updatedAt = deletion.updatedAt
  }

  enum CodingKeys: String, CodingKey {
    case backend, key, sha256, bytes, phase, attempts
    case lastError = "last_error"
    case requestedAt = "requested_at"
    case updatedAt = "updated_at"
  }
}

// MARK: - pinax usage scan, sync

struct UsageScanDocument: Encodable {
  let schema = "pinax.usage.scan.v1"
  let project: String
  let scanID: Int64
  let found: Int
  let files: Int
  let skipped: Int

  enum CodingKeys: String, CodingKey {
    case schema, project, found, files, skipped
    case scanID = "scan_id"
  }
}

struct UsageSyncDocument: Encodable {
  let schema = "pinax.usage.sync.v1"
  let project: String
  let scanID: Int64
  let found: Int

  enum CodingKeys: String, CodingKey {
    case schema, project, found
    case scanID = "scan_id"
  }
}

// MARK: - pinax get

struct GetDocument: Encodable {
  let schema = "pinax.get.v1"
  let outputDir: String
  let items: [GetItemJSON]

  enum CodingKeys: String, CodingKey {
    case schema, items
    case outputDir = "output_dir"
  }
}

struct GetItemJSON: Encodable {
  let sha256: String
  let key: String
  @ExplicitNull var path: String?
  @ExplicitNull var bytes: Int64?
  @ExplicitNull var error: String?
}

// MARK: - pinax object get

struct ObjectGetDocument: Encodable {
  let schema = "pinax.object.get.v1"
  let backend: String
  let key: String
  let path: String
  let sha256: String
  let bytes: Int
}

// MARK: - pinax url

struct AssetURLListDocument: Encodable {
  let schema = "pinax.urls.v1"
  let items: [AssetURLItemJSON]
}

struct AssetURLItemJSON: Encodable {
  let sha256: String
  let key: String
  let url: String
  let filename: String

  init(_ item: CatalogAssetItem) {
    let asset = PublicAsset(asset: item.asset, backend: item.backend)
    sha256 = asset.sha256
    key = asset.key
    url = asset.url
    filename = asset.filename
  }
}

// MARK: - pinax init, migrate

struct DatabaseDocument: Encodable {
  let schema = "pinax.database.v1"
  let action: String
  let path: String
}

// MARK: - pinax backend set-credentials

struct BackendCredentialsDocument: Encodable {
  let schema = "pinax.backend.credentials.v1"
  let backend: String
  let stored: Bool
}

// MARK: - pinax backend check

struct BackendCheckDocument: Encodable {
  struct Check: Encodable {
    let name: String
    /// `pass`, `fail` or `not_checked`.
    let status: String
    let detail: String
    /// What to do about a failure.
    @ExplicitNull var fix: String?
  }

  let schema = "pinax.backend.check.v1"
  let backend: String
  let ok: Bool
  let checks: [Check]
  /// Null when the list did not tell.
  @ExplicitNull var bucketHasImages: Bool?

  init(backend: String, report: BackendCheckReport) {
    self.backend = backend
    ok = !report.hasFailures
    checks = report.results.map { result in
      let name = result.item.rawValue
      switch result.outcome {
      case let .passed(detail):
        return Check(name: name, status: "pass", detail: detail, fix: nil)
      case let .failed(reason, fix):
        return Check(name: name, status: "fail", detail: reason, fix: fix)
      case let .notChecked(reason):
        return Check(name: name, status: "not_checked", detail: reason, fix: nil)
      }
    }
    bucketHasImages = report.bucketHasImages
  }

  enum CodingKeys: String, CodingKey {
    case schema, backend, ok, checks
    case bucketHasImages = "bucket_has_images"
  }
}

// MARK: - pinax backend old-domain add, rm

struct OldDomainMutationDocument: Encodable {
  let schema = "pinax.old-domain.v1"
  let action: String
  let backend: String
  let prefix: String
}

// MARK: - pinax project source add, set, rm

struct ProjectSourceDocument: Encodable {
  let schema = "pinax.project.source.v1"
  let action: String
  let project: String
  let label: String
  @ExplicitNull var source: ProjectSource?
}

// MARK: - pinax tag add, rm

struct TagMutationDocument: Encodable {
  let schema = "pinax.tag.v1"
  let action: String
  let sha256: String
  let key: String
  let tag: String
  let tags: [String]
}

// MARK: - pinax project rm

struct ProjectDeleteDocument: Encodable {
  let schema = "pinax.project-delete.v1"
  let dryRun: Bool
  let project: ProjectDeleteJSON

  init(dryRun: Bool, summary: ProjectDeletionSummary) {
    self.dryRun = dryRun
    project = ProjectDeleteJSON(summary)
  }

  enum CodingKeys: String, CodingKey {
    case schema, project
    case dryRun = "dry_run"
  }
}

struct ProjectDeleteJSON: Encodable {
  let slug: String
  let name: String
  let memberAssets: Int
  let scans: Int
  let usageReferences: Int

  init(_ summary: ProjectDeletionSummary) {
    slug = summary.slug
    name = summary.name
    memberAssets = summary.memberAssetCount
    scans = summary.scanCount
    usageReferences = summary.usageCount
  }

  enum CodingKeys: String, CodingKey {
    case slug, name, scans
    case memberAssets = "member_assets"
    case usageReferences = "usage_references"
  }
}

// MARK: - pinax backend rm, set

struct BackendDeleteDocument: Encodable {
  let schema = "pinax.backend-delete.v1"
  let dryRun: Bool
  let backend: BackendDeleteJSON

  init(dryRun: Bool, summary: BackendDeletionSummary, credentialsRemoved: Bool) {
    self.dryRun = dryRun
    backend = BackendDeleteJSON(summary, credentialsRemoved: credentialsRemoved)
  }

  enum CodingKeys: String, CodingKey {
    case schema, backend
    case dryRun = "dry_run"
  }
}

struct BackendDeleteJSON: Encodable {
  let slug: String
  let bucket: String
  let domainsRemoved: Int
  let credentialsRemoved: Bool

  init(_ summary: BackendDeletionSummary, credentialsRemoved: Bool) {
    slug = summary.slug
    bucket = summary.bucket
    domainsRemoved = summary.domainCount
    self.credentialsRemoved = credentialsRemoved
  }

  enum CodingKeys: String, CodingKey {
    case slug, bucket
    case domainsRemoved = "domains_removed"
    case credentialsRemoved = "credentials_removed"
  }
}

struct BackendSetDocument: Encodable {
  let schema = "pinax.backend-set.v1"
  let dryRun: Bool
  let changed: Bool
  let backend: BackendJSON

  init(dryRun: Bool, update: BackendConnectionUpdate) {
    self.dryRun = dryRun
    changed = update.changed
    backend = BackendJSON(update.after)
  }

  enum CodingKeys: String, CodingKey {
    case schema, changed, backend
    case dryRun = "dry_run"
  }
}

// MARK: - pinax tag rename, delete

struct TagRenameDocument: Encodable {
  let schema = "pinax.tag-rename.v1"
  let dryRun: Bool
  let oldName: String
  let newName: String
  let affectedAssets: Int
  let merged: Bool

  init(dryRun: Bool, result: TagRenameResult) {
    self.dryRun = dryRun
    oldName = result.oldName
    newName = result.newName
    affectedAssets = result.affectedAssetCount
    merged = result.merged
  }

  enum CodingKeys: String, CodingKey {
    case schema, merged
    case dryRun = "dry_run"
    case oldName = "old_name"
    case newName = "new_name"
    case affectedAssets = "affected_assets"
  }
}

struct TagDeleteDocument: Encodable {
  let schema = "pinax.tag-delete.v1"
  let dryRun: Bool
  let name: String
  let affectedAssets: Int

  init(dryRun: Bool, result: TagDeletionResult) {
    self.dryRun = dryRun
    name = result.name
    affectedAssets = result.affectedAssetCount
  }

  enum CodingKeys: String, CodingKey {
    case schema, name
    case dryRun = "dry_run"
    case affectedAssets = "affected_assets"
  }
}
