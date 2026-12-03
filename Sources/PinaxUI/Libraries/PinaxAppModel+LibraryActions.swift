import CatalogCore
import Foundation

/// A library on this Mac's list, as the menu and Settings show it. Reading it
/// takes no look at the disk.
public struct ListedLibrary: Identifiable, Equatable, Sendable {
  public let id: Library.ID
  public let name: String
  public let catalogURL: URL
  /// The last two folders its own folder is in.
  public let place: [String]

  init(_ library: Library, isDefault: Bool) {
    id = library.id
    name = library.name
    catalogURL = library.catalogURL
    // The default one's folder is the app's own.
    place = isDefault ? ["Application Support"] : Self.place(of: library.catalogURL)
  }

  /// Where a library's folder is, without the user's name.
  static func place(
    of catalogURL: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> [String] {
    let folders = catalogURL.deletingLastPathComponent().deletingLastPathComponent()
      .standardizedFileURL.pathComponents
    let home = home.standardizedFileURL.pathComponents
    if folders.starts(with: home) {
      let below = folders.dropFirst(home.count)
      return below.isEmpty ? ["~"] : Array(below.suffix(2))
    }
    let below = folders.dropFirst()
    return below.isEmpty ? ["/"] : Array(below.suffix(2))
  }

  /// What the menu calls them: with the folder where two have one name.
  static func menuTitles(_ libraries: [ListedLibrary]) -> [Library.ID: String] {
    let sameName = Dictionary(grouping: libraries, by: \.name)
    return Dictionary(
      uniqueKeysWithValues: libraries.map { library in
        let isShared = (sameName[library.name]?.count ?? 0) > 1
        return (
          library.id, isShared ? "\(library.name) — \(library.place.last ?? "")" : library.name
        )
      })
  }
}

/// The open library's numbers in Settings.
struct LibraryCounts: Equatable {
  let images: Int
  let backends: Int
}

/// The page that says why no library is open.
enum LibraryNotOpenAction: Equatable {
  case tryAgain, locate, showInFinder, openAnother, openDefault

  var title: String {
    switch self {
    case .tryAgain: "Try Again"
    case .locate: "Locate…"
    case .showInFinder: "Show in Finder"
    case .openAnother: "Open Another…"
    case .openDefault: "Open Default Library"
    }
  }
}

// MARK: - What is shown

extension PinaxAppModel {
  /// The list's entry of this process's library, open or not; nil under
  /// `PINAX_DB`.
  public var currentLibraryID: Library.ID? { library?.libraryID }

  public var isLibrarySetByEnvironment: Bool { library?.isSetByEnvironment == true }

  /// The library's name where it matters that there are others: the Drop Zone
  /// and the menu bar.
  public var panelLibraryName: String? {
    guard library != nil else { return nil }
    return listedLibraries.count >= (isLibrarySetByEnvironment ? 1 : 2) ? libraryName : nil
  }

  /// New Library…, Open Library… and Switch Library. They stay on while
  /// something runs, and then say so.
  var canChooseLibrary: Bool {
    switchingUnavailable == nil && openState != .failed(.previousStillClosing)
  }

  var libraryNotOpenActions: [LibraryNotOpenAction] {
    guard case let .failed(failure) = openState else { return [] }
    if failure == .previousStillClosing { return [.tryAgain] }
    var actions: [LibraryNotOpenAction] = [.tryAgain]
    if failure == .problem(.missing) {
      // Only an entry of the list can be given another place.
      if listedLibraries.contains(where: { $0.id == currentLibraryID }) { actions.append(.locate) }
    } else if library?.isUnknown != true {
      actions.append(.showInFinder)
    }
    guard !isLibrarySetByEnvironment else { return actions }
    actions.append(.openAnother)
    if offersDefaultLibrary { actions.append(.openDefault) }
    return actions
  }

  /// Reads the list again and tells everything that shows a name from it.
  func refreshLibraries() {
    if let list = library?.list {
      listedLibraries = ((try? list.libraries()) ?? []).map {
        ListedLibrary($0, isDefault: list.isDefault($0))
      }
    }
    gallery?.libraryName = libraryName
    dropZone?.model.libraryName = panelLibraryName
  }

  /// Settings › Libraries: which files are there, and the open library's
  /// counts. No other database is opened.
  func refreshLibraryPage() async {
    refreshLibraries()
    let openID = openState == .open ? currentLibraryID : nil
    let listed = listedLibraries.filter { $0.id != openID }
    missingLibraries = await Task.detached {
      Set(listed.filter { !LibraryList.isFile($0.catalogURL.path) }.map(\.id))
    }.value
    await refreshLibraryCounts()
  }

  private func refreshLibraryCounts() async {
    guard openState == .open, !isLibrarySetByEnvironment, let catalog = gallery?.catalog,
      let stats = try? await catalog.overviewStats(project: nil, calendar: .current),
      let backends = try? await catalog.domainBackends()
    else { return }
    libraryCounts = LibraryCounts(images: stats.assets.count, backends: backends.count)
  }
}

// MARK: - What the menu, Settings and the windows do

extension PinaxAppModel {
  /// One of these at a time: the app goes on behind an alert or a panel.
  private func presentingLibraries(_ work: () async -> Void) async {
    guard !isPresentingLibraries else { return }
    isPresentingLibraries = true
    defer { isPresentingLibraries = false }
    await work()
  }

  /// Opens the library and asks what that takes.
  func startAndAsk() async {
    await start()
    await presentingLibraries { await askToOpen() }
  }

  private func askToOpen() async {
    while case let .confirming(confirmation) = openState {
      if await libraryPresenter.ask(LibraryAlert(confirmation, name: libraryName)) {
        await confirmOpening()
      } else {
        declineOpening()
      }
    }
  }

  /// The page's Try Again.
  func tryOpeningAgain() async {
    await presentingLibraries {
      await retryOpening()
      await askToOpen()
    }
  }

  func performLibraryNotOpen(_ action: LibraryNotOpenAction) async {
    switch action {
    case .tryAgain: await tryOpeningAgain()
    case .locate: if let id = currentLibraryID { await locateLibrary(id) }
    case .showInFinder: revealCatalogInFinder()
    case .openAnother: await openLibraryFromPanel()
    case .openDefault:
      guard let list = library?.list else { return }
      await presentingLibraries { await open(at: list.defaultCatalogURL) }
    }
  }

  /// New Library…
  func newLibrary() async {
    await presentingLibraries {
      guard let list = library?.list, await !isSwitchRefused() else { return }
      let former = list.newLibraryFolder
      var folder = former ?? Self.picturesFolder
      var name = "New Library"
      while let url = await libraryPresenter.chooseNewLibrary(name: name, in: folder) {
        name = url.lastPathComponent
        folder = url.deletingLastPathComponent()
        // Before the switch, which ends this process.
        list.newLibraryFolder = folder
        switch await createLibrary(at: url) {
        case .relaunching: return
        case let .createdOnly(refusal):
          _ = await libraryPresenter.ask(LibraryAlert(refusal, name: name))
          return
        case let .cannotSwitch(refusal):
          list.newLibraryFolder = former
          _ = await libraryPresenter.ask(LibraryAlert(refusal, name: name))
          return
        case let .refused(refusal):
          list.newLibraryFolder = former
          guard await libraryPresenter.ask(LibraryAlert(refusal, name: name)) else { return }
        }
      }
    }
  }

  private static var picturesFolder: URL {
    FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser
  }

  /// Open Library… and Open Another…
  func openLibraryFromPanel() async {
    await presentingLibraries {
      guard await !isSwitchRefused(),
        let url = await libraryPresenter.chooseLibrary(title: "Open Library", prompt: "Open")
      else { return }
      await open(at: url)
    }
  }

  /// Switch Library, and Settings' Switch. The open library stays as it is;
  /// the one that could not be opened is tried again.
  func switchToLibrary(_ id: Library.ID) async {
    guard id != currentLibraryID || openState != .open else { return }
    await presentingLibraries { await openListed(id) }
  }

  /// Asked before a panel, so that nobody chooses a name in vain.
  private func isSwitchRefused() async -> Bool {
    guard let refusal = switchRefusal else { return false }
    _ = await libraryPresenter.ask(LibraryAlert(refusal, name: libraryName))
    return true
  }

  private func open(at url: URL) async {
    if let listed = listedLibrary(at: url) {
      await openListed(listed.id)
      return
    }
    let name = libraryName(at: url)
    let isMissing = await settle(name: name) { await openLibrary(at: url, confirmed: $0) }
    if isMissing,
      let chosen = await libraryPresenter.chooseLibrary(
        title: Self.locateTitle(name), prompt: "Choose")
    {
      await open(at: chosen)
    }
  }

  private func openListed(_ id: Library.ID) async {
    let name = listedLibraries.first { $0.id == id }?.name ?? ""
    while await settle(name: name, { await switchLibrary(to: id, confirmed: $0) }) {
      guard await locate(id) else { return }
    }
  }

  /// Asks what opening takes until it opens, is refused or is called off.
  /// true: the library is not there, and the user wants to locate it.
  private func settle(
    name: String, _ attempt: ([LibraryConfirmation]) async -> LibrarySwitchOutcome
  ) async -> Bool {
    var confirmed: [LibraryConfirmation] = []
    while true {
      switch await attempt(confirmed) {
      case .relaunching: return false
      case .alreadyCurrent:
        await askToOpen()
        libraryPresenter.activateApp()
        openGalleryWindow?()
        return false
      case let .needsConfirmation(confirmation):
        guard await libraryPresenter.ask(LibraryAlert(confirmation, name: name)) else {
          return false
        }
        confirmed.append(confirmation)
      case let .refused(refusal):
        let goesOn = await libraryPresenter.ask(LibraryAlert(refusal, name: name))
        return goesOn && refusal == .problem(.missing)
      }
    }
  }

  // MARK: - Changing the list

  /// Locate…: changes a library's place and opens nothing but the library
  /// that this process could not open.
  func locateLibrary(_ id: Library.ID) async {
    await presentingLibraries {
      guard await locate(id) else { return }
      if id == currentLibraryID, case .failed = openState {
        await retryOpening()
        await askToOpen()
      }
      await refreshLibraryPage()
    }
  }

  private static func locateTitle(_ name: String) -> String { "Locate “\(name)”" }

  /// Whether the library now has a place where it can be opened.
  private func locate(_ id: Library.ID) async -> Bool {
    guard let list = library?.list, let entry = (try? list.libraries())?.first(where: { $0.id == id })
    else { return false }
    switch await Task.detached(operation: { list.location(of: entry) }).value {
    // Its drive is back.
    case .found: return true
    case let .moved(url):
      let place = ListedLibrary.place(of: url).last ?? ""
      if await libraryPresenter.ask(.useMoved(entry.name, place: place)) {
        return await relocate(entry, to: url) == .done
      }
    case .missing: break
    }
    while let url = await libraryPresenter.chooseLibrary(
      title: Self.locateTitle(entry.name), prompt: "Choose")
    {
      switch await relocate(entry, to: url) {
      case .done: return true
      case .cancelled: return false
      case .chooseAgain: continue
      }
    }
    return false
  }

  private enum Relocation { case done, cancelled, chooseAgain }

  private func relocate(_ entry: Library, to url: URL) async -> Relocation {
    var confirmed: [LibraryConfirmation] = []
    while true {
      switch await relocateLibrary(entry.id, to: url, confirmed: confirmed) {
      case .relocated: return .done
      case let .needsConfirmation(confirmation):
        guard await libraryPresenter.ask(LibraryAlert(confirmation, name: entry.name)) else {
          return .cancelled
        }
        confirmed.append(confirmation)
      case let .refused(problem):
        let goesOn = await libraryPresenter.ask(
          LibraryAlert(problem, name: libraryName(at: url)))
        return goesOn && problem == .missing ? .chooseAgain : .cancelled
      }
    }
  }

  func renameLibrary(_ id: Library.ID) async {
    await presentingLibraries {
      guard let listed = listedLibraries.first(where: { $0.id == id }),
        let name = await libraryPresenter.askName(.rename(listed.name), current: listed.name)
      else { return }
      try? library?.list.rename(id, to: name)
      refreshLibraries()
    }
  }

  func canRemoveLibrary(_ id: Library.ID) -> Bool { id != currentLibraryID }

  func removeLibrary(_ id: Library.ID) async {
    await presentingLibraries {
      guard canRemoveLibrary(id), let listed = listedLibraries.first(where: { $0.id == id }),
        await libraryPresenter.ask(.remove(listed.name))
      else { return }
      try? library?.list.remove(id, includingCurrent: isLibrarySetByEnvironment)
      refreshLibraries()
    }
  }

  func showLibraryInFinder(_ id: Library.ID) {
    guard let listed = listedLibraries.first(where: { $0.id == id }) else { return }
    libraryPresenter.reveal(listed.catalogURL)
  }
}
