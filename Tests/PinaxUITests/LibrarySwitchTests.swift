import Foundation
import GRDB
import Testing

@testable import CatalogCore
@testable import PinaxUI

@MainActor
final class FakeRelauncher: AppRelaunching {
  struct Refused: LocalizedError { var errorDescription: String? { "No." } }
  var refuses = false
  var onLaunch: () -> Void = {}
  private(set) var launches = 0
  private(set) var terminations = 0

  func launch() async throws {
    onLaunch()
    if refuses { throw Refused() }
    launches += 1
  }
  func terminate() { terminations += 1 }
}

/// Records what was looked at from outside.
final class InspectionLog: @unchecked Sendable {
  private let lock = NSLock()
  private var paths: [String] = []
  private var hazards: [String: LibraryLocationHazard] = [:]

  var inspected: [String] { lock.withLock { paths } }
  func place(_ hazard: LibraryLocationHazard?, at url: URL) {
    lock.withLock { hazards[url.path] = hazard }
  }
  var checks: LibraryChecks {
    LibraryChecks(
      inspect: { url in
        let found = CatalogLibrary.inspect(url)
        return self.lock.withLock {
          self.paths.append(url.path)
          return LibraryInspection(
            databaseURL: found.databaseURL, condition: found.condition,
            hazard: self.hazards[found.databaseURL.path])
        }
      },
      hazard: { url in self.lock.withLock { self.hazards[url.path] } })
  }
}

@MainActor
struct SwitchFixture {
  let libraries: LibraryFixture
  let relauncher = FakeRelauncher()
  let presenter = FakeLibraryPresenter()
  let log = InspectionLog()
  let synchronizer = GatedSynchronizer()
  var list: LibraryList { libraries.list }

  init() throws { libraries = try LibraryFixture() }

  func app(
    _ session: LibrarySession? = nil, previousInstance: PreviousInstance? = nil
  ) -> PinaxAppModel {
    PinaxAppModel(
      dockIcon: inertDockIcon, defaults: libraries.defaults,
      library: session ?? list.startupSession(environment: [:]), libraryChecks: log.checks,
      relauncher: relauncher, libraryPresenter: presenter, previousInstance: previousInstance,
      usageSynchronizer: { [synchronizer] _ in synchronizer }, scanClock: ManualScanClock(),
      wakeNotifications: NotificationCenter(), chooseSourceFolder: { _ in nil },
      keychain: MemoryKeychain(), loadPicGoConfig: { nil })
  }

  /// An app with the default library open and "Other" listed.
  func openApp() async throws -> (PinaxAppModel, other: Library) {
    try libraries.makeLibrary(at: list.defaultCatalogURL).close()
    let other = try list.register(try libraries.makeClosedLibrary("Other"))
    try list.setCurrent(try list.register(list.defaultCatalogURL).id)
    let app = app()
    await app.start()
    #expect(app.openState == .open)
    return (app, other)
  }

  func everything() throws -> Set<String> {
    Set(try FileManager.default.subpathsOfDirectory(atPath: libraries.root.path))
  }

  func makeOlder(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let database = try Database.open(at: url)
    try Database.migrator.migrate(database, upTo: "v7_domain")
    try database.close()
  }

  func remove() {
    synchronizer.holds = false
    libraries.remove()
  }
}

@MainActor
@Suite struct LibraryStartupTests {
  @Test("A first launch creates the default library and lists it")
  func firstLaunch() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let app = fixture.app()
    await app.start()
    #expect(app.openState == .open)
    #expect(app.gallery != nil)
    #expect(try CatalogFile.state(at: fixture.list.defaultCatalogURL) == .catalog)
    #expect(fixture.list.current?.path == fixture.list.defaultCatalogURL.path)
    #expect(app.catalogURL.path == fixture.list.defaultCatalogURL.path)
  }

  @Test("An existing installation's default library opens without a question, also an older one")
  func existingInstallation() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let url = fixture.list.defaultCatalogURL
    try fixture.makeOlder(url)
    fixture.log.place(.synced(.dropbox), at: url)
    let app = fixture.app()
    await app.start()
    #expect(app.openState == .open)
    #expect(fixture.list.current.map(fixture.list.isDefault) == true)
  }

  @Test("The current library opens, not the default one")
  func current() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let other = try fixture.list.register(try fixture.libraries.makeClosedLibrary("Other"))
    try fixture.list.setCurrent(other.id)
    let app = fixture.app()
    await app.start()
    #expect(app.openState == .open)
    #expect(app.catalogURL.path == other.path)
    #expect(app.libraryName == "Other")
    #expect(!FileManager.default.fileExists(atPath: fixture.list.defaultCatalogURL.path))
  }

  @Test(
    "A current library that can't be opened creates nothing and does not open the default one",
    arguments: ["missing", "text", "empty", "newer", "readOnlyFile"], [true, false])
  func broken(_ kind: String, hasDefault: Bool) async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    if hasDefault { try fixture.libraries.makeLibrary(at: fixture.list.defaultCatalogURL).close() }
    let url = fixture.libraries.url("Other")
    var problem = LibraryProblem.notLibrary
    switch kind {
    case "missing": problem = .missing
    case "newer", "readOnlyFile":
      let database = try fixture.libraries.makeLibrary(at: url)
      if kind == "newer" {
        try await database.write {
          try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v99_future')")
        }
      }
      try database.close()
      problem = kind == "newer" ? .newer : .readOnlyFile(name: "catalog.sqlite")
      if kind != "newer" {
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
      }
    default:
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data((kind == "text" ? "not a database at all" : "").utf8).write(to: url)
    }
    let other = try fixture.list.register(url)
    try fixture.list.setCurrent(other.id)
    let before = try fixture.everything()

    let app = fixture.app()
    await app.start()
    #expect(app.openState == .failed(.problem(problem)))
    #expect(app.gallery == nil)
    #expect(try fixture.everything() == before)
    #expect(fixture.list.current?.id == other.id)
    #expect(app.offersDefaultLibrary == hasDefault)
    await app.retryOpening()
    #expect(app.openState == .failed(.problem(problem)))
    #expect(try fixture.everything() == before)
  }

  @Test("A default library that was listed is not created again, nor one behind a dead link")
  func defaultNotRecreated() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let folder = fixture.list.defaultCatalogURL.deletingLastPathComponent()
    let drive = fixture.libraries.root.appendingPathComponent("Drive")
    try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: drive)
    let linked = fixture.app()
    await linked.start()
    #expect(linked.openState == .failed(.problem(.missing)))
    #expect(!FileManager.default.fileExists(atPath: drive.path))
    try FileManager.default.removeItem(at: folder)

    try fixture.list.noteOpened(fixture.list.startupSession(environment: [:]))
    let app = fixture.app()
    await app.start()
    #expect(app.openState == .failed(.problem(.missing)))
    #expect(app.openError == "“Default” isn't where it was. If it's on an external drive, connect the drive.")
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }

  @Test("A list that can't be read opens nothing and stays")
  func unreadableList() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let stored = Data("another format".utf8)
    fixture.libraries.defaults.set(stored, forKey: LibraryList.librariesKey)
    let app = fixture.app()
    await app.start()
    #expect(app.openError == "The list of libraries can't be read.")
    #expect(try fixture.everything().isEmpty)
    #expect(fixture.libraries.defaults.data(forKey: LibraryList.librariesKey) == stored)
  }

  @Test("Try Again opens the library once it is back, and where Locate… found it")
  func retry() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let other = try fixture.list.register(fixture.libraries.url("Other"))
    try fixture.list.setCurrent(other.id)
    let app = fixture.app()
    await app.start()
    #expect(app.openState == .failed(.problem(.missing)))

    let elsewhere = try fixture.libraries.makeClosedLibrary("Elsewhere")
    #expect(
      await app.relocateLibrary(other.id, to: elsewhere.deletingLastPathComponent()) == .relocated)
    await app.retryOpening()
    #expect(app.openState == .open)
    #expect(app.catalogURL.path == elsewhere.path)
    #expect(fixture.list.current?.id == other.id)
    #expect(try fixture.list.libraries().count == 1)
  }

  @Test("An upgrade and a synced folder are asked about, the folder first, and only once")
  func confirmations() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let url = fixture.libraries.url("Other")
    try fixture.makeOlder(url)
    fixture.log.place(.synced(.iCloudDrive), at: url)
    let other = try fixture.list.register(url)
    try fixture.list.setCurrent(other.id)
    let bytes = try Data(contentsOf: url)

    let app = fixture.app()
    await app.start()
    #expect(app.openState == .confirming(.location(.synced(.iCloudDrive))))
    app.declineOpening()
    #expect(app.openError == "“Other” is in iCloud Drive.")
    await app.retryOpening()
    await app.confirmOpening()
    guard case let .confirming(upgrade) = app.openState else {
      Issue.record("\(app.openState)")
      return
    }
    #expect(upgrade.title("Other") == "Upgrade “Other”?")
    #expect(try Data(contentsOf: url) == bytes)
    await app.confirmOpening()
    #expect(app.openState == .open)

    let again = fixture.app()
    await again.start()
    #expect(again.openState == .open)
  }

  @Test("With PINAX_DB: a missing one is not created, nothing is listed, nothing can be switched")
  func environment() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let other = try fixture.list.register(try fixture.libraries.makeClosedLibrary("Other"))
    try fixture.list.setCurrent(other.id)
    let url = fixture.libraries.url("Elsewhere")
    let session = fixture.list.startupSession(environment: ["PINAX_DB": url.path])
    let missing = fixture.app(session)
    await missing.start()
    #expect(missing.openState == .failed(.problem(.missing)))
    #expect(!missing.offersDefaultLibrary)
    #expect(!FileManager.default.fileExists(atPath: url.path))

    try fixture.libraries.makeLibrary(at: url).close()
    await missing.retryOpening()
    #expect(missing.openState == .open)
    #expect(missing.catalogURL.path == url.path)
    #expect(missing.switchRefusal == .setByEnvironment)
    #expect(await missing.switchLibrary(to: other.id) == .refused(.setByEnvironment))
    #expect(await missing.openLibrary(at: other.catalogURL) == .refused(.setByEnvironment))
    let new = fixture.libraries.root.appendingPathComponent("New")
    #expect(await missing.createLibrary(at: new) == .cannotSwitch(.setByEnvironment))
    #expect(!FileManager.default.fileExists(atPath: new.path))
    #expect(fixture.list.current?.id == other.id)
    #expect(try fixture.list.libraries().count == 1)
    #expect(fixture.relauncher.launches == 0)
  }

  // MARK: - The process before this one

  @Test("Nothing is opened while the previous process lives; Try Again waits again")
  func previousInstance() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let lives = LockedFlag(true)
    let app = fixture.app(
      previousInstance: PreviousInstance(
        timeout: .milliseconds(100), interval: .milliseconds(5), isRunning: { lives.value }))
    await app.start()
    #expect(app.openState == .failed(.previousStillClosing))
    #expect(app.openError == "Pinax is still closing the last library.")
    #expect(fixture.log.inspected.isEmpty)
    #expect(try fixture.everything().isEmpty)
    #expect(app.switchRefusal == .previousStillClosing)
    let other = try fixture.libraries.makeClosedLibrary("Other")
    #expect(await app.openLibrary(at: other) == .refused(.previousStillClosing))
    lives.value = false
    await app.retryOpening()
    #expect(app.openState == .open)
  }

  @Test("It opens as soon as the previous process is gone")
  func previousInstanceExits() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let lives = LockedFlag(true)
    let app = fixture.app(
      previousInstance: PreviousInstance(interval: .milliseconds(5), isRunning: { lives.value }))
    let start = Task { await app.start() }
    try await Task.sleep(for: .milliseconds(50))
    #expect(app.openState == .opening)
    #expect(try fixture.everything().isEmpty)
    lives.value = false
    await start.value
    #expect(app.openState == .open)
  }

  @Test("A process is known by its start time too, so a reused number does not count")
  func processIdentity() throws {
    let own = try #require(ProcessIdentity(running: getpid()))
    #expect(own.isRunning)
    #expect(ProcessIdentity(argument: own.argument) == own)
    let earlier = ProcessIdentity(
      pid: own.pid, startSeconds: own.startSeconds - 1, startMicroseconds: own.startMicroseconds)
    #expect(!earlier.isRunning)
    #expect(ProcessIdentity(running: 0) == nil)
    for text in ["", "12", "a.b.c", "-1.2.3", "1.2.3.4"] {
      #expect(ProcessIdentity(argument: text) == nil, "\(text)")
    }
  }

  @Test("Only a relaunch waits for a process")
  func launchArguments() {
    let name = PreviousInstance.argumentName
    for arguments in [
      ["Pinax"], ["Pinax", name], ["Pinax", name, "x"], ["Pinax", "-NSDocumentRevisionsDebugMode", "YES"],
    ] {
      #expect(PreviousInstance(arguments: arguments) == nil, "\(arguments)")
    }
    let gone = PreviousInstance(arguments: ["Pinax", name, "1.1.1"])
    #expect(gone?.isRunning() == false, "process 1 started at another time")
  }
}

@MainActor
@Suite struct LibrarySwitchTests {
  @Test("The target becomes current only just before the relaunch")
  func switches() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, other) = try await fixture.openApp()
    let former = try #require(fixture.list.current?.id)
    var currentAtLaunch: UUID?
    fixture.relauncher.onLaunch = { currentAtLaunch = fixture.list.current?.id }
    #expect(fixture.list.current?.id == former)
    #expect(await app.switchLibrary(to: other.id) == .relaunching)
    #expect(currentAtLaunch == other.id)
    #expect(app.autoScan?.isPaused == true)
    #expect(fixture.relauncher.launches == 1)
    #expect(fixture.relauncher.terminations == 1)
    #expect(await app.switchLibrary(to: former) == .refused(.switching))
  }

  private func expectScansGoOn(_ app: PinaxAppModel) throws {
    #expect(try !#require(app.autoScan).isPaused)
  }

  @Test("Busy: the current library stays and automatic scans go on")
  func busy() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, other) = try await fixture.openApp()
    let former = fixture.list.current?.id
    let gallery = try #require(app.gallery)
    gallery.migrationLock.take(.domain)
    #expect(app.switchRefusal == .busy(.movingDomain))
    #expect(await app.switchLibrary(to: other.id) == .refused(.busy(.movingDomain)))
    let new = fixture.libraries.root.appendingPathComponent("New")
    #expect(await app.createLibrary(at: new) == .cannotSwitch(.busy(.movingDomain)))
    #expect(!FileManager.default.fileExists(atPath: new.path))
    #expect(fixture.list.current?.id == former)
    #expect(fixture.relauncher.launches == 0)
    try expectScansGoOn(app)
    gallery.migrationLock.release(.domain)
    #expect(app.switchRefusal == nil)
  }

  @Test("A task that started during the check refuses the switch, and scans go on")
  func busyAfterCheck() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    try fixture.libraries.makeLibrary(at: fixture.list.defaultCatalogURL).close()
    let other = try fixture.list.register(try fixture.libraries.makeClosedLibrary("Other"))
    try fixture.list.setCurrent(try fixture.list.register(fixture.list.defaultCatalogURL).id)
    let lock = LockedFlag(false)
    let reached = LockedFlag(false)
    let app = PinaxAppModel(
      dockIcon: inertDockIcon, defaults: fixture.libraries.defaults,
      library: fixture.list.startupSession(environment: [:]),
      libraryChecks: LibraryChecks(
        inspect: { url in
          if url.path == other.path {
            reached.value = true
            while !lock.value { usleep(2000) }
          }
          return CatalogLibrary.inspect(url)
        }, hazard: { _ in nil }),
      relauncher: fixture.relauncher, scanClock: ManualScanClock(),
      wakeNotifications: NotificationCenter(), chooseSourceFolder: { _ in nil },
      keychain: MemoryKeychain(), loadPicGoConfig: { nil })
    await app.start()
    let former = fixture.list.current?.id
    let switching = Task { await app.switchLibrary(to: other.id) }
    await eventually { reached.value }
    app.gallery?.migrationLock.take(.domain)
    lock.value = true
    #expect(await switching.value == .refused(.busy(.movingDomain)))
    #expect(fixture.list.current?.id == former)
    #expect(fixture.relauncher.launches == 0)
    try expectScansGoOn(app)
  }

  @Test("A process that can't be started puts the former library back")
  func relaunchFails() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, other) = try await fixture.openApp()
    let former = fixture.list.current?.id
    fixture.relauncher.refuses = true
    #expect(await app.switchLibrary(to: other.id) == .refused(.failed("No.")))
    #expect(fixture.list.current?.id == former)
    #expect(fixture.relauncher.terminations == 0)
    try expectScansGoOn(app)
    fixture.relauncher.refuses = false
    #expect(await app.switchLibrary(to: other.id) == .relaunching)
  }

  @Test("Quitting waits for a task that began while the new process started")
  func waitsForLateTask() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, other) = try await fixture.openApp()
    fixture.relauncher.onLaunch = { app.gallery?.migrationLock.take(.domain) }
    let switching = Task { await app.switchLibrary(to: other.id) }
    await eventually { fixture.relauncher.launches == 1 }
    try await Task.sleep(for: .milliseconds(150))
    #expect(fixture.relauncher.terminations == 0)
    app.gallery?.migrationLock.release(.domain)
    #expect(await switching.value == .relaunching)
    #expect(fixture.relauncher.terminations == 1)
  }

  @Test("A refused library is neither listed nor changed")
  func refused() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, _) = try await fixture.openApp()
    let former = fixture.list.current?.id
    let folder = fixture.libraries.root.appendingPathComponent("Invoices")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #expect(await app.openLibrary(at: folder) == .refused(.problem(.notLibrary)))
    let text = folder.appendingPathComponent("catalog.sqlite")
    try Data("not a database".utf8).write(to: text)
    #expect(await app.openLibrary(at: folder) == .refused(.problem(.notLibrary)))
    #expect(try fixture.libraries.files(in: folder) == ["catalog.sqlite": Data("not a database".utf8)])
    let gone = fixture.libraries.url("Gone")
    #expect(await app.openLibrary(at: gone) == .refused(.problem(.missing)))
    #expect(try fixture.list.libraries().count == 2)
    #expect(fixture.list.current?.id == former)
    try expectScansGoOn(app)

    #expect(app.libraryName(at: folder) == "Invoices")
    #expect(LibraryProblem.notLibrary.title("Invoices") == "Can't Open “Invoices”")
    #expect(LibraryProblem.missing.title("Travel Photos") == "Can't Find “Travel Photos”")
  }

  @Test("A synced folder, then an upgrade: each asked once, and the new process does not ask again")
  func confirmations() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, _) = try await fixture.openApp()
    let url = fixture.libraries.url("Old")
    try fixture.makeOlder(url)
    fixture.log.place(.synced(nil), at: url)
    let bytes = try Data(contentsOf: url)

    var confirmed: [LibraryConfirmation] = []
    for _ in 0..<2 {
      let outcome = await app.openLibrary(at: url, confirmed: confirmed)
      guard case let .needsConfirmation(confirmation) = outcome else {
        Issue.record("\(outcome)")
        return
      }
      #expect(try fixture.list.libraries().count == 2)
      confirmed.append(confirmation)
    }
    #expect(confirmed.first == .location(.synced(nil)))
    #expect(confirmed.first?.title("Old") == "“Old” is in a synced folder")
    #expect(confirmed.first?.message == "Syncing can damage it.")
    #expect(confirmed.last?.message == "Older versions of Pinax won't be able to open it.")
    #expect(try Data(contentsOf: url) == bytes)
    #expect(await app.openLibrary(at: url, confirmed: confirmed) == .relaunching)
    #expect(try Data(contentsOf: url) == bytes, "the new process upgrades it")

    let next = fixture.app()
    await next.start()
    #expect(next.openState == .open)
    #expect(next.catalogURL.path == url.path)
  }

  @Test("The open library is never looked at from outside, by whatever path")
  func openLibraryNotInspected() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, _) = try await fixture.openApp()
    let before = fixture.log.inspected
    let url = fixture.list.defaultCatalogURL
    let folder = url.deletingLastPathComponent()
    let root = fixture.libraries.root
    let folderLink = root.appendingPathComponent("Link")
    let fileLink = root.appendingPathComponent("link.sqlite")
    let hardLink = root.appendingPathComponent("hard.sqlite")
    try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: folder)
    try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: url)
    try FileManager.default.linkItem(at: url, to: hardLink)
    var paths = [url, folder, folderLink, fileLink, hardLink]
    let otherCase = root.appendingPathComponent("SUPPORT/CATALOG.sqlite")
    if FileManager.default.fileExists(atPath: otherCase.path) { paths.append(otherCase) }
    for path in paths {
      #expect(await app.openLibrary(at: path) == .alreadyCurrent, "\(path.path)")
    }
    // Moved while it is open, then located by the user.
    let moved = root.appendingPathComponent("Moved")
    try FileManager.default.moveItem(at: folder, to: moved)
    #expect(await app.openLibrary(at: moved) == .alreadyCurrent)
    if case .relocated = await app.relocateLibrary(try #require(app.library?.libraryID), to: moved) {
      Issue.record("the open library was looked at")
    }
    #expect(fixture.log.inspected == before)
    #expect(fixture.relauncher.launches == 0)
  }

  @Test("From a library that did not open: another one relaunches, the same one tries again")
  func fromFailure() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let gone = try fixture.list.register(fixture.libraries.url("Gone"))
    try fixture.list.setCurrent(gone.id)
    let app = fixture.app()
    await app.start()
    #expect(await app.switchLibrary(to: gone.id) == .alreadyCurrent)
    #expect(app.openState == .failed(.problem(.missing)))
    #expect(fixture.relauncher.launches == 0)
    try fixture.libraries.makeLibrary(at: fixture.list.defaultCatalogURL).close()
    #expect(app.offersDefaultLibrary)
    #expect(await app.openLibrary(at: fixture.list.defaultCatalogURL) == .relaunching)
    #expect(fixture.list.current.map(fixture.list.isDefault) == true)
  }

  // MARK: - New Library…

  @Test("A new library is created, listed and made current, then Pinax relaunches")
  func creates() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, _) = try await fixture.openApp()
    let folder = fixture.libraries.root.appendingPathComponent("Client Work")
    #expect(await app.createLibrary(at: folder) == .relaunching)
    #expect(fixture.list.current?.name == "Client Work")
    #expect(CatalogLibrary.inspect(folder).condition == .current)
    let next = fixture.app()
    await next.start()
    #expect(next.openState == .open)
    #expect(next.backendPresence == .none)
  }

  @Test("Nothing is created over something, in a synced folder or on a network drive")
  func creationRefused() async throws {
    let fixture = try SwitchFixture()
    defer { fixture.remove() }
    let (app, other) = try await fixture.openApp()
    let former = fixture.list.current?.id
    let taken = other.catalogURL.deletingLastPathComponent()
    let bytes = try fixture.libraries.files(in: taken)
    #expect(await app.createLibrary(at: taken) == .refused(.alreadyExists))
    #expect(try fixture.libraries.files(in: taken) == bytes)
    let file = fixture.libraries.root.appendingPathComponent("file")
    try Data("x".utf8).write(to: file)
    #expect(await app.createLibrary(at: file) == .refused(.alreadyExists))

    let folder = fixture.libraries.root.appendingPathComponent("New")
    for hazard in [LibraryLocationHazard.synced(.iCloudDrive), .networkVolume] {
      fixture.log.place(hazard, at: folder.appendingPathComponent("catalog.sqlite"))
      #expect(await app.createLibrary(at: folder) == .refused(.hazard(hazard)))
    }
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(
      LibraryCreationRefusal.hazard(.synced(nil)).title("New")
        == "Can't Create a Library in a Synced Folder")
    let deep = folder.appendingPathComponent("Deeper")
    guard case .refused(.failed) = await app.createLibrary(at: deep) else {
      Issue.record("created in a folder that is not there")
      return
    }
    #expect(try fixture.list.libraries().count == 2)
    #expect(fixture.list.current?.id == former)
    #expect(fixture.relauncher.launches == 0)
    try expectScansGoOn(app)
  }

  // MARK: - Automatic scans

  @Test("Paused, automatic scans wait; resumed, what came up is made up for")
  func pausedScans() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try CatalogConfiguration.setAutoScan(
      slug: "blog", ProjectAutoScan(schedule: .hourly), in: database)
    try CatalogConfiguration.setProjectSources(
      slug: "blog", [ProjectSource(label: "posts", path: directory.path)], in: database)
    let synchronizer = GatedSynchronizer()
    synchronizer.holds = false
    let usageSync = UsageSyncModel(synchronizer: synchronizer, chooseSource: { nil })
    let clock = ManualScanClock()
    let engine = AutoScanEngine(
      database: database, usageSync: usageSync, clock: clock,
      wakeNotifications: NotificationCenter())
    // Due at once, and paused before its task has run.
    engine.start()
    engine.pause()
    #expect(engine.isPaused)
    clock.advance(by: 2 * 60 * 60)
    try await Task.sleep(for: .milliseconds(100))
    #expect(synchronizer.scans.isEmpty)
    engine.resume()
    await eventually { synchronizer.scans == ["blog"] }
  }
}

final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Bool
  init(_ value: Bool) { stored = value }
  var value: Bool {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}
