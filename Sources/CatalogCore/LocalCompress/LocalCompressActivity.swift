import Foundation
import GRDB

/// Summary of a `local_compress` run, or of a day's `local_compress_daily`.
public struct LocalCompressRunSummary: Codable, Equatable, Sendable {
  public var compressed: Int
  public var skipped: Int
  public var failed: Int
  public var bytesBefore: Int64
  public var bytesAfter: Int64
  /// The backup run the files were recorded under (the last one, for a day).
  public var backupRun: String?
  /// For a day: every backup run of that day, oldest first.
  public var backupRuns: [String]?
  public var firstAt: String?
  public var lastAt: String?

  public init(
    compressed: Int = 0, skipped: Int = 0, failed: Int = 0, bytesBefore: Int64 = 0,
    bytesAfter: Int64 = 0, backupRun: String? = nil, firstAt: String? = nil, lastAt: String? = nil
  ) {
    self.compressed = compressed
    self.skipped = skipped
    self.failed = failed
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
    self.backupRun = backupRun
    self.firstAt = firstAt
    self.lastAt = lastAt
  }

  public var total: Int { compressed + skipped + failed }

  /// Every backup run the record names: a day's list, or the one run.
  public var allBackupRuns: [String] {
    if let backupRuns, !backupRuns.isEmpty { return backupRuns }
    return backupRun.map { [$0] } ?? []
  }

  mutating func add(_ totals: LocalCompressTotals) {
    compressed += totals.compressed
    skipped += totals.skipped
    failed += totals.failed
    bytesBefore += totals.bytesBefore
    bytesAfter += totals.bytesAfter
  }

  enum CodingKeys: String, CodingKey {
    case compressed, skipped, failed
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
    case backupRun = "backup_run"
    case backupRuns = "backup_runs"
    case firstAt = "first_at"
    case lastAt = "last_at"
  }
}

/// Params of a `local_compress_daily` run.
public struct DailyLocalCompressRunParams: Codable, Equatable, Sendable {
  /// Local calendar day `yyyy-MM-dd`.
  public var day: String

  public init(day: String) { self.day = day }
}

/// Where compress runs go in the activity panel: one run per batch or
/// command (`local_compress`), or one per day for the drop zone
/// (`local_compress_daily`), as uploads do.
public struct LocalCompressActivity: Sendable {
  public enum Mode: Sendable {
    case perRun(subject: String?)
    case daily
  }

  public let database: CatalogDatabasePool
  public let mode: Mode

  public init(database: CatalogDatabasePool, mode: Mode) {
    self.database = database
    self.mode = mode
  }

  func begin(files: Int, runID: String) -> LocalCompressActivityLog? {
    switch mode {
    case .perRun(let subject):
      let params = ActivityRunParams(
        subject: subject ?? (files == 1 ? "1 image" : "\(files) images"), subtitle: nil)
      guard
        let id = try? RunLog.start(
          kind: .localCompress, dryRun: false, params: params, in: database)
      else { return nil }
      _ = try? RunLog.append(
        .activityStarted(ActivityStartedEvent(subject: params.subject, detail: runID)),
        to: id, in: database)
      return LocalCompressActivityLog(database: database, runID: id, backupRun: runID)
    case .daily:
      return LocalCompressActivityLog(database: database, runID: nil, backupRun: runID)
    }
  }

  /// The activity event for one file.
  static func event(for result: LocalCompressResult) -> RunEvent {
    switch result.outcome {
    case .compressed:
      let before = LocalCompressFormat.bytes(Int64(result.sourceBytes))
      let after = LocalCompressFormat.bytes(Int64(result.outputBytes ?? 0))
      var detail = "\(before) → \(after)"
      if let percent = LocalCompressFormat.percent(
        before: Int64(result.sourceBytes), after: Int64(result.outputBytes ?? 0))
      {
        detail += " · \(percent)"
      }
      if result.photos == .added { detail += " · added to Photos" }
      return .maintenanceItem(
        MaintenanceItemEvent(
          verb: "Compressed",
          object: result.photos == .added ? result.recordedPath : result.output?.path,
          detail: detail))
    case .skipped(let skip):
      return .maintenanceItem(
        MaintenanceItemEvent(verb: "Skipped", object: result.recordedPath, detail: skip.title))
    case .failed(let message):
      return .maintenanceItem(
        MaintenanceItemEvent(
          verb: "Failed", object: result.recordedPath, detail: message, level: .error))
    }
  }
}

/// Records one run's files as they finish. Used from one task at a time.
final class LocalCompressActivityLog: @unchecked Sendable {
  let database: CatalogDatabasePool
  /// The `local_compress` run; nil for daily runs.
  let runID: Int64?
  let backupRun: String

  init(database: CatalogDatabasePool, runID: Int64?, backupRun: String) {
    self.database = database
    self.runID = runID
    self.backupRun = backupRun
  }

  func record(_ result: LocalCompressResult) {
    let event = LocalCompressActivity.event(for: result)
    if let runID {
      _ = try? RunLog.append(event, to: runID, in: database)
    } else {
      _ = try? RunLog.appendDailyLocalCompress(
        event: event, totals: LocalCompressTotals([result]), backupRun: backupRun, in: database)
    }
  }

  func finish(_ totals: LocalCompressTotals, cancelled: Bool) {
    guard let runID else { return }
    var summary = LocalCompressRunSummary(backupRun: backupRun)
    summary.add(totals)
    _ = try? RunLog.append(
      .activityFinished(
        ActivityFinishedEvent(
          detail: LocalCompressFormat.summary(totals), hasIssues: totals.failed > 0)),
      to: runID, in: database)
    try? RunLog.finish(
      runID, state: cancelled ? .cancelled : .finished, summary: summary, in: database)
  }
}

extension RunLog {
  /// Appends a drop-zone compress event to the local calendar day's
  /// `local_compress_daily` run, creating the run if none exists yet.
  @discardableResult
  public static func appendDailyLocalCompress(
    event: RunEvent,
    totals: LocalCompressTotals,
    backupRun: String?,
    in database: CatalogDatabasePool,
    now: Date = Date(),
    calendar: Calendar = .current
  ) throws -> Int64 {
    let components = calendar.dateComponents([.year, .month, .day], from: now)
    let day = String(
      format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    let at = timestamp(now)
    let paramsJSON = try String(
      decoding: encodeJSON(DailyLocalCompressRunParams(day: day)), as: UTF8.self)
    return try database.write { db in
      let existing = try Row.fetchOne(
        db,
        sql: """
          SELECT id, summary FROM run
          WHERE kind = 'local_compress_daily' AND json_extract(params, '$.day') = ?
          ORDER BY id DESC LIMIT 1
          """,
        arguments: [day])
      let runID: Int64
      var summary = LocalCompressRunSummary(firstAt: at)
      if let existing {
        runID = existing["id"]
        if let raw: String = existing["summary"],
          let decoded = try? JSONDecoder().decode(LocalCompressRunSummary.self, from: Data(raw.utf8))
        {
          summary = decoded
        }
      } else {
        try db.execute(
          sql: """
            INSERT INTO run (kind, backend_id, state, dry_run, from_run_id, pid, started_at, finished_at, params)
            VALUES ('local_compress_daily', NULL, 'finished', 0, NULL, ?, ?, ?, ?)
            """,
          arguments: [Int64(getpid()), at, at, paramsJSON])
        runID = db.lastInsertedRowID
      }
      try append([event], to: runID, in: db, now: now)
      summary.add(totals)
      if let backupRun {
        var runs = summary.allBackupRuns
        if !runs.contains(backupRun) { runs.append(backupRun) }
        summary.backupRuns = runs
      }
      summary.backupRun = backupRun ?? summary.backupRun
      if summary.firstAt == nil { summary.firstAt = at }
      summary.lastAt = at
      let summaryJSON = String(decoding: try encodeJSON(summary), as: UTF8.self)
      try db.execute(
        sql: "UPDATE run SET finished_at = ?, summary = ? WHERE id = ?",
        arguments: [at, summaryJSON, runID])
      return runID
    }
  }
}

/// Sizes and percentages for the activity log and the command line:
/// `1.4 MB`, `250.0 kB`, `−88%`.
public enum LocalCompressFormat {
  /// Decimal units, one decimal place, the same in every locale, as the
  /// command line writes them.
  public static func bytes(_ count: Int64) -> String {
    if count < 1000 { return "\(count) B" }
    var value = Double(count) / 1000
    for unit in ["kB", "MB", "GB"] {
      if value < 999.95 { return String(format: "%.1f %@", value, unit) }
      value /= 1000
    }
    return String(format: "%.1f TB", value)
  }

  /// `−88%`, `+4%`; nil when `before` is zero.
  public static func percent(before: Int64, after: Int64) -> String? {
    guard before > 0 else { return nil }
    let value = Int((Double(after - before) / Double(before) * 100).rounded())
    return value < 0 ? "−\(-value)%" : "+\(value)%"
  }

  /// `38 images · 41 MB → 5.1 MB · −88%`.
  public static func summary(_ totals: LocalCompressTotals) -> String {
    var parts = [totals.files == 1 ? "1 image" : "\(totals.files) images"]
    if totals.compressed > 0 {
      parts.append("\(bytes(totals.bytesBefore)) → \(bytes(totals.bytesAfter))")
      if let percent = percent(before: totals.bytesBefore, after: totals.bytesAfter) {
        parts.append(percent)
      }
    }
    return parts.joined(separator: " · ")
  }
}

extension RunLog {
  /// For manifests that do not say where their run was started: the best
  /// guess from the activity record, by backup run. A day's record means
  /// the drop zone; a run of its own the batch window (the command line
  /// writes the same kind, so it cannot be told apart).
  public static func localCompressSources(in database: CatalogDatabasePool)
    -> [String: LocalCompressSource]
  {
    let rows =
      (try? database.read { db in
        try Row.fetchAll(
          db,
          sql: """
            SELECT kind, summary FROM run
            WHERE kind IN ('local_compress', 'local_compress_daily') AND summary IS NOT NULL
            """)
      }) ?? []
    var sources: [String: LocalCompressSource] = [:]
    for row in rows {
      guard let kind: String = row["kind"], let raw: String = row["summary"],
        let summary = try? JSONDecoder().decode(LocalCompressRunSummary.self, from: Data(raw.utf8))
      else { continue }
      let source: LocalCompressSource = kind == "local_compress_daily" ? .dropZone : .batchWindow
      for run in summary.allBackupRuns { sources[run] = source }
    }
    return sources
  }
}
