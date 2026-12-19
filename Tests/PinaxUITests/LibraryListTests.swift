import CatalogCore
import Foundation
import GRDB
import Testing

@testable import PinaxUI

/// A folder for libraries, preferences of its own and a default library in
/// the folder: nothing of this Mac is read or written.
struct LibraryFixture {
  let root: URL
  let defaults: UserDefaults
  let list: LibraryList

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-libraries-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defaults = try #require(UserDefaults(suiteName: "pinaxui-libraries-\(UUID().uuidString)"))
    list = LibraryList(
      defaults: defaults,
      defaultCatalogURL: root.appendingPathComponent("Support/catalog.sqlite"))
  }

  func url(_ name: String) -> URL { root.appendingPathComponent("\(name)/catalog.sqlite") }

  /// A catalog with one backend for each reference.
  @discardableResult
  func makeLibrary(at url: URL, references: [String] = []) throws -> DatabasePool {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let database = try PinaxAppModel.openCatalog(at: url, createIfNeeded: true)
    for (index, reference) in references.enumerated() {
      _ = try CatalogConfiguration.addBackend(
        slug: index == 0 ? "r2" : "r2-\(index)", endpoint: "https://s3.example.invalid",
        bucket: "images", region: "auto",
        urlPrefix: "https://img\(index).example.invalid/", keychainReference: reference,
        to: database)
    }
    return database
  }

  func makeClosedLibrary(_ name: String, references: [String] = []) throws -> URL {
    let url = url(name)
    try makeLibrary(at: url, references: references).close()
    return url
  }

  func files(in folder: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
      files[name] = try Data(contentsOf: folder.appendingPathComponent(name))
    }
    return files
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct LibraryListTests {
  @Test("Opening lists the default library as Default and makes it current")
  func defaultLibrary() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let list = fixture.list
    let session = list.startupSession(environment: [:])
    #expect(session.catalogURL == list.defaultCatalogURL)
    #expect(try list.libraries().isEmpty, "not before it has opened")

    try fixture.makeLibrary(at: session.catalogURL).close()
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    try list.noteOpened(session, at: date)
    let library = try #require(list.current)
    #expect(library.id == session.libraryID)
    #expect(library.name == "Default")
    #expect(library.path == list.defaultCatalogURL.path)
    #expect(library.lastOpened == date)
    #expect(library.bookmark != nil)
    #expect(list.isDefault(library))

    try list.noteOpened(list.startupSession(environment: [:]))
    #expect(try list.libraries().map(\.id) == [library.id])
  }

  @Test("A library takes its folder's name; Default comes first, then by name")
  func namesAndOrder() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let list = fixture.list
    let travel = try list.register(fixture.url("Travel 10"))
    try list.register(fixture.url("Travel 9"))
    try list.register(list.defaultCatalogURL)
    #expect(try list.libraries().map(\.name) == ["Default", "Travel 9", "Travel 10"])

    try list.rename(travel.id, to: "  Archive ")
    #expect(try list.libraries().map(\.name) == ["Default", "Archive", "Travel 9"])
    #expect(throws: LibraryListError.emptyName) { try list.rename(travel.id, to: " ") }
    #expect(try list.register(fixture.url("Travel 10")).id == travel.id, "listed once")
  }

  @Test("A copied library is another one, with nothing allowed")
  func copiedLibrary() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let list = fixture.list
    let original = try list.register(fixture.makeClosedLibrary("Blog"))
    let source = ProjectSource(label: "posts", command: "cat posts.md", workingDirectory: "")
    CommandApprovalStore(list.session(for: original).preferences)
      .approve(project: "blog", source: source)

    try FileManager.default.copyItem(
      at: fixture.root.appendingPathComponent("Blog"),
      to: fixture.root.appendingPathComponent("Copy"))
    let copy = try list.register(fixture.url("Copy"))
    #expect(copy.id != original.id)
    func isApproved(_ library: Library) -> Bool {
      CommandApprovalStore(list.session(for: library).preferences)
        .isApproved(project: "blog", source: source)
    }
    #expect(isApproved(original))
    #expect(!isApproved(copy))
  }

  @Test("A moved library is found by its bookmark and followed only when told to")
  func movedLibrary() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let list = fixture.list
    let library = try list.register(fixture.makeClosedLibrary("Travel"))
    #expect(list.location(of: library) == .found(library.catalogURL))

    try FileManager.default.moveItem(
      at: fixture.root.appendingPathComponent("Travel"),
      to: fixture.root.appendingPathComponent("Moved"))
    guard case let .moved(url) = list.location(of: library) else {
      Issue.record("the bookmark should lead to the new place")
      return
    }
    #expect(DBLocation.pathHash(of: url.path) == DBLocation.pathHash(of: fixture.url("Moved").path))
    #expect(try list.libraries() == [library], "looking changes nothing")

    try list.relocate(library.id, to: url)
    let moved = try #require(try list.libraries().first)
    #expect(moved.id == library.id)
    #expect(moved.name == "Travel")
    #expect(list.location(of: moved) == .found(moved.catalogURL))

    try FileManager.default.removeItem(at: url)
    #expect(list.location(of: moved) == .missing)
  }

  @Test("A place that is in the Trash or another library's is not offered")
  func unusablePlaces() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let trashed = try fixture.makeClosedLibrary(".Trash")
    let other = try fixture.makeClosedLibrary("Other")
    for place in [trashed, other] {
      let list = LibraryList(
        defaults: try #require(UserDefaults(suiteName: "pinaxui-libraries-\(UUID().uuidString)")),
        defaultCatalogURL: fixture.list.defaultCatalogURL,
        bookmarks: LibraryBookmarks(create: { _ in Data([1]) }, resolve: { _ in place }))
      let gone = try list.register(fixture.url("Gone"))
      try list.register(other)
      #expect(list.location(of: gone) == .missing)
      #expect(throws: LibraryListError.pathInUse(name: "Other")) {
        try list.relocate(gone.id, to: other)
      }
    }
  }

  @Test("Removing forgets the preferences and leaves the files; the current one stays")
  func removal() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let list = fixture.list
    let url = try fixture.makeClosedLibrary("Travel")
    let library = try list.register(url)
    let preferences = list.session(for: library).preferences
    preferences.set("blog", forKey: LibraryDefaults.currentProjectKey)
    try list.setCurrent(library.id)
    #expect(throws: LibraryListError.isCurrent) { try list.remove(library.id) }

    try list.setCurrent(try list.register(list.defaultCatalogURL).id)
    try list.remove(library.id)
    #expect(try list.libraries().map(\.name) == ["Default"])
    #expect(preferences.string(forKey: LibraryDefaults.currentProjectKey) == nil)
    #expect(FileManager.default.fileExists(atPath: url.path))
    #expect(throws: LibraryListError.notListed) { try list.setCurrent(library.id) }
  }

  @Test("PINAX_DB lists nothing, changes nothing and keeps preferences by path")
  func environment() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let list = fixture.list
    fixture.defaults.set("blog", forKey: "pinax.currentProject")
    let environment = ["PINAX_DB": fixture.url("Elsewhere").path]
    let session = list.startupSession(environment: environment)
    #expect(session.isSetByEnvironment)
    #expect(session.preferences.string(forKey: LibraryDefaults.currentProjectKey) == nil)
    session.preferences.set("notes", forKey: LibraryDefaults.currentProjectKey)

    // The same preferences once the database exists, and by another route.
    try fixture.makeLibrary(at: session.catalogURL).close()
    try list.noteOpened(session)
    let link = fixture.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(
      at: link, withDestinationURL: fixture.root.appendingPathComponent("Elsewhere"))
    for path in [session.catalogURL.path, link.appendingPathComponent("catalog.sqlite").path] {
      let again = list.startupSession(environment: ["PINAX_DB": path])
      #expect(again.preferences.string(forKey: LibraryDefaults.currentProjectKey) == "notes")
    }
    #expect(try list.libraries().isEmpty)
    #expect(list.current == nil)
    // The plain preferences are still there for the default library.
    #expect(
      list.startupSession(environment: ["PINAX_DB": ""]).preferences
        .string(forKey: LibraryDefaults.currentProjectKey) == "blog")
  }

  @Test("A list this version can't read is left alone")
  func unreadableList() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let stored = Data("another format".utf8)
    fixture.defaults.set(stored, forKey: LibraryList.librariesKey)
    let session = fixture.list.startupSession(environment: [:])
    #expect(throws: LibraryListError.unreadable) { try fixture.list.noteOpened(session) }
    #expect(fixture.defaults.data(forKey: LibraryList.librariesKey) == stored)
    #expect(fixture.list.startupSession(environment: [:]).libraryID == session.libraryID)
    #expect(fixture.list.mayShare("backend.r2", with: session, openAt: session.catalogURL.path))
  }
}

@Suite struct LibraryPreferencesTests {
  private static let plain: [String: any Sendable] = [
    "pinax.currentProject": "blog",
    "pinax.dropZone.uploadInto": "project:notes",
    "automaticScanIDs": ["blog": 7],
    "approvedSourceCommands": ["blog": ["abc"]],
    "pinax.optimize.originalsBookmark": Data([1, 2]),
    "pinax.optimize.prefix.r2": "media/",
    "pinax.optimize.prefix.b2": "status/",
    "pinax.optimize.compression": 64,
    "pinax.optimize.quality": 75,
    "pinax.grid.columns": 6,
  ]
  private static let perLibrary = plain.keys.filter {
    $0 != "pinax.optimize.compression" && $0 != "pinax.optimize.quality" && $0 != "pinax.grid.columns"
  }

  @Test("The earlier values are copied to the default library once and stay")
  func copiedOnce() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    for (key, value) in Self.plain { fixture.defaults.set(value, forKey: key) }
    func same(_ a: Any?, _ b: Any?) -> Bool { (a as? NSObject) == (b as? NSObject) }

    let first = fixture.list.startupSession(environment: [:])
    for (key, value) in Self.plain {
      let copied = first.preferences.object(forKey: key)
      if Self.perLibrary.contains(key) {
        #expect(same(copied, value), "\(key)")
      } else {
        #expect(copied == nil, "\(key) belongs to this Mac")
      }
      #expect(same(fixture.defaults.object(forKey: key), value), "\(key) stays")
    }

    // Changed and removed values outlive a relaunch, also one before the
    // library was ever listed and one after an older version changed its own.
    first.preferences.set("notes", forKey: "pinax.currentProject")
    first.preferences.set(nil, forKey: "pinax.dropZone.uploadInto")
    fixture.defaults.set("older", forKey: "pinax.currentProject")
    for _ in 0..<2 {
      let next = fixture.list.startupSession(environment: [:])
      #expect(next.libraryID == first.libraryID)
      #expect(next.preferences.string(forKey: "pinax.currentProject") == "notes")
      #expect(next.preferences.object(forKey: "pinax.dropZone.uploadInto") == nil)
      try fixture.list.noteOpened(next)
    }

    // Not even after the default library left the list.
    try fixture.list.setCurrent(try fixture.list.register(fixture.url("Other")).id)
    try fixture.list.remove(try #require(first.libraryID))
    let back = fixture.list.session(
      for: try fixture.list.register(fixture.list.defaultCatalogURL))
    #expect(back.preferences.object(forKey: "pinax.currentProject") == nil)
  }

  @Test("The default library moved elsewhere keeps its preferences; a new one starts empty")
  func defaultLibraryRelocated() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    fixture.defaults.set("blog", forKey: "pinax.currentProject")
    let session = fixture.list.startupSession(environment: [:])
    try fixture.list.noteOpened(session)
    try fixture.list.relocate(try #require(session.libraryID), to: fixture.url("Moved"))

    let moved = fixture.list.startupSession(environment: [:])
    #expect(moved.libraryID == session.libraryID)
    #expect(moved.catalogURL.path == fixture.url("Moved").path)
    let new = fixture.list.session(
      for: try fixture.list.register(fixture.list.defaultCatalogURL))
    #expect(new.libraryID != session.libraryID)
    #expect(new.preferences.object(forKey: "pinax.currentProject") == nil)
    #expect(session.preferences.string(forKey: "pinax.currentProject") == "blog")
    try fixture.list.noteOpened(new)
    #expect(try fixture.list.libraries().count == 2)
  }

  @Test("The drop zone's former project key is copied and stays")
  @MainActor func formerProjectKey() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    fixture.defaults.set("blog", forKey: "pinax.dropZone.projectSlug")
    let session = fixture.list.startupSession(environment: [:])
    let store = PreferencesStore(defaults: fixture.defaults, library: session.preferences)
    #expect(store.currentProjectSlug == "blog")
    #expect(fixture.defaults.string(forKey: "pinax.dropZone.projectSlug") == "blog")
  }

  @Test("Two libraries' preferences do not mix; this Mac's are shared")
  @MainActor func apart() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let sessions = try ["A", "B"].map {
      fixture.list.session(for: try fixture.list.register(fixture.url($0)))
    }
    let (a, b) = (sessions[0].preferences, sessions[1].preferences)
    let defaults = fixture.defaults

    let storeA = PreferencesStore(defaults: defaults, library: a)
    storeA.currentProjectSlug = "blog"
    storeA.dropZoneUploadInto = .project("notes")
    storeA.gridColumns = 6
    AutomaticScanMarks(a).record(project: "blog", scanID: 7)
    let source = ProjectSource(label: "posts", command: "cat posts.md", workingDirectory: "")
    CommandApprovalStore(a).approve(project: "blog", source: source)
    let folder = fixture.root
    let bookmarks = OptimizeOriginalsBookmarkStore(
      createBookmark: { Data($0.path.utf8) },
      resolveBookmark: {
        (URL(fileURLWithPath: String(decoding: $0, as: UTF8.self), isDirectory: true), false)
      })
    func optimize(_ library: LibraryDefaults) throws -> OptimizeModel {
      let database = try fixture.makeLibrary(at: fixture.url("unused-\(UUID().uuidString)"))
      return OptimizeModel(
        operator: CatalogOptimizeOperator(database: database, loadCredentials: { _ in nil }),
        defaults: defaults, library: library, bookmarkStore: bookmarks,
        chooseOriginalsFolder: { folder })
    }
    let optimizeA = try optimize(a)
    optimizeA.selectedBackendSlug = "r2"
    optimizeA.prefix = "media/"
    optimizeA.quality = try #require(CompressionQuality(exactly: 75))
    optimizeA.chooseOriginals()

    let storeB = PreferencesStore(defaults: defaults, library: b)
    #expect(storeB.currentProjectSlug == nil)
    #expect(storeB.dropZoneUploadInto == .currentProject)
    #expect(storeB.gridColumns == 6)
    #expect(AutomaticScanMarks(b).scanID(project: "blog") == nil)
    #expect(!CommandApprovalStore(b).isApproved(project: "blog", source: source))
    let optimizeB = try optimize(b)
    optimizeB.selectedBackendSlug = "r2"
    #expect(optimizeB.prefix == "")
    #expect(optimizeB.originalsFolderURL == nil)
    #expect(optimizeB.quality.percent == 75)

    storeB.currentProjectSlug = "camera"
    let again = PreferencesStore(defaults: defaults, library: a)
    #expect(again.currentProjectSlug == "blog")
    #expect(again.dropZoneUploadInto == .project("notes"))
    #expect(AutomaticScanMarks(a).scanID(project: "blog") == 7)
    #expect(CommandApprovalStore(a).isApproved(project: "blog", source: source))
    let optimizeAgain = try optimize(a)
    optimizeAgain.selectedBackendSlug = "r2"
    #expect(optimizeAgain.prefix == "media/")
    #expect(optimizeAgain.originalsFolderURL?.path == folder.path)
    for key in Self.perLibrary { #expect(defaults.object(forKey: key) == nil, "\(key)") }
  }
}

@Suite struct LibrarySharedCredentialsTests {
  private let unique = "backend.r2.0123456789abcdef0123456789abcdef"

  private func mayShare(
    _ reference: String, _ fixture: LibraryFixture, _ session: LibrarySession? = nil
  ) -> Bool {
    let session = session ?? fixture.list.startupSession(environment: [:])
    return fixture.list.mayShare(reference, with: session, openAt: session.catalogURL.path)
  }

  @Test("Only the other listed libraries' backends decide")
  func others() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let session = fixture.list.startupSession(environment: [:])
    let open = try fixture.makeLibrary(
      at: session.catalogURL, references: ["backend.r2", unique])
    try fixture.list.noteOpened(session)
    #expect(!mayShare("backend.r2", fixture), "its own use does not count")

    try fixture.list.register(fixture.makeClosedLibrary("Other", references: ["backend.b2"]))
    #expect(!mayShare("backend.r2", fixture))
    #expect(mayShare("backend.b2", fixture))

    // A copy shares the unique names too.
    try fixture.list.register(fixture.makeClosedLibrary("Copy", references: [unique]))
    #expect(mayShare(unique, fixture))
    #expect(!mayShare("backend.r2", fixture))
    try open.close()
  }

  @Test("A library that can't be read counts as using it", arguments: ["gone", "text", "other"])
  func unreadable(_ kind: String) throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let url = fixture.url("Broken")
    if kind != "gone" {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    if kind == "text" { try Data("not a database".utf8).write(to: url) }
    if kind == "other" {
      let queue = try DatabaseQueue(path: url.path)
      try queue.write { try $0.execute(sql: "CREATE TABLE backend (keychain_ref TEXT)") }
      try queue.close()
    }
    #expect(!mayShare("backend.r2", fixture))
    try fixture.list.register(url)
    #expect(mayShare("backend.r2", fixture))
    #expect(mayShare(unique, fixture))
  }

  @Test("Under PINAX_DB an old entry is always kept and the default library is asked too")
  func environment() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let session = fixture.list.startupSession(
      environment: ["PINAX_DB": fixture.url("Elsewhere").path])
    #expect(mayShare("backend.r2", fixture, session))
    #expect(!mayShare(unique, fixture, session))
    // Not listed yet, as Pinax has only been started with PINAX_DB.
    try fixture.makeLibrary(at: fixture.list.defaultCatalogURL, references: [unique]).close()
    #expect(mayShare(unique, fixture, session))
  }

  @Test("Reading another library changes no byte of it, its -wal or its -shm")
  func readsOnly() throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    // Open elsewhere, with its last backend only in the -wal.
    let url = fixture.url("Busy")
    let other = try fixture.makeLibrary(at: url)
    try other.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    _ = try CatalogConfiguration.addBackend(
      slug: "r2", endpoint: "https://s3.example.invalid", bucket: "images", region: "auto",
      urlPrefix: "https://img.example.invalid/", keychainReference: unique, to: other)
    let copied = fixture.root.appendingPathComponent("Crashed")
    try FileManager.default.copyItem(at: url.deletingLastPathComponent(), to: copied)
    let closed = fixture.url("Closed")
    let settled = try fixture.makeLibrary(at: closed, references: ["backend.r2"])
    // Closing alone leaves the -wal as it is.
    try settled.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try settled.close()
    try other.close()

    // "Crashed" keeps its -wal and -shm with no connection left.
    for (folder, reference) in [
      (copied, unique), (closed.deletingLastPathComponent(), "backend.r2"),
    ] {
      let before = try fixture.files(in: folder)
      #expect(
        (before["catalog.sqlite-wal"]?.isEmpty == false) == (folder == copied))
      let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      func dates() throws -> [Date?] {
        try names.map {
          try FileManager.default.attributesOfItem(
            atPath: folder.appendingPathComponent($0).path)[.modificationDate] as? Date
        }
      }
      let datesBefore = try dates()
      #expect(
        try CatalogFile.keychainReferences(at: folder.appendingPathComponent("catalog.sqlite"))
          == [reference])
      #expect(try fixture.files(in: folder) == before)
      #expect(try dates() == datesBefore)
    }
  }

  @Test("Deleting a backend removes an old entry that no listed library uses, else keeps it")
  @MainActor func deletion() async throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let session = fixture.list.startupSession(environment: [:])
    let database = try fixture.makeLibrary(
      at: session.catalogURL, references: ["backend.r2", "backend.b2", unique])
    let other = try fixture.makeClosedLibrary("Other", references: ["backend.b2"])
    try fixture.list.register(other)
    let keychain = MemoryKeychain()
    let keys = BackendCredentials(accessKeyID: "id", secretAccessKey: "secret")
    for reference in ["backend.r2", "backend.b2", unique] {
      try keychain.store(keys, for: reference)
    }
    let before = try fixture.files(in: other.deletingLastPathComponent())

    let app = PinaxAppModel(
      dockIcon: inertDockIcon, defaults: fixture.defaults, library: session,
      databaseOpener: { database }, chooseSourceFolder: { _ in nil }, keychain: keychain)
    await app.start()
    #expect(app.openError == nil)
    #expect(fixture.list.current?.id == session.libraryID, "start lists what it opened")
    let backends = try #require(app.backends)
    for slug in ["r2", "r2-1", "r2-2"] {
      await backends.requestDeletion(slug: slug)
      await backends.confirmDeletion(try #require(backends.pendingDeletion))
    }
    #expect(try CatalogConfiguration.backends(in: database).isEmpty)
    #expect(try !keychain.contains("backend.r2"))
    #expect(try keychain.contains("backend.b2"), "the other library uses it")
    #expect(try !keychain.contains(unique))
    #expect(try fixture.files(in: other.deletingLastPathComponent()) == before)
  }

  @Test("New credentials leave an entry that a copied library uses")
  func replacement() async throws {
    let fixture = try LibraryFixture()
    defer { fixture.remove() }
    let session = fixture.list.startupSession(environment: [:])
    let database = try fixture.makeLibrary(at: session.catalogURL, references: [unique])
    let keychain = MemoryKeychain()
    let old = BackendCredentials(accessKeyID: "old", secretAccessKey: "old")
    let new = BackendCredentials(accessKeyID: "new", secretAccessKey: "new")
    try keychain.store(old, for: unique)
    let reader = CatalogBackendsReader(
      database: database, keychain: keychain,
      mayBeShared: {
        session.list.mayShare($0, with: session, openAt: session.catalogURL.path)
      })
    func reference() throws -> String {
      try CatalogConfiguration.backend(slug: "r2", in: database).keychainRef
    }

    try fixture.list.register(fixture.makeClosedLibrary("Copy", references: [unique]))
    try await reader.storeCredentials(new, forBackend: "r2")
    let moved = try reference()
    #expect(moved != unique)
    #expect(try keychain.load(for: unique) == old)
    #expect(try keychain.load(for: moved) == new)

    // Now its own: replaced in place.
    try await reader.storeCredentials(old, forBackend: "r2")
    #expect(try reference() == moved)
    #expect(try keychain.load(for: moved) == old)
  }
}
