import ArgumentParser
import CatalogCore
import Foundation

struct ExportCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "export",
    abstract: "Export a project's versioned asset manifest."
  )

  @Option(name: .long)
  var project: String

  @Option(name: [.short, .long], help: "Write the manifest to a file instead of stdout.")
  var output: String?

  mutating func run() throws {
    let manifest = try CatalogManifest.export(
      project: project,
      from: openCatalogDatabase()
    )
    let json = try manifest.json() + "\n"
    if let output {
      try Data(json.utf8).write(to: URL(fileURLWithPath: output), options: .atomic)
    } else {
      print(json, terminator: "")
    }
  }
}

struct TagCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "tag",
    abstract: "Manage asset tags.",
    subcommands: [
      TagAddCommand.self,
      TagRemoveCommand.self,
      TagListCommand.self,
      TagRenameCommand.self,
      TagDeleteCommand.self,
    ]
  )
}

struct TagAddCommand: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "add")

  @Argument(help: "An exact asset key or an unambiguous SHA-256 prefix.")
  var identifier: String

  @Argument
  var tag: String

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let database = try openCatalogDatabase()
    try CatalogAssets.addTag(tag, to: identifier, in: database)
    if format == .json {
      let details = try CatalogAssets.details(identifier, in: database)
      let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines)
      print(
        try encodedJSON(
          TagMutationDocument(
            action: "add",
            sha256: details.item.asset.sha256,
            key: details.item.asset.key,
            tag: normalized,
            tags: details.tags
          )))
    }
  }
}

struct TagRemoveCommand: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "rm")

  @Argument(help: "An exact asset key or an unambiguous SHA-256 prefix.")
  var identifier: String

  @Argument
  var tag: String

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let database = try openCatalogDatabase()
    try CatalogAssets.removeTag(tag, from: identifier, in: database)
    if format == .json {
      let details = try CatalogAssets.details(identifier, in: database)
      let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines)
      print(
        try encodedJSON(
          TagMutationDocument(
            action: "rm",
            sha256: details.item.asset.sha256,
            key: details.item.asset.key,
            tag: normalized,
            tags: details.tags
          )))
    }
  }
}

struct TagListCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "ls",
    abstract: "List the tags on active assets, with counts."
  )

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let tags = try CatalogAssets.tagSummaries(in: openCatalogDatabase())
    let counts = tags.map { NameCountJSON(name: $0.name, count: $0.assetCount) }
    if format == .json {
      print(try encodedJSON(TagListDocument(tags: counts)))
      return
    }
    printNameCounts(counts)
  }
}

/// One row of `tag ls` and `label ls`.
struct NameCountJSON: Encodable {
  let name: String
  let count: Int
}

struct TagListDocument: Encodable {
  let schema = "pinax.tags.v1"
  let tags: [NameCountJSON]
}

func printNameCounts(_ rows: [NameCountJSON]) {
  print("NAME\tCOUNT")
  for row in rows {
    print("\(row.name)\t\(row.count)")
  }
}

struct TagRenameCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "rename",
    abstract: "Rename a tag across the catalog, or merge it into an existing tag."
  )

  @Argument var oldName: String
  @Argument var newName: String
  @Flag(name: .long, help: "Merge into the target tag if it already exists.") var merge = false
  @Flag(name: .long, help: "Print what would change without writing.") var dryRun = false
  @Option(name: .long) var format: OutputFormat = .table

  mutating func run() throws {
    let text = try output(in: openCatalogDatabase())
    if dryRun {
      FileHandle.standardError.write(Data("Dry run: nothing was written.\n".utf8))
    }
    print(text, terminator: "")
  }

  func output(in database: CatalogDatabasePool) throws -> String {
    let result = try CatalogAssets.renameTag(
      from: oldName, to: newName, merge: merge, dryRun: dryRun, in: database)
    if format == .json {
      return try encodedJSON(TagRenameDocument(dryRun: dryRun, result: result)) + "\n"
    }
    return [
      "old-name: \(result.oldName)",
      "new-name: \(result.newName)",
      "affected-assets: \(result.affectedAssetCount)",
      "merged: \(result.merged ? "yes" : "no")",
    ].joined(separator: "\n") + "\n"
  }
}

struct TagDeleteCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "delete",
    abstract: "Delete a tag from the catalog and remove it from all assets."
  )

  @Argument var name: String
  @Flag(name: .long, help: "Print what would be deleted without writing.") var dryRun = false
  @Flag(name: .long, help: "Delete the tag and remove it from all assets.") var confirm = false
  @Option(name: .long) var format: OutputFormat = .table

  mutating func run() throws {
    let report = try perform(in: openCatalogDatabase())
    print(report.output, terminator: "")
    for note in report.notes {
      FileHandle.standardError.write(Data((note + "\n").utf8))
    }
    if let failure = report.failure { throw failure }
  }

  func perform(in database: CatalogDatabasePool) throws -> ManagementReport {
    let mode: DeleteMode = dryRun ? .dryRun : confirm ? .confirmed : .unconfirmed
    let result = try CatalogAssets.deleteTag(name, dryRun: mode != .confirmed, in: database)
    var notes: [String] = []
    if mode == .dryRun {
      notes.append("Dry run: nothing was written.")
    }
    let text: String
    if format == .json {
      text = try encodedJSON(TagDeleteDocument(dryRun: mode != .confirmed, result: result)) + "\n"
    } else {
      text = [
        "name: \(result.name)",
        "affected-assets: \(result.affectedAssetCount)",
      ].joined(separator: "\n") + "\n"
    }
    let failure: CLIError? =
      mode == .unconfirmed
      ? .refused(
        "Nothing was deleted. Pass --confirm to delete tag '\(result.name)' "
          + "(affects \(result.affectedAssetCount) "
          + "\(result.affectedAssetCount == 1 ? "asset" : "assets"))."
      )
      : nil
    return ManagementReport(output: text, notes: notes, failure: failure)
  }
}
