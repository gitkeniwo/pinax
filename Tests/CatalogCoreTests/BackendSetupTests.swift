import Foundation
import GRDB
import Testing

@testable import CatalogCore

/// Stands in for the Keychain, which no test may touch.
final class MemoryCredentials: CredentialStorage, @unchecked Sendable {
  struct Unreadable: Error {}
  var entries: [String: BackendCredentials] = [:]
  var loadFails = false
  var storeFailsAfter = Int.max
  private(set) var changes = 0

  func contains(_ reference: String) throws -> Bool { entries[reference] != nil }
  func load(for reference: String) throws -> BackendCredentials? {
    if loadFails { throw Unreadable() }
    return entries[reference]
  }
  func store(_ credentials: BackendCredentials, for reference: String) throws {
    if changes >= storeFailsAfter { throw Unreadable() }
    changes += 1
    entries[reference] = credentials
  }
  func delete(for reference: String) throws {
    changes += 1
    entries[reference] = nil
  }
}

@Suite struct BackendSetupTests {
  private let old = BackendCredentials(accessKeyID: "old", secretAccessKey: "old-secret")
  private let new = BackendCredentials(accessKeyID: "new", secretAccessKey: "new-secret")
  private let connection = BackendConnection(
    endpoint: "https://s3.example.com/", bucket: " images ",
    urlPrefix: "https://img.example.com/")

  private func withDatabase(_ body: (DatabasePool) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-backend-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try CatalogCore.Database.open(
      at: directory.appendingPathComponent("catalog.sqlite"))
    try CatalogCore.Database.migrate(database)
    try body(database)
  }

  private func add(
    _ keychain: MemoryCredentials, replacing: Bool = false,
    newReference: (String) -> String = CatalogConfiguration.newKeychainReference(forBackend:),
    to database: DatabasePool
  ) throws -> Backend {
    try CatalogConfiguration.addBackend(
      slug: "r2", connection: connection, credentials: new, replacingExisting: replacing,
      keychain: keychain, newReference: newReference, to: database)
  }

  /// Makes the catalog refuse the backend after the Keychain was written.
  private func refuseBackends(in database: DatabasePool) throws {
    try database.write {
      try $0.execute(
        sql: """
          CREATE TRIGGER refuse BEFORE INSERT ON backend
          BEGIN SELECT RAISE(ABORT, 'refused'); END
          """)
    }
  }

  @Test("A new backend is saved normalized, with its credentials")
  func adds() throws {
    try withDatabase { database in
      let keychain = MemoryCredentials()
      let backend = try add(keychain, to: database)
      #expect(backend.endpoint == "https://s3.example.com")
      #expect(backend.bucket == "images")
      #expect(backend.urlPrefix == "https://img.example.com")
      #expect(backend.keychainRef.hasPrefix("backend.r2."))
      #expect(keychain.entries == [backend.keychainRef: new])
    }
  }

  @Test("An existing entry is replaced only when the caller says so")
  func existingEntry() throws {
    try withDatabase { database in
      let keychain = MemoryCredentials()
      keychain.entries = ["backend.r2": old]
      #expect {
        try add(keychain, newReference: { _ in "backend.r2" }, to: database)
      } throws: { error in
        guard case CredentialStorageError.alreadyExists("backend.r2") = error else { return false }
        return true
      }
      #expect(keychain.changes == 0)
      #expect(try CatalogConfiguration.backends(in: database).isEmpty)
      _ = try add(keychain, replacing: true, newReference: { _ in "backend.r2" }, to: database)
      #expect(keychain.entries == ["backend.r2": new])
    }
  }

  @Test("A failed catalog write puts the old entry back, or removes the new one")
  func rollback() throws {
    try withDatabase { database in
      try refuseBackends(in: database)
      let keychain = MemoryCredentials()
      #expect(throws: DatabaseError.self) { try add(keychain, newReference: { _ in "backend.r2" }, to: database) }
      #expect(keychain.entries.isEmpty)
      keychain.entries = ["backend.r2": old]
      #expect(throws: DatabaseError.self) { try add(keychain, replacing: true, newReference: { _ in "backend.r2" }, to: database) }
      #expect(keychain.entries == ["backend.r2": old])
    }
  }

  @Test("A rollback that fails is reported")
  func failedRollback() throws {
    try withDatabase { database in
      try refuseBackends(in: database)
      let keychain = MemoryCredentials()
      keychain.entries = ["backend.r2": old]
      keychain.storeFailsAfter = 1
      #expect {
        try add(keychain, replacing: true, newReference: { _ in "backend.r2" }, to: database)
      } throws: { error in
        guard case CredentialStorageError.rollbackFailed = error else { return false }
        return !String(describing: error).contains("secret")
      }
    }
  }

  @Test("An entry that cannot be read is never replaced")
  func unreadableEntry() throws {
    try withDatabase { database in
      let keychain = MemoryCredentials()
      keychain.entries = ["backend.r2": old]
      keychain.loadFails = true
      #expect(throws: CredentialStorageError.self) {
        try add(keychain, replacing: true, newReference: { _ in "backend.r2" }, to: database)
      }
      #expect(keychain.changes == 0)
      let backends = try CatalogConfiguration.backends(in: database)
      #expect(backends.isEmpty)
    }
  }

  @Test("A taken slug or a wrong field changes nothing")
  func refusedBeforeKeychain() throws {
    try withDatabase { database in
      let keychain = MemoryCredentials()
      _ = try add(keychain, to: database)
      #expect(throws: CatalogConfigurationError.backendAlreadyExists("r2")) {
        try add(keychain, replacing: true, to: database)
      }
      #expect(throws: CatalogConfigurationError.emptyBackendBucket) {
        try CatalogConfiguration.addBackend(
          slug: "b", connection: BackendConnection(
            endpoint: "https://s3.example.com", bucket: " ", urlPrefix: "https://b.example.com"),
          credentials: new, keychain: keychain, to: database)
      }
      #expect(keychain.changes == 1)
    }
  }

  private func withTwoDatabases(_ body: (DatabasePool, DatabasePool) throws -> Void) throws {
    try withDatabase { first in try withDatabase { second in try body(first, second) } }
  }

  /// A backend as an older version saved it.
  private func addLegacy(reference: String = "backend.r2", to database: DatabasePool) throws {
    _ = try CatalogConfiguration.addBackend(
      slug: "r2", endpoint: "https://s3.example.com", bucket: "images", region: "auto",
      urlPrefix: "https://img.example.com", keychainReference: reference, to: database)
  }

  private func reference(in database: DatabasePool) throws -> String {
    try CatalogConfiguration.backend(slug: "r2", in: database).keychainRef
  }

  @Test("A new reference is told from an old one by its form")
  func referenceFormats() {
    let reference = CatalogConfiguration.newKeychainReference(forBackend: "my-r2")
    #expect(reference.hasPrefix("backend.my-r2."))
    #expect(reference != CatalogConfiguration.newKeychainReference(forBackend: "my-r2"))
    #expect(!CatalogConfiguration.isLegacyKeychainReference(reference))
    #expect(!CatalogConfiguration.isLegacyKeychainReference(""))
    for old in ["backend.r2", "backend.my.r2", "custom", "backend.r2.abc", reference + "0"] {
      #expect(CatalogConfiguration.isLegacyKeychainReference(old), "\(old)")
    }
  }

  @Test("Two libraries with the same slug keep their own keys through a change and a removal")
  func twoLibraries() throws {
    try withTwoDatabases { first, second in
      let keychain = MemoryCredentials()
      // An older library's entry does not get in the way, and is left alone.
      keychain.entries = ["backend.r2": old]
      func add(_ credentials: BackendCredentials, to database: DatabasePool) throws -> String {
        try CatalogConfiguration.addBackend(
          slug: "r2", connection: connection, credentials: credentials, keychain: keychain,
          to: database
        ).keychainRef
      }
      let one = try add(old, to: first)
      let two = try add(new, to: second)
      #expect(keychain.entries == ["backend.r2": old, one: old, two: new])

      let changed = BackendCredentials(accessKeyID: "changed", secretAccessKey: "s")
      try CatalogConfiguration.setBackendCredentials(
        slug: "r2", credentials: changed, keychain: keychain, in: first)
      #expect(try reference(in: first) == one)
      #expect(keychain.entries == ["backend.r2": old, one: changed, two: new])

      let summary = try CatalogConfiguration.deleteBackend(slug: "r2", in: first)
      #expect(summary.keychainReference == one)
      #expect(!summary.credentialsMayBeShared)
      #expect(try reference(in: second) == two)
    }
  }

  @Test("An old reference is read as it is; changing its keys moves only this library to a new entry")
  func changesLegacy() throws {
    try withTwoDatabases { first, second in
      try addLegacy(to: first)
      try addLegacy(to: second)
      let keychain = MemoryCredentials()
      keychain.entries = ["backend.r2": old]
      #expect(try keychain.load(for: reference(in: first)) == old)
      #expect(keychain.changes == 0)

      let backend = try CatalogConfiguration.setBackendCredentials(
        slug: "r2", credentials: new, keychain: keychain, in: first)
      #expect(!CatalogConfiguration.isLegacyKeychainReference(backend.keychainRef))
      #expect(try reference(in: second) == "backend.r2")
      #expect(keychain.entries == ["backend.r2": old, backend.keychainRef: new])
      // An older version reads the column as it is and looks that name up.
      let stored = try first.read {
        try String.fetchOne($0, sql: "SELECT keychain_ref FROM backend WHERE slug = 'r2'")
      }
      #expect(try keychain.load(for: try #require(stored)) == new)
    }
  }

  @Test("A new-format entry the caller says is shared is left, and a backend without one gets one")
  func changesSharedOrMissing() throws {
    try withDatabase { database in
      let keychain = MemoryCredentials()
      let shared = try add(keychain, to: database).keychainRef
      var asked: [String] = []
      let moved = try CatalogConfiguration.setBackendCredentials(
        slug: "r2", credentials: old,
        isShared: {
          asked.append($0)
          return true
        }, keychain: keychain, in: database)
      #expect(asked == [shared])
      #expect(moved.keychainRef != shared)
      #expect(keychain.entries == [shared: new, moved.keychainRef: old])
    }
    try withDatabase { database in
      try addLegacy(reference: "", to: database)
      let keychain = MemoryCredentials()
      keychain.entries = ["backend.r2": old]
      let backend = try CatalogConfiguration.setBackendCredentials(
        slug: "r2", credentials: new, keychain: keychain, in: database)
      #expect(keychain.entries == ["backend.r2": old, backend.keychainRef: new])
    }
  }

  @Test("When the backend's row cannot be changed, the new entry goes and nothing else changed")
  func changeRollback() throws {
    try withDatabase { database in
      try addLegacy(to: database)
      try database.write {
        try $0.execute(
          sql: """
            CREATE TRIGGER refuse BEFORE UPDATE ON backend
            BEGIN SELECT RAISE(ABORT, 'refused'); END
            """)
      }
      let keychain = MemoryCredentials()
      keychain.entries = ["backend.r2": old]
      #expect(throws: DatabaseError.self) {
        try CatalogConfiguration.setBackendCredentials(
          slug: "r2", credentials: new, keychain: keychain, in: database)
      }
      #expect(keychain.entries == ["backend.r2": old])
      #expect(try reference(in: database) == "backend.r2")
    }
  }

  @Test("A change made meanwhile is not overwritten")
  func concurrentChange() throws {
    try withDatabase { database in
      try addLegacy(to: database)
      let keychain = MemoryCredentials()
      #expect(throws: CatalogConfigurationError.backendCredentialsChanged("r2")) {
        try CatalogConfiguration.setBackendCredentials(
          slug: "r2", credentials: new, keychain: keychain,
          newReference: { slug in
            try? database.write {
              try $0.execute(sql: "UPDATE backend SET keychain_ref = 'theirs'")
            }
            return CatalogConfiguration.newKeychainReference(forBackend: slug)
          }, in: database)
      }
      #expect(keychain.entries.isEmpty)
      #expect(try reference(in: database) == "theirs")
    }
  }

  @Test("Removing a backend reports whether its entry may be shared")
  func deletionSharing() throws {
    try withDatabase { database in
      try addLegacy(to: database)
      func preview(_ mayBeShared: Bool?) throws -> Bool {
        guard let mayBeShared else {
          return try CatalogConfiguration.deleteBackend(slug: "r2", dryRun: true, in: database)
            .credentialsMayBeShared
        }
        return try CatalogConfiguration.deleteBackend(
          slug: "r2", dryRun: true, mayBeShared: { _ in mayBeShared }, in: database
        ).credentialsMayBeShared
      }
      #expect(try preview(nil))
      #expect(try preview(true))
      #expect(try !preview(false))
    }
  }

  @Test("addBackend checks every field itself")
  func validation() throws {
    try withDatabase { database in
      func add(
        slug: String = "b", endpoint: String = "https://s3.example.com", bucket: String = "b",
        region: String = "auto", urlPrefix: String = "https://b.example.com"
      ) throws {
        _ = try CatalogConfiguration.addBackend(
          slug: slug, endpoint: endpoint, bucket: bucket, region: region, urlPrefix: urlPrefix,
          keychainReference: "", to: database)
      }
      for slug in ["", "-a", "a-", "A", "a b", "é"] {
        #expect(throws: CatalogConfigurationError.invalidSlug(slug)) { try add(slug: slug) }
      }
      #expect(throws: CatalogConfigurationError.invalidBackendEndpoint("ftp://x")) {
        try add(endpoint: "ftp://x")
      }
      #expect(throws: CatalogConfigurationError.invalidBackendURLPrefix("img.example.com")) {
        try add(urlPrefix: "img.example.com")
      }
      #expect(throws: CatalogConfigurationError.unsupportedURLParts(field: "Endpoint")) {
        try add(endpoint: "https://key:secret@s3.example.com")
      }
      #expect(throws: CatalogConfigurationError.unsupportedURLParts(field: "URL prefix")) {
        try add(urlPrefix: "https://b.example.com?x=1")
      }
      #expect(throws: CatalogConfigurationError.invalidBackendBucket("a/b")) {
        try add(bucket: "a/b")
      }
      #expect(throws: CatalogConfigurationError.invalidBackendRegion("us east")) {
        try add(region: "us east")
      }
      let backends = try CatalogConfiguration.backends(in: database)
      #expect(backends.isEmpty)
    }
  }

  @Test("The bucket is taken out of a pasted R2 address, and only of that")
  func r2Address() throws {
    let r2 = "https://abc.eu.r2.cloudflarestorage.com"
    for bucket in ["", "images"] {
      let pair = try BackendValidation.endpointAndBucket(endpoint: r2 + "/images", bucket: bucket)
      #expect(pair == (r2, "images"))
    }
    #expect(
      throws: CatalogConfigurationError.endpointNamesOtherBucket(
        endpointBucket: "images", bucket: "other")
    ) {
      try BackendValidation.endpointAndBucket(endpoint: r2 + "/images", bucket: "other")
    }
    #expect(BackendValidation.splitR2Address(r2) == nil)
    #expect(BackendValidation.isR2Address(r2))
    #expect(!BackendValidation.isR2Address("https://r2.cloudflarestorage.com.example.com"))
    #expect(BackendValidation.splitR2Address("https://s3.example.com/images") == nil)
    #expect(
      BackendValidation.splitR2Address("https://r2.cloudflarestorage.com.example.com/a") == nil)
    let other = try BackendValidation.endpointAndBucket(
      endpoint: "https://s3.example.com/v1", bucket: "images")
    #expect(other == ("https://s3.example.com/v1", "images"))
  }

  @Test("Suggested slugs are valid and unused")
  func suggestedSlugs() throws {
    #expect(
      BackendValidation.suggestedSlug(
        forBucket: "旅行", existing: ["project"], fallback: "project") == "project-2")
    func suggest(_ bucket: String, _ existing: [String] = []) -> String {
      BackendValidation.suggestedSlug(forBucket: bucket, existing: existing)
    }
    #expect(suggest("image-hosting") == "image-hosting")
    #expect(suggest("My.Photos_2026") == "my-photos-2026")
    #expect(suggest("图床") == "bucket")
    #expect(suggest("images", ["images", "images-2"]) == "images-3")
  }
}
