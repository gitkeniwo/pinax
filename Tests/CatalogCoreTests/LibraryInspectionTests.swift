import Foundation
import GRDB
import os
import Testing

@testable import CatalogCore

@Suite struct LibraryInspectionTests {
  private let local = LocationProbe(isInICloud: { _ in false }, isOnNetworkVolume: { _ in false })

  private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("pinax-inspection-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
  }

  private func snapshot(_ directory: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
      files[name] = try Data(contentsOf: directory.appendingPathComponent(name))
    }
    return files
  }

  private func inspect(_ url: URL) -> LibraryInspection {
    CatalogLibrary.inspect(url, homeDirectory: url, probe: local)
  }

  /// A catalog whose files do not change any more; `inUse` leaves everything
  /// in the -wal, as with a program still running.
  private func withCatalog(
    in folder: URL, inUse: Bool = false, upTo migration: String? = nil,
    adding extra: String? = nil, _ body: (URL) throws -> Void
  ) throws {
    let url = folder.appendingPathComponent("catalog.sqlite")
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      db.add(function: AssetSource.sqlFunction)
      db.add(function: DomainLinks.sqlFunction)
      _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
      if inUse { try db.execute(sql: "PRAGMA wal_autocheckpoint = 0") }
    }
    let queue = try DatabaseQueue(path: url.path, configuration: configuration)
    if let migration {
      try CatalogCore.Database.migrator.migrate(queue, upTo: migration)
    } else {
      try CatalogCore.Database.migrator.migrate(queue)
    }
    if !inUse { try queue.inDatabase { _ = try $0.checkpoint(.truncate) } }
    if let extra {
      try queue.write {
        try $0.execute(sql: "INSERT INTO grdb_migrations VALUES (?)", arguments: [extra])
      }
    }
    if !inUse { try queue.close() }
    try body(url)
    if inUse { try queue.close() }
  }

  @Test("A newer library is refused and unchanged, also its -wal and -shm", arguments: [false, true])
  func newer(inUse: Bool) throws {
    try withDirectory { root in
      try withCatalog(in: root, inUse: inUse, adding: "v999_future") { url in
        let before = try snapshot(root)
        #expect(!inUse || before.count == 3)
        #expect(inspect(root).condition == .newer(unknownMigrations: ["v999_future"]))
        #expect(throws: NewerCatalogError(unknownMigrations: ["v999_future"])) {
          try CatalogCore.Database.open(at: url)
        }
        #expect(try snapshot(root) == before)
      }
    }
  }

  @Test("A current and an older library are told apart without a change", arguments: [false, true])
  func openable(inUse: Bool) throws {
    try withDirectory { root in
      let older = root.appendingPathComponent("older", isDirectory: true)
      let current = root.appendingPathComponent("current", isDirectory: true)
      for folder in [older, current] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      }
      try withCatalog(in: current, inUse: inUse) { url in
        let before = try snapshot(current)
        let inspection = inspect(url)
        #expect(inspection.condition == .current && inspection.canOpen)
        #expect(inspection.databaseURL == url && inspection.hazard == nil)
        #expect(inspect(current).condition == .current)
        #expect(try snapshot(current) == before)
      }
      try withCatalog(in: older, inUse: inUse, upTo: "v1_initial") { url in
        let before = try snapshot(older)
        let pending = Array(CatalogCore.Database.migrator.migrations.dropFirst())
        #expect(inspect(url).condition == .older(pendingMigrations: pending))
        #expect(inspect(url).canOpen)
        #expect(try snapshot(older) == before)
      }
    }
  }

  @Test("A read-only file and a read-only folder are named and left unchanged")
  func readOnly() throws {
    try withDirectory { root in
      try withCatalog(in: root) { url in
        let before = try snapshot(root)
        func check(
          _ condition: LibraryInspection.Condition, path: String,
          sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
          #expect(inspect(root).condition == condition, sourceLocation: sourceLocation)
          #expect(throws: CatalogFileError.readOnly(path: path), sourceLocation: sourceLocation) {
            try CatalogCore.Database.open(at: url)
          }
          #expect(try snapshot(root) == before, sourceLocation: sourceLocation)
        }
        #expect(chmod(url.path, 0o444) == 0)
        try check(.readOnlyFile(name: "catalog.sqlite"), path: url.path)
        #expect(chmod(url.path, 0o644) == 0)
        // Locked in the Finder.
        #expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0)
        try check(.readOnlyFile(name: "catalog.sqlite"), path: url.path)
        #expect(chflags(url.path, 0) == 0)
        #expect(chmod(root.path, 0o555) == 0)
        defer { chmod(root.path, 0o755) }
        try check(.readOnlyFolder, path: root.path)
      }
    }
  }

  @Test("A locked library in use is read from a copy that can be removed")
  func lockedInUse() throws {
    try withDirectory { root in
      try withCatalog(in: root, inUse: true) { url in
        #expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(url.path, 0) }
        let before = try snapshot(root)
        #expect(inspect(root).condition == .readOnlyFile(name: "catalog.sqlite"))
        #expect(try snapshot(root) == before)
      }
    }
  }

  @Test("What is not a library is refused with the reason and left unchanged")
  func notLibrary() throws {
    try withDirectory { root in
      #expect(inspect(root).condition == .notLibrary(.noCatalog))
      let url = root.appendingPathComponent("catalog.sqlite")
      try Data().write(to: url)
      #expect(inspect(root).condition == .notLibrary(.empty))
      try Data("just some notes, longer than a header".utf8).write(to: url)
      #expect(inspect(root).condition == .notLibrary(.notSQLite))
      #expect(try snapshot(root).count == 1)

      let other = root.appendingPathComponent("invoices.sqlite")
      let queue = try DatabaseQueue(path: other.path)
      try queue.inDatabase { _ = try String.fetchOne($0, sql: "PRAGMA journal_mode = WAL") }
      try queue.write { try $0.execute(sql: "CREATE TABLE invoice (id)") }
      let before = try snapshot(root)
      #expect(before.count == 4)
      #expect(inspect(other).condition == .notLibrary(.otherDatabase))
      #expect(!inspect(other).canOpen)
      #expect(try snapshot(root) == before)
      try queue.close()
    }
  }

  @Test("A missing library is missing, and nothing is made")
  func missing() throws {
    try withDirectory { root in
      for name in ["Travel", "Travel/catalog.sqlite", "other.sqlite"] {
        #expect(inspect(root.appendingPathComponent(name)).condition == .missing, "\(name)")
      }
      let left = try snapshot(root)
      #expect(left.isEmpty)
    }
  }

  @Test("A folder means its catalog.sqlite, and ~ and relative paths are expanded")
  func paths() throws {
    try withDirectory { root in
      let folder = root.appendingPathComponent("folder.sqlite", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data().write(to: root.appendingPathComponent("plain"))
      let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
      for (path, expected) in [
        ("folder.sqlite", "\(root.path)/folder.sqlite/catalog.sqlite"),
        ("plain", "\(root.path)/plain"),
        ("new", "\(root.path)/new/catalog.sqlite"),
        ("./a/../new.SQLITE", "\(root.path)/new.SQLITE"),
        ("new.sqlite/", "\(root.path)/new.sqlite/catalog.sqlite"),
        (".", "\(root.path)/catalog.sqlite"),
        ("/nowhere/x", "/nowhere/x/catalog.sqlite"),
        ("~", "/Users/someone/catalog.sqlite"),
        ("~/Pictures/a.sqlite", "/Users/someone/Pictures/a.sqlite"),
      ] {
        let url = DBLocation.databaseURL(
          inLibrary: path, currentDirectory: root, homeDirectory: home)
        #expect(url.path == expected, "\(path)")
      }
    }
  }

  @Test("Synced folders are named by their service, and network volumes recognised")
  func hazards() throws {
    try withDirectory { home in
      let probe = LocationProbe(
        isInICloud: { $0.lastPathComponent == "Documents" },
        isOnNetworkVolume: { $0.path.contains("/Share") })
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent("Documents/Work"), withIntermediateDirectories: true)
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent("Share"), withIntermediateDirectories: true)
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent("Dropbox"), withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        at: home.appendingPathComponent("Link"),
        withDestinationURL: home.appendingPathComponent("Dropbox"))
      let cloud = "Library/CloudStorage"
      let expected: [(String, LibraryLocationHazard?)] = [
        ("\(cloud)/GoogleDrive-me@example.com/My Drive/a", .synced(.googleDrive)),
        ("\(cloud)/OneDrive-Personal/a", .synced(.oneDrive)),
        ("\(cloud)/Dropbox/a", .synced(.dropbox)),
        ("\(cloud)/Box-Box/a", .synced(nil)),
        ("Library/Mobile Documents/com~apple~CloudDocs/a", .synced(.iCloudDrive)),
        ("Dropbox/a", .synced(.dropbox)),
        ("dropbox/a", .synced(.dropbox)),
        ("Link/new/a", .synced(.dropbox)),
        ("Dropbox2/a", nil),
        ("Documents/Work/new/a", .synced(.iCloudDrive)),
        ("Share/new/a", .networkVolume),
        ("Pictures/a", nil),
      ]
      for (path, hazard) in expected {
        let url = home.appendingPathComponent(path).appendingPathComponent("catalog.sqlite")
        #expect(
          CatalogLibrary.inspect(url, homeDirectory: home, probe: probe).hazard == hazard,
          "\(path)")
        let problem = DatabasePathSafety.problem(at: url, homeDirectory: home, probe: probe)
        #expect((problem == nil) == (hazard == nil), "\(path)")
      }

      // Ancestor iCloud walk stops before `home` and never probes `home`, `/Users`, or `/`.
      let probedPaths = OSAllocatedUnfairLock<[String]>(initialState: [])
      let countingProbe = LocationProbe(
        isInICloud: { path in
          probedPaths.withLock { $0.append(path.path) }
          return false
        },
        isOnNetworkVolume: { _ in false })
      let localFolder = home.appendingPathComponent("LocalFolder")
      try FileManager.default.createDirectory(at: localFolder, withIntermediateDirectories: true)
      let localURL = localFolder.appendingPathComponent("catalog.sqlite")
      #expect(
        DatabasePathSafety.hazard(at: localURL, homeDirectory: home, probe: countingProbe) == nil)
      #expect(probedPaths.withLock { $0 } == [DBLocation.realPath(of: localFolder.path)])
      #expect(LocationProbe.system.isOnNetworkVolume(home) == false)
      #expect(
        LocationProbe.system.isOnNetworkVolume(
          home.appendingPathComponent("does-not-exist-\(UUID().uuidString)")) == false)
    }
  }

  @Test("In a synced Documents folder a library opens with a warning but is not created")
  func syncedDocuments() throws {
    try withDirectory { home in
      let probe = LocationProbe(
        isInICloud: { $0.lastPathComponent == "Documents" }, isOnNetworkVolume: { _ in false })
      let folder = home.appendingPathComponent("Documents", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let url = folder.appendingPathComponent("catalog.sqlite")
      func prepare(creating: Bool) throws -> DatabaseLocationWarning? {
        try DatabasePathSafety.prepareToOpen(
          at: url, creating: creating, homeDirectory: home, probe: probe)
      }
      #expect(throws: DatabaseLocationError.self) { try prepare(creating: true) }
      #expect(throws: DatabaseLocationError.self) { try prepare(creating: false) }
      #expect(throws: DatabaseLocationError.self) {
        try DatabasePathSafety.refuseNewDatabase(at: url, homeDirectory: home, probe: probe)
      }
      try withCatalog(in: folder) { _ in
        let warning = try prepare(creating: false)
        #expect(warning != nil)
        let inspection = CatalogLibrary.inspect(folder, homeDirectory: home, probe: probe)
        #expect(inspection.canOpen && inspection.hazard == .synced(.iCloudDrive))
      }
      // An empty file that is already there is no way around it.
      #expect(throws: DatabaseLocationError.self) { try prepare(creating: true) }
    }
  }
}
