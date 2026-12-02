import ArgumentParser
import CatalogCore
import Foundation

struct Initialize: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "init",
    abstract: "Create and migrate the Pinax catalog database."
  )

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    try migrateDatabase(action: "init", at: DBLocation.resolve(), createIfNeeded: true, format: format)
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
