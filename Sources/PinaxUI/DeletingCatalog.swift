import CatalogCore
import Foundation
import GRDB

/// What the Delete Permanently… sheet needs to know about one selected
/// asset. Catalog data only: nothing here comes from
/// the bucket.
public struct DeletionFacts: Equatable, Sendable {
  public let sha256: String
  public let key: String
  public let byteSize: Int64
  public let isArchived: Bool
  public let backendSlug: String
  public let bucket: String
  /// The projects it belongs to, by slug.
  public let projects: [String]
  /// `meta.imported_from` (PicGo, a claimed external): Pinax cannot prove
  /// it wrote these bytes, so the object stays and only the row goes.
  public let importedFrom: String?
  /// The scanned files that still reference it, across every project
  /// (a lower bound: Pinax sees only scanned sources).
  public let usedInFiles: [String]
  /// Live references inside each project, by slug.
  public let liveUsageByProject: [String: Int]

  public init(
    sha256: String, key: String, byteSize: Int64, isArchived: Bool, backendSlug: String,
    bucket: String, projects: [String], importedFrom: String? = nil, usedInFiles: [String] = [],
    liveUsageByProject: [String: Int] = [:]
  ) {
    self.sha256 = sha256
    self.key = key
    self.byteSize = byteSize
    self.isArchived = isArchived
    self.backendSlug = backendSlug
    self.bucket = bucket
    self.projects = projects
    self.importedFrom = importedFrom
    self.usedInFiles = usedInFiles
    self.liveUsageByProject = liveUsageByProject
  }

  public var deletesRemote: Bool { importedFrom == nil }
}

/// A tombstone still owed a delete, as the Archived banner shows it.
public struct UnfinishedDeletion: Identifiable, Equatable, Sendable {
  public let id: Int64
  public let key: String
  public let sha256: String
  public let bucket: String
  public let phase: DeletionPhase
  public let lastError: String?
}

/// The one GUI path to `CatalogDeletion` (README rule 1). It holds the
/// database and the remote factory; the gallery calls `stage`, `purge`,
/// `resume` and `restore` only after the user confirmed in the sheet or
/// pressed Retry / Restore to Library on the banner — never on launch.
public struct DeletingCatalog: Sendable {
  private let database: DatabasePool
  private let remote: DeletionRemote
  private let runTracker = DeletionRunTracker()

  public init(database: DatabasePool, remote: @escaping DeletionRemote) {
    self.database = database
    self.remote = remote
  }

  public func facts(for identifiers: [String]) async throws -> [DeletionFacts] {
    try await database.read { db in
      try identifiers.compactMap { identifier -> DeletionFacts? in
        guard
          let row = try Row.fetchOne(
            db,
            sql: """
              SELECT a.id, a.sha256, a.key, a.byte_size, a.state, a.meta, b.slug, b.bucket
              FROM asset a JOIN backend b ON b.id = a.backend_id
              WHERE a.sha256 = ? ORDER BY a.id LIMIT 1
              """, arguments: [identifier])
        else { return nil }
        let assetID: Int64 = row["id"]
        let projects = try String.fetchAll(
          db,
          sql: """
            SELECT p.slug FROM asset_project ap JOIN project p ON p.id = ap.project_id
            WHERE ap.asset_id = ? ORDER BY p.slug
            """, arguments: [assetID])
        let live = try Row.fetchAll(
          db,
          sql: """
            SELECT p.slug, COUNT(*) AS n
            FROM usage u
            JOIN project p ON p.id = u.project_id
            WHERE u.asset_id = ?
              AND u.last_scan_id IS NOT NULL
              AND u.last_scan_id = p.last_scan_id
            GROUP BY p.id, p.slug
            """, arguments: [assetID])
        let references = try String.fetchAll(
          db,
          sql: """
            SELECT DISTINCT u.source_ref FROM usage u JOIN project p ON p.id = u.project_id
            WHERE u.asset_id = ? AND u.last_scan_id IS NOT NULL AND u.last_scan_id = p.last_scan_id
            """, arguments: [assetID])
        return DeletionFacts(
          sha256: row["sha256"], key: row["key"], byteSize: row["byte_size"],
          isArchived: (row["state"] as String) == AssetState.archived.rawValue,
          backendSlug: row["slug"], bucket: row["bucket"], projects: projects,
          importedFrom: CatalogDeletion.importedFrom(meta: row["meta"]),
          usedInFiles: Array(Set(references.map(Self.file(of:)))).sorted(),
          liveUsageByProject: Dictionary(
            uniqueKeysWithValues: live.map { ($0["slug"] as String, $0["n"] as Int) }))
      }
    }
  }

  /// "blog/posts/a.md#L12" → "blog/posts/a.md": a reference names a line;
  /// the sheet counts files.
  static func file(of sourceReference: String) -> String {
    guard let hash = sourceReference.lastIndex(of: "#") else { return sourceReference }
    return String(sourceReference[..<hash])
  }

  /// The sheet already warned about live usage, so this passes
  /// `includeUsed`. Returns the tombstones owed a delete.
  public func stage(deleting: [String], keeping: [String]) throws -> [Int64] {
    if deleting.isEmpty {
      return try CatalogDeletion.stage(
        deleting: [], keeping: keeping, in: database, includeUsed: true)
    }
    let staged = try CatalogDeletion.stage(deleting, in: database, includeUsed: true)
    let kept =
      keeping.isEmpty
      ? []
      : try CatalogDeletion.removeFromCatalogOnly(
        keeping, in: database, includeUsed: true, recordRun: false)
    let wanted = Set(staged.map { "\($0.backendSlug)\u{0}\($0.key)" })
    let owedRows = try CatalogDeletion.pending(in: database)
      .filter { !$0.keepRemote && wanted.contains("\($0.backendSlug)\u{0}\($0.key)") }
    let owed = owedRows.map(\.id)
    let allCandidates = staged + kept
    if !owed.isEmpty,
      let runID = DeletionRunLog.start(
        backendSlugs: allCandidates.map(\.backendSlug),
        backendID: owedRows.first?.backendID,
        buckets: allCandidates.map(\.bucket),
        count: allCandidates.count,
        totalBytes: allCandidates.reduce(0) { $0 + $1.byteSize },
        in: database)
    {
      let bytesByID = Dictionary(
        uniqueKeysWithValues: owedRows.map { ($0.id, $0.byteSize) })
      runTracker.register(
        runID: runID, ids: owed, bytesByID: bytesByID, keptKeys: kept.map(\.key))
    }
    return owed
  }

  public func purge(_ id: Int64) async throws -> PurgeResult? {
    guard let byteSize = runTracker.trackedByteSize(for: id) else {
      return try await CatalogDeletion.purge([id], in: database, remote: remote).first
    }
    let result = try await CatalogDeletion.purge(
      [id], in: database, remote: remote, recordRun: false
    ).first
    if let result {
      let item = DeletionRunLog.ItemOutcome(
        key: result.key, outcome: result.outcome, byteSize: byteSize)
      if let completion = runTracker.recordOutcome(id: id, item: item) {
        DeletionRunLog.recordRemoteOutcome(runID: completion.runID, item: item, in: database)
        if let finished = completion.finished {
          DeletionRunLog.finish(
            runID: completion.runID,
            purgedItems: finished.items,
            keptKeys: finished.keptKeys,
            in: database)
        }
      }
    }
    return result
  }

  public func resume() async throws -> [PurgeResult] {
    try await CatalogDeletion.resume(in: database, remote: remote)
  }

  public func restore(_ id: Int64) async throws {
    try await CatalogDeletion.restore(id, in: database, remote: remote)
  }

  /// Every tombstone still owed a delete; `keep_remote` ones are finished.
  public func unfinished() async throws -> [UnfinishedDeletion] {
    let rows = try CatalogDeletion.pending(in: database).filter { !$0.keepRemote }
    let buckets = try await database.read { db in
      try Dictionary(
        uniqueKeysWithValues: Backend.fetchAll(db).map { ($0.id ?? -1, $0.bucket) })
    }
    return rows.map {
      UnfinishedDeletion(
        id: $0.id, key: $0.key, sha256: $0.sha256, bucket: buckets[$0.backendID] ?? $0.backendSlug,
        phase: $0.phase, lastError: $0.lastError)
    }
  }
}

private final class DeletionRunTracker: @unchecked Sendable {
  struct Batch {
    let runID: Int64
    var remaining: Set<Int64>
    let bytesByID: [Int64: Int64]
    let keptKeys: [String]
    var items: [DeletionRunLog.ItemOutcome] = []
  }

  private let lock = NSLock()
  private var batches: [Int64: Batch] = [:]

  func register(
    runID: Int64, ids: [Int64], bytesByID: [Int64: Int64], keptKeys: [String]
  ) {
    let batch = Batch(
      runID: runID, remaining: Set(ids), bytesByID: bytesByID, keptKeys: keptKeys)
    lock.withLock {
      for id in ids { batches[id] = batch }
    }
  }

  func trackedByteSize(for id: Int64) -> Int64? {
    lock.withLock { batches[id]?.bytesByID[id] }
  }

  func recordOutcome(
    id: Int64, item: DeletionRunLog.ItemOutcome
  ) -> (runID: Int64, finished: (items: [DeletionRunLog.ItemOutcome], keptKeys: [String])?)? {
    lock.withLock {
      guard var batch = batches.removeValue(forKey: id) else { return nil }
      batch.remaining.remove(id)
      batch.items.append(item)
      for remainingID in batch.remaining {
        batches[remainingID] = batch
      }
      if batch.remaining.isEmpty {
        return (batch.runID, (batch.items, batch.keptKeys))
      }
      return (batch.runID, nil)
    }
  }
}
