import Foundation
import GRDB

extension ExternalMigration {
  /// Uploads what preparation `baseID` downloaded, checks each
  /// new URL, then rewrites in one go and rescans. Refusals (the run, its
  /// downloads, changed files, unclean sources not allowed) throw before a
  /// run is recorded and before anything is uploaded; they keep the
  /// downloads. Once the run is recorded, its preparation's downloads are
  /// deleted however it ends.
  ///
  /// - Parameters:
  ///   - allowedSources: `project/label` of unclean sources that may be written.
  ///   - now: the upload date (`uploaded_at` and the key's month).
  ///   - cancellation: checked between images; never during the rewrite.
  ///   - compression: whether each image is compressed before upload; by
  ///     default as its target project says.
  public static func apply(
    fromRun baseID: Int64,
    allowedSources: Set<String>,
    database: CatalogDatabasePool,
    uploader: any Uploader,
    verifier: RewriteTargetVerifying = PublicTargetVerifier(),
    git: GitStatusProviding = GitStatusProvider(),
    cacheRoot: URL = defaultCacheRoot(),
    backupRoot: URL = RewriteApplier.defaultBackupRoot(),
    now: Date = Date(),
    compression: CompressionChoice = .project,
    transparency: TransparentImageHandling? = nil,
    cancellation: ExternalMigrationCancellation = ExternalMigrationCancellation(),
    progress: (@Sendable (ExternalMigrationProgress) -> Void)? = nil,
    processExists: (Int32) -> Bool = RunLog.processExists,
    commands: CommandSourcePolicy = .deny,
    runner: CommandSourceRunning = ShellCommandRunner()
  ) async throws -> ExternalMigrationResult {
    try gate.enter()
    defer { gate.leave() }

    // Step 1: the preparation and its downloads.
    guard let base = try RunLog.run(baseID, in: database, processExists: processExists) else {
      throw RewriteRunError.runNotFound(baseID)
    }
    guard base.kind == .externalMigrate else {
      throw RewriteRunError.notAPreview(baseID, reason: "it is a \(base.kind.rawValue) run")
    }
    guard base.dryRun else { throw RewriteRunError.notAPreview(baseID, reason: "it is not a preparation") }
    guard base.state == .finished else {
      throw RewriteRunError.notAPreview(baseID, reason: "the preparation is \(base.state.rawValue)")
    }
    let baseParams = try JSONDecoder().decode(ExternalMigrationParams.self, from: Data(base.params.utf8))
    let (projects, backend) = try resolve(
      baseParams.targets.map(\.project), backend: baseParams.backend, in: database)
    var started: MigrationStartedEvent?
    var downloads: [String: DownloadFinishedEvent] = [:]
    var planned: [String: MigrationPlannedEvent] = [:]
    var plannedOrder: [String] = []
    var skipped: [String] = []
    var expected: [String: FilePlannedEvent] = [:]
    var baseSummary: ExternalMigrationSummary?
    for record in try RunLog.events(of: baseID, in: database) {
      switch record.event {
      case let .migrationStarted(event): started = event
      case let .downloadFinished(event): downloads[event.url] = event
      case let .downloadFailed(event): skipped.append(event.url)
      case let .migrationPlanned(event):
        planned[event.url] = event
        plannedOrder.append(event.url)
      case let .filePlanned(event): expected["\(event.project)/\(event.source)/\(event.path)"] = event
      case let .runFinished(summary): baseSummary = summary.migration
      default: break
      }
    }
    var problems: [String] = []
    let reusedIDs = Array(Set(plannedOrder.compactMap { planned[$0]?.reusedAssetID }))
    let reusedAssetsByID: [Int64: Asset]
    if reusedIDs.isEmpty {
      reusedAssetsByID = [:]
    } else {
      reusedAssetsByID = try await database.read { db in
        var map: [Int64: Asset] = [:]
        try CatalogAssets.forEachIDChunk(reusedIDs) { chunk, placeholders in
          let rows = try Asset.fetchAll(
            db,
            sql: "SELECT * FROM asset WHERE id IN (\(placeholders))",
            arguments: StatementArguments(chunk))
          for asset in rows {
            if let id = asset.id { map[id] = asset }
          }
        }
        return map
      }
    }
    // A copied library's run names downloads in the folder of the original.
    let ownCache = cacheDirectory(ofRun: baseID, in: database, root: cacheRoot).path + "/"
    for url in plannedOrder {
      let plan = planned[url]!
      if let assetID = plan.reusedAssetID {
        if reusedAssetsByID[assetID] == nil { problems.append("\(url) (asset \(assetID) is gone)") }
        continue
      }
      guard let download = downloads[url], download.cachePath.hasPrefix(ownCache),
        let data = FileManager.default.contents(atPath: download.cachePath)
      else {
        problems.append("\(url) (download missing)")
        continue
      }
      if Hashing.sha256(of: data) != download.sha256 { problems.append("\(url) (download changed)") }
    }
    guard problems.isEmpty else { throw ExternalMigrationError.cacheInvalid(runID: baseID, problems) }

    // Cache `git status` per root across pre-upload checks and post-upload rewrite.
    let cachedGit = CachedGitStatusProvider(git)

    // Step 2: the files and sources, before anything is uploaded.
    let plannedURLs = planned.mapValues(\.newURL)
    let gatePlans = try plans(baseParams.targets, newURLs: plannedURLs, database: database, git: cachedGit)
    let gateFiles = plannedFiles(gatePlans)
    var differences: [String] = []
    for key in Set(expected.keys).union(gateFiles.keys).sorted() {
      switch (expected[key], gateFiles[key]) {
      case (nil, _?): differences.append("\(key): new edits")
      case (_?, nil): differences.append("\(key): no edits now")
      case let (before?, now?) where before.sha256 != now.sha256: differences.append("\(key): file changed")
      case let (before?, now?) where before.editsDigest != now.digest: differences.append("\(key): edits changed")
      default: break
      }
    }
    guard differences.isEmpty else { throw RewriteRunError.planChanged(runID: baseID, differences: differences) }
    let statuses = try RewriteRuns.checkSources(gatePlans, allowedSources: allowedSources, git: cachedGit)

    var params = baseParams
    params.allowedSources = allowedSources.sorted()
    let runID = try RunLog.start(
      kind: .externalMigrate, backendID: backend.id, dryRun: false, fromRunID: baseID, params: params,
      in: database, now: now)
    defer { removeCache(baseID, in: database, root: cacheRoot) }
    var log = EventSink(runID: runID, database: database)
    do {
      var preambleEvents: [RunEvent] = []
      if let started { preambleEvents.append(.migrationStarted(started)) }
      for status in statuses {
        preambleEvents.append(
          .sourceStatus(SourceStatusEvent(project: status.project, source: status.source.label, git: status.source.git)))
      }

      // Step 3: reused assets need no upload; the rest upload & verify concurrently
      // (one sha256 per task, deterministic event emission).
      var actual: [String: String] = [:]
      var reusedURLs: [String] = []
      for url in plannedOrder {
        guard let assetID = planned[url]!.reusedAssetID else { continue }
        guard let asset = reusedAssetsByID[assetID] else { continue }
        let newURL = URLResolver.url(for: asset, backend: backend)
        preambleEvents.append(.assetReused(AssetReusedEvent(url: url, assetID: assetID, newURL: newURL)))
        actual[url] = newURL
        reusedURLs.append(url)
      }
      try log.write(preambleEvents)

      var groups: [(sha256: String, urls: [String])] = []
      var groupIndexBySHA: [String: Int] = [:]
      for url in plannedOrder where planned[url]!.reusedAssetID == nil {
        let sha = planned[url]!.sha256
        if let existingIdx = groupIndexBySHA[sha] {
          groups[existingIdx].urls.append(url)
        } else {
          groupIndexBySHA[sha] = groups.count
          groups.append((sha, [url]))
        }
      }

      var pipelinesBySlug: [String: UploadPipeline] = [:]
      for (slug, project) in projects {
        pipelinesBySlug[slug] = UploadPipeline(
          database: database, uploader: uploader, backend: backend, project: migrationProject(project))
      }
      let targetURLSets: [(projectID: Int64?, urls: Set<String>)] = baseParams.targets.map { target in
        (projects[target.project]?.id, Set(target.urls))
      }
      var projectByURL: [String: String] = [:]
      for target in baseParams.targets {
        for url in target.urls where projectByURL[url] == nil {
          projectByURL[url] = target.project
        }
      }

      struct WorkItem: Sendable {
        let index: Int
        let firstURL: String
        let urls: [String]
        let cachePath: String
        let project: Project
        let pipeline: UploadPipeline
        let compressionOptions: CompressionOptions?
        let otherProjectIDs: [Int64]
      }
      enum GroupWorkOutcome: Sendable {
        case notStarted
        case uploadFailed(url: String, error: String, fatal: Bool, status: Int?, urls: [String])
        case reused(assetID: Int64, newURL: String, urls: [String])
        case verifyFailed(assetID: Int64?, newURL: String, reason: String, urls: [String])
        case uploaded(assetID: Int64?, key: String, newURL: String, byteSize: Int64, urls: [String])
      }
      final class StopSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var fatal = false
        var isFatal: Bool { lock.withLock { fatal } }
        func markFatal() { lock.withLock { fatal = true } }
      }

      let workItems: [WorkItem] = groups.enumerated().map { index, group in
        let first = group.urls[0]
        let plan = planned[first]!
        let slug = plan.project ?? projectByURL[first]!
        let project = projects[slug]!
        let pipeline = pipelinesBySlug[slug]!
        let others = Set(
          targetURLSets.compactMap { entry -> Int64? in
            guard let id = entry.projectID, group.urls.contains(where: entry.urls.contains) else {
              return nil
            }
            return id
          }
        ).sorted()
        return WorkItem(
          index: index, firstURL: first, urls: group.urls, cachePath: downloads[first]!.cachePath,
          project: project, pipeline: pipeline,
          compressionOptions: compression.options(for: project).map {
            var options = $0
            options.transparency = transparency
            return options
          }, otherProjectIDs: others)
      }

      var outcomes = [GroupWorkOutcome?](repeating: nil, count: workItems.count)
      var done = 0
      let stopSignal = StopSignal()
      let addedAt = ThreadLocalFormatters.internetISO8601String(from: now)
      let backendID = backend.id

      if !workItems.isEmpty {
        try await withThrowingTaskGroup(of: (Int, GroupWorkOutcome).self) { taskGroup in
          var pending = workItems.makeIterator()
          func startNext() -> Bool {
            guard !cancellation.isCancelled, !stopSignal.isFatal, let item = pending.next() else {
              return false
            }
            taskGroup.addTask {
              if cancellation.isCancelled || stopSignal.isFatal {
                return (item.index, .notStarted)
              }
              let outcome: UploadOutcome
              do {
                outcome = try await item.pipeline.upload(
                  fileURL: URL(fileURLWithPath: item.cachePath), date: now,
                  sourceURL: item.firstURL, compression: item.compressionOptions)
              } catch {
                let (isFatal, status) = uploadFailure(error)
                if isFatal { stopSignal.markFatal() }
                return (
                  item.index,
                  .uploadFailed(
                    url: item.firstURL, error: String(describing: error), fatal: isFatal,
                    status: status, urls: item.urls)
                )
              }

              let assetID = try await database.read { db in
                try Int64.fetchOne(
                  db, sql: "SELECT id FROM asset WHERE backend_id = ? AND sha256 = ?",
                  arguments: [backendID, outcome.sha256])
              }
              if outcome.deduplicated, let assetID {
                return (item.index, .reused(assetID: assetID, newURL: outcome.url, urls: item.urls))
              }
              if let assetID, !item.otherProjectIDs.isEmpty {
                try await database.write { db in
                  for projectID in item.otherProjectIDs {
                    try db.execute(
                      sql: "INSERT OR IGNORE INTO asset_project (asset_id, project_id, added_at) VALUES (?, ?, ?)",
                      arguments: [assetID, projectID, addedAt])
                  }
                }
              }

              let verification = await verifier.verify(outcome.url, expectedSHA256: outcome.sha256)
              guard case .ok = verification else {
                let reason: String
                switch verification {
                case let .unreachable(why): reason = why
                case .mismatch: reason = "serves a different file"
                case .ok: reason = "ok"
                }
                return (
                  item.index,
                  .verifyFailed(assetID: assetID, newURL: outcome.url, reason: reason, urls: item.urls)
                )
              }
              return (
                item.index,
                .uploaded(
                  assetID: assetID, key: outcome.key, newURL: outcome.url,
                  byteSize: outcome.byteSize, urls: item.urls)
              )
            }
            return true
          }

          let concurrency = min(maximumConcurrency, workItems.count)
          for _ in 0..<concurrency where !startNext() { break }
          while let (index, outcome) = try await taskGroup.next() {
            if case .notStarted = outcome { continue }
            outcomes[index] = outcome
            done += 1
            if case .uploaded = outcome {
              progress?(ExternalMigrationProgress(
                phase: .upload, done: done, total: groups.count, host: host(of: workItems[index].firstURL)))
            }
            _ = startNext()
          }
        }
      }

      var uploadedURLs: [String] = []
      var failedURLs: [String] = []
      var newAssetIDs: [Int64] = []
      var stepEvents: [RunEvent] = []
      let fatal = stopSignal.isFatal
      let stopped = !fatal && cancellation.isCancelled

      for index in 0..<workItems.count {
        guard let result = outcomes[index] else { continue }
        switch result {
        case .notStarted:
          break
        case let .uploadFailed(url, error, isFatal, status, urls):
          stepEvents.append(.uploadFailed(UploadFailedEvent(
            url: url, error: error, fatal: isFatal, status: status)))
          failedURLs += urls
        case let .reused(assetID, newURL, urls):
          for url in urls {
            stepEvents.append(.assetReused(AssetReusedEvent(url: url, assetID: assetID, newURL: newURL)))
            actual[url] = newURL
          }
          reusedURLs += urls
        case let .verifyFailed(assetID, newURL, reason, urls):
          if let assetID { newAssetIDs.append(assetID) }
          for url in urls {
            stepEvents.append(.verifyFailed(VerifyFailedEvent(url: url, newURL: newURL, reason: reason)))
          }
          failedURLs += urls
        case let .uploaded(assetID, key, newURL, byteSize, urls):
          if let assetID { newAssetIDs.append(assetID) }
          for url in urls {
            stepEvents.append(.uploadFinished(UploadFinishedEvent(
              url: url, key: key, newURL: newURL, assetID: assetID ?? 0, bytes: byteSize)))
            if key != planned[url]!.key {
              stepEvents.append(.keyChanged(KeyChangedEvent(url: url, plannedKey: planned[url]!.key, key: key)))
            }
            actual[url] = newURL
          }
          uploadedURLs += urls
        }
      }
      try log.write(stepEvents)

      var targetURLByProject: [String: Set<String>] = [:]
      for target in baseParams.targets {
        targetURLByProject[target.project, default: []].formUnion(target.urls)
      }
      let refProject = baseParams.targets.count == 1 ? baseParams.targets[0].project : nil
      var linkCounts: [String: Int] = [:]
      for reference in try await CatalogUsage.externalReferences(project: refProject, in: database).references
      where targetURLByProject[reference.projectSlug]?.contains(reference.rawURL) == true {
        linkCounts[reference.rawURL, default: 0] += 1
      }
      func count(_ urls: [String]) -> ExternalMigrationSummary.Count {
        ExternalMigrationSummary.Count(images: urls.count, links: urls.reduce(0) { $0 + (linkCounts[$1] ?? 0) })
      }
      var migration = baseSummary ?? ExternalMigrationSummary()
      migration.uploaded = count(uploadedURLs)
      migration.reused = count(reusedURLs)
      migration.failed = count(failedURLs)
      migration.newAssetIDs = newAssetIDs
      var summary = RewriteRunSummary()

      if stopped || fatal {
        if stopped {
          try log.write(.migrationStopped(MigrationStoppedEvent(done: done, total: groups.count, phase: "upload")))
          migration.stoppedAfter = done
        }
        summary.migration = migration
        summary.errors = log.errors
        try log.write(.runFinished(summary))
        let state: RunState = stopped ? .cancelled : .failed
        try RunLog.finish(runID, state: state, summary: summary, in: database)
        return ExternalMigrationResult(runID: runID, state: state, summary: summary, events: log.events)
      }

      // Step 4: one rewrite, not cancellable. With every URL as planned the
      // edits must match the preparation's; otherwise only the files'
      // bytes must. A file that differs is skipped, not the whole rewrite:
      // the uploads have happened.
      let samePlan = actual == plannedURLs
      var changedSincePlan = 0
      var skippedEvents: [RunEvent] = []
      var plans = try self.plans(baseParams.targets, newURLs: actual, database: database, git: cachedGit)
      plans = plans.map { plan in
        var kept: [RewriteFilePlan] = []
        for file in plan.files {
          guard file.newContent != nil else {
            kept.append(file)
            continue
          }
          let before = expected["\(plan.project)/\(file.sourceLabel)/\(file.path)"]
          if let before, before.sha256 == file.originalSHA256,
            !samePlan || before.editsDigest == RewriteRuns.editsDigest(file.edits)
          {
            kept.append(file)
          } else {
            changedSincePlan += 1
            skippedEvents.append(.fileSkipped(FileSkippedEvent(
              project: plan.project, source: file.sourceLabel, path: file.path,
              reason: RewriteFileSkipReason.changedSincePlan.rawValue)))
          }
        }
        return RewritePlan(
          project: plan.project, rules: plan.rules, sources: plan.sources, files: kept, targets: plan.targets,
          protocolRelative: plan.protocolRelative, summary: plan.summary)
      }
      try log.write(skippedEvents)
      let written = try RewriteRuns.write(
        plans, allowedSources: allowedSources, backupRoot: backupRoot, runID: runID, git: cachedGit,
        log: &log)
      // Step 5.
      try RewriteRuns.rescan(
        written.rescanned, database: database, commands: commands, runner: runner, log: &log)

      // Step 6.
      summary = RewriteRuns.planSummary(plans)
      written.fill(&summary)
      if changedSincePlan > 0 {
        summary.skippedFiles?[RewriteFileSkipReason.changedSincePlan.rawValue, default: 0] += changedSincePlan
      }
      summary.migration = migration
      summary.errors = log.errors
      try log.write(.runFinished(summary))
      try RunLog.finish(runID, state: .finished, summary: summary, in: database)
      return ExternalMigrationResult(runID: runID, state: .finished, summary: summary, events: log.events)
    } catch {
      RunLog.fail(runID, in: database)
      throw error
    }
  }
}
