import AppKit
import CatalogCore
import GRDB
import SwiftUI
@testable import PinaxUI
import Testing

@MainActor
@Suite struct BackendsTests {
  @Test("Backend details show the Keychain reference and configured state, never the secret")
  func referenceWithoutSecret() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MemoryKeychain()
    let sentinel = "SENTINEL-BACKEND-SECRET"
    try keychain.store(
      BackendCredentials(accessKeyID: "sentinel-access-key", secretAccessKey: sentinel),
      for: "backend.r2")
    defer { try? keychain.delete(for: "backend.r2") }

    let model = BackendsModel(
      reader: CatalogBackendsReader(database: database, keychain: keychain))
    await model.load()

    let details = try #require(model.details)
    #expect(details.keychainReference == "backend.r2")
    #expect(details.credentialsConfigured)
    #expect(String(describing: details).contains(sentinel) == false)
    #expect(String(describing: model).contains(sentinel) == false)

    let host = NSHostingView(
      rootView: BackendsSettingsContent(model: model).environment(\.settingsDefaults, islandTestDefaults()))
    host.frame = NSRect(x: 0, y: 0, width: 480, height: 470)
    host.layoutSubtreeIfNeeded()
    let text = renderedText(in: host)
    #expect(text.contains("Stored in Keychain: backend.r2"))
    #expect(BackendsSettingsContent.credentialsStatus(details) == ("Credentials OK", .pass))
    let chips = collectViews(BackendsSettingsContent(model: model).body, as: SettingsCodeChip.self)
    #expect(Set(chips.map(\.code)) == ["pinax backend set-credentials --slug r2"])
    #expect(text.contains(sentinel) == false)
  }

  @Test("The file switch moves the keys both ways, and the pane says where they are")
  func credentialFileSwitch() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = Keychain(service: "tech.gitkeniwo.pinax.tests.\(UUID().uuidString)")
    defer { try? keychain.delete(for: "backend.r2") }
    let store = CredentialStore(keychain: keychain, directory: directory)
    let credentials = BackendCredentials(accessKeyID: "id", secretAccessKey: "secret")
    try store.store(credentials, for: "backend.r2")
    let model = BackendsModel(
      reader: CatalogBackendsReader(database: database, keychain: store), credentialSwitcher: store)
    await model.load()
    #expect(model.canMoveCredentials)
    #expect(
      !collectViews(
        BackendsSettingsContent(model: model).body, as: BackendCredentialStorageSection.self
      ).isEmpty)

    await model.setCredentialsInFile(true)
    #expect(model.credentialLocation == .file)
    #expect(model.credentialMoveError == nil)
    #expect(model.details?.credentialsConfigured == true)
    #expect(try !keychain.contains("backend.r2"))
    let host = NSHostingView(
      rootView: BackendsSettingsContent(model: model).environment(\.settingsDefaults, islandTestDefaults()))
    host.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
    host.layoutSubtreeIfNeeded()
    #expect(renderedText(in: host).contains("Stored in file: backend.r2"))

    await model.setCredentialsInFile(false)
    #expect(model.credentialLocation == .keychain)
    #expect(try keychain.load(for: "backend.r2") == credentials)
  }

  @Test("Entering credentials does not write before explicit submission")
  func credentialsDoNotWriteBeforeSubmission() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MemoryKeychain()
    defer { try? keychain.delete(for: "backend.r2") }
    let store = CatalogBackendsReader(database: database, keychain: keychain)
    let model = BackendsModel(reader: store)
    await model.load()

    model.beginCredentialsEntry()
    model.updateCredentialAccessKeyID("pending-access-key")
    model.updateCredentialSecretAccessKey("SENTINEL-PENDING-SECRET")

    #expect(try keychain.load(for: "backend.r2") == nil)
    #expect(model.details?.credentialsConfigured == false)
    #expect(model.isCredentialsFormPresented)
  }

  @Test("Credential submission stores in Keychain, clears fields, re-reads details, and never publishes the secret")
  func credentialsCommitClearsAndDoesNotLeak() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MemoryKeychain()
    defer { try? keychain.delete(for: "backend.r2") }
    let store = CatalogBackendsReader(database: database, keychain: keychain)
    let model = BackendsModel(reader: store)
    let sentinel = "SENTINEL-SUBMITTED-BACKEND-SECRET"
    await model.load()

    model.beginCredentialsEntry()
    model.updateCredentialAccessKeyID("submitted-access-key")
    model.updateCredentialSecretAccessKey(sentinel)
    await model.submitCredentials()

    // The old entry may be another library's, so the keys go to a new one.
    let saved = try #require(model.details?.keychainReference)
    #expect(saved.hasPrefix("backend.r2."))
    #expect(try !keychain.contains("backend.r2"))
    #expect(model.operationMessage?.contains("under a new name") == true)
    let loadedCredentials = try keychain.load(for: saved)
    let stored = try #require(loadedCredentials)
    #expect(stored.accessKeyID == "submitted-access-key")
    #expect(stored.secretAccessKey == sentinel)
    #expect(model.credentialAccessKeyID.isEmpty)
    #expect(model.credentialSecretAccessKey.isEmpty)
    #expect(!model.isCredentialsFormPresented)
    #expect(model.details?.credentialsConfigured == true)
    #expect(model.credentialsSaveError == nil)
    let publishedText = [
      model.loadError, model.operationMessage, model.reindexError,
      model.picGoImportError, model.credentialsSaveError,
    ].compactMap { $0 }.joined(separator: "\n")
    #expect(publishedText.contains(sentinel) == false)
    #expect(String(describing: model.details).contains(sentinel) == false)
    #expect(String(describing: model).contains(sentinel) == false)

    let host = NSHostingView(
      rootView: BackendsSettingsContent(model: model).environment(\.settingsDefaults, islandTestDefaults()))
    host.frame = NSRect(x: 0, y: 0, width: 480, height: 470)
    host.layoutSubtreeIfNeeded()
    let text = renderedText(in: host)
    #expect(BackendsSettingsContent.credentialsStatus(try #require(model.details)) == ("Credentials OK", .pass))
    #expect(text.contains(sentinel) == false)

    let leakProbe = BackendsModel(
      reader: store,
      credentialsWriter: AlwaysFailingCredentialsWriter(secret: sentinel))
    await leakProbe.load()
    leakProbe.beginCredentialsEntry()
    leakProbe.updateCredentialAccessKeyID("replacement-access-key")
    leakProbe.updateCredentialSecretAccessKey(sentinel)
    await leakProbe.submitCredentials()
    #expect(leakProbe.credentialsSaveError?.contains(sentinel) == false)
  }

  @Test("Credential-store failures never expose submitted secrets")
  func credentialFailureDoesNotLeak() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MemoryKeychain()
    defer { try? keychain.delete(for: "backend.r2") }
    let sentinel = "SENTINEL-FAILING-BACKEND-SECRET"
    let reader = CatalogBackendsReader(database: database, keychain: keychain)
    let model = BackendsModel(
      reader: reader,
      credentialsWriter: AlwaysFailingCredentialsWriter(secret: sentinel))
    await model.load()

    model.beginCredentialsEntry()
    model.updateCredentialAccessKeyID("failing-access-key")
    model.updateCredentialSecretAccessKey(sentinel)
    await model.submitCredentials()

    let error = try #require(model.credentialsSaveError)
    #expect(error.contains(sentinel) == false)
    #expect(try keychain.load(for: "backend.r2") == nil)
    #expect(model.credentialAccessKeyID.isEmpty)
    #expect(model.credentialSecretAccessKey.isEmpty)
    #expect(String(describing: model).contains(sentinel) == false)

    let host = NSHostingView(
      rootView: BackendsSettingsContent(model: model).environment(\.settingsDefaults, islandTestDefaults()))
    host.frame = NSRect(x: 0, y: 0, width: 480, height: 470)
    host.layoutSubtreeIfNeeded()
    #expect(renderedText(in: host).contains(sentinel) == false)
  }

  @Test("The credential form uses TextField for Access key ID and SecureField only for Secret access key")
  func credentialFormUsesPlainAccessKeyAndSecureSecret() throws {
    let repository = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let source = try String(
      contentsOf: repository.appendingPathComponent(
        "Sources/PinaxUI/Settings/BackendsSettingsPane.swift"),
      encoding: .utf8)
    let start = try #require(source.range(of: "private struct BackendCredentialsControls"))
    let end = try #require(
      source.range(
        of: "struct BackendPicGoImportControls",
        range: start.upperBound..<source.endIndex))
    let formSource = source[start.lowerBound..<end.lowerBound]

    #expect(formSource.components(separatedBy: "TextField(").count - 1 == 1)
    #expect(formSource.contains("TextField(\"Access key ID\""))
    #expect(formSource.components(separatedBy: "SecureField(").count - 1 == 1)
    #expect(formSource.contains("SecureField(\"Secret access key\""))
    #expect(formSource.contains("Toggle(") == false)
    #expect(formSource.contains("\"Replace…\""))
    #expect(formSource.contains("\"Set…\""))
  }

  @Test("URL-prefix cancellation writes nothing, changes retire once, and no-op changes retire nothing")
  func prefixHistorySemantics() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CatalogBackendsReader(
      database: database, keychain: MemoryKeychain())
    let model = BackendsModel(reader: store)
    await model.load()
    let before = try tableDump(database)

    model.requestURLPrefixChange("https://new.example.com/images/")
    model.cancelURLPrefixChange()
    #expect(try tableDump(database) == before)
    #expect(try prefixHistoryCount(database) == 0)

    model.requestURLPrefixChange("https://new.example.com/images/")
    await model.confirmURLPrefixChange()
    #expect(model.details?.urlPrefix == "https://new.example.com/images")
    #expect(try prefixHistoryCount(database) == 1)
    #expect(model.operationMessage?.contains("old prefix was retired") == true)

    model.requestURLPrefixChange("https://new.example.com/images///")
    await model.confirmURLPrefixChange()
    #expect(try prefixHistoryCount(database) == 1)
    #expect(model.operationMessage?.contains("unchanged") == true)
    #expect(model.operationMessage?.contains("no prefix was retired") == true)
  }

  @Test("Backend delete surfaces blockers for in-use backend and removes unused backend plus test Keychain entry")
  func backendDeleteFlow() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MemoryKeychain()
    try keychain.store(
      BackendCredentials(accessKeyID: "k", secretAccessKey: "s"), for: "backend.spare")
    defer { try? keychain.delete(for: "backend.spare") }

    _ = try CatalogConfiguration.addBackend(
      slug: "spare",
      endpoint: "https://spare.example.com",
      bucket: "spare-bucket",
      region: "eu-west-1",
      urlPrefix: "https://spare.example.invalid",
      keychainReference: "backend.spare",
      to: database
    )

    let model = BackendsModel(reader: CatalogBackendsReader(database: database, keychain: keychain))
    var backendsChangedCount = 0
    model.onBackendsChanged = { backendsChangedCount += 1 }
    await model.load()

    // `r2` is referenced by `blog` and `notes` -> blocked with clear error
    await model.requestDeletion(slug: "r2")
    #expect(model.pendingDeletion == nil)
    #expect(model.deletionError?.contains("in use") == true)
    #expect(model.deletionError?.contains("blog") == true)
    model.dismissDeletionError()
    #expect(model.deletionError == nil)

    // `spare` is unused -> preview confirms, deletion removes DB row & test Keychain item
    await model.select("spare")
    await model.requestDeletion(slug: "spare")
    let summary = try #require(model.pendingDeletion)
    #expect(summary.slug == "spare")
    model.cancelDeletion()
    #expect(model.pendingDeletion == nil)
    #expect(try keychain.load(for: "backend.spare") != nil)

    await model.requestDeletion(slug: "spare")
    await model.confirmDeletion(try #require(model.pendingDeletion))
    #expect(model.rows?.map(\.slug) == ["r2"])
    #expect(model.selectedSlug == "r2")
    #expect(backendsChangedCount == 1)
    // Another library may use an old-format entry.
    #expect(summary.credentialsMayBeShared)
    #expect(BackendsSettingsContent.deletionMessage(summary).contains("are kept"))
    #expect(try keychain.load(for: "backend.spare") != nil)

    let own = try CatalogConfiguration.addBackend(
      slug: "own",
      connection: BackendConnection(
        endpoint: "https://own.example.com", bucket: "own", urlPrefix: "https://own.example.invalid"),
      credentials: BackendCredentials(accessKeyID: "k", secretAccessKey: "s"), keychain: keychain,
      to: database)
    await model.load()
    await model.requestDeletion(slug: "own")
    let ownSummary = try #require(model.pendingDeletion)
    #expect(BackendsSettingsContent.deletionMessage(ownSummary).contains("will also be removed"))
    await model.confirmDeletion(ownSummary)
    #expect(try !keychain.contains(own.keychainRef))
  }

  @Test("Edit connection updates endpoint/region, validates URL, and confirms bucket change when assets exist")
  func backendConnectionEditFlow() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z")
    let keychain = MemoryKeychain()
    let model = BackendsModel(reader: CatalogBackendsReader(database: database, keychain: keychain))
    var backendsChangedCount = 0
    model.onBackendsChanged = { backendsChangedCount += 1 }
    await model.load()

    // Invalid endpoint shows connectionError and keeps draft open
    model.beginConnectionEdit()
    model.updateConnectionDraft { $0.endpoint = "ftp://invalid" }
    await model.submitConnectionEdit()
    #expect(model.connectionDraft != nil)
    #expect(model.connectionError?.contains("http:// or https://") == true)
    model.cancelConnectionEdit()
    #expect(model.connectionDraft == nil)

    // Bucket change with existing assets triggers confirmation; cancel leaves unchanged
    model.beginConnectionEdit()
    model.updateConnectionDraft {
      $0.endpoint = "https://updated.example.com///"
      $0.bucket = "new-images"
      $0.region = "us-east-1"
    }
    await model.submitConnectionEdit()
    let confirmation = try #require(model.pendingBucketConfirmation)
    #expect(confirmation.assetCount == 1)
    model.cancelBucketConfirmation()
    #expect(model.pendingBucketConfirmation == nil)
    #expect(try CatalogConfiguration.backend(slug: "r2", in: database).bucket == "images")

    // Confirming applies endpoint, bucket, region and keeps url_prefix untouched
    await model.submitConnectionEdit()
    await model.confirmBucketChange()
    #expect(model.connectionDraft == nil)
    #expect(model.connectionError == nil)
    #expect(backendsChangedCount == 1)
    let stored = try CatalogConfiguration.backend(slug: "r2", in: database)
    #expect(stored.endpoint == "https://updated.example.com")
    #expect(stored.bucket == "new-images")
    #expect(stored.region == "us-east-1")
    #expect(stored.urlPrefix == "https://img.example.com")
    #expect(model.details?.bucket == "new-images")
    #expect(model.details?.endpoint == "https://updated.example.com")
  }

  private func renderedText(in view: NSView) -> String {
    var values: [String] = []
    if let field = view as? NSTextField, !field.stringValue.isEmpty {
      values.append(field.stringValue)
    }
    if let button = view as? NSButton, !button.title.isEmpty {
      values.append(button.title)
    }
    for child in view.subviews {
      values.append(renderedText(in: child))
    }
    return values.joined(separator: "\n")
  }

  private func tableDump(_ database: DatabasePool) throws -> String {
    try database.read { db in
      let projects = try Row.fetchAll(db, sql: "SELECT * FROM project ORDER BY id")
        .map(\.description)
      let backends = try Row.fetchAll(db, sql: "SELECT * FROM backend ORDER BY id")
        .map(\.description)
      let history = try Row.fetchAll(
        db, sql: "SELECT * FROM backend_prefix_history ORDER BY id"
      ).map(\.description)
      let projectDump = "projects:\n" + projects.joined(separator: "\n")
      let backendDump = "backends:\n" + backends.joined(separator: "\n")
      let historyDump = "history:\n" + history.joined(separator: "\n")
      return [projectDump, backendDump, historyDump].joined(separator: "\n")
    }
  }

  private func prefixHistoryCount(_ database: DatabasePool) throws -> Int {
    try database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM backend_prefix_history") ?? 0
    }
  }
}

private struct AlwaysFailingCredentialsWriter: BackendCredentialsWriting {
  let secret: String

  func storeCredentials(
    _ credentials: BackendCredentials, forBackend slug: String
  ) async throws {
    throw CredentialStoreFailure(secret: secret)
  }
}

private struct CredentialStoreFailure: LocalizedError, CustomStringConvertible {
  let secret: String

  var errorDescription: String? { "Store failed for \(secret)" }
  var description: String { "CredentialStoreFailure(secret: \(secret))" }
}
