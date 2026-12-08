import Foundation
import GRDB

public enum CatalogConfigurationError: Error, Equatable, CustomStringConvertible {
  case backendNotFound(String)
  case projectNotFound(String)
  case noProjectChanges
  case invalidSourceLabel(String)
  case duplicateSourceLabel(String)
  case relativeSourcePath(String)
  case emptySourceCommand(label: String)
  case sourceCommandTooLong(label: String)
  case relativeWorkingDirectory(String)
  case tooManySources(Int)
  case projectMetaNotObject(String)
  case sourceNotFound(project: String, label: String)
  case invalidOldDomain(String)
  case oldDomainIsCurrent(String)
  case oldDomainNotFound(backend: String, prefix: String)
  /// A domain belongs to one backend; `prefix` is
  /// already `backend`'s current or old domain.
  case domainOfOtherBackend(prefix: String, backend: String)
  /// The errors of a key template and of the key it renders, in code order.
  case invalidKeyTemplate([KeyTemplateIssue])
  case backendInUse(slug: String, blockers: BackendDeletionBlockers)
  case noBackendChanges
  case invalidBackendEndpoint(String)
  case emptyBackendBucket
  case emptyBackendRegion
  case invalidSlug(String)
  case invalidBackendURLPrefix(String)
  case invalidBackendBucket(String)
  case invalidBackendRegion(String)
  /// A user name, password, query or fragment. The URL is not kept here: it
  /// may hold a secret.
  case unsupportedURLParts(field: String)
  case endpointNamesOtherBucket(endpointBucket: String, bucket: String)
  case backendAlreadyExists(String)
  /// Another process changed the credentials meanwhile; nothing was changed.
  case backendCredentialsChanged(String)
  case bucketChangeBlocked(slug: String, assetCount: Int, pendingDeletionCount: Int)

  public var description: String {
    switch self {
    case let .backendNotFound(slug):
      return "Backend '\(slug)' does not exist."
    case let .projectNotFound(slug):
      return "Project '\(slug)' does not exist."
    case .noProjectChanges:
      return "Specify at least one project setting to change."
    case let .invalidSourceLabel(label):
      return "Source label '\(label)' must be 1–64 letters, digits, '.', '_' or '-'."
    case let .duplicateSourceLabel(label):
      return "Source label '\(label)' is already used in this project."
    case let .relativeSourcePath(path):
      return "Source path '\(path)' must be absolute."
    case let .emptySourceCommand(label):
      return "Source '\(label)' needs a command."
    case let .sourceCommandTooLong(label):
      return
        "Source '\(label)' has a command longer than \(ProjectSource.maximumCommandLength) characters."
    case let .relativeWorkingDirectory(path):
      return "Working directory '\(path)' must be absolute."
    case let .tooManySources(count):
      return "A project has at most \(ProjectSettings.maximumSources) sources; got \(count)."
    case let .projectMetaNotObject(slug):
      return "Project '\(slug)' has settings that are not a JSON object; they were left unchanged."
    case let .sourceNotFound(project, label):
      return "Project '\(project)' has no source '\(label)'."
    case let .invalidOldDomain(prefix):
      return "Old domain '\(prefix)' must be an http:// or https:// URL with a host."
    case let .oldDomainIsCurrent(prefix):
      return "'\(prefix)' is the backend's current URL prefix."
    case let .oldDomainNotFound(backend, prefix):
      return "Backend '\(backend)' has no old domain '\(prefix)'."
    case let .domainOfOtherBackend(prefix, backend):
      return "'\(prefix)' is already a domain of backend '\(backend)'. A domain belongs to one backend."
    case let .invalidKeyTemplate(issues):
      return issues.map(\.message).joined(separator: "\n")
    case let .backendInUse(slug, blockers):
      var parts: [String] = []
      if blockers.assetCount > 0 {
        parts.append("\(blockers.assetCount) \(blockers.assetCount == 1 ? "asset" : "assets")")
      }
      if blockers.pendingDeletionCount > 0 {
        parts.append(
          "\(blockers.pendingDeletionCount) pending \(blockers.pendingDeletionCount == 1 ? "deletion" : "deletions")"
        )
      }
      if !blockers.projectSlugs.isEmpty {
        let projectWord = blockers.projectSlugs.count == 1 ? "project" : "projects"
        parts.append("\(projectWord) (\(blockers.projectSlugs.joined(separator: ", ")))")
      }
      return "Backend '\(slug)' is in use by \(parts.joined(separator: ", ")) and cannot be removed."
    case .noBackendChanges:
      return "Specify at least one backend setting to change."
    case let .invalidBackendEndpoint(endpoint):
      return "Endpoint '\(endpoint)' must be an http:// or https:// URL with a host."
    case .emptyBackendBucket:
      return "Bucket must not be empty."
    case .emptyBackendRegion:
      return "Region must not be empty."
    case let .invalidSlug(slug):
      return "Slug '\(slug)' may contain only lowercase ASCII letters, digits, and inner hyphens."
    case let .invalidBackendURLPrefix(prefix):
      return "URL prefix '\(prefix)' must be an http:// or https:// URL with a host."
    case let .invalidBackendBucket(bucket):
      return "Bucket '\(bucket)' must be a bucket's name, without spaces or slashes."
    case let .invalidBackendRegion(region):
      return "Region '\(region)' must not contain spaces or slashes."
    case let .unsupportedURLParts(field):
      return "\(field) must not contain a user name, password, query, or fragment."
    case let .endpointNamesOtherBucket(endpointBucket, bucket):
      return
        "The endpoint ends in bucket '\(endpointBucket)', but the bucket is '\(bucket)'. "
        + "Remove the bucket from the endpoint."
    case let .backendCredentialsChanged(slug):
      return "The credentials of backend '\(slug)' were changed elsewhere. Nothing was changed; try again."
    case let .backendAlreadyExists(slug):
      return "Backend '\(slug)' already exists."
    case let .bucketChangeBlocked(slug, assetCount, pendingDeletionCount):
      var parts: [String] = []
      if assetCount > 0 {
        parts.append("\(assetCount) \(assetCount == 1 ? "asset" : "assets")")
      }
      if pendingDeletionCount > 0 {
        parts.append(
          "\(pendingDeletionCount) pending \(pendingDeletionCount == 1 ? "deletion" : "deletions")"
        )
      }
      return "Backend '\(slug)' still has \(parts.joined(separator: " and ")). "
        + "Changing the bucket will not move existing objects and requires explicit confirmation."
    }
  }
}

public struct ProjectDeletionSummary: Codable, Equatable, Sendable {
  public let slug: String
  public let name: String
  public let memberAssetCount: Int
  public let scanCount: Int
  public let usageCount: Int

  public init(
    slug: String,
    name: String,
    memberAssetCount: Int,
    scanCount: Int,
    usageCount: Int
  ) {
    self.slug = slug
    self.name = name
    self.memberAssetCount = memberAssetCount
    self.scanCount = scanCount
    self.usageCount = usageCount
  }
}

public struct BackendDeletionBlockers: Equatable, Sendable {
  public let assetCount: Int
  public let pendingDeletionCount: Int
  public let projectSlugs: [String]

  public init(assetCount: Int, pendingDeletionCount: Int, projectSlugs: [String]) {
    self.assetCount = assetCount
    self.pendingDeletionCount = pendingDeletionCount
    self.projectSlugs = projectSlugs
  }
}

public struct BackendDeletionSummary: Equatable, Sendable {
  public let slug: String
  public let bucket: String
  public let domainCount: Int
  public let keychainReference: String
  /// Another library may use the Keychain entry: leave it when the backend
  /// is removed.
  public let credentialsMayBeShared: Bool

  public init(
    slug: String, bucket: String, domainCount: Int, keychainReference: String,
    credentialsMayBeShared: Bool = false
  ) {
    self.credentialsMayBeShared = credentialsMayBeShared
    self.slug = slug
    self.bucket = bucket
    self.domainCount = domainCount
    self.keychainReference = keychainReference
  }
}

public struct BackendConnectionUpdate: Equatable, Sendable {
  public let before: Backend
  public let after: Backend
  public let changed: Bool
  public let assetCount: Int
  public let pendingDeletionCount: Int

  public init(
    before: Backend,
    after: Backend,
    changed: Bool,
    assetCount: Int,
    pendingDeletionCount: Int
  ) {
    self.before = before
    self.after = after
    self.changed = changed
    self.assetCount = assetCount
    self.pendingDeletionCount = pendingDeletionCount
  }
}
public struct RewriteMap: Codable, Equatable, Sendable {
  public let schema: Int
  public let current: String
  public let retired: [String]

  public init(schema: Int = 1, current: String, retired: [String]) {
    self.schema = schema
    self.current = current
    self.retired = retired
  }
}

/// What `setProject` does to a project's key template.
public enum KeyTemplateChange: Equatable, Sendable {
  case unchanged
  /// Validated first; the default template's text is stored as NULL.
  case set(String)
  /// Back to the default template (NULL).
  case reset
}

public enum CatalogConfiguration {
  /// Validates and normalizes every field first. Stores no credentials; see
  /// `addBackend(slug:connection:credentials:…)`.
  public static func addBackend(
    slug: String,
    endpoint: String,
    bucket: String,
    region: String,
    urlPrefix: String,
    keychainReference: String,
    meta: String = "{}",
    to database: DatabasePool,
    now: Date = Date()
  ) throws -> Backend {
    try BackendValidation.slug(slug)
    let connection = try BackendConnection(
      endpoint: endpoint, bucket: bucket, region: region, urlPrefix: urlPrefix
    ).normalized()
    let timestamp = timestamp(now)
    let backend = Backend(
      slug: slug,
      kind: "s3",
      endpoint: connection.endpoint,
      bucket: connection.bucket,
      region: connection.region,
      urlPrefix: connection.urlPrefix,
      keychainRef: keychainReference,
      meta: meta,
      createdAt: timestamp,
      updatedAt: timestamp
    )
    return try database.write { db in
      guard try Backend.filter(Column("slug") == slug).isEmpty(db) else {
        throw CatalogConfigurationError.backendAlreadyExists(slug)
      }
      let inserted = try backend.insertAndFetch(db)
      try CatalogDomains.addCurrent(of: inserted, in: db)
      // With a second backend, a project without one no longer has only one
      // to mean: it keeps the one it has been using.
      if try Backend.fetchCount(db) == 2,
        let first = try Backend.filter(Column("id") != inserted.id!).fetchOne(db)
      {
        try fillEmptyProjectBackends(with: first.id!, at: timestamp, db)
      }
      return inserted
    }
  }

  /// In a catalog with one backend, gives it to every project that has
  /// none. `Database.migrate` runs it on every open; it writes only when
  /// there is something to fill. With several backends nothing is guessed.
  static func fillMissingProjectBackends(
    in database: DatabasePool, now: Date = Date()
  ) throws {
    func onlyBackend(_ db: GRDB.Database) throws -> Int64? {
      guard try Project.filter(Column("backend_id") == nil).fetchCount(db) > 0 else { return nil }
      let backends = try Backend.limit(2).fetchAll(db)
      return backends.count == 1 ? backends[0].id : nil
    }
    guard try database.read(onlyBackend) != nil else { return }
    let timestamp = timestamp(now)
    try database.write { db in
      guard let backendID = try onlyBackend(db) else { return }
      try fillEmptyProjectBackends(with: backendID, at: timestamp, db)
    }
  }

  private static func fillEmptyProjectBackends(
    with backendID: Int64, at timestamp: String, _ db: GRDB.Database
  ) throws {
    try db.execute(
      sql: "UPDATE project SET backend_id = ?, updated_at = ? WHERE backend_id IS NULL",
      arguments: [backendID, timestamp])
  }

  public static func backends(in database: DatabasePool) throws -> [Backend] {
    try database.read { db in
      try Backend.order(Column("slug")).fetchAll(db)
    }
  }

  public static func backend(slug: String, in database: DatabasePool) throws -> Backend {
    try database.read { db in
      guard let backend = try Backend.filter(Column("slug") == slug).fetchOne(db) else {
        throw CatalogConfigurationError.backendNotFound(slug)
      }
      return backend
    }
  }

  /// Moves a backend to another Keychain entry. Refused when it no longer
  /// has the reference the caller read, so a concurrent change is not lost.
  static func replaceKeychainReference(
    slug: String,
    from current: String,
    to reference: String,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> Backend {
    try database.write { db in
      guard var backend = try Backend.filter(Column("slug") == slug).fetchOne(db) else {
        throw CatalogConfigurationError.backendNotFound(slug)
      }
      guard backend.keychainRef == current else {
        throw CatalogConfigurationError.backendCredentialsChanged(slug)
      }
      backend.keychainRef = reference
      backend.updatedAt = timestamp(now)
      try backend.update(db)
      return backend
    }
  }

  /// Removes a backend when nothing references it (no assets, no pending
  /// deletions, no projects). Domains and prefix history cascade; run records
  /// keep their history with `backend_id` cleared. Keychain cleanup is left
  /// to the caller when `dryRun == false`, who must leave an entry the
  /// summary says may be shared.
  ///
  /// - Parameter mayBeShared: whether another library may use a reference. By
  ///   default only its name is looked at; a caller that knows the other
  ///   libraries can answer better.
  public static func deleteBackend(
    slug: String,
    dryRun: Bool = false,
    mayBeShared: (String) -> Bool = isLegacyKeychainReference,
    in database: DatabasePool
  ) throws -> BackendDeletionSummary {
    func plan(_ db: GRDB.Database) throws -> (id: Int64, summary: BackendDeletionSummary) {
      guard let backend = try Backend.filter(Column("slug") == slug).fetchOne(db),
        let backendID = backend.id
      else {
        throw CatalogConfigurationError.backendNotFound(slug)
      }
      let assetCount = try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM asset WHERE backend_id = ?", arguments: [backendID]
      ) ?? 0
      let pendingDeletionCount = try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM pending_deletion WHERE backend_id = ?",
        arguments: [backendID]
      ) ?? 0
      let projectSlugs = try String.fetchAll(
        db, sql: "SELECT slug FROM project WHERE backend_id = ? ORDER BY slug",
        arguments: [backendID]
      )
      if assetCount > 0 || pendingDeletionCount > 0 || !projectSlugs.isEmpty {
        throw CatalogConfigurationError.backendInUse(
          slug: slug,
          blockers: BackendDeletionBlockers(
            assetCount: assetCount,
            pendingDeletionCount: pendingDeletionCount,
            projectSlugs: projectSlugs
          )
        )
      }
      let domainCount = try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM domain WHERE backend_id = ?", arguments: [backendID]
      ) ?? 0
      return (
        backendID,
        BackendDeletionSummary(
          slug: backend.slug,
          bucket: backend.bucket,
          domainCount: domainCount,
          keychainReference: backend.keychainRef
        )
      )
    }

    let summary =
      dryRun
      ? try database.read { db in try plan(db).summary }
      : try database.write { db in
        let (backendID, summary) = try plan(db)
        try db.execute(sql: "DELETE FROM backend WHERE id = ?", arguments: [backendID])
        return summary
      }
    // Outside the transaction: the caller may read other libraries.
    return BackendDeletionSummary(
      slug: summary.slug, bucket: summary.bucket, domainCount: summary.domainCount,
      keychainReference: summary.keychainReference,
      credentialsMayBeShared: !summary.keychainReference.isEmpty
        && mayBeShared(summary.keychainReference))
  }

  /// Updates a backend's S3 connection fields (`endpoint`, `bucket`, `region`)
  /// without changing `url_prefix`, `domain`, or `backend_prefix_history`.
  /// Changing `bucket` when assets or pending deletions exist requires
  /// `confirmed: true`.
  public static func setBackendConnection(
    slug: String,
    endpoint: String? = nil,
    bucket: String? = nil,
    region: String? = nil,
    confirmed: Bool = false,
    dryRun: Bool = false,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> BackendConnectionUpdate {
    guard endpoint != nil || bucket != nil || region != nil else {
      throw CatalogConfigurationError.noBackendChanges
    }
    let normalizedEndpoint = try endpoint.map(BackendValidation.endpoint)
    let normalizedBucket = try bucket.map(BackendValidation.bucket)
    let normalizedRegion = try region.map(BackendValidation.region)

    let writeTimestamp = timestamp(now)
    func evaluate(_ db: GRDB.Database) throws -> BackendConnectionUpdate {
      guard let before = try Backend.filter(Column("slug") == slug).fetchOne(db),
        let backendID = before.id
      else {
        throw CatalogConfigurationError.backendNotFound(slug)
      }
      let assetCount = try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM asset WHERE backend_id = ?", arguments: [backendID]
      ) ?? 0
      let pendingDeletionCount = try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM pending_deletion WHERE backend_id = ?",
        arguments: [backendID]
      ) ?? 0
      var after = before
      if let normalizedBucket { after.bucket = normalizedBucket }
      if let normalizedEndpoint {
        after.endpoint = try BackendValidation.endpointAndBucket(
          endpoint: normalizedEndpoint, bucket: after.bucket
        ).endpoint
      }
      if let normalizedRegion { after.region = normalizedRegion }
      let changed =
        after.endpoint != before.endpoint
        || after.bucket != before.bucket
        || after.region != before.region
      if after.bucket != before.bucket, assetCount > 0 || pendingDeletionCount > 0, !confirmed {
        throw CatalogConfigurationError.bucketChangeBlocked(
          slug: slug,
          assetCount: assetCount,
          pendingDeletionCount: pendingDeletionCount
        )
      }
      if changed, !dryRun {
        after.updatedAt = writeTimestamp
        try after.update(db)
      }
      return BackendConnectionUpdate(
        before: before,
        after: after,
        changed: changed,
        assetCount: assetCount,
        pendingDeletionCount: pendingDeletionCount
      )
    }

    if dryRun {
      return try database.read(evaluate)
    }
    return try database.write(evaluate)
  }

  public static func addProject(
    slug: String,
    name: String,
    keyPrefix: String,
    keyTemplate: String? = nil,
    backendSlug: String,
    to database: DatabasePool,
    now: Date = Date()
  ) throws -> Project {
    let timestamp = timestamp(now)
    let storedTemplate = try keyTemplate.flatMap {
      try validatedKeyTemplate($0, keyPrefix: keyPrefix, now: now)
    }
    return try database.write { db in
      guard let backend = try Backend.filter(Column("slug") == backendSlug).fetchOne(db),
        let backendID = backend.id
      else {
        throw CatalogConfigurationError.backendNotFound(backendSlug)
      }
      let project = Project(
        slug: slug,
        name: name,
        keyPrefix: normalizeKeyPrefix(keyPrefix),
        keyTemplate: storedTemplate,
        backendID: backendID,
        createdAt: timestamp,
        updatedAt: timestamp
      )
      return try project.insertAndFetch(db)
    }
  }

  public static func projects(in database: DatabasePool) throws -> [Project] {
    try database.read { db in
      try Project.order(Column("slug")).fetchAll(db)
    }
  }

  public static func setProject(
    slug: String,
    name: String?,
    keyPrefix: String?,
    backendSlug: String?,
    keyTemplate: KeyTemplateChange = .unchanged,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> Project {
    guard name != nil || keyPrefix != nil || backendSlug != nil || keyTemplate != .unchanged
    else {
      throw CatalogConfigurationError.noProjectChanges
    }
    let timestamp = timestamp(now)
    return try database.write { db in
      guard var project = try Project.filter(Column("slug") == slug).fetchOne(db) else {
        throw CatalogConfigurationError.projectNotFound(slug)
      }
      if let name {
        project.name = name
      }
      if let keyPrefix {
        project.keyPrefix = normalizeKeyPrefix(keyPrefix)
      }
      switch keyTemplate {
      case .unchanged:
        break
      case let .set(template):
        project.keyTemplate = try validatedKeyTemplate(
          template, keyPrefix: project.keyPrefix, now: now)
      case .reset:
        project.keyTemplate = nil
      }
      if let backendSlug {
        guard let backend = try Backend.filter(Column("slug") == backendSlug).fetchOne(db),
          let backendID = backend.id
        else {
          throw CatalogConfigurationError.backendNotFound(backendSlug)
        }
        project.backendID = backendID
      }
      project.updatedAt = timestamp
      try project.update(db)
      return project
    }
  }

  /// Deletes a project and its membership, scan, and usage rows without
  /// touching any `asset` rows or remote objects.
  public static func deleteProject(
    slug: String,
    dryRun: Bool = false,
    in database: DatabasePool
  ) throws -> ProjectDeletionSummary {
    func plan(_ db: GRDB.Database) throws -> (id: Int64, summary: ProjectDeletionSummary) {
      guard let project = try Project.filter(Column("slug") == slug).fetchOne(db),
        let projectID = project.id
      else {
        throw CatalogConfigurationError.projectNotFound(slug)
      }
      let memberAssetCount = try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM asset_project WHERE project_id = ?", arguments: [projectID]
      ) ?? 0
      let scanCount = try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM scan WHERE project_id = ?", arguments: [projectID]
      ) ?? 0
      let usageCount = try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM usage WHERE project_id = ?", arguments: [projectID]
      ) ?? 0
      return (
        projectID,
        ProjectDeletionSummary(
          slug: project.slug,
          name: project.name,
          memberAssetCount: memberAssetCount,
          scanCount: scanCount,
          usageCount: usageCount
        )
      )
    }

    if dryRun {
      return try database.read { db in try plan(db).summary }
    }
    return try database.write { db in
      let (projectID, summary) = try plan(db)
      try db.execute(sql: "DELETE FROM usage WHERE project_id = ?", arguments: [projectID])
      try db.execute(
        sql: "UPDATE project SET last_scan_id = NULL WHERE id = ?", arguments: [projectID])
      try db.execute(sql: "DELETE FROM scan WHERE project_id = ?", arguments: [projectID])
      try db.execute(sql: "DELETE FROM project WHERE id = ?", arguments: [projectID])
      return summary
    }
  }

  /// Deprecated: a project is meant to name the backend it uploads to. This
  /// leaves it without one, and in a catalog with a single backend the next
  /// open fills that one back in. It stays until the settings pane stops
  /// calling it.
  public static func clearProjectBackend(
    slug: String,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> Project {
    let timestamp = timestamp(now)
    return try database.write { db in
      guard var project = try Project.filter(Column("slug") == slug).fetchOne(db) else {
        throw CatalogConfigurationError.projectNotFound(slug)
      }
      project.backendID = nil
      project.updatedAt = timestamp
      try project.update(db)
      return project
    }
  }

  public static func setBackendURLPrefix(
    slug: String,
    urlPrefix: String,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> Backend {
    try CatalogDomains.makeCurrent(
      prefix: trimTrailingSlashes(urlPrefix), backend: slug, in: database, now: now)
  }

  public static func rewriteMap(
    backendSlug: String,
    in database: DatabasePool
  ) throws -> RewriteMap {
    try database.read { db in
      guard let backend = try Backend.filter(Column("slug") == backendSlug).fetchOne(db),
        let backendID = backend.id
      else {
        throw CatalogConfigurationError.backendNotFound(backendSlug)
      }
      return RewriteMap(
        current: backend.urlPrefix,
        retired: try CatalogDomains.oldPrefixes(backendID: backendID, in: db)
          .filter { $0 != backend.urlPrefix }
      )
    }
  }

  /// The value to store for `template` (nil for the default template), or
  /// the template's errors.
  private static func validatedKeyTemplate(
    _ template: String, keyPrefix: String, now: Date
  ) throws -> String? {
    let evaluation = KeyTemplate.evaluate(template, keyPrefix: keyPrefix, date: now)
    guard evaluation.isValid else {
      throw CatalogConfigurationError.invalidKeyTemplate(evaluation.errors)
    }
    return KeyTemplate.storedValue(for: template)
  }

  private static func normalizeKeyPrefix(_ prefix: String) -> String {
    prefix.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
  }

  private static func trimTrailingSlashes(_ value: String) -> String {
    var result = value
    while result.last == "/" {
      result.removeLast()
    }
    return result
  }

  private static func timestamp(_ date: Date) -> String {
    ThreadLocalFormatters.internetISO8601String(from: date)
  }

  // MARK: - Project settings in `project.meta`

  /// A project's sources and usage tracking, read tolerantly from
  /// `project.meta`: a value that is not a JSON object reads as none.
  public static func projectSettings(slug: String, in database: DatabasePool) throws
    -> ProjectSettings
  {
    try database.read { db in
      guard let project = try Project.filter(Column("slug") == slug).fetchOne(db) else {
        throw CatalogConfigurationError.projectNotFound(slug)
      }
      return ProjectSettings(meta: project.meta)
    }
  }

  /// Replaces a project's sources. Labels must match
  /// `ProjectSettings`' label rule and be unique
  /// within the project, paths and working directories must be absolute
  /// (they are stored standardized), a command is stored trimmed, not empty
  /// and at most `ProjectSource.maximumCommandLength` characters, and a
  /// project has at most 16 sources. Every other key in
  /// `meta` is kept; a `meta` that is not a JSON object is left untouched
  /// and the write is refused.
  @discardableResult
  public static func setProjectSources(
    slug: String,
    _ sources: [ProjectSource],
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> ProjectSettings {
    guard sources.count <= ProjectSettings.maximumSources else {
      throw CatalogConfigurationError.tooManySources(sources.count)
    }
    var seen = Set<String>()
    var normalized: [ProjectSource] = []
    for var source in sources {
      guard ProjectSource.isValidLabel(source.label) else {
        throw CatalogConfigurationError.invalidSourceLabel(source.label)
      }
      guard seen.insert(source.label).inserted else {
        throw CatalogConfigurationError.duplicateSourceLabel(source.label)
      }
      switch source.kind {
      case .folder:
        guard source.path.hasPrefix("/") else {
          throw CatalogConfigurationError.relativeSourcePath(source.path)
        }
        source.path = URL(fileURLWithPath: source.path).standardizedFileURL.path
        normalized.append(
          ProjectSource(
            label: source.label, path: source.path, include: source.include,
            exclude: source.exclude))
      case .command:
        let command = source.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
          throw CatalogConfigurationError.emptySourceCommand(label: source.label)
        }
        guard command.count <= ProjectSource.maximumCommandLength else {
          throw CatalogConfigurationError.sourceCommandTooLong(label: source.label)
        }
        guard source.workingDirectory.hasPrefix("/") else {
          throw CatalogConfigurationError.relativeWorkingDirectory(source.workingDirectory)
        }
        normalized.append(
          ProjectSource(
            label: source.label, command: command,
            workingDirectory: URL(fileURLWithPath: source.workingDirectory)
              .standardizedFileURL.path))
      }
    }
    return try updateProjectMeta(slug: slug, in: database, now: now) { object in
      object["sources"] = normalized.map(\.json)
    }
  }

  @discardableResult
  public static func setUsageTracking(
    slug: String,
    _ tracking: UsageTracking,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> ProjectSettings {
    try updateProjectMeta(slug: slug, in: database, now: now) { object in
      object["usageTracking"] = tracking.rawValue
    }
  }

  /// Changes a project's upload compression, starting from what is stored
  /// (or the default when nothing is), in one write transaction.
  @discardableResult
  public static func setCompression(
    slug: String,
    in database: DatabasePool,
    now: Date = Date(),
    _ change: (inout ProjectCompression) -> Void
  ) throws -> ProjectSettings {
    try updateProjectMeta(slug: slug, in: database, now: now) { object in
      var compression = object["compression"].map(ProjectCompression.init(json:)) ?? ProjectCompression()
      change(&compression)
      object["compression"] = compression.json
    }
  }

  @discardableResult
  public static func setAutoScan(
    slug: String,
    _ autoScan: ProjectAutoScan,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> ProjectSettings {
    try updateProjectMeta(slug: slug, in: database, now: now) { object in
      object["autoScan"] = autoScan.json
    }
  }

  /// Read → change one key → write back, in one write transaction.
  private static func updateProjectMeta(
    slug: String,
    in database: DatabasePool,
    now: Date,
    _ change: (inout [String: Any]) -> Void
  ) throws -> ProjectSettings {
    let timestamp = timestamp(now)
    return try database.write { db in
      guard var project = try Project.filter(Column("slug") == slug).fetchOne(db) else {
        throw CatalogConfigurationError.projectNotFound(slug)
      }
      guard var object = ProjectSettings.object(project.meta) else {
        throw CatalogConfigurationError.projectMetaNotObject(slug)
      }
      change(&object)
      let data = try JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
      project.meta = String(decoding: data, as: UTF8.self)
      project.updatedAt = timestamp
      try project.update(db)
      return ProjectSettings(meta: project.meta)
    }
  }
}
