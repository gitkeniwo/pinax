import Foundation
import GRDB
import Testing

@testable import CatalogCore
@testable import PinaxUI

/// Every call waits for `open`, then fails: a task is seen while it runs and
/// nothing is reached.
private final class HeldWork: @unchecked Sendable {
  struct Stopped: Error {}
  private let lock = NSLock()
  private var isOpen = false

  func open() { lock.withLock { isOpen = true } }

  func run<T>() async throws -> T {
    while !lock.withLock({ isOpen }) { try? await Task.sleep(for: .milliseconds(5)) }
    throw Stopped()
  }

  func runBlocking<T>() throws -> T {
    while !lock.withLock({ isOpen }) { usleep(5000) }
    throw Stopped()
  }
}

extension HeldWork: DropZoneService {
  func projects() throws -> [Project] { [] }
  func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    PreparedDrop(fileURL: fileURL, projectSlug: projectSlug)
  }
  func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome {
    try await run()
  }
  func moveAsset(
    sha256: String, fromProject: String?, toProject: String?, confirmed: Bool
  ) async throws {}
  func backendInfo(forProjectSlug projectSlug: String?) -> DropZoneBackendInfo? { nil }
}

extension HeldWork: PublicObjectFetching {
  func fetch(_ url: URL) async throws -> (data: Data, mime: String?, contentLength: Int64?) {
    try await run()
  }
}

extension HeldWork: OptimizeOperating {
  func availableBackends() async throws -> [OptimizeBackendOption] {
    [OptimizeBackendOption(id: 1, slug: "r2", kindLabel: "R2")]
  }
  func prefixCompletions(backendID: Int64, prefix: String) async throws
    -> [OptimizePrefixCompletion]
  { [] }
  func measure(
    backendSlug: String, prefix: String, assetIDs: [Int64], options: CompressionOptions,
    sample: Int?, isCancelled: @escaping @Sendable () -> Bool,
    progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
  ) async throws -> OptimizeDryRunResult { try await run() }
  func loadMeasurementDetails(runID: Int64) async throws -> OptimizeMeasurementDetails {
    try await run()
  }
  func planApply(fromRunID: Int64, limit: Int) async throws -> OptimizeApplyPlan {
    try await run()
  }
  func apply(
    fromRunID: Int64, originalsDir: URL, limit: Int,
    isCancelled: @escaping @Sendable () -> Bool,
    progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void,
    onCommitted: @escaping @Sendable (_ event: ObjectCommittedEvent) -> Void
  ) async throws -> OptimizeApplyResult { try await run() }
  func resumePending() async throws -> OptimizeRecoveryReport { try await run() }
}

extension HeldWork: BackupCreating, CatalogRestoring {
  func createBackup(at destination: URL) async throws -> BackupResult { try await run() }
  func isCatalogEmpty() async throws -> Bool { true }
  func prepare(_ file: URL) async throws -> PreparedRestore {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let backup = try CatalogBackups.create(from: database)
    return PreparedRestore(
      preview: RestorePreview(
        fileName: "backup.json", generatedAt: "", counts: CatalogTableCounts(), projectSlugs: [],
        backendSlugs: [], replacing: nil),
      backup: backup)
  }
  func restore(_ prepared: PreparedRestore) async throws -> RestoreOutcome { try await run() }
}

extension HeldWork: ReindexRunning, PicGoGalleryImporting {
  func run(backendSlug: String, dryRun: Bool) async throws -> ReindexResult { try await run() }
  func run(
    source: URL,
    backendSlug: String,
    dryRun: Bool,
    recordRun: Bool,
    onProgress: (@Sendable (PicGoImportProgress) -> Void)?
  ) async throws -> PicGoImportResult {
    try await run()
  }
}

/// Finds one object at once or waits; an import always waits.
private struct HeldImporter: BucketImporting {
  let work: HeldWork
  let finds: Bool

  func find(backendSlug: String) async throws -> UnreferencedObjects {
    guard finds else { return try await work.run() }
    let objects = [S3ObjectSummary(key: "a.png", byteSize: 1)]
    return UnreferencedObjects(
      backend: "r2", objects: objects, candidates: objects, alreadyInCatalog: 0,
      pendingDeletion: [], badKeys: [], referenced: [], cdnSamples: 1)
  }
  func importObjects(
    _ found: UnreferencedObjects, backendSlug: String, cancellation: ExternalsClaimCancellation,
    progress: @escaping @Sendable (ExternalsClaimProgress) -> Void
  ) async throws -> BucketClaimResult { try await work.run() }
}

private struct HeldChecker: MissingObjectsChecking {
  let work: HeldWork
  let finds: Bool

  func check(
    backendSlug: String, progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsReport {
    guard finds else { return try await work.run() }
    return MissingObjectsReport(
      backendSlug: "r2", bucket: "images", checkedCount: 1,
      removable: [
        MissingRemovableRecord(
          kind: .asset(id: 1, state: .active), key: "a.png", sha256: "a", byteSize: 1)
      ], skippedUsed: [], unverified: [])
  }
  func remove(_ records: [MissingRemovableRecord]) async throws -> MissingRemovalResult {
    try await work.run()
  }
}

/// What keeps Pinax from switching: each source while it runs, with its words.
@MainActor
@Suite struct LibraryTaskTests {
  private struct Fixture {
    let database: DatabasePool
    let directory: URL
    let work = HeldWork()

    init() throws { (database, directory) = try makeUITestDatabase() }

    var thumbnails: ThumbnailCache {
      ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbnails"),
        fetcher: { _ in throw URLError(.unsupportedURL) })
    }

    @MainActor func gallery(deletion: DeletionRemote? = nil) -> GalleryModel {
      GalleryModel(
        catalog: ReadOnlyCatalog(database: database),
        deleter: deletion.map { DeletingCatalog(database: database, remote: $0) },
        thumbnails: thumbnails)
    }

    @MainActor func dropZone() -> DropZoneModel {
      DropZoneModel(service: work, thumbnails: thumbnails)
    }

    @MainActor func backends(finds: Bool = false) async throws -> BackendsModel {
      let keychain = MemoryKeychain()
      try keychain.store(
        BackendCredentials(accessKeyID: "id", secretAccessKey: "secret"), for: "backend.r2")
      let model = BackendsModel(
        reader: CatalogBackendsReader(database: database, keychain: keychain),
        setupService: StubBackendSetup(database: database, keychain: keychain),
        reindexer: work, picGoImporter: work,
        bucketImporter: HeldImporter(work: work, finds: finds),
        missingObjectsChecker: HeldChecker(work: work, finds: finds),
        picGoSourceURL: directory.appendingPathComponent("picgo.db"), choosePicGoSource: { _ in nil })
      await model.load()
      return model
    }

    func remove() {
      work.open()
      try? FileManager.default.removeItem(at: directory)
    }
  }

  /// `start` runs until the fixture's work is let go; meanwhile `task` is the
  /// only thing named, and afterwards nothing is.
  private func expect(
    _ task: LibraryTask, _ phrase: String, _ sources: LibraryTaskSources, _ work: HeldWork,
    start: @escaping @MainActor () async -> Void
  ) async {
    #expect(sources.tasks.isEmpty)
    let running = Task { await start() }
    await eventually { !sources.tasks.isEmpty }
    #expect(sources.tasks == [task])
    #expect(task.message == "Pinax is \(phrase). Try again when it's done.")
    work.open()
    await running.value
    await eventually { sources.tasks.isEmpty }
  }

  @Test("Uploads, and images held for review in the Drop Zone")
  func dropZone() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let zone = fixture.dropZone()
    let sources = LibraryTaskSources(dropZone: zone)
    let file = fixture.directory.appendingPathComponent("a.png")
    await expect(.uploading, "uploading images", sources, fixture.work) {
      zone.drop(fileURLs: [file])
    }

    zone.drop(fileURLs: [file], modifiers: .shift)
    #expect(sources.tasks == [.dropZoneReview])
    #expect(
      LibraryTask.dropZoneReview.message
        == "Images are waiting in the Drop Zone. Upload or remove them first.")
    await eventually { zone.reviewCards.allSatisfy(\.phase.isReview) }
    zone.dismiss()
    #expect(sources.tasks == [.dropZoneReview], "hidden, not gone")
    zone.cancelReview()
    #expect(sources.tasks.isEmpty)
  }

  @Test("Downloads")
  func download() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try seedAsset(fixture.database, index: 0, uploadedAt: "2026-08-01T00:00:00Z")
    let gallery = fixture.gallery()
    gallery.downloader = OriginalDownloader(fetcher: fixture.work)
    gallery.downloadFolder = fixture.directory
    await gallery.loadInitialData()
    let row = try #require(gallery.rows.first)
    await expect(
      .downloading, "downloading originals", LibraryTaskSources(gallery: gallery), fixture.work
    ) { await gallery.downloadOriginals(for: .selection([row.id])) }
  }

  @Test("Scans, by the project's name once one is being read, and a command's test run")
  func scan() async throws {
    let synchronizer = GatedSynchronizer()
    let model = UsageSyncModel(synchronizer: synchronizer, chooseSource: { nil })
    let sources = LibraryTaskSources(usageSync: model, projectNames: ["blog": "Blog"])
    #expect(sources.tasks.isEmpty)
    let first = Task { await model.scanNow(projects: ["blog"], presenter: .gallery) }
    await eventually { synchronizer.scans == ["blog"] }
    #expect(sources.tasks == [.scanning(project: "Blog")])
    #expect(sources.tasks.first?.phrase == "scanning “Blog”")
    synchronizer.release()
    await first.value
    let second = Task { await model.scanAutomatically(project: "other", reason: .watch) }
    await eventually { synchronizer.scans.count == 2 }
    #expect(sources.tasks == [.scanning(project: "other")])
    synchronizer.release()
    await second.value
    #expect(sources.tasks.isEmpty)
    #expect(LibraryTask.scanning(project: nil).phrase == "scanning projects")
  }

  @Test("Migrations, and one prepared but not applied")
  func migrations() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let gallery = fixture.gallery()
    let sources = LibraryTaskSources(gallery: gallery)
    gallery.migrationLock.take(.domain)
    #expect(sources.tasks == [.movingDomain])
    #expect(sources.tasks.first?.phrase == "moving links to a new domain")
    gallery.migrationLock.release(.domain)

    gallery.externals.isMigrating = true
    #expect(sources.tasks == [.movingExternalImages])
    #expect(sources.tasks.first?.phrase == "moving external images")
    gallery.externals.isMigrating = false

    gallery.externals.migrationStatus = .ready(runID: 1, links: 2)
    #expect(sources.tasks == [.externalMigrationReady])
    #expect(
      sources.tasks.first?.message
        == "An external image migration is ready. Apply or cancel it first.")
    gallery.externals.migrationStatus = nil

    gallery.externals.isImporting = true
    #expect(sources.tasks == [.importingExternalImages])
    #expect(sources.tasks.first?.phrase == "importing external images")
    gallery.externals.isImporting = false
    #expect(sources.tasks.isEmpty)
  }

  @Test("Optimize, and its recovery at launch")
  func optimize() async throws {
    for recovers in [false, true] {
      let fixture = try Fixture()
      defer { fixture.remove() }
      let defaults = try #require(UserDefaults(suiteName: "pinaxui-tasks-\(UUID().uuidString)"))
      let model = OptimizeModel(operator: fixture.work, defaults: defaults)
      await model.loadBackends()
      await expect(
        recovers ? .recoveringOptimization : .optimizing,
        recovers ? "finishing an interrupted optimization" : "optimizing images",
        LibraryTaskSources(optimize: model), fixture.work
      ) {
        if recovers { await model.runStartupRecovery() } else { await model.measure() }
      }
    }
  }

  @Test("Permanent deletions")
  func deletion() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try seedAsset(fixture.database, index: 0, uploadedAt: "2026-08-01T00:00:00Z")
    let sha256 = try #require(
      try await fixture.database.read { try String.fetchOne($0, sql: "SELECT sha256 FROM asset") })
    try await fixture.database.write {
      try $0.execute(sql: "UPDATE asset SET state = 'archived'")
    }
    let work = fixture.work
    let gallery = fixture.gallery(deletion: { _ in try work.runBlocking() })
    let facts = try await DeletingCatalog(
      database: fixture.database, remote: { _ in throw HeldWork.Stopped() }
    ).facts(for: [sha256])
    let confirmation = try #require(
      DeletionConfirmation.make(facts: facts, currentProject: nil, projectNames: [:]))
    await expect(
      .deleting, "deleting images", LibraryTaskSources(gallery: gallery), fixture.work
    ) { await gallery.confirmDeletion(confirmation) }
  }

  enum BackendWork: CaseIterable, Sendable { case picGo, reindex, missing, find }

  @Test("Work in Settings › Backends", arguments: BackendWork.allCases)
  func backends(_ kind: BackendWork) async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.backends()
    let sources = LibraryTaskSources(backends: model)
    switch kind {
    case .picGo:
      await expect(.importingFromPicGo, "importing from PicGo", sources, fixture.work) {
        await model.runPicGoDryRun()
      }
    case .reindex:
      await expect(.reindexing, "reindexing a bucket", sources, fixture.work) {
        await model.runReindexDryRun()
      }
    case .missing:
      await expect(
        .checkingMissingObjects, "checking for missing objects", sources, fixture.work
      ) { await model.missingObjects.check(backendSlug: "r2") }
    case .find:
      await expect(
        .findingUnreferencedObjects, "looking for unreferenced objects", sources, fixture.work
      ) { await model.unreferenced.find(backendSlug: "r2") }
    }
  }

  @Test("An import or a removal counts until it returns, also after another backend was chosen")
  func leftBehind() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.backends(finds: true)
    let sources = LibraryTaskSources(backends: model)
    await model.unreferenced.find(backendSlug: "r2")
    model.unreferenced.requestImport(bucket: "images")
    let importing = Task { await model.unreferenced.confirmImport(backendSlug: "r2") }
    await eventually { !sources.tasks.isEmpty }
    #expect(sources.tasks == [.importingFromBucket])
    #expect(sources.tasks.first?.phrase == "importing from a bucket")
    model.unreferenced.reset()
    #expect(sources.tasks == [.importingFromBucket])

    await model.missingObjects.check(backendSlug: "r2")
    let removing = Task { await model.missingObjects.removeMissing() }
    await eventually { sources.tasks.count == 2 }
    model.missingObjects.reset()
    #expect(sources.tasks == [.importingFromBucket, .checkingMissingObjects], "in that order")
    fixture.work.open()
    await importing.value
    await removing.value
    #expect(sources.tasks.isEmpty)
  }

  @Test("Backups and restores")
  func backup() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("unused.json")
    for restores in [false, true] {
      let fixture = try Fixture()
      defer { fixture.remove() }
      let model = BackupModel(
        creator: fixture.work, restorer: fixture.work, chooseBackupFile: { file },
        chooseDestination: { _ in file })
      if restores { await model.beginRestore(presenter: .gallery) }
      await expect(
        restores ? .restoringBackup : .savingBackup,
        restores ? "restoring a backup" : "saving a backup", LibraryTaskSources(backup: model),
        fixture.work
      ) { if restores { await model.confirmRestore() } else { await model.create() } }
    }
  }

  @Test("A connection check in the main window and in New Backend")
  func connection() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let backends = try await fixture.backends()
    backends.beginAddition()
    let gallery = fixture.gallery()
    let service = StubBackendSetup(database: fixture.database, keychain: MemoryKeychain())
    let flow = FirstRunModel(setup: BackendSetupModel(service: service), loadPicGoConfig: { nil })
    gallery.firstRun = flow
    for (setup, sources) in [
      (try #require(backends.addition), LibraryTaskSources(backends: backends)),
      (flow.setup, LibraryTaskSources(gallery: gallery)),
    ] {
      #expect(sources.tasks.isEmpty)
      fillSetupForm(setup)
      setup.startCheck()
      #expect(sources.tasks == [.checkingConnection])
      #expect(sources.tasks.first?.phrase == "checking a connection")
      setup.back()
      #expect(sources.tasks.isEmpty)
    }
  }
}
