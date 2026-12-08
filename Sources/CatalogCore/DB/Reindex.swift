import Foundation
import GRDB

public enum ReindexError: Error, Equatable, CustomStringConvertible {
  case backendNotPersisted(String)
  case keyConflict(String)

  public var description: String {
    switch self {
    case let .backendNotPersisted(slug):
      return "Backend '\(slug)' is not persisted."
    case let .keyConflict(key):
      return "Object key '\(key)' conflicts with a different catalog asset."
    }
  }
}

public struct ReindexMissingMetadata: Codable, Equatable, Sendable {
  public let key: String
  public let missing: [String]

  public init(key: String, missing: [String]) {
    self.key = key
    self.missing = missing
  }
}

public struct ReindexResult: Codable, Equatable, Sendable {
  public let schema: Int
  public let scanned: Int
  public let reconstructed: Int
  public let existing: Int
  public let missingMetadata: [ReindexMissingMetadata]
  public let dryRun: Bool
  /// Objects whose key has a tombstone: owed a delete, or removed
  /// from the catalog on purpose. Encoded only when there are any, so the
  /// output is unchanged otherwise.
  public let skippedPendingDeletion: Int?

  enum CodingKeys: String, CodingKey {
    case schema, scanned, reconstructed, existing
    case missingMetadata = "missing_metadata"
    case dryRun = "dry_run"
    case skippedPendingDeletion = "skipped_pending_deletion"
  }

  public init(
    schema: Int = 1,
    scanned: Int,
    reconstructed: Int,
    existing: Int,
    missingMetadata: [ReindexMissingMetadata],
    dryRun: Bool,
    skippedPendingDeletion: Int? = nil
  ) {
    self.schema = schema
    self.scanned = scanned
    self.reconstructed = reconstructed
    self.existing = existing
    self.missingMetadata = missingMetadata
    self.dryRun = dryRun
    self.skippedPendingDeletion = skippedPendingDeletion
  }
}

public enum CatalogReindex {
  public static func run(
    backend: Backend,
    inventory: any ObjectInventory,
    database: CatalogDatabasePool,
    dryRun: Bool = false,
    now: Date = Date(),
    recordRun: Bool = true
  ) async throws -> ReindexResult {
    guard dryRun || backend.id != nil else {
      throw ReindexError.backendNotPersisted(backend.slug)
    }
    let backendID = backend.id ?? -1
    let runID: Int64?
    if recordRun, (try? await database.read { try $0.tableExists("run") }) == true {
      let id = try RunLog.start(
        kind: .reindex,
        backendID: backend.id,
        dryRun: dryRun,
        params: ActivityRunParams(subject: backend.slug, subtitle: backend.bucket, backend: backend.slug),
        in: database,
        now: now
      )
      try RunLog.append(
        .activityStarted(ActivityStartedEvent(subject: backend.slug, detail: backend.bucket)),
        to: id, in: database, now: now
      )
      runID = id
    } else {
      runID = nil
    }

    do {
      let summaries = try await inventory.listObjects()
      // A tombstoned key was deleted from the catalog on purpose:
      // bringing it back would undo the deletion.
      struct ExistingKeyRow: Sendable {
        let byteSize: Int64
        let hasSourceSHA256: Bool
      }
      let (tombstoned, existingByKey) = try await database.read {
        db -> (Set<String>, [String: ExistingKeyRow]) in
        let tombstoned = Set(
          try String.fetchAll(
            db,
            sql: """
              SELECT d.key FROM pending_deletion d JOIN backend b ON b.id = d.backend_id
              WHERE rtrim(lower(b.endpoint), '/') = rtrim(lower(?), '/') AND b.bucket = ?
              """, arguments: [backend.endpoint, backend.bucket]))
        let rows = try Row.fetchAll(
          db,
          sql: "SELECT key, byte_size, source_sha256 FROM asset WHERE backend_id = ?",
          arguments: [backendID])
        var byKey: [String: ExistingKeyRow] = [:]
        byKey.reserveCapacity(rows.count)
        for row in rows {
          let key: String = row["key"]
          let byteSize: Int64 = row["byte_size"]
          let sourceSHA: String? = row["source_sha256"]
          byKey[key] = ExistingKeyRow(byteSize: byteSize, hasSourceSHA256: sourceSHA != nil)
        }
        return (tombstoned, byKey)
      }

      var skipped = 0
      var skippedExisting = 0
      var toHead: [S3ObjectSummary] = []
      toHead.reserveCapacity(summaries.count)
      for summary in summaries {
        if tombstoned.contains(summary.key) {
          skipped += 1
          continue
        }
        if let existing = existingByKey[summary.key],
          existing.hasSourceSHA256,
          existing.byteSize == summary.byteSize
        {
          skippedExisting += 1
          continue
        }
        toHead.append(summary)
      }

      enum IndexedCandidateResult: Sendable {
        case valid(Int, ReindexCandidate)
        case missing(Int, ReindexMissingMetadata)
      }

      var candidates: [ReindexCandidate] = []
      var missingMetadata: [ReindexMissingMetadata] = []
      if !toHead.isEmpty {
        let headConcurrency = min(16, toHead.count)
        var slots = [IndexedCandidateResult?](repeating: nil, count: toHead.count)
        try await withThrowingTaskGroup(of: IndexedCandidateResult.self) { group in
          var nextIndex = 0
          func submitNext() {
            guard nextIndex < toHead.count else { return }
            let index = nextIndex
            let summary = toHead[index]
            nextIndex += 1
            group.addTask {
              let head = try await inventory.headObject(key: summary.key)
              switch try candidate(from: head, summary: summary) {
              case let .valid(candidate):
                return .valid(index, candidate)
              case let .missing(fields):
                return .missing(index, ReindexMissingMetadata(key: summary.key, missing: fields))
              }
            }
          }
          for _ in 0..<headConcurrency {
            submitNext()
          }
          while let outcome = try await group.next() {
            switch outcome {
            case let .valid(index, _), let .missing(index, _):
              slots[index] = outcome
            }
            submitNext()
          }
        }
        for slot in slots {
          switch slot {
          case let .valid(_, candidate):
            candidates.append(candidate)
          case let .missing(_, item):
            missingMetadata.append(item)
          case nil:
            break
          }
        }
      }

      let timestamp = ThreadLocalFormatters.internetISO8601String(from: now)
      let validCandidates = candidates
      let preExistingCount = skippedExisting
      let counts = try await database.write { db -> (reconstructed: Int, existing: Int) in
        let rows = try Row.fetchAll(
          db,
          sql: "SELECT sha256, key FROM asset WHERE backend_id = ?",
          arguments: [backendID]
        )
        var knownHashes = Set(rows.map { (row: Row) -> String in row["sha256"] })
        var knownKeys = Dictionary(
          uniqueKeysWithValues: rows.map { (row: Row) -> (String, String) in
            (row["key"], row["sha256"])
          }
        )
        var reconstructed = 0
        var existing = preExistingCount
        for candidate in validCandidates {
          if knownHashes.contains(candidate.sha256) {
            existing += 1
            // A compressed copy's original hash fills a row that lacks it.
            if !dryRun, let sourceSHA256 = candidate.sourceSHA256 {
              try db.execute(
                sql: """
                  UPDATE asset SET source_sha256 = ?
                  WHERE backend_id = ? AND sha256 = ? AND source_sha256 IS NULL
                  """, arguments: [sourceSHA256, backendID, candidate.sha256])
            }
            continue
          }
          if knownKeys[candidate.key] != nil {
            throw ReindexError.keyConflict(candidate.key)
          }
          reconstructed += 1
          knownHashes.insert(candidate.sha256)
          knownKeys[candidate.key] = candidate.sha256
          guard !dryRun else { continue }
          var asset = Asset(
            sha256: candidate.sha256,
            backendID: backendID,
            key: candidate.key,
            byteSize: candidate.byteSize,
            width: candidate.width,
            height: candidate.height,
            mime: candidate.mime,
            originalFilename: candidate.originalFilename,
            uploadedAt: candidate.uploadedAt ?? timestamp,
            createdAt: timestamp,
            updatedAt: timestamp,
            sourceSHA256: candidate.sourceSHA256
          )
          try asset.insert(db)
        }
        return (reconstructed, existing)
      }

      if let runID {
        let finishNow = Date()
        var events: [RunEvent] = []
        if counts.reconstructed > 0 {
          let verb = dryRun ? "Would reconstruct" : "Reconstructed"
          let noun = counts.reconstructed == 1 ? "asset" : "assets"
          events.append(
            .maintenanceItem(
              MaintenanceItemEvent(
                verb: verb, object: backend.slug,
                detail: "\(counts.reconstructed) \(noun)", level: .info)))
        }
        if skipped > 0 {
          let noun = skipped == 1 ? "pending deletion" : "pending deletions"
          events.append(
            .maintenanceItem(
              MaintenanceItemEvent(
                verb: "Skipped", object: backend.slug,
                detail: "\(skipped) \(noun)", level: .info)))
        }
        for item in missingMetadata {
          events.append(
            .maintenanceItem(
              MaintenanceItemEvent(
                verb: "Missing metadata", object: item.key,
                detail: item.missing.joined(separator: ", "), level: .warning)))
        }
        var detail =
          "\(summaries.count) scanned, \(counts.reconstructed) reconstructed, \(counts.existing) existing"
        if !missingMetadata.isEmpty {
          detail += ", \(missingMetadata.count) missing metadata"
        }
        events.append(
          .activityFinished(
            ActivityFinishedEvent(detail: detail, hasIssues: !missingMetadata.isEmpty)))
        try RunLog.append(events, to: runID, in: database, now: finishNow)
        try RunLog.finish(
          runID,
          state: .finished,
          summary: MaintenanceRunSummary(
            ok: counts.reconstructed + counts.existing,
            warnings: missingMetadata.count,
            errors: 0,
            detail: detail
          ),
          in: database,
          now: finishNow
        )
      }

      return ReindexResult(
        scanned: summaries.count,
        reconstructed: counts.reconstructed,
        existing: counts.existing,
        missingMetadata: missingMetadata,
        dryRun: dryRun,
        skippedPendingDeletion: skipped > 0 ? skipped : nil
      )
    } catch {
      if let runID {
        let finishNow = Date()
        let message = String(describing: error)
        _ = try? RunLog.append(
          [
            .maintenanceItem(
              MaintenanceItemEvent(
                verb: "Failed", object: backend.slug, detail: message, level: .error)),
            .activityFinished(ActivityFinishedEvent(detail: message, failed: true)),
          ],
          to: runID, in: database, now: finishNow
        )
        try? RunLog.finish(
          runID,
          state: .failed,
          summary: MaintenanceRunSummary(errors: 1, detail: message),
          in: database,
          now: finishNow
        )
      }
      throw error
    }
  }

  public static func instantCandidate(
    from head: S3ObjectHead,
    summary: S3ObjectSummary
  ) -> ReindexCandidate? {
    guard case let .valid(resolved) = try? candidate(from: head, summary: summary) else {
      return nil
    }
    return resolved
  }

  private static func candidate(
    from head: S3ObjectHead,
    summary: S3ObjectSummary
  ) throws -> CandidateResult {
    var missing: [String] = []
    let sha256 = head.metadata["sha256"]
    if !isHexDigest(sha256) {
      missing.append("sha256")
    }
    // Optional: only compressed copies carry it, and a bad value is ignored.
    let sourceSHA256 = head.metadata["source-sha256"].flatMap { isHexDigest($0) ? $0 : nil }
    let originalFilename: String?
    if let encodedFilename = head.metadata["orig-filename"], !encodedFilename.isEmpty {
      originalFilename = try? MetadataValueCodec.decode(encodedFilename)
      if originalFilename == nil {
        missing.append("orig-filename")
      }
    } else {
      originalFilename = nil
      missing.append("orig-filename")
    }
    let width = head.metadata["width"].flatMap(Int.init)
    if width.map({ $0 > 0 }) != true {
      missing.append("width")
    }
    let height = head.metadata["height"].flatMap(Int.init)
    if height.map({ $0 > 0 }) != true {
      missing.append("height")
    }
    guard let mime = head.mime, !mime.isEmpty else {
      missing.append("content-type")
      return .missing(missing)
    }
    guard missing.isEmpty,
      let sha256,
      let originalFilename,
      let width,
      let height
    else {
      return .missing(missing)
    }
    return .valid(
      ReindexCandidate(
        key: head.key,
        sha256: sha256,
        byteSize: head.byteSize > 0 ? head.byteSize : summary.byteSize,
        width: width,
        height: height,
        mime: mime,
        originalFilename: originalFilename,
        uploadedAt: normalizedTimestamp(summary.lastModified)
          ?? normalizedTimestamp(head.lastModified),
        sourceSHA256: sourceSHA256
      ))
  }

  /// 64 lowercase hex digits.
  private static func isHexDigest(_ value: String?) -> Bool {
    value?.count == 64
      && value?.unicodeScalars.allSatisfy({
        (48...57).contains($0.value) || (97...102).contains($0.value)
      }) == true
  }

  public static func normalizedTimestamp(_ value: String?) -> String? {
    guard let value else { return nil }
    let date =
      ThreadLocalFormatters.fractionalISO8601.date(from: value)
      ?? ThreadLocalFormatters.internetISO8601.date(from: value)
      ?? ThreadLocalFormatters.rfc1123.date(from: value)
    return date.map { ThreadLocalFormatters.internetISO8601String(from: $0) }
  }
}

private enum CandidateResult {
  case valid(ReindexCandidate)
  case missing([String])
}

public struct ReindexCandidate: Equatable, Sendable {
  public let key: String
  public let sha256: String
  public let byteSize: Int64
  public let width: Int
  public let height: Int
  public let mime: String
  public let originalFilename: String
  public let uploadedAt: String?
  public let sourceSHA256: String?

  public init(
    key: String,
    sha256: String,
    byteSize: Int64,
    width: Int,
    height: Int,
    mime: String,
    originalFilename: String,
    uploadedAt: String? = nil,
    sourceSHA256: String? = nil
  ) {
    self.key = key
    self.sha256 = sha256
    self.byteSize = byteSize
    self.width = width
    self.height = height
    self.mime = mime
    self.originalFilename = originalFilename
    self.uploadedAt = uploadedAt
    self.sourceSHA256 = sourceSHA256
  }
}
