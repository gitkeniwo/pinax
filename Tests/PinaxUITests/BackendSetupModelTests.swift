import CatalogCore
import Foundation
import GRDB
import Testing

@testable import PinaxUI

/// Stands in for the Keychain, which no test may touch.
final class MemoryKeychain: CredentialStorage, @unchecked Sendable {
  private let lock = NSLock()
  private var entries: [String: BackendCredentials] = [:]
  private var reads = 0
  private var failure: (any Error)?

  var loads: Int { lock.withLock { reads } }
  func refuse(with error: any Error) { lock.withLock { failure = error } }
  func contains(_ reference: String) throws -> Bool { lock.withLock { entries[reference] != nil } }
  func load(for reference: String) throws -> BackendCredentials? {
    lock.withLock {
      reads += 1
      return entries[reference]
    }
  }
  func store(_ credentials: BackendCredentials, for reference: String) throws {
    try lock.withLock {
      if let failure { throw failure }
      entries[reference] = credentials
    }
  }
  func delete(for reference: String) throws { lock.withLock { entries[reference] = nil } }
  /// The entry a new backend got; its name ends in a random part.
  func entry(ofNewBackend slug: String) -> BackendCredentials? {
    lock.withLock { entries.first { $0.key.hasPrefix("backend.\(slug).") }?.value }
  }
}

/// The real catalog and save over a stand-in Keychain; the check waits for
/// `finish` instead of a network.
final class StubBackendSetup: BackendSetupServing, @unchecked Sendable {
  let catalog: CatalogBackendSetupService
  private let lock = NSLock()
  private var waiting: [CheckedContinuation<BackendCheckReport, any Error>] = []
  private var checked: [BackendConnection] = []
  private var settled: [BackendCheckResult] = []
  private var refusesTakenNames = false

  init(database: DatabasePool, keychain: MemoryKeychain) {
    catalog = CatalogBackendSetupService(database: database, keychain: keychain)
  }

  var connections: [BackendConnection] { lock.withLock { checked } }
  func settleFirst(_ results: [BackendCheckResult]) { lock.withLock { settled = results } }

  /// Acts as if new keys still collided with an older version's.
  func refuseTakenNames() { lock.withLock { refusesTakenNames = true } }

  func finish(_ report: BackendCheckReport) {
    lock.withLock {
      let continuations = waiting
      waiting = []
      return continuations
    }.forEach { $0.resume(returning: report) }
  }

  func backendSlugs() async throws -> [String] { try await catalog.backendSlugs() }
  func hasSavedKeys(forBackend slug: String) async throws -> Bool {
    try await catalog.hasSavedKeys(forBackend: slug)
  }
  func check(
    _ connection: BackendConnection, credentials: BackendCredentials,
    progress: @escaping @Sendable ([BackendCheckResult]) async -> Void
  ) async throws -> BackendCheckReport {
    let settled = lock.withLock { self.settled }
    if !settled.isEmpty { await progress(settled) }
    return try await withCheckedThrowingContinuation { continuation in
      lock.withLock {
        waiting.append(continuation)
        checked.append(connection)
      }
    }
  }
  func addBackend(
    slug: String, connection: BackendConnection, credentials: BackendCredentials,
    replacingExisting: Bool, meta: String
  ) async throws {
    if !replacingExisting, lock.withLock({ refusesTakenNames }),
      try await hasSavedKeys(forBackend: slug)
    {
      throw CredentialStorageError.alreadyExists(reference: "backend.\(slug)")
    }
    try await catalog.addBackend(
      slug: slug, connection: connection, credentials: credentials,
      replacingExisting: replacingExisting, meta: meta)
  }
}

extension BackendCheckReport {
  static func passing(hasImages: Bool = true) -> BackendCheckReport {
    BackendCheckReport(
      results: BackendCheckItem.allCases.map {
        BackendCheckResult(item: $0, outcome: .passed(detail: "ok"))
      }, bucketHasImages: hasImages)
  }

  static let rejectedKeys = BackendCheckReport(
    results: [
      .init(item: .endpoint, outcome: .passed(detail: "s3.invalid")),
      .init(
        item: .credentials, outcome: .failed(reason: "HTTP 403", fix: "Check the secret.")),
      .init(item: .bucket, outcome: .notChecked(reason: "Waiting.")),
      .init(item: .publicURL, outcome: .notChecked(reason: "Waiting.")),
    ], bucketHasImages: nil)

  static let emptyBucket = BackendCheckReport(
    results: passing().results.dropLast()
      + [.init(item: .publicURL, outcome: .notChecked(reason: "Nothing to open."))],
    bucketHasImages: false)
}

@MainActor
func waitForSetup(_ condition: () -> Bool) async {
  for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
func fillSetupForm(_ setup: BackendSetupModel, bucket: String = "blog-images") {
  setup.edit(.endpoint, "https://abc.r2.cloudflarestorage.com")
  setup.edit(.bucket, bucket)
  setup.edit(.publicURL, "https://img.example.com")
  setup.edit(.accessKeyID, "AKID-SENTINEL")
  setup.edit(.secretAccessKey, "SECRET-SENTINEL")
}

@MainActor
@Suite struct BackendSetupModelTests {
  private func withSetup(
    _ body: (BackendSetupModel, StubBackendSetup, MemoryKeychain, DatabasePool) async throws -> Void
  ) async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MemoryKeychain()
    let service = StubBackendSetup(database: database, keychain: keychain)
    let setup = BackendSetupModel(service: service)
    await setup.prepare()
    try await body(setup, service, keychain, database)
  }

  private func checked(
    _ setup: BackendSetupModel, _ service: StubBackendSetup, _ report: BackendCheckReport
  ) async {
    let before = service.connections.count
    if setup.step == .form { setup.startCheck() } else { setup.tryAgain() }
    await waitForSetup { service.connections.count > before }
    service.finish(report)
    await waitForSetup { setup.report != nil }
  }

  @Test("A pasted R2 address fills in the bucket; a typed one waits for the end of editing; others are left alone")
  func pastedAddress() async throws {
    try await withSetup { setup, _, _, _ in
      setup.edit(.endpoint, "https://abc.r2.cloudflarestorage.com/blog-images")
      #expect(setup[.endpoint] == "https://abc.r2.cloudflarestorage.com")
      #expect(setup[.bucket] == "blog-images")
      #expect(setup[.name] == "blog-images")
      #expect(setup.isBucketFromEndpoint)
      setup.edit(.bucket, "blog-image")
      #expect(!setup.isBucketFromEndpoint)

      setup.edit(.endpoint, "https://abc.r2.cloudflarestorage.com/")
      setup.edit(.endpoint, "https://abc.r2.cloudflarestorage.com/p")
      setup.edit(.endpoint, "https://abc.r2.cloudflarestorage.com/ph")
      #expect(setup[.bucket] == "blog-image")
      setup.endEditing(.endpoint)
      #expect(setup[.bucket] == "ph")

      setup.edit(.endpoint, "https://s3.example.com/photos")
      #expect(setup[.endpoint] == "https://s3.example.com/photos")
      #expect(setup[.bucket] == "ph")
    }
  }

  @Test("The name follows the bucket, is free in the catalog, and stays once typed")
  func name() async throws {
    try await withSetup { setup, _, _, _ in
      #expect(!setup.showsName)
      setup.edit(.bucket, "R2")
      #expect(setup[.name] == "r2-2")
      setup.edit(.name, "mine")
      setup.edit(.bucket, "other")
      #expect(setup[.name] == "mine")
    }
  }

  @Test("Errors show on leaving a field or on Check, go with the next edit, and hold Check back")
  func validation() async throws {
    try await withSetup { setup, service, _, _ in
      #expect(!setup.canCheck)
      fillSetupForm(setup)
      #expect(setup.canCheck)
      setup.choose(.otherS3)
      #expect(!setup.canCheck)
      setup.edit(.region, "eu-central-1")
      #expect(setup.canCheck)

      setup.edit(.publicURL, "img.example.com")
      #expect(setup.errors.isEmpty)
      setup.endEditing(.publicURL)
      #expect(setup.errors[.publicURL] == "Start with https://")
      #expect(!setup.canCheck)
      setup.edit(.publicURL, "https://img.example.com")
      #expect(setup.errors.isEmpty)

      setup.edit(.name, "r2")
      setup.startCheck()
      #expect(setup.step == .form)
      #expect(setup.errors[.name] == "Backend 'r2' already exists.")
      #expect(setup.isNameExpanded)
      #expect(service.connections.isEmpty)
    }
  }

  @Test("Rows while checking, when all passed, when the keys are rejected and for an empty bucket")
  func rows() async throws {
    try await withSetup { setup, service, _, _ in
      fillSetupForm(setup)
      service.settleFirst(Array(BackendCheckReport.passing().results.prefix(3)))
      setup.startCheck()
      #expect(setup.checkTitle == "Checking Connection…")
      #expect(setup.checkSubtitle == "blog-images on Cloudflare R2")
      #expect(setup.checkRows.map(\.word) == ["Checking…", "Waiting", "Waiting", "Waiting"])
      await waitForSetup { service.connections.count == 1 }
      #expect(
        setup.checkRows.map(\.word) == ["Reachable", "Accepted", "Can be listed", "Checking…"])
      #expect(service.connections.first?.region == "auto")

      service.finish(.rejectedKeys)
      await waitForSetup { setup.report != nil }
      #expect(setup.checkTitle == "Check Failed")
      #expect(setup.checkRows.map(\.word) == ["Reachable", "Rejected", "Not checked", "Not checked"])
      #expect(setup.checkRows.map(\.note) == [nil, "Check the secret.", nil, nil])
      #expect(setup.checkRows[1].help == "HTTP 403")

      await checked(setup, service, .emptyBucket)
      #expect(setup.checkTitle == "Connection OK")
      #expect(setup.checkRows[3].note == "The bucket is empty, so there’s no file to open.")
    }
  }

  @Test("Back cancels the check; its late answer is dropped and the next one starts again")
  func back() async throws {
    try await withSetup { setup, service, _, _ in
      fillSetupForm(setup)
      setup.startCheck()
      await waitForSetup { service.connections.count == 1 }
      setup.back()
      #expect(setup.step == .form)
      setup.startCheck()
      service.finish(.rejectedKeys)
      await waitForSetup { service.connections.count == 2 }
      #expect(setup.report == nil)
      service.finish(.passing())
      await waitForSetup { setup.report != nil }
      #expect(setup.report == .passing())
    }
  }

  @Test("Nothing is written before Add; a failed check can be added anyway; the keys go from memory")
  func add() async throws {
    try await withSetup { setup, service, keychain, database in
      var added: [String] = []
      setup.onAdded = { slug, _ in added.append(slug) }
      fillSetupForm(setup)
      await checked(setup, service, .rejectedKeys)
      #expect(keychain.entry(ofNewBackend: "blog-images") == nil)
      #expect(try CatalogConfiguration.backends(in: database).count == 1)

      await setup.add()
      #expect(added == ["blog-images"])
      let stored = try CatalogConfiguration.backend(slug: "blog-images", in: database)
      #expect(stored.keychainRef.hasPrefix("backend.blog-images."))
      #expect(stored.region == "auto")
      #expect(try keychain.load(for: stored.keychainRef)?.secretAccessKey == "SECRET-SENTINEL")
      #expect(setup[.accessKeyID].isEmpty && setup[.secretAccessKey].isEmpty)
    }
  }

  @Test("Keys already in the Keychain: Cancel changes nothing, Use Another Name is free in both places, Replace replaces")
  func conflict() async throws {
    try await withSetup { setup, service, keychain, database in
      let old = BackendCredentials(accessKeyID: "old", secretAccessKey: "old")
      try keychain.store(old, for: "backend.blog-images")
      service.refuseTakenNames()
      // Free in the catalog, taken in the Keychain; and the other way round.
      try keychain.store(old, for: "backend.blog-images-2")
      _ = try CatalogConfiguration.addBackend(
        slug: "blog-images-3", endpoint: "https://s3.example.com", bucket: "b", region: "auto",
        urlPrefix: "https://b.example.com", keychainReference: "backend.b", to: database)
      fillSetupForm(setup)
      await checked(setup, service, .passing())

      await setup.add()
      #expect(setup.conflictingName == "blog-images")
      setup.cancelReplacing()
      #expect(setup.step == .check)
      #expect(try keychain.load(for: "backend.blog-images") == old)

      await setup.add()
      await setup.useAnotherName(insteadOf: "blog-images")
      #expect(setup.step == .form)
      #expect(setup[.name] == "blog-images-4")
      #expect(setup.isNameExpanded)
      #expect(setup.focusRequest == .name)

      setup.edit(.name, "blog-images")
      await checked(setup, service, .passing())
      await setup.replaceKeys()
      #expect(keychain.entry(ofNewBackend: "blog-images")?.accessKeyID == "AKID-SENTINEL")
      #expect(try keychain.load(for: "backend.blog-images") == old)
      #expect(try CatalogConfiguration.backend(slug: "blog-images", in: database).bucket == "blog-images")
    }
  }

  @Test("An older version's keys under the same name do not stop a new backend")
  func noConflict() async throws {
    try await withSetup { setup, service, keychain, _ in
      let old = BackendCredentials(accessKeyID: "old", secretAccessKey: "old")
      try keychain.store(old, for: "backend.blog-images")
      fillSetupForm(setup)
      await checked(setup, service, .passing())
      await setup.add()
      #expect(setup.conflictingName == nil)
      #expect(try keychain.load(for: "backend.blog-images") == old)
      #expect(keychain.entry(ofNewBackend: "blog-images")?.accessKeyID == "AKID-SENTINEL")
    }
  }

  @Test("A failed save stays on the check with its error, which never repeats a key")
  func failedSave() async throws {
    struct Leaky: LocalizedError { var errorDescription: String? { "refused SECRET-SENTINEL" } }
    try await withSetup { setup, service, keychain, database in
      keychain.refuse(with: Leaky())
      fillSetupForm(setup)
      await checked(setup, service, .passing())
      await setup.add()
      #expect(setup.step == .check)
      #expect(setup.saveError == "The backend could not be added.")
      let backends = try CatalogConfiguration.backends(in: database)
      #expect(backends.count == 1)
    }
  }

  @Test("Leaving stops the check and clears the secret, and only that")
  func leave() async throws {
    try await withSetup { setup, service, _, _ in
      fillSetupForm(setup)
      setup.startCheck()
      await waitForSetup { service.connections.count == 1 }
      setup.leave()
      service.finish(.passing())
      #expect(setup.step == .form)
      #expect(setup.check == nil)
      #expect(setup[.secretAccessKey].isEmpty)
      #expect(setup[.accessKeyID] == "AKID-SENTINEL")
      #expect(setup[.bucket] == "blog-images")
    }
  }

  @Test("PicGo fills the connection, picks the provider by host, and never brings keys")
  func picGo() async throws {
    try await withSetup { setup, _, _, _ in
      setup.edit(.secretAccessKey, "left over")
      setup.fill(from: try picGoConfig(endpoint: "https://abc.r2.cloudflarestorage.com"))
      #expect(setup.provider == .r2)
      #expect(setup.isFromPicGo)
      #expect(setup[.name] == "blog-images")
      #expect(setup[.secretAccessKey].isEmpty)
      #expect(!setup.canCheck)
      setup.fill(from: try picGoConfig(endpoint: "https://s3.example.com"))
      #expect(setup.provider == .otherS3)
      #expect(setup[.region].isEmpty)
    }
  }
}

func picGoConfig(endpoint: String) throws -> PicGoS3Config {
  try PicGoS3Config(
    data: Data(
      """
      {"picBed":{"aws-s3":{"endpoint":"\(endpoint)","bucketName":"blog-images",
      "urlPrefix":"https://img.example.com","accessKeyID":"PICGO","secretAccessKey":"PICGO"}}}
      """.utf8))
}
