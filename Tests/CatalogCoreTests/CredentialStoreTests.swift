import Foundation
import Testing

@testable import CatalogCore

@Suite struct CredentialStoreTests {
  private let first = BackendCredentials(accessKeyID: "first", secretAccessKey: "first-secret")
  private let second = BackendCredentials(accessKeyID: "second", secretAccessKey: "second-secret")

  /// A temporary folder and a Keychain service of this test's own.
  private func withStore(
    _ body: (CredentialStore, Keychain, URL) throws -> Void
  ) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-credentials-\(UUID().uuidString)", isDirectory: true)
    let keychain = Keychain(service: "tech.gitkeniwo.pinax.tests.\(UUID().uuidString)")
    defer {
      for reference in (try? keychain.references()) ?? [] {
        try? keychain.delete(for: reference)
      }
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try? FileManager.default.removeItem(at: directory)
    }
    try body(
      CredentialStore(keychain: keychain, directory: directory), keychain,
      directory.appendingPathComponent("credentials.json"))
  }

  private func permissions(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require(attributes[.posixPermissions] as? Int)
  }

  @Test("The file keeps entries and is 0600 after every write")
  func fileRoundTrip() throws {
    try withStore { _, _, url in
      let file = CredentialFile(url: url)
      try file.store(first, for: "backend.a")
      #expect(try permissions(url) == 0o600)
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
      try file.store(second, for: "backend.b")
      #expect(try permissions(url) == 0o600)
      #expect(try file.load(for: "backend.a") == first)
      #expect(try file.contains("backend.b"))
      try file.delete(for: "backend.a")
      #expect(try permissions(url) == 0o600)
      #expect(try file.load(for: "backend.a") == nil)
      #expect(try file.load(for: "backend.b") == second)
      let names = try FileManager.default.contentsOfDirectory(
        atPath: url.deletingLastPathComponent().path)
      #expect(names == ["credentials.json"], "no temporary file is left")
    }
  }

  @Test("A missing file has no entries, and reading or deleting does not create it")
  func missingFile() throws {
    try withStore { _, _, url in
      let file = CredentialFile(url: url)
      #expect(try file.load(for: "backend.a") == nil)
      #expect(try !file.contains("backend.a"))
      try file.delete(for: "backend.a")
      #expect(!file.exists)
    }
  }

  @Test("Without the file the store is the Keychain; with it, the file, also for a store made before")
  func filePresenceDecides() throws {
    try withStore { store, keychain, url in
      #expect(store.location == .keychain)
      try store.store(first, for: "backend.a")
      #expect(try keychain.load(for: "backend.a") == first)
      #expect(!FileManager.default.fileExists(atPath: url.path))

      try CredentialFile(url: url).store(second, for: "backend.a")
      #expect(store.location == .file)
      #expect(try store.load(for: "backend.a") == second)
      #expect(try keychain.load(for: "backend.a") == first)
    }
  }

  @Test("Switching moves every entry to the file and back")
  func migration() throws {
    try withStore { store, keychain, url in
      try store.store(first, for: "backend.a")
      try store.store(second, for: "backend.b")

      #expect(try store.move(to: .file) == CredentialMove())
      #expect(try permissions(url) == 0o600)
      #expect(try keychain.references().isEmpty)
      #expect(try store.load(for: "backend.a") == first)
      #expect(try store.load(for: "backend.b") == second)

      try store.move(to: .keychain)
      #expect(!FileManager.default.fileExists(atPath: url.path))
      #expect(try keychain.references().sorted() == ["backend.a", "backend.b"])
      #expect(try store.load(for: "backend.a") == first)
      #expect(try store.load(for: "backend.b") == second)
    }
  }

  @Test("With nothing stored, switching still changes where the next entry goes")
  func emptyMigration() throws {
    try withStore { store, keychain, _ in
      try store.move(to: .file)
      try store.store(first, for: "backend.a")
      #expect(store.location == .file)
      #expect(try !keychain.contains("backend.a"))
    }
  }

  @Test("A file that cannot be written leaves the Keychain as it was")
  func failedMoveToFile() throws {
    try withStore { store, keychain, url in
      try store.store(first, for: "backend.a")
      let directory = url.deletingLastPathComponent()
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o500], ofItemAtPath: directory.path)
      #expect(throws: CredentialFileError.self) { try store.move(to: .file) }
      #expect(store.location == .keychain)
      #expect(try keychain.load(for: "backend.a") == first)
    }
  }

  @Test("A file that cannot be read stays as it is, and the switch fails")
  func unreadableFile() throws {
    try withStore { store, keychain, url in
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("not json".utf8).write(to: url)
      #expect(throws: CredentialFileError.self) { try store.move(to: .keychain) }
      #expect(throws: CredentialFileError.self) { try store.store(first, for: "backend.a") }
      #expect(try Data(contentsOf: url) == Data("not json".utf8))
      #expect(try keychain.references().isEmpty)
    }
  }
}
