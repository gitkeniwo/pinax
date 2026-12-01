import Foundation
import GRDB

/// Structured report returned by `OptimizeRecovery.resumePending`.
public struct OptimizeRecoveryReport: Equatable, Sendable {
  public var runsChecked: Int
  public var committed: Int
  public var alreadyUpdated: Int
  public var notApplied: Int
  public var objectChanged: [String]
  public var deferred: [String]

  public var resolvedCount: Int {
    committed + alreadyUpdated + notApplied + objectChanged.count
  }

  public init(
    runsChecked: Int = 0,
    committed: Int = 0,
    alreadyUpdated: Int = 0,
    notApplied: Int = 0,
    objectChanged: [String] = [],
    deferred: [String] = []
  ) {
    self.runsChecked = runsChecked
    self.committed = committed
    self.alreadyUpdated = alreadyUpdated
    self.notApplied = notApplied
    self.objectChanged = objectChanged
    self.deferred = deferred
  }
}

/// Finishes the work of an optimize apply run whose process stopped partway.
/// Called before every optimize command and on app launch.
public enum OptimizeRecovery {
  /// Outcome of resolving a single `object_planned` event via signed HEAD.
  enum PlannedResolution {
    case committed
    case alreadyUpdated
    case notApplied
    case objectChanged(String)
    case headFailed(Error)
  }

  /// Inspects dead or interrupted optimize apply runs, resolves any
  /// `object_planned` keys that lack a terminal event via signed HEAD, and
  /// moves fully resolved runs to a terminal state.
  @discardableResult
  public static func resumePending(
    in database: CatalogDatabasePool,
    headClient: @Sendable (Backend) throws -> any ObjectHeading,
    processExists: (Int32) -> Bool = RunLog.processExists,
    now: Date = Date()
  ) async throws -> OptimizeRecoveryReport {
    let candidates: [RunRecord] = try await database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT id, kind, backend_id, state, dry_run, from_run_id, pid,
                 started_at, finished_at, params, summary, 0 AS has_warnings
          FROM run
          WHERE kind = 'optimize' AND dry_run = 0 AND state IN ('running', 'interrupted')
          ORDER BY id
          """
      ).map(RunRecord.init(row:))
    }

    var report = OptimizeRecoveryReport()

    for run in candidates {
      // Never touch a run whose process is still alive.
      if run.state == .running, let pid = run.pid, processExists(pid) {
        continue
      }

      report.runsChecked += 1

      let params = try? JSONDecoder().decode(OptimizeRunParams.self, from: Data(run.params.utf8))
      let options = params?.compressionOptions ?? .default
      let events = try RunLog.events(of: run.id, in: database)
      let pending = unresolvedPlanned(in: events)

      var runRecovery = OptimizeRecoverySummary()
      var headCache: (any ObjectHeading)?

      for planned in pending {
        let header: any ObjectHeading
        if let existing = headCache {
          header = existing
        } else {
          let backend = try resolveBackend(run: run, params: params, in: database)
          let created = try headClient(backend)
          headCache = created
          header = created
        }

        let outcome = try await resolvePlanned(
          planned, options: options, runID: run.id, header: header, database: database, now: now)
        switch outcome {
        case .committed:
          report.committed += 1
          runRecovery.committed += 1
        case .alreadyUpdated:
          report.alreadyUpdated += 1
          runRecovery.alreadyUpdated += 1
        case .notApplied:
          report.notApplied += 1
          runRecovery.notApplied += 1
        case .objectChanged:
          report.objectChanged.append(planned.key)
          runRecovery.objectChanged.append(planned.key)
        case .headFailed:
          report.deferred.append(planned.key)
          runRecovery.deferred.append(planned.key)
        }
      }

      if runRecovery.deferred.isEmpty {
        try finalizeRecoveredRun(
          run, params: params, recovery: runRecovery, in: database, now: now)
      } else {
        // Leave in `interrupted` so the next `resumePending` retries HEAD.
        try await database.write { db in
          try db.execute(
            sql: "UPDATE run SET state = 'interrupted' WHERE id = ? AND state = 'running'",
            arguments: [run.id])
        }
      }
    }

    return report
  }

  /// Resolves one `object_planned` event by sending a signed HEAD and checking
  /// only `x-amz-meta-sha256`. Shared with `CatalogOptimize` for lost PUT responses.
  static func resolvePlanned(
    _ planned: ObjectPlannedEvent,
    options: CompressionOptions,
    runID: Int64,
    header: any ObjectHeading,
    database: CatalogDatabasePool,
    now: Date = Date()
  ) async throws -> PlannedResolution {
    let remoteSHA: String?
    do {
      let head = try await header.headObject(key: planned.key)
      remoteSHA = head.metadata["sha256"]
    } catch let S3UploaderError.http(statusCode, _) where statusCode == 404 {
      remoteSHA = nil
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return .headFailed(error)
    }

    if remoteSHA == planned.sha256After {
      let currentRow: Asset? = try await database.read { db in
        try Asset.fetchOne(db, key: planned.assetID)
      }
      if currentRow?.sha256 == planned.sha256After {
        // Idempotent: row is already updated, just record the event.
        try RunLog.append(
          .recoveredCommitted(
            ObjectRecoveredEvent(
              assetID: planned.assetID, key: planned.key,
              sha256Before: planned.sha256Before, sha256After: planned.sha256After,
              bytesBefore: planned.bytesBefore, bytesAfter: planned.bytesAfter,
              alreadyUpdated: true)),
          to: runID, in: database, now: now)
        return .alreadyUpdated
      }
      if currentRow?.sha256 == planned.sha256Before {
        try CatalogOptimize.commitReplacement(
          planned: planned, options: options, runID: runID, recovered: true,
          in: database, now: now)
        return .committed
      }
      let detail = "catalog row now holds \(currentRow?.sha256 ?? "missing row")"
      try RunLog.append(
        .recoveredObjectChanged(
          ObjectRecoveryNoteEvent(assetID: planned.assetID, key: planned.key, detail: detail)),
        to: runID, in: database, now: now)
      return .objectChanged(detail)
    }

    if remoteSHA == nil || remoteSHA == planned.sha256Before {
      let detail =
        remoteSHA == nil
        ? "object has no x-amz-meta-sha256"
        : "object still holds original hash"
      try RunLog.append(
        .recoveredNotApplied(
          ObjectRecoveryNoteEvent(assetID: planned.assetID, key: planned.key, detail: detail)),
        to: runID, in: database, now: now)
      return .notApplied
    }

    let detail = "bucket holds \(remoteSHA!)"
    try RunLog.append(
      .recoveredObjectChanged(
        ObjectRecoveryNoteEvent(assetID: planned.assetID, key: planned.key, detail: detail)),
      to: runID, in: database, now: now)
    return .objectChanged(detail)
  }

  private static func unresolvedPlanned(in events: [RunEventRecord]) -> [ObjectPlannedEvent] {
    var latestPlannedByKey: [String: (seq: Int, event: ObjectPlannedEvent)] = [:]
    var resolvedSeqByKey: [String: Int] = [:]

    for record in events {
      switch record.event {
      case let .objectPlanned(e):
        latestPlannedByKey[e.key] = (record.seq, e)
      case let .objectCommitted(e):
        resolvedSeqByKey[e.key] = max(resolvedSeqByKey[e.key] ?? 0, record.seq)
      case let .objectSkipped(e):
        resolvedSeqByKey[e.key] = max(resolvedSeqByKey[e.key] ?? 0, record.seq)
      case let .objectFailed(e):
        resolvedSeqByKey[e.key] = max(resolvedSeqByKey[e.key] ?? 0, record.seq)
      case let .recoveredCommitted(e):
        resolvedSeqByKey[e.key] = max(resolvedSeqByKey[e.key] ?? 0, record.seq)
      case let .recoveredNotApplied(e):
        resolvedSeqByKey[e.key] = max(resolvedSeqByKey[e.key] ?? 0, record.seq)
      case let .recoveredObjectChanged(e):
        resolvedSeqByKey[e.key] = max(resolvedSeqByKey[e.key] ?? 0, record.seq)
      default:
        break
      }
    }

    return latestPlannedByKey.values
      .filter { entry in (resolvedSeqByKey[entry.event.key] ?? 0) < entry.seq }
      .sorted { $0.seq < $1.seq }
      .map(\.event)
  }

  private static func resolveBackend(
    run: RunRecord, params: OptimizeRunParams?, in database: CatalogDatabasePool
  ) throws -> Backend {
    if let backendID = run.backendID,
      let backend = try database.read({ db in try Backend.fetchOne(db, key: backendID) })
    {
      return backend
    }
    if let slug = params?.backend {
      return try CatalogConfiguration.backend(slug: slug, in: database)
    }
    throw CatalogConfigurationError.backendNotFound("run \(run.id)")
  }

  private static func finalizeRecoveredRun(
    _ run: RunRecord,
    params: OptimizeRunParams?,
    recovery: OptimizeRecoverySummary,
    in database: CatalogDatabasePool,
    now: Date
  ) throws {
    let allEvents = try RunLog.events(of: run.id, in: database)
    var optimized = 0
    var bytesBefore: Int64 = 0
    var bytesAfter: Int64 = 0
    var skipped: [String: Int] = [:]
    var failed = 0
    var errors = 0

    for record in allEvents {
      if record.level == .error { errors += 1 }
      switch record.event {
      case let .objectCommitted(e):
        optimized += 1
        bytesBefore += e.bytesBefore
        bytesAfter += e.bytesAfter
      case let .recoveredCommitted(e):
        optimized += 1
        bytesBefore += e.bytesBefore
        bytesAfter += e.bytesAfter
      case let .objectSkipped(e):
        skipped[e.reason.rawValue, default: 0] += 1
      case .objectFailed:
        failed += 1
      default:
        break
      }
    }

    var applyReport: OptimizeApplyReport
    if let raw = run.summary,
      let existing = try? JSONDecoder().decode(RewriteRunSummary.self, from: Data(raw.utf8)),
      var existingApply = existing.optimizeApply
    {
      existingApply.optimized = optimized
      existingApply.bytesBefore = bytesBefore
      existingApply.bytesAfter = bytesAfter
      existingApply.skipped = skipped
      existingApply.failed = failed
      existingApply.recovery = recovery
      applyReport = existingApply
    } else {
      applyReport = OptimizeApplyReport(
        fromRunID: run.fromRunID ?? 0,
        params: params
          ?? OptimizeRunParams(
            backend: "", prefix: "", names: [], matches: [], options: .default,
            sample: nil, seed: nil),
        limit: CatalogOptimize.maxPerConfirmation,
        originalsDir: "",
        optimized: optimized,
        bytesBefore: bytesBefore,
        bytesAfter: bytesAfter,
        skipped: skipped,
        failed: failed,
        recovery: recovery
      )
    }

    var summary = RewriteRunSummary(errors: errors)
    summary.optimizeApply = applyReport
    let finalState: RunState = failed > 0 ? .failed : .finished
    try RunLog.append(.runFinished(summary), to: run.id, in: database, now: now)
    try RunLog.finish(run.id, state: finalState, summary: summary, in: database, now: now)
  }
}
