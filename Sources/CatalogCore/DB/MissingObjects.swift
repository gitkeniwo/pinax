import Foundation
import GRDB

/// A live document reference to a missing asset, parsed from `usage.source_ref`.
public struct MissingDocumentReference: Equatable, Hashable, Sendable, Codable {
  public let projectSlug: String
  public let relativePath: String
  public let line: Int?
  public let sourceReference: String

  public init(
    projectSlug: String,
    relativePath: String,
    line: Int?,
    sourceReference: String
  ) {
    self.projectSlug = projectSlug
    self.relativePath = relativePath
    self.line = line
    self.sourceReference = sourceReference
  }

  public init(projectSlug: String, sourceReference: String) {
    let parsed = Self.parse(sourceReference: sourceReference)
    self.init(
      projectSlug: projectSlug,
      relativePath: parsed.relativePath,
      line: parsed.line,
      sourceReference: sourceReference
    )
  }

  public var displayPath: String {
    "\(projectSlug) / \(relativePath)"
  }

  public var copyPath: String {
    "\(projectSlug)/\(relativePath)"
  }

  /// Splits `source_ref` on the last `#L(\d+)`. When no valid trailing line
  /// number is present, keeps the original `sourceReference` and `line = nil`.
  public static func parse(sourceReference: String) -> (relativePath: String, line: Int?) {
    guard let range = sourceReference.range(of: "#L", options: .backwards) else {
      return (sourceReference, nil)
    }
    let linePart = sourceReference[range.upperBound...]
    guard !linePart.isEmpty,
      linePart.allSatisfy({ $0.isASCII && $0.isNumber }),
      let lineNumber = Int(linePart),
      lineNumber > 0
    else {
      return (sourceReference, nil)
    }
    let pathPart = String(sourceReference[..<range.lowerBound])
    guard !pathPart.isEmpty else {
      return (sourceReference, nil)
    }
    return (pathPart, lineNumber)
  }
}

/// A confirmed-missing (HEAD 404) catalog or pending-deletion record that can
/// be safely removed from the local database without touching the bucket.
public struct MissingRemovableRecord: Equatable, Sendable, Codable, Identifiable {
  public enum Kind: Equatable, Hashable, Sendable, Codable {
    case asset(id: Int64, state: AssetState)
    case pendingDeletion(id: Int64)
  }

  public let kind: Kind
  public let key: String
  public let sha256: String
  public let byteSize: Int64

  public init(kind: Kind, key: String, sha256: String, byteSize: Int64) {
    self.kind = kind
    self.key = key
    self.sha256 = sha256
    self.byteSize = byteSize
  }

  public var id: String {
    switch kind {
    case let .asset(id, _):
      return "asset:\(id)"
    case let .pendingDeletion(id):
      return "pending_deletion:\(id)"
    }
  }
}

/// A confirmed-missing (HEAD 404) asset that is still referenced by at least
/// one project's latest completed scan, so Pinax skips removing it.
public struct MissingUsedRecord: Equatable, Sendable, Codable, Identifiable {
  public let assetID: Int64
  public let key: String
  public let sha256: String
  public let byteSize: Int64
  public let references: [MissingDocumentReference]

  public init(
    assetID: Int64,
    key: String,
    sha256: String,
    byteSize: Int64,
    references: [MissingDocumentReference]
  ) {
    self.assetID = assetID
    self.key = key
    self.sha256 = sha256
    self.byteSize = byteSize
    self.references = references
  }

  public var id: Int64 { assetID }

  /// Number of distinct `(projectSlug, relativePath)` files referencing this asset.
  public var fileCount: Int {
    var seen = Set<String>()
    for reference in references {
      seen.insert("\(reference.projectSlug)\u{0}\(reference.relativePath)")
    }
    return seen.count
  }
}

/// A record whose presence in the bucket could not be confirmed because `HEAD`
/// returned a non-404 error (for example 403, 400, 5xx, or a network error).
public struct MissingUnverifiedRecord: Equatable, Sendable, Codable, Identifiable {
  public let kind: MissingRemovableRecord.Kind
  public let key: String
  public let errorSummary: String

  public init(kind: MissingRemovableRecord.Kind, key: String, errorSummary: String) {
    self.kind = kind
    self.key = key
    self.errorSummary = errorSummary
  }

  public var id: String {
    switch kind {
    case let .asset(id, _):
      return "asset:\(id)"
    case let .pendingDeletion(id):
      return "pending_deletion:\(id)"
    }
  }
}

/// Result of checking a backend's catalog and unfinished deletions against S3.
public struct MissingObjectsReport: Equatable, Sendable, Codable {
  public let backendSlug: String
  public let bucket: String
  public let checkedCount: Int
  public let removable: [MissingRemovableRecord]
  public let skippedUsed: [MissingUsedRecord]
  public let unverified: [MissingUnverifiedRecord]
  public let cancelled: Bool

  public init(
    backendSlug: String,
    bucket: String,
    checkedCount: Int,
    removable: [MissingRemovableRecord],
    skippedUsed: [MissingUsedRecord],
    unverified: [MissingUnverifiedRecord],
    cancelled: Bool = false
  ) {
    self.backendSlug = backendSlug
    self.bucket = bucket
    self.checkedCount = checkedCount
    self.removable = removable
    self.skippedUsed = skippedUsed
    self.unverified = unverified
    self.cancelled = cancelled
  }

  public var missingCount: Int {
    removable.count + skippedUsed.count
  }

  public var removableCatalogCount: Int {
    removable.reduce(into: 0) { count, record in
      if case .asset = record.kind { count += 1 }
    }
  }

  public var removablePendingCount: Int {
    removable.reduce(into: 0) { count, record in
      if case .pendingDeletion = record.kind { count += 1 }
    }
  }

  /// Total distinct `(projectSlug, relativePath)` files across all `skippedUsed` records.
  public var affectedFileCount: Int {
    var seen = Set<String>()
    for record in skippedUsed {
      for reference in record.references {
        seen.insert("\(reference.projectSlug)\u{0}\(reference.relativePath)")
      }
    }
    return seen.count
  }

  public var hasFindings: Bool {
    missingCount > 0 || !unverified.isEmpty
  }

  /// Deduplicated, order-preserving `projectSlug/relativePath` paths across all
  /// skipped-used records, suitable for "Copy Paths".
  public var affectedCopyPaths: [String] {
    var seen = Set<String>()
    var paths: [String] = []
    for record in skippedUsed {
      for reference in record.references {
        let path = reference.copyPath
        if seen.insert(path).inserted {
          paths.append(path)
        }
      }
    }
    return paths
  }

  /// Returns a report reflecting what remains after removing records in `result`.
  public func removing(_ result: MissingRemovalResult) -> MissingObjectsReport {
    let remainingRemovable: [MissingRemovableRecord]
    if !result.removedRecordIDs.isEmpty {
      remainingRemovable = removable.filter { !result.removedRecordIDs.contains($0.id) }
    } else if !result.removedSha256s.isEmpty {
      remainingRemovable = removable.filter { !result.removedSha256s.contains($0.sha256) }
    } else if result.totalRemoved >= removable.count && result.totalRemoved > 0 {
      remainingRemovable = []
    } else {
      remainingRemovable = removable
    }
    return MissingObjectsReport(
      backendSlug: backendSlug,
      bucket: bucket,
      checkedCount: max(0, checkedCount - result.totalRemoved),
      removable: remainingRemovable,
      skippedUsed: skippedUsed,
      unverified: unverified,
      cancelled: cancelled
    )
  }
}

/// Incremental progress emitted by `CatalogMissingObjects.check`.
public struct MissingObjectsProgress: Equatable, Sendable {
  public let completed: Int
  public let total: Int

  public init(completed: Int, total: Int) {
    self.completed = completed
    self.total = total
  }
}

/// Active catalog asset confirmed absent (HEAD 404) in the bucket, enriched
/// with metadata, last-seen date, and live document references for Bucket ▸ Missing Objects.
public struct MissingAssetRecord: Equatable, Sendable, Identifiable {
  public var id: Int64 { assetID }
  public let assetID: Int64
  public let key: String
  public let sha256: String
  public let byteSize: Int64
  public let width: Int?
  public let height: Int?
  public let mime: String
  public let originalFilename: String?
  public let uploadedAt: String
  public let createdAt: String
  public let lastSeenAt: String?
  public let url: String
  public let references: [MissingDocumentReference]

  public init(
    assetID: Int64,
    key: String,
    sha256: String,
    byteSize: Int64,
    width: Int?,
    height: Int?,
    mime: String,
    originalFilename: String?,
    uploadedAt: String,
    createdAt: String,
    lastSeenAt: String?,
    url: String,
    references: [MissingDocumentReference]
  ) {
    self.assetID = assetID
    self.key = key
    self.sha256 = sha256
    self.byteSize = byteSize
    self.width = width
    self.height = height
    self.mime = mime
    self.originalFilename = originalFilename
    self.uploadedAt = uploadedAt
    self.createdAt = createdAt
    self.lastSeenAt = lastSeenAt
    self.url = url
    self.references = references
  }
}

/// Active catalog records confirmed missing from a backend, with project source
/// roots for resolving clickable `Used In` document links.
public struct MissingObjectsListing: Equatable, Sendable {
  public let backendSlug: String
  public let bucket: String
  public let urlPrefix: String
  public let checkedCount: Int
  public let records: [MissingAssetRecord]
  public let unverified: [MissingUnverifiedRecord]
  public let projectSources: [String: [ProjectSource]]
  public let cancelled: Bool

  public init(
    backendSlug: String,
    bucket: String,
    urlPrefix: String,
    checkedCount: Int,
    records: [MissingAssetRecord],
    unverified: [MissingUnverifiedRecord] = [],
    projectSources: [String: [ProjectSource]] = [:],
    cancelled: Bool = false
  ) {
    self.backendSlug = backendSlug
    self.bucket = bucket
    self.urlPrefix = urlPrefix
    self.checkedCount = checkedCount
    self.records = records
    self.unverified = unverified
    self.projectSources = projectSources
    self.cancelled = cancelled
  }
}

/// Summary of a local-only removal transaction performed by `CatalogMissingObjects.remove`.
public struct MissingRemovalResult: Equatable, Sendable, Codable {
  public let removedCatalogCount: Int
  public let removedPendingCount: Int
  public let removedSha256s: Set<String>
  public let skippedNewlyUsedCount: Int
  public let removedRecordIDs: Set<String>

  public init(
    removedCatalogCount: Int,
    removedPendingCount: Int,
    removedSha256s: Set<String>,
    skippedNewlyUsedCount: Int,
    removedRecordIDs: Set<String> = []
  ) {
    self.removedCatalogCount = removedCatalogCount
    self.removedPendingCount = removedPendingCount
    self.removedSha256s = removedSha256s
    self.skippedNewlyUsedCount = skippedNewlyUsedCount
    self.removedRecordIDs = removedRecordIDs
  }

  public var totalRemoved: Int {
    removedCatalogCount + removedPendingCount
  }
}

/// Verifies whether a backend's catalog and unfinished-deletion records still
/// exist in the bucket (via S3 `HEAD` only) and removes confirmed-404 unused
/// records from the local database without touching the bucket.
public enum CatalogMissingObjects {
  private struct CheckTarget: Sendable {
    let kind: MissingRemovableRecord.Kind
    let key: String
    let sha256: String
    let byteSize: Int64
  }

  private struct ActiveCheckTarget: Sendable {
    let assetID: Int64
    let key: String
    let sha256: String
    let byteSize: Int64
    let width: Int?
    let height: Int?
    let mime: String
    let originalFilename: String?
    let uploadedAt: String
    let createdAt: String
  }

  private enum IndexedCheckOutcome: Sendable {
    case present
    case absent(Int)
    case unverified(Int, String)
    case cancelled
  }

  private struct ProbeBatchResult: Sendable {
    let completed: Int
    let absentIndices: [Int]
    let unverified: [(index: Int, summary: String)]
    let cancelled: Bool
  }

  /// Checks every `asset` row and every `pending_deletion` row (`keep_remote = 0`)
  /// belonging to `backend` using `checker.head(key:)`.
  public static func check(
    backend: Backend,
    checker: any ObjectHeadChecking,
    in database: CatalogDatabasePool,
    maxConcurrency: Int = 8,
    now: Date = Date(),
    recordRun: Bool = true,
    progress: (@Sendable (MissingObjectsProgress) -> Void)? = nil
  ) async throws -> MissingObjectsReport {
    if Task.isCancelled {
      return MissingObjectsReport(
        backendSlug: backend.slug,
        bucket: backend.bucket,
        checkedCount: 0,
        removable: [],
        skippedUsed: [],
        unverified: [],
        cancelled: true
      )
    }

    let (resolvedBackendID, targets) = try await database.read { db -> (Int64?, [CheckTarget]) in
      let backendID = try resolveBackendID(for: backend, in: db)
      guard let backendID else { return (nil, []) }

      let assetRows = try Row.fetchAll(
        db,
        sql: """
          SELECT id, key, sha256, byte_size, state
          FROM asset
          WHERE backend_id = ?
          ORDER BY key, id
          """,
        arguments: [backendID]
      )
      let pendingRows = try Row.fetchAll(
        db,
        sql: """
          SELECT id, key, sha256, byte_size
          FROM pending_deletion
          WHERE backend_id = ? AND keep_remote = 0
          ORDER BY key, id
          """,
        arguments: [backendID]
      )

      var items: [CheckTarget] = []
      items.reserveCapacity(assetRows.count + pendingRows.count)
      for row in assetRows {
        let id: Int64 = row["id"]
        let stateRaw: String = row["state"]
        let state = AssetState(rawValue: stateRaw) ?? .active
        items.append(
          CheckTarget(
            kind: .asset(id: id, state: state),
            key: row["key"],
            sha256: row["sha256"],
            byteSize: row["byte_size"]
          ))
      }
      for row in pendingRows {
        let id: Int64 = row["id"]
        items.append(
          CheckTarget(
            kind: .pendingDeletion(id: id),
            key: row["key"],
            sha256: row["sha256"],
            byteSize: row["byte_size"]
          ))
      }
      return (backendID, items)
    }

    let runID = try startCheckRunIfNeeded(
      recordRun: recordRun, backend: backend, backendID: resolvedBackendID, in: database, now: now)

    if targets.isEmpty {
      finishEmptyCheckRun(runID: runID, in: database, now: now)
      return MissingObjectsReport(
        backendSlug: backend.slug,
        bucket: backend.bucket,
        checkedCount: 0,
        removable: [],
        skippedUsed: [],
        unverified: [],
        cancelled: Task.isCancelled
      )
    }

    let probe = await probeKeys(
      targets.map(\.key),
      checker: checker,
      maxConcurrency: maxConcurrency,
      progress: progress
    )
    var unverified = probe.unverified.map { item in
      let target = targets[item.index]
      return MissingUnverifiedRecord(kind: target.kind, key: target.key, errorSummary: item.summary)
    }
    unverified.sort { ($0.key, $0.id) < ($1.key, $1.id) }

    if probe.cancelled {
      finishCancelledCheckRun(
        runID: runID, completed: probe.completed, unverified: unverified, in: database, now: now)
      return MissingObjectsReport(
        backendSlug: backend.slug,
        bucket: backend.bucket,
        checkedCount: probe.completed,
        removable: [],
        skippedUsed: [],
        unverified: unverified,
        cancelled: true
      )
    }

    let confirmedMissing = probe.absentIndices.map { targets[$0] }
    let missingAssetIDs: [Int64] = confirmedMissing.compactMap { target in
      if case let .asset(id, _) = target.kind { return id }
      return nil
    }

    let referencesByAssetID: [Int64: [MissingDocumentReference]]
    if missingAssetIDs.isEmpty {
      referencesByAssetID = [:]
    } else {
      do {
        referencesByAssetID = try await database.read { db in
          try fetchLiveReferences(for: missingAssetIDs, in: db)
        }
      } catch {
        failCheckRun(runID: runID, error: error, in: database, now: now)
        throw error
      }
    }

    var removable: [MissingRemovableRecord] = []
    var skippedUsed: [MissingUsedRecord] = []

    for target in confirmedMissing {
      switch target.kind {
      case let .asset(id, _):
        if let refs = referencesByAssetID[id], !refs.isEmpty {
          skippedUsed.append(
            MissingUsedRecord(
              assetID: id,
              key: target.key,
              sha256: target.sha256,
              byteSize: target.byteSize,
              references: refs
            ))
        } else {
          removable.append(
            MissingRemovableRecord(
              kind: target.kind,
              key: target.key,
              sha256: target.sha256,
              byteSize: target.byteSize
            ))
        }
      case .pendingDeletion:
        removable.append(
          MissingRemovableRecord(
            kind: target.kind,
            key: target.key,
            sha256: target.sha256,
            byteSize: target.byteSize
          ))
      }
    }

    removable.sort { ($0.key, $0.id) < ($1.key, $1.id) }
    skippedUsed.sort { ($0.key, $0.assetID) < ($1.key, $1.assetID) }

    let report = MissingObjectsReport(
      backendSlug: backend.slug,
      bucket: backend.bucket,
      checkedCount: probe.completed,
      removable: removable,
      skippedUsed: skippedUsed,
      unverified: unverified,
      cancelled: false
    )

    if let runID {
      let events: [(key: String, statusDetail: String, inUse: Bool)] =
        removable.map { record in
          let statusDetail: String =
            switch record.kind {
            case .asset(_, .archived): "Archived (404)"
            case .asset(_, .active): "Active (404)"
            case .pendingDeletion: "Unfinished deletion (404)"
            }
          return (record.key, statusDetail, false)
        }
        + skippedUsed.map { record in
          let docCount = record.fileCount
          let docNoun = docCount == 1 ? "doc" : "docs"
          return (record.key, "In use in \(docCount) \(docNoun) (404)", true)
        }
      try finishCheckRun(
        runID: runID,
        completed: probe.completed,
        missingCount: report.missingCount,
        inUseCount: skippedUsed.count,
        events: events,
        unverified: unverified,
        in: database,
        now: now
      )
    }

    return report
  }

  /// Checks active `asset` rows belonging to `backend` via `HEAD`, returning full
  /// asset metadata, last-seen timestamps, and live document references.
  public static func checkActive(
    backend: Backend,
    checker: any ObjectHeadChecking,
    in database: CatalogDatabasePool,
    maxConcurrency: Int = 8,
    now: Date = Date(),
    recordRun: Bool = true,
    progress: (@Sendable (MissingObjectsProgress) -> Void)? = nil
  ) async throws -> MissingObjectsListing {
    if Task.isCancelled {
      return MissingObjectsListing(
        backendSlug: backend.slug,
        bucket: backend.bucket,
        urlPrefix: backend.urlPrefix,
        checkedCount: 0,
        records: [],
        unverified: [],
        projectSources: [:],
        cancelled: true
      )
    }

    let (resolvedBackend, targets, priorCheckHistory) = try await database.read {
      db -> (Backend, [ActiveCheckTarget], MissingCheckHistory) in
      let storedBackend = try Backend.filter(Column("slug") == backend.slug).fetchOne(db) ?? backend
      let backendID = storedBackend.id ?? backend.id
      guard let backendID else {
        return (storedBackend, [], MissingCheckHistory(runs: [], nonPresentKeysByRunID: [:]))
      }

      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT id, key, sha256, byte_size, width, height, mime, orig_filename, uploaded_at, created_at
          FROM asset
          WHERE backend_id = ? AND state = 'active'
          ORDER BY key, id
          """,
        arguments: [backendID]
      )
      let items = rows.map { row in
        ActiveCheckTarget(
          assetID: row["id"],
          key: row["key"],
          sha256: row["sha256"],
          byteSize: row["byte_size"],
          width: row["width"],
          height: row["height"],
          mime: row["mime"],
          originalFilename: row["orig_filename"],
          uploadedAt: row["uploaded_at"],
          createdAt: row["created_at"]
        )
      }
      let history = try fetchMissingCheckHistory(backendID: backendID, in: db)
      return (storedBackend, items, history)
    }

    let runID = try startCheckRunIfNeeded(
      recordRun: recordRun, backend: resolvedBackend, backendID: resolvedBackend.id, in: database,
      now: now)

    if targets.isEmpty {
      finishEmptyCheckRun(runID: runID, in: database, now: now)
      return MissingObjectsListing(
        backendSlug: resolvedBackend.slug,
        bucket: resolvedBackend.bucket,
        urlPrefix: resolvedBackend.urlPrefix,
        checkedCount: 0,
        records: [],
        unverified: [],
        projectSources: [:],
        cancelled: Task.isCancelled
      )
    }

    let probe = await probeKeys(
      targets.map(\.key),
      checker: checker,
      maxConcurrency: maxConcurrency,
      progress: progress
    )
    var unverified = probe.unverified.map { item in
      let target = targets[item.index]
      return MissingUnverifiedRecord(
        kind: .asset(id: target.assetID, state: .active),
        key: target.key,
        errorSummary: item.summary
      )
    }
    unverified.sort { ($0.key, $0.id) < ($1.key, $1.id) }

    if probe.cancelled {
      finishCancelledCheckRun(
        runID: runID, completed: probe.completed, unverified: unverified, in: database, now: now)
      return MissingObjectsListing(
        backendSlug: resolvedBackend.slug,
        bucket: resolvedBackend.bucket,
        urlPrefix: resolvedBackend.urlPrefix,
        checkedCount: probe.completed,
        records: [],
        unverified: unverified,
        projectSources: [:],
        cancelled: true
      )
    }

    let absentTargets = probe.absentIndices.map { targets[$0] }
    let absentIDs = absentTargets.map(\.assetID)

    let (referencesByAssetID, projectSources): ([Int64: [MissingDocumentReference]], [String: [ProjectSource]])
    if absentIDs.isEmpty {
      referencesByAssetID = [:]
      projectSources = [:]
    } else {
      do {
        (referencesByAssetID, projectSources) = try await database.read { db in
          let refs = try fetchLiveReferences(for: absentIDs, in: db)
          let projects = try Project.order(Column("slug")).fetchAll(db)
          let sources = Dictionary(
            uniqueKeysWithValues: projects.map { ($0.slug, ProjectSettings(meta: $0.meta).sources) })
          return (refs, sources)
        }
      } catch {
        failCheckRun(runID: runID, error: error, in: database, now: now)
        throw error
      }
    }

    var records = absentTargets.map { target in
      let refs = referencesByAssetID[target.assetID] ?? []
      let lastSeen = resolveLastSeen(
        key: target.key, createdAt: target.createdAt, history: priorCheckHistory)
      return MissingAssetRecord(
        assetID: target.assetID,
        key: target.key,
        sha256: target.sha256,
        byteSize: target.byteSize,
        width: target.width,
        height: target.height,
        mime: target.mime,
        originalFilename: target.originalFilename,
        uploadedAt: target.uploadedAt,
        createdAt: target.createdAt,
        lastSeenAt: lastSeen,
        url: URLResolver.url(forKey: target.key, backend: resolvedBackend),
        references: refs
      )
    }
    records.sort { ($0.key, $0.assetID) < ($1.key, $1.assetID) }

    if let runID {
      let inUseCount = records.count { !$0.references.isEmpty }
      let events: [(key: String, statusDetail: String, inUse: Bool)] = records.map { record in
        if record.references.isEmpty {
          return (record.key, "Active (404)", false)
        }
        let docCount = Set(record.references.map(\.copyPath)).count
        let docNoun = docCount == 1 ? "doc" : "docs"
        return (record.key, "In use in \(docCount) \(docNoun) (404)", true)
      }
      try finishCheckRun(
        runID: runID,
        completed: probe.completed,
        missingCount: records.count,
        inUseCount: inUseCount,
        events: events,
        unverified: unverified,
        in: database,
        now: now
      )
    }

    return MissingObjectsListing(
      backendSlug: resolvedBackend.slug,
      bucket: resolvedBackend.bucket,
      urlPrefix: resolvedBackend.urlPrefix,
      checkedCount: probe.completed,
      records: records,
      unverified: unverified,
      projectSources: projectSources,
      cancelled: false
    )
  }

  private static func resolveBackendID(for backend: Backend, in db: GRDB.Database) throws -> Int64? {
    if let id = backend.id {
      return id
    }
    return try Int64.fetchOne(
      db, sql: "SELECT id FROM backend WHERE slug = ?", arguments: [backend.slug])
  }

  private static func probeKeys(
    _ keys: [String],
    checker: any ObjectHeadChecking,
    maxConcurrency: Int,
    progress: (@Sendable (MissingObjectsProgress) -> Void)?
  ) async -> ProbeBatchResult {
    let total = keys.count
    var keysToHead = keys.enumerated().map { ($0.offset, $0.element) }
    var completed = 0

    if keys.count > 4,
      let listChecker = checker as? any ObjectListChecking,
      let presentKeys = try? await listChecker.listKeys()
    {
      if Task.isCancelled {
        return ProbeBatchResult(
          completed: 0,
          absentIndices: [],
          unverified: [],
          cancelled: true
        )
      }
      var remaining: [(Int, String)] = []
      remaining.reserveCapacity(keys.count)
      for (index, key) in keys.enumerated() {
        if presentKeys.contains(key) {
          completed += 1
        } else {
          remaining.append((index, key))
        }
      }
      if completed > 0 {
        progress?(MissingObjectsProgress(completed: completed, total: total))
      }
      if remaining.isEmpty {
        return ProbeBatchResult(
          completed: total,
          absentIndices: [],
          unverified: [],
          cancelled: false
        )
      }
      keysToHead = remaining
    }

    if Task.isCancelled {
      return ProbeBatchResult(
        completed: completed,
        absentIndices: [],
        unverified: [],
        cancelled: true
      )
    }

    let headCount = keysToHead.count
    let concurrency = max(1, min(maxConcurrency, headCount))
    var absentIndices: [Int] = []
    var unverified: [(index: Int, summary: String)] = []
    var wasCancelled = false

    await withTaskGroup(of: IndexedCheckOutcome.self) { group in
      var nextPosition = 0

      func dispatchNext() -> Bool {
        if Task.isCancelled {
          wasCancelled = true
          return false
        }
        guard nextPosition < headCount else { return false }
        let (index, key) = keysToHead[nextPosition]
        nextPosition += 1
        group.addTask {
          if Task.isCancelled {
            return .cancelled
          }
          do {
            switch try await checker.head(key: key) {
            case .present:
              return .present
            case .absent:
              return .absent(index)
            }
          } catch {
            if Task.isCancelled && isCancellationError(error) {
              return .cancelled
            }
            return .unverified(index, errorSummary(for: error))
          }
        }
        return true
      }

      for _ in 0..<concurrency {
        if !dispatchNext() { break }
      }

      while let outcome = await group.next() {
        switch outcome {
        case .present:
          completed += 1
          progress?(MissingObjectsProgress(completed: completed, total: total))
        case let .absent(index):
          completed += 1
          absentIndices.append(index)
          progress?(MissingObjectsProgress(completed: completed, total: total))
        case let .unverified(index, summary):
          completed += 1
          unverified.append((index, summary))
          progress?(MissingObjectsProgress(completed: completed, total: total))
        case .cancelled:
          wasCancelled = true
        }

        if !wasCancelled {
          _ = dispatchNext()
        }
      }
    }

    return ProbeBatchResult(
      completed: completed,
      absentIndices: absentIndices,
      unverified: unverified,
      cancelled: wasCancelled || Task.isCancelled
    )
  }

  private static func startCheckRunIfNeeded(
    recordRun: Bool,
    backend: Backend,
    backendID: Int64?,
    in database: CatalogDatabasePool,
    now: Date
  ) throws -> Int64? {
    guard recordRun else { return nil }
    let id = try RunLog.start(
      kind: .missing,
      backendID: backendID,
      dryRun: false,
      params: ActivityRunParams(subject: backend.slug, subtitle: backend.bucket, backend: backend.slug),
      in: database,
      now: now
    )
    try RunLog.append(
      .activityStarted(ActivityStartedEvent(subject: backend.slug, detail: backend.bucket)),
      to: id,
      in: database,
      now: now
    )
    return id
  }

  private static func finishEmptyCheckRun(
    runID: Int64?, in database: CatalogDatabasePool, now: Date
  ) {
    guard let runID else { return }
    let cancelled = Task.isCancelled
    _ = try? RunLog.append(
      .activityFinished(
        ActivityFinishedEvent(detail: cancelled ? "cancelled" : "0 checked", hasIssues: cancelled)),
      to: runID,
      in: database,
      now: now
    )
    try? RunLog.finish(
      runID,
      state: cancelled ? .cancelled : .finished,
      summary: MissingRunSummary(),
      in: database,
      now: now
    )
  }

  private static func finishCancelledCheckRun(
    runID: Int64?,
    completed: Int,
    unverified: [MissingUnverifiedRecord],
    in database: CatalogDatabasePool,
    now: Date
  ) {
    guard let runID else { return }
    var runEvents = unverified.map { item in
      RunEvent.missingUnverified(MissingUnverifiedEvent(key: item.key, error: item.errorSummary))
    }
    runEvents.append(.activityFinished(ActivityFinishedEvent(detail: "cancelled", hasIssues: true)))
    _ = try? RunLog.append(runEvents, to: runID, in: database, now: now)
    try? RunLog.finish(
      runID,
      state: .cancelled,
      summary: MissingRunSummary(checked: completed, unverified: unverified.count),
      in: database,
      now: now
    )
  }

  private static func failCheckRun(
    runID: Int64?, error: Error, in database: CatalogDatabasePool, now: Date
  ) {
    guard let runID else { return }
    _ = try? RunLog.append(
      .activityFinished(
        ActivityFinishedEvent(detail: errorSummary(for: error), failed: true)),
      to: runID,
      in: database,
      now: now
    )
    RunLog.fail(runID, in: database, now: now)
  }

  private static func finishCheckRun(
    runID: Int64,
    completed: Int,
    missingCount: Int,
    inUseCount: Int,
    events: [(key: String, statusDetail: String, inUse: Bool)],
    unverified: [MissingUnverifiedRecord],
    in database: CatalogDatabasePool,
    now: Date
  ) throws {
    var runEvents: [RunEvent] = []
    runEvents.reserveCapacity(events.count + unverified.count + 1)
    for item in events {
      runEvents.append(
        .missingFound(
          MissingFoundEvent(key: item.key, statusDetail: item.statusDetail, inUse: item.inUse)))
    }
    for item in unverified {
      runEvents.append(
        .missingUnverified(MissingUnverifiedEvent(key: item.key, error: item.errorSummary)))
    }

    let hasIssues = missingCount > 0 || !unverified.isEmpty
    let finishDetail: String
    if !hasIssues {
      finishDetail = "All \(completed) present"
    } else {
      var parts: [String] = []
      if missingCount > 0 {
        parts.append("\(missingCount) missing")
      }
      if inUseCount > 0 {
        parts.append("\(inUseCount) in use")
      }
      if !unverified.isEmpty {
        parts.append("\(unverified.count) unverified")
      }
      finishDetail = parts.joined(separator: ", ")
    }
    runEvents.append(
      .activityFinished(
        ActivityFinishedEvent(detail: finishDetail, hasIssues: hasIssues)))
    try RunLog.append(runEvents, to: runID, in: database, now: now)
    try RunLog.finish(
      runID,
      state: .finished,
      summary: MissingRunSummary(
        checked: completed,
        missing: missingCount,
        inUse: inUseCount,
        unverified: unverified.count,
        removed: 0
      ),
      in: database,
      now: now
    )
  }

  private struct MissingCheckRunEntry: Sendable {
    let id: Int64
    let startedAt: String
    let startedDate: Date?
    let finishedAt: String?
  }

  private struct MissingCheckHistory: Sendable {
    let runs: [MissingCheckRunEntry]
    let nonPresentKeysByRunID: [Int64: Set<String>]
  }

  private static func fetchMissingCheckHistory(
    backendID: Int64,
    in db: GRDB.Database
  ) throws -> MissingCheckHistory {
    let runRows = try Row.fetchAll(
      db,
      sql: """
        SELECT id, started_at, finished_at, summary
        FROM run
        WHERE kind = 'missing'
          AND backend_id = ?
          AND state = 'finished'
          AND dry_run = 0
        ORDER BY COALESCE(finished_at, started_at) DESC, id DESC
        """,
      arguments: [backendID]
    )
    let decoder = JSONDecoder()
    var checkRuns: [MissingCheckRunEntry] = []
    for row in runRows {
      guard let summaryRaw: String = row["summary"],
        let summary = try? decoder.decode(MissingRunSummary.self, from: Data(summaryRaw.utf8)),
        summary.checked > 0
      else { continue }
      let startedAt: String = row["started_at"]
      checkRuns.append(
        MissingCheckRunEntry(
          id: row["id"],
          startedAt: startedAt,
          startedDate: parseISOTimestamp(startedAt),
          finishedAt: row["finished_at"]
        ))
    }
    guard !checkRuns.isEmpty else {
      return MissingCheckHistory(runs: [], nonPresentKeysByRunID: [:])
    }

    var nonPresentByRun: [Int64: Set<String>] = [:]
    let runIDs = checkRuns.map(\.id)
    try CatalogAssets.forEachIDChunk(runIDs) { chunk, placeholders in
      let eventRows = try Row.fetchAll(
        db,
        sql: """
          SELECT run_id, type, data
          FROM run_event
          WHERE run_id IN (\(placeholders))
            AND type IN ('missing_found', 'missing_unverified')
          """,
        arguments: StatementArguments(chunk)
      )
      for row in eventRows {
        let runID: Int64 = row["run_id"]
        let type: String = row["type"]
        let dataRaw: String = row["data"]
        let data = Data(dataRaw.utf8)
        if type == "missing_found",
          let event = try? decoder.decode(MissingFoundEvent.self, from: data)
        {
          nonPresentByRun[runID, default: []].insert(event.key)
        } else if type == "missing_unverified",
          let event = try? decoder.decode(MissingUnverifiedEvent.self, from: data)
        {
          nonPresentByRun[runID, default: []].insert(event.key)
        }
      }
    }
    return MissingCheckHistory(runs: checkRuns, nonPresentKeysByRunID: nonPresentByRun)
  }

  private static func resolveLastSeen(
    key: String,
    createdAt: String,
    history: MissingCheckHistory
  ) -> String? {
    let createdDate = parseISOTimestamp(createdAt)
    for run in history.runs {
      if let createdDate, let startedDate = run.startedDate {
        if startedDate < createdDate { continue }
      } else if run.startedAt < createdAt {
        continue
      }
      if history.nonPresentKeysByRunID[run.id]?.contains(key) == true {
        continue
      }
      return run.finishedAt ?? run.startedAt
    }
    return createdAt.isEmpty ? nil : createdAt
  }

  private static func parseISOTimestamp(_ value: String) -> Date? {
    ThreadLocalFormatters.internetISO8601.date(from: value)
      ?? ThreadLocalFormatters.fractionalISO8601.date(from: value)
  }

  /// Removes confirmed-missing records from the local database in a single
  /// write transaction without issuing any network requests or writing
  /// `pending_deletion` tombstones.
  public static func remove(
    _ records: [MissingRemovableRecord],
    in database: CatalogDatabasePool,
    now: Date = Date(),
    recordRun: Bool = true
  ) async throws -> MissingRemovalResult {
    guard !records.isEmpty else {
      return MissingRemovalResult(
        removedCatalogCount: 0,
        removedPendingCount: 0,
        removedSha256s: [],
        skippedNewlyUsedCount: 0,
        removedRecordIDs: []
      )
    }

    var seen = Set<String>()
    let uniqueRecords = records.filter { seen.insert($0.id).inserted }

    let (result, backendInfo, removedEvents) = try await database.write {
      db -> (MissingRemovalResult, (id: Int64, slug: String, bucket: String)?, [(key: String, detail: String)]) in
      var removedCatalogCount = 0
      var removedPendingCount = 0
      var removedSha256s = Set<String>()
      var skippedNewlyUsedCount = 0
      var removedRecordIDs = Set<String>()
      var removedItems: [(key: String, detail: String)] = []
      var resolvedBackend: (id: Int64, slug: String, bucket: String)?
      var affectedTagIDs = Set<Int64>()

      for record in uniqueRecords {
        switch record.kind {
        case let .asset(id, _):
          let liveUsage =
            try Int.fetchOne(
              db,
              sql: """
                SELECT COUNT(*)
                FROM usage u
                JOIN project p ON p.id = u.project_id
                WHERE u.asset_id = ?
                  AND u.last_scan_id IS NOT NULL
                  AND u.last_scan_id = p.last_scan_id
                """,
              arguments: [id]
            ) ?? 0
          if liveUsage > 0 {
            skippedNewlyUsedCount += 1
            continue
          }
          guard
            let row = try Row.fetchOne(
              db,
              sql: """
                SELECT a.sha256, b.id AS backend_id, b.slug AS backend_slug, b.bucket AS backend_bucket
                FROM asset a
                JOIN backend b ON b.id = a.backend_id
                WHERE a.id = ?
                """,
              arguments: [id]
            )
          else {
            continue
          }
          let sha256: String = row["sha256"]
          if resolvedBackend == nil {
            resolvedBackend = (row["backend_id"], row["backend_slug"], row["backend_bucket"])
          }
          let tagIDs = try Int64.fetchAll(
            db,
            sql: "SELECT tag_id FROM asset_tag WHERE asset_id = ?",
            arguments: [id]
          )
          affectedTagIDs.formUnion(tagIDs)
          try db.execute(sql: "DELETE FROM asset WHERE id = ?", arguments: [id])
          removedCatalogCount += 1
          removedSha256s.insert(sha256)
          removedRecordIDs.insert(record.id)
          removedItems.append((key: record.key, detail: "record + thumbnail"))

        case let .pendingDeletion(id):
          guard
            let row = try Row.fetchOne(
              db,
              sql: """
                SELECT pd.sha256, b.id AS backend_id, b.slug AS backend_slug, b.bucket AS backend_bucket
                FROM pending_deletion pd
                JOIN backend b ON b.id = pd.backend_id
                WHERE pd.id = ? AND pd.keep_remote = 0
                """,
              arguments: [id]
            )
          else {
            continue
          }
          let sha256: String = row["sha256"]
          if resolvedBackend == nil {
            resolvedBackend = (row["backend_id"], row["backend_slug"], row["backend_bucket"])
          }
          try db.execute(
            sql: "DELETE FROM pending_deletion WHERE id = ? AND keep_remote = 0",
            arguments: [id]
          )
          if db.changesCount > 0 {
            removedPendingCount += 1
            removedSha256s.insert(sha256)
            removedRecordIDs.insert(record.id)
            removedItems.append((key: record.key, detail: "unfinished deletion"))
          }
        }
      }

      try CatalogAssets.deleteOrphanedTags(from: affectedTagIDs, in: db)

      return (
        MissingRemovalResult(
          removedCatalogCount: removedCatalogCount,
          removedPendingCount: removedPendingCount,
          removedSha256s: removedSha256s,
          skippedNewlyUsedCount: skippedNewlyUsedCount,
          removedRecordIDs: removedRecordIDs
        ),
        resolvedBackend,
        removedItems
      )
    }

    if recordRun {
      let runID = try RunLog.start(
        kind: .missing,
        backendID: backendInfo?.id,
        dryRun: false,
        params: ActivityRunParams(
          subject: backendInfo?.slug,
          subtitle: backendInfo?.bucket,
          backend: backendInfo?.slug
        ),
        in: database,
        now: now
      )
      var runEvents: [RunEvent] = [
        .activityStarted(
          ActivityStartedEvent(subject: backendInfo?.slug, detail: backendInfo?.bucket))
      ]
      runEvents.reserveCapacity(removedEvents.count + 2)
      for item in removedEvents {
        runEvents.append(
          .missingRecordRemoved(MissingRecordRemovedEvent(key: item.key, detail: item.detail)))
      }
      let noun = result.totalRemoved == 1 ? "record" : "records"
      runEvents.append(
        .activityFinished(
          ActivityFinishedEvent(
            detail: "Removed \(result.totalRemoved) \(noun)",
            hasIssues: result.skippedNewlyUsedCount > 0
          )))
      try RunLog.append(runEvents, to: runID, in: database, now: now)
      try RunLog.finish(
        runID,
        state: .finished,
        summary: MissingRunSummary(removed: result.totalRemoved),
        in: database,
        now: now
      )
    }

    return result
  }

  // MARK: - Helpers

  private static func fetchLiveReferences(
    for assetIDs: [Int64],
    in db: GRDB.Database
  ) throws -> [Int64: [MissingDocumentReference]] {
    var grouped: [Int64: [MissingDocumentReference]] = [:]
    let chunkSize = 500
    var index = 0
    while index < assetIDs.count {
      let end = min(index + chunkSize, assetIDs.count)
      let chunk = Array(assetIDs[index..<end])
      let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT u.asset_id, p.slug, u.source_ref
          FROM usage u
          JOIN project p ON p.id = u.project_id
          WHERE u.asset_id IN (\(placeholders))
            AND u.last_scan_id IS NOT NULL
            AND u.last_scan_id = p.last_scan_id
          ORDER BY p.slug, u.source_ref
          """,
        arguments: StatementArguments(chunk)
      )
      for row in rows {
        let assetID: Int64 = row["asset_id"]
        let slug: String = row["slug"]
        let sourceRef: String = row["source_ref"]
        let ref = MissingDocumentReference(projectSlug: slug, sourceReference: sourceRef)
        grouped[assetID, default: []].append(ref)
      }
      index = end
    }

    for (assetID, refs) in grouped {
      var seen = Set<MissingDocumentReference>()
      let deduped = refs.filter { seen.insert($0).inserted }
      grouped[assetID] = deduped.sorted { lhs, rhs in
        (lhs.projectSlug, lhs.relativePath, lhs.line ?? Int.max, lhs.sourceReference)
          < (rhs.projectSlug, rhs.relativePath, rhs.line ?? Int.max, rhs.sourceReference)
      }
    }
    return grouped
  }

  private static func isCancellationError(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    if let urlError = error as? URLError, urlError.code == .cancelled { return true }
    let nsError = error as NSError
    return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
  }

  /// Produces a concise, credential-safe summary of a HEAD error for display.
  static func errorSummary(for error: Error) -> String {
    if let deleteError = error as? ObjectDeleteError {
      switch deleteError {
      case .permissionDenied:
        return "403 Forbidden"
      case let .http(statusCode, body):
        if let code = extractS3ErrorCode(from: body) {
          return "HTTP \(statusCode) (\(code))"
        }
        return "HTTP \(statusCode)"
      case .unsafeKey:
        return "Invalid key"
      }
    }
    if error is URLError || (error as NSError).domain == NSURLErrorDomain {
      return "Network error"
    }
    return "Verification failed"
  }

  private static func extractS3ErrorCode(from body: String) -> String? {
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    // Raw XML `<Code>...</Code>` if not already parsed by S3ObjectDeleter.
    if let start = trimmed.range(of: "<Code>"),
      let end = trimmed.range(of: "</Code>", range: start.upperBound..<trimmed.endIndex)
    {
      let candidate = String(trimmed[start.upperBound..<end.lowerBound])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if isSafeErrorCode(candidate) {
        return candidate
      }
      return nil
    }

    // Already formatted by S3ObjectDeleter's probe: `"InvalidAccessKeyId: ..."` or `"InvalidAccessKeyId"`.
    let head = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first
      .map(String.init)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return isSafeErrorCode(head) ? head : nil
  }

  private static func isSafeErrorCode(_ code: String) -> Bool {
    guard !code.isEmpty, code.count <= 64 else { return false }
    return code.unicodeScalars.allSatisfy { scalar in
      (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
        || (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
        || (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
        || scalar == "_" || scalar == "-" || scalar == "."
    }
  }
}
