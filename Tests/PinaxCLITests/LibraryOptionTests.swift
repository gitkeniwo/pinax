import ArgumentParser
import CatalogCore
import Foundation
import Testing

@testable import pinax

/// `--library` on the built `pinax`. Every library is in a temporary folder.
@Suite(.timeLimit(.minutes(2))) struct LibraryOptionTests {
  private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("pinax-option-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
  }

  /// `PINAX_DB` names a library that must stay untouched.
  private func run(_ arguments: [String], in directory: URL) throws -> CLIProcess.Result {
    try CLIProcess.run(
      arguments, in: directory,
      environment: ["PINAX_DB": directory.appendingPathComponent("env/catalog.sqlite").path])
  }

  @Test("--library comes before PINAX_DB, in any position and either form")
  func precedence() throws {
    try withDirectory { directory in
      let folder = directory.appendingPathComponent("chosen").path
      let database = folder + "/catalog.sqlite"
      let created = try run(["init", "--library", folder], in: directory)
      #expect(created.status == 0, "\(created.stderr)")
      #expect(created.stdout == database + "\n")
      for arguments in [
        ["--library", folder, "migrate"], ["migrate", "--library", folder],
        ["migrate", "--library=" + database],
      ] {
        #expect(try run(arguments, in: directory).stdout == database + "\n", "\(arguments)")
      }
      let nested = try run(["backend", "ls", "--library", folder, "--format", "json"], in: directory)
      #expect(nested.status == 0, "\(nested.stderr)")
      let doctor = try run(["doctor", "--library", folder], in: directory)
      #expect(doctor.stdout.contains("PASS\tdatabase-location\t\(database)"))
      #expect(!FileManager.default.fileExists(atPath: directory.path + "/env"))

      // Without it, PINAX_DB.
      #expect(try run(["ls"], in: directory).status == 66)
      #expect(try run(["init"], in: directory).stdout == directory.path + "/env/catalog.sqlite\n")
    }
  }

  @Test("restore creates the library --library names")
  func restore() throws {
    let (_, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("backup.json").path
    #expect(try CLIProcess.run(["backup", "-o", file], in: directory).status == 0)
    let path = directory.appendingPathComponent("restored.sqlite").path
    let result = try run(["restore", file, "--library", path], in: directory)
    #expect(result.status == 0, "\(result.stderr)")
    #expect(FileManager.default.fileExists(atPath: path))
    let listed = try run(["--library", path, "ls", "--format", "json"], in: directory)
    #expect(listed.stdout.contains("asset-0"))
    #expect(!FileManager.default.fileExists(atPath: directory.path + "/env"))
  }

  @Test("No other command creates anything at a missing --library")
  func createsNothing() throws {
    try withDirectory { directory in
      let folder = directory.appendingPathComponent("missing").path
      let file = directory.appendingPathComponent("image.png").path
      try Data("x".utf8).write(to: URL(fileURLWithPath: file))
      for arguments in [
        ["ls"], ["show", "abcdef"], ["url", "abcdef"], ["get", "abcdef", "-o", folder + "/out"],
        ["upload", file], ["migrate"], ["stats"], ["backup"], ["orphans"], ["missing"], ["externals"],
        ["runs"], ["tag", "ls"], ["label", "ls"], ["note", "show", "abcdef"], ["archive", "abcdef"],
        ["favorite", "add", "abcdef"], ["used-in", "abcdef"], ["export", "--project", "p"],
        ["usage", "report", "--project", "p"], ["usage", "scan", "--project", "p"],
        ["project", "ls"], ["project", "source", "ls", "p"], ["backend", "ls"],
        ["backend", "check", "--slug", "b"], ["backend", "old-domain", "ls", "b"],
        ["rewrite-map", "--backend", "b"], ["delete", "--pending"],
        ["import", "bucket", "--backend", "b", "--dry-run"], ["optimize", "--backend", "b", "--dry-run"],
        ["object", "head", "--backend", "b", "k"], ["reindex", "--backend", "b", "--dry-run"],
      ] {
        let result = try run(arguments + ["--library", folder], in: directory)
        #expect(result.status == 66, "\(arguments): \(result.stderr)")
        #expect(result.stderr.contains("\(folder)/catalog.sqlite"), "\(arguments): \(result.stderr)")
      }
      #expect(try run(["doctor", "--library", folder], in: directory).status == 1)
      #expect(try run(["ls", "--library", ""], in: directory).status == 64)
      #expect(try run(["ls", "--library"], in: directory).status == 64)
      let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      #expect(left.filter { !$0.hasPrefix("std") } == ["image.png"])
    }
  }

  @Test("Newer and read-only libraries are refused with 77 and left unchanged")
  func refused() throws {
    try withDirectory { directory in
      let folder = directory.appendingPathComponent("library")
      #expect(try run(["init", "--library", folder.path], in: directory).status == 0)
      let url = folder.appendingPathComponent("catalog.sqlite")
      func snapshot() throws -> [String: Data] {
        var files: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
          files[name] = try Data(contentsOf: folder.appendingPathComponent(name))
        }
        return files
      }
      func refuse(_ message: String) throws {
        let before = try snapshot()
        for command in ["ls", "init", "migrate", "doctor"] {
          let result = try run([command, "--library", folder.path], in: directory)
          #expect(result.status == 77, "\(command): \(result.stderr)")
          #expect(result.stderr.contains(message), "\(command): \(result.stderr)")
        }
        #expect(try snapshot() == before)
      }
      #expect(chmod(url.path, 0o444) == 0)
      try refuse("is read-only")
      #expect(chmod(url.path, 0o644) == 0)
      let database = try Database.open(at: url)
      try database.write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v999_future')") }
      try database.close()
      try refuse("newer version of Pinax")
    }
  }

  @Test("The root's and every subcommand's help list --library")
  func help() throws {
    func paths(_ command: ParsableCommand.Type, _ path: [String]) -> [[String]] {
      command.configuration.subcommands.flatMap { child in
        let next = path + [child._commandName]
        return [next] + paths(child, next)
      }
    }
    try withDirectory { directory in
      for path in [[]] + paths(Pinax.self, []) {
        let help = try run(path + ["--help"], in: directory).stdout
        let lines = help.split(separator: "\n").filter { $0.hasPrefix("  --library ") }
        #expect(lines == ["  --library <path>        \(Pinax.libraryHelp)"], "\(path)")
      }
      #expect(try run(["help", "ls"], in: directory).stdout.contains("\n  --library <path> "))
    }
  }
}
