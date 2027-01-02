import AppKit
import CatalogCore
import Foundation
import Testing

@testable import PinaxUI

/// Answers in place of the alerts and panels, and remembers them.
@MainActor
final class FakeLibraryPresenter: LibraryPresenting {
  /// The next alerts' answers; without one it is the button Escape presses.
  var answers: [Bool] = []
  var names: [String] = []
  /// The next panels' choices; without one they are cancelled.
  var choices: [URL] = []
  private(set) var alerts: [LibraryAlert] = []
  private(set) var newPanels: [(name: String, folder: URL)] = []
  private(set) var openPanels: [String] = []
  private(set) var revealed: [URL] = []
  private(set) var activations = 0

  var titles: [String] { alerts.map(\.title) }

  private func next<T>(_ values: inout [T]) -> T? { values.isEmpty ? nil : values.removeFirst() }

  func ask(_ alert: LibraryAlert) async -> Bool {
    alerts.append(alert)
    return next(&answers) ?? false
  }
  func askName(_ alert: LibraryAlert, current: String) async -> String? {
    alerts.append(alert)
    return next(&names)
  }
  func chooseNewLibrary(name: String, in folder: URL) async -> URL? {
    newPanels.append((name, folder))
    return next(&choices)
  }
  func chooseLibrary(title: String, prompt: String) async -> URL? {
    openPanels.append("\(title) / \(prompt)")
    return next(&choices)
  }
  func reveal(_ url: URL) { revealed.append(url) }
  func activateApp() { activations += 1 }
}

@Suite struct LibraryAlertTests {
  @Test("Each question has its words and buttons; places are asked about with Cancel first")
  func questions() {
    func expect(_ alert: LibraryAlert, _ title: String, _ message: String, _ buttons: [String]) {
      #expect(alert.title == title)
      #expect(alert.message == message)
      #expect(alert.buttons == buttons)
    }
    let name = "Blog Archive"
    expect(
      LibraryAlert(.upgrade(pendingMigrations: ["v9"]), name: name), "Upgrade “Blog Archive”?",
      "Older versions of Pinax won't be able to open it.", ["Upgrade and Open", "Cancel"])
    expect(
      LibraryAlert(.location(.synced(.iCloudDrive)), name: name), "“Blog Archive” is in iCloud Drive",
      "Syncing can damage it, even with Keep Downloaded on.", ["Cancel", "Open Anyway"])
    expect(
      LibraryAlert(.location(.networkVolume), name: name), "“Blog Archive” is on a network drive",
      "Using it there can damage it.", ["Cancel", "Open Anyway"])
    expect(
      .rename(name), "Rename “Blog Archive”", "Only the name in Pinax changes.",
      ["Rename", "Cancel"])
    expect(
      .remove(name), "Remove “Blog Archive” from the list?", "Its files stay where they are.",
      ["Remove", "Cancel"])
    expect(
      .useMoved(name, place: "Documents"), "Use “Blog Archive” in Documents?",
      "It was moved there.", ["Use", "Cancel"])
  }

  @Test("A refusal only has OK, unless there is another file or place to choose")
  func refusals() {
    let problems: [LibraryProblem] = [
      .newer, .notLibrary, .readOnlyFolder, .readOnlyFile(name: "old.sqlite"), .other("No."),
    ]
    for problem in problems {
      let alert = LibraryAlert(LibrarySwitchRefusal.problem(problem), name: "X")
      #expect(alert.title == "Can't Open “X”")
      #expect(alert.buttons == ["OK"])
    }
    #expect(LibraryAlert(.readOnlyFile(name: "old.sqlite"), name: "X").message == "Its old.sqlite is read-only.")
    let missing = LibraryAlert(LibrarySwitchRefusal.problem(.missing), name: "X")
    #expect(missing.title == "Can't Find “X”")
    #expect(missing.buttons == ["Locate…", "Cancel"])
    let busy = LibraryAlert(LibrarySwitchRefusal.busy(.uploading), name: "X")
    #expect(busy.title == "Can't Switch Libraries Now")
    #expect(busy.message == "Pinax is uploading images. Try again when it's done.")
    #expect(busy.buttons == ["OK"])

    let again: [LibraryCreationRefusal] = [
      .hazard(.synced(.iCloudDrive)), .hazard(.synced(nil)), .hazard(.networkVolume), .alreadyExists,
    ]
    #expect(
      again.map { LibraryAlert($0, name: "X").title } == [
        "Can't Create a Library in iCloud Drive", "Can't Create a Library in a Synced Folder",
        "Can't Create a Library on a Network Drive", "“X” Already Exists",
      ])
    for refusal in again {
      #expect(LibraryAlert(refusal, name: "X").buttons == ["Choose Another…", "Cancel"])
    }
    #expect(LibraryAlert(LibraryCreationRefusal.failed("No."), name: "X").buttons == ["OK"])
  }

  @Test("Return presses the first button, also when that is Cancel")
  @MainActor func defaultButton() {
    let alert = LibraryPresenter.make(
      LibraryAlert(.location(.networkVolume), name: "X"))
    #expect(alert.buttons.map(\.title) == ["Cancel", "Open Anyway"])
    #expect(alert.buttons[0].keyEquivalent == "\r")
    #expect(alert.buttons[1].keyEquivalent != "\r")
  }
}

@MainActor
@Suite struct LibraryInterfaceTests {
  /// The default library open, and the others listed.
  private func withApp(
    _ body: (SwitchFixture, PinaxAppModel, Library) async throws -> Void
  ) async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, other) = try await fixture.openApp()
    try await body(fixture, app, other)
  }

  private func environmentApp(_ fixture: SwitchFixture, _ name: String = "fixtures") throws
    -> PinaxAppModel
  {
    let url = try fixture.libraries.makeClosedLibrary(name)
    return fixture.app(fixture.list.startupSession(environment: ["PINAX_DB": url.path]))
  }

  // MARK: - The menu

  @Test("The menu lists Default first with the current one checked, also when it is alone")
  func menu() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let first = fixture.app()
    await first.start()
    var menu = PinaxCommands(app: first).libraryItems
    #expect(menu.choices.map(\.title) == ["Default"])
    #expect(menu.choices.map(\.isCurrent) == [true])
    #expect(menu.canChoose && menu.canManage && !menu.isSetByEnvironment)

    try fixture.list.register(fixture.libraries.url("Work/Archive"))
    let home = try fixture.list.register(fixture.libraries.url("Home/Archive"))
    try fixture.list.register(fixture.libraries.url("Blog"))
    first.refreshLibraries()
    menu = PinaxCommands(app: first).libraryItems
    #expect(menu.choices.map(\.title) == ["Default", "Archive — Home", "Archive — Work", "Blog"])
    #expect(menu.choices.map(\.isCurrent) == [true, false, false, false])
    await first.renameLibrary(home.id)
    #expect(PinaxCommands(app: first).libraryItems.choices == menu.choices, "cancelled")
    menu.manageLibraries()
    #expect(first.settingsTab == .libraries)
  }

  @Test("With PINAX_DB: nothing to choose, nothing checked, Manage Libraries… stays")
  func environmentMenu() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let app = try environmentApp(fixture)
    await app.start()
    #expect(app.panelLibraryName == nil, "nothing is listed")
    let other = try fixture.list.register(try fixture.libraries.makeClosedLibrary("Other"))
    app.refreshLibraries()
    let menu = PinaxCommands(app: app).libraryItems
    #expect(menu.isSetByEnvironment && !menu.canChoose && menu.canManage)
    #expect(menu.choices.map(\.isCurrent) == [false])
    #expect(app.panelLibraryName == "fixtures")
    #expect(app.gallery?.onOpenLibrary == nil)
    await app.newLibrary()
    await app.openLibraryFromPanel()
    await app.switchToLibrary(other.id)
    #expect(fixture.presenter.newPanels.isEmpty && fixture.presenter.openPanels.isEmpty)
    #expect(fixture.relauncher.launches == 0)
  }

  // MARK: - New, Open, Switch

  @Test("Busy is said before New and Open show a panel, and for Switch")
  func busy() async throws {
    try await withApp { fixture, app, other in
      let lock = try #require(app.gallery).migrationLock
      lock.take(.domain)
      #expect(PinaxCommands(app: app).libraryItems.canChoose)
      await app.newLibrary()
      await app.openLibraryFromPanel()
      await app.switchToLibrary(other.id)
      #expect(fixture.presenter.newPanels.isEmpty && fixture.presenter.openPanels.isEmpty)
      #expect(
        Set(fixture.presenter.alerts) == [
          LibraryAlert(
            title: "Can't Switch Libraries Now",
            message: "Pinax is moving links to a new domain. Try again when it's done.")
        ])
      #expect(fixture.presenter.alerts.count == 3)
      lock.release(.domain)
      await app.switchToLibrary(try #require(app.currentLibraryID))
      #expect(fixture.relauncher.launches == 0)
      #expect(fixture.presenter.activations == 0, "the current one does nothing")
    }
  }

  @Test("New Library… keeps the name through refusals, creates, and remembers the place")
  func newLibrary() async throws {
    try await withApp { fixture, app, _ in
      let root = fixture.libraries.root
      let synced = root.appendingPathComponent("Synced/Client Work")
      fixture.log.place(.synced(.dropbox), at: synced.appendingPathComponent("catalog.sqlite"))
      let taken = root.appendingPathComponent("Other")
      let places = root.appendingPathComponent("Places")
      try FileManager.default.createDirectory(at: places, withIntermediateDirectories: true)
      let presenter = fixture.presenter
      let before = try fixture.everything()

      presenter.choices = [synced]
      await app.newLibrary()
      #expect(presenter.titles == ["Can't Create a Library in Dropbox"])
      #expect(presenter.newPanels[0].name == "New Library")
      #expect(presenter.newPanels[0].folder.lastPathComponent == "Pictures")
      #expect(fixture.list.newLibraryFolder == nil, "cancelled")
      #expect(try fixture.everything() == before)

      presenter.choices = [synced, taken, places.appendingPathComponent("Client Work")]
      presenter.answers = [true, true]
      await app.newLibrary()
      #expect(presenter.newPanels.map(\.name) == ["New Library", "New Library", "Client Work", "Other"])
      #expect(presenter.titles.last == "“Other” Already Exists")
      #expect(fixture.list.newLibraryFolder?.path == places.path)
      #expect(fixture.list.current?.name == "Client Work")
      #expect(fixture.relauncher.terminations == 1)

      let next = fixture.app()
      await next.start()
      #expect(next.libraryName == "Client Work")
      #expect(next.backendPresence == .none)
      #expect(next.gallery?.onOpenLibrary != nil)
      #expect(next.gallery?.libraryName == "Client Work")
    }
  }

  @Test("Open: Cancel at either question changes nothing; both accepted relaunches")
  func openConfirmations() async throws {
    try await withApp { fixture, app, _ in
      let url = fixture.libraries.url("Old")
      try fixture.makeOlder(url)
      fixture.log.place(.networkVolume, at: url)
      let folder = url.deletingLastPathComponent()
      let bytes = try Data(contentsOf: url)
      let presenter = fixture.presenter
      for answers in [[false], [true, false]] {
        presenter.choices = [folder]
        presenter.answers = answers
        await app.openLibraryFromPanel()
        #expect(app.listedLibraries.map(\.name) == ["Default", "Other"])
        #expect(fixture.list.current?.name == "Default")
        #expect(try Data(contentsOf: url) == bytes)
      }
      #expect(
        presenter.titles == [
          "“Old” is on a network drive", "“Old” is on a network drive", "Upgrade “Old”?",
        ])
      #expect(presenter.openPanels == ["Open Library / Open", "Open Library / Open"])
      #expect(fixture.relauncher.launches == 0)
      presenter.choices = [folder]
      presenter.answers = [true, true]
      await app.openLibraryFromPanel()
      #expect(fixture.relauncher.launches == 1)
      #expect(fixture.list.current?.name == "Old")
    }
  }

  @Test("Open: a folder without a library is refused; the current one only comes forward")
  func openOthers() async throws {
    try await withApp { fixture, app, _ in
      let folder = fixture.libraries.root.appendingPathComponent("Invoices")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      fixture.presenter.choices = [folder]
      await app.openLibraryFromPanel()
      #expect(fixture.presenter.alerts == [LibraryAlert(.notLibrary, name: "Invoices")])
      var opened = 0
      app.openGalleryWindow = { opened += 1 }
      fixture.presenter.choices = [fixture.list.defaultCatalogURL]
      await app.openLibraryFromPanel()
      #expect(opened == 1 && fixture.presenter.activations == 1)
      #expect(fixture.presenter.alerts.count == 1)
      #expect(app.listedLibraries.count == 2)
    }
  }

  // MARK: - Locate

  @Test("Switch to a moved one: Can't Find, Locate…, Use; then it goes on switching")
  func switchToMoved() async throws {
    try await withApp { fixture, app, other in
      let root = fixture.libraries.root
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent("Documents"), withIntermediateDirectories: true)
      try FileManager.default.moveItem(
        at: root.appendingPathComponent("Other"),
        to: root.appendingPathComponent("Documents/Other"))
      let presenter = fixture.presenter
      await app.switchToLibrary(other.id)
      #expect(presenter.titles == ["Can't Find “Other”"])
      #expect(fixture.list.location(of: other) != .missing)

      presenter.answers = [true, true]
      await app.switchToLibrary(other.id)
      #expect(
        presenter.titles.dropFirst() == ["Can't Find “Other”", "Use “Other” in Documents?"])
      #expect(presenter.openPanels.isEmpty)
      #expect(fixture.list.current?.id == other.id)
      #expect(fixture.relauncher.launches == 1)
    }
  }

  @Test("Settings' Locate…: Cancel at Use gives the panel; only the place changes")
  func locate() async throws {
    try await withApp { fixture, app, other in
      let root = fixture.libraries.root
      let moved = root.appendingPathComponent("Moved")
      try FileManager.default.moveItem(at: root.appendingPathComponent("Other"), to: moved)
      let empty = root.appendingPathComponent("Empty")
      try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
      await app.refreshLibraryPage()
      #expect(app.missingLibraries == [other.id])
      var row = try #require(LibrarySettingsRow.rows(app).last)
      #expect(row.subtitle == "Not found" && row.trailing == .locate)
      #expect(row.menu.map(\.title) == ["Locate…", "Rename…", "Remove from List…"])

      fixture.presenter.choices = [empty]
      await app.locateLibrary(other.id)
      #expect(fixture.presenter.openPanels == ["Locate “Other” / Choose"])
      #expect(fixture.presenter.alerts.last == LibraryAlert(.notLibrary, name: "Empty"))
      #expect(app.missingLibraries == [other.id])

      fixture.presenter.choices = [moved]
      await app.locateLibrary(other.id)
      #expect(app.missingLibraries.isEmpty)
      row = try #require(LibrarySettingsRow.rows(app).last)
      #expect(row.id == other.id && row.name == "Other" && row.trailing == .switchTo)
      #expect(row.path == moved.appendingPathComponent("catalog.sqlite").path)
      #expect(row.menu.map(\.title) == ["Rename…", "Show in Finder", "Remove from List…"])
      #expect(fixture.relauncher.launches == 0)
      #expect(fixture.list.current?.name == "Default")
    }
  }

  // MARK: - Settings and names

  @Test("Settings: the open one with its numbers and the others' places; another is removed")
  func settings() async throws {
    try await withApp { fixture, app, other in
      await app.refreshLibraryPage()
      let rows = LibrarySettingsRow.rows(app)
      #expect(rows.map(\.trailing) == [.current, .switchTo])
      #expect(rows.map(\.canRemove) == [false, true])
      #expect(rows[0].subtitle == "0 images · 0 backends · Application Support")
      #expect(rows[1].subtitle.hasSuffix(fixture.libraries.root.lastPathComponent))
      app.showLibraryInFinder(other.id)
      #expect(fixture.presenter.revealed.map(\.path) == [other.path])

      await app.removeLibrary(rows[0].id)
      #expect(fixture.presenter.alerts.isEmpty)
      await app.removeLibrary(other.id)
      #expect(app.listedLibraries.count == 2, "cancelled")
      #expect(app.panelLibraryName == "Default")
      fixture.presenter.answers = [true]
      await app.removeLibrary(other.id)
      #expect(app.listedLibraries.map(\.name) == ["Default"])
      #expect(app.panelLibraryName == nil)
      #expect(app.dropZone?.model.libraryName == nil)
      #expect(FileManager.default.fileExists(atPath: other.path))
    }
  }

  @Test("With PINAX_DB every entry can be removed, the stored current one too")
  func removeWithEnvironment() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let other = try fixture.list.register(try fixture.libraries.makeClosedLibrary("Other"))
    try fixture.list.setCurrent(other.id)
    let app = try environmentApp(fixture)
    await app.start()
    #expect(LibrarySettingsRow.rows(app).map(\.trailing) == [.switchTo])
    fixture.presenter.answers = [true]
    await app.removeLibrary(other.id)
    #expect(app.listedLibraries.isEmpty)
    #expect(fixture.list.currentID == nil)
    #expect(FileManager.default.fileExists(atPath: other.path))
  }

  @Test("A new name is in the window, the menu and the panels at once")
  func rename() async throws {
    try await withApp { fixture, app, _ in
      let id = try #require(app.currentLibraryID)
      let zone = try #require(app.dropZone?.model)
      #expect(DropZoneView(model: zone).projectPickerHelp == "Upload into Default")
      fixture.presenter.names = ["  Blog Archive "]
      await app.renameLibrary(id)
      #expect(fixture.presenter.titles == ["Rename “Default”"])
      #expect(app.libraryName == "Blog Archive")
      #expect(app.panelLibraryName == "Blog Archive")
      #expect(PinaxCommands(app: app).libraryItems.choices[0].title == "Blog Archive")
      let gallery = try #require(app.gallery)
      #expect(gallery.sidebarSections.first?.id == "library")
      #expect(gallery.sidebarSections.first?.title == "Blog Archive")
      let root = try #require(JumpBar(model: gallery).path.first)
      #expect(root.id == JumpBar.libraryRootID)
      #expect(root.label == "Blog Archive" && root.help == "Blog Archive")
      #expect(root.target == .selection(.all))
      let view = DropZoneView(model: zone)
      #expect(view.projectPickerHelp == "Upload into Blog Archive")
      #expect(view.projectPickerLabel == "Project: All Projects, Library: Blog Archive")
      #expect(LibrarySettingsRow.rows(app)[0].name == "Blog Archive")
    }
  }

  @Test("A place is the last two folders, without the user's name")
  func places() {
    let home = URL(fileURLWithPath: "/Users/me")
    func place(_ path: String) -> [String] {
      ListedLibrary.place(of: URL(fileURLWithPath: path + "/catalog.sqlite"), home: home)
    }
    #expect(place("/Users/me/Pictures/Blog") == ["Pictures"])
    #expect(place("/Users/me/Documents/Work/Client") == ["Documents", "Work"])
    #expect(place("/Users/me/A/B/C/Client") == ["B", "C"])
    #expect(place("/Users/me/Blog") == ["~"])
    #expect(place("/Volumes/Drive/Photos/Trip") == ["Drive", "Photos"])
  }

  @Test("The library's name gives way to the project's, down to 56 and then altogether, and takes 45 % at most")
  func dropZoneWidths() {
    func widths(_ project: CGFloat, _ library: CGFloat) -> [CGFloat] {
      let found = DropZonePickerLayout.nameWidths(
        project: project, library: library, room: 140, pill: 200)
      return [found.project, found.library]
    }
    #expect(widths(40, 60) == [40, 60])
    #expect(widths(40, 300) == [40, 90])
    #expect(widths(70, 300) == [70, 70])
    #expect(widths(84, 300) == [84, 56])
    #expect(widths(85, 300) == [85, 0])
    #expect(widths(300, 300) == [140, 0])
    #expect(widths(300, 30) == [140, 0])
  }

  // MARK: - The page without a library

  @Test("The page's buttons for each failure, and the menu beside it")
  func notOpen() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let gone = try fixture.list.register(fixture.libraries.url("Gone"))
    try fixture.list.setCurrent(gone.id)
    let app = fixture.app()
    await app.startAndAsk()
    #expect(app.libraryNotOpenActions == [.tryAgain, .locate, .openAnother])
    let menu = PinaxCommands(app: app)
    #expect(menu.libraryItems.canChoose && menu.libraryItems.canManage)
    #expect(menu.libraryItems.choices.map(\.isCurrent) == [true])
    #expect(!menu.backupItems.canImport && !menu.backupItems.canExport)

    try fixture.libraries.makeLibrary(at: fixture.list.defaultCatalogURL).close()
    #expect(
      app.libraryNotOpenActions.map(\.title) == [
        "Try Again", "Locate…", "Open Another…", "Open Default Library",
      ])
    for failure: LibraryOpenFailure in [
      .problem(.newer), .problem(.notLibrary), .problem(.readOnlyFolder), .problem(.other("No.")),
      .declined(.upgrade(pendingMigrations: [])), .declined(.location(.networkVolume)),
    ] {
      app.openState = .failed(failure)
      #expect(app.libraryNotOpenActions == [.tryAgain, .showInFinder, .openAnother, .openDefault])
    }
    app.openState = .failed(.previousStillClosing)
    #expect(app.libraryNotOpenActions == [.tryAgain])
    #expect(!PinaxCommands(app: app).libraryItems.canChoose)
    #expect(!PinaxCommands(app: app).libraryItems.canManage)

    app.openState = .failed(.problem(.missing))
    await app.performLibraryNotOpen(.openDefault)
    #expect(fixture.relauncher.launches == 1)
  }

  @Test("With PINAX_DB the page only tries again and shows the file")
  func notOpenWithEnvironment() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    try fixture.libraries.makeLibrary(at: fixture.list.defaultCatalogURL).close()
    let app = try environmentApp(fixture)
    app.openState = .failed(.problem(.missing))
    #expect(app.libraryNotOpenActions == [.tryAgain])
    app.openState = .failed(.problem(.newer))
    #expect(app.libraryNotOpenActions == [.tryAgain, .showInFinder])
    await app.performLibraryNotOpen(.showInFinder)
    #expect(fixture.presenter.revealed == [app.catalogURL])
  }

  @Test("Locate… on the page opens the library in this process")
  func locateOnPage() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let gone = try fixture.list.register(fixture.libraries.url("Gone"))
    try fixture.list.setCurrent(gone.id)
    let app = fixture.app()
    await app.startAndAsk()
    fixture.presenter.choices = [try fixture.libraries.makeClosedLibrary("Found")]
    await app.performLibraryNotOpen(.locate)
    #expect(app.openState == .open)
    #expect(app.libraryName == "Gone")
    #expect(fixture.relauncher.launches == 0)
  }

  @Test("At launch the same questions are asked; Cancel leads to the page, Try Again asks again")
  func startupQuestions() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let url = fixture.libraries.url("Old")
    try fixture.makeOlder(url)
    let old = try fixture.list.register(url)
    try fixture.list.setCurrent(old.id)
    let bytes = try Data(contentsOf: url)
    let app = fixture.app()
    await app.startAndAsk()
    #expect(app.openError == "“Old” needs an upgrade.")
    #expect(try Data(contentsOf: url) == bytes)
    fixture.presenter.answers = [true]
    await app.tryOpeningAgain()
    #expect(app.openState == .open)
    #expect(fixture.presenter.titles == ["Upgrade “Old”?", "Upgrade “Old”?"])
  }
}
