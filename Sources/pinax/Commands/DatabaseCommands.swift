import ArgumentParser
import CatalogCore

struct Initialize: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "init",
    abstract: "Create and migrate the Pinax catalog database."
  )

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    try migrateDatabase(action: "init", format: format)
  }
}

struct Migrate: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Apply pending catalog database migrations."
  )

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    try migrateDatabase(action: "migrate", format: format)
  }
}

private func migrateDatabase(action: String, format: OutputFormat) throws {
  let databaseURL = try DBLocation.resolve()
  let database = try Database.open(
    at: databaseURL,
    onLocationWarning: writeDatabaseLocationWarning
  )
  try Database.migrate(database)
  if format == .json {
    print(try encodedJSON(DatabaseDocument(action: action, path: databaseURL.path)))
    return
  }
  print(databaseURL.path)
}
