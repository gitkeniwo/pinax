import CatalogCore
import Foundation
import Testing

/// `ls --project` run as the built binary: the project's members and what
/// its latest scan references, or the members only.
@Suite(.timeLimit(.minutes(2))) struct ProjectScopeCommandTests {
  private func keys(_ arguments: [String], in directory: URL) throws -> [String] {
    let result = try CLIProcess.run(["ls"] + arguments + ["--format", "url"], in: directory)
    #expect(result.status == 0, "\(result.stderr)")
    return result.stdout.split(separator: "\n").map {
      String($0).replacingOccurrences(of: "https://img.example.com/", with: "")
    }.sorted()
  }

  @Test("ls --project lists referenced images too; --members-only leaves them out")
  func membersOnly() throws {
    let (database, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let members = try keys(["--project", "notes"], in: directory)
    #expect(members.count == 1)
    _ = try CatalogUsage.sync(
      UsageDocument(
        project: "notes",
        refs: [
          UsageReference(
            rawURL: "https://img.example.com/blog/asset-0.png", sourceReference: "n.md#L1")
        ]),
      project: "notes", in: database)

    #expect(
      try keys(["--project", "notes"], in: directory)
        == (members + ["blog/asset-0.png"]).sorted())
    #expect(try keys(["--project", "notes", "--members-only"], in: directory) == members)

    let alone = try CLIProcess.run(["ls", "--members-only"], in: directory)
    #expect(alone.status == 64)
    #expect(alone.stderr.contains("--members-only needs --project."))
  }
}
