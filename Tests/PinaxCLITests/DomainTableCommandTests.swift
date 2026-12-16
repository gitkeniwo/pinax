import CatalogCore
import Foundation
import GRDB
import Testing

/// A catalog a newer version of Pinax migrated, as the CLI and the app meet
/// it. The same suite name as the core's, so one filter runs both.
@Suite(.timeLimit(.minutes(2))) struct DomainTableTests {
  @Test("The CLI refuses a newer catalog with the safeguard status; the app does not open it")
  func newerCatalog() throws {
    let (database, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try database.write {
      try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99_later')")
    }
    let message =
      "This catalog was created by a newer version of Pinax (v99_later). Update Pinax to use it."

    for arguments in [
      ["backend", "set-prefix", "r2", "https://next.invalid"],
      ["backend", "old-domain", "add", "r2", "https://more.invalid"],
      ["backend", "ls"], ["migrate"], ["doctor"],
    ] {
      let result = try CLIProcess.run(arguments, in: directory)
      #expect(result.status == 77, "\(arguments): \(result.stderr)")
      #expect(result.stderr == "Error: \(message)\n", "\(arguments)")
      #expect(result.stdout.isEmpty, "\(arguments)")
    }
    #expect(
      try CatalogConfiguration.rewriteMap(backendSlug: "r2", in: database)
        == RewriteMap(current: "https://img.example.com", retired: ["https://old.example.com"]))

    do {
      let opened = try Database.open(
        at: directory.appendingPathComponent("catalog.sqlite"), createIfNeeded: false)
      try Database.migrate(opened)
      Issue.record("the app opened a newer catalog")
    } catch {
      #expect(error is NewerCatalogError)
      #expect(error.localizedDescription == message)
    }
  }
}
