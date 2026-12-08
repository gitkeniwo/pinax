import Foundation
import GRDB
import Testing

@testable import CatalogCore

@Suite("Maintenance RunLog")
struct MaintenanceRunLogTests {
  // MARK: - Helpers

  private func makeDatabase() throws -> (CatalogDatabasePool, URL) {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-maint-runlog-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dbURL = dir.appendingPathComponent("catalog.sqlite")
    let database = try Database.open(at: dbURL)
    try Database.migrate(database)
    return (database, dir)
  }

  private func seedBackendAndProject(
    in db: CatalogDatabasePool,
    sourceDir: URL? = nil
  ) throws -> (backend: Backend, project: Project) {
    let backend = try CatalogConfiguration.addBackend(
      slug: "r2",
      endpoint: "https://storage.example.com",
      bucket: "images",
      region: "auto",
      urlPrefix: "https://img.example.com",
      keychainReference: "",
      to: db
    )
    let project = try CatalogConfiguration.addProject(
      slug: "blog",
      name: "Blog",
      keyPrefix: "",
      backendSlug: "r2",
      to: db
    )
    if let sourceDir {
      try CatalogConfiguration.setProjectSources(
        slug: "blog",
        [ProjectSource(label: "site", path: sourceDir.path)],
        in: db
      )
    }
    return (backend, project)
  }

  // MARK: - Usage Scan & Silent Auto-Scan Suppression

  @Test("Manual scan records .scan run; automatic scan suppresses 0-change runs and records changes, warnings, or errors")
  func scanAndSilentAutoScan() throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let site = dir.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
    let post = site.appendingPathComponent("post.md")
    try "![a](https://img.example.com/a.png)\n".write(to: post, atomically: true, encoding: .utf8)
    _ = try seedBackendAndProject(in: db, sourceDir: site)

    // 1. Manual scan always records
    let manual = try UsageScanner.scanAndSync(project: "blog", in: db, trigger: .manual)
    let manualRunID = try #require(manual.runID)
    let manualRun = try #require(try RunLog.run(manualRunID, in: db))
    #expect(manualRun.kind == .scan)
    #expect(manualRun.kind.category == .maintenance)
    #expect(manualRun.state == .finished)
    #expect(!manualRun.hasWarnings)
    let manualEvents = try RunLog.events(of: manualRunID, in: db).map(\.event)
    #expect(manualEvents.contains(.activityStarted(ActivityStartedEvent(subject: "blog"))))
    #expect(
      manualEvents.contains(
        .scanSourceFinished(ScanSourceFinishedEvent(source: "blog/site", files: 1, refs: 1))))
    let manualSummary = try JSONDecoder().decode(
      ScanRunSummary.self, from: Data(try #require(manualRun.summary).utf8))
    #expect(manualSummary == ScanRunSummary(files: 1, refs: 1, warnings: 0, errors: 0))

    // 2. Automatic scan with 0 changes and 0 warnings does NOT record
    let autoNoChange = try UsageScanner.scanAndSync(project: "blog", in: db, trigger: .automatic)
    #expect(autoNoChange.runID == nil)
    #expect(try RunLog.runs(in: db).count == 1)

    // 3. Automatic scan with changes DOES record
    try "![a](https://img.example.com/a.png)\n![b](https://img.example.com/b.png)\n"
      .write(to: post, atomically: true, encoding: .utf8)
    let autoChanged = try UsageScanner.scanAndSync(project: "blog", in: db, trigger: .automatic)
    let autoChangedID = try #require(autoChanged.runID)
    let autoChangedRun = try #require(try RunLog.run(autoChangedID, in: db))
    #expect(autoChangedRun.kind == .scan)
    #expect(autoChangedRun.state == .finished)
    let autoSummary = try JSONDecoder().decode(
      ScanRunSummary.self, from: Data(try #require(autoChangedRun.summary).utf8))
    #expect(autoSummary == ScanRunSummary(files: 1, refs: 2, warnings: 0, errors: 0))
    #expect(try RunLog.runs(in: db).count == 2)

    // 4. Automatic scan with emptyScanRejected warning DOES record with warning
    try "no links here\n".write(to: post, atomically: true, encoding: .utf8)
    #expect(throws: UsageCatalogError.emptyScanRejected(previousFoundCount: 2)) {
      _ = try UsageScanner.scanAndSync(project: "blog", in: db, trigger: .automatic)
    }
    let runsAfterWarn = try RunLog.runs(in: db)
    #expect(runsAfterWarn.count == 3)
    let warnRun = runsAfterWarn[0]
    #expect(warnRun.kind == .scan)
    #expect(warnRun.state == .finished)
    #expect(warnRun.hasWarnings)
    let warnEvents = try RunLog.events(of: warnRun.id, in: db).map(\.event)
    #expect(
      warnEvents.contains {
        if case .scanWarning = $0 { return true }
        return false
      })

    // 5. Automatic scan with missing folder error DOES record failed run
    try FileManager.default.removeItem(at: site)
    #expect(throws: UsageScanError.self) {
      _ = try UsageScanner.scanAndSync(project: "blog", in: db, trigger: .automatic)
    }
    let runsAfterErr = try RunLog.runs(in: db)
    #expect(runsAfterErr.count == 4)
    let errRun = runsAfterErr[0]
    #expect(errRun.kind == .scan)
    #expect(errRun.state == .failed)
    #expect(errRun.hasWarnings)
    let errEvents = try RunLog.events(of: errRun.id, in: db).map(\.event)
    #expect(
      errEvents.contains {
        if case .scanFailed = $0 { return true }
        return false
      })
  }

  // MARK: - Usage Sync

  @Test("CatalogUsage.sync with recordRun: true records a .usageSync run")
  func usageSyncRecordsRun() throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try seedBackendAndProject(in: db)

    let doc = UsageDocument(
      project: "blog",
      refs: [
        UsageReference(rawURL: "https://img.example.com/a.png", sourceReference: "post.md#L1"),
        UsageReference(rawURL: "https://img.example.com/b.png", sourceReference: "post.md#L3"),
        UsageReference(rawURL: "https://img.example.com/c.png", sourceReference: "about.md#L2"),
      ]
    )
    _ = try CatalogUsage.sync(doc, project: "blog", in: db, recordRun: true)

    let runs = try RunLog.runs(query: RunQuery(category: .maintenance, kinds: [.usageSync]), in: db)
    #expect(runs.count == 1)
    let run = runs[0]
    #expect(run.kind == .usageSync)
    #expect(run.state == .finished)
    let summary = try JSONDecoder().decode(
      ScanRunSummary.self, from: Data(try #require(run.summary).utf8))
    #expect(summary == ScanRunSummary(files: 2, refs: 3, warnings: 0, errors: 0))
  }

  // MARK: - Command Test Run

  @Test("UsageScanner.testCommand records .commandTest on success and failure")
  func commandTestRecordsRun() throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try seedBackendAndProject(in: db)

    let cmdSource = ProjectSource(label: "cms", command: "echo ok", workingDirectory: dir.path)
    let okRunner = MaintStubCommandRunner { _ in
      Data(
        #"{"schema":1,"refs":[{"raw_url":"https://img.example.com/x.png","source_ref":"posts/1.md#L1"}]}"#
          .utf8)
    }

    let count = try UsageScanner.testCommand(
      project: "blog", source: cmdSource, in: db, commands: .allow, runner: okRunner)
    #expect(count == 1)

    let okRuns = try RunLog.runs(query: RunQuery(kinds: [.commandTest]), in: db)
    #expect(okRuns.count == 1)
    #expect(okRuns[0].state == .finished)
    #expect(okRuns[0].kind.category == .maintenance)
    let okEvents = try RunLog.events(of: okRuns[0].id, in: db).map(\.event)
    #expect(
      okEvents.contains(
        .scanSourceFinished(ScanSourceFinishedEvent(source: "blog/cms", files: 0, refs: 1))))

    let failingRunner = MaintStubCommandRunner { _ in
      throw CommandSourceError.commandFailed(label: "cms", status: 1, stderrTail: "boom")
    }
    #expect(throws: CommandSourceError.self) {
      _ = try UsageScanner.testCommand(
        project: "blog", source: cmdSource, in: db, commands: .allow, runner: failingRunner)
    }
    let allRuns = try RunLog.runs(query: RunQuery(kinds: [.commandTest]), in: db)
    #expect(allRuns.count == 2)
    #expect(allRuns[0].state == .failed)
    #expect(allRuns[0].hasWarnings)
    let failEvents = try RunLog.events(of: allRuns[0].id, in: db).map(\.event)
    #expect(
      failEvents.contains {
        if case .scanFailed = $0 { return true }
        return false
      })
  }

  // MARK: - Check Missing & Remove

  @Test("CatalogMissingObjects.check and remove record .missing runs and events")
  func missingCheckAndRemoveRecordRuns() async throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (backend, project) = try seedBackendAndProject(in: db)
    let backendID = try #require(backend.id)
    let projectID = try #require(project.id)

    try await db.write { db in
      try db.execute(
        sql: """
          INSERT INTO asset (id, sha256, backend_id, key, byte_size, mime, state, uploaded_at, created_at, updated_at)
          VALUES
            (1, 's1', ?, 'a-active.png', 100, 'image/png', 'active', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
            (2, 's2', ?, 'b-archived.png', 200, 'image/png', 'archived', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
            (3, 's3', ?, 'c-used.png', 300, 'image/png', 'active', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
            (4, 's4', ?, 'd-403.png', 400, 'image/png', 'active', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
          INSERT INTO pending_deletion (id, backend_id, key, sha256, byte_size, keep_remote, phase, snapshot, requested_at, updated_at)
          VALUES (1, ?, 'e-pending.png', 's5', 500, 0, 'staged', '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
          INSERT INTO scan (id, project_id, started_at, finished_at) VALUES (1, ?, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
          UPDATE project SET last_scan_id = 1 WHERE id = ?;
          INSERT INTO usage (project_id, asset_id, raw_url, source_ref, first_seen, last_seen, last_scan_id)
          VALUES (?, 3, 'https://img.example.com/c-used.png', 'post.md#L1', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', 1);
          """,
        arguments: [backendID, backendID, backendID, backendID, backendID, projectID, projectID, projectID]
      )
    }

    let checker = MaintStubHeadChecker { key in
      switch key {
      case "d-403.png": throw ObjectDeleteError.permissionDenied(backend: "r2", operation: "HeadObject")
      default: return .absent
      }
    }

    let report = try await CatalogMissingObjects.check(backend: backend, checker: checker, in: db)
    #expect(report.checkedCount == 5)

    let checkRuns = try RunLog.runs(query: RunQuery(kinds: [.missing]), in: db)
    #expect(checkRuns.count == 1)
    let checkRun = checkRuns[0]
    #expect(!checkRun.dryRun)
    #expect(checkRun.hasWarnings)
    let checkSummary = try JSONDecoder().decode(
      MissingRunSummary.self, from: Data(try #require(checkRun.summary).utf8))
    #expect(checkSummary == MissingRunSummary(checked: 5, missing: 4, inUse: 1, unverified: 1, removed: 0))

    let checkEvents = try RunLog.events(of: checkRun.id, in: db).map(\.event)
    #expect(
      checkEvents.contains(
        .missingFound(MissingFoundEvent(key: "a-active.png", statusDetail: "Active (404)", inUse: false))))
    #expect(
      checkEvents.contains(
        .missingFound(MissingFoundEvent(key: "b-archived.png", statusDetail: "Archived (404)", inUse: false))))
    #expect(
      checkEvents.contains(
        .missingFound(
          MissingFoundEvent(key: "e-pending.png", statusDetail: "Unfinished deletion (404)", inUse: false))))
    #expect(
      checkEvents.contains(
        .missingFound(
          MissingFoundEvent(key: "c-used.png", statusDetail: "In use in 1 doc (404)", inUse: true))))
    #expect(
      checkEvents.contains(
        .missingUnverified(MissingUnverifiedEvent(key: "d-403.png", error: "403 Forbidden"))))

    let removal = try await CatalogMissingObjects.remove(report.removable, in: db)
    #expect(removal.totalRemoved == 3)

    let runsAfterRemove = try RunLog.runs(query: RunQuery(kinds: [.missing]), in: db)
    #expect(runsAfterRemove.count == 2)
    let removeRun = runsAfterRemove[0]
    #expect(!removeRun.dryRun)
    let removeSummary = try JSONDecoder().decode(
      MissingRunSummary.self, from: Data(try #require(removeRun.summary).utf8))
    #expect(removeSummary.removed == 3)
    let removeEvents = try RunLog.events(of: removeRun.id, in: db).map(\.event)
    #expect(
      removeEvents.contains(
        .missingRecordRemoved(MissingRecordRemovedEvent(key: "a-active.png", detail: "record + thumbnail"))))
    #expect(
      removeEvents.contains(
        .missingRecordRemoved(MissingRecordRemovedEvent(key: "e-pending.png", detail: "unfinished deletion"))))
  }

  // MARK: - Doctor, Backup, Restore, Reindex

  @Test("Doctor, Backup, Restore, and Reindex each record their maintenance RunKind and events")
  func doctorBackupRestoreReindex() async throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (backend, _) = try seedBackendAndProject(in: db)

    // Doctor (project has no scan -> warning)
    let dbURL = dir.appendingPathComponent("catalog.sqlite")
    let report = try CatalogDoctor.run(database: db, databaseURL: dbURL, credentialExists: { _ in true })
    #expect(!report.hasFailures)
    let doctorRuns = try RunLog.runs(query: RunQuery(kinds: [.doctor]), in: db)
    #expect(doctorRuns.count == 1)
    #expect(doctorRuns[0].kind.category == .maintenance)
    #expect(doctorRuns[0].state == .finished)
    #expect(doctorRuns[0].hasWarnings)

    // Backup
    let backup = try CatalogBackups.create(from: db)
    let backupRuns = try RunLog.runs(query: RunQuery(kinds: [.backup]), in: db)
    #expect(backupRuns.count == 1)
    #expect(backupRuns[0].state == .finished)

    // Restore into a second fresh catalog
    let (targetDB, targetDir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: targetDir) }
    _ = try CatalogBackups.restore(backup, into: targetDB, sourceName: "backup.json", recordRun: true)
    let restoreRuns = try RunLog.runs(query: RunQuery(kinds: [.restore]), in: targetDB)
    #expect(restoreRuns.count == 1)
    #expect(restoreRuns[0].state == .finished)
    let restoreParams = try JSONDecoder().decode(
      ActivityRunParams.self, from: Data(restoreRuns[0].params.utf8))
    #expect(restoreParams.subject == "backup.json")

    // Reindex
    let sha = String(repeating: "a", count: 64)
    let inventory = MaintStubInventory(
      summaries: [
        S3ObjectSummary(key: "2026/a.png", byteSize: 120, lastModified: "2026-11-01T00:00:00Z"),
        S3ObjectSummary(key: "2026/legacy.png", byteSize: 90, lastModified: "2026-11-01T00:00:00Z"),
      ],
      heads: [
        "2026/a.png": S3ObjectHead(
          key: "2026/a.png",
          byteSize: 120,
          mime: "image/png",
          lastModified: "2026-11-01T00:00:00Z",
          metadata: [
            "sha256": sha,
            "orig-filename": MetadataValueCodec.encode("a.png"),
            "width": "10",
            "height": "10",
          ]
        ),
        "2026/legacy.png": S3ObjectHead(
          key: "2026/legacy.png",
          byteSize: 90,
          mime: "image/png",
          lastModified: nil,
          metadata: [:]
        ),
      ]
    )
    let reindexResult = try await CatalogReindex.run(backend: backend, inventory: inventory, database: db)
    #expect(reindexResult.reconstructed == 1)
    #expect(reindexResult.missingMetadata.count == 1)

    let reindexRuns = try RunLog.runs(query: RunQuery(kinds: [.reindex]), in: db)
    #expect(reindexRuns.count == 1)
    #expect(reindexRuns[0].state == .finished)
    #expect(reindexRuns[0].hasWarnings)
    let reindexSummary = try JSONDecoder().decode(
      MaintenanceRunSummary.self, from: Data(try #require(reindexRuns[0].summary).utf8))
    #expect(reindexSummary.ok == 1)
    #expect(reindexSummary.warnings == 1)
  }

  // MARK: - DB Schema Upgrade

  @Test("Database.migrate records .dbUpgrade only when upgrading an existing catalog, never on init or no-op")
  func dbUpgradeRecordsOnlyRealUpgrades() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-upgrade-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Brand-new DB init records NO db_upgrade run
    let freshURL = dir.appendingPathComponent("fresh.sqlite")
    let freshDB = try Database.open(at: freshURL)
    try Database.migrate(freshDB)
    #expect(try RunLog.runs(query: RunQuery(kinds: [.dbUpgrade]), in: freshDB).isEmpty)

    // 2. No-op reopen records NO db_upgrade run
    try Database.migrate(freshDB)
    #expect(try RunLog.runs(query: RunQuery(kinds: [.dbUpgrade]), in: freshDB).isEmpty)

    // 3. Partial DB (v5_run applied, v6..v9 not yet applied) -> migrate records v5 → v9
    let v5URL = dir.appendingPathComponent("v5.sqlite")
    let v5DB = try Database.open(at: v5URL)
    try Database.migrator.migrate(v5DB, upTo: "v5_run")
    try Database.migrate(v5DB)

    let upgradeRuns = try RunLog.runs(query: RunQuery(kinds: [.dbUpgrade]), in: v5DB)
    #expect(upgradeRuns.count == 1)
    let upgradeRun = upgradeRuns[0]
    #expect(upgradeRun.kind.category == .maintenance)
    #expect(upgradeRun.state == .finished)
    let params = try JSONDecoder().decode(ActivityRunParams.self, from: Data(upgradeRun.params.utf8))
    #expect(params.subject == "v5 → v9")
    let events = try RunLog.events(of: upgradeRun.id, in: v5DB).map(\.event)
    #expect(events.contains(.maintenanceItem(MaintenanceItemEvent(verb: "Applied", object: "v6_asset_source_sha256", level: .info))))
    #expect(events.contains(.maintenanceItem(MaintenanceItemEvent(verb: "Applied", object: "v7_domain", level: .info))))
    #expect(events.contains(.maintenanceItem(MaintenanceItemEvent(verb: "Applied", object: "v8_domain_default_port", level: .info))))
    #expect(events.contains(.maintenanceItem(MaintenanceItemEvent(verb: "Applied", object: "v9_performance_indexes", level: .info))))
  }
}

// MARK: - Test Stubs

private struct MaintStubCommandRunner: CommandSourceRunning {
  let handler: @Sendable (CommandSourceRequest) throws -> Data

  func run(_ request: CommandSourceRequest) throws -> Data {
    try handler(request)
  }
}

private struct MaintStubHeadChecker: ObjectHeadChecking {
  let handler: @Sendable (String) async throws -> ObjectPresence

  func head(key: String) async throws -> ObjectPresence {
    try await handler(key)
  }
}

private struct MaintStubInventory: ObjectInventory {
  let summaries: [S3ObjectSummary]
  let heads: [String: S3ObjectHead]

  func listObjects() async throws -> [S3ObjectSummary] { summaries }

  func headObject(key: String) async throws -> S3ObjectHead {
    guard let head = heads[key] else {
      throw NSError(domain: "MaintStubInventory", code: 404)
    }
    return head
  }
}
