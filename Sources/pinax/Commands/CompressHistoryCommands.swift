import ArgumentParser
import CatalogCore
import Foundation

struct CompressHistoryCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "history",
    abstract: "List, inspect, prune, or delete compress runs and their backups.",
    subcommands: [
      CompressHistoryListCommand.self,
      CompressHistoryShowCommand.self,
      CompressHistoryRemoveCommand.self,
      CompressHistoryPruneCommand.self,
    ],
    defaultSubcommand: CompressHistoryListCommand.self
  )
}

struct CompressBackupsCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "backups",
    abstract: "Alias for history.",
    shouldDisplay: false,
    subcommands: [CompressBackupsListCommand.self, CompressBackupsRemoveCommand.self],
    defaultSubcommand: CompressBackupsListCommand.self
  )
}

struct CompressHistoryListCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "ls",
    abstract: "List compress runs, newest first."
  )

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func run() throws {
    try CompressHistoryListOperations.run(format: format)
  }
}

struct CompressBackupsListCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "ls",
    abstract: "List compress runs, newest first."
  )

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func run() throws {
    try CompressHistoryListOperations.run(format: format)
  }
}

struct CompressHistoryShowCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "show",
    abstract: "Show every image in one compress run."
  )

  @Argument(help: ArgumentHelp("The run to inspect.", valueName: "run"))
  var runID: String

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func run() throws {
    let store = LocalBackupStore()
    let manifest = try store.manifest(of: runID)
    if manifest.recordDeleted == true {
      throw LocalBackupError.runNotFound(runID)
    }
    let guessed = loadGuessedCompressSources(whenNeeded: manifest.source == nil)
    let source = manifest.source ?? guessed[runID]
    let detail = CompressHistoryShowDetail(store: store, manifest: manifest, source: source)

    switch format {
    case .json:
      print(try encodedJSON(CompressHistoryShowDocument(detail)))
    case .table:
      print(CompressOutput.historyShowTable(detail))
    }
  }
}

struct CompressHistoryRemoveOptions: ParsableArguments {
  @Argument(help: "Runs to remove.")
  var runs: [String] = []

  @Flag(name: .long, help: "Target every visible compress run.")
  var all = false

  @Option(name: .long, help: ArgumentHelp("Only this file index of the run. Repeatable.", valueName: "index"))
  var index: [Int] = []

  @Option(name: .long, help: .hidden)
  var file: [Int] = []

  @Flag(name: .long, help: "Delete only the history record; keep backed-up originals until they expire.")
  var recordOnly = false

  @Flag(name: .long, help: "Move backed-up originals to the Trash and delete the history record.")
  var trash = false

  @Flag(name: .long, help: "Delete only the backed-up originals; keep the history record.")
  var keepRecord = false

  @Option(
    help: ArgumentHelp(
      "Delete every run older than this: 7d, 12h or 30m.", valueName: "age"))
  var olderThan: BackupAge?

  @Flag(name: .long, help: "Print what would be deleted without modifying disk.")
  var dryRun = false

  @Flag(name: .long, help: "Delete what the plan lists. This cannot be undone.")
  var confirm = false

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  var indices: [Int] { orderedUnique(index + file) }

  func validate() throws {
    let selectors = [!runs.isEmpty, all, olderThan != nil].filter { $0 }.count
    if selectors == 0 {
      throw ValidationError("Specify run IDs, --all or --older-than.")
    }
    if selectors > 1 {
      throw ValidationError("Pass only one of run IDs, --all and --older-than.")
    }
    if !indices.isEmpty && (runs.count != 1 || all || olderThan != nil) {
      throw ValidationError("--index requires a single run ID.")
    }
    let modes = [recordOnly, trash, keepRecord].filter { $0 }.count
    if modes > 1 {
      throw ValidationError("Pass only one of --record-only, --trash and --keep-record.")
    }
  }
}

struct CompressHistoryRemoveCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "rm",
    abstract: "Delete compress history records, backed-up originals, or both.",
    discussion: """
      Without --confirm the plan is printed and nothing changes (exit 77); \
      --dry-run prints the plan and exits 0.
      """
  )

  @OptionGroup var options: CompressHistoryRemoveOptions

  func run() throws {
    try CompressHistoryRemoveOperations.run(options: options)
  }
}

struct CompressBackupsRemoveCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "rm",
    abstract: "Delete compress runs and their backups.",
    discussion: """
      Without --confirm the plan is printed and nothing changes (exit 77); \
      --dry-run prints the plan and exits 0.
      """
  )

  @OptionGroup var options: CompressHistoryRemoveOptions

  func run() throws {
    try CompressHistoryRemoveOperations.run(options: options)
  }
}

struct CompressHistoryPruneCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "prune",
    abstract: "Prune expired backups and history records per Settings or overrides."
  )

  @Option(
    help: ArgumentHelp(
      "Delete originals older than this: 7d, 12h or 30m (default from Settings).",
      valueName: "age"))
  var olderThan: BackupAge?

  @Option(
    name: .long,
    help: "History retention after originals are deleted (default from Settings).")
  var keepHistory: LocalHistoryRetention?

  @Flag(name: .long, help: "Compute which runs would be pruned without changing disk.")
  var dryRun = false

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  func run() throws {
    let defaults = LocalCompressDefaults.load()
    let age = olderThan?.seconds ?? defaults.retention
    let retention = keepHistory ?? defaults.historyRetention
    let store = LocalBackupStore()
    let now = Date()
    let planned = CompressPrunePlanner.plan(
      store: store, olderThan: age, historyRetention: retention, now: now)
    let prunedIDs: [String]
    if dryRun {
      prunedIDs = planned.map(\.run.runID)
    } else {
      prunedIDs = store.prune(olderThan: age, historyRetention: retention, now: now)
    }

    switch format {
    case .json:
      print(
        try encodedJSON(
          CompressHistoryPruneDocument(
            dryRun: dryRun,
            olderThanSeconds: Int64(age.rounded()),
            keepHistory: retention.cliName,
            pruned: prunedIDs,
            actions: planned)))
    case .table:
      print(CompressOutput.historyPruneTable(dryRun: dryRun, actions: planned, prunedIDs: prunedIDs))
    }
    if dryRun {
      FileHandle.standardError.write(Data("Dry run: nothing was changed.\n".utf8))
    }
  }
}

// MARK: - Shared Operations & Planning

enum CompressHistoryListOperations {
  static func run(format: OutputFormat, store: LocalBackupStore = LocalBackupStore()) throws {
    let visibleRuns = store.runs().filter { !$0.recordDeleted }
    var manifests: [String: LocalCompressManifest] = [:]
    var needsSourceGuess = false
    for run in visibleRuns {
      if let manifest = try? store.manifest(of: run.runID) {
        manifests[run.runID] = manifest
        if manifest.source == nil { needsSourceGuess = true }
      } else {
        needsSourceGuess = true
      }
    }
    let guessed = loadGuessedCompressSources(whenNeeded: needsSourceGuess)
    let summaries = visibleRuns.map { run in
      CompressHistoryRunSummary(
        run: run,
        manifest: manifests[run.runID],
        guessedSource: guessed[run.runID])
    }
    switch format {
    case .json:
      print(try encodedJSON(CompressHistoryListDocument(root: store.root.path, runs: summaries)))
    case .table:
      print(CompressOutput.historyListTable(summaries))
    }
  }
}

enum CompressHistoryRemoveMode: String {
  case delete
  case recordOnly = "record_only"
  case trash
  case keepRecord = "keep_record"

  init(options: CompressHistoryRemoveOptions) {
    if options.recordOnly {
      self = .recordOnly
    } else if options.trash {
      self = .trash
    } else if options.keepRecord {
      self = .keepRecord
    } else {
      self = .delete
    }
  }

  var planTitle: String {
    switch self {
    case .delete: "delete runs and backed-up originals"
    case .recordOnly: "delete history records only (keep backed-up originals until expiry)"
    case .trash: "move backed-up originals to Trash and delete history records"
    case .keepRecord: "delete backed-up originals only (keep history records)"
    }
  }

  var confirmedVerb: String {
    switch self {
    case .delete: "Deleted"
    case .recordOnly: "Deleted record"
    case .trash: "Trashed originals and deleted"
    case .keepRecord: "Deleted originals (kept record)"
    }
  }
}

struct CompressHistoryRemoveReport {
  let output: String
  let note: String?
  let failure: CLIError?
}

enum CompressHistoryRemoveOperations {
  static func run(
    options: CompressHistoryRemoveOptions,
    store: LocalBackupStore = LocalBackupStore(),
    trash: (URL) throws -> Void = LocalCompressor.moveToTrash,
    now: Date = Date()
  ) throws {
    let report = try perform(options: options, store: store, trash: trash, now: now)
    print(report.output)
    if let note = report.note {
      FileHandle.standardError.write(Data((note + "\n").utf8))
    }
    if let failure = report.failure { throw failure }
  }

  static func perform(
    options: CompressHistoryRemoveOptions,
    store: LocalBackupStore = LocalBackupStore(),
    trash: (URL) throws -> Void = LocalCompressor.moveToTrash,
    now: Date = Date()
  ) throws -> CompressHistoryRemoveReport {
    let mode = CompressHistoryRemoveMode(options: options)
    let actionMode: DeleteMode = options.dryRun ? .dryRun : options.confirm ? .confirmed : .unconfirmed
    let indices = options.indices

    if !indices.isEmpty {
      return try performForIndices(
        runID: options.runs[0],
        indices: indices,
        mode: mode,
        actionMode: actionMode,
        format: options.format,
        store: store,
        trash: trash,
        now: now)
    }

    let targets: [LocalBackupRun]
    let affectedBytes: Int64
    var removedIDs: [String] = []

    if let olderThan = options.olderThan {
      let age = olderThan.seconds
      switch mode {
      case .delete, .keepRecord:
        let retention: LocalHistoryRetention = mode == .keepRecord ? .forever : .withOriginals
        let planned = CompressPrunePlanner.plan(
          store: store, olderThan: age, historyRetention: retention, now: now)
        targets = planned.map(\.run)
        affectedBytes = planned.reduce(0) { $0 + $1.affectedBytes }
        if actionMode == .confirmed {
          removedIDs = store.prune(olderThan: age, historyRetention: retention, now: now)
        } else {
          removedIDs = targets.map(\.runID)
        }
      case .recordOnly, .trash:
        let cutoff = now.addingTimeInterval(-age)
        targets = store.runs().filter { !$0.recordDeleted && $0.createdAt < cutoff }
        affectedBytes = totalBytes(for: targets, mode: mode)
        if actionMode == .confirmed {
          for run in targets {
            try executeRun(run.runID, mode: mode, store: store, trash: trash, now: now)
          }
        }
        removedIDs = targets.map(\.runID)
      }
    } else if options.all {
      targets = store.runs().filter { !$0.recordDeleted }
      affectedBytes = totalBytes(for: targets, mode: mode)
      if actionMode == .confirmed {
        for run in targets {
          try executeRun(run.runID, mode: mode, store: store, trash: trash, now: now)
        }
      }
      removedIDs = targets.map(\.runID)
    } else {
      let byID = Dictionary(uniqueKeysWithValues: store.runs().map { ($0.runID, $0) })
      var resolved: [LocalBackupRun] = []
      for runID in orderedUnique(options.runs) {
        let manifest = try store.manifest(of: runID)
        if manifest.recordDeleted == true {
          throw LocalBackupError.runNotFound(runID)
        }
        if let run = byID[runID] {
          resolved.append(run)
        }
      }
      targets = resolved
      affectedBytes = totalBytes(for: targets, mode: mode)
      if actionMode == .confirmed {
        for run in targets {
          try executeRun(run.runID, mode: mode, store: store, trash: trash, now: now)
        }
      }
      removedIDs = targets.map(\.runID)
    }

    if removedIDs.isEmpty {
      let output: String
      switch options.format {
      case .json:
        output = try encodedJSON(
          CompressHistoryRemoveDocument(
            mode: mode.rawValue,
            dryRun: options.dryRun,
            removed: [],
            indices: nil,
            bytes: 0))
      case .table:
        output = "No runs deleted."
      }
      return CompressHistoryRemoveReport(
        output: output,
        note: options.dryRun ? "Dry run: nothing was deleted." : nil,
        failure: nil)
    }

    return try finishReport(
      mode: mode,
      actionMode: actionMode,
      format: options.format,
      removed: removedIDs,
      indices: nil,
      bytes: affectedBytes,
      planRows: {
        targets.map { run in
          "\(run.runID)\t\(run.files) files\t\(LocalCompressFormat.bytes(bytesForRun(run, mode: mode)))"
        }
      },
      confirmedOutput: {
        removedIDs.map { "\(mode.confirmedVerb) \($0)" }.joined(separator: "\n")
      })
  }

  private static func performForIndices(
    runID: String,
    indices: [Int],
    mode: CompressHistoryRemoveMode,
    actionMode: DeleteMode,
    format: OutputFormat,
    store: LocalBackupStore,
    trash: (URL) throws -> Void,
    now: Date
  ) throws -> CompressHistoryRemoveReport {
    let manifest = try store.manifest(of: runID)
    if manifest.recordDeleted == true {
      throw LocalBackupError.runNotFound(runID)
    }
    var selectedEntries: [LocalCompressManifest.Entry] = []
    for targetIndex in indices {
      guard
        let entry = manifest.entries.first(where: {
          $0.index == targetIndex && $0.recordDeleted != true
        })
      else {
        throw LocalBackupError.entryNotFound(runID, targetIndex)
      }
      selectedEntries.append(entry)
    }

    let affectedBytes: Int64 =
      mode == .recordOnly
      ? 0
      : selectedEntries.reduce(Int64(0)) { total, entry in
        total + backupFileSize(entry.backupPath)
      }

    if actionMode == .confirmed {
      for targetIndex in indices {
        let ref = LocalBackupRef(runID: runID, index: targetIndex)
        switch mode {
        case .delete: try store.deleteImageAndOriginal(ref, now: now)
        case .recordOnly: try store.deleteImageRecord(ref)
        case .trash: try store.trashImageOriginalAndDelete(ref, trash: trash, now: now)
        case .keepRecord: try store.deleteBackup(of: ref, now: now)
        }
      }
    }

    return try finishReport(
      mode: mode,
      actionMode: actionMode,
      format: format,
      removed: [runID],
      indices: indices,
      bytes: affectedBytes,
      planRows: {
        selectedEntries.map { entry in
          let size = mode == .recordOnly ? Int64(0) : backupFileSize(entry.backupPath)
          return "\(runID)#\(entry.index)\t\(entry.originalPath)\t\(LocalCompressFormat.bytes(size))"
        }
      },
      confirmedOutput: {
        let indexList = indices.map(String.init).joined(separator: ", ")
        return "\(mode.confirmedVerb) \(runID) (indices: \(indexList))"
      })
  }

  private static func finishReport(
    mode: CompressHistoryRemoveMode,
    actionMode: DeleteMode,
    format: OutputFormat,
    removed: [String],
    indices: [Int]?,
    bytes: Int64,
    planRows: () -> [String],
    confirmedOutput: () -> String
  ) throws -> CompressHistoryRemoveReport {
    let isDry = actionMode != .confirmed
    let output: String
    switch format {
    case .json:
      output = try encodedJSON(
        CompressHistoryRemoveDocument(
          mode: mode.rawValue,
          dryRun: isDry,
          removed: removed,
          indices: indices,
          bytes: bytes))
    case .table:
      output =
        isDry
        ? (["Plan: \(mode.planTitle)"] + planRows()).joined(separator: "\n")
        : confirmedOutput()
    }
    let note = actionMode == .dryRun ? "Dry run: nothing was deleted." : nil
    let failure =
      actionMode == .unconfirmed
      ? CLIError.refused("Nothing was deleted. Pass --confirm to proceed.") : nil
    return CompressHistoryRemoveReport(output: output, note: note, failure: failure)
  }

  private static func executeRun(
    _ runID: String,
    mode: CompressHistoryRemoveMode,
    store: LocalBackupStore,
    trash: (URL) throws -> Void,
    now: Date
  ) throws {
    switch mode {
    case .delete: try store.delete(runID)
    case .recordOnly: try store.deleteRecord(runID)
    case .trash: try store.trashOriginalsAndDelete(runID, trash: trash)
    case .keepRecord: try store.deleteOriginals(runID, now: now)
    }
  }

  private static func bytesForRun(_ run: LocalBackupRun, mode: CompressHistoryRemoveMode) -> Int64 {
    switch mode {
    case .delete: return run.bytes
    case .trash, .keepRecord: return run.backupBytes
    case .recordOnly: return run.backupBytes == 0 ? run.bytes : 0
    }
  }

  private static func totalBytes(
    for runs: [LocalBackupRun], mode: CompressHistoryRemoveMode
  ) -> Int64 {
    runs.reduce(0) { $0 + bytesForRun($1, mode: mode) }
  }

  private static func backupFileSize(_ path: String?) -> Int64 {
    guard let path,
      let attrs = try? FileManager.default.attributesOfItem(atPath: path),
      let size = attrs[.size] as? NSNumber
    else { return 0 }
    return size.int64Value
  }
}

enum CompressPruneKind: String, Encodable {
  case deleteRun = "delete_run"
  case deleteOriginals = "delete_originals"
}

struct CompressPlannedPrune {
  let run: LocalBackupRun
  let kind: CompressPruneKind

  var affectedBytes: Int64 {
    kind == .deleteRun ? run.bytes : run.backupBytes
  }
}

enum CompressPrunePlanner {
  /// Mirrors `LocalBackupStore.prune(olderThan:historyRetention:now:)` without modifying disk.
  static func plan(
    store: LocalBackupStore,
    olderThan age: TimeInterval,
    historyRetention: LocalHistoryRetention,
    now: Date = Date()
  ) -> [CompressPlannedPrune] {
    let cutoff = now.addingTimeInterval(-age)
    var planned: [CompressPlannedPrune] = []
    for run in store.runs() {
      let hasFiles = FileManager.default.fileExists(atPath: run.filesFolder.path)
      if hasFiles {
        guard run.createdAt < cutoff else { continue }
        if run.recordDeleted || historyRetention == .withOriginals {
          planned.append(CompressPlannedPrune(run: run, kind: .deleteRun))
        } else if let duration = historyRetention.duration,
          run.createdAt < now.addingTimeInterval(-(age + duration))
        {
          planned.append(CompressPlannedPrune(run: run, kind: .deleteRun))
        } else {
          planned.append(CompressPlannedPrune(run: run, kind: .deleteOriginals))
        }
      } else {
        if run.recordDeleted {
          planned.append(CompressPlannedPrune(run: run, kind: .deleteRun))
          continue
        }
        guard let duration = historyRetention.duration else { continue }
        if historyRetention == .withOriginals {
          if run.createdAt < cutoff {
            planned.append(CompressPlannedPrune(run: run, kind: .deleteRun))
          }
        } else if let prunedAt = run.prunedAt {
          if now.timeIntervalSince(prunedAt) >= duration {
            planned.append(CompressPlannedPrune(run: run, kind: .deleteRun))
          }
        } else if run.createdAt < now.addingTimeInterval(-(age + duration)) {
          planned.append(CompressPlannedPrune(run: run, kind: .deleteRun))
        }
      }
    }
    return planned
  }
}
