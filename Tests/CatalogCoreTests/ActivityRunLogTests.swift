import CatalogCore
import Foundation
import Testing

@Suite("Activity RunLog")
struct ActivityRunLogTests {
  private func makeDatabase() throws -> (CatalogDatabasePool, URL) {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-activity-runlog-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dbURL = dir.appendingPathComponent("catalog.sqlite")
    let database = try Database.open(at: dbURL)
    try Database.migrate(database)
    return (database, dir)
  }

  private func iso(_ string: String) -> Date {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: string) ?? ISO8601DateFormatter().date(from: string)!
  }

  // MARK: - RunCategory & RunKind

  @Test("RunCategory maps every RunKind cleanly and disjointly")
  func categoryMapping() {
    #expect(RunCategory.migrations.title == "Migrations")
    #expect(RunCategory.maintenance.title == "Maintenance")
    #expect(RunCategory.library.title == "Library")

    #expect(Set(RunCategory.migrations.kinds) == [.rewrite, .domainMigrate, .externalMigrate, .optimize])
    #expect(
      Set(RunCategory.maintenance.kinds)
        == [.scan, .usageSync, .missing, .doctor, .reindex, .backup, .restore, .commandTest, .dbUpgrade])
    #expect(
      Set(RunCategory.library.kinds)
        == [.upload, .uploadDaily, .import, .delete, .localCompress, .localCompressDaily])

    let allFromCategories = RunCategory.allCases.flatMap(\.kinds)
    #expect(allFromCategories.count == RunKind.allCases.count)
    #expect(Set(allFromCategories) == Set(RunKind.allCases))
    for kind in RunKind.allCases {
      #expect(kind.category.kinds.contains(kind))
    }
  }

  // MARK: - SQL RunQuery Filtering

  @Test("RunQuery pushes category, warningsOnly, includePreviews, state, and limit down to SQL")
  func queryFiltering() throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    // 2 older migration runs (1 preview, 1 apply)
    let migPreview = try RunLog.start(
      kind: .rewrite, dryRun: true, params: RewriteRunParams(targets: []), in: db,
      now: iso("2026-11-29T08:00:00.000Z"))
    try RunLog.finish(
      migPreview, state: .finished, summary: RewriteRunSummary(), in: db,
      now: iso("2026-11-29T08:01:00.000Z"))

    let migApply = try RunLog.start(
      kind: .domainMigrate, dryRun: false, params: RewriteRunParams(targets: []), in: db,
      now: iso("2026-11-29T08:05:00.000Z"))
    try RunLog.finish(
      migApply, state: .finished, summary: RewriteRunSummary(), in: db,
      now: iso("2026-11-29T08:06:00.000Z"))

    // 1 maintenance run with warning event
    let missingRun = try RunLog.start(
      kind: .missing, dryRun: false, params: ActivityRunParams(subject: "r2", subtitle: "bucket"),
      in: db, now: iso("2026-11-29T09:00:00.000Z"))
    try RunLog.append(
      .missingFound(MissingFoundEvent(key: "2026/a.png", statusDetail: "Archived (404)")),
      to: missingRun, in: db, now: iso("2026-11-29T09:00:01.000Z"))
    try RunLog.finish(
      missingRun, state: .finished, summary: MissingRunSummary(checked: 10, missing: 1),
      in: db, now: iso("2026-11-29T09:00:02.000Z"))

    // 1 failed maintenance run (no warning/error events, state = failed)
    let failedScan = try RunLog.start(
      kind: .scan, dryRun: false, params: ActivityRunParams(subject: "astro"), in: db,
      now: iso("2026-11-29T09:10:00.000Z"))
    RunLog.fail(failedScan, in: db, now: iso("2026-11-29T09:10:05.000Z"))

    // 4 newer library runs so that a naive limit=2 without SQL pushdown would miss migrations
    for i in 0..<4 {
      let t = iso("2026-11-29T10:0\(i):00.000Z")
      let id = try RunLog.start(
        kind: .delete, dryRun: false, params: ActivityRunParams(subject: "r2"), in: db, now: t)
      try RunLog.finish(id, state: .finished, summary: DeleteRunSummary(deleted: 1), in: db, now: t)
    }

    // Category pushdown past limit
    let migrations = try RunLog.runs(query: RunQuery(category: .migrations, limit: 2), in: db)
    #expect(migrations.map(\.id) == [migApply, migPreview])

    // includePreviews = false hides dryRun = true
    let noPreviews = try RunLog.runs(
      query: RunQuery(category: .migrations, includePreviews: false), in: db)
    #expect(noPreviews.map(\.id) == [migApply])

    // warningsOnly returns runs with warning/error events or failed/interrupted state
    let warnings = try RunLog.runs(query: RunQuery(warningsOnly: true), in: db)
    #expect(warnings.map(\.id) == [failedScan, missingRun])
    #expect(warnings.allSatisfy { $0.hasWarnings })

    // Clean runs have hasWarnings == false
    let clean = try RunLog.runs(query: RunQuery(category: .library), in: db)
    #expect(clean.count == 4)
    #expect(clean.allSatisfy { !$0.hasWarnings })

    // state filter
    let failedOnly = try RunLog.runs(query: RunQuery(state: .failed), in: db)
    #expect(failedOnly.map(\.id) == [failedScan])

    // kinds + category intersection
    let emptyIntersection = try RunLog.runs(
      query: RunQuery(category: .library, kinds: [.missing]), in: db)
    #expect(emptyIntersection.isEmpty)

    let matchingKind = try RunLog.runs(
      query: RunQuery(category: .maintenance, kinds: [.missing]), in: db)
    #expect(matchingKind.map(\.id) == [missingRun])
  }

  @Test("listedRuns marks dead-process running run as interrupted with hasWarnings without mutating DB")
  func listedRunsInterruptedHasWarnings() throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let liveID = try RunLog.start(
      kind: .doctor, dryRun: false, params: ActivityRunParams(), in: db,
      now: iso("2026-11-29T10:00:00.000Z"))

    let listed = try RunLog.listedRuns(in: db, processExists: { _ in false })
    let row = try #require(listed.first { $0.id == liveID })
    #expect(row.state == .interrupted)
    #expect(row.hasWarnings)

    // Still running in DB when processExists returns true
    let stored = try #require(try RunLog.run(liveID, in: db, processExists: { _ in true }))
    #expect(stored.state == .running)
    #expect(!stored.hasWarnings)
  }

  // MARK: - Daily Upload Coalescing

  @Test("appendDailyUpload coalesces by (local day, backend), bubbles by finished_at, and tracks warnings")
  func dailyUploadCoalescing() throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    var tokyo = Calendar(identifier: .gregorian)
    tokyo.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!

    // 09:00 JST on 2026-11-29 (= 00:00 UTC)
    let t1 = iso("2026-11-29T00:00:00.000Z")
    let first = try RunLog.appendDailyUpload(
      backend: "r2", bucket: "images",
      event: .assetUploaded(AssetUploadedEvent(filename: "a.png", key: "2026/a.png", bytes: 312_000, originalBytes: 1_400_000)),
      in: db, now: t1, calendar: tokyo)

    // A separate scan run at 10:00 JST (= 01:00 UTC)
    let scanID = try RunLog.start(
      kind: .scan, dryRun: false, params: ActivityRunParams(subject: "astro"), in: db,
      now: iso("2026-11-29T01:00:00.000Z"))
    try RunLog.finish(
      scanID, state: .finished, summary: ScanRunSummary(files: 12, refs: 40), in: db,
      now: iso("2026-11-29T01:00:05.000Z"))

    // Another upload to r2 on same local day at 11:00 JST (= 02:00 UTC) -> coalesces & bubbles above scan!
    let t2 = iso("2026-11-29T02:00:00.000Z")
    let second = try RunLog.appendDailyUpload(
      backend: "r2", bucket: "images",
      event: .assetUploadReused(AssetUploadReusedEvent(filename: "b.png", existingKey: "2026/b.png")),
      in: db, now: t2, calendar: tokyo)
    #expect(second.runID == first.runID)
    #expect(second.record.seq == 2)

    // Check ordering: daily upload run finished at 02:00Z > scan finished at 01:00:05Z
    let ordered = try RunLog.runs(in: db)
    #expect(ordered.map(\.id) == [first.runID, scanID])
    #expect(!ordered[0].hasWarnings)

    // Failed upload on same day & backend flips hasWarnings = true
    let t3 = iso("2026-11-29T02:30:00.000Z")
    let third = try RunLog.appendDailyUpload(
      backend: "r2", bucket: "images",
      event: .assetUploadFailed(AssetUploadFailedEvent(filename: "c.png", reason: "not uploaded (HTTP 403)")),
      in: db, now: t3, calendar: tokyo)
    #expect(third.runID == first.runID)
    #expect(third.record.seq == 3)

    let r2Run = try #require(try RunLog.run(first.runID, in: db))
    #expect(r2Run.hasWarnings)
    #expect(r2Run.state == .finished)
    #expect(r2Run.dryRun == false)
    let summary = try JSONDecoder().decode(DailyUploadRunSummary.self, from: Data(try #require(r2Run.summary).utf8))
    #expect(summary.uploaded == 1)
    #expect(summary.reused == 1)
    #expect(summary.failed == 1)
    #expect(summary.total == 3)
    #expect(summary.firstAt == "2026-11-29T00:00:00.000Z")
    #expect(summary.lastAt == "2026-11-29T02:30:00.000Z")

    // Different backend on same local day -> separate run
    let s3Upload = try RunLog.appendDailyUpload(
      backend: "s3", bucket: "other",
      event: .assetUploaded(AssetUploadedEvent(filename: "d.png", key: "2026/d.png", bytes: 500)),
      in: db, now: t3, calendar: tokyo)
    #expect(s3Upload.runID != first.runID)

    // Next local day in Tokyo: 2026-11-29T15:01:00Z = 2026-11-30 00:01 JST -> separate run!
    let nextLocalDay = iso("2026-11-29T15:01:00.000Z")
    let day2Upload = try RunLog.appendDailyUpload(
      backend: "r2", bucket: "images",
      event: .assetUploaded(AssetUploadedEvent(filename: "e.png", key: "2026/e.png", bytes: 1200)),
      in: db, now: nextLocalDay, calendar: tokyo)
    #expect(day2Upload.runID != first.runID)
    let day2Run = try #require(try RunLog.run(day2Upload.runID, in: db))
    let day2Params = try JSONDecoder().decode(DailyUploadRunParams.self, from: Data(day2Run.params.utf8))
    #expect(day2Params.day == "2026-11-30")
    #expect(day2Params.backend == "r2")
    #expect(day2Params.bucket == "images")
  }

  // MARK: - New RunEvent Round-Trip & Copy Rules

  @Test("All new RunEvent cases round-trip via JSON and follow copy rules (no middle dot or em-dash)")
  func newEventsRoundTripAndCopyRules() throws {
    let cases: [(RunEvent, String, RunLevel, String)] = [
      (
        .activityStarted(ActivityStartedEvent(subject: "r2", detail: "image-hosting")),
        "activity_started", .info, "Started r2 image-hosting"
      ),
      (
        .activityFinished(ActivityFinishedEvent(detail: "5 missing, 2 in use, 1 unverified", hasIssues: true)),
        "activity_finished", .warning, "Finished 5 missing, 2 in use, 1 unverified"
      ),
      (
        .activityFinished(ActivityFinishedEvent(detail: "aborted", failed: true)),
        "activity_finished", .error, "Finished aborted"
      ),
      (
        .assetUploaded(AssetUploadedEvent(filename: "IMG_4402.heic", key: "202611/a.webp", bytes: 312_000, originalBytes: 1_400_000)),
        "asset_uploaded", .info, "Uploaded IMG_4402.heic 1.4 MB → 312 KB"
      ),
      (
        .assetUploaded(AssetUploadedEvent(filename: "logo.png", key: "202611/logo.png", bytes: 42_000)),
        "asset_uploaded", .info, "Uploaded logo.png 42 KB"
      ),
      (
        .assetUploadReused(AssetUploadReusedEvent(filename: "shot.png", existingKey: "202611/1764405618.png")),
        "asset_upload_reused", .info, "Reused shot.png same as 202611/1764405618.png"
      ),
      (
        .assetUploadFailed(AssetUploadFailedEvent(filename: "bad.png", reason: "not uploaded (HTTP 403)")),
        "asset_upload_failed", .error, "Failed bad.png not uploaded (HTTP 403)"
      ),
      (
        .missingFound(MissingFoundEvent(key: "202611/gone.png", statusDetail: "Archived (404)")),
        "missing_found", .warning, "Missing 202611/gone.png Archived (404)"
      ),
      (
        .missingUnverified(MissingUnverifiedEvent(key: "202611/err.png", error: "403 Forbidden")),
        "missing_unverified", .info, "Unverified 202611/err.png 403 Forbidden"
      ),
      (
        .missingRecordRemoved(MissingRecordRemovedEvent(key: "202611/gone.png")),
        "missing_record_removed", .info, "Removed 202611/gone.png record + thumbnail"
      ),
      (
        .objectDeleted(ObjectDeletedEvent(key: "202611/old.png", bytes: 312_000)),
        "object_deleted", .info, "Deleted 202611/old.png 312 KB"
      ),
      (
        .objectDeleteFailed(ObjectDeleteFailedEvent(key: "202611/locked.png", reason: "kept in library (HTTP 403)")),
        "object_delete_failed", .error, "Failed 202611/locked.png kept in library (HTTP 403)"
      ),
      (
        .recordRemoved(RecordRemovedEvent(key: "202611/old.png")),
        "record_removed", .info, "Removed 202611/old.png record + thumbnail"
      ),
      (
        .scanSourceFinished(ScanSourceFinishedEvent(source: "astro/blog", files: 12, refs: 1)),
        "scan_source_finished", .info, "Scanned astro/blog 12 files, 1 ref"
      ),
      (
        .scanWarning(ScanWarningEvent(source: "astro/blog", message: "skipped unreadable file")),
        "scan_warning", .warning, "Warning astro/blog skipped unreadable file"
      ),
      (
        .scanFailed(ScanFailedEvent(source: "astro/blog", error: "permission denied")),
        "scan_failed", .error, "Failed astro/blog permission denied"
      ),
      (
        .maintenanceItem(MaintenanceItemEvent(verb: "Checked", object: "database", detail: "integrity ok", level: .info)),
        "maintenance_item", .info, "Checked database integrity ok"
      ),
      (
        .maintenanceItem(MaintenanceItemEvent(verb: "Upgraded", object: "schema", detail: "v6 → v7", level: .warning)),
        "maintenance_item", .warning, "Upgraded schema v6 → v7"
      ),
    ]

    for (event, expectedType, expectedLevel, expectedLine) in cases {
      #expect(event.type == expectedType)
      #expect(event.level == expectedLevel)
      #expect(event.summaryLine == expectedLine)
      #expect(!event.summaryLine.contains("·"))
      #expect(!event.summaryLine.contains("—"))

      // Round-trip via RunEvent.init(type:data:)
      let dataJSON = try event.dataJSON()
      let fromTypeData = try RunEvent(type: event.type, data: dataJSON)
      #expect(fromTypeData == event)

      // Round-trip via RunEventRecord.jsonLine -> JSONDecoder().decode(RunEvent.self, ...)
      let record = RunEventRecord(
        seq: 1, at: "2026-11-29T10:00:00.000Z", level: event.level, event: event)
      let decoded = try JSONDecoder().decode(RunEvent.self, from: Data(record.jsonLine.utf8))
      #expect(decoded == event)
    }
  }

  // MARK: - Export

  @Test("exportText and exportJSONL format full run logs")
  func exportTextAndJSONL() throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let runID = try RunLog.start(
      kind: .delete, dryRun: false, params: ActivityRunParams(subject: "r2"), in: db,
      now: iso("2026-11-29T09:12:05.000Z"))
    try RunLog.append(
      .objectDeleted(ObjectDeletedEvent(key: "2026/a.png", bytes: 120_000)),
      to: runID, in: db, now: iso("2026-11-29T09:12:06.000Z"))
    try RunLog.append(
      .recordRemoved(RecordRemovedEvent(key: "2026/a.png")),
      to: runID, in: db, now: iso("2026-11-29T09:12:07.000Z"))
    try RunLog.finish(
      runID, state: .finished, summary: DeleteRunSummary(deleted: 1, removed: 1), in: db,
      now: iso("2026-11-29T09:12:08.000Z"))

    let run = try #require(try RunLog.run(runID, in: db))
    let events = try RunLog.events(of: runID, in: db)

    let utc = TimeZone(secondsFromGMT: 0)!
    let text = RunLog.exportText(run: run, events: events, timeZone: utc)
    #expect(
      text == """
        09:12:06  Deleted 2026/a.png 120 KB
        09:12:07  Removed 2026/a.png record + thumbnail
        """)

    let jsonl = RunLog.exportJSONL(events: events)
    let lines = jsonl.components(separatedBy: "\n")
    #expect(lines.count == 2)
    #expect(lines[0] == events[0].jsonLine)
    #expect(lines[1] == events[1].jsonLine)
  }

  @Test("Batched RunLog.append preserves sequential seq numbers across calls")
  func batchedAppend() throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let t0 = iso("2026-11-29T10:00:00.000Z")
    let runID = try RunLog.start(
      kind: .missing, dryRun: false, params: ActivityRunParams(subject: "r2"), in: db, now: t0)

    #expect(try RunLog.append([], to: runID, in: db, now: t0).isEmpty)

    let firstBatch: [RunEvent] = (1...30).map { index in
      .missingFound(MissingFoundEvent(key: "img-\(index).png", statusDetail: "Active (404)"))
    }
    let insertedFirst = try RunLog.append(firstBatch, to: runID, in: db, now: t0)
    #expect(insertedFirst.map(\.seq) == Array(1...30))

    let secondBatch: [RunEvent] = (31...45).map { index in
      .missingUnverified(MissingUnverifiedEvent(key: "img-\(index).png", error: "HTTP 500"))
    }
    let insertedSecond = try RunLog.append(secondBatch, to: runID, in: db, now: t0)
    #expect(insertedSecond.map(\.seq) == Array(31...45))

    let all = try RunLog.events(of: runID, in: db)
    #expect(all.count == 45)
    #expect(all.map(\.seq) == Array(1...45))
    #expect(all.map(\.event) == firstBatch + secondBatch)

    let tail = try RunLog.events(of: runID, after: 30, in: db)
    #expect(tail.map(\.seq) == Array(31...45))
    #expect(tail.map(\.event) == secondBatch)
  }
}
