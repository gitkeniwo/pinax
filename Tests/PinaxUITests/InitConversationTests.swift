import CatalogCore
import Foundation
import GRDB
import Testing

@testable import pinax

/// Answers from a script, and keeps what was said. Nothing here is a TTY.
private final class ScriptedTerminal: InitTerminal, @unchecked Sendable {
  var answers: [String]
  var prompts: [String] = []
  var said: [String] = []
  init(_ answers: [String]) { self.answers = answers }

  func ask(_ prompt: String) -> String? {
    prompts.append(prompt)
    return answers.isEmpty ? nil : answers.removeFirst()
  }
  func askSecret(_ prompt: String) -> String? { ask(prompt) }
  func say(_ line: String) { said.append(line) }
  var output: String { said.joined(separator: "\n") }
}

private final class FakeKeychain: CredentialStorage, @unchecked Sendable {
  var entries: [String: BackendCredentials] = [:]
  func contains(_ reference: String) throws -> Bool { entries[reference] != nil }
  func load(for reference: String) throws -> BackendCredentials? { entries[reference] }
  func store(_ credentials: BackendCredentials, for reference: String) throws {
    entries[reference] = credentials
  }
  func delete(for reference: String) throws { entries[reference] = nil }
}

private func passing(images: Bool? = false) -> BackendCheckReport {
  BackendCheckReport(
    results: BackendCheckItem.allCases.map {
      BackendCheckResult(item: $0, outcome: .passed(detail: "ok"))
    }, bucketHasImages: images)
}

private func failing() -> BackendCheckReport {
  var results = BackendCheckItem.allCases.map {
    BackendCheckResult(item: $0, outcome: .passed(detail: "ok"))
  }
  results[1] = BackendCheckResult(
    item: .credentials, outcome: .failed(reason: "The access key was refused.", fix: "Check it."))
  return BackendCheckReport(results: results, bucketHasImages: nil)
}

@Suite struct InitConversationTests {
  private func withDatabase(_ body: (CatalogDatabasePool) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-init-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(database)
    try await body(database)
  }

  private func conversation(
    _ terminal: ScriptedTerminal, keychain: FakeKeychain = FakeKeychain(),
    reports: [BackendCheckReport] = [passing()],
    picGo: URL? = nil, environment: [String: String] = [:]
  ) -> InitConversation {
    let box = ReportBox(reports: reports)
    return InitConversation(
      terminal: terminal, keychain: keychain,
      check: { _, _ in box.next() }, picGoSettings: picGo, environment: environment)
  }

  private final class ReportBox: @unchecked Sendable {
    var reports: [BackendCheckReport]
    init(reports: [BackendCheckReport]) { self.reports = reports }
    func next() -> BackendCheckReport { reports.count > 1 ? reports.removeFirst() : reports[0] }
  }

  /// y, R2, endpoint, bucket, public URL, key, secret, name
  private let connectAnswers = [
    "y", "1", "https://acct.r2.cloudflarestorage.com/images", "", "https://img.example.com/",
    "AKIA1", "s3cret", "",
  ]

  @Test("A new catalog gets a backend after the check and a yes")
  func connects() async throws {
    try await withDatabase { database in
      let keychain = FakeKeychain()
      let terminal = ScriptedTerminal(connectAnswers + ["s", "n"])
      let outcome = try await conversation(terminal, keychain: keychain)
        .run(database: database, created: true)
      #expect(outcome == .finished)
      let backend = try #require(CatalogConfiguration.backends(in: database).first)
      #expect(backend.slug == "images")
      #expect(backend.endpoint == "https://acct.r2.cloudflarestorage.com")
      #expect(backend.bucket == "images")
      #expect(backend.region == "auto")
      #expect(backend.urlPrefix == "https://img.example.com")
      #expect(keychain.entries["backend.images"]?.secretAccessKey == "s3cret")
      #expect(terminal.output.contains("PASS\tendpoint\tok"))
      #expect(terminal.output.contains("pinax upload --backend images PATH"))
      #expect(!terminal.output.contains("s3cret"))
    }
  }

  @Test("Declining at the first question changes nothing")
  func skips() async throws {
    try await withDatabase { database in
      let terminal = ScriptedTerminal([""])
      let outcome = try await conversation(terminal).run(database: database, created: true)
      #expect(outcome == .finished)
      #expect(try CatalogConfiguration.backends(in: database).isEmpty)
      #expect(terminal.output.contains("pinax backend add"))
    }
  }

  @Test("An invalid answer re-asks only that question")
  func reasks() async throws {
    try await withDatabase { database in
      var answers = connectAnswers
      answers.insert("not a url", at: 2)
      let terminal = ScriptedTerminal(answers + ["s", "n"])
      _ = try await conversation(terminal).run(database: database, created: true)
      let endpointPrompts = terminal.prompts.filter { $0.hasPrefix("Endpoint") }
      #expect(endpointPrompts.count == 2)
      #expect(terminal.prompts.filter { $0.hasPrefix("Where is the bucket") }.count == 1)
      #expect(try CatalogConfiguration.backends(in: database).count == 1)
    }
  }

  @Test("A failed check can be edited, then saved anyway")
  func failedCheck() async throws {
    try await withDatabase { database in
      let keychain = FakeKeychain()
      // edit: everything again with the old values as defaults; new secret
      let again = ["1", "", "", "", "", "", ""]
      let terminal = ScriptedTerminal(connectAnswers + ["e"] + again + ["s", "n"])
      let outcome = try await conversation(
        terminal, keychain: keychain, reports: [failing(), failing()]
      ).run(database: database, created: true)
      #expect(outcome == .finished)
      #expect(terminal.output.contains("FAIL\tcredentials"))
      #expect(try CatalogConfiguration.backends(in: database).count == 1)
      #expect(keychain.entries["backend.images"]?.accessKeyID == "AKIA1")
    }
  }

  @Test("Cancelling after a check saves nothing")
  func cancels() async throws {
    try await withDatabase { database in
      let keychain = FakeKeychain()
      let terminal = ScriptedTerminal(connectAnswers + ["c"])
      let outcome = try await conversation(terminal, keychain: keychain, reports: [failing()])
        .run(database: database, created: true)
      #expect(outcome == .finished)
      #expect(try CatalogConfiguration.backends(in: database).isEmpty)
      #expect(keychain.entries.isEmpty)
    }
  }

  @Test("Input ending mid-question saves nothing")
  func inputEnds() async throws {
    try await withDatabase { database in
      let keychain = FakeKeychain()
      let terminal = ScriptedTerminal(Array(connectAnswers.prefix(6)))
      let outcome = try await conversation(terminal, keychain: keychain)
        .run(database: database, created: true)
      #expect(outcome == .inputEnded)
      #expect(try CatalogConfiguration.backends(in: database).isEmpty)
      #expect(keychain.entries.isEmpty)
    }
  }

  @Test("An existing Keychain item: another name keeps it, replace overwrites it")
  func existingKeychainItem() async throws {
    try await withDatabase { database in
      let other = BackendCredentials(accessKeyID: "theirs", secretAccessKey: "theirs")
      let keychain = FakeKeychain()
      keychain.entries["backend.images"] = other
      let terminal = ScriptedTerminal(connectAnswers + ["s", "", "photos", "n"])
      _ = try await conversation(terminal, keychain: keychain)
        .run(database: database, created: true)
      #expect(keychain.entries["backend.images"] == other)
      #expect(keychain.entries["backend.photos"]?.accessKeyID == "AKIA1")
      #expect(try CatalogConfiguration.backends(in: database).map(\.slug) == ["photos"])
    }
    try await withDatabase { database in
      let other = BackendCredentials(accessKeyID: "theirs", secretAccessKey: "theirs")
      let keychain = FakeKeychain()
      keychain.entries["backend.images"] = other
      let terminal = ScriptedTerminal(connectAnswers + ["s", "r", "n"])
      _ = try await conversation(terminal, keychain: keychain)
        .run(database: database, created: true)
      #expect(keychain.entries["backend.images"]?.accessKeyID == "AKIA1")
    }
    try await withDatabase { database in
      let other = BackendCredentials(accessKeyID: "theirs", secretAccessKey: "theirs")
      let keychain = FakeKeychain()
      keychain.entries["backend.images"] = other
      let terminal = ScriptedTerminal(connectAnswers + ["s", "c"])
      _ = try await conversation(terminal, keychain: keychain)
        .run(database: database, created: true)
      #expect(keychain.entries["backend.images"] == other)
      #expect(try CatalogConfiguration.backends(in: database).isEmpty)
    }
  }

  @Test("A first project can be created after the backend")
  func firstProject() async throws {
    try await withDatabase { database in
      let terminal = ScriptedTerminal(connectAnswers + ["s", "y", "My Blog", "", ""])
      _ = try await conversation(terminal).run(database: database, created: true)
      let project = try #require(CatalogConfiguration.projects(in: database).first)
      #expect(project.slug == "my-blog")
      #expect(project.keyPrefix == "my-blog")
      #expect(terminal.output.contains("pinax upload --project my-blog PATH"))
    }
  }

  @Test("An existing catalog with a backend is only reported on")
  func existingCatalog() async throws {
    try await withDatabase { database in
      _ = try CatalogConfiguration.addBackend(
        slug: "r2", endpoint: "https://s3.example.com", bucket: "b", region: "auto",
        urlPrefix: "https://img.example.com", keychainReference: "", to: database)
      let terminal = ScriptedTerminal([])
      let outcome = try await conversation(terminal).run(database: database, created: false)
      #expect(outcome == .finished)
      #expect(terminal.prompts.isEmpty)
      #expect(terminal.output.contains("1 backend, 0 projects"))
      #expect(terminal.output.contains("pinax backend set-credentials --slug r2"))
      #expect(terminal.output.contains("pinax project add"))
    }
  }

  @Test("An existing catalog without a backend offers the same questions")
  func existingEmptyCatalog() async throws {
    try await withDatabase { database in
      let terminal = ScriptedTerminal(connectAnswers + ["s", "n"])
      _ = try await conversation(terminal).run(database: database, created: false)
      #expect(terminal.output.contains("already exists"))
      #expect(try CatalogConfiguration.backends(in: database).count == 1)
    }
  }

  @Test("PicGo settings fill the answers when accepted")
  func picGo() async throws {
    try await withDatabase { database in
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("picgo-\(UUID().uuidString).json")
      defer { try? FileManager.default.removeItem(at: file) }
      let json = """
        {"picBed":{"aws-s3":{"endpoint":"https://s3.example.com","bucketName":"pics",\
        "urlPrefix":"https://p.example.com","region":"eu-west-1"}}}
        """
      try json.write(to: file, atomically: true, encoding: .utf8)
      // PicGo yes, connect yes; then Enter through the prefilled questions.
      let terminal = ScriptedTerminal(
        ["y", "y", "2", "", "", "", "", "AKIA2", "sec", "", "s", "n"])
      _ = try await conversation(terminal, picGo: file).run(database: database, created: true)
      let backend = try #require(CatalogConfiguration.backends(in: database).first)
      #expect(backend.bucket == "pics")
      #expect(backend.region == "eu-west-1")
      #expect(backend.slug == "pics")
    }
  }

  @Test("Other S3 has no default region")
  func otherS3Region() async throws {
    try await withDatabase { database in
      let terminal = ScriptedTerminal([
        "y", "2", "https://s3.example.com", "images", "https://img.example.com", "", "eu-west-1",
        "AKIA1", "s3cret", "", "s", "n",
      ])
      _ = try await conversation(terminal, reports: [passing(images: true)])
        .run(database: database, created: true)
      #expect(try CatalogConfiguration.backends(in: database).first?.region == "eu-west-1")
      #expect(terminal.prompts.filter { $0 == "Region: " }.count == 2)
      #expect(terminal.output.contains("pinax import bucket --backend images --dry-run"))
    }
  }

  @Test("PINAX_S3_ENDPOINT skips the questions")
  func environmentSkips() async throws {
    try await withDatabase { database in
      let terminal = ScriptedTerminal([])
      _ = try await conversation(terminal, environment: ["PINAX_S3_ENDPOINT": "https://x.example.com"])
        .run(database: database, created: true)
      #expect(terminal.prompts.isEmpty)
    }
  }
}
