import CatalogCore
import Foundation
import GRDB

// MARK: - Opening this process's library

extension PinaxAppModel {
  /// Why the library is not open, in words; nil while it is or may still be.
  public var openError: String? {
    guard case let .failed(failure) = openState else { return nil }
    return failure.message(libraryName)
  }

  /// As listed; a library that is not goes by its folder. Read by views, so
  /// it takes no look at the disk.
  public var libraryName: String {
    guard let library else { return folderName(of: catalogURL) }
    return listedLibraries.first { $0.id == library.libraryID }?.name
      ?? name(forUnlisted: library.catalogURL)
  }

  /// What to call the library at a chosen folder or database, for a refusal
  /// or a question about it.
  public func libraryName(at url: URL) -> String {
    listedLibrary(at: url)?.name
      ?? name(forUnlisted: DBLocation.databaseURL(inLibrary: url))
  }

  func listedLibrary(at url: URL) -> Library? {
    let hash = DBLocation.pathHash(of: DBLocation.databaseURL(inLibrary: url).path)
    return (try? library?.list.libraries())?.first { DBLocation.pathHash(of: $0.path) == hash }
  }

  private func name(forUnlisted url: URL) -> String {
    url.path == library?.list.defaultCatalogURL.path && library?.isSetByEnvironment == false
      ? "Default" : folderName(of: url)
  }

  private func folderName(of url: URL) -> String {
    url.deletingLastPathComponent().lastPathComponent
  }

  /// Try Again: looks at the library anew, at the place the list now has.
  public func retryOpening() async {
    guard case .failed = openState, !isSwitching else { return }
    await reopen(confirmed: [])
  }

  /// Goes on with the opening that stopped at `openState`'s question.
  public func confirmOpening() async {
    guard case let .confirming(confirmation) = openState, !isSwitching else { return }
    library?.preferences.accept([confirmation], at: catalogURL)
    await reopen(confirmed: [confirmation])
  }

  public func declineOpening() {
    guard case let .confirming(confirmation) = openState else { return }
    openState = .failed(.declined(confirmation))
  }

  private func reopen(confirmed: [LibraryConfirmation]) async {
    openState = .opening
    if let library, let id = library.libraryID,
      let listed = (try? library.list.libraries())?.first(where: { $0.id == id })
    {
      self.library = library.list.session(for: listed)
    }
    let task = Task { await openLibrary(confirmed: confirmed) }
    openingTask = task
    await task.value
  }

  func openLibrary(confirmed: [LibraryConfirmation]) async {
    if let previousInstance, await !previousInstance.waitForExit() {
      openState = .failed(.previousStillClosing)
      return
    }
    do {
      let database: DatabasePool
      if let databaseOpener {
        database = try databaseOpener()
      } else {
        var creates = false
        if let library {
          switch await check(library, confirmed: confirmed) {
          case let .stop(state):
            openState = state
            return
          case .create: creates = true
          case .open: break
          }
        }
        let url = catalogURL
        let shouldCreate = creates
        database = try await Task.detached(priority: .userInitiated) {
          try Self.openCatalog(at: url, createIfNeeded: shouldCreate)
        }.value
      }
      noteOpened(database)
      let noteOpenedTask: Task<Void, Never>?
      if let library {
        library.preferences.forgetAcceptedUpgrade()
        refreshLibraries()
        noteOpenedTask = Task.detached(priority: .utility) {
          try? library.list.noteOpened(library)
        }
      } else {
        noteOpenedTask = nil
      }
      await load(database)
      await noteOpenedTask?.value
      if library != nil { refreshLibraries() }
      openState = .open
    } catch {
      openState = .failed(.problem(LibraryProblem(error)))
    }
  }

  private enum StartupCheck {
    case open, create
    case stop(LibraryOpenState)
  }

  private func check(
    _ library: LibrarySession, confirmed: [LibraryConfirmation]
  ) async -> StartupCheck {
    if case let .unknown(error) = library.origin {
      return .stop(.failed(.problem(.other(error.localizedDescription))))
    }
    guard let inspection = await inspect(library.catalogURL) else { return .open }
    if let problem = LibraryProblem(inspection.condition) {
      guard problem == .missing, library.origin == .firstLaunch,
        Self.isAbsent(library.catalogURL)
      else {
        return .stop(.failed(.problem(problem)))
      }
      return .create
    }
    // Versions without a list opened the default library without asking.
    if library.origin != .firstLaunch,
      let confirmation = inspection.confirmation(
        confirmed: confirmed, preferences: library.preferences)
    {
      return .stop(.confirming(confirmation))
    }
    return .open
  }

  /// Whether nothing is there at all. A symbolic link that leads nowhere, on
  /// the way or at the end, may lead to a library on a drive not connected.
  private static func isAbsent(_ url: URL) -> Bool {
    var url = url
    while url.path != "/", !FileManager.default.fileExists(atPath: url.path) {
      var info = stat()
      if lstat(url.path, &info) == 0 { return false }
      url.deleteLastPathComponent()
    }
    return true
  }

  /// The only way to look at a library from here: nil for the one that is
  /// open, whatever the path to it looks like.
  private func inspect(_ url: URL) async -> LibraryInspection? {
    if openFile?.isSame(as: url) == true { return nil }
    let inspect = libraryChecks.inspect
    return await Task.detached { inspect(url) }.value
  }
}

// MARK: - Switching to another one

extension PinaxAppModel {
  /// Everything that keeps Pinax from switching, the first to name first.
  public var runningTasks: [LibraryTask] {
    LibraryTaskSources(
      gallery: gallery, dropZone: dropZone?.model, usageSync: usageSync, optimize: optimize,
      backup: backup, backends: backends,
      projectNames: Dictionary(projects.map { ($0.slug, $0.name) }) { first, _ in first }
    ).tasks
  }

  /// Why New, Open and Switch are not available at all, whatever runs.
  public var switchingUnavailable: LibrarySwitchRefusal? {
    library?.isSetByEnvironment == false ? nil : .setByEnvironment
  }

  /// What refuses a switch right now, for asking before a panel opens.
  public var switchRefusal: LibrarySwitchRefusal? {
    if let switchingUnavailable { return switchingUnavailable }
    if isSwitching { return .switching }
    if openState == .failed(.previousStillClosing) { return .previousStillClosing }
    return runningTasks.first.map { .busy($0) }
  }

  /// Whether the page that says why nothing is open offers the default
  /// library; `openLibrary(at: library.list.defaultCatalogURL)` goes there.
  public var offersDefaultLibrary: Bool {
    guard let library, !library.isSetByEnvironment else { return false }
    let url = library.list.defaultCatalogURL
    return DBLocation.pathHash(of: url.path) != DBLocation.pathHash(of: library.catalogURL.path)
      && FileManager.default.fileExists(atPath: url.path)
  }

  /// Switch Library: to a listed one.
  /// - Parameter confirmed: what `needsConfirmation` asked about this library
  ///   and the user agreed to.
  public func switchLibrary(
    to id: Library.ID, confirmed: [LibraryConfirmation] = []
  ) async -> LibrarySwitchOutcome {
    guard let list = library?.list, let target = (try? list.libraries())?.first(where: { $0.id == id })
    else {
      return .refused(
        switchingUnavailable ?? .failed(LibraryListError.notListed.localizedDescription))
    }
    return await openLibrary(databaseURL: target.catalogURL, confirmed: confirmed)
  }

  /// Open Library…: a folder or a database file. It is listed once every
  /// check has passed.
  public func openLibrary(
    at url: URL, confirmed: [LibraryConfirmation] = []
  ) async -> LibrarySwitchOutcome {
    if Self.isFolderWithoutLibrary(url), switchRefusal == nil {
      return .refused(.problem(.notLibrary))
    }
    return await openLibrary(
      databaseURL: DBLocation.databaseURL(inLibrary: url), confirmed: confirmed)
  }

  /// A folder that is there and has no library, which is not a missing one.
  private static func isFolderWithoutLibrary(_ url: URL) -> Bool {
    var isFolder: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
      && isFolder.boolValue
      && !FileManager.default.fileExists(atPath: DBLocation.databaseURL(inLibrary: url).path)
  }

  private func openLibrary(
    databaseURL url: URL, confirmed: [LibraryConfirmation]
  ) async -> LibrarySwitchOutcome {
    await switching { list in
      if openFile?.isSame(as: url) == true { return .alreadyCurrent }
      if openFile == nil, let library,
        DBLocation.pathHash(of: library.catalogURL.path) == DBLocation.pathHash(of: url.path)
      {
        // The one that did not open: no other process is needed for it.
        if case .confirming = openState { return .alreadyCurrent }
        isSwitching = false
        await retryOpening()
        return .alreadyCurrent
      }
      if let task = runningTasks.first { return .refused(.busy(task)) }
      guard let inspection = await inspect(url) else { return .alreadyCurrent }
      if let problem = LibraryProblem(inspection.condition) { return .refused(.problem(problem)) }
      let listed = (try? list.libraries())?.first {
        DBLocation.pathHash(of: $0.path) == DBLocation.pathHash(of: url.path)
      }
      let preferences = listed.map { list.session(for: $0).preferences }
      if let confirmation = inspection.confirmation(confirmed: confirmed, preferences: preferences) {
        return .needsConfirmation(confirmation)
      }
      return await relaunch(list) {
        let library = try list.register(url)
        list.session(for: library).preferences.accept(confirmed, at: url)
        return library
      }
    } refused: { .refused($0) }
  }

  /// New Library…: creates `folder` with an empty library in it, then
  /// switches to it. Whatever is at that path already stays as it is.
  public func createLibrary(at folder: URL) async -> LibraryCreationOutcome {
    let folder = folder.standardizedFileURL
    return await switching { list in
      if let task = runningTasks.first { return .cannotSwitch(.busy(task)) }
      let url = folder.appendingPathComponent("catalog.sqlite", isDirectory: false)
      let hazard = libraryChecks.hazard
      if let hazard = await Task.detached(operation: { hazard(url) }).value {
        return .refused(.hazard(hazard))
      }
      var isCreated = false
      var refusal: LibraryCreationRefusal?
      // Created between the last look at the tasks and the relaunch, without
      // a pause in which one could start.
      let outcome = await relaunch(list) {
        do {
          try Self.createLibrary(in: folder, at: url)
        } catch let error as LibraryCreationError {
          refusal = error.refusal
          throw error
        }
        isCreated = true
        return try list.register(url)
      }
      switch outcome {
      case .relaunching: return .relaunching
      case let .refused(reason):
        if let refusal { return .refused(refusal) }
        return isCreated ? .createdOnly(reason) : .cannotSwitch(reason)
      case .alreadyCurrent, .needsConfirmation: return .cannotSwitch(.switching)
      }
    } refused: { .cannotSwitch($0) }
  }

  /// Locate…: where a listed library is now. Only its path changes, after the
  /// checks that opening has; nothing is switched. For the library that this
  /// process could not open, `retryOpening` then goes on.
  public func relocateLibrary(
    _ id: Library.ID, to url: URL, confirmed: [LibraryConfirmation] = []
  ) async -> LibraryRelocationOutcome {
    guard let list = library?.list else {
      return .refused(.other(LibraryListError.notListed.localizedDescription))
    }
    if Self.isFolderWithoutLibrary(url) { return .refused(.notLibrary) }
    let url = DBLocation.databaseURL(inLibrary: url)
    // The open library, perhaps under the entry of a missing one, or moved
    // while it is open: its own entry must not change under it.
    guard let inspection = await inspect(url) else {
      return .refused(.other(LibraryListError.pathInUse(name: libraryName).localizedDescription))
    }
    if let problem = LibraryProblem(inspection.condition) { return .refused(problem) }
    let listed = (try? list.libraries())?.first { $0.id == id }
    let preferences = listed.map { list.session(for: $0).preferences }
    if let confirmation = inspection.confirmation(confirmed: confirmed, preferences: preferences) {
      return .needsConfirmation(confirmation)
    }
    do {
      try list.relocate(id, to: url)
      preferences?.accept(confirmed, at: url)
      refreshLibraries()
      return .relocated
    } catch {
      return .refused(.other(error.localizedDescription))
    }
  }

  // MARK: - The steps

  /// Runs one switch at a time, and none before this process has settled on
  /// its own library.
  private func switching<Outcome>(
    _ work: (LibraryList) async -> Outcome, refused: (LibrarySwitchRefusal) -> Outcome
  ) async -> Outcome {
    guard let list = library?.list, switchingUnavailable == nil else {
      return refused(.setByEnvironment)
    }
    guard !isSwitching else { return refused(.switching) }
    isSwitching = true
    defer { if !isRelaunching { isSwitching = false } }
    await openingTask?.value
    if openState == .failed(.previousStillClosing) { return refused(.previousStillClosing) }
    return await work(list)
  }

  /// Stops the automatic scans, looks at the tasks again, makes `target` the
  /// current library and starts the process that opens it. On any refusal
  /// the former one is current again and the scans go on.
  private func relaunch(
    _ list: LibraryList, target: () throws -> Library
  ) async -> LibrarySwitchOutcome {
    autoScan?.pause()
    if let task = runningTasks.first {
      autoScan?.resume()
      return .refused(.busy(task))
    }
    let former = list.currentID
    defer { refreshLibraries() }
    do {
      try list.setCurrent(try target().id)
      list.synchronize()
      isRelaunching = true
      try await relauncher.launch()
    } catch {
      isRelaunching = false
      list.restoreCurrent(former)
      autoScan?.resume()
      return .refused(.failed(error.localizedDescription))
    }
    // Starting the process took a moment, and the user may have used it. The
    // new one waits.
    while runningTasks.contains(where: { $0.phrase != nil }) {
      try? await Task.sleep(for: .milliseconds(50))
    }
    relauncher.terminate()
    return .relaunching
  }

  private struct LibraryCreationError: LocalizedError {
    let refusal: LibraryCreationRefusal
    var errorDescription: String? { refusal.message }
  }

  private static func createLibrary(in folder: URL, at url: URL) throws {
    do {
      // Fails for anything that is there, also if it appeared just now.
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    } catch let error as CocoaError where error.code == .fileWriteFileExists {
      throw LibraryCreationError(refusal: .alreadyExists)
    } catch {
      throw LibraryCreationError(refusal: .failed(error.localizedDescription))
    }
    do {
      try openCatalog(at: url, createIfNeeded: true).close()
    } catch {
      // Only what was just created; `rmdir` leaves a folder with anything else.
      for suffix in ["", "-wal", "-shm"] { unlink(url.path + suffix) }
      rmdir(folder.path)
      throw LibraryCreationError(refusal: .failed(error.localizedDescription))
    }
  }
}
