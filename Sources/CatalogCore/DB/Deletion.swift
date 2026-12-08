import Foundation
import GRDB

public enum CatalogDeletionError: Error, Equatable, CustomStringConvertible {
  case tooMany(Int, limit: Int)
  case notArchived([String])
  case unsafeKey(String, reason: String)
  case sharedKey(String, backends: [String])
  /// key → live references. Returned, never decided here: the CLI refuses,
  /// the GUI warns; `includeUsed` is the caller's answer.
  case stillUsed([String: Int])
  case noSuchPendingDeletion(Int64)
  case restoreNeedsRemoteCheck(String)
  case objectGone(String)
  case objectNotOurs(String)
  case restoreConflict(String)

  public var description: String {
    switch self {
    case let .tooMany(count, limit):
      return "\(count) assets requested; at most \(limit) can be deleted per confirmation."
    case let .notArchived(keys):
      return "Archive first; only archived assets can be deleted: \(keys.joined(separator: ", "))"
    case let .unsafeKey(key, reason):
      return "Refusing to delete key '\(key)': \(reason)."
    case let .sharedKey(key, backends):
      return
        "Backends \(backends.joined(separator: ", ")) name the same bucket and key '\(key)'; "
        + "deleting it would break the other."
    case let .stillUsed(counts):
      let list = counts.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }
      return "Still referenced: \(list.joined(separator: ", "))"
    case let .noSuchPendingDeletion(id):
      return "No pending deletion \(id)."
    case let .restoreNeedsRemoteCheck(key):
      return "A delete was already sent for '\(key)'; check the bucket before restoring it."
    case let .objectGone(key):
      return "'\(key)' is no longer in the bucket; it cannot be restored."
    case let .objectNotOurs(key):
      return "The object at '\(key)' is not the one Pinax deleted; it cannot be restored."
    case let .restoreConflict(key):
      return "The catalog already holds '\(key)' or the same image on its backend."
    }
  }
}

public enum DeletionPhase: String, Codable, Sendable {
  /// No delete has been sent; the object is where it was.
  case staged
  /// The HEAD showed bytes Pinax did not write; no delete was sent.
  case refused
  /// A delete was sent at least once; the object may be gone.
  case deleteSent = "delete_sent"
  /// Removed from the catalog only; the object stays (`keep_remote`).
  case kept
}

/// One asset a deletion would take, with what it leaves behind.
public struct DeletionCandidate: Equatable, Sendable {
  public let assetID: Int64
  public let backendSlug: String
  public let bucket: String
  public let key: String
  public let sha256: String
  public let byteSize: Int64
  public let projects: [String]
  /// Live references across every project. A lower bound: Pinax sees only
  /// scanned sources.
  public let liveUsage: Int
}

/// A tombstone: a row removed from the catalog whose object is still owed a
/// delete, or (`keepRemote`) stays in the bucket for good.
public struct PendingDeletion: Equatable, Sendable {
  public let id: Int64
  public let backendID: Int64
  public let backendSlug: String
  public let key: String
  public let sha256: String
  public let byteSize: Int64
  public let keepRemote: Bool
  public let phase: DeletionPhase
  public let attempts: Int
  public let lastError: String?
  public let requestedAt: String
  public let updatedAt: String
}

public enum PurgeOutcome: Equatable, Sendable {
  case deleted(versioned: Bool)
  /// The HEAD found nothing (deleted in the console, or by an earlier run).
  case alreadyGone
  /// A catalog row names this bucket and key again; nothing was sent.
  case superseded
  /// The object's `x-amz-meta-sha256` is not this row's; nothing was sent.
  case refusedMismatch(found: String?)
  case failed(String)
}

public struct PurgeResult: Equatable, Sendable {
  public let id: Int64
  public let backendSlug: String
  public let key: String
  public let outcome: PurgeOutcome
}

public typealias DeletionRemote = @Sendable (Backend) throws -> any ObjectDeleting

/// The one place Pinax deletes: archived, named assets the user confirmed.
/// `stage` removes the rows and leaves a tombstone in one
/// transaction; `purge` then deletes each object after a HEAD proves Pinax
/// wrote it, and drops the tombstone only once a HEAD finds it gone.
public enum CatalogDeletion {
  public static let limit = 100

  /// The checks of `stage`, without writing.
  public static func plan(
    _ identifiers: [String], in database: DatabasePool, includeUsed: Bool = false,
    keepRemote: Bool = false
  ) throws -> [DeletionCandidate] {
    try database.read { db in
      try check(identifiers, db: db, includeUsed: includeUsed, keepRemote: keepRemote).map(\.1)
    }
  }

  /// One write transaction: every guard, then a tombstone per asset and the
  /// row deleted (memberships, tags and labels cascade; usage keeps its rows
  /// with `asset_id` NULL). Any failed guard writes nothing.
  @discardableResult
  public static func stage(
    _ identifiers: [String], in database: DatabasePool, includeUsed: Bool = false,
    now: Date = Date()
  ) throws -> [DeletionCandidate] {
    try write(identifiers, in: database, includeUsed: includeUsed, keepRemote: false, now: now)
  }

  /// Like `stage`, but the objects stay in the bucket: the tombstone is
  /// kept for good so `reindex` does not bring the rows back. No request.
  @discardableResult
  public static func removeFromCatalogOnly(
    _ identifiers: [String], in database: DatabasePool, includeUsed: Bool = false,
    now: Date = Date(), recordRun: Bool = true
  ) throws -> [DeletionCandidate] {
    let candidates = try write(
      identifiers, in: database, includeUsed: includeUsed, keepRemote: true, now: now)
    if recordRun, !candidates.isEmpty {
      let backendID = try? database.read { db in
        Set(candidates.map(\.backendSlug)).count == 1
          ? try Backend.filter(Column("slug") == candidates[0].backendSlug).fetchOne(db)?.id
          : nil
      }
      if let runID = DeletionRunLog.start(
        backendSlugs: candidates.map(\.backendSlug),
        backendID: backendID,
        buckets: candidates.map(\.bucket),
        count: candidates.count,
        totalBytes: candidates.reduce(0) { $0 + $1.byteSize },
        in: database,
        now: now)
      {
        DeletionRunLog.finish(
          runID: runID,
          purgedItems: [],
          keptKeys: candidates.map(\.key),
          in: database,
          now: now)
      }
    }
    return candidates
  }

  public static func pending(in database: DatabasePool) throws -> [PendingDeletion] {
    try database.read { try pending($0) }
  }

  /// Per tombstone (all owed deletes when `ids` is nil): HEAD must show this
  /// row's sha256 → one DELETE → HEAD must find nothing. Each key stands
  /// alone; a failure keeps its tombstone with the error for the next run.
  public static func purge(
    _ ids: [Int64]? = nil, in database: DatabasePool, remote: DeletionRemote,
    now: Date = Date(), recordRun: Bool = true
  ) async throws -> [PurgeResult] {
    let wanted = ids.map(Set.init)
    let rows = try await database.read { db in
      try pending(db).filter { !$0.keepRemote && (wanted?.contains($0.id) ?? true) }
    }
    let backends = try await database.read { db in
      try Dictionary(uniqueKeysWithValues: Backend.fetchAll(db).map { ($0.id ?? -1, $0) })
    }
    let runID: Int64?
    if recordRun, !rows.isEmpty {
      runID = DeletionRunLog.start(
        backendSlugs: rows.map(\.backendSlug),
        backendID: rows.first?.backendID,
        buckets: rows.map { backends[$0.backendID]?.bucket ?? $0.backendSlug },
        count: rows.count,
        totalBytes: rows.reduce(0) { $0 + $1.byteSize },
        in: database,
        now: now)
    } else {
      runID = nil
    }
    let superseded = try await database.read { db in
      var flags = [Bool](repeating: false, count: rows.count)
      for (index, row) in rows.enumerated() {
        flags[index] = try isNamedByRow(row, db: db)
      }
      return flags
    }
    var deleters: [Int64: Result<any ObjectDeleting, Error>] = [:]
    var precomputedOutcomes = [PurgeOutcome?](repeating: nil, count: rows.count)
    var workItems: [(index: Int, row: PendingDeletion, deleter: any ObjectDeleting)] = []
    workItems.reserveCapacity(rows.count)
    for (index, row) in rows.enumerated() {
      if superseded[index] {
        precomputedOutcomes[index] = .superseded
        continue
      }
      if deleters[row.backendID] == nil {
        if let backend = backends[row.backendID] {
          deleters[row.backendID] = Result { try remote(backend) }
        } else {
          deleters[row.backendID] = .failure(CatalogDeletionError.noSuchPendingDeletion(row.id))
        }
      }
      switch deleters[row.backendID]! {
      case let .success(deleter):
        workItems.append((index, row, deleter))
      case let .failure(error):
        precomputedOutcomes[index] = .failed(String(describing: error))
      }
    }

    if !workItems.isEmpty {
      let concurrency = min(8, workItems.count)
      await withTaskGroup(of: (Int, PurgeOutcome).self) { group in
        var nextPos = 0
        func submitNext() {
          guard nextPos < workItems.count else { return }
          let item = workItems[nextPos]
          nextPos += 1
          group.addTask {
            do {
              let outcome = try await purgeOne(
                item.row, deleter: item.deleter, database: database, now: now)
              return (item.index, outcome)
            } catch {
              return (item.index, .failed(String(describing: error)))
            }
          }
        }
        for _ in 0..<concurrency {
          submitNext()
        }
        while let (index, outcome) = await group.next() {
          precomputedOutcomes[index] = outcome
          submitNext()
        }
      }
    }

    let outcomes = precomputedOutcomes.map { $0 ?? .failed("unknown") }
    try await recordBatch(zip(rows, outcomes), in: database, now: now)

    var results: [PurgeResult] = []
    var loggedItems: [DeletionRunLog.ItemOutcome] = []
    results.reserveCapacity(rows.count)
    loggedItems.reserveCapacity(rows.count)
    for (row, outcome) in zip(rows, outcomes) {
      loggedItems.append(
        DeletionRunLog.ItemOutcome(key: row.key, outcome: outcome, byteSize: row.byteSize))
      results.append(
        PurgeResult(id: row.id, backendSlug: row.backendSlug, key: row.key, outcome: outcome))
    }
    if let runID {
      DeletionRunLog.recordRemoteOutcomes(runID: runID, items: loggedItems, in: database, now: now)
      DeletionRunLog.finish(runID: runID, purgedItems: loggedItems, in: database)
    }
    return results
  }

  /// Carries on every owed delete (after a failure, a quit or no network).
  public static func resume(
    in database: DatabasePool, remote: DeletionRemote, now: Date = Date(), recordRun: Bool = true
  ) async throws -> [PurgeResult] {
    try await purge(nil, in: database, remote: remote, now: now, recordRun: recordRun)
  }

  /// Puts a tombstone's row back (with its projects, tags, labels and
  /// usage links) — only while its object is certainly still there: no
  /// delete was ever sent, or a HEAD through `remote` finds Pinax's bytes.
  @discardableResult
  public static func restore(
    _ id: Int64, in database: DatabasePool, remote: DeletionRemote? = nil, now: Date = Date()
  ) async throws -> Asset {
    let row = try await database.read { db in
      try pending(db).first { $0.id == id }
    }
    guard let row else { throw CatalogDeletionError.noSuchPendingDeletion(id) }
    if row.phase == .deleteSent {
      guard let remote else { throw CatalogDeletionError.restoreNeedsRemoteCheck(row.key) }
      let backend = try await database.read { try Backend.fetchOne($0, key: row.backendID) }
      guard let backend else { throw CatalogDeletionError.noSuchPendingDeletion(id) }
      switch try await remote(backend).head(key: row.key) {
      case .absent:
        throw CatalogDeletionError.objectGone(row.key)
      case let .present(sha) where sha?.lowercased() != row.sha256.lowercased():
        throw CatalogDeletionError.objectNotOurs(row.key)
      case .present:
        break
      }
    }
    return try await database.write { db in
      guard
        let snapshot = try String.fetchOne(
          db, sql: "SELECT snapshot FROM pending_deletion WHERE id = ? AND phase = ?",
          arguments: [id, row.phase.rawValue])
      else { throw CatalogDeletionError.noSuchPendingDeletion(id) }
      let asset = try putBack(snapshot, key: row.key, db: db)
      try db.execute(sql: "DELETE FROM pending_deletion WHERE id = ?", arguments: [id])
      return asset
    }
  }

  // MARK: - Staging

  private static func write(
    _ identifiers: [String], in database: DatabasePool, includeUsed: Bool, keepRemote: Bool,
    now: Date
  ) throws -> [DeletionCandidate] {
    let stamp = CatalogAssets.timestamp(now)
    return try database.write { db in
      let checked = try check(identifiers, db: db, includeUsed: includeUsed, keepRemote: keepRemote)
      var affectedTagIDs = Set<Int64>()
      for (asset, _) in checked {
        guard let assetID = asset.id else { continue }
        let snapshot = try snapshot(of: assetID, db: db)
        // An older tombstone for this key (kept, or superseded by this row's
        // re-upload) is replaced: this row is what names the key now.
        try db.execute(
          sql: "DELETE FROM pending_deletion WHERE backend_id = ? AND key = ?",
          arguments: [asset.backendID, asset.key])
        try db.execute(
          sql: """
            INSERT INTO pending_deletion
              (backend_id, key, sha256, byte_size, keep_remote, phase, snapshot,
               requested_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
          arguments: [
            asset.backendID, asset.key, asset.sha256, asset.byteSize, keepRemote,
            (keepRemote ? DeletionPhase.kept : .staged).rawValue, snapshot, stamp, stamp,
          ])
        let tagIDs = try Int64.fetchAll(
          db, sql: "SELECT tag_id FROM asset_tag WHERE asset_id = ?", arguments: [assetID])
        affectedTagIDs.formUnion(tagIDs)
        try db.execute(sql: "DELETE FROM asset WHERE id = ?", arguments: [assetID])
      }
      // As `tag rm`: tags no asset carries any more go too, in one bulk pass.
      try CatalogAssets.deleteOrphanedTags(from: affectedTagIDs, in: db)
      return checked.map(\.1)
    }
  }

  private static func check(
    _ identifiers: [String], db: GRDB.Database, includeUsed: Bool, keepRemote: Bool
  ) throws -> [(Asset, DeletionCandidate)] {
    var seen = Set<String>()
    let unique = identifiers.filter { seen.insert($0).inserted }
    guard unique.count <= limit else {
      throw CatalogDeletionError.tooMany(unique.count, limit: limit)
    }
    // Every identifier resolves, or nothing is written.
    var assets: [Asset] = []
    for identifier in unique {
      guard let asset = try CatalogAssets.resolveInWrite(identifier, db: db) else {
        throw AssetCatalogError.assetNotFound(identifier)
      }
      if !assets.contains(where: { $0.id == asset.id }) { assets.append(asset) }
    }
    let active = assets.filter { $0.state != AssetState.archived.rawValue }
    guard active.isEmpty else { throw CatalogDeletionError.notArchived(active.map(\.key)) }

    var checked: [(Asset, DeletionCandidate)] = []
    var used: [String: Int] = [:]
    for asset in assets {
      guard let assetID = asset.id, let backend = try Backend.fetchOne(db, key: asset.backendID)
      else { throw AssetCatalogError.assetNotFound(asset.key) }
      if !keepRemote {
        if let reason = DeletionKeyGuard.problem(asset.key) {
          throw CatalogDeletionError.unsafeKey(asset.key, reason: reason)
        }
        let twins = try String.fetchAll(
          db,
          sql: """
            SELECT b.slug FROM asset a JOIN backend b ON b.id = a.backend_id
            WHERE a.id != ? AND a.key = ? AND \(sameBucket("b", backendID: "?"))
            ORDER BY b.slug
            """, arguments: [assetID, asset.key, asset.backendID])
        if !twins.isEmpty {
          throw CatalogDeletionError.sharedKey(asset.key, backends: [backend.slug] + twins)
        }
      }
      let live =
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
          arguments: [assetID]) ?? 0
      if live > 0 { used[asset.key] = live }
      let projects = try String.fetchAll(
        db,
        sql: """
          SELECT p.slug FROM asset_project ap JOIN project p ON p.id = ap.project_id
          WHERE ap.asset_id = ? ORDER BY p.slug
          """, arguments: [assetID])
      checked.append(
        (
          asset,
          DeletionCandidate(
            assetID: assetID, backendSlug: backend.slug, bucket: backend.bucket, key: asset.key,
            sha256: asset.sha256, byteSize: asset.byteSize, projects: projects, liveUsage: live)
        ))
    }
    if !used.isEmpty, !includeUsed { throw CatalogDeletionError.stillUsed(used) }
    return checked
  }

  /// SQL: backend `alias` points at the same endpoint and bucket as the
  /// backend whose id is bound at `backendID`.
  private static func sameBucket(_ alias: String, backendID: String) -> String {
    """
    EXISTS (SELECT 1 FROM backend mine WHERE mine.id = \(backendID)
      AND rtrim(lower(\(alias).endpoint), '/') = rtrim(lower(mine.endpoint), '/')
      AND \(alias).bucket = mine.bucket)
    """
  }

  /// A row (re-uploaded, restored from a backup, reindexed) names this
  /// bucket and key again: the object is that row's now.
  private static func isNamedByRow(_ row: PendingDeletion, db: GRDB.Database) throws -> Bool {
    try Bool.fetchOne(
      db,
      sql: """
        SELECT EXISTS (SELECT 1 FROM asset a JOIN backend b ON b.id = a.backend_id
          WHERE a.key = ? AND \(sameBucket("b", backendID: "?")))
        """, arguments: [row.key, row.backendID]) ?? true
  }

  // MARK: - Purging

  private static func purgeOne(
    _ row: PendingDeletion, deleter: any ObjectDeleting, database: DatabasePool, now: Date
  ) async throws -> PurgeOutcome {
    switch try await deleter.head(key: row.key) {
    case .absent:
      return .alreadyGone
    case let .present(sha) where sha?.lowercased() != row.sha256.lowercased():
      return .refusedMismatch(found: sha)
    case .present:
      break
    }
    // Written before the request: from here on the object may be gone.
    try await database.write { db in
      try db.execute(
        sql: "UPDATE pending_deletion SET phase = ?, updated_at = ? WHERE id = ?",
        arguments: [DeletionPhase.deleteSent.rawValue, CatalogAssets.timestamp(now), row.id])
    }
    let receipt = try await deleter.delete(key: row.key)
    switch try await deleter.head(key: row.key) {
    case .absent:
      return .deleted(versioned: receipt.versioned)
    case .present:
      return .failed("The object is still there after the delete.")
    }
  }

  private static func recordBatch<S: Sequence<(PendingDeletion, PurgeOutcome)>>(
    _ items: S, in database: DatabasePool, now: Date
  ) async throws {
    let stamp = CatalogAssets.timestamp(now)
    try await database.write { db in
      for (row, outcome) in items {
        switch outcome {
        case .deleted, .alreadyGone, .superseded:
          try db.execute(sql: "DELETE FROM pending_deletion WHERE id = ?", arguments: [row.id])
        case let .refusedMismatch(found):
          let message =
            "Not deleted: the object's x-amz-meta-sha256 is \(found.map { "'\($0)'" } ?? "missing"), "
            + "so Pinax did not write it. Restore it to the library, or delete it in the console."
          try db.execute(
            sql: """
              UPDATE pending_deletion
              SET phase = CASE phase WHEN 'staged' THEN 'refused' ELSE phase END,
                  attempts = attempts + 1, last_error = ?, updated_at = ?
              WHERE id = ?
              """, arguments: [message, stamp, row.id])
        case let .failed(message):
          try db.execute(
            sql: """
              UPDATE pending_deletion SET attempts = attempts + 1, last_error = ?, updated_at = ?
              WHERE id = ?
              """, arguments: [message, stamp, row.id])
        }
      }
    }
  }

  static func pending(_ db: GRDB.Database) throws -> [PendingDeletion] {
    try Row.fetchAll(
      db,
      sql: """
        SELECT d.*, b.slug AS backend_slug FROM pending_deletion d
        JOIN backend b ON b.id = d.backend_id ORDER BY d.id
        """
    ).map { row in
      PendingDeletion(
        id: row["id"], backendID: row["backend_id"], backendSlug: row["backend_slug"],
        key: row["key"], sha256: row["sha256"], byteSize: row["byte_size"],
        keepRemote: row["keep_remote"],
        phase: DeletionPhase(rawValue: row["phase"]) ?? .staged, attempts: row["attempts"],
        lastError: row["last_error"], requestedAt: row["requested_at"],
        updatedAt: row["updated_at"])
    }
  }

  // MARK: - Snapshot

  /// The whole asset row, plus what cascades away with it, as JSON.
  private static func snapshot(of assetID: Int64, db: GRDB.Database) throws -> String {
    guard let row = try Row.fetchOne(db, sql: "SELECT * FROM asset WHERE id = ?", arguments: [assetID])
    else { throw AssetCatalogError.assetNotFound(String(assetID)) }
    var asset: [String: Any] = [:]
    for (column, value) in row {
      switch value.storage {
      case .null: asset[column] = NSNull()
      case let .int64(number): asset[column] = number
      case let .double(number): asset[column] = number
      case let .string(text): asset[column] = text
      case let .blob(data): asset[column] = data.base64EncodedString()
      }
    }
    let projects = try Row.fetchAll(
      db, sql: "SELECT project_id, added_at FROM asset_project WHERE asset_id = ? ORDER BY project_id",
      arguments: [assetID]
    ).map { ["project_id": $0["project_id"] as Int64, "added_at": $0["added_at"] as String] as [String: Any] }
    let tags = try String.fetchAll(
      db,
      sql: "SELECT t.name FROM asset_tag at JOIN tag t ON t.id = at.tag_id WHERE at.asset_id = ? ORDER BY t.name",
      arguments: [assetID])
    let labels = try String.fetchAll(
      db, sql: "SELECT label FROM asset_label WHERE asset_id = ? ORDER BY label", arguments: [assetID])
    let usage = try Int64.fetchAll(
      db, sql: "SELECT id FROM usage WHERE asset_id = ? ORDER BY id", arguments: [assetID])
    let document: [String: Any] = [
      "asset": asset, "projects": projects, "tags": tags, "labels": labels, "usage_ids": usage,
    ]
    let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }

  private static func putBack(_ snapshot: String, key: String, db: GRDB.Database) throws -> Asset {
    guard
      let document = try JSONSerialization.jsonObject(with: Data(snapshot.utf8)) as? [String: Any],
      var asset = document["asset"] as? [String: Any]
    else { throw CatalogDeletionError.restoreConflict(key) }
    let columns = Set(try db.columns(in: "asset").map(\.name))
    if let id = asset["id"] as? NSNumber,
      try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM asset WHERE id = ?)", arguments: [id.int64Value])
        == true
    {
      asset["id"] = nil
    }
    let names = asset.keys.filter(columns.contains).sorted()
    let values: [DatabaseValue] = names.map { name in
      switch asset[name] {
      case let number as NSNumber:
        return CFNumberIsFloatType(number) ? number.doubleValue.databaseValue : number.int64Value.databaseValue
      case let text as String: return text.databaseValue
      default: return .null
      }
    }
    do {
      try db.execute(
        sql: "INSERT INTO asset (\(names.joined(separator: ", "))) VALUES (\(names.map { _ in "?" }.joined(separator: ", ")))",
        arguments: StatementArguments(values))
    } catch let error as DatabaseError where error.resultCode == .SQLITE_CONSTRAINT {
      throw CatalogDeletionError.restoreConflict(key)
    }
    let assetID = db.lastInsertedRowID
    for project in document["projects"] as? [[String: Any]] ?? [] {
      try db.execute(
        sql: """
          INSERT OR IGNORE INTO asset_project (asset_id, project_id, added_at)
          SELECT ?, id, ? FROM project WHERE id = ?
          """,
        arguments: [assetID, project["added_at"] as? String, (project["project_id"] as? NSNumber)?.int64Value])
    }
    for tag in document["tags"] as? [String] ?? [] {
      try db.execute(sql: "INSERT OR IGNORE INTO tag (name) VALUES (?)", arguments: [tag])
      try db.execute(
        sql: "INSERT OR IGNORE INTO asset_tag (asset_id, tag_id) SELECT ?, id FROM tag WHERE name = ?",
        arguments: [assetID, tag])
    }
    for label in document["labels"] as? [String] ?? [] {
      try db.execute(
        sql: "INSERT OR IGNORE INTO asset_label (asset_id, label) VALUES (?, ?)",
        arguments: [assetID, label])
    }
    for usageID in (document["usage_ids"] as? [NSNumber] ?? []).map(\.int64Value) {
      try db.execute(
        sql: "UPDATE usage SET asset_id = ? WHERE id = ? AND asset_id IS NULL",
        arguments: [assetID, usageID])
    }
    guard let restored = try Asset.fetchOne(db, key: assetID) else {
      throw CatalogDeletionError.restoreConflict(key)
    }
    return restored
  }
}

/// Shared `RunLog` recording for permanent deletion runs (`RunKind.delete`).
public enum DeletionRunLog {
  public struct ItemOutcome: Sendable {
    public let key: String
    public let outcome: PurgeOutcome
    public let byteSize: Int64

    public init(key: String, outcome: PurgeOutcome, byteSize: Int64) {
      self.key = key
      self.outcome = outcome
      self.byteSize = byteSize
    }
  }

  public static func start(
    backendSlugs: [String],
    backendID: Int64?,
    buckets: [String],
    count: Int,
    totalBytes: Int64,
    in database: CatalogDatabasePool,
    now: Date = Date()
  ) -> Int64? {
    guard (try? database.read { try $0.tableExists("run") }) == true else { return nil }
    let uniqueSlugs = uniqueOrdered(backendSlugs)
    let uniqueBuckets = uniqueOrdered(buckets)
    let subject = uniqueSlugs.isEmpty ? nil : uniqueSlugs.joined(separator: ", ")
    let subtitle =
      uniqueBuckets.count == 1
      ? uniqueBuckets[0]
      : (uniqueBuckets.isEmpty ? nil : uniqueBuckets.joined(separator: ", "))
    let singleBackend = uniqueSlugs.count == 1 ? uniqueSlugs[0] : nil
    guard
      let runID = try? RunLog.start(
        kind: .delete,
        backendID: uniqueSlugs.count == 1 ? backendID : nil,
        dryRun: false,
        params: ActivityRunParams(subject: subject, subtitle: subtitle, backend: singleBackend),
        in: database,
        now: now)
    else { return nil }
    let noun = count == 1 ? "asset" : "assets"
    _ = try? RunLog.append(
      .activityStarted(
        ActivityStartedEvent(detail: "\(count) \(noun), \(byteText(totalBytes))")),
      to: runID,
      in: database,
      now: now)
    return runID
  }

  public static func recordRemoteOutcome(
    runID: Int64,
    item: ItemOutcome,
    in database: CatalogDatabasePool,
    now: Date = Date()
  ) {
    if let event = remoteOutcomeEvent(for: item) {
      _ = try? RunLog.append(event, to: runID, in: database, now: now)
    }
  }

  public static func recordRemoteOutcomes(
    runID: Int64,
    items: [ItemOutcome],
    in database: CatalogDatabasePool,
    now: Date = Date()
  ) {
    let events = items.compactMap(remoteOutcomeEvent(for:))
    guard !events.isEmpty else { return }
    _ = try? RunLog.append(events, to: runID, in: database, now: now)
  }

  private static func remoteOutcomeEvent(for item: ItemOutcome) -> RunEvent? {
    switch item.outcome {
    case .deleted:
      return .objectDeleted(ObjectDeletedEvent(key: item.key, bytes: item.byteSize))
    case .alreadyGone, .superseded:
      return nil
    case let .refusedMismatch(found):
      let reason =
        found == nil
        ? "kept in bucket (missing sha256 metadata)"
        : "kept in bucket (sha256 mismatch)"
      return .objectDeleteFailed(ObjectDeleteFailedEvent(key: item.key, reason: reason))
    case let .failed(message):
      return .objectDeleteFailed(
        ObjectDeleteFailedEvent(key: item.key, reason: failureReason(from: message)))
    }
  }

  public static func finish(
    runID: Int64,
    purgedItems: [ItemOutcome],
    keptKeys: [String] = [],
    in database: CatalogDatabasePool,
    now: Date = Date()
  ) {
    var deleted = 0
    var removed = 0
    var failed = 0
    var removedKeys: [String] = []
    for item in purgedItems {
      switch item.outcome {
      case .deleted:
        deleted += 1
        removed += 1
        removedKeys.append(item.key)
      case .alreadyGone, .superseded:
        removed += 1
        removedKeys.append(item.key)
      case .refusedMismatch, .failed:
        failed += 1
      }
    }
    for key in keptKeys {
      removed += 1
      removedKeys.append(key)
    }
    var events = removedKeys.map { RunEvent.recordRemoved(RecordRemovedEvent(key: $0)) }
    var parts: [String] = []
    if deleted > 0 { parts.append("\(deleted) deleted") }
    if !keptKeys.isEmpty || (removed > deleted && deleted == 0) {
      parts.append("\(removed) removed from library")
    }
    if failed > 0 { parts.append("\(failed) failed") }
    let detail = parts.isEmpty ? "0 deleted" : parts.joined(separator: ", ")
    let allFailed = deleted == 0 && removed == 0 && failed > 0
    events.append(
      .activityFinished(
        ActivityFinishedEvent(detail: detail, hasIssues: failed > 0, failed: allFailed)))
    _ = try? RunLog.append(events, to: runID, in: database, now: now)
    try? RunLog.finish(
      runID,
      state: allFailed ? .failed : .finished,
      summary: DeleteRunSummary(deleted: deleted, removed: removed, failed: failed),
      in: database,
      now: now)
  }

  public static func failureReason(from message: String) -> String {
    if let range = message.range(of: #"HTTP \d{3}"#, options: .regularExpression) {
      return "kept in library (\(message[range]))"
    }
    if message.contains("has no permission") {
      return "kept in library (HTTP 403)"
    }
    if message.contains("No credentials for backend") {
      return "kept in library (missing credentials)"
    }
    let firstLine = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
    let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "kept in library (delete failed)" }
    let clipped = trimmed.count > 80 ? String(trimmed.prefix(77)) + "…" : trimmed
    return "kept in library (\(clipped))"
  }

  private static func byteText(_ bytes: Int64) -> String {
    if bytes < 1000 { return "\(bytes) bytes" }
    if bytes < 1_000_000 { return "\(Int((Double(bytes) / 1000).rounded())) KB" }
    return String(format: "%.1f MB", Double(bytes) / 1_000_000)
  }

  private static func uniqueOrdered(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}
