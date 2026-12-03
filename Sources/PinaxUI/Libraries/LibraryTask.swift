import Foundation

/// What keeps Pinax from switching libraries: it would be cut off, or lost.
/// In the order in which one is named when there are several.
public enum LibraryTask: Equatable, Sendable {
  case uploading
  case downloading
  /// nil while no project is being read yet.
  case scanning(project: String?)
  case movingDomain
  case movingExternalImages
  case optimizing
  case recoveringOptimization
  case deleting
  case importingExternalImages
  case importingFromPicGo
  case reindexing
  case importingFromBucket
  case checkingMissingObjects
  case findingUnreferencedObjects
  case savingBackup
  case restoringBackup
  case checkingConnection
  /// These two wait for the user.
  case dropZoneReview
  case externalMigrationReady

  /// "uploading images"; nil for what waits for the user.
  public var phrase: String? {
    switch self {
    case .uploading: "uploading images"
    case .downloading: "downloading originals"
    case let .scanning(project): project.map { "scanning “\($0)”" } ?? "scanning projects"
    case .movingDomain: "moving links to a new domain"
    case .movingExternalImages: "moving external images"
    case .optimizing: "optimizing images"
    case .recoveringOptimization: "finishing an interrupted optimization"
    case .deleting: "deleting images"
    case .importingExternalImages: "importing external images"
    case .importingFromPicGo: "importing from PicGo"
    case .reindexing: "reindexing a bucket"
    case .importingFromBucket: "importing from a bucket"
    case .checkingMissingObjects: "checking for missing objects"
    case .findingUnreferencedObjects: "looking for unreferenced objects"
    case .savingBackup: "saving a backup"
    case .restoringBackup: "restoring a backup"
    case .checkingConnection: "checking a connection"
    case .dropZoneReview, .externalMigrationReady: nil
    }
  }

  public var message: String {
    switch self {
    case .dropZoneReview:
      "Images are waiting in the Drop Zone. Upload or remove them first."
    case .externalMigrationReady:
      "An external image migration is ready. Apply or cancel it first."
    default:
      "Pinax is \(phrase ?? "busy"). Try again when it's done."
    }
  }
}

/// The models that run tasks, and what they are all doing.
@MainActor
struct LibraryTaskSources {
  var gallery: GalleryModel?
  var dropZone: DropZoneModel?
  var usageSync: UsageSyncModel?
  var optimize: OptimizeModel?
  var backup: BackupModel?
  var backends: BackendsModel?
  var projectNames: [String: String] = [:]

  var tasks: [LibraryTask] {
    var tasks: [LibraryTask] = []
    func add(_ task: LibraryTask, if isRunning: Bool?) {
      if isRunning == true { tasks.append(task) }
    }
    let externals = gallery?.externals
    let lock = gallery?.migrationLock
    add(.uploading, if: dropZone?.isUploading)
    add(.downloading, if: gallery?.isDownloading)
    if let scan { tasks.append(scan) }
    add(.movingDomain, if: lock?.owner == .domain)
    add(
      .movingExternalImages,
      if: externals?.isMigrating == true || lock?.owner == .externals
        || lock?.externalWork() == true)
    add(
      .optimizing,
      if: optimize?.isMeasuring == true || optimize?.isApplying == true || lock?.owner == .optimize)
    add(.recoveringOptimization, if: optimize?.isRecovering)
    add(.deleting, if: gallery?.isDeletionBusy)
    add(.importingExternalImages, if: externals?.isImporting)
    add(
      .importingFromPicGo,
      if: backends?.isImportingPicGo == true || gallery?.firstRun?.isImportingPicGo == true)
    add(.reindexing, if: backends?.isReindexing)
    add(.importingFromBucket, if: backends?.unreferenced.isImporting)
    add(.checkingMissingObjects, if: backends?.missingObjects.isRunning)
    add(.findingUnreferencedObjects, if: backends?.unreferenced.isFinding)
    add(.savingBackup, if: backup?.isCreating)
    add(.restoringBackup, if: backup?.isRestoring)
    add(.checkingConnection, if: isChangingBackend)
    add(.dropZoneReview, if: dropZone?.isReviewing)
    if case .ready? = externals?.migrationStatus { tasks.append(.externalMigrationReady) }
    return tasks
  }

  private var scan: LibraryTask? {
    guard let usageSync else { return nil }
    let slug: String?
    if case let .running(project, _)? = usageSync.scanActivity {
      slug = project
    } else {
      slug = usageSync.commandTests.first { $0.value.outcome == .running }?.key.project
      guard usageSync.isSyncing || slug != nil else { return nil }
    }
    return .scanning(project: slug.map { projectNames[$0] ?? $0 })
  }

  /// A connection check, or the saving that follows one: cut off there, a
  /// Keychain item could be left without its backend.
  private var isChangingBackend: Bool {
    let setups = [gallery?.firstRun?.setup, backends?.addition].compactMap { $0 }
    if setups.contains(where: { $0.isRunning }) { return true }
    guard let backends else { return false }
    return backends.isSavingCredentials || backends.isSavingConnection
      || backends.isDeletingBackend
  }
}

extension BackendSetupModel {
  var isRunning: Bool {
    if case .running? = check { return true }
    return isSaving
  }
}
