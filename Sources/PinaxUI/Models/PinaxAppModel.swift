import AppKit
import CatalogCore
import Combine
import Foundation
import GRDB

/// One row of the menu bar's "Recent Uploads" section: the newest assets in
/// the catalog, copied to the clipboard on click.
public struct RecentUpload: Identifiable, Hashable, Sendable {
  public let id: Int64
  public let filename: String
  public let url: String
  /// The thumbnail cache's key for the panel's grid.
  public let sha256: String

  public init(id: Int64, filename: String, url: String, sha256: String = "") {
    self.id = id
    self.filename = filename
    self.url = url
    self.sha256 = sha256
  }

  /// How many uploads the menu bar panel's RECENT grid shows (4 × 2).
  public static let limit = 8

  /// The newest `CatalogAssetItem`s become grid cells; filename falls
  /// back to the key when no original filename was recorded.
  public static func make(from items: [CatalogAssetItem]) -> [RecentUpload] {
    items.prefix(limit).map { item in
      RecentUpload(
        id: item.asset.id ?? 0,
        filename: item.asset.originalFilename
          ?? (item.asset.key as NSString).lastPathComponent,
        url: item.url,
        sha256: item.asset.sha256
      )
    }
  }
}

/// The app shell's model: owns the one `DatabasePool`, the thumbnail cache
/// shared by the gallery and the drop zone, and the drop zone itself. The
/// gallery is published once the catalog has opened.
@MainActor
public final class PinaxAppModel: ObservableObject {
  @Published public private(set) var gallery: GalleryModel? {
    didSet { menuBarStateChanged.send() }
  }
  @Published public private(set) var dropZone: DropZoneController? {
    didSet {
      dropZoneControllerChanged.send()
      menuBarStateChanged.send()
    }
  }
  /// The compress drop zone; there once the catalog has opened, whether or
  /// not its switch is on.
  @Published public private(set) var compressZone: CompressZoneController?
  /// The one drag monitor both zones share.
  let dragHub = DragHub()
  /// Clears out compress backups past their keeping time.
  private(set) var backupPruner: LocalBackupPruner?
  /// The Compress History window, behind Window ▸ Compress History, the
  /// menu bar, the batch window, Settings ▸ Compress and Activity.
  public let compressHistory = CompressHistoryWindow()
  /// Settings ▸ Compress ▸ Show History…; nil until the library opens.
  @Published public private(set) var onShowCompressHistory: (() -> Void)?
  /// The Projects settings pane's model. Absent until the catalog opens
  /// (and forever if it failed to) — the pane says so instead of guessing.
  @Published public private(set) var projectSettings: ProjectSettingsModel?
  @Published public private(set) var maintenance: MaintenanceModel?
  @Published public private(set) var optimize: OptimizeModel?
  @Published public private(set) var backup: BackupModel?
  /// Compress Images windows (menu bar ▸ Compress Images…, ⇧⌘K).
  public let batchCompress = BatchCompressWindows()
  /// The batch the compress zone handed over last, and its files.
  private var zoneBatch: (model: BatchCompressModel, images: [DroppedImage])?
  private var zoneBatchWatch: AnyCancellable?
  @Published public private(set) var usageSync: UsageSyncModel?
  @Published public private(set) var backends: BackendsModel?
  /// Whether there is a backend, mirrored from the backends list for the
  /// menu bar, the drop zone and the main window.
  @Published public private(set) var backendPresence: BackendPresence = .unknown {
    didSet {
      if oldValue != backendPresence { menuBarStateChanged.send() }
    }
  }
  /// Opens or brings back the main window; its own view sets it.
  public var openGalleryWindow: (() -> Void)?
  /// Opens or brings back Settings; the main window's and the menu bar's
  /// views set it (the panel is outside every scene).
  public var openSettingsWindow: (() -> Void)?
  @Published public private(set) var linkHealth: PublicLinkHealthStore?
  @Published public internal(set) var openState: LibraryOpenState = .opening
  @Published public private(set) var recentUploads: [RecentUpload] = [] {
    didSet {
      if oldValue != recentUploads { menuBarStateChanged.send() }
    }
  }
  /// The menu bar's statistics card and Library page: the
  /// current project's numbers, read wherever `recentUploads` is.
  @Published public private(set) var menuBarStats: CatalogStats? {
    didSet {
      if oldValue != menuBarStats { menuBarStateChanged.send() }
    }
  }
  /// Settings ▸ Devices. It outlives the page, as a sync does.
  public let devices: DevicesModel
  /// The Settings window's page; Add Source… and Open Project Settings…
  /// on the reports turn it to Projects.
  @Published public var settingsTab: SettingsTab = .general
  /// Which zone Settings ▸ Drop Zone's preview shows when it opens: the
  /// zone whose Settings button opened it.
  @Published var dropZoneSettingsZone: DropZonePreviewZone = .upload
  /// The catalog's projects, for the Project menu;
  /// mirrored from the drop zone's list, which the same menu writes into.
  @Published public private(set) var projects: [Project] = [] {
    didSet { menuBarStateChanged.send() }
  }
  /// The projects with sources — what the Project menu's Scan Now can scan.
  @Published public private(set) var sourcedProjects: Set<String> = [] {
    didSet {
      if oldValue != sourcedProjects { menuBarStateChanged.send() }
    }
  }
  /// Whether the catalog is empty, mirrored from the
  /// backup model so File ▸ Import / Export re-evaluate.
  @Published public private(set) var isCatalogEmpty: Bool?
  /// The folder watcher and the schedule, from the moment the catalog opens.
  private(set) var autoScan: AutoScanEngine?
  /// How many times a restore has reloaded the catalog's readers.
  public private(set) var catalogRestoreReloads = 0

  /// Machine-local preferences. Views that bind to a preference observe
  /// the store directly; this model only wires its side effects.
  public let preferences: PreferencesStore
  /// The library this app works on, for the list and the preferences that go
  /// with it.
  public internal(set) var library: LibrarySession?
  /// This Mac's list as last read, Default first.
  @Published public internal(set) var listedLibraries: [ListedLibrary] = [] {
    didSet {
      if oldValue != listedLibraries { menuBarStateChanged.send() }
    }
  }
  /// The ones whose file was not there when Settings last looked.
  @Published var missingLibraries: Set<Library.ID> = []
  @Published var libraryCounts: LibraryCounts?
  /// The catalog this process has open, from the moment it does.
  var openFile: OpenCatalogFile?
  private var openPath: String?
  var openingTask: Task<Void, Never>?
  /// From a switch's first check to its refusal, or to the end of the process.
  var isSwitching = false
  /// The new process has been asked for.
  var isRelaunching = false
  /// An alert or a panel about libraries is up, or what it led to is running.
  var isPresentingLibraries = false
  let libraryPresenter: any LibraryPresenting
  let libraryChecks: LibraryChecks
  let relauncher: any AppRelaunching
  let previousInstance: PreviousInstance?
  /// What the menu bar icon shows besides the chosen
  /// image — upload progress, unseen failures, the ✓ after a copy.
  public let menuBarActivity = MenuBarActivity()

  private let defaults: UserDefaults
  private let libraryDefaults: LibraryDefaults
  /// Injected so tests can hand over a seeded temporary database. Without it
  /// the library is checked, then opened.
  let databaseOpener: (() throws -> DatabasePool)?
  /// Scan Now's synchronizer and the Sources table's folder chooser are
  /// injected so tests record the scan and never open a panel.
  private let usageSynchronizer: ((DatabasePool) -> UsageSyncing)?
  /// Which commands this Mac allows, and what runs them: shared by every
  /// scan the app starts, an apply's rescans included.
  let commandApprovals: CommandApprovalStore
  private let commandRunner: CommandSourceRunning
  private let scanClock: ScanClock
  private let wakeNotifications: NotificationCenter
  private let chooseSourceFolder: @MainActor (String?) -> URL?
  private let chooseRunFolder: @MainActor (String?) -> URL?
  /// The backup panels and the credential lookup behind a restore's
  /// follow-ups: injected so tests open no panel and read no
  /// Keychain.
  private let chooseBackupFile: @MainActor () -> URL?
  private let chooseBackupSave: @MainActor (String) -> BackupSaveChoice?
  private let credentialExists: @Sendable (String) throws -> Bool
  /// How Delete Permanently reaches a bucket — the
  /// Keychain and `S3ObjectDeleter`; tests pass a stub on a `.invalid` host.
  private let deletionRemote: DeletionRemote
  /// Where backends' keys are kept, what the backend form uses and PicGo's config:
  /// injected so that tests reach none of the real ones.
  private let keychain: any CredentialStorage
  private let backendSetup: ((DatabasePool) -> any BackendSetupServing)?
  private let loadPicGoConfig: @Sendable () -> PicGoS3Config?
  private let picGoImporter: ((DatabasePool) -> any PicGoGalleryImporting)?
  private let picGoGallerySource: URL
  private let picGoGalleryExists: @Sendable (URL) -> Bool
  private let choosePicGoGallery: @MainActor (URL) -> URL?
  private let menuBarStateChanged = ChangeEvent()
  private let dropZoneControllerChanged = ChangeEvent()
  private var backupCancellable: AnyCancellable?
  private var preferencesCancellable: AnyCancellable?
  private var projectCancellables: Set<AnyCancellable> = []
  private var lifecycleCancellables: Set<AnyCancellable> = []
  private var menuBarDataDirty = true
  /// Rebuilt with each catalog the models are loaded over.
  private var catalogChanges: CatalogChangeWatcher?
  private var activationCancellable: AnyCancellable?
  private var catalogPolling: Task<Void, Never>?
  private var lastMenuBarRecentStamp: String?
  private var lastMenuBarStatsStamp: String?
  private var lastMenuBarStatsSlug: String?
  private var lastMenuBarBackendStamp: String?
  private(set) var dropZoneBehaviourSyncCount = 0
  private(set) var menuBarStatsLoadCount = 0

  func observeMenuBarState(_ handler: @escaping @MainActor () -> Void) -> AnyCancellable {
    menuBarStateChanged.observe(handler)
  }

  func observeDropZoneController(_ handler: @escaping @MainActor () -> Void) -> AnyCancellable {
    dropZoneControllerChanged.observe(handler)
  }

  /// Puts the chosen Dock icon on the tile from
  /// launch on, whichever window opens first — installed by `init`, which
  /// the app runs before any scene exists.
  public private(set) var dockIconApplier: DockIconApplier?
  /// Returns the closed windows' freed heap pages once the app is menu-bar-only.
  private let heapRelief = HeapRelief()

  /// - Parameter dockIcon: builds the Dock icon applier. The default sets
  ///   the real tile and follows the system; tests pass their own setter.
  /// - Parameter library: the library to open, or that `databaseOpener`
  ///   opens. Without one nothing is listed and all preferences are under the
  ///   plain keys.
  /// - Parameter previousInstance: the process to wait for before opening.
  /// - Parameter credentialExists: asks `keychain` by default, as does
  ///   `deletionRemote`.
  /// - Parameter syncTool: publishes the library for the iPhone. Without one
  ///   Settings ▸ Devices finds no tool, so no test runs the user's.
  public init(
    dockIcon: @MainActor (PreferencesStore) -> DockIconApplier = DockIconApplier.system,
    defaults: UserDefaults = .standard,
    library: LibrarySession? = nil,
    databaseOpener: (() throws -> DatabasePool)? = nil,
    libraryChecks: LibraryChecks = LibraryChecks(),
    relauncher: any AppRelaunching = AppRelauncher(),
    libraryPresenter: any LibraryPresenting = LibraryPresenter(),
    previousInstance: PreviousInstance? = nil,
    usageSynchronizer: ((DatabasePool) -> UsageSyncing)? = nil,
    commandRunner: CommandSourceRunning = ShellCommandRunner(),
    scanClock: ScanClock = SystemScanClock(),
    wakeNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
    chooseSourceFolder: @escaping @MainActor (String?) -> URL? = SourceFolderOpenPanel.choose,
    chooseRunFolder: @escaping @MainActor (String?) -> URL? =
      SourceFolderOpenPanel.chooseRunFolder,
    chooseBackupFile: @escaping @MainActor () -> URL? = BackupOpenPanel.choose,
    chooseBackupDestination: (@MainActor (String) -> URL?)? = nil,
    credentialExists: (@Sendable (String) throws -> Bool)? = nil,
    deletionRemote: DeletionRemote? = nil,
    keychain: any CredentialStorage = CredentialStore(),
    backendSetup: ((DatabasePool) -> any BackendSetupServing)? = nil,
    loadPicGoConfig: @escaping @Sendable () -> PicGoS3Config? = FirstRunModel.homePicGoConfig,
    picGoImporter: ((DatabasePool) -> any PicGoGalleryImporting)? = nil,
    picGoGallerySource: URL = PicGoGalleryOpenPanel.defaultSource,
    picGoGalleryExists: @escaping @Sendable (URL) -> Bool = {
      FileManager.default.fileExists(atPath: $0.path)
    },
    choosePicGoGallery: @escaping @MainActor (URL) -> URL? = PicGoGalleryOpenPanel.choose,
    syncTool: (any SyncToolRunning)? = nil
  ) {
    devices = DevicesModel(tool: syncTool)
    self.keychain = keychain
    self.backendSetup = backendSetup
    self.loadPicGoConfig = loadPicGoConfig
    self.picGoImporter = picGoImporter
    self.picGoGallerySource = picGoGallerySource
    self.picGoGalleryExists = picGoGalleryExists
    self.choosePicGoGallery = choosePicGoGallery
    self.deletionRemote =
      deletionRemote ?? { try CatalogDeletion.keychainRemote($0, keychain: keychain) }
    self.chooseBackupFile = chooseBackupFile
    if let chooseBackupDestination {
      self.chooseBackupSave = { filename in
        chooseBackupDestination(filename).map {
          BackupSaveChoice(url: $0, includeCompressHistory: true)
        }
      }
    } else {
      self.chooseBackupSave = { filename in
        BackupSavePanel.chooseWithOptions(defaultFilename: filename, defaults: defaults)
      }
    }
    self.credentialExists = credentialExists ?? { try keychain.load(for: $0) != nil }
    self.defaults = defaults
    self.library = library
    let libraryDefaults = library?.preferences ?? LibraryDefaults(defaults)
    self.libraryDefaults = libraryDefaults
    self.databaseOpener = databaseOpener
    self.libraryChecks = libraryChecks
    self.relauncher = relauncher
    self.libraryPresenter = libraryPresenter
    self.previousInstance = previousInstance
    self.usageSynchronizer = usageSynchronizer
    self.commandApprovals = CommandApprovalStore(libraryDefaults)
    self.commandRunner = commandRunner
    self.scanClock = scanClock
    self.wakeNotifications = wakeNotifications
    self.chooseSourceFolder = chooseSourceFolder
    self.chooseRunFolder = chooseRunFolder
    let preferences = PreferencesStore(defaults: defaults, library: libraryDefaults)
    self.preferences = preferences
    Clipboard.onCopy = { [weak self] in self?.menuBarActivity.noteCopy() }
    preferences.onDropZoneEnabledChange = { [weak self] enabled in
      self?.dropZone?.setEnabled(enabled)
      self?.compressZone?.uploadZoneDidToggle()
    }
    preferences.localCompress.onEnabledChange = { [weak self] enabled in
      self?.compressZone?.setEnabled(enabled)
    }
    // Push only DropZone behaviour preferences into the zone model when they
    // actually change, isolating it from zoom/sort/overlay/sidebar updates.
    preferencesCancellable = preferences.observeDropZoneBehaviour { [weak self] in
      self?.syncDropZoneBehaviour()
    }
    let applier = dockIcon(preferences)
    applier.start()
    dockIconApplier = applier
    observeWindowLifecycle()
    refreshLibraries()
  }

  private func observeWindowLifecycle() {
    let center = NotificationCenter.default
    center.publisher(for: AppActivation.didBecomeAccessory)
      .merge(with: center.publisher(for: AppActivation.galleryWindowWillClose))
      .sink { [weak self] _ in
        Self.runOnMainActor { self?.releaseBackgroundCaches() }
      }
      .store(in: &lifecycleCancellables)
    center.publisher(for: AppActivation.didBecomeAccessory)
      .sink { [weak self] _ in
        Self.runOnMainActor { self?.heapRelief.schedule() }
      }
      .store(in: &lifecycleCancellables)
    center.publisher(for: AppActivation.didBecomeRegular)
      .sink { [weak self] _ in
        Self.runOnMainActor {
          self?.heapRelief.cancel()
          self?.gallery?.externals.reloadThumbnailsIfNeeded()
        }
      }
      .store(in: &lifecycleCancellables)
  }

  nonisolated private static func runOnMainActor(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(work)
    } else {
      Task { @MainActor in work() }
    }
  }

  /// Clears decoded in-memory thumbnail pixel buffers when the gallery closes
  /// or the app drops to menu-bar-only `.accessory` mode; the on-disk 512px
  /// cache stays intact so reopening reloads from local disk in milliseconds.
  public func releaseBackgroundCaches() {
    gallery?.thumbnails.clearMemoryCache()
    gallery?.externals.handleMemoryCacheCleared()
  }

  /// Opens the catalog and brings its schema up to date, as every CLI
  /// command does: launching the app is an implicit `migrate`. A catalog created before a new
  /// migration — `v2_favorite_label`, say — otherwise opens without its tables, and the
  /// first query that reads them fails.
  /// A missing one is created only when the caller says so.
  nonisolated public static func openCatalog(
    at url: URL, createIfNeeded: Bool = false
  ) throws -> DatabasePool {
    let database = try Database.open(at: url, createIfNeeded: createIfNeeded)
    try Database.migrate(database)
    return database
  }

  /// Opens the library and builds everything on top of it, once: a window that
  /// comes back joins it, and a failure waits for `retryOpening`.
  public func start() async {
    if openingTask == nil { openingTask = Task { await openLibrary(confirmed: []) } }
    await openingTask?.value
  }

  /// Builds the models over the open catalog.
  func load(_ database: DatabasePool) async {
    catalogChanges = try? CatalogChangeWatcher(database: database)
    activationCancellable = NotificationCenter.default
      .publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        Task { @MainActor in await self?.refreshAfterOutsideChange() }
      }
    catalogPolling?.cancel()
    catalogPolling = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, let self else { return }
        if NSApplication.shared.isActive { await self.refreshAfterOutsideChange() }
      }
    }
    let keychain = keychain
    let loadCredentials: @Sendable (Backend) throws -> BackendCredentials? = {
      $0.keychainRef.isEmpty ? nil : try keychain.load(for: $0.keychainRef)
    }
    let healthStore = PublicLinkHealthStore(
      sampleKeyProvider: { slug in
        try? await Task.detached {
          try CatalogConfiguration.latestAssetKey(backendSlug: slug, in: database)
        }.value
      },
      backendInfoProvider: { slug in
        try? await Task.detached {
          let backend = try CatalogConfiguration.backend(slug: slug, in: database)
          return (bucket: backend.bucket, urlPrefix: backend.urlPrefix)
        }.value
      }
    )
    linkHealth = healthStore
    let thumbnails = ThumbnailCache(
      signedFallback: Self.makeSignedThumbnailFallback(
        database: database, loadCredentials: loadCredentials),
      onFallback: { request, result in
        guard let slug = request.backendSlug, let key = request.objectKey else { return }
        let outcome: PublicLinkHealthStore.SignedReadOutcome
        switch result {
        case .success:
          outcome = .loadedWithAccessKey
        case let .failure(error):
          outcome = .failed(
            PublicLinkHealthStore.SignedReadFailure.classify(error, backendSlug: slug))
        }
        Task { @MainActor in
          healthStore.recordSignedFallback(
            sha256: request.sha256,
            backendSlug: slug,
            objectKey: key,
            outcome: outcome
          )
        }
      }
    )
    let quickLook = QuickLookController(thumbnails: thumbnails)
    let manifestExport = ManifestExportModel(
      exporter: CatalogManifestExporter(database: database),
      chooseDestination: ManifestSavePanel.choose(defaultFilename:))
    let settings = ProjectSettingsModel(
      store: CatalogProjectSettingsStore(database: database),
      chooseFolder: chooseSourceFolder, chooseRunFolder: chooseRunFolder)
    let bucketImporter = CatalogBucketImporter(
      database: database, loadCredentials: loadCredentials)
    let missingObjectsChecker = CatalogMissingObjectsChecker(
      database: database, loadCredentials: loadCredentials)
    let galleryModel = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      editor: EditableCatalog(database: database),
      deleter: DeletingCatalog(database: database, remote: deletionRemote),
      thumbnails: thumbnails,
      quickLook: quickLook,
      externalsClaimer: CatalogExternalsClaimer(database: database),
      externalsMigrator: CatalogExternalsMigrator(
        database: database, credentialsLoader: loadCredentials,
        commands: commandApprovals.policy, runner: commandRunner,
        transparency: preferences.localCompress.transparencyReader),
      bucketImporter: bucketImporter,
      missingObjectsChecker: missingObjectsChecker,
      domainMigrator: CatalogDomainMigrator(
        database: database, commands: commandApprovals.policy, runner: commandRunner),
      manifestExport: manifestExport,
      projectSettings: settings,
      linkHealth: healthStore,
      gridOverlays: preferences.gridOverlays,
      gridThumbnailSizing: preferences.gridThumbnailSizing,
      gridColumns: preferences.gridColumns,
      tableRowHeight: preferences.tableRowHeight,
      groupsByMonth: preferences.gridGroupsByMonth,
      libraryShortcuts: preferences.libraryShortcuts,
      sort: preferences.gallerySort,
      navigator: preferences.sidebarNavigator,
      externalsSort: preferences.externalsSort,
      externalsGroupsByFile: preferences.externalsGroupsByFile,
      externalsTipDismissed: preferences.externalsTipDismissed
    )
    // Same writeback shape as the zoom rung — the window owns
    // the navigator while running, the store remembers it for next launch.
    galleryModel.onNavigatorChange = { [preferences] navigator in
      preferences.sidebarNavigator = navigator
    }
    // The gallery owns the rung while running; every change writes
    // back to the one store, so the next launch resumes at the same zoom.
    galleryModel.onGridColumnsChange = { [preferences] columns in
      preferences.gridColumns = columns
    }
    galleryModel.onRequestUpload = { [weak self] in
      self?.pickFilesAndUpload()
    }
    // The table's row rung, the same way and apart from it.
    galleryModel.onTableRowHeightChange = { [preferences] height in
      preferences.tableRowHeight = height
    }
    galleryModel.onGroupsByMonthChange = { [preferences] groups in
      preferences.gridGroupsByMonth = groups
    }
    // The header menu writes the gallery,
    // Settings writes the store; each carries it to the other.
    galleryModel.onLibraryShortcutsChange = { [preferences] shortcuts in
      preferences.libraryShortcuts = shortcuts
    }
    preferences.onLibraryShortcutsChange = { [weak galleryModel] shortcuts in
      galleryModel?.libraryShortcuts = shortcuts
    }
    // Externals' order, Group by File and the
    // card's ✕, written back the same way.
    galleryModel.externals.onSortChange = { [preferences] sort in
      preferences.externalsSort = sort
    }
    galleryModel.externals.onGroupsByFileChange = { [preferences] groups in
      preferences.externalsGroupsByFile = groups
    }
    galleryModel.externals.onTipDismissed = { [preferences] in
      preferences.externalsTipDismissed = true
    }
    galleryModel.onGridOverlaysChange = { [preferences] overlays in
      preferences.gridOverlays = overlays
    }
    galleryModel.onGridThumbnailSizingChange = { [preferences] sizing in
      preferences.gridThumbnailSizing = sizing
    }
    preferences.onGridOverlaysChange = { [weak galleryModel] overlays in
      galleryModel?.gridOverlays = overlays
    }
    preferences.onGridThumbnailSizingChange = { [weak galleryModel] sizing in
      galleryModel?.gridThumbnailSizing = sizing
    }
    // One order, mirrored both ways like the overlays —
    // View ▸ Sort By writes the store, the jump bar and the table
    // headers write the gallery, and the store carries it to next launch.
    galleryModel.onSortChange = { [preferences] sort in
      preferences.gallerySort = sort
    }
    preferences.onGallerySortChange = { [weak galleryModel] sort in
      galleryModel?.sort = sort
    }
    galleryModel.copyFormats = preferences.copyFormats
    galleryModel.defaultCopyFormat = preferences.defaultCopyFormat
    galleryModel.downloadFolder = preferences.downloadFolder
    preferences.onDownloadFolderChange = { [weak galleryModel] folder in
      galleryModel?.downloadFolder = folder
    }
    let zoneModel = DropZoneModel(
      service: UploadCatalog(
        database: database, credentialsLoader: loadCredentials,
        transparency: preferences.localCompress.transparencyReader),
      thumbnails: thumbnails,
      quickLook: quickLook,
      linkHealth: healthStore
    )
    zoneModel.libraryName = panelLibraryName
    zoneModel.onOpenBackendSettings = { [weak self] slug in
      self?.openBackendSettings(slug: slug)
    }
    zoneModel.onOpenGallery = { [weak self] in self?.showGalleryWindow() }
    zoneModel.onOpenDropZoneSettings = { [weak self] in
      self?.openDropZoneSettings(zone: .upload)
    }
    zoneModel.onUploadsSettled = { [weak galleryModel, weak self] in
      guard let galleryModel else { return }
      Task {
        self?.invalidateMenuBarData()
        await galleryModel.loadInitialData()
        await self?.refreshRecentUploads()
        await self?.backup?.refreshCatalogState()
      }
    }
    zoneModel.urlCopier = { Clipboard.copy($0) }
    zoneModel.copyFormat = preferences.defaultCopyFormat
    preferences.onCopyFormatsChange = { [weak galleryModel, weak zoneModel] formats, defaultFormat in
      galleryModel?.copyFormats = formats
      galleryModel?.defaultCopyFormat = defaultFormat
      zoneModel?.copyFormat = defaultFormat
    }
    zoneModel.onShowInLibrary = { [weak self, weak galleryModel] target in
      AppActivation.makeRegularNow()
      self?.openGalleryWindow?()
      guard let galleryModel else { return }
      Task {
        switch target {
        case let .asset(id): await galleryModel.showInLibrary(assetID: id)
        case let .key(key): await galleryModel.showInLibrary(key: key)
        }
      }
    }
    zoneModel.onUploadCountsChange = { [weak self] counts in
      self?.menuBarActivity.setUploads(counts)
    }
    zoneModel.onUploadFailed = { [weak self] in
      self?.menuBarActivity.noteFailure()
    }
    zoneModel.onWindowDidShow = { [weak self] in
      self?.menuBarActivity.markFailuresSeen()
    }
    // A permanent delete takes the images' cards out
    // of the drop zone, and the menu bar's Recent Uploads re-reads.
    galleryModel.onAssetsDeleted = { [weak zoneModel, weak self] sha256s in
      zoneModel?.removeCards(for: sha256s)
      self?.invalidateMenuBarData()
      Task { await self?.refreshRecentUploads() }
    }
    // The drop zone's uploads show in the main window's status bar.
    zoneModel.onUploadProgressChange = { [weak galleryModel] progress in
      galleryModel?.uploadProgress = progress
    }
    let controller = DropZoneController(model: zoneModel, preferences: preferences, hub: dragHub)
    // One current project. The store holds it; the drop
    // zone's picker and the gallery's report scope mirror it, and the
    // picker writes back. Loading the projects turns a deleted project
    // into All Projects through the same write-back.
    zoneModel.selectedProjectSlug = preferences.currentProjectSlug
    galleryModel.currentProjectSlug = preferences.currentProjectSlug
    // Upload into: with Current Project (the default) all of the
    // above holds; with a fixed choice the panel starts there each time
    // it appears and its picker changes only that appearance.
    zoneModel.onSelectedProjectChange = { [weak self, preferences] slug in
      guard self?.dropZoneMirrorsCurrentProject ?? true else { return }
      preferences.currentProjectSlug = slug
    }
    preferences.onCurrentProjectChange = { [weak self, weak zoneModel, weak galleryModel] slug in
      if self?.dropZoneMirrorsCurrentProject ?? true {
        zoneModel?.selectedProjectSlug = slug
      }
      galleryModel?.currentProjectSlug = slug
      Task { await self?.refreshMenuBarStats() }
    }
    zoneModel.onWindowWillShow = { [weak self] in self?.startDropZoneAppearance() }
    // Back to Current Project: the zone mirrors it again at once. A new
    // fixed choice waits for the panel's next appearance.
    preferences.onDropZoneUploadIntoChange = { [weak self, weak zoneModel, preferences] _ in
      guard self?.dropZoneMirrorsCurrentProject ?? false else { return }
      zoneModel?.selectedProjectSlug = preferences.currentProjectSlug
    }
    zoneModel.$projects
      .sink { [weak self, weak zoneModel, preferences] projects in
        // Before the zone drops a vanished selection: a fixed project
        // that is gone reads as Current Project from here on, so the
        // zone goes back to mirroring the current project first.
        let wasMirroring = self?.dropZoneMirrorsCurrentProject ?? true
        self?.projects = projects
        if !wasMirroring, self?.dropZoneMirrorsCurrentProject == true {
          zoneModel?.selectedProjectSlug = preferences.currentProjectSlug
        }
      }
      .store(in: &projectCancellables)
    // A project added in Settings joins the menu and the picker; one
    // removed leaves them (and stops being current).
    galleryModel.$projects
      .map { $0.map(\.slug) }
      .removeDuplicates()
      .dropFirst()
      .sink { [weak zoneModel] _ in
        Task { await zoneModel?.loadProjectsAsync() }
      }
      .store(in: &projectCancellables)
    galleryModel.$sourcedProjects
      .sink { [weak self] sourced in self?.sourcedProjects = sourced }
      .store(in: &projectCancellables)
    // The settings pane reads and writes project rows through the same
    // CatalogConfiguration calls the CLI makes. Backend and prefix changes
    // take effect on the next upload without further wiring — the upload
    // path re-resolves projects per request.
    projectSettings = settings
    maintenance = MaintenanceModel(
      reader: CatalogMaintenanceReader(
        database: database,
        databaseURL: URL(fileURLWithPath: database.path), keychain: keychain))
    galleryModel.downloader = OriginalDownloader(
      signedReader: Self.makeSignedOriginalReader(
        database: database, loadCredentials: loadCredentials))
    let optimizeModel = OptimizeModel(
      operator: CatalogOptimizeOperator(
        database: database,
        loadCredentials: { $0.isEmpty ? nil : try keychain.load(for: $0) }),
      migrationLock: galleryModel.migrationLock,
      activityCenter: galleryModel.activity,
      defaults: defaults,
      library: libraryDefaults,
      onCommittedSHA: { [weak galleryModel] sha in
        await galleryModel?.optimizeCommitted(sha256: sha)
      },
      onActivityRefresh: { [weak galleryModel] in
        await galleryModel?.activityPanel.refresh()
      })
    optimize = optimizeModel
    batchCompress.activity = { LocalCompressActivity(database: database, mode: .perRun(subject: nil)) }
    batchCompress.onActivity = { [weak galleryModel] in
      Task { await galleryModel?.activityPanel.refresh() }
    }
    galleryModel.activityPanel.onShowCompressHistory = { [weak self] runIDs in
      self?.showCompressHistory(revealing: runIDs)
    }
    galleryModel.optimize = optimizeModel
    Task { await optimizeModel.runStartupRecovery() }
    // One model behind Settings ▸ Backup, File ▸ Import /
    // Export Catalog Backup… and the empty catalog's Restore from Backup….
    let localBackupStore = LocalBackupStore()
    let backupModel = BackupModel(
      creator: CatalogBackupWriter(database: database, backupStore: localBackupStore),
      restorer: CatalogRestorer(
        database: database, credentialExists: credentialExists, backupStore: localBackupStore),
      chooseBackupFile: chooseBackupFile,
      isBusy: { [weak self] in
        self?.dropZone?.model.cards.contains { $0.phase.isPending } == true
          || self?.usageSync?.isSyncing == true
      },
      chooseSave: chooseBackupSave)
    backupModel.onRestored = { [weak self] in await self?.reloadAfterCatalogRestore() }
    backupCancellable = backupModel.$isCatalogEmpty
      .sink { [weak self, weak galleryModel] empty in
        self?.isCatalogEmpty = empty
        galleryModel?.showsCatalogRestore = empty == true
      }
    galleryModel.libraryName = libraryName
    if switchingUnavailable == nil {
      galleryModel.onOpenLibrary = { [weak self] in
        Task { await self?.openLibraryFromPanel() }
      }
    }
    galleryModel.onRequestRestore = { [weak backupModel] in
      await backupModel?.beginRestore(presenter: .gallery)
    }
    backup = backupModel
    let scanMarks = AutomaticScanMarks(libraryDefaults)
    let usageSyncModel = UsageSyncModel(
      synchronizer: usageSynchronizer?(database)
        ?? CatalogUsageSynchronizer(
          database: database, approvals: commandApprovals, runner: commandRunner),
      approvals: commandApprovals,
      scanMarks: scanMarks,
      chooseSource: UsageDocumentOpenPanel.choose)
    usageSync = usageSyncModel
    // One Scan Now. The Projects page and the reports'
    // empty states all reach `scanNow`; its activity goes to the status
    // bar, and a finished scan reloads the report being shown and the
    // Projects page's last-scan line.
    settings.scanNow = { [weak usageSyncModel] slug in
      Task { await usageSyncModel?.scanNow(projects: [slug], presenter: .settings) }
    }
    settings.testCommand = { [weak usageSyncModel] slug, source in
      Task {
        await usageSyncModel?.testCommand(project: slug, source: source, presenter: .settings)
      }
    }
    usageSyncModel.onCommandTestsChange = { [weak settings] tests in
      settings?.commandTests = tests
    }
    settings.automaticScanID = { scanMarks.scanID(project: $0) }
    galleryModel.onScanNow = { [weak usageSyncModel] slugs in
      Task { await usageSyncModel?.scanNow(projects: slugs, presenter: .gallery) }
    }
    usageSyncModel.onScanActivityChange = { [weak galleryModel, weak settings] activity in
      galleryModel?.usageScanActivity = activity
      settings?.scanActivity = activity
    }
    usageSyncModel.onScanCompleted = { [weak self, weak galleryModel, weak settings] in
      self?.invalidateMenuBarData()
      await settings?.loadAsync()
      await galleryModel?.reloadAfterUsageScan()
      await self?.backends?.loadDomainLinks()
    }
    settings.onSourcesChange = { [weak galleryModel] in
      Task { await galleryModel?.refreshSourcedProjects() }
    }
    settings.onUsageTrackingChange = { [weak galleryModel] in
      Task { await galleryModel?.reloadAfterUsageScan() }
    }
    galleryModel.onOpenProjectSettings = { [weak self, weak settings] slug in
      settings?.requestedSlug = slug
      self?.settingsTab = .projects
    }
    // The title-area picker writes the one current
    // project the Project menu and the drop zone write; its New Project…
    // and Manage Projects… land on Settings ▸ Projects.
    galleryModel.onChooseProject = { [preferences] slug in
      preferences.currentProjectSlug = slug
    }
    galleryModel.onNewProject = { [weak self, weak settings] in
      self?.settingsTab = .projects
      settings?.beginAddition(presenter: .settings)
    }
    galleryModel.onManageProjects = { [weak self] in
      self?.showCurrentProjectSettings()
    }
    galleryModel.onProjectsChanged = { [weak self, weak zoneModel] in
      self?.invalidateMenuBarData()
      await zoneModel?.loadProjectsAsync()
      if let slug = self?.preferences.currentProjectSlug,
        let projects = zoneModel?.projects,
        !projects.contains(where: { $0.slug == slug })
      {
        self?.preferences.currentProjectSlug = nil
      }
      await self?.usageSync?.loadProjects()
      await self?.refreshMenuBarStats()
      await self?.backup?.refreshCatalogState()
    }
    let setupService = backendSetup?(database)
      ?? CatalogBackendSetupService(database: database, keychain: keychain)
    let library = library
    let openPath = DBLocation.path(of: database)
    let mayBeShared: @Sendable (String) -> Bool = {
      guard let library else { return CatalogConfiguration.isLegacyKeychainReference($0) }
      return library.list.mayShare($0, with: library, openAt: openPath)
    }
    let picGoGalleryImporter: any PicGoGalleryImporting =
      picGoImporter?(database) ?? CatalogPicGoGalleryImporter(database: database)
    let backendsModel = BackendsModel(
      reader: CatalogBackendsReader(
        database: database, keychain: keychain, mayBeShared: mayBeShared),
      setupService: setupService,
      reindexer: CatalogReindexRunner(database: database, keychain: keychain),
      picGoImporter: picGoGalleryImporter,
      bucketImporter: bucketImporter,
      missingObjectsChecker: missingObjectsChecker,
      linkHealth: healthStore,
      credentialSwitcher: keychain as? any CredentialLocationSwitching)
    backends = backendsModel
    backends?.onBackendsChanged = { [weak self, weak galleryModel, weak settings] in
      self?.invalidateMenuBarData()
      await settings?.loadAsync()
      await galleryModel?.refreshDomainBackends()
      await galleryModel?.reload()
      await self?.backup?.refreshCatalogState()
    }
    backends?.unreferenced.onShowOrphans = { [weak galleryModel] in
      galleryModel?.openOverview(.orphans)
    }
    backends?.onOpenNotInLibrary = { [weak galleryModel] slug in
      galleryModel?.openNotInLibrary(backendSlug: slug)
    }
    backends?.onOpenMissingObjects = { [weak galleryModel] slug in
      galleryModel?.openMissingObjects(backendSlug: slug)
    }
    backends?.missingObjects.onRemoved = { [weak galleryModel, weak self] sha256s in
      Task {
        await galleryModel?.handleExternalRemoval(sha256s: sha256s)
        await self?.backup?.refreshCatalogState()
      }
    }
    wireDomains(gallery: galleryModel, settings: settings)
    wireFirstRun(
      FirstRunModel(
        setup: BackendSetupModel(service: setupService),
        loadPicGoConfig: loadPicGoConfig,
        picGoImporter: picGoGalleryImporter,
        picGoGallerySource: picGoGallerySource,
        picGoGalleryExists: picGoGalleryExists,
        choosePicGoGallerySource: choosePicGoGallery),
      backends: backendsModel, gallery: galleryModel, zone: zoneModel, settings: settings)
    // Publish core models immediately so GalleryView opens and starts loading page 1
    // concurrently with settings, projects, backends, backup state, and menu bar data.
    gallery = galleryModel
    dropZone = controller
    startCompressZone(database: database)
    openState = .open
    controller.setEnabled(preferences.isDropZoneEnabled)
    compressZone?.setEnabled(preferences.localCompress.isEnabled)
    syncDropZoneBehaviour()
    startAutoScan(database: database, usageSync: usageSyncModel, settings: settings)

    async let settingsLoad: Void = settings.loadAsync()
    async let zoneProjectsLoad: Void = zoneModel.loadProjectsAsync()
    async let sourcedLoad: Void = galleryModel.refreshSourcedProjects()
    async let backendsLoad: Void = backendsModel.loadRows()
    async let backupLoad: Void = backupModel.refreshCatalogState()
    async let recentLoad: Void = refreshRecentUploads(force: true)
    _ = await (settingsLoad, zoneProjectsLoad, sourcedLoad, backendsLoad, backupLoad, recentLoad)
  }

  /// Watches and schedules from here on. Every read of the Projects page —
  /// after an edit, a new project, a finished scan or a restore — rebuilds
  /// the watches; the schedule's own checks catch what changes outside the app.
  private func startAutoScan(
    database: DatabasePool, usageSync: UsageSyncModel, settings: ProjectSettingsModel
  ) {
    let engine = AutoScanEngine(
      database: database, usageSync: usageSync, clock: scanClock,
      wakeNotifications: wakeNotifications)
    autoScan = engine
    // The snapshot is only the signal: the engine reads the catalog itself.
    settings.$snapshot
      .dropFirst()
      .sink { [weak engine, weak settings] _ in
        if settings?.lastLoadWasAsync == true {
          Task { await engine?.reloadAsync() }
        } else {
          engine?.reload()
        }
      }
      .store(in: &projectCancellables)
    engine.start()
  }

  /// Settings' two Move buttons hand over to the main
  /// window's sheet; the Domains list greys on the shared lock; a move, a
  /// new Current or an Old domain edit makes every reader of the domains read
  /// again; a finished scan refreshes the link counts.
  private func wireDomains(gallery: GalleryModel, settings: ProjectSettingsModel) {
    guard let backends else { return }
    backends.migrationLock = gallery.migrationLock
    if let domain = gallery.domainMigration {
      backends.onMoveToNewDomain = { [weak domain] slug in
        Task { await domain?.beginNewDomain(backend: slug) }
      }
      backends.onMoveToCurrent = { [weak domain, weak backends] slug, old in
        let links = backends?.domainRows.first { $0.prefix == old }?.links ?? 0
        Task { await domain?.beginMoveToCurrent(backend: slug, oldDomain: old, links: links) }
      }
    }
    backends.onDomainsChanged = { [weak self, weak gallery, weak settings] in
      self?.invalidateMenuBarData()
      await settings?.loadAsync()
      await gallery?.refreshDomainBackends()
    }
    // The one Scan Now; its completion reads the
    // Domains counts, Links use and the Usage menu again.
    backends.onScanBackend = { [weak self, weak settings] slug in
      guard let usageSync = self?.usageSync, let settings else { return }
      Task {
        if settings.snapshot == nil { await settings.loadAsync() }
        let targets = settings.snapshot?.scanTargets(uploadingTo: slug) ?? []
        guard !targets.isEmpty else { return }
        await usageSync.scanNow(projects: targets, presenter: .settings)
      }
    }
    gallery.onOpenBackendSettings = { [weak self] slug in self?.showBackendSettings(slug: slug) }
    gallery.onSync = { [weak self] in await self?.devices.syncForRefresh() ?? true }
    gallery.onRefresh = { [weak self] in await self?.refreshForGallery() }
    gallery.onDomainsChanged = { [weak self, weak backends, weak settings] in
      self?.invalidateMenuBarData()
      await settings?.loadAsync()
      await backends?.load()
    }
  }

  /// One answer to "is there a backend?", from the backends list to every
  /// surface that asks, and the first-run flow's ways out.
  private func wireFirstRun(
    _ flow: FirstRunModel, backends: BackendsModel, gallery: GalleryModel, zone: DropZoneModel,
    settings: ProjectSettingsModel
  ) {
    gallery.firstRun = flow
    backends.$rows.combineLatest(backends.$loadError)
      .map { rows, error -> BackendPresence in
        if let rows { return rows.isEmpty ? .none : .some }
        // A list that cannot be read says nothing about setting one up.
        return error == nil ? .unknown : .some
      }
      .removeDuplicates()
      .sink { [weak self, weak flow, weak gallery, weak zone] presence in
        self?.backendPresence = presence
        gallery?.backendPresence = presence
        zone?.hasBackend = presence != .none
        flow?.presence = presence
      }
      .store(in: &projectCancellables)
    flow.$stage
      .map { $0 != .start }
      .removeDuplicates()
      .sink { [weak gallery] isActive in gallery?.isSettingUp = isActive }
      .store(in: &projectCancellables)
    // Choosing another place in the sidebar leaves the flow.
    gallery.$navigatorSelections.combineLatest(gallery.$navigator)
      .map { selections, navigator in selections[navigator] }
      .removeDuplicates()
      .dropFirst()
      .sink { [weak flow] _ in flow?.leave() }
      .store(in: &projectCancellables)
    flow.$picGoImportActivity
      .sink { [weak gallery] item in
        gallery?.activity.report(item, from: .picGoImport)
      }
      .store(in: &projectCancellables)
    flow.onBackendAdded = { [weak backends] slug in await backends?.backendAdded(slug) }
    flow.onPicGoImported = { [weak self, weak gallery] in
      self?.invalidateMenuBarData()
      await gallery?.reload()
      await gallery?.activityPanel.refresh()
      await self?.backup?.refreshCatalogState()
      await self?.refreshRecentUploads()
    }
    flow.projectSlugs = { [weak settings] in
      if settings?.snapshot == nil { settings?.load() }
      return settings?.snapshot?.rows.map(\.slug) ?? []
    }
    flow.createProject = { [weak self, weak settings, weak gallery] draft in
      guard let settings, let gallery else { return }
      try await settings.addProject(draft)
      await gallery.refreshProjects()
      await gallery.onProjectsChanged?()
      self?.preferences.currentProjectSlug = draft.slug
    }
    flow.onShowBackend = { [weak self] slug in
      self?.showBackendSettings(slug: slug, section: .tools)
    }
    zone.onSetUpBackend = { [weak self] in
      self?.dropZone?.model.dismiss()
      self?.setUpBackend {
        AppActivation.makeRegularNow()
        self?.openGalleryWindow?()
      }
    }
  }

  /// The menu bar's and the drop zone's Set Up Backend…: the main window, on
  /// the backend form.
  func setUpBackend(openWindow: () -> Void) {
    openWindow()
    gallery?.firstRun?.connect()
  }

  func invalidateMenuBarData() {
    menuBarDataDirty = true
  }

  /// Asked when the app comes forward and every few seconds while it is
  /// active: if another process committed to the catalog, what shows it is
  /// read again.
  func refreshAfterOutsideChange() async {
    guard let gallery, await catalogChanges?.consumeChange() == true else { return }
    invalidateMenuBarData()
    await gallery.refreshAfterOutsideChange()
    await refreshMenuBarAndBackup()
  }

  /// The gallery's manual refresh, outside the gallery. The pending change is
  /// consumed first, so the next poll does not read the same commits again.
  private func refreshForGallery() async {
    _ = await catalogChanges?.consumeChange()
    invalidateMenuBarData()
    await refreshMenuBarAndBackup()
  }

  private func refreshMenuBarAndBackup() async {
    await refreshRecentUploads()
    await backup?.refreshCatalogState()
  }

  /// Refreshes menu bar data when the popover opens, skipping full stats and
  /// avoiding Keychain reads when the catalog and project scope are unchanged.
  func refreshMenuBarOnOpen() async {
    guard let gallery else { return }
    let wasDirty = menuBarDataDirty
    let stamp = try? await gallery.catalog.changeStamp()
    await refreshRecentUploads(force: false, knownStamp: stamp)
    if backends?.rows == nil || wasDirty || stamp == nil || stamp != lastMenuBarBackendStamp {
      lastMenuBarBackendStamp = stamp
      await backends?.loadRows()
    }
  }

  /// The menu bar's RECENT grid: newest first, at most `RecentUpload.limit`.
  /// Read-only, so it can never disturb the gallery's own query state.
  public func refreshRecentUploads() async {
    await refreshRecentUploads(force: false, knownStamp: nil)
  }

  private func refreshRecentUploads(force: Bool, knownStamp: String? = nil) async {
    guard let gallery else { return }
    let stamp: String?
    if let knownStamp {
      stamp = knownStamp
    } else {
      stamp = try? await gallery.catalog.changeStamp()
    }
    if force || menuBarDataDirty || stamp == nil || stamp != lastMenuBarRecentStamp {
      var query = AssetQuery()
      query.limit = RecentUpload.limit
      if let page = try? await gallery.catalog.page(query) {
        recentUploads = RecentUpload.make(from: page.items)
        recentItems = Dictionary(
          page.items.prefix(RecentUpload.limit).compactMap { item in
            item.asset.id.map { ($0, item) }
          }, uniquingKeysWith: { first, _ in first })
        lastMenuBarRecentStamp = stamp
      }
    }
    await refreshMenuBarStats(force: force, knownStamp: stamp)
  }

  /// The menu bar's Library numbers for the current project (nil = All
  /// Projects). Read-only, one `CatalogStats.load`.
  public func refreshMenuBarStats() async {
    await refreshMenuBarStats(force: false, knownStamp: nil)
  }

  private func refreshMenuBarStats(force: Bool, knownStamp: String? = nil) async {
    guard let gallery else { return }
    let slug = preferences.currentProjectSlug
    let stamp: String?
    if let knownStamp {
      stamp = knownStamp
    } else {
      stamp = try? await gallery.catalog.changeStamp()
    }
    if !force, !menuBarDataDirty, menuBarStats != nil,
      let stamp, stamp == lastMenuBarStatsStamp, slug == lastMenuBarStatsSlug
    {
      return
    }
    menuBarStatsLoadCount += 1
    guard let stats = try? await gallery.catalog.overviewStats(project: slug, calendar: .current),
      slug == preferences.currentProjectSlug
    else { return }
    menuBarStats = stats
    lastMenuBarStatsStamp = stamp
    lastMenuBarStatsSlug = slug
    menuBarDataDirty = false
  }

  /// The catalog rows behind `recentUploads`, for Quick Look.
  private var recentItems: [Int64: CatalogAssetItem] = [:]

  /// The panel's eye button: Quick Look on a recent upload, through the
  /// drop zone's controller like its cards'.
  public func quickLookRecent(_ id: Int64) {
    guard let item = recentItems[id], let dropZone else { return }
    dropZone.model.quickLook.toggleRemote([item], at: 0)
  }

  /// Pushes the drop zone's behaviour preferences into the zone model.
  /// Run once at start and again whenever a DropZone behaviour preference changes.
  /// The compress zone, its day-by-day activity record and the backups'
  /// clean-up: once as the library opens, then daily.
  private func startCompressZone(database: DatabasePool) {
    let model = CompressZoneModel(
      preferences: preferences.localCompress,
      activity: LocalCompressActivity(database: database, mode: .daily))
    model.onOpenSettings = { [weak self] in self?.openCompressSettings() }
    model.onOpenGallery = { [weak self] in self?.showGalleryWindow() }
    model.onOpenDropZoneSettings = { [weak self] in self?.openDropZoneSettings(zone: .compress) }
    let photoLibrary = SystemPhotoLibrary()
    model.photoLibrary = photoLibrary
    let compress = preferences.localCompress
    let compressor = model.compressor
    compressHistory.makeModel = { [weak self] in
      let history = CompressHistoryModel(
        compressor: compressor, retentionDays: { compress.retentionDays })
      history.guessSources = { RunLog.localCompressSources(in: database) }
      history.onChange = {
        NotificationCenter.default.post(name: .pinaxCompressHistoryChanged, object: nil)
      }
      history.openSettings = { self?.openCompressSettings() }
      history.compressImages = { self?.showCompressImages() }
      return history
    }
    onShowCompressHistory = { [weak self] in self?.showCompressHistory() }
    batchCompress.showHistory = { [weak self] runIDs in self?.showCompressHistory(revealing: runIDs) }
    compressZone = CompressZoneController(model: model, preferences: preferences, hub: dragHub)
    batchCompress.defaults = { compress.settings }
    batchCompress.receivedFolder = { compress.receivedFolder }
    batchCompress.addsToPhotos = { compress.photos == .addToPhotos }
    batchCompress.photoLibrary = photoLibrary
    model.openBatchWindow = { [weak self, weak model] images in
      guard let self, let model else { return }
      self.handOffBatch(images, from: model)
    }
    model.showBatchWindow = { [weak self, weak model] in
      guard let self, let model, let batch = self.zoneBatch else { return }
      // A batch with photos for Photos comes back as it was: handed off
      // anew, it would add them again.
      if batch.images.contains(where: \.addsToPhotos) {
        self.batchCompress.reopen(batch.model)
      } else if !self.batchCompress.reveal(batch.model) { self.handOffBatch(batch.images, from: model) }
    }
    model.restoreBatchOriginals = { [weak self] in
      guard let batch = self?.zoneBatch?.model else { return }
      Task { await batch.restoreOriginals() }
    }
    model.onBatchCleared = { [weak self] in
      self?.zoneBatch = nil
      self?.zoneBatchWatch = nil
    }
    let pruner = LocalBackupPruner(
      store: model.compressor.store,
      retention: { compress.retention },
      historyRetention: { compress.historyRetention })
    backupPruner = pruner
    // A test runner builds this model too; its pruner must never reach the
    // person's own backups folder.
    if !DropZoneLayoutCapture.isEnabled { pruner.start() }
  }

  /// A drop of more than the threshold on the compress zone: the batch
  /// window opens with the files, ready to start, and the zone's batch card
  /// follows it.
  private func handOffBatch(_ images: [DroppedImage], from zone: CompressZoneModel) {
    let batch = batchCompress.open(images: images)
    zoneBatch = (batch, images)
    zoneBatchWatch = batch.objectWillChange
      .receive(on: RunLoop.main)
      .sink { [weak zone, weak batch] _ in
        guard let zone, let batch else { return }
        zone.updateBatch(Self.batchCardState(batch))
        if let saved = batch.rows.first(where: \.isSavedInstead) {
          zone.noteBatchSaved(to: saved.source.deletingLastPathComponent())
        }
      }
    zone.updateBatch(Self.batchCardState(batch))
  }

  /// The zone's batch card for the batch window's state.
  static func batchCardState(_ batch: BatchCompressModel) -> CompressZoneModel.BatchCard.State {
    switch batch.phase {
    case .preparing:
      return .notStarted
    case .running:
      return .running(done: batch.progress.done, total: batch.progress.total)
    case .finished:
      let totals = batch.totals
      var result = LocalCompressTotals()
      result.files = batch.rows.count
      result.compressed = totals.compressed
      result.skipped = totals.skipped
      result.failed = totals.failed
      result.bytesBefore = totals.bytesBefore
      result.bytesAfter = totals.bytesAfter
      return .finished(result)
    }
  }

  /// Selects Settings ▸ Drop Zone and brings the Settings window forward.
  public func openDropZoneSettings() {
    openDropZoneSettings(zone: .upload)
  }

  /// The same, its preview and Look on `zone`.
  func openDropZoneSettings(zone: DropZonePreviewZone) {
    dropZoneSettingsZone = zone
    settingsTab = .dropZone
    showSettingsWindow()
  }

  /// The panel's Gallery button: the main window, in front.
  func showGalleryWindow() {
    AppActivation.makeRegularNow()
    openGalleryWindow?()
  }

  /// Opens or brings forward the Settings window from outside a scene.
  /// SwiftUI's `openSettings` is the way in; the responder-chain action
  /// reaches nothing from an accessory app's panel.
  private func showSettingsWindow() {
    AppActivation.makeRegularNow()
    if let openSettingsWindow {
      openSettingsWindow()
    } else {
      NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
  }

  /// Settings ▸ Compress, from the compress zone and the history's
  /// status bar.
  public func openCompressSettings() {
    settingsTab = .compress
    showSettingsWindow()
  }

  /// Compress History (⌥⇧⌘K): the window, with the row holding
  /// `backupRuns` open when given.
  public func showCompressHistory(revealing backupRuns: [String] = []) {
    compressHistory.show(revealing: backupRuns)
  }

  private func syncDropZoneBehaviour() {
    if let compress = compressZone?.model {
      compress.dragVisibilityModifier =
        preferences.dropZoneRequiresModifier ? preferences.dropZoneModifier : nil
      compress.autoHidesResultsAfter = TimeInterval(preferences.dropZoneAutoHideSeconds)
    }
    guard let zoneModel = dropZone?.model else { return }
    dropZoneBehaviourSyncCount += 1
    zoneModel.dragVisibilityModifier =
      preferences.dropZoneRequiresModifier ? preferences.dropZoneModifier : nil
    zoneModel.autoHidesResultsAfter = TimeInterval(preferences.dropZoneAutoHideSeconds)
    zoneModel.copiesURLsAutomatically = preferences.copiesURLsOnUpload
    zoneModel.alwaysReviews = preferences.dropZoneAlwaysReviews
    zoneModel.reviewCompresses = preferences.dropZoneReviewCompression.compresses
  }

  // MARK: - Shell actions (menu commands and the menu bar)

  /// File → New Upload…: an image picker whose choices enter the drop zone
  /// like a manual drop — cards, thumbnails, and results all included.
  public func pickFilesAndUpload() {
    guard let dropZone else { return }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowedContentTypes = [.image]
    panel.message = "Choose images to upload"
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
    dropZone.model.drop(fileURLs: panel.urls)
  }

  /// Menu bar → Upload from Clipboard. The pasteboard is read off the main
  /// thread; whatever it yields enters the drop zone like a drop.
  public func uploadFromClipboard() async {
    guard let dropZone else { return }
    let files = await PasteboardUploads.collectImageFiles()
    guard !files.isEmpty else { return }
    dropZone.model.drop(fileURLs: files)
  }

  /// Menu bar → Compress, on the clipboard card. Copied files are compressed
  /// like dropped ones; image data like an image from another app.
  public func compressFromClipboard() async {
    guard let zone = compressZone?.model else { return }
    await zone.compress(from: .general)
  }

  // MARK: - The current project

  /// What the Project menu's Scan Now scans: the current project when it
  /// has sources; under All Projects every project with sources (Scan All).
  public var currentProjectScanTargets: [String] {
    if let slug = preferences.currentProjectSlug {
      return sourcedProjects.contains(slug) ? [slug] : []
    }
    return sourcedProjects.sorted()
  }

  /// Project ▸ Scan Now / Scan All — the one `scanNow`.
  public func scanCurrentProject() {
    let targets = currentProjectScanTargets
    guard let usageSync, !targets.isEmpty else { return }
    Task { await usageSync.scanNow(projects: targets, presenter: .gallery) }
  }

  /// The menu bar's Library ▸ Last scan ▸ Scan: the same one
  /// `scanNow` over the same targets, then the Library numbers again. true
  /// when the scan stopped at a confirmation (an empty scan, or a command
  /// not yet allowed), which the gallery shows — the caller opens the gallery.
  public func scanFromMenuBar() async -> Bool {
    let targets = currentProjectScanTargets
    guard let usageSync, !targets.isEmpty else { return false }
    await usageSync.scanNow(projects: targets, presenter: .gallery)
    invalidateMenuBarData()
    await refreshMenuBarStats()
    return usageSync.isEmptyScanConfirmationPresented(by: .gallery)
      || usageSync.isCommandApprovalPresented(by: .gallery)
  }

  /// Project ▸ Choose Project… (⌃0): the title area's project picker.
  public func chooseProject() {
    gallery?.isProjectPickerPresented = true
  }

  /// Project ▸ Project Settings…: Settings ▸ Projects on the current project
  /// (the caller opens the window).
  /// Upload into resolved against today's projects.
  private var dropZoneUploadInto: DropZoneUploadInto {
    preferences.dropZoneUploadInto.resolved(projects: projects.map(\.slug))
  }

  /// The single source of the current project holds — the panel's picker is the current
  /// project — unless Upload into names a fixed target that still exists.
  private var dropZoneMirrorsCurrentProject: Bool {
    dropZoneUploadInto == .currentProject
  }

  /// Every appearance of the panel starts at the fixed target, if any.
  private func startDropZoneAppearance() {
    guard let zone = dropZone?.model else { return }
    switch dropZoneUploadInto {
    case .currentProject: zone.selectedProjectSlug = preferences.currentProjectSlug
    case .noProject: zone.selectedProjectSlug = nil
    case .project(let slug): zone.selectedProjectSlug = slug
    }
  }

  public func showCurrentProjectSettings() {
    projectSettings?.requestedSlug = preferences.currentProjectSlug
    settingsTab = .projects
  }

  /// After a restore, without a restart: everything that read the
  /// empty catalog reads it again — the same readers a finished scan and a
  /// settled upload refresh, plus the Settings pages.
  func reloadAfterCatalogRestore() async {
    catalogRestoreReloads += 1
    invalidateMenuBarData()
    async let settingsLoad: Void = projectSettings?.loadAsync() ?? ()
    async let zoneLoad: Void = dropZone?.model.loadProjectsAsync() ?? ()
    _ = await (settingsLoad, zoneLoad)
    if let gallery {
      await gallery.loadInitialData()
      await gallery.refreshSourcedProjects()
    }
    await backends?.load()
    gallery?.firstRun?.leave()
    await maintenance?.load()
    await usageSync?.loadProjects()
    await refreshRecentUploads(force: true)
  }

  /// File ▸ Import Catalog Backup…: the one restore, shown in the main
  /// window.
  public func importCatalogBackup() async {
    await backup?.beginRestore(presenter: .gallery)
  }

  /// File ▸ Export Catalog Backup…: Settings' Save Backup….
  public func exportCatalogBackup() async {
    await backup?.create()
  }

  /// Catalog Restored ▸ Open Backends, or Setup ▸ Open Settings…: Settings ▸
  /// Backends on that backend (the caller opens the window), optionally
  /// scrolled to a section.
  public func showBackendSettings(slug: String, section: BackendsModel.Section? = nil) {
    settingsTab = .backends
    if let backends {
      backends.requestedSection = section
      Task { await backends.select(slug) }
    }
  }

  /// Settings ▸ Projects without a backend: Settings ▸ Backends with New
  /// Backend open.
  func addBackendInSettings() {
    settingsTab = .backends
    backends?.beginAddition()
  }

  /// Selects Settings ▸ Backends on `slug` and opens or brings forward the
  /// Settings window (used by surfaces outside SwiftUI's `openSettings`
  /// environment, such as the floating Drop Zone panel).
  public func openBackendSettings(slug: String) {
    showBackendSettings(slug: slug)
    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  /// Builds the signed S3 GET fallback used by `OriginalDownloader` when a
  /// public URL serves stale bytes (checksum mismatch) after in-place optimize.
  nonisolated private static func makeSignedOriginalReader(
    database: DatabasePool,
    loadCredentials: @escaping @Sendable (Backend) throws -> BackendCredentials?
  ) -> OriginalDownloader.SignedReaderFactory {
    let session = OptimizeDryRun.uncachedSession()
    return { backendSlug in
      let backend = try await Task.detached {
        try CatalogConfiguration.backend(slug: backendSlug, in: database)
      }.value
      guard let credentials = try loadCredentials(backend) else {
        return nil
      }
      return S3ObjectInventory(backend: backend, credentials: credentials, session: session)
    }
  }

  /// Builds the signed S3 GET fallback used by `ThumbnailCache` when an
  /// asset's public URL fails to load.
  nonisolated private static func makeSignedThumbnailFallback(
    database: DatabasePool,
    loadCredentials: @escaping @Sendable (Backend) throws -> BackendCredentials?
  ) -> @Sendable (_ backendSlug: String, _ objectKey: String) async throws -> Data {
    { backendSlug, objectKey in
      let backend: Backend
      do {
        backend = try await Task.detached {
          try CatalogConfiguration.backend(slug: backendSlug, in: database)
        }.value
      } catch CatalogConfigurationError.backendNotFound {
        throw SignedThumbnailFallbackError.backendNotFound(backendSlug)
      }
      guard let credentials = try loadCredentials(backend) else {
        throw SignedThumbnailFallbackError.noCredentials(backendSlug: backendSlug)
      }
      let inventory = S3ObjectInventory(backend: backend, credentials: credentials)
      do {
        let stored = try await inventory.getObject(key: objectKey)
        return stored.data
      } catch ObjectReadError.notFound {
        throw SignedThumbnailFallbackError.missingObject
      } catch let S3UploaderError.http(statusCode, _) where statusCode == 403 {
        throw SignedThumbnailFallbackError.rejected403
      } catch let S3UploaderError.http(statusCode, _) where statusCode == 404 {
        throw SignedThumbnailFallbackError.missingObject
      } catch {
        throw SignedThumbnailFallbackError.other(error.localizedDescription)
      }
    }
  }

  /// Catalog Restored ▸ Locate…: Settings ▸ Projects on that project.
  public func showProjectSettings(slug: String) {
    projectSettings?.requestedSlug = slug
    settingsTab = .projects
  }

  /// Compress Images… (⇧⌘K): the batch window, empty or as it was left
  /// while preparing.
  public func showCompressImages() {
    batchCompress.show()
  }

  /// Opens the batch window with `urls` (files or folders) listed; with
  /// `start`, compressing begins at once.
  @discardableResult
  public func compressImages(_ urls: [URL], start: Bool = false) -> BatchCompressModel {
    batchCompress.open(urls: urls, start: start)
  }

  /// Window → Show Drop Zone: enable the zone (if off) and reveal the panel
  /// on demand, so the command is visible feedback rather than a silent flag.
  public func revealDropZone() {
    if !preferences.isDropZoneEnabled {
      preferences.isDropZoneEnabled = true
    }
    dropZone?.model.revealOnDemand()
  }

  /// Show Compress Zone: turn the compress zone on (if off) and reveal its
  /// panel on demand, the way Show Drop Zone does for the upload zone.
  public func revealCompressZone() {
    if !preferences.localCompress.isEnabled {
      preferences.localCompress.isEnabled = true
    }
    compressZone?.model.revealOnDemand()
  }

  /// Menu bar ▸ Show Compress Zone: like `revealCompressZone`, but the panel
  /// auto-hides after the configured delay as if a drag had brought it.
  public func showCompressZoneFromMenuBar() {
    if !preferences.localCompress.isEnabled {
      preferences.localCompress.isEnabled = true
    }
    compressZone?.model.presentFromMenuBar()
  }

  /// Menu bar ▸ Show Drop Zone: this run's cards if there are
  /// any, else the catalog's 10 newest by Library ▸ Recent's measure (last
  /// 30 days, newest first) as done cards. Enables the zone like ⌘⇧D does —
  /// the shown panel is a live drop target.
  public func showDropZoneFromMenuBar() async {
    guard let dropZone else { return }
    if !preferences.isDropZoneEnabled {
      preferences.isDropZoneEnabled = true
    }
    let zone = dropZone.model
    if zone.hasSessionUploads {
      zone.presentSession()
      return
    }
    // No gallery or a failed read still opens the panel as a live drop
    // target: the menu command must never fail silently.
    guard let gallery else {
      zone.presentRecent([], memberships: [:])
      return
    }
    var query = AssetQuery()
    query.limit = 10
    query.since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-30 * 24 * 3600))
    guard let page = try? await gallery.catalog.page(query) else {
      zone.presentRecent([], memberships: [:])
      return
    }
    let memberships =
      (try? await gallery.catalog.projectMemberships(
        assetIDs: page.items.compactMap(\.asset.id))) ?? [:]
    zone.presentRecent(page.items, memberships: memberships)
  }

  /// The database of the library that is open, or that should be.
  public var catalogURL: URL {
    openPath.map { URL(fileURLWithPath: $0) } ?? library?.catalogURL ?? DBLocation.locate()
  }

  func noteOpened(_ database: DatabasePool) {
    let path = DBLocation.path(of: database)
    openPath = path
    openFile = OpenCatalogFile(path: path)
  }

  /// File → Reveal Catalog in Finder.
  public func revealCatalogInFinder() {
    libraryPresenter.reveal(catalogURL)
  }
}
