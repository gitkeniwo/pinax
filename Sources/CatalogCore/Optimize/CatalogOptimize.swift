import Foundation
import GRDB

/// A validated candidate list for an optimize apply run, derived from an
/// earlier dry run without reading or writing the bucket.
public struct OptimizeApplyPlan: Equatable, Sendable {
  public let fromRunID: Int64
  public let params: OptimizeRunParams
  public let limit: Int
  /// How many selected images remain eligible before applying `limit`.
  public let totalRemaining: Int
  /// Candidates for this confirmation, sorted largest first, capped at `limit`.
  public let candidates: [OptimizeSelectedImage]

  public init(
    fromRunID: Int64,
    params: OptimizeRunParams,
    limit: Int,
    totalRemaining: Int,
    candidates: [OptimizeSelectedImage]
  ) {
    self.fromRunID = fromRunID
    self.params = params
    self.limit = limit
    self.totalRemaining = totalRemaining
    self.candidates = candidates
  }

  public var totalBytes: Int64 {
    candidates.reduce(0) { $0 + $1.bytes }
  }
}

public struct OptimizeApplyResult: Sendable {
  public let runID: Int64
  public let report: OptimizeApplyReport

  public init(runID: Int64, report: OptimizeApplyReport) {
    self.runID = runID
    self.report = report
  }
}

/// Replaces existing JPEG and PNG objects in place with smaller recompressed copies.
/// This is the only module in Pinax that sends a conditional overwrite
/// (`If-Match`) to an existing object key.
public enum CatalogOptimize {
  /// Maximum objects overwritten per confirmation.
  public static let maxPerConfirmation = 100
  /// Consecutive remote failures before stopping the run.
  public static let maxConsecutiveRemoteFailures = 3

  /// Computes the largest-first batch of remaining eligible images from a
  /// dry-run optimize run. Reads only the catalog database.
  public static func plan(
    fromRunID: Int64,
    limit: Int = maxPerConfirmation,
    in database: CatalogDatabasePool
  ) throws -> OptimizeApplyPlan {
    guard limit > 0, limit <= maxPerConfirmation else {
      throw OptimizeError.limitExceeded(requested: limit, maximum: maxPerConfirmation)
    }
    guard let run = try RunLog.run(fromRunID, in: database) else {
      throw OptimizeError.runNotFound(fromRunID)
    }
    guard run.kind == .optimize, run.dryRun else {
      throw OptimizeError.notAnOptimizeDryRun(fromRunID)
    }
    let params = try JSONDecoder().decode(OptimizeRunParams.self, from: Data(run.params.utf8))
    let dryRunEvents = try RunLog.events(of: fromRunID, in: database)
    guard
      let selected = dryRunEvents.compactMap({ record -> OptimizeSelectedEvent? in
        if case let .optimizeSelected(event) = record.event { return event }
        return nil
      }).first
    else {
      throw OptimizeError.missingSelection(fromRunID)
    }

    // A copy that saved too little, or a PNG a palette can't hold, comes
    // out the same at the same quality.
    let notSmallerIDs = Set(
      dryRunEvents.compactMap { record -> Int64? in
        if case let .objectMeasured(event) = record.event,
          event.outcome == .notSmaller || event.outcome == .tooManyColors
        {
          return event.assetID
        }
        return nil
      })
    let excludedIDs = try excludedAssetIDs(forDryRunID: fromRunID, in: database)
      .union(notSmallerIDs)
    let remaining = selected.images
      .filter { !excludedIDs.contains($0.assetID) }
      .sorted { lhs, rhs in
        if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
        return lhs.assetID < rhs.assetID
      }

    return OptimizeApplyPlan(
      fromRunID: fromRunID,
      params: params,
      limit: limit,
      totalRemaining: remaining.count,
      candidates: Array(remaining.prefix(limit))
    )
  }

  /// Applies in-place optimization for up to `limit` named assets from
  /// `fromRunID`, one object at a time, saving and verifying each original in
  /// `originalsDir` before sending a conditional PUT.
  public static func apply(
    fromRunID: Int64,
    originalsDir: URL,
    limit: Int = maxPerConfirmation,
    reader: any ObjectReading,
    uploader: any Uploader,
    header: any ObjectHeading,
    database: CatalogDatabasePool,
    now: Date = Date(),
    processExists: (Int32) -> Bool = RunLog.processExists,
    isCancelled: (@Sendable () -> Bool)? = nil,
    progress: (@Sendable (_ completed: Int, _ total: Int) -> Void)? = nil,
    onCommitted: (@Sendable (_ event: ObjectCommittedEvent) -> Void)? = nil
  ) async throws -> OptimizeApplyResult {
    return try await apply(
      fromRunID: fromRunID,
      originalsDir: originalsDir,
      limit: limit,
      reader: reader,
      uploader: uploader,
      header: header,
      database: database,
      now: now,
      processExists: processExists,
      isCancelled: isCancelled,
      progress: progress,
      onCommitted: onCommitted,
      gate: ExternalMigration.gate,
      afterUpload: nil
    )
  }

  /// Internal entry point with injectable gate and post-PUT hook for tests.
  static func apply(
    fromRunID: Int64,
    originalsDir: URL,
    limit: Int = maxPerConfirmation,
    reader: any ObjectReading,
    uploader: any Uploader,
    header: any ObjectHeading,
    database: CatalogDatabasePool,
    now: Date = Date(),
    processExists: (Int32) -> Bool = RunLog.processExists,
    isCancelled: (@Sendable () -> Bool)? = nil,
    progress: (@Sendable (_ completed: Int, _ total: Int) -> Void)? = nil,
    onCommitted: (@Sendable (_ event: ObjectCommittedEvent) -> Void)? = nil,
    gate: ExternalMigration.MigrationGate = ExternalMigration.gate,
    afterUpload: (@Sendable (ObjectPlannedEvent) async throws -> Void)?
  ) async throws -> OptimizeApplyResult {
    do {
      try gate.enter()
    } catch {
      throw OptimizeError.busy("Another migration or optimize run is already running.")
    }
    defer { gate.leave() }

    try checkNoActiveRemoteRun(in: database, processExists: processExists)

    let applyPlan = try plan(fromRunID: fromRunID, limit: limit, in: database)
    let backend = try CatalogConfiguration.backend(slug: applyPlan.params.backend, in: database)
    let options = applyPlan.params.compressionOptions

    let runID = try RunLog.start(
      kind: .optimize,
      backendID: backend.id,
      dryRun: false,
      fromRunID: fromRunID,
      params: applyPlan.params,
      in: database,
      now: now
    )

    var report = OptimizeApplyReport(
      fromRunID: fromRunID,
      params: applyPlan.params,
      limit: limit,
      originalsDir: originalsDir.path
    )
    var errors = 0
    var consecutiveRemoteFailures = 0

    func recordSkip(
      assetID: Int64, key: String, bytesBefore: Int64, reason: OptimizeApplySkipReason,
      detail: String? = nil
    ) throws {
      let event = ObjectSkippedEvent(
        assetID: assetID, key: key, reason: reason, bytesBefore: bytesBefore, detail: detail)
      let rec = try RunLog.append(.objectSkipped(event), to: runID, in: database)
      if rec.level == .error { errors += 1 }
      report.skipped[reason.rawValue, default: 0] += 1
      report.items.append(
        OptimizeApplyItem(
          assetID: assetID, key: key, bytesBefore: bytesBefore, outcome: reason.rawValue,
          detail: detail))
    }

    func recordFailure(assetID: Int64, key: String, bytesBefore: Int64, message: String) throws {
      let event = ObjectFailedEvent(
        assetID: assetID, key: key, bytesBefore: bytesBefore, error: message)
      _ = try RunLog.append(.objectFailed(event), to: runID, in: database)
      errors += 1
      report.failed += 1
      report.items.append(
        OptimizeApplyItem(
          assetID: assetID, key: key, bytesBefore: bytesBefore, outcome: "failed", detail: message))
    }

    func finishRun(state: RunState) throws {
      var summary = RewriteRunSummary(errors: errors)
      summary.optimizeApply = report
      try RunLog.append(.runFinished(summary), to: runID, in: database)
      try RunLog.finish(runID, state: state, summary: summary, in: database)
    }

    do {
      let total = applyPlan.candidates.count
      var completed = 0
      progress?(0, total)

      for candidate in applyPlan.candidates {
        // Cooperative cancellation only stops between items, never between
        // PUT and the catalog transaction.
        if isCancelled?() == true || Task.isCancelled {
          report.stoppedEarly = true
          report.stopReason = "Cancelled"
          try finishRun(state: .cancelled)
          return OptimizeApplyResult(runID: runID, report: report)
        }
        defer {
          completed += 1
          progress?(completed, total)
        }

        // 1. Verify catalog row still matches dry-run snapshot.
        let currentAsset: Asset? = try await database.read { db in
          try Asset.fetchOne(db, key: candidate.assetID)
        }
        guard let asset = currentAsset,
          asset.state == AssetState.active.rawValue,
          asset.sha256 == candidate.sha256,
          asset.key == candidate.key
        else {
          try recordSkip(
            assetID: candidate.assetID, key: candidate.key, bytesBefore: candidate.bytes,
            reason: .changedSinceDryRun)
          continue
        }

        // 2. Signed GET.
        let object: S3StoredObject
        do {
          object = try await reader.getObject(key: asset.key)
        } catch let ObjectReadError.lengthMismatch(_, _, _, encoding?)
          where encoding.lowercased() != "identity"
        {
          // URLSession decoded gzip/etc. so stored bytes never arrived; do not
          // count toward consecutive remote failures.
          try recordSkip(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            reason: .unsupportedHeaders, detail: "Content-Encoding: \(encoding)")
          continue
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          try Task.checkCancellation()
          let message = failureText(error)
          try recordFailure(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            message: message)
          consecutiveRemoteFailures += 1
          if consecutiveRemoteFailures >= maxConsecutiveRemoteFailures {
            report.stoppedEarly = true
            report.stopReason =
              "Stopped after \(consecutiveRemoteFailures) consecutive remote failures: \(message)"
            try finishRun(state: .failed)
            throw OptimizeError.consecutiveRemoteFailures(
              runID: runID, count: consecutiveRemoteFailures, lastFailure: message)
          }
          continue
        }

        // 3. Hash check against catalog row.
        guard Hashing.sha256(of: object.data) == asset.sha256 else {
          consecutiveRemoteFailures = 0
          try recordSkip(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            reason: .hashMismatch)
          continue
        }

        // 4. Compress using ImageCompressor.compress.
        let compressionResult = autoreleasepool {
          // In place: the key and Content-Type stay, so the format must too.
          ImageCompressor.compress(
            object.data, options: options, rules: .keepFormat, notSmallerSize: nil)
        }
        let copy: CompressedImage
        switch compressionResult {
        case let .skipped(reason):
          consecutiveRemoteFailures = 0
          // Bytes in another format than they are served as stay a format
          // problem, whatever the compressor made of them.
          if let held = ImageCompressor.sourceMime(of: object.data),
            OptimizeDryRun.mediaType(of: object) != held
          {
            try recordSkip(
              assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
              reason: .formatWouldChange,
              detail: "served as \(object.contentType ?? "no Content-Type"), holds \(held)")
          } else {
            try recordSkip(
              assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
              reason: OptimizeApplySkipReason(reason))
          }
          continue
        case let .compressed(image):
          copy = image
        }

        // 5. Same format & Content-Type check.
        guard OptimizeDryRun.mediaType(of: object) == copy.mime, copy.sourceMime == copy.mime else {
          consecutiveRemoteFailures = 0
          try recordSkip(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            reason: .formatWouldChange,
            detail: "served as \(object.contentType ?? "no Content-Type"), holds \(copy.sourceMime)")
          continue
        }

        // 6. Duplicate hash check (sha256 or source_sha256 on same backend).
        let newSHA = Hashing.sha256(of: copy.data)
        let taken = try await database.read { db in
          try Bool.fetchOne(
            db,
            sql: """
              SELECT EXISTS (SELECT 1 FROM asset
                WHERE backend_id = ? AND id != ? AND (sha256 = ? OR source_sha256 = ?))
              """,
            arguments: [asset.backendID, candidate.assetID, newSHA, newSHA]) ?? false
        }
        if taken {
          consecutiveRemoteFailures = 0
          try recordSkip(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            reason: .duplicateHash)
          continue
        }

        // 7. Unsupported headers / foreign metadata check.
        let lost = OptimizeDryRun.headersLost(by: object)
        if !lost.isEmpty {
          consecutiveRemoteFailures = 0
          try recordSkip(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            reason: .unsupportedHeaders, detail: lost.joined(separator: ", "))
          continue
        }

        // 8. Save original to <originalsDir>/<backend.slug>/<key> and read back to verify hash.
        let saveOutcome = try saveAndVerifyOriginal(
          data: object.data, expectedSHA256: asset.sha256,
          backendSlug: backend.slug, key: asset.key, originalsDir: originalsDir)
        switch saveOutcome {
        case .saved, .reused:
          break
        case let .conflict(path):
          consecutiveRemoteFailures = 0
          try recordSkip(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            reason: .originalsConflict, detail: path)
          continue
        case let .verificationFailed(path):
          report.stoppedEarly = true
          report.stopReason = "Could not verify saved original at \(path)."
          errors += 1
          try finishRun(state: .failed)
          throw OptimizeError.originalsVerificationFailed(key: asset.key, path: path)
        }

        // 9. Record object_planned BEFORE sending PUT.
        let planned = ObjectPlannedEvent(
          assetID: candidate.assetID,
          key: asset.key,
          etag: object.etag,
          sha256Before: asset.sha256,
          sha256After: newSHA,
          bytesBefore: asset.byteSize,
          bytesAfter: Int64(copy.byteSize),
          widthBefore: copy.sourceWidth,
          heightBefore: copy.sourceHeight,
          widthAfter: copy.width,
          heightAfter: copy.height,
          sourceMime: copy.sourceMime
        )
        try RunLog.append(.objectPlanned(planned), to: runID, in: database)

        // 10. Conditional PUT with If-Match = GET's ETag.
        let putMetadata = replacementMetadata(
          newSHA: newSHA, asset: asset, copy: copy, existingMetadata: object.metadata)
        let request = UploadRequest(
          data: copy.data,
          sha256: newSHA,
          key: asset.key,
          mime: object.contentType ?? copy.mime,
          metadata: putMetadata,
          cacheControl: object.cacheControl,
          omitCacheControl: object.cacheControl == nil,
          createOnly: false,
          ifMatch: object.etag
        )

        do {
          _ = try await uploader.upload(request)
        } catch UploaderError.preconditionFailed {
          consecutiveRemoteFailures = 0
          try recordSkip(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            reason: .changedInBucket)
          continue
        } catch is CancellationError {
          throw CancellationError()
        } catch let urlError as URLError {
          // Lost response: HEAD immediately and resolve by recovery rules.
          let outcome = try await OptimizeRecovery.resolvePlanned(
            planned, options: options, runID: runID, header: header, database: database, now: now)
          switch outcome {
          case .committed, .alreadyUpdated:
            consecutiveRemoteFailures = 0
            report.optimized += 1
            report.bytesBefore += planned.bytesBefore
            report.bytesAfter += planned.bytesAfter
            report.items.append(
              OptimizeApplyItem(
                assetID: planned.assetID, key: planned.key, bytesBefore: planned.bytesBefore,
                bytesAfter: planned.bytesAfter, outcome: "optimized",
                detail: "confirmed after lost PUT response"))
            onCommitted?(
              ObjectCommittedEvent(
                assetID: planned.assetID, key: planned.key,
                sha256Before: planned.sha256Before, sha256After: planned.sha256After,
                bytesBefore: planned.bytesBefore, bytesAfter: planned.bytesAfter))
          case .notApplied:
            let message = "PUT response lost (\(urlError.localizedDescription)); object unchanged"
            report.failed += 1
            errors += 1
            report.items.append(
              OptimizeApplyItem(
                assetID: planned.assetID, key: planned.key, bytesBefore: planned.bytesBefore,
                outcome: "failed", detail: message))
            consecutiveRemoteFailures += 1
            if consecutiveRemoteFailures >= maxConsecutiveRemoteFailures {
              report.stoppedEarly = true
              report.stopReason =
                "Stopped after \(consecutiveRemoteFailures) consecutive remote failures: \(message)"
              try finishRun(state: .failed)
              throw OptimizeError.consecutiveRemoteFailures(
                runID: runID, count: consecutiveRemoteFailures, lastFailure: message)
            }
          case let .objectChanged(detail):
            consecutiveRemoteFailures = 0
            report.skipped[OptimizeApplySkipReason.changedInBucket.rawValue, default: 0] += 1
            report.items.append(
              OptimizeApplyItem(
                assetID: planned.assetID, key: planned.key, bytesBefore: planned.bytesBefore,
                outcome: OptimizeApplySkipReason.changedInBucket.rawValue, detail: detail))
          case let .headFailed(headError):
            let message =
              "PUT response lost (\(urlError.localizedDescription)); HEAD failed: \(failureText(headError))"
            report.failed += 1
            errors += 1
            report.items.append(
              OptimizeApplyItem(
                assetID: planned.assetID, key: planned.key, bytesBefore: planned.bytesBefore,
                outcome: "failed", detail: message))
            consecutiveRemoteFailures += 1
            if consecutiveRemoteFailures >= maxConsecutiveRemoteFailures {
              report.stoppedEarly = true
              report.stopReason =
                "Stopped after \(consecutiveRemoteFailures) consecutive remote failures: \(message)"
              try finishRun(state: .interrupted)
              throw OptimizeError.consecutiveRemoteFailures(
                runID: runID, count: consecutiveRemoteFailures, lastFailure: message)
            }
          }
          continue
        } catch {
          let message = failureText(error)
          try recordFailure(
            assetID: candidate.assetID, key: asset.key, bytesBefore: asset.byteSize,
            message: message)
          consecutiveRemoteFailures += 1
          if consecutiveRemoteFailures >= maxConsecutiveRemoteFailures {
            report.stoppedEarly = true
            report.stopReason =
              "Stopped after \(consecutiveRemoteFailures) consecutive remote failures: \(message)"
            try finishRun(state: .failed)
            throw OptimizeError.consecutiveRemoteFailures(
              runID: runID, count: consecutiveRemoteFailures, lastFailure: message)
          }
          continue
        }

        // Test hook: allows simulating a crash right after PUT and before DB commit.
        if let afterUpload {
          try await afterUpload(planned)
        }

        // 11. Single transaction: update asset row + append object_committed.
        try commitReplacement(
          planned: planned, options: options, runID: runID, recovered: false,
          in: database, now: now)
        onCommitted?(
          ObjectCommittedEvent(
            assetID: planned.assetID, key: planned.key,
            sha256Before: planned.sha256Before, sha256After: planned.sha256After,
            bytesBefore: planned.bytesBefore, bytesAfter: planned.bytesAfter))
        consecutiveRemoteFailures = 0
        report.optimized += 1
        report.bytesBefore += planned.bytesBefore
        report.bytesAfter += planned.bytesAfter
        report.items.append(
          OptimizeApplyItem(
            assetID: planned.assetID, key: planned.key, bytesBefore: planned.bytesBefore,
            bytesAfter: planned.bytesAfter, outcome: "optimized"))
      }

      try finishRun(state: .finished)
      return OptimizeApplyResult(runID: runID, report: report)
    } catch let error as OptimizeError {
      throw error
    } catch {
      RunLog.fail(runID, in: database)
      throw error
    }
  }

  // MARK: - Shared DB transaction & helpers

  /// Updates the asset row and appends `object_committed` (or
  /// `recovered_committed`) in a single SQLite write transaction.
  static func commitReplacement(
    planned: ObjectPlannedEvent,
    options: CompressionOptions,
    runID: Int64,
    recovered: Bool,
    in database: CatalogDatabasePool,
    now: Date = Date()
  ) throws {
    let at = RunLog.timestamp(now)
    let event: RunEvent =
      recovered
      ? .recoveredCommitted(
        ObjectRecoveredEvent(
          assetID: planned.assetID, key: planned.key,
          sha256Before: planned.sha256Before, sha256After: planned.sha256After,
          bytesBefore: planned.bytesBefore, bytesAfter: planned.bytesAfter,
          alreadyUpdated: false))
      : .objectCommitted(
        ObjectCommittedEvent(
          assetID: planned.assetID, key: planned.key,
          sha256Before: planned.sha256Before, sha256After: planned.sha256After,
          bytesBefore: planned.bytesBefore, bytesAfter: planned.bytesAfter))
    let eventData = try event.dataJSON()

    try database.write { db in
      let row = try Asset.fetchOne(db, key: planned.assetID)
      let currentMeta = row?.meta ?? "{}"
      let effectiveSourceSHA = row?.sourceSHA256 ?? planned.sha256Before
      let facts = UploadCompressionFacts(
        options: options,
        sourceSHA256: effectiveSourceSHA,
        sourceByteSize: planned.bytesBefore,
        sourceWidth: planned.widthBefore,
        sourceHeight: planned.heightBefore,
        sourceMime: planned.sourceMime,
        formatChanged: false
      )
      let updatedMeta = facts.merged(intoMeta: currentMeta)

      try db.execute(
        sql: """
          UPDATE asset
          SET sha256 = ?,
              source_sha256 = COALESCE(source_sha256, ?),
              byte_size = ?,
              width = ?,
              height = ?,
              meta = ?,
              updated_at = ?
          WHERE id = ?
          """,
        arguments: [
          planned.sha256After,
          planned.sha256Before,
          planned.bytesAfter,
          planned.widthAfter,
          planned.heightAfter,
          updatedMeta,
          at,
          planned.assetID,
        ]
      )

      let seq =
        try Int.fetchOne(
          db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM run_event WHERE run_id = ?",
          arguments: [runID]) ?? 1
      try db.execute(
        sql: "INSERT INTO run_event (run_id, seq, at, level, type, data) VALUES (?, ?, ?, ?, ?, ?)",
        arguments: [runID, seq, at, event.level.rawValue, event.type, eventData]
      )
    }
  }

  /// Asset IDs already committed or permanently skipped in prior apply runs of
  /// `dryRunID`.
  private static func excludedAssetIDs(
    forDryRunID dryRunID: Int64, in database: CatalogDatabasePool
  ) throws -> Set<Int64> {
    try database.read { db in
      let applyRunIDs = try Int64.fetchAll(
        db,
        sql: "SELECT id FROM run WHERE kind = 'optimize' AND dry_run = 0 AND from_run_id = ?",
        arguments: [dryRunID]
      )
      guard !applyRunIDs.isEmpty else { return [] }
      var excluded: Set<Int64> = []
      try CatalogAssets.forEachIDChunk(applyRunIDs) { chunk, placeholders in
        let rows = try Row.fetchAll(
          db,
          sql: """
            SELECT type, data FROM run_event
            WHERE run_id IN (\(placeholders))
              AND type IN ('object_committed', 'recovered_committed', 'object_skipped')
            """,
          arguments: StatementArguments(chunk)
        )
        for row in rows {
          let event = try RunEvent(type: row["type"], data: row["data"])
          switch event {
          case let .objectCommitted(e):
            excluded.insert(e.assetID)
          case let .recoveredCommitted(e):
            excluded.insert(e.assetID)
          case let .objectSkipped(e) where e.reason.isPermanent:
            excluded.insert(e.assetID)
          default:
            break
          }
        }
      }
      return excluded
    }
  }

  private static func checkNoActiveRemoteRun(
    in database: CatalogDatabasePool, processExists: (Int32) -> Bool
  ) throws {
    if let run = try activeRun(in: database, processExists: processExists) {
      throw OptimizeError.busy(
        "Another \(run.kind) run (#\(run.id), pid \(run.pid)) is currently running.")
    }
  }

  /// A run that rewrites objects, started by a process that is still
  /// alive: an optimize or a migration. `excludingPID` leaves out the
  /// caller's own runs. Apply refuses to start while there is one.
  public static func activeRun(
    in database: CatalogDatabasePool, excludingPID: Int32? = nil,
    processExists: (Int32) -> Bool = RunLog.processExists
  ) throws -> OptimizeActiveRun? {
    let running: [(id: Int64, kind: String, pid: Int32?)] = try database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT id, kind, pid FROM run
          WHERE state = 'running'
            AND kind IN ('optimize', 'external_migrate', 'domain_migrate')
          """
      ).map { (id: $0["id"], kind: $0["kind"], pid: $0["pid"]) }
    }
    for run in running {
      if let pid = run.pid, pid != excludingPID, processExists(pid) {
        return OptimizeActiveRun(id: run.id, kind: run.kind, pid: pid)
      }
    }
    return nil
  }

  /// Builds replacement `x-amz-meta-*` values, decoding existing RFC 2047
  /// values so `S3Uploader` does not double-encode them.
  private static func replacementMetadata(
    newSHA: String,
    asset: Asset,
    copy: CompressedImage,
    existingMetadata: [String: String]
  ) -> [String: String] {
    var metadata: [String: String] = [
      "sha256": newSHA,
      "source-sha256": asset.sourceSHA256 ?? asset.sha256,
      "width": String(copy.width),
      "height": String(copy.height),
    ]
    for preservedKey in ["orig-filename", "source-url"] {
      if let raw = existingMetadata[preservedKey], !raw.isEmpty {
        metadata[preservedKey] = (try? MetadataValueCodec.decode(raw)) ?? raw
      }
    }
    return metadata
  }

  private enum OriginalSaveOutcome {
    case saved
    case reused
    case conflict(String)
    case verificationFailed(String)
  }

  private static func saveAndVerifyOriginal(
    data: Data,
    expectedSHA256: String,
    backendSlug: String,
    key: String,
    originalsDir: URL
  ) throws -> OriginalSaveOutcome {
    let components = key.split(separator: "/").map(String.init)
    guard !components.isEmpty, !components.contains(".."), !components.contains(".") else {
      return .verificationFailed(originalsDir.appendingPathComponent(backendSlug).path)
    }
    var dest = originalsDir.appendingPathComponent(backendSlug, isDirectory: true)
    for (index, component) in components.enumerated() {
      let isLast = index == components.count - 1
      dest.appendPathComponent(component, isDirectory: !isLast)
    }

    let fm = FileManager.default
    if fm.fileExists(atPath: dest.path) {
      guard let existing = try? Data(contentsOf: dest) else {
        return .verificationFailed(dest.path)
      }
      if Hashing.sha256(of: existing) == expectedSHA256 {
        return .reused
      }
      return .conflict(dest.path)
    }

    do {
      try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: dest, options: .withoutOverwriting)
      let readBack = try Data(contentsOf: dest)
      guard Hashing.sha256(of: readBack) == expectedSHA256 else {
        return .verificationFailed(dest.path)
      }
      return .saved
    } catch {
      return .verificationFailed(dest.path)
    }
  }

  static func failureText(_ error: Error) -> String {
    let text: String
    switch error {
    case let S3UploaderError.http(statusCode, _): text = "HTTP \(statusCode)"
    case let error as URLError: text = error.localizedDescription
    default: text = String(describing: error)
    }
    return String(text.prefix(300))
  }
}

/// A running optimize or migration run, as `CatalogOptimize.activeRun` finds it.
public struct OptimizeActiveRun: Equatable, Sendable {
  public let id: Int64
  /// The run's kind: `optimize`, `external_migrate` or `domain_migrate`.
  public let kind: String
  public let pid: Int32

  public init(id: Int64, kind: String, pid: Int32) {
    self.id = id
    self.kind = kind
    self.pid = pid
  }
}
