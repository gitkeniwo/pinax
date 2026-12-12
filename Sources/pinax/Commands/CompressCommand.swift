import ArgumentParser
import CatalogCore
import Foundation

/// `pinax compress`: compresses image files on disk, and restores them
/// from the backups it keeps.
struct CompressCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "compress",
    abstract: "Compress image files on disk, and restore the originals.",
    discussion: """
      Originals that are overwritten or removed are backed up first and kept \
      until deleted with `compress backups rm`. Set PINAX_ORIGINALS_DIR to \
      keep them elsewhere.
      """,
    subcommands: [
      CompressFilesCommand.self, CompressRestoreCommand.self, CompressRedoCommand.self,
      CompressBackupsCommand.self,
    ],
    defaultSubcommand: CompressFilesCommand.self
  )
}

/// The settings shared by compressing and redoing.
struct CompressSettingsOptions: ParsableArguments {
  @Option(help: "40 to 100, on libjpeg's scale.")
  var quality: CompressionQuality?

  @Option(
    help: ArgumentHelp(
      "auto, keep, jpeg or png. auto converts HEIC, JPEG XL, BMP, TIFF and opaque PNG "
        + "to JPEG when smaller.",
      valueName: "format"))
  var convert: LocalOutputFormat = .automatic

  @Option(help: "The longest edge in pixels, or none to keep the size.")
  var longestEdge: LongestEdge?

  @Flag(help: "Remove EXIF, location and other metadata; the color profile stays.")
  var stripMetadata = false

  @Flag(help: "Keep a copy even when it saves little or is larger.")
  var keepLarger = false

  func settings(placement: LocalPlacement) -> LocalCompressSettings {
    var options = LocalCompressSettings.defaultOptions
    if let quality { options.quality = quality }
    if let longestEdge { options.longestEdge = longestEdge.pixels }
    options.removesMetadata = stripMetadata
    return LocalCompressSettings(
      options: options, output: convert, keepsLarger: keepLarger, placement: placement)
  }
}

extension LocalOutputFormat: ExpressibleByArgument {
  public init?(argument: String) {
    switch argument.lowercased() {
    case "auto", "automatic": self = .automatic
    case "keep": self = .keepFormat
    case "jpeg", "jpg": self = .jpeg
    case "png": self = .png
    default: return nil
    }
  }

  public var defaultValueDescription: String { self == .automatic ? "auto" : rawValue }
}

struct CompressFilesCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "files",
    abstract: "Compress images and folders of images.",
    discussion: """
      Name where copies go: --in-place overwrites each original in its own \
      format and saves a converted copy beside it (add --replace-converted \
      to remove the converted original too); --next-to saves name-min.jpg \
      and name.jpg beside each original; --out saves them in a folder. \
      Files compressed before are skipped. A taken name gets " 2", " 3"…
      """
  )

  @Argument(help: "Image files, or folders searched for images.")
  var paths: [String]

  @Flag(help: "Overwrite originals that keep their format; back them up first.")
  var inPlace = false

  @Flag(help: "With --in-place, also remove an original whose copy is in another format.")
  var replaceConverted = false

  @Flag(help: "Save each copy beside its original.")
  var nextTo = false

  @Option(help: ArgumentHelp("Save copies in this folder.", valueName: "folder"))
  var out: String?

  @OptionGroup var compression: CompressSettingsOptions

  @Flag(help: "Compress in memory only and show where copies would go.")
  var dryRun = false

  @Option(help: "table or json (one line per file, then a summary line).")
  var format: OutputFormat = .table

  func validate() throws {
    let placements = [inPlace, nextTo, out != nil].filter { $0 }.count
    if placements > 1 {
      throw ValidationError("Pass only one of --in-place, --next-to and --out.")
    }
    if placements == 0 && !dryRun {
      throw ValidationError("Pass --in-place, --next-to or --out to say where copies go.")
    }
    if replaceConverted && !inPlace {
      throw ValidationError("--replace-converted needs --in-place.")
    }
    if let out, out.isEmpty { throw ValidationError("--out needs a folder.") }
  }

  var placement: LocalPlacement {
    if inPlace {
      return LocalPlacement(
        sameFormat: .replace, changedFormat: replaceConverted ? .replace : .nextTo)
    }
    if let out {
      return .folder(URL(fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true))
    }
    return .besideOriginals
  }

  mutating func run() async throws {
    let store = LocalBackupStore()
    if let out {
      let folder = URL(fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true)
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { throw CLIError.notFound("No folder at \(folder.path).") }
    }
    let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    for url in urls where !FileManager.default.fileExists(atPath: url.path) {
      throw CLIError.notFound("No file or folder at \(url.path).")
    }
    let files = LocalCompressor.collect(urls, excluding: store.root)
    guard !files.isEmpty else { throw CLIError.notFound("No images found.") }

    let activity = dryRun ? nil : openActivity(subject: CompressOutput.subject(urls))
    let format = self.format
    let run = await LocalCompressor(store: store).compress(
      files, settings: compression.settings(placement: placement), dryRun: dryRun,
      activity: activity, source: .commandLine
    ) { _, result in
      print(CompressOutput.line(result, format: format))
    }
    print(CompressOutput.summary(run.totals, runID: dryRun ? nil : run.runID, format: format))
    if run.totals.failed > 0 { throw ExitCode(CLIExit.failure) }
  }
}

struct CompressRedoCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "redo",
    abstract: "Restore a run's files and compress them again with new settings.",
    discussion: "Copies go where they went before unless a placement is given."
  )

  @Argument(help: ArgumentHelp("The run, as `compress backups ls` lists it.", valueName: "run"))
  var runID: String

  @Option(help: ArgumentHelp("Only this file of the run. Repeatable.", valueName: "index"))
  var file: [Int] = []

  @Flag(help: "Overwrite originals that keep their format.")
  var inPlace = false

  @Flag(help: "Save each copy beside its original.")
  var nextTo = false

  @OptionGroup var compression: CompressSettingsOptions

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func validate() throws {
    if inPlace && nextTo { throw ValidationError("Pass only one of --in-place and --next-to.") }
  }

  mutating func run() async throws {
    let store = LocalBackupStore()
    let manifest = try store.manifest(of: runID)
    let placement: LocalPlacement
    if inPlace {
      placement = .default
    } else if nextTo {
      placement = .besideOriginals
    } else {
      // As before: over the original when it was replaced, else beside it.
      let replaced = manifest.entries.contains(where: \.replacedOriginal)
      placement = replaced ? .default : .besideOriginals
    }
    let activity = openActivity(subject: "Redo \(runID)")
    let results = try await LocalCompressor(store: store).redo(
      run: runID, settings: compression.settings(placement: placement),
      indices: file.isEmpty ? nil : Set(file), activity: activity)
    for result in results { print(CompressOutput.line(result, format: format)) }
    let totals = LocalCompressTotals(results)
    print(CompressOutput.summary(totals, runID: runID, format: format))
    if totals.failed > 0 { throw ExitCode(CLIExit.failure) }
  }
}

struct CompressRestoreCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "restore",
    abstract: "Put a run's originals back.",
    discussion: """
      A file that changed after it was compressed is left alone. Copies \
      beside an original, and copies in another format, go to the Trash.
      """
  )

  @Argument(help: ArgumentHelp("The run, as `compress backups ls` lists it.", valueName: "run"))
  var runID: String

  @Option(help: ArgumentHelp("Only this file of the run. Repeatable.", valueName: "index"))
  var file: [Int] = []

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func run() throws {
    let compressor = LocalCompressor()
    let manifest = try compressor.store.manifest(of: runID)
    let results: [LocalRestoreResult]
    if file.isEmpty {
      results = try compressor.restore(run: runID)
    } else {
      for index in file where !manifest.entries.contains(where: { $0.index == index }) {
        throw LocalBackupError.entryNotFound(runID, index)
      }
      results = file.map { compressor.restore(LocalBackupRef(runID: runID, index: $0)) }
    }
    switch format {
    case .json:
      print(try encodedJSON(CompressRestoreDocument(run: runID, results: results)))
    case .table:
      if results.isEmpty { print("Nothing to restore in \(runID).") }
      for result in results {
        let name = result.original?.path ?? "#\(result.ref.index)"
        print("\(result.outcome.code)\t\(name)\t\(result.outcome.message)")
      }
    }
    if results.contains(where: { if case .failed = $0.outcome { true } else { false } }) {
      throw ExitCode(CLIExit.failure)
    }
    if results.contains(where: \.outcome.isRefusal) { throw ExitCode(CLIExit.refused) }
  }
}

struct CompressBackupsCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "backups",
    abstract: "List or delete the originals compress runs kept.",
    subcommands: [CompressBackupsListCommand.self, CompressBackupsRemoveCommand.self],
    defaultSubcommand: CompressBackupsListCommand.self
  )
}

struct CompressBackupsListCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "ls", abstract: "List compress runs, newest first.")

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func run() throws {
    let store = LocalBackupStore()
    let runs = store.runs()
    switch format {
    case .json:
      print(try encodedJSON(CompressBackupsDocument(root: store.root.path, runs: runs)))
    case .table:
      if runs.isEmpty { print("No compress runs.") }
      for run in runs {
        let date = ISO8601DateFormatter.string(
          from: run.createdAt, timeZone: .current, formatOptions: [.withInternetDateTime])
        print(
          "\(run.runID)\t\(date)\t\(run.files) files\t\(run.restorable) restorable\t"
            + LocalCompressFormat.bytes(run.bytes))
      }
    }
  }
}

struct CompressBackupsRemoveCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "rm",
    abstract: "Delete compress runs and their backups.",
    discussion: "Their originals can no longer be restored."
  )

  @Argument(help: "Runs to delete.")
  var runs: [String] = []

  @Option(
    help: ArgumentHelp(
      "Delete every run older than this: 7d, 12h or 30m.", valueName: "age"))
  var olderThan: BackupAge?

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func validate() throws {
    if runs.isEmpty == (olderThan == nil) {
      throw ValidationError("Name runs to delete, or pass --older-than.")
    }
  }

  func run() throws {
    let store = LocalBackupStore()
    let removed: [String]
    if let olderThan {
      removed = store.prune(olderThan: olderThan.seconds, historyRetention: .withOriginals)
    } else {
      for run in runs { _ = try store.manifest(of: run) }
      for run in runs { try store.delete(run) }
      removed = runs
    }
    switch format {
    case .json: print(try encodedJSON(CompressBackupsRemoveDocument(removed: removed)))
    case .table:
      print(removed.isEmpty ? "No runs deleted." : removed.map { "Deleted \($0)" }.joined(separator: "\n"))
    }
  }
}

/// `7d`, `12h`, `30m`.
struct BackupAge: ExpressibleByArgument, Equatable {
  let seconds: TimeInterval

  init?(argument: String) {
    guard let unit = argument.last, let value = Double(argument.dropLast()), value >= 0 else {
      return nil
    }
    switch unit {
    case "d": seconds = value * 86_400
    case "h": seconds = value * 3_600
    case "m": seconds = value * 60
    default: return nil
    }
  }
}

/// Records the run in the library's activity panel when there is a
/// library; compressing works without one.
private func openActivity(subject: String) -> LocalCompressActivity? {
  guard let database = try? openCatalogDatabase() else { return nil }
  return LocalCompressActivity(database: database, mode: .perRun(subject: subject))
}

// MARK: - Output

enum CompressOutput {
  static func subject(_ urls: [URL]) -> String {
    urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items"
  }

  static func line(_ result: LocalCompressResult, format: OutputFormat) -> String {
    switch format {
    case .json:
      return compactJSON(CompressFileLine(result))
    case .table:
      let name = result.source.path
      switch result.outcome {
      case .compressed:
        var parts = [
          "compressed", name,
          "\(LocalCompressFormat.bytes(Int64(result.sourceBytes))) → "
            + LocalCompressFormat.bytes(Int64(result.outputBytes ?? 0)),
        ]
        if let percent = LocalCompressFormat.percent(
          before: Int64(result.sourceBytes), after: Int64(result.outputBytes ?? 0))
        {
          parts.append(percent)
        }
        if let output = result.output {
          parts.append(output == result.source ? "in place" : "→ \(output.path)")
        }
        return parts.joined(separator: "\t")
      case .skipped(let skip):
        return ["skipped", name, skip.title].joined(separator: "\t")
      case .failed(let message):
        return ["failed", name, message].joined(separator: "\t")
      }
    }
  }

  static func summary(_ totals: LocalCompressTotals, runID: String?, format: OutputFormat) -> String {
    switch format {
    case .json:
      return compactJSON(CompressSummaryLine(totals: totals, run: runID))
    case .table:
      var text = LocalCompressFormat.summary(totals)
      text += " · \(totals.compressed) compressed, \(totals.skipped) skipped, \(totals.failed) failed"
      if let runID, totals.compressed > 0 { text += "\nRun \(runID)" }
      return text
    }
  }

  static func compactJSON<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: (try? encoder.encode(value)) ?? Data("{}".utf8), as: UTF8.self)
  }
}

struct CompressFileLine: Encodable {
  let schema = "pinax.compress.file.v1"
  let source: String
  /// compressed, skipped or failed.
  let outcome: String
  @ExplicitNull var reason: String?
  @ExplicitNull var output: String?
  let sourceBytes: Int
  @ExplicitNull var outputBytes: Int?
  @ExplicitNull var sourceFormat: String?
  @ExplicitNull var outputFormat: String?
  @ExplicitNull var width: Int?
  @ExplicitNull var height: Int?
  let replacedOriginal: Bool
  @ExplicitNull var run: String?
  @ExplicitNull var index: Int?

  init(_ result: LocalCompressResult) {
    source = result.source.path
    switch result.outcome {
    case .compressed:
      outcome = "compressed"
      reason = nil
    case .skipped(let skip):
      outcome = "skipped"
      reason = skip.code
    case .failed(let message):
      outcome = "failed"
      reason = message
    }
    output = result.output?.path
    sourceBytes = result.sourceBytes
    outputBytes = result.outputBytes
    sourceFormat = result.sourceFormat
    outputFormat = result.isCompressed ? result.outputFormat : nil
    width = result.isCompressed ? result.outputSize?.width : result.sourceSize?.width
    height = result.isCompressed ? result.outputSize?.height : result.sourceSize?.height
    replacedOriginal = result.isCompressed && result.replacedOriginal
    run = result.backup?.runID
    index = result.backup?.index
  }

  enum CodingKeys: String, CodingKey {
    case schema, source, outcome, reason, output, width, height, run, index
    case sourceBytes = "source_bytes"
    case outputBytes = "output_bytes"
    case sourceFormat = "source_format"
    case outputFormat = "output_format"
    case replacedOriginal = "replaced_original"
  }
}

struct CompressSummaryLine: Encodable {
  let schema = "pinax.compress.summary.v1"
  let files: Int
  let compressed: Int
  let skipped: Int
  let failed: Int
  let bytesBefore: Int64
  let bytesAfter: Int64
  @ExplicitNull var run: String?

  init(totals: LocalCompressTotals, run: String?) {
    files = totals.files
    compressed = totals.compressed
    skipped = totals.skipped
    failed = totals.failed
    bytesBefore = totals.bytesBefore
    bytesAfter = totals.bytesAfter
    self.run = totals.compressed > 0 ? run : nil
  }

  enum CodingKeys: String, CodingKey {
    case schema, files, compressed, skipped, failed, run
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
  }
}

struct CompressRestoreDocument: Encodable {
  let schema = "pinax.compress.restore.v1"
  let run: String
  let files: [File]

  struct File: Encodable {
    let index: Int
    @ExplicitNull var original: String?
    let outcome: String
    let message: String
  }

  init(run: String, results: [LocalRestoreResult]) {
    self.run = run
    files = results.map {
      File(
        index: $0.ref.index, original: $0.original?.path, outcome: $0.outcome.code,
        message: $0.outcome.message)
    }
  }
}

struct CompressBackupsDocument: Encodable {
  let schema = "pinax.compress.backups.v1"
  let root: String
  let runs: [Run]

  struct Run: Encodable {
    let run: String
    let createdAt: String
    let files: Int
    let backups: Int
    let restorable: Int
    let bytes: Int64

    enum CodingKeys: String, CodingKey {
      case run, files, backups, restorable, bytes
      case createdAt = "created_at"
    }
  }

  init(root: String, runs: [LocalBackupRun]) {
    self.root = root
    let formatter = ISO8601DateFormatter()
    self.runs = runs.map {
      Run(
        run: $0.runID, createdAt: formatter.string(from: $0.createdAt), files: $0.files,
        backups: $0.backups, restorable: $0.restorable, bytes: $0.bytes)
    }
  }
}

struct CompressBackupsRemoveDocument: Encodable {
  let schema = "pinax.compress.backups-rm.v1"
  let removed: [String]
}
