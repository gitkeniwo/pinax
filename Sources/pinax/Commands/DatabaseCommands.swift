import ArgumentParser
import CatalogCore
import Foundation

struct Initialize: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "init",
    abstract: "Create the Pinax catalog database, and on a terminal connect a bucket.",
    discussion: """
      The catalog's path is printed on stdout. When stdin and stderr are terminals, \
      the output is a table and --no-input is absent, init then asks about a bucket \
      on stderr. Otherwise it only creates the catalog and never waits for input.
      """
  )

  @Option(name: .long)
  var format: OutputFormat = .table
  @Flag(name: .long, help: "Never ask questions, even on a terminal.")
  var noInput = false

  mutating func run() async throws {
    let url = try DBLocation.resolve()
    let existed = try CatalogFile.state(at: url) == .catalog
    let interactive =
      format == .table && !noInput && isatty(STDIN_FILENO) == 1 && isatty(STDERR_FILENO) == 1
    try migrateDatabase(action: "init", at: url, createIfNeeded: true, format: format)
    guard interactive else { return }
    let conversation = InitConversation(
      terminal: ConsoleTerminal(),
      keychain: CredentialStore(),
      check: { connection, credentials in
        try await BackendConnectionCheck().run(connection, credentials: credentials)
      },
      picGoSettings: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".picgo/config.json"),
      environment: ProcessInfo.processInfo.environment)
    let database = try openCatalogDatabase()
    let outcome = try await conversation.run(database: database, created: !existed)
    if outcome == .inputEnded { throw ExitCode(130) }
  }
}

struct Migrate: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Apply pending catalog database migrations."
  )

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    try migrateDatabase(
      action: "migrate", at: DBLocation.locate(), createIfNeeded: false, format: format)
  }
}

private func migrateDatabase(
  action: String, at databaseURL: URL, createIfNeeded: Bool, format: OutputFormat
) throws {
  let database = try Database.open(
    at: databaseURL,
    createIfNeeded: createIfNeeded,
    onLocationWarning: writeDatabaseLocationWarning
  )
  try Database.migrate(database)
  if format == .json {
    print(try encodedJSON(DatabaseDocument(action: action, path: databaseURL.path)))
    return
  }
  print(databaseURL.path)
}
