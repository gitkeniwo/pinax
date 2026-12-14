import ArgumentParser
import CatalogCore
import Foundation
import GRDB
import Testing

@testable import pinax

/// Stands in for the Keychain, which no test may touch.
private final class MemoryCredentials: CredentialStorage, @unchecked Sendable {
  var entries: [String: BackendCredentials] = [:]
  func contains(_ reference: String) throws -> Bool { entries[reference] != nil }
  func load(for reference: String) throws -> BackendCredentials? { entries[reference] }
  func store(_ credentials: BackendCredentials, for reference: String) throws {
    entries[reference] = credentials
  }
  func delete(for reference: String) throws { entries[reference] = nil }
}

@Suite(.timeLimit(.minutes(2))) struct SetupCommandTests {
  private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-setup-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
  }

  @Test("No command but init creates a catalog or its directory")
  func noImplicitCatalog() throws {
    try withDirectory { directory in
      let library = directory.appendingPathComponent("library")
      let path = library.appendingPathComponent("catalog.sqlite").path
      let environment = ["PINAX_DB": path]
      let message = "There is no Pinax catalog at \(path). Run: pinax init"
      for arguments in [["ls"], ["migrate"], ["backend", "ls"], ["stats"], ["backup"]] {
        let result = try CLIProcess.run(arguments, in: directory, environment: environment)
        #expect(result.status == 66, "\(arguments)")
        #expect(result.stderr == "Error: \(message)\n", "\(arguments)")
        #expect(result.stdout.isEmpty)
      }
      let doctor = try CLIProcess.run(["doctor"], in: directory, environment: environment)
      #expect(doctor.status == 1)
      #expect(doctor.stdout == "FAILURE\tcatalog\t\(message)\n")

      let badBackup = directory.appendingPathComponent("bad.json")
      try Data("{}".utf8).write(to: badBackup)
      let restore = try CLIProcess.run(
        ["restore", badBackup.path], in: directory, environment: environment)
      #expect(restore.status != 0)
      #expect(!FileManager.default.fileExists(atPath: library.path))

      let created = try CLIProcess.run(["init"], in: directory, environment: environment)
      #expect(created.status == 0)
      #expect(created.stdout == path + "\n")
      #expect(try CLIProcess.run(["ls"], in: directory, environment: environment).status == 0)
    }
  }

  @Test("restore still creates a catalog")
  func restoreCreates() throws {
    let (_, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("backup.json").path
    #expect(try CLIProcess.run(["backup", "-o", file], in: directory).status == 0)
    let path = directory.appendingPathComponent("new/catalog.sqlite").path
    let result = try CLIProcess.run(
      ["restore", file], in: directory, environment: ["PINAX_DB": path])
    #expect(result.status == 0, "\(result.stderr)")
  }

  @Test("init refuses another program's database, unchanged")
  func foreign() throws {
    try withDirectory { directory in
      let url = directory.appendingPathComponent("catalog.sqlite")
      let queue = try DatabaseQueue(path: url.path)
      try queue.write { try $0.execute(sql: "CREATE TABLE song (id INTEGER)") }
      try queue.close()
      let before = try Data(contentsOf: url)
      for arguments in [["init"], ["ls"], ["doctor"]] {
        let result = try CLIProcess.run(arguments, in: directory)
        #expect(result.status == 77, "\(arguments)")
        #expect(result.stderr.contains("not a Pinax catalog"))
      }
      #expect(try Data(contentsOf: url) == before)
      #expect(!FileManager.default.fileExists(atPath: url.path + "-wal"))
    }
  }

  @Test("Without a backend, upload, doctor and project add say how to add one")
  func hints() throws {
    try withDirectory { directory in
      #expect(try CLIProcess.run(["init"], in: directory).status == 0)
      let image = directory.appendingPathComponent("a.png")
      try Data("x".utf8).write(to: image)
      let project = ["project", "add", "--slug", "p", "--name", "P", "--key-prefix", "p"]
      for arguments in [["upload", image.path], project] {
        let result = try CLIProcess.run(arguments, in: directory)
        #expect(result.status == 66)
        #expect(result.stderr == "Error: \(CatalogConfiguration.noBackendsMessage)\n")
      }
      let doctor = try CLIProcess.run(["doctor"], in: directory)
      #expect(doctor.status == 0)
      #expect(doctor.stderr.contains("WARNING\tbackends\t\(CatalogConfiguration.noBackendsMessage)"))

      func addBackend(_ slug: String) throws {
        let result = try CLIProcess.run(
          [
            "backend", "add", "--slug", slug, "--endpoint", "http://127.0.0.1:9", "--bucket", slug,
            "--url-prefix", "http://\(slug).invalid", "--no-credentials",
          ], in: directory)
        #expect(result.status == 0, "\(result.stderr)")
      }
      try addBackend("one")
      #expect(try CLIProcess.run(project, in: directory).status == 0)
      let show = try CLIProcess.run(["project", "show", "p"], in: directory)
      #expect(show.stdout.contains("backend: one\n"))
      try addBackend("two")
      let ambiguous = try CLIProcess.run(
        ["project", "add", "--slug", "q", "--name", "Q", "--key-prefix", "q"], in: directory)
      #expect(ambiguous.status == 64)
      #expect(ambiguous.stderr.contains("Available backends: one, two."))
    }
  }

  @Test("backend check prints one line per item and exits 69 on a failure")
  func backendCheck() throws {
    let (_, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Throwaway values for the closed local port.
    let environment = ["PINAX_ACCESS_KEY_ID": "test", "PINAX_SECRET_ACCESS_KEY": "test"]
    let table = try CLIProcess.run(
      ["backend", "check", "--slug", "r2"], in: directory, environment: environment)
    #expect(table.status == 69)
    #expect(
      table.stdout.split(separator: "\n").map { $0.split(separator: "\t").prefix(2).joined(separator: " ") }
        == ["FAIL endpoint", "SKIP credentials", "SKIP bucket", "SKIP public-url"])
    let json = try CLIProcess.run(
      ["backend", "check", "--slug", "r2", "--format", "json"], in: directory,
      environment: environment)
    #expect(json.status == 69)
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(json.stdout.utf8)) as? [String: Any])
    #expect(document["schema"] as? String == "pinax.backend.check.v1")
    #expect(document["ok"] as? Bool == false)
    #expect(document["bucket_has_images"] is NSNull)
    #expect((document["checks"] as? [[String: Any]])?.count == 4)
    #expect(try CLIProcess.run(["backend", "check", "--slug", "nope"], in: directory).status == 66)
    #expect(try CLIProcess.run(["backend", "check", "--slug", "r2"], in: directory).status == 78)
  }

  @Test("New keys never touch an older entry, with or without --replace-credentials")
  func newEntries() throws {
    let (database, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let old = BackendCredentials(accessKeyID: "old", secretAccessKey: "old")
    let new = BackendCredentials(accessKeyID: "new", secretAccessKey: "new")
    let keychain = MemoryCredentials()
    keychain.entries = ["backend.s3": old, "backend.r2": old]
    let added = try addBackend(
      slug: "s3",
      connection: BackendConnection(
        endpoint: "https://s3.invalid", bucket: "b", urlPrefix: "https://b.invalid"),
      to: database, keychain: keychain, readCredentials: { new })
    #expect(keychain.entries[added.keychainRef] == new)
    #expect(
      try Pinax.parseAsRoot([
        "backend", "add", "--slug", "x", "--endpoint", "https://s3.invalid", "--bucket", "b",
        "--url-prefix", "https://x.invalid", "--replace-credentials",
      ]) is BackendAdd)

    for arguments in [[], ["--replace-credentials"]] {
      try database.write {
        try $0.execute(sql: "UPDATE backend SET keychain_ref = 'backend.r2' WHERE slug = 'r2'")
      }
      let command = try #require(
        try Pinax.parseAsRoot(["backend", "set-credentials", "--slug", "r2"] + arguments)
          as? BackendSetCredentials)
      var notes: [String] = []
      func run() throws -> String {
        _ = try command.perform(
          in: database, keychain: keychain, readCredentials: { new }, note: { notes.append($0) })
        return try CatalogConfiguration.backend(slug: "r2", in: database).keychainRef
      }
      let reference = try run()
      #expect(keychain.entries[reference] == new)
      #expect(notes.count == 1 && notes[0].contains("'backend.r2', was kept"))
      // Its own entry is replaced in place, without a word.
      #expect(try run() == reference)
      #expect(notes.count == 1)
    }
    #expect(keychain.entries["backend.s3"] == old)
    #expect(keychain.entries["backend.r2"] == old)
  }

  @Test("reindex rebuilds a backend with a new reference and can still read an older entry")
  func reindexRecovery() throws {
    try withDirectory { directory in
      let database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
      try Database.migrate(database)
      let backend = try resolveReindexBackend(
        slug: "r2", persistIfMissing: true, in: database,
        environment: [
          "PINAX_S3_ENDPOINT": "https://s3.invalid", "PINAX_S3_BUCKET": "images",
          "PINAX_S3_URL_PREFIX": "https://img.invalid",
        ])
      #expect(!CatalogConfiguration.isLegacyKeychainReference(backend.keychainRef))
      #expect(try isWithoutAssets(backend, in: database))

      let old = BackendCredentials(accessKeyID: "old", secretAccessKey: "old")
      let keychain = MemoryCredentials()
      keychain.entries = ["backend.r2": old]
      func credentials(
        legacy: Bool = true, environment: [String: String] = [:]
      ) throws -> BackendCredentials {
        try reindexCredentials(
          for: backend, usingLegacyEntry: legacy, keychain: keychain, environment: environment)
      }
      #expect(try credentials() == old)
      #expect(throws: CLIError.self) { try credentials(legacy: false) }
      // Keys given for this run come before an entry that may be another library's.
      let given = ["PINAX_ACCESS_KEY_ID": "env", "PINAX_SECRET_ACCESS_KEY": "env"]
      #expect(try credentials(environment: given).accessKeyID == "env")
      let own = BackendCredentials(accessKeyID: "own", secretAccessKey: "own")
      keychain.entries[backend.keychainRef] = own
      #expect(try credentials(environment: given) == own)
    }
  }
}
