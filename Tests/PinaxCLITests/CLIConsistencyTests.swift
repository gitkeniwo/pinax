import ArgumentParser
import CatalogCore
import Foundation
import GRDB
import Testing
@testable import pinax

/// What holds across commands: the `schema` of every JSON document, the help
/// and usage text, bad identifiers, and the spelling of asset sources.
@Suite(.timeLimit(.minutes(2))) struct CLIConsistencyTests {
  private let first = String(format: "%064x", 1)
  private let second = String(format: "%064x", 2)

  private enum Schema: Equatable {
    case integer
    case named(String)

    func matches(_ value: Any?) -> Bool {
      switch self {
      case .integer: (value as? NSNumber) == 1
      case let .named(name): (value as? String) == "pinax.\(name).v1"
      }
    }
  }

  /// Every document a command prints without reaching the network. The
  /// integer ones keep the form they were released with.
  private var documents: [(arguments: [String], schema: Schema)] {
    [
      (["ls", "--format", "json"], .integer),
      (["usage", "report", "--project", "blog", "--format", "json"], .integer),
      (["usage", "scan", "--project", "blog", "--dry-run"], .integer),
      (["usage", "scan", "--project", "blog", "--dry-run", "--format", "json"], .integer),
      (["usage", "scan", "--project", "blog", "--format", "json"], .named("usage.scan")),
      (["export", "--project", "blog"], .integer),
      (["backup"], .integer),
      (["rewrite-map", "--backend", "r2"], .integer),
      (["externals", "import", "--project", "notes", "--all", "--dry-run", "--format", "json"],
        .integer),
      (["show", first, "--format", "json"], .named("asset")),
      (["url", first, "--format", "json"], .named("urls")),
      (["note", "show", first, "--format", "json"], .named("note")),
      (["note", "set", first, "updated", "--format", "json"], .named("note")),
      (["note", "clear", first, "--format", "json"], .named("note")),
      (["project", "ls", "--format", "json"], .named("projects")),
      (["project", "show", "blog", "--format", "json"], .named("project")),
      (["project", "set", "--slug", "blog", "--name", "Blog", "--format", "json"], .named("project")),
      (["project", "source", "set", "blog", "site", "--clear-exclude", "--format", "json"],
        .named("project.source")),
      (["project", "rm", "notes", "--dry-run", "--format", "json"], .named("project-delete")),
      (["backend", "ls", "--format", "json"], .named("backends")),
      (["backend", "show", "r2", "--format", "json"], .named("backend")),
      (["backend", "set", "r2", "--region", "us-east-1", "--dry-run", "--format", "json"],
        .named("backend-set")),
      (["backend", "old-domain", "ls", "r2", "--format", "json"],
        .named("old-domains")),
      (["backend", "old-domain", "add", "r2", "https://retired.example.com", "--format", "json"],
        .named("old-domain")),
      (["backend", "old-domain", "rm", "r2", "https://retired.example.com", "--format", "json"],
        .named("old-domain")),
      (["orphans", "--format", "json"], .named("orphans")),
      (["externals", "--format", "json"], .named("externals")),
      (["used-in", first, "--format", "json"], .named("used-in")),
      (["stats", "--format", "json"], .named("stats")),
      (["tag", "ls", "--format", "json"], .named("tags")),
      (["tag", "add", first, "hero", "--format", "json"], .named("tag")),
      (["tag", "rm", first, "hero", "--format", "json"], .named("tag")),
      (["tag", "rename", "cats", "felines", "--dry-run", "--format", "json"], .named("tag-rename")),
      (["tag", "delete", "cats", "--dry-run", "--format", "json"], .named("tag-delete")),
      (["label", "ls", "--format", "json"], .named("labels")),
      (["init", "--format", "json"], .named("database")),
      (["migrate", "--format", "json"], .named("database")),
      (["doctor", "--format", "json"], .named("doctor")),
      (["archive", second, "--dry-run", "--format", "json"], .named("curation")),
      (["archive", second, "--format", "json"], .named("curation")),
      (["delete", second, "--dry-run", "--format", "json"], .named("delete")),
      (["delete", "--pending", "--format", "json"], .named("pending-deletions")),
      (["rewrite", "--project", "blog", "--from-prefix", "https://old.example.com",
        "--to-prefix", "https://new.example.com", "--format", "json"], .named("rewrite")),
      (["runs", "--format", "json"], .named("runs")),
      (["runs", "show", "1", "--format", "json"], .named("runs.show")),
    ]
  }

  /// Printed only after talking to a store or a web server, or after a
  /// preparation that does (or writing to Keychain).
  private let networkDocuments = [
    "object", "object.get", "get", "optimize", "externals.migrate", "missing",
    "backend.credentials", "backend.check",
  ]

  @Test("Each JSON document has the schema listed for it")
  func schemas() throws {
    try withFixture { database, directory in
      for document in documents {
        let result = try CLIProcess.run(document.arguments, in: directory)
        let object = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))
        let schema = (object as? [String: Any])?["schema"]
        #expect(
          document.schema.matches(schema),
          "\(document.arguments): \(String(describing: schema)) \(result.stderr)")
      }
      _ = try CatalogConfiguration.addBackend(
        slug: "spare",
        endpoint: "https://spare.example.invalid",
        bucket: "spare",
        region: "auto",
        urlPrefix: "https://spare-cdn.example.invalid",
        keychainReference: "",
        to: database
      )
      let backendDelete = try CLIProcess.run(
        ["backend", "rm", "spare", "--dry-run", "--format", "json"], in: directory)
      #expect(
        Schema.named("backend-delete").matches(try object(backendDelete.stdout)["schema"]),
        "\(backendDelete.stderr)")
      let image = directory.appendingPathComponent("one.png")
      try onePixelPNG.write(to: image)
      let upload = try CLIProcess.run(
        ["upload", image.path, "--backend", "r2", "--dry-run", "--format", "json"], in: directory)
      #expect(Schema.integer.matches(try object(upload.stdout)["schema"]), "\(upload.stderr)")
      let restored = directory.appendingPathComponent("target/catalog.sqlite")
      let backup = directory.appendingPathComponent("backup.json").path
      #expect(try CLIProcess.run(["backup", "-o", backup], in: directory).status == 0)
      let restore = try CLIProcess.run(
        ["restore", backup, "--format", "json"], in: directory,
        environment: ["PINAX_DB": restored.path])
      #expect(Schema.named("restore").matches(try object(restore.stdout)["schema"]))
      let dryScan = try CLIProcess.run(
        ["usage", "scan", "--project", "blog", "--dry-run"], in: directory)
      let scanFile = directory.appendingPathComponent("scan.json")
      try Data(dryScan.stdout.utf8).write(to: scanFile)
      let sync = try CLIProcess.run(
        ["usage", "sync", "--project", "blog", "-f", scanFile.path, "--format", "json"],
        in: directory)
      #expect(Schema.named("usage.sync").matches(try object(sync.stdout)["schema"]), "\(sync.stderr)")
    }
  }

  @Test("The integer documents that need a network keep an integer schema")
  func networkIntegerSchemas() throws {
    let documents: [any Encodable] = [
      ReindexResult(
        scanned: 0, reconstructed: 0, existing: 0, missingMetadata: [], dryRun: true),
      BucketClaimResult(
        dryRun: true, backend: "r2", listed: 0, alreadyInCatalog: 0, referenced: [],
        candidates: 0, claimed: [], skipped: [], cdnCheck: [], refused: false, cancelled: false,
        remaining: 0),
      PicGoImportResult(
        recordsRead: 0, distinctKeys: 0, imported: 0, alreadyPresent: 0, skipped: [],
        duplicateSourceRecords: 0, importedViaRetiredPrefix: 0, dryRun: true),
      PicGoBackfillResult(checked: 0, skippedMatching: 0, backfilled: 0, failed: [], dryRun: true),
    ]
    for document in documents {
      #expect(Schema.integer.matches(try object(encodedJSON(document))["schema"]), "\(document)")
    }
  }

  @Test("No JSON document is missing from the list")
  func everySchemaIsListed() throws {
    let sources = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/pinax")
    var found: Set<String> = []
    let pattern = #/"pinax\.([a-z.-]+)\.v1"/#
    for path in try FileManager.default.subpathsOfDirectory(atPath: sources.path)
    where path.hasSuffix(".swift") {
      let text = try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
      found.formUnion(text.matches(of: pattern).map { String($0.1) })
    }
    var listed = Set(
      documents.compactMap { if case let .named(name) = $0.schema { name } else { nil } })
    listed.formUnion(networkDocuments + ["restore", "usage.sync", "backend-delete"])
    // Read and written on the local disk; covered by the compress command tests.
    listed.formUnion([
      "compress", "compress.file", "compress.summary", "compress.restore",
      "compress.history", "compress.history-show", "compress.history-rm",
      "compress.history-prune",
    ])
    #expect(found == listed)
  }

  @Test("project source ls stays a bare array")
  func sourceListIsAnArray() throws {
    try withFixture { _, directory in
      let result = try CLIProcess.run(
        ["project", "source", "ls", "blog", "--format", "json"], in: directory)
      let array = try #require(
        JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]])
      #expect(array.map { $0["label"] as? String } == ["site"])
    }
  }

  @Test("runs show --format json holds the run as runs ls does, and the jsonl lines")
  func runDocument() throws {
    try withFixture { _, directory in
      let preview = try CLIProcess.run(
        ["rewrite", "--project", "blog", "--from-prefix", "https://old.example.com",
          "--to-prefix", "https://new.example.com"], in: directory)
      #expect(preview.status == 0, "\(preview.stderr)")
      func output(_ arguments: [String]) throws -> String {
        let result = try CLIProcess.run(arguments, in: directory)
        #expect(result.status == 0, "\(result.stderr)")
        return result.stdout
      }
      let document = try object(output(["runs", "show", "1", "--format", "json"]))
      #expect(Set(document.allKeys as? [String] ?? []) == ["schema", "run", "entries"])

      let lines = try output(["runs", "show", "1", "--format", "jsonl"])
        .split(separator: "\n").map { try object(String($0)) }
      #expect(!lines.isEmpty)
      #expect(document["entries"] as? [NSDictionary] == lines)

      let run = try #require(document["run"] as? [String: Any])
      let listed = try #require(
        (object(output(["runs", "ls", "--format", "json"]))["runs"] as? [[String: Any]])?.first)
      // `runs ls` leaves a missing value out; here it is null.
      #expect(run["from_run_id"] is NSNull)
      #expect(
        run.filter { !($0.value is NSNull) } as NSDictionary == listed as NSDictionary)
      #expect(
        Set(run.keys) == [
          "id", "kind", "state", "dry_run", "from_run_id", "backend_id", "started_at",
          "finished_at", "summary",
        ])

      #expect(try output(["runs", "show", "1"]).hasPrefix("Run 1 · rewrite · preview · "))
    }
  }

  @Test(
    "--format help lists every value",
    arguments: [
      ("ls", "(values: table, json, url)"),
      ("url", "(values: url, markdown, html, json)"),
      ("upload", "(values: url, markdown, html, json)"),
      ("runs show", "(values: table, json, jsonl;"),
    ])
  func formatValues(command: String, values: String) throws {
    try withFixture { _, directory in
      let help = try CLIProcess.run(
        command.split(separator: " ").map(String.init) + ["--help"], in: directory)
      let flat = help.stdout.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      let option = try #require(flat.range(of: "--format <format> ", options: .backwards))
      #expect(flat[option.upperBound...].contains(values), "\(flat)")
    }
  }

  @Test(
    "A refusal made while a command runs shows that command's usage",
    arguments: [
      (["ls", "--limit", "0"], "pinax ls", "Limit must be greater than zero."),
      (["ls", "--after", "zzz"], "pinax ls", "'zzz' is not a cursor."),
      (["ls", "--since", "x"], "pinax ls",
        "Since must be YYYY-MM, YYYY-MM-DD, or an ISO-8601 timestamp."),
      (["ls", "--key-prefix", "/"], "pinax ls", "Key prefix must not be empty."),
      (["orphans", "--min-scans", "0"], "pinax orphans",
        "Minimum scans must be greater than zero."),
      (["project", "source", "set", "blog", "site", "--command", "x"],
        "pinax project source set",
        "Source 'site' is a folder source; --command and --in apply to a command source."),
    ])
  func runtimeUsage(arguments: [String], command: String, message: String) throws {
    try withFixture { _, directory in
      let result = try CLIProcess.run(arguments, in: directory)
      #expect(result.status == 64)
      #expect(result.stdout.isEmpty)
      #expect(
        result.stderr.hasPrefix("Error: \(message)\nUsage: \(command) "), "\(result.stderr)")
      #expect(result.stderr.hasSuffix("\n  See '\(command) --help' for more information.\n"))
    }
  }

  @Test("That usage is what ArgumentParser prints for the same command")
  func usageMatchesTheParser() throws {
    try withFixture { _, directory in
      // One refused by `validate()`, one while running.
      for (parsed, running) in [
        (["ls", "--template", "x", "--format", "json"], ["ls", "--limit", "0"]),
        (["runs", "ls", "--limit", "0"], ["runs", "ls", "--limit", "x"]),
        (["project", "source", "set", "blog", "site"],
          ["project", "source", "set", "blog", "site", "--in", "/a"]),
      ] {
        func usage(_ arguments: [String]) throws -> Substring {
          let stderr = try CLIProcess.run(arguments, in: directory).stderr
          return stderr[try #require(stderr.range(of: "\nUsage: ")).lowerBound...]
        }
        let expected = try usage(parsed)
        let actual = try usage(running)
        #expect(actual == expected)
      }
    }
  }

  @Test("An ambiguous identifier or an invalid tag is 64, with the message alone")
  func badIdentifiers() throws {
    try withFixture { database, directory in
      let prefix = String(repeating: "0", count: 12)
      let ambiguous = try CLIProcess.run(["show", prefix], in: directory)
      #expect(ambiguous.status == 64)
      #expect(
        ambiguous.stderr.hasPrefix("Error: Asset identifier '\(prefix)' is ambiguous"),
        "\(ambiguous.stderr)")
      #expect(!ambiguous.stderr.contains("Usage:"))
      let malformed = try CLIProcess.run(["show", "abc"], in: directory)
      #expect(malformed.status == 64)
      #expect(malformed.stderr == "Error: \(AssetCatalogError.invalidSHA256Prefix("abc").description)\n")
      let tag = try CLIProcess.run(["tag", "add", first, "  "], in: directory)
      #expect(tag.status == 64)
      #expect(tag.stderr == "Error: \(AssetCatalogError.invalidTag("  ").description)\n")
    }
  }

  @Test("Only the root's help lists --version, and every command still takes it")
  func versionFlag() throws {
    func paths(_ command: ParsableCommand.Type, _ path: [String]) -> [[String]] {
      command.configuration.subcommands.flatMap { child in
        let next = path + [child._commandName]
        return [next] + paths(child, next)
      }
    }
    let all = paths(Pinax.self, [])
    #expect(all.count > 40)
    try withFixture { _, directory in
      for path in all {
        let help = try CLIProcess.run(path + ["--help"], in: directory)
        #expect(help.status == 0, "\(path)")
        #expect(help.stdout.contains("\n  -h, --help "), "\(path)")
        #expect(!help.stdout.contains("--version"), "\(path)")
      }
      for arguments in [["help", "runs", "show"], ["backend"]] {
        let help = try CLIProcess.run(arguments, in: directory)
        #expect(help.stdout.contains("USAGE: pinax "))
        #expect(!help.stdout.contains("--version"), "\(arguments)")
      }
      for arguments in [["--help"], ["help"], []] {
        let help = try CLIProcess.run(arguments, in: directory)
        #expect(help.stdout.contains("--version               Show the version."), "\(arguments)")
      }
      for arguments in [["--version"], ["ls", "--version"]] {
        let version = try CLIProcess.run(arguments, in: directory)
        #expect(version.status == 0)
        #expect(version.stdout == PinaxVersion.current + "\n")
      }
    }
  }

  @Test("An imported asset's source is other-import, and --source takes both spellings")
  func otherImport() throws {
    try withFixture { database, directory in
      try database.write { db in
        try db.execute(sql: #"UPDATE asset SET meta = '{"imported_from":"elsewhere"}' WHERE id = 1"#)
      }
      func json(_ arguments: [String]) throws -> NSDictionary {
        let result = try CLIProcess.run(arguments + ["--format", "json"], in: directory)
        #expect(result.status == 0, "\(result.stderr)")
        return try object(result.stdout)
      }
      let shown = try #require(json(["show", first])["asset"] as? [String: Any])
      #expect(shown["source"] as? String == "other-import")
      for spelling in ["other-import", "other_import"] {
        let listed = try #require(
          json(["ls", "--source", spelling])["assets"] as? [[String: Any]])
        #expect(listed.map { $0["sha256"] as? String } == [first], "\(spelling)")
        #expect(listed.first?["source"] as? String == "other-import")
      }
      let help = try CLIProcess.run(["ls", "--help"], in: directory).stdout
      #expect(help.contains("other-import"))
      #expect(!help.contains("other_import"))
    }
  }

  private func object(_ text: String) throws -> NSDictionary {
    try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary, "\(text)")
  }

  private func withFixture(_ body: (DatabasePool, URL) throws -> Void) throws {
    let (database, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(database, directory)
  }
}

private let onePixelPNG = Data(
  base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGBgAAAABQABpfZFQAAAAABJRU5ErkJggg=="
)!
