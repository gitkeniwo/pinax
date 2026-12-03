import CatalogCore
import Foundation

/// What the conversation talks through, so a test can answer for a person.
protocol InitTerminal {
  /// One line of input, or nil at the end of input.
  func ask(_ prompt: String) -> String?
  /// Like `ask`, but nothing is shown while it is typed.
  func askSecret(_ prompt: String) -> String?
  func say(_ line: String)
}

/// How the conversation ended.
enum InitOutcome: Equatable {
  /// Everything asked was answered, or declined on purpose.
  case finished
  /// The input ended in the middle of a question.
  case inputEnded
}

/// The questions `pinax init` asks on a terminal. Nothing is saved before the
/// connection check ran and the answer to "save" is yes; the catalog itself
/// was created before this starts and stays whatever is answered.
struct InitConversation {
  let terminal: any InitTerminal
  let keychain: any CredentialStorage
  let check: (BackendConnection, BackendCredentials) async throws -> BackendCheckReport
  /// PicGo's settings file, if there is one on this Mac.
  var picGoSettings: URL?
  var environment: [String: String] = [:]

  private struct Stopped: Error {}

  private struct Draft {
    var isR2 = true
    var endpoint = ""
    var bucket = ""
    var urlPrefix = ""
    var region = "auto"
    var accessKeyID = ""
    var secret = ""
    var slug = ""
  }

  func run(database: CatalogDatabasePool, created: Bool) async throws -> InitOutcome {
    do {
      try await start(database: database, created: created)
      return .finished
    } catch is Stopped {
      terminal.say("")
      terminal.say("Input ended. Nothing half-finished was saved.")
      return .inputEnded
    }
  }

  // MARK: Steps

  private func start(database: CatalogDatabasePool, created: Bool) async throws {
    let backends = try CatalogConfiguration.backends(in: database)
    let projects = try CatalogConfiguration.projects(in: database)
    if !created {
      terminal.say(
        "The catalog already exists: \(count(backends.count, "backend")), "
          + "\(count(projects.count, "project")).")
      for backend in backends where hasNoCredentials(backend) {
        terminal.say(
          "Backend '\(backend.slug)' has no credentials on this Mac. "
            + "Run: pinax backend set-credentials --slug \(backend.slug)")
      }
      if !backends.isEmpty, projects.isEmpty { terminal.say(Self.noProjectsMessage) }
    } else {
      terminal.say("Created the catalog.")
    }
    guard backends.isEmpty else { return }

    if environment["PINAX_S3_ENDPOINT"].map({ !$0.isEmpty }) == true {
      terminal.say("PINAX_S3_ENDPOINT is set, so no questions about a bucket.")
      return
    }
    guard try yes("Connect a bucket now?", defaultYes: false) else {
      terminal.say(CatalogConfiguration.noBackendsMessage)
      return
    }
    guard let backend = try await connectBackend(database: database) else { return }
    let created = try await firstProject(for: backend, database: database)
    terminal.say("")
    terminal.say("Upload your first image:")
    if let project = created.first {
      terminal.say("  pinax upload --project \(project.slug) PATH")
    } else {
      terminal.say("  pinax upload --backend \(backend.slug) PATH")
    }
  }

  private static let noProjectsMessage =
    "No projects yet. Add one with: pinax project add --slug SLUG --name NAME --key-prefix PREFIX"

  private func hasNoCredentials(_ backend: Backend) -> Bool {
    if backend.keychainRef.isEmpty { return true }
    return (try? keychain.contains(backend.keychainRef)) == false
  }

  /// The backend that was saved, or nil if the user chose not to.
  private func connectBackend(database: CatalogDatabasePool) async throws -> Backend? {
    var draft = Draft()
    if let picGo = try importedFromPicGo() { draft = picGo }
    while true {
      draft = try collect(from: draft, database: database)
      terminal.say("")
      terminal.say("Checking the connection. Nothing is written to the bucket.")
      let connection = try BackendConnection(
        endpoint: draft.endpoint, bucket: draft.bucket, region: draft.region,
        urlPrefix: draft.urlPrefix
      ).normalized()
      let report = try await check(
        connection,
        BackendCredentials(accessKeyID: draft.accessKeyID, secretAccessKey: draft.secret))
      for result in report.results { terminal.say(BackendCheckCommand.line(result)) }

      let failed = report.hasFailures
      terminal.say("")
      let answer = try choice(
        failed ? "Some checks failed." : "All checks passed.",
        [("s", failed ? "save anyway" : "save"), ("e", "edit answers"), ("c", "cancel")],
        defaultKey: failed ? "e" : "s")
      switch answer {
      case "e": continue
      case "c":
        terminal.say("Nothing was saved. Connect a bucket later with: pinax init")
        return nil
      default: break
      }
      guard let backend = try save(draft, connection: connection, database: database) else {
        return nil
      }
      terminal.say("Saved backend '\(backend.slug)'.")
      if report.bucketHasImages == true {
        terminal.say("The bucket already has images. To add them to the catalog, preview with:")
        terminal.say("  pinax reindex --backend \(backend.slug) --dry-run (uploaded by Pinax)")
        terminal.say("  pinax import bucket --backend \(backend.slug) --dry-run (any others)")
      }
      return backend
    }
  }

  private func importedFromPicGo() throws -> Draft? {
    guard let picGoSettings, FileManager.default.fileExists(atPath: picGoSettings.path),
      let config = try? PicGoS3Config(contentsOf: picGoSettings)
    else { return nil }
    guard try yes("Found PicGo settings for bucket '\(config.bucket)'. Use them?", defaultYes: true)
    else { return nil }
    var draft = Draft()
    draft.endpoint = config.endpoint
    draft.bucket = config.bucket
    draft.urlPrefix = config.urlPrefix
    draft.region = config.region
    draft.isR2 = config.endpoint.lowercased().contains(".r2.cloudflarestorage.com")
    return draft
  }

  private func collect(from previous: Draft, database: CatalogDatabasePool) throws -> Draft {
    var draft = previous
    terminal.say("")
    let provider = try choice(
      "Where is the bucket?", [("1", "Cloudflare R2"), ("2", "Other S3-compatible")],
      defaultKey: previous.isR2 ? "1" : "2")
    draft.isR2 = provider == "1"

    draft.endpoint = try ask(
      draft.isR2 ? "Endpoint (https://ACCOUNT.r2.cloudflarestorage.com)" : "Endpoint",
      default: previous.endpoint
    ) { try BackendValidation.endpoint($0) }
    var bucketDefault = previous.bucket
    if let pasted = BackendValidation.splitR2Address(draft.endpoint) {
      draft.endpoint = pasted.endpoint
      bucketDefault = pasted.bucket
    }
    draft.bucket = try ask("Bucket", default: bucketDefault) { try BackendValidation.bucket($0) }
    draft.urlPrefix = try ask(
      "Public URL (https://img.example.com)", default: previous.urlPrefix
    ) { try BackendValidation.urlPrefix($0) }
    if draft.isR2 {
      draft.region = "auto"
    } else {
      // "auto" is only R2's region; elsewhere it would fail the signature.
      draft.region = try ask("Region", default: previous.isR2 ? "" : previous.region) {
        try BackendValidation.region($0)
      }
    }

    draft.accessKeyID = try ask("Access key ID", default: previous.accessKeyID) {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    draft.secret = try askSecret(keeping: previous.secret)

    let existing = try CatalogConfiguration.backends(in: database).map(\.slug)
    let suggestion =
      previous.slug.isEmpty
      ? BackendValidation.suggestedSlug(forBucket: draft.bucket, existing: existing)
      : previous.slug
    draft.slug = try ask("Name for this backend", default: suggestion) {
      try Self.freeSlug($0, taken: existing)
    }
    return draft
  }

  private static func freeSlug(_ value: String, taken: [String]) throws -> String {
    let slug = try BackendValidation.slug(value)
    guard !taken.contains(slug) else {
      throw CatalogConfigurationError.backendAlreadyExists(slug)
    }
    return slug
  }

  /// Saves the backend; nil when the user gave up at the Keychain question.
  private func save(
    _ draft: Draft, connection: BackendConnection, database: CatalogDatabasePool
  ) throws -> Backend? {
    var slug = draft.slug
    var replacing = false
    let credentials = BackendCredentials(
      accessKeyID: draft.accessKeyID, secretAccessKey: draft.secret)
    while true {
      do {
        return try CatalogConfiguration.addBackend(
          slug: slug, connection: connection, credentials: credentials,
          replacingExisting: replacing, keychain: keychain, to: database)
      } catch CredentialStorageError.alreadyExists(let reference) {
        terminal.say(
          "The Keychain already has credentials for '\(reference)', possibly used by "
            + "another Pinax library.")
        switch try choice(
          "What now?",
          [("n", "use another name"), ("r", "replace them"), ("c", "cancel")], defaultKey: "n")
        {
        case "r": replacing = true
        case "n":
          let taken = try CatalogConfiguration.backends(in: database).map(\.slug)
          slug = try ask("Name for this backend", default: "") {
            try Self.freeSlug($0, taken: taken)
          }
        default:
          terminal.say("Nothing was saved. The Keychain is unchanged.")
          return nil
        }
      }
    }
  }

  private func firstProject(
    for backend: Backend, database: CatalogDatabasePool
  ) async throws -> [Project] {
    terminal.say("")
    guard try yes("Create a first project?", defaultYes: false) else {
      terminal.say(Self.noProjectsMessage)
      return []
    }
    while true {
      guard let name = try askOptional("Project name (Enter to skip)") else { return [] }
      let taken = try CatalogConfiguration.projects(in: database).map(\.slug)
      let slug = try ask(
        "Project slug",
        default: BackendValidation.suggestedSlug(forBucket: name, existing: taken)
      ) { try BackendValidation.slug($0) }
      let prefix = try ask("Key prefix in the bucket", default: slug) {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      do {
        let project = try CatalogConfiguration.addProject(
          slug: slug, name: name, keyPrefix: prefix, backendSlug: backend.slug, to: database)
        terminal.say("Created project '\(project.slug)'.")
        return [project]
      } catch {
        terminal.say(String(describing: error))
      }
    }
  }

  // MARK: Questions

  private func count(_ number: Int, _ noun: String) -> String {
    "\(number) \(noun)\(number == 1 ? "" : "s")"
  }

  /// Asks until `validate` accepts the answer; its message is shown for a
  /// refused one. Enter takes `default`, if there is one.
  private func ask(
    _ label: String, default fallback: String,
    validate: (String) throws -> String
  ) throws -> String {
    while true {
      let shown = fallback.isEmpty ? "" : " [\(fallback)]"
      guard let line = terminal.ask("\(label)\(shown): ") else { throw Stopped() }
      var answer = line.trimmingCharacters(in: .whitespacesAndNewlines)
      if answer.isEmpty { answer = fallback }
      guard !answer.isEmpty else {
        terminal.say("Please enter a value.")
        continue
      }
      do {
        let value = try validate(answer)
        guard !value.isEmpty else {
          terminal.say("Please enter a value.")
          continue
        }
        return value
      } catch {
        terminal.say(String(describing: error))
      }
    }
  }

  /// nil for an empty answer.
  private func askOptional(_ label: String) throws -> String? {
    guard let line = terminal.ask("\(label): ") else { throw Stopped() }
    let answer = line.trimmingCharacters(in: .whitespacesAndNewlines)
    return answer.isEmpty ? nil : answer
  }

  private func askSecret(keeping current: String) throws -> String {
    while true {
      let label = current.isEmpty ? "Secret access key" : "Secret access key (Enter to keep)"
      guard let line = terminal.askSecret("\(label): ") else { throw Stopped() }
      if !line.isEmpty { return line }
      if !current.isEmpty { return current }
      terminal.say("Please enter a value.")
    }
  }

  private func yes(_ question: String, defaultYes: Bool) throws -> Bool {
    while true {
      guard let line = terminal.ask("\(question) [\(defaultYes ? "Y/n" : "y/N")] ") else {
        throw Stopped()
      }
      switch line.trimmingCharacters(in: .whitespaces).lowercased() {
      case "": return defaultYes
      case "y", "yes": return true
      case "n", "no": return false
      default: terminal.say("Answer y or n.")
      }
    }
  }

  /// `options` are (key, label); Enter takes `defaultKey`.
  private func choice(
    _ question: String, _ options: [(key: String, label: String)], defaultKey: String
  ) throws -> String {
    let menu = options.map { "\($0.key) = \($0.label)" }.joined(separator: ", ")
    while true {
      guard let line = terminal.ask("\(question) \(menu) [\(defaultKey)]: ") else {
        throw Stopped()
      }
      let answer = line.trimmingCharacters(in: .whitespaces).lowercased()
      if answer.isEmpty { return defaultKey }
      if let match = options.first(where: { $0.key == answer }) { return match.key }
      terminal.say("Choose one of: \(options.map(\.key).joined(separator: ", ")).")
    }
  }
}

/// The real terminal: prompts and messages go to stderr, so stdout keeps
/// only the catalog's path.
struct ConsoleTerminal: InitTerminal {
  func ask(_ prompt: String) -> String? {
    FileHandle.standardError.write(Data(prompt.utf8))
    return readLine()
  }

  func askSecret(_ prompt: String) -> String? {
    try? readSecret(prompt: prompt)
  }

  func say(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
  }
}
