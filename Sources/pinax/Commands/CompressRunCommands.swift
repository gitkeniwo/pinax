import ArgumentParser
import CatalogCore
import Foundation

struct CompressFilesCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "files",
    abstract: "Compress images and folders of images.",
    discussion: """
      By default, compression settings and copy placement follow Settings ▸ \
      Compress. Pass --builtin-defaults to ignore saved settings; an explicit \
      placement flag is then required (unless --dry-run), and an unspecified \
      side of --same-format or --new-format defaults to beside.

      Shortcuts: --in-place overwrites each original in its own format and \
      saves a converted copy beside it (add --replace-converted to remove the \
      converted original too); --beside saves name-min.jpg and name.jpg \
      beside each original; --out saves copies in a folder. Granular: \
      --same-format and --new-format accept replace, beside, or a folder. \
      Files compressed before are skipped when made with the settings now \
      in force; made with other settings, they are compressed again from \
      the original Pinax kept. --force compresses them again either way. \
      A taken name gets " 2", " 3"…
      """
  )

  @Argument(help: "Image files, or folders searched for images.")
  var paths: [String]

  @OptionGroup var placementOptions: CompressPlacementOptions
  @OptionGroup var compression: CompressSettingsOptions

  @Flag(help: "Compress in memory only and show where copies would go.")
  var dryRun = false

  @Flag(help: "Don't skip files compressed before: compress them again from the original when Pinax kept one.")
  var force = false

  @Option(help: "table, json, or jsonl (one line per file, then a summary line).")
  var format: CompressOutputFormat = .table

  func validate() throws {
    if compression.builtinDefaults && !placementOptions.hasPlacementFlag && !dryRun {
      throw ValidationError(
        "Pass --in-place, --beside, --out, --same-format or --new-format with --builtin-defaults.")
    }
  }

  mutating func run() async throws {
    let store = LocalBackupStore()
    let snapshot = compression.baselineSnapshot()
    let fallbackPlacement =
      compression.builtinDefaults ? LocalPlacement.besideOriginals : snapshot.placement
    let placement = placementOptions.resolvePlacement(fallback: fallbackPlacement)
    try CompressPlacementOptions.validateDestinationFolders(in: placement)

    let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    for url in urls where !FileManager.default.fileExists(atPath: url.path) {
      throw CLIError.notFound("No file or folder at \(url.path).")
    }
    let files = LocalCompressor.collect(urls, excluding: store.root)
    guard !files.isEmpty else { throw CLIError.notFound("No images found.") }

    let activity = dryRun ? nil : openActivity(subject: CompressOutput.subject(urls))
    let settings = compression.settings(placement: placement, baseline: snapshot)
    let streamFormat = format
    let run = await LocalCompressor(store: store).compress(
      files, settings: settings, recompressesSame: force, dryRun: dryRun, activity: activity,
      source: .commandLine
    ) { _, result in
      if streamFormat != .json {
        print(CompressOutput.line(result, format: streamFormat))
      }
    }
    switch format {
    case .table, .jsonl:
      print(CompressOutput.summary(run.totals, runID: dryRun ? nil : run.runID, format: format))
    case .json:
      let runID = (!dryRun && run.totals.compressed > 0) ? run.runID : nil
      print(try encodedJSON(CompressDocument(run: runID, results: run.results, totals: run.totals)))
    }
    if run.totals.failed > 0 { throw ExitCode(CLIExit.failure) }
  }
}

struct CompressRedoCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "redo",
    abstract: "Restore a run's files and compress them again with new settings.",
    discussion: "Copies go where they went before unless a placement is given."
  )

  @Argument(help: ArgumentHelp("The run, as `compress history ls` lists it.", valueName: "run"))
  var runID: String

  @Option(name: .long, help: ArgumentHelp("Only this file of the run. Repeatable.", valueName: "index"))
  var index: [Int] = []

  @Option(name: .long, help: .hidden)
  var file: [Int] = []

  @OptionGroup var placementOptions: CompressPlacementOptions
  @OptionGroup var compression: CompressSettingsOptions

  @Option(help: "table, json, or jsonl.")
  var format: CompressOutputFormat = .table

  mutating func run() async throws {
    let store = LocalBackupStore()
    let manifest = try store.manifest(of: runID)
    if manifest.recordDeleted == true {
      throw LocalBackupError.runNotFound(runID)
    }
    if manifest.imported == true {
      throw CLIError.refused(
        "Run \(runID) was imported from another Mac; its originals are not on this Mac.")
    }

    let targetIndices = orderedUnique(index + file)
    for target in targetIndices
    where !manifest.entries.contains(where: { $0.index == target && $0.recordDeleted != true }) {
      throw LocalBackupError.entryNotFound(runID, target)
    }
    if !targetIndices.isEmpty,
      manifest.entries.contains(where: { targetIndices.contains($0.index) && $0.isInPhotos })
    {
      throw CLIError.refused("Images added to Photos cannot be compressed again from here.")
    }

    // Preserve existing placement unless an override flag is supplied.
    let replaced = manifest.entries.contains(where: \.replacedOriginal)
    let fallbackPlacement: LocalPlacement = replaced ? .default : .besideOriginals
    let placement = placementOptions.resolvePlacement(fallback: fallbackPlacement)
    try CompressPlacementOptions.validateDestinationFolders(in: placement)

    let activity = openActivity(subject: "Redo \(runID)")
    let settings = compression.settings(placement: placement)
    let streamFormat = format
    let results = try await LocalCompressor(store: store).redo(
      run: runID,
      settings: settings,
      indices: targetIndices.isEmpty ? nil : Set(targetIndices),
      activity: activity
    ) { _, result in
      if streamFormat != .json {
        print(CompressOutput.line(result, format: streamFormat))
      }
    }
    let totals = LocalCompressTotals(results)
    switch format {
    case .table, .jsonl:
      print(CompressOutput.summary(totals, runID: runID, format: format))
    case .json:
      print(
        try encodedJSON(
          CompressDocument(
            run: totals.compressed > 0 ? runID : nil, results: results, totals: totals)))
    }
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

  @Argument(help: ArgumentHelp("The run, as `compress history ls` lists it.", valueName: "run"))
  var runID: String

  @Option(name: .long, help: ArgumentHelp("Only this file of the run. Repeatable.", valueName: "index"))
  var index: [Int] = []

  @Option(name: .long, help: .hidden)
  var file: [Int] = []

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func run() throws {
    let compressor = LocalCompressor()
    let manifest = try compressor.store.manifest(of: runID)
    if manifest.imported == true {
      throw CLIError.refused(
        "Run \(runID) was imported from another Mac; its originals are not on this Mac.")
    }

    let targetIndices = orderedUnique(index + file)
    let results: [LocalRestoreResult]
    if targetIndices.isEmpty {
      results = try compressor.restore(run: runID)
    } else {
      for target in targetIndices where !manifest.entries.contains(where: { $0.index == target }) {
        throw LocalBackupError.entryNotFound(runID, target)
      }
      results = targetIndices.map { compressor.restore(LocalBackupRef(runID: runID, index: $0)) }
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
