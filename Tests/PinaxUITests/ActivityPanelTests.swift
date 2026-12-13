import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import Testing

@testable import pinax

/// Model layer of the status bar's activity slot
/// and the activity panel. Runs are written with `RunLog` into a temporary
/// catalog; the panel reads them through `ReadOnlyCatalog`, as the app does.
@MainActor
@Suite(.serialized) struct ActivityPanelTests {
  private func makeModel(_ database: DatabasePool) -> GalleryModel {
    GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: FileManager.default.temporaryDirectory
          .appendingPathComponent("pinaxui-activity-\(UUID().uuidString)"),
        fetcher: { _ in throw URLError(.unsupportedURL) }))
  }

  /// Local noon today: "Today" and "Yesterday" hold whatever the clock says.
  private var noon: Date {
    Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
  }

  private func migrationParams(_ project: String) -> ExternalMigrationParams {
    ExternalMigrationParams(targets: [ExternalMigrationTarget(project: project, urls: [])], backend: "r2")
  }

  // MARK: Slot

  @Test("The slot shows the newest activity, +N for the others running, a result until the next one")
  func slotNewestBadgeAndResult() {
    var clock = Date(timeIntervalSince1970: 1_000_000)
    let center = ActivityCenter(now: { clock })
    center.report(.running("Downloading 1 of 3"), from: .download)
    #expect(center.current?.text == "Downloading 1 of 3")
    #expect(center.badge == nil)

    center.report(.running("Scanning astro… 3 files"), from: .scan)
    #expect(center.current?.text == "Scanning astro… 3 files")
    #expect(center.badge?.text == "+1")
    #expect(center.badge?.help == "Download")

    // Progress on the older one does not take the slot back.
    center.report(.running("Downloading 2 of 3"), from: .download)
    #expect(center.current?.text == "Scanning astro… 3 files")

    // Finished, the newest still holds the slot; the download is still +1.
    center.report(ActivityItem(text: "Scanned astro: 9 references", phase: .finished), from: .scan)
    #expect(center.current?.text == "Scanned astro: 9 references")
    #expect(center.badge?.text == "+1")
    center.report(nil, from: .download)
    #expect(center.badge == nil)

    // Idle: the result with its age, a minute at a time.
    clock += 125
    #expect(center.displayText(now: clock) == "Scanned astro: 9 references · 2 min ago")
    #expect(ActivityCenter.age(since: clock, now: clock + 20) == "just now")
    #expect(ActivityCenter.age(since: clock, now: clock + 3 * 3600) == "3 hr ago")

    // A failure that merely appears does not clear it…
    center.report(ActivityItem(text: "Couldn’t open a.png", phase: .failed), from: .quickLook)
    #expect(center.current?.text == "Couldn’t open a.png")
    center.report(nil, from: .quickLook)
    #expect(center.current?.text == "Scanned astro: 9 references")

    // …the next activity does, even one that ends with no sentence.
    center.report(.running("Uploading a.png…"), from: .upload)
    #expect(center.current?.text == "Uploading a.png…")
    #expect(center.badge == nil, "a result is not counted in +N")
    center.report(nil, from: .upload)
    #expect(center.current == nil)
  }

  @Test("Every state carries its own glyph's button; the gallery's sources feed the slot")
  func statesAndSources() async throws {
    #expect(ActivityItem.running("x", fraction: 0.5, cancel: "Cancel").shownLink == nil)
    #expect(ActivityItem(text: "Migrated 49 links", phase: .finished).shownLink == nil)
    #expect(ActivityItem(text: "Ready to migrate 49 links", phase: .ready).shownLink == .review)
    #expect(ActivityItem(text: "w", phase: .warnings, runID: 3).shownLink == .changedFiles)
    #expect(ActivityItem(text: "w", phase: .warnings).shownLink == nil)
    #expect(ActivityItem(text: "s", phase: .failed, runID: 3).shownLink == .showLog)
    #expect(ActivityItem(text: "s", phase: .failed).shownLink == nil)
    #expect(
      [ActivityLink.review, .changedFiles, .showLog].map(\.title) == ["Review…", "Changed Files", "Show Log"])

    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(database)

    // The app's wiring, not a copy: the gallery's own published state.
    model.uploadProgress = "Uploading a.png…"
    #expect(GalleryStatusBar(model: model).activityText == "Uploading a.png…")
    model.externals.previewActivity = ExternalPreviewActivity(completed: 2, total: 4, host: "i.imgur.com")
    #expect(GalleryStatusBar(model: model).activityText == "Loading previews 2 of 4 · i.imgur.com")
    #expect(model.activity.current?.phase == .running(fraction: 0.5, cancel: "Stop loading"))
    #expect(model.activity.badge?.help == "Upload")

    // The grey ✕ is the page's own stop: nothing in flight, so the batch
    // ends at once and the slot shows its result.
    model.activity.cancelCurrent()
    #expect(model.externals.previewActivity?.isFinished == true)
    #expect(model.activity.current?.phase == .finished)

    model.usageScanActivity = .failed("Couldn’t read astro")
    #expect(model.activity.current?.phase == .failed)
    #expect(model.activity.current?.shownLink == nil, "no run, no Show Log")

    // Show Log opens this window's panel on the run.
    let runID = try RunLog.start(kind: .externalMigrate, dryRun: false, params: migrationParams("astro"), in: database)
    model.activity.report(
      ActivityItem(text: "Stopped at 18 of 47", phase: .failed, runID: runID), from: .migration)
    #expect(!model.isActivityPanelOpen)
    model.activity.perform(.showLog)
    #expect(model.isActivityPanelOpen)
    #expect(model.activityPanel.isOpen)
    #expect(model.activityPanel.selectedRunID == runID)
    model.toggleActivityPanel()
    #expect(!model.activityPanel.isOpen)
    #expect(PinaxCommands.activityPanelTitle(isOpen: false) == "Show Activity Panel")
    #expect(PinaxCommands.activityPanelTitle(isOpen: true) == "Hide Activity Panel")
  }

  // MARK: Run list

  @Test("Runs are named from kind and project and grouped Today, Yesterday, then by date")
  func runNamesAndGroups() throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let noon = noon
    let summary = RewriteRunSummary()
    let domain = RewriteRunParams(
      targets: [],
      domain: DomainMigrationParams(
        backend: "r2", from: "https://a.example", to: "https://b.example", oldDomains: [], keepOldDomains: false))
    let moved = try RunLog.start(
      kind: .domainMigrate, dryRun: false, params: domain, in: database, now: noon - 3 * 86_400)
    try RunLog.finish(moved, state: .finished, summary: summary, in: database, now: noon - 3 * 86_400)
    let rewrite = try RunLog.start(
      kind: .rewrite, dryRun: true,
      params: RewriteRunParams(targets: [RewriteRunTarget(project: "blog", rules: [])]), in: database,
      now: noon - 86_400)
    try RunLog.finish(rewrite, state: .finished, summary: summary, in: database, now: noon - 86_400)
    let cancelled = try RunLog.start(
      kind: .externalMigrate, dryRun: true, params: migrationParams("astro"), in: database, now: noon - 600)
    try RunLog.finish(cancelled, state: .cancelled, summary: summary, in: database, now: noon - 600)
    let live = try RunLog.start(
      kind: .externalMigrate, dryRun: false, params: migrationParams("astro"), in: database, now: noon - 60)

    let runs = try RunLog.listedRuns(in: database, processExists: { _ in false })
    let groups = ActivityPanelModel.groups(runs, now: noon)
    #expect(groups.map(\.title) == ["Today", "Yesterday", ActivityPanelModel.format(noon - 3 * 86_400, "d MMM")])
    #expect(
      groups.flatMap(\.rows).map(\.name)
        == ["Migrate astro", "Migrate astro Cancelled", "Rewrite blog Preview", "Domain move r2"])
    // No dash and no dot separator; the action word apart from the subject.
    #expect(groups.flatMap(\.rows).map(\.name).allSatisfy { !$0.contains("—") && !$0.contains("·") })
    #expect(groups[0].rows[1].action == "Migrate")
    #expect(groups[0].rows[1].subject == "astro")
    #expect(groups[0].rows[1].isCancelled == true)
    #expect(groups[1].rows[0].isPreview == true)
    #expect(groups.first?.rows.first?.time == "11:59")
    // A run whose process is gone reads as interrupted, without writing:
    // the table still says running.
    #expect(runs.first?.state == .interrupted)
    #expect(try RunLog.run(live, in: database, processExists: { _ in true })?.state == .running)
  }

  // MARK: Log

  @Test("Warnings only, Filter, and Raw word for word as `runs show --format jsonl`")
  func logFiltersAndRaw() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runID = try RunLog.start(
      kind: .rewrite, dryRun: false,
      params: RewriteRunParams(targets: [RewriteRunTarget(project: "blog", rules: [])]), in: database)
    try RunLog.append(.runStarted(RewriteRunParams(targets: [])), to: runID, in: database)
    try RunLog.append(
      .fileSkipped(FileSkippedEvent(project: "blog", source: "site", path: "a.md", reason: "changed_since_plan")),
      to: runID, in: database)
    try RunLog.append(.rescanFinished(RescanFinishedEvent(project: "blog", refs: 3, files: 2)), to: runID, in: database)
    try RunLog.finish(runID, state: .finished, summary: RewriteRunSummary(written: 1), in: database)

    let panel = ActivityPanelModel(reader: ReadOnlyCatalog(database: database))
    var copied: [String] = []
    panel.copy = { copied.append($0) }
    await panel.refresh()
    #expect(panel.selectedRunID == runID, "the newest run is selected")
    #expect(panel.events.count == 3)

    panel.logView = .raw
    let jsonl = try #require(try Pinax.parseAsRoot(["runs", "show", String(runID), "--format", "jsonl"]) as? RunsShowCommand)
      .perform(in: database).stdout
    #expect(panel.logText == jsonl)
    panel.copyLog()
    #expect(copied == [jsonl])

    panel.logView = .events
    panel.warningsOnly = true
    #expect(panel.visibleEvents.map(\.event.type) == ["file_skipped"])
    #expect(panel.logText == "Skipped a.md — changed since the preview")
    panel.warningsOnly = false
    panel.filter = "rescanned"
    #expect(panel.visibleEvents.map(\.event.type) == ["rescan_finished"])
    panel.logView = .raw
    panel.filter = "file_skipped"
    #expect(panel.rawLines.count == 1)
    #expect(panel.rawLines.first?.contains("\"a.md\"") == true)
  }

  @Test("The header's counts and the changed files come from the run's summary")
  func talliesAndChangedFiles() async throws {
    var migration = ExternalMigrationSummary()
    migration.uploaded = .init(images: 47, links: 47)
    migration.reused = .init(images: 2, links: 2)
    migration.skipped = .init(images: 1, links: 1)
    var migrated = RewriteRunSummary(files: 21, written: 21)
    migrated.migration = migration
    #expect(
      ActivityPanelModel.tallies(kind: .externalMigrate, summary: migrated)
        == [.init(kind: .uploaded, count: 47), .init(kind: .reused, count: 2),
          .init(kind: .skipped, count: 1), .init(kind: .filesChanged, count: 21)])
    let rewritten = RewriteRunSummary(
      files: 4, written: 3, skippedFiles: ["changed_since_plan": 1], failed: 0)
    #expect(
      ActivityPanelModel.tallies(kind: .rewrite, summary: rewritten)
        == [.init(kind: .filesChanged, count: 3), .init(kind: .skipped, count: 1)],
      "zero tallies are hidden")

    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    var changed = rewritten
    changed.changedFilesByRepo = ["/repo": ["b.md", "a.md"], RewriteRunSummary.notInGitKey: ["x.md"]]
    let runID = try RunLog.start(kind: .rewrite, dryRun: false, params: RewriteRunParams(targets: []), in: database)
    try RunLog.finish(runID, state: .finished, summary: changed, in: database)
    let panel = ActivityPanelModel(reader: ReadOnlyCatalog(database: database))
    var revealed: [URL] = []
    panel.reveal = { revealed = $0 }
    await panel.refresh()
    #expect(panel.tallies.first == .init(kind: .filesChanged, count: 3))
    #expect(panel.groups.first?.rows.first?.hasWarnings == true, "a skipped file is the orange !")
    #expect(panel.changedFiles.map(\.root) == ["/repo", nil])
    panel.revealChangedFiles()
    #expect(revealed.map(\.path) == ["/repo/a.md", "/repo/b.md"])
  }

  // MARK: Polling

  final class CountingReader: RunLogReading, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.withLock { _calls } }

    func runs(limit: Int) async throws -> [RunRecord] {
      lock.withLock { _calls += 1 }
      return []
    }

    func runEvents(of runID: Int64, after seq: Int) async throws -> [RunEventRecord] { [] }
  }

  private func wait(_ seconds: Double) async {
    try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
  }

  @Test("The panel polls only while it is open")
  func pollsOnlyWhileOpen() async throws {
    let reader = CountingReader()
    let panel = ActivityPanelModel(reader: reader, pollInterval: .milliseconds(10))
    await wait(0.1)
    #expect(reader.calls == 0)

    panel.setOpen(true)
    let deadline = Date().addingTimeInterval(5)
    while reader.calls < 3, Date() < deadline { await wait(0.01) }
    #expect(reader.calls >= 3)

    panel.setOpen(false)
    await wait(0.05)
    let settled = reader.calls
    await wait(0.15)
    #expect(reader.calls == settled)

    // The window's switch is what opens and closes it.
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(database)
    #expect(!model.activityPanel.isOpen)
    model.toggleActivityPanel()
    #expect(model.activityPanel.isOpen)
    model.toggleActivityPanel()
    #expect(!model.activityPanel.isOpen)
  }

  @Test("Polling pauses when setVisible(false) is called and resumes on setVisible(true) while open")
  func pollingPausesWhenHiddenAndResumesWhenVisible() async {
    let reader = CountingReader()
    let panel = ActivityPanelModel(reader: reader, pollInterval: .milliseconds(10))

    panel.setOpen(true)
    let startDeadline = Date().addingTimeInterval(15)
    while reader.calls < 3, Date() < startDeadline { await wait(0.01) }
    #expect(reader.calls >= 3)

    // Hiding pauses polling without altering isOpen.
    panel.setVisible(false)
    #expect(panel.isOpen)
    #expect(!panel.isVisible)
    await wait(0.05)
    let pausedCalls = reader.calls
    await wait(0.15)
    #expect(reader.calls == pausedCalls)

    // Reappearing while isOpen == true resumes polling.
    panel.setVisible(true)
    #expect(panel.isVisible)
    let resumeDeadline = Date().addingTimeInterval(15)
    while reader.calls < pausedCalls + 3, Date() < resumeDeadline { await wait(0.01) }
    #expect(reader.calls >= pausedCalls + 3)

    // Hiding while closed, then reopening while hidden must not poll until visible.
    panel.setOpen(false)
    panel.setVisible(false)
    await wait(0.05)
    let closedCalls = reader.calls
    panel.setOpen(true)
    await wait(0.15)
    #expect(reader.calls == closedCalls)

    // Showing when closed must not poll.
    panel.setOpen(false)
    await wait(0.05)
    let stillClosedCalls = reader.calls
    panel.setVisible(true)
    await wait(0.15)
    #expect(reader.calls == stillClosedCalls)
  }

  // MARK: Run List Filter

  @Test("Run list filter labels, tooltips, and filtered empty-state copy")
  func runListFilterLabelsAndEmptyCopy() {
    #expect(ActivityPanelModel.runFilterLabel(category: nil, warningsOnly: false, showPreviews: true) == nil)
    #expect(ActivityPanelModel.runFilterLabel(category: .library, warningsOnly: false, showPreviews: true) == "Library")
    #expect(
      ActivityPanelModel.runFilterLabel(category: .maintenance, warningsOnly: true, showPreviews: true)
        == "Maintenance +1")
    #expect(
      ActivityPanelModel.runFilterLabel(category: .library, warningsOnly: true, showPreviews: false) == "Library +2")
    #expect(
      ActivityPanelModel.runFilterLabel(category: nil, warningsOnly: true, showPreviews: true) == "Warnings Only")
    #expect(
      ActivityPanelModel.runFilterLabel(category: nil, warningsOnly: false, showPreviews: false) == "No Previews")
    #expect(
      ActivityPanelModel.runFilterLabel(category: nil, warningsOnly: true, showPreviews: false) == "2 Filters")

    #expect(ActivityPanelModel.runFilterHelp(category: nil, warningsOnly: false, showPreviews: true) == "Filter Runs")
    #expect(
      ActivityPanelModel.runFilterHelp(category: .maintenance, warningsOnly: true, showPreviews: false)
        == "Maintenance, Warnings & Errors Only, Hide Previews")

    #expect(
      ActivityPanelModel.emptyFilteredRunsMessage(category: .library, warningsOnly: true, showPreviews: true)
        == "No Library runs with warnings or errors.")
    #expect(
      ActivityPanelModel.emptyFilteredRunsMessage(category: .maintenance, warningsOnly: false, showPreviews: true)
        == "No Maintenance runs.")
    #expect(
      ActivityPanelModel.emptyFilteredRunsMessage(category: nil, warningsOnly: false, showPreviews: false)
        == "No runs besides previews.")
  }

  @Test("Run list filter pushes SQL query, distinguishes empty vs no-match, and restores filtered-out selection")
  func runListFilterQueryAndSelectionRestore() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let base = noon

    let previewID = try RunLog.start(
      kind: .externalMigrate, dryRun: true, params: migrationParams("astro"), in: database, now: base - 300)
    try RunLog.finish(previewID, state: .finished, summary: RewriteRunSummary(), in: database, now: base - 300)

    let scanID = try RunLog.start(
      kind: .scan, dryRun: false, params: ActivityRunParams(subject: "astro"), in: database, now: base - 200)
    try RunLog.append(
      .scanWarning(ScanWarningEvent(source: "astro", message: "skipped binary")), to: scanID, in: database,
      now: base - 190)
    try RunLog.finish(
      scanID, state: .finished, summary: ScanRunSummary(files: 10, refs: 20, warnings: 1), in: database,
      now: base - 180)

    let deleteID = try RunLog.start(
      kind: .delete, dryRun: false, params: ActivityRunParams(subject: "r2", subtitle: "image-hosting"),
      in: database, now: base - 100)
    try RunLog.finish(deleteID, state: .finished, summary: DeleteRunSummary(deleted: 2, removed: 2), in: database,
      now: base - 90)

    let panel = ActivityPanelModel(reader: ReadOnlyCatalog(database: database), now: { base })
    await panel.refresh()
    #expect(panel.runs.count == 3)
    #expect(panel.hasAnyRuns)
    #expect(panel.selectedRunID == deleteID)
    #expect(panel.selectedRun?.id == deleteID)

    // Hide previews.
    panel.showPreviews = false
    await panel.refresh()
    #expect(panel.runs.map(\.id) == [deleteID, scanID])
    #expect(panel.activeRunQuery.includePreviews == false)

    // Filter to Maintenance: selected Library run (deleteID) is filtered out -> selectedRun == nil.
    panel.showPreviews = true
    panel.runCategory = .maintenance
    await panel.refresh()
    #expect(panel.runs.map(\.id) == [scanID])
    #expect(panel.selectedRun == nil, "filtered-out selection shows No Run Selected")
    #expect(panel.selectedRunID == deleteID, "remembered until filters clear")

    // Filter to Library + Warnings Only: 0 matching runs, but hasAnyRuns stays true.
    panel.runCategory = .library
    panel.runWarningsOnly = true
    await panel.refresh()
    #expect(panel.runs.isEmpty)
    #expect(panel.hasAnyRuns)
    #expect(panel.selectedRun == nil)

    // Clear filters: original selection is restored!
    panel.clearRunFilters()
    await panel.refresh()
    #expect(panel.runs.count == 3)
    #expect(panel.selectedRun?.id == deleteID)
  }

  // MARK: New Run Types, Tallies, Daily Uploads & Sections

  @Test("New run tallies hide zeros and format daily uploads, missing, delete, and scan")
  func newRunTalliesAndDailyUploadFormatting() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cal = Calendar.current
    let t1 = cal.date(bySettingHour: 9, minute: 12, second: 4, of: noon)!
    let t2 = cal.date(bySettingHour: 11, minute: 40, second: 9, of: noon)!

    let (dailyID, _) = try RunLog.appendDailyUpload(
      backend: "r2",
      event: .assetUploaded(AssetUploadedEvent(filename: "IMG_4402.heic", key: "k1", bytes: 312_000, originalBytes: 1_400_000)),
      in: database, now: t1, calendar: cal)
    _ = try RunLog.appendDailyUpload(
      backend: "r2",
      event: .assetUploadFailed(AssetUploadFailedEvent(filename: "IMG_4410.jpg", reason: "not uploaded (HTTP 403)")),
      in: database, now: t2, calendar: cal)

    let missingID = try RunLog.start(
      kind: .missing, dryRun: false, params: ActivityRunParams(subject: "r2", subtitle: "image-hosting"),
      in: database, now: t1 - 600)
    try RunLog.append(.activityStarted(ActivityStartedEvent(detail: "80 records in image-hosting")), to: missingID, in: database, now: t1 - 600)
    try RunLog.append(.missingFound(MissingFoundEvent(key: "a.jpg", statusDetail: "Archived (404)")), to: missingID, in: database, now: t1 - 590)
    try RunLog.append(.missingUnverified(MissingUnverifiedEvent(key: "b.jpg", error: "403 Forbidden")), to: missingID, in: database, now: t1 - 580)
    try RunLog.append(.activityFinished(ActivityFinishedEvent(detail: "1 missing, 1 unverified", hasIssues: true)), to: missingID, in: database, now: t1 - 570)
    try RunLog.finish(
      missingID, state: .finished,
      summary: MissingRunSummary(checked: 80, missing: 1, inUse: 0, unverified: 1),
      in: database, now: t1 - 570)

    let deleteID = try RunLog.start(
      kind: .delete, dryRun: false, params: ActivityRunParams(subject: "r2", subtitle: "image-hosting"),
      in: database, now: t1 - 1200)
    try RunLog.append(.activityStarted(ActivityStartedEvent(detail: "2 assets")), to: deleteID, in: database, now: t1 - 1200)
    try RunLog.append(.objectDeleted(ObjectDeletedEvent(key: "a.jpg", bytes: 372_000)), to: deleteID, in: database, now: t1 - 1190)
    try RunLog.append(.recordRemoved(RecordRemovedEvent(key: "a.jpg")), to: deleteID, in: database, now: t1 - 1180)
    try RunLog.finish(deleteID, state: .finished, summary: DeleteRunSummary(deleted: 1, removed: 1, failed: 0), in: database, now: t1 - 1170)

    let scanID = try RunLog.start(
      kind: .scan, dryRun: false, params: ActivityRunParams(subject: "astro"),
      in: database, now: t1 - 1800)
    try RunLog.finish(scanID, state: .finished, summary: ScanRunSummary(files: 12, refs: 45, warnings: 0, errors: 0), in: database, now: t1 - 1790)

    let runs = try RunLog.listedRuns(in: database)
    let dailyRun = try #require(runs.first { $0.id == dailyID })
    let missingRun = try #require(runs.first { $0.id == missingID })
    let deleteRun = try #require(runs.first { $0.id == deleteID })
    let scanRun = try #require(runs.first { $0.id == scanID })

    // Daily upload row & header.
    let groups = ActivityPanelModel.groups([dailyRun], now: noon, calendar: cal)
    let dailyRow = try #require(groups.first?.rows.first)
    #expect(dailyRow.action == "Uploads")
    #expect(dailyRow.subject == "r2")
    #expect(dailyRow.countBadge == 2)
    #expect(dailyRow.time == "11:40")
    #expect(dailyRow.hasWarnings == true)

    let dailyHeader = ActivityPanelModel.headerTitle(of: dailyRun, now: noon, calendar: cal)
    #expect(dailyHeader == ActivityHeaderTitle(action: "Uploads", subject: "r2", subtitle: "Today 09:12–11:40"))

    // Tallies hide zeros across all new run kinds.
    #expect(
      ActivityPanelModel.tallies(of: dailyRun)
        == [.init(kind: .uploaded, count: 1), .init(kind: .failed, count: 1)])
    #expect(
      ActivityPanelModel.tallies(of: missingRun)
        == [.init(kind: .checked, count: 80), .init(kind: .missing, count: 1), .init(kind: .unverified, count: 1)])
    #expect(
      ActivityPanelModel.tallies(of: deleteRun)
        == [.init(kind: .deleted, count: 1)])
    #expect(
      ActivityPanelModel.tallies(of: scanRun)
        == [.init(kind: .files, count: 12), .init(kind: .refs, count: 45)])

    // Sections: daily upload has no headings; missing & delete have their sections.
    let dailyEvents = try RunLog.events(of: dailyID, in: database)
    #expect(ActivityPanelModel.sections(dailyEvents, kind: .uploadDaily, dryRun: false).map(\.title) == [nil])

    let missingEvents = try RunLog.events(of: missingID, in: database)
    #expect(
      ActivityPanelModel.sections(missingEvents, kind: .missing, dryRun: false).map(\.title)
        == ["Checked", "Missing from bucket", "Could not verify"])

    let deleteEvents = try RunLog.events(of: deleteID, in: database)
    #expect(
      ActivityPanelModel.sections(deleteEvents, kind: .delete, dryRun: false).map(\.title)
        == ["Deleted from bucket", "Removed from library"])
  }

  // MARK: Contiguous Selection & Log Filter Clear

  @Test("Contiguous selected log rows merge corners; Clear Filter resets text and warnings")
  func contiguousSelectionAndClearLogFilter() {
    let seqs = [1, 2, 3, 4, 5, 6]
    let selected: Set<Int> = [1, 2, 3, 5]
    #expect(ActivityPanelModel.selectionCorners(at: 0, in: seqs, selected: selected) == SelectionCorners(top: 5, bottom: 0))
    #expect(ActivityPanelModel.selectionCorners(at: 1, in: seqs, selected: selected) == SelectionCorners(top: 0, bottom: 0))
    #expect(ActivityPanelModel.selectionCorners(at: 2, in: seqs, selected: selected) == SelectionCorners(top: 0, bottom: 5))
    #expect(ActivityPanelModel.selectionCorners(at: 3, in: seqs, selected: selected) == SelectionCorners(top: 0, bottom: 0))
    #expect(ActivityPanelModel.selectionCorners(at: 4, in: seqs, selected: selected) == SelectionCorners(top: 5, bottom: 5))

    let panel = ActivityPanelModel(reader: nil)
    panel.filter = "missing"
    panel.warningsOnly = true
    #expect(panel.hasActiveLogFilter)
    panel.clearLogFilter()
    #expect(!panel.hasActiveLogFilter)
    #expect(panel.filter.isEmpty)
    #expect(!panel.warningsOnly)
  }

  // MARK: Export

  @Test("Export filename generation and full-run export ignoring active log filters")
  func exportFilenameAndFullRunExport() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = utcCalendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 10, minute: 30))!

    let (uploadsID, _) = try RunLog.appendDailyUpload(
      backend: "r2",
      event: .assetUploaded(AssetUploadedEvent(filename: "a.heic", key: "k1", bytes: 1000)),
      in: database, now: date, calendar: utcCalendar)
    _ = try RunLog.appendDailyUpload(
      backend: "r2",
      event: .assetUploadFailed(AssetUploadFailedEvent(filename: "b.jpg", reason: "HTTP 403")),
      in: database, now: date + 60, calendar: utcCalendar)

    let doctorID = try RunLog.start(kind: .doctor, dryRun: false, params: ActivityRunParams(), in: database, now: date - 60)
    try RunLog.finish(doctorID, state: .finished, summary: MaintenanceRunSummary(ok: 3), in: database, now: date - 50)

    let panel = ActivityPanelModel(reader: ReadOnlyCatalog(database: database))
    await panel.refresh()

    let uploadsRun = try #require(panel.runs.first { $0.id == uploadsID })
    let doctorRun = try #require(panel.runs.first { $0.id == doctorID })
    let utc = TimeZone(secondsFromGMT: 0)!

    #expect(ActivityPanelModel.exportFilename(for: uploadsRun, format: .text, timeZone: utc) == "pinax-uploads-r2-2026-11-29.log")
    #expect(ActivityPanelModel.exportFilename(for: uploadsRun, format: .jsonl, timeZone: utc) == "pinax-uploads-r2-2026-11-29.jsonl")
    #expect(ActivityPanelModel.exportFilename(for: doctorRun, format: .text, timeZone: utc) == "pinax-doctor-2026-11-29.log")

    // Active log filters must NOT restrict exported events.
    panel.selectedRunID = uploadsID
    await panel.refresh()
    panel.filter = "nonexistent-filter"
    panel.warningsOnly = true
    #expect(panel.visibleEvents.isEmpty)

    var captured: [ActivityExportRequest] = []
    panel.exportHandler = { request in
      captured.append(request)
      return .jsonl
    }
    await panel.exportLog(format: .text)
    let firstReq = try #require(captured.last)
    #expect(firstReq.initialFormat == .text)
    #expect(firstReq.events.count == 2, "full run exported despite active log filter")
    #expect(firstReq.renderedContent(for: .text, timeZone: utc).contains("Uploaded a.heic"))
    #expect(firstReq.renderedContent(for: .text, timeZone: utc).contains("Failed b.jpg"))
    #expect(panel.lastExportFormat == .jsonl, "remembers format chosen in save panel")

    // Context-menu Export Log… (format: nil) defaults to lastExportFormat (.jsonl).
    await panel.exportLog(ofRun: uploadsID)
    #expect(captured.last?.initialFormat == .jsonl)
    #expect(captured.last?.suggestedFilename.hasSuffix(".jsonl") == true)
  }
}
