import CatalogCore
import Foundation

// MARK: - Formatting helpers

enum CompressOutput {
  static func subject(_ urls: [URL]) -> String {
    urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items"
  }

  static func line(_ result: LocalCompressResult, format: CompressOutputFormat) -> String {
    switch format {
    case .jsonl:
      return compactJSON(CompressFileLine(result))
    case .json:
      return ""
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

  static func summary(
    _ totals: LocalCompressTotals, runID: String?, format: CompressOutputFormat
  ) -> String {
    switch format {
    case .jsonl:
      return compactJSON(CompressSummaryLine(totals: totals, run: runID))
    case .json:
      return ""
    case .table:
      var text = LocalCompressFormat.summary(totals)
      text += " · \(totals.compressed) compressed, \(totals.skipped) skipped, \(totals.failed) failed"
      if let runID, totals.compressed > 0 { text += "\nRun \(runID)" }
      return text
    }
  }

  static func historyListTable(_ runs: [CompressHistoryRunSummary]) -> String {
    guard !runs.isEmpty else { return "No compress runs." }
    return runs.map { item in
      let date = ISO8601DateFormatter.string(
        from: item.createdAt, timeZone: .current, formatOptions: [.withInternetDateTime])
      let source = item.source?.rawValue ?? "-"
      let originals = LocalCompressFormat.bytes(item.originalsBytes)
      return [
        item.runID,
        date,
        source,
        "\(item.files) files",
        "\(item.restorable) restorable",
        originals,
        item.status,
      ].joined(separator: "\t")
    }.joined(separator: "\n")
  }

  static func historyShowTable(_ detail: CompressHistoryShowDetail) -> String {
    let date = ISO8601DateFormatter.string(
      from: detail.createdAt, timeZone: .current, formatOptions: [.withInternetDateTime])
    let source = detail.source?.rawValue ?? "-"
    let countWord = detail.images.count == 1 ? "image" : "images"
    var header = "Run \(detail.runID) · \(date) · \(source) · \(detail.images.count) \(countWord)"
    if detail.originalsOnAnotherMac {
      header += " · imported (another Mac)"
    } else if detail.prunedAt != nil && detail.originalsBytes == 0 && detail.replacedCount > 0 {
      header += " · originals deleted"
    }
    var lines = [header]
    for image in detail.images {
      let indexLabel = image.index.map { "#\($0)" } ?? "-"
      let info: String
      switch image.status {
      case "compressed":
        var parts = [
          "\(LocalCompressFormat.bytes(Int64(image.bytesBefore))) → "
            + LocalCompressFormat.bytes(Int64(image.bytesAfter ?? image.bytesBefore))
        ]
        if let percent = LocalCompressFormat.percent(
          before: Int64(image.bytesBefore), after: Int64(image.bytesAfter ?? image.bytesBefore))
        {
          parts.append(percent)
        }
        if image.addedToPhotos {
          parts.append("added to Photos")
        } else if image.restoredAt != nil {
          parts.append("restored")
        } else if let output = image.output {
          parts.append(output == image.original ? "in place" : "→ \(output)")
        }
        info = parts.joined(separator: " · ")
      default:
        info = image.reason ?? "-"
      }
      lines.append([indexLabel, image.status, image.original, info].joined(separator: "\t"))
    }
    return lines.joined(separator: "\n")
  }

  static func historyPruneTable(
    dryRun: Bool, actions: [CompressPlannedPrune], prunedIDs: [String]
  ) -> String {
    guard !prunedIDs.isEmpty else {
      return dryRun ? "No runs to prune." : "No runs pruned."
    }
    let actionsByID = Dictionary(uniqueKeysWithValues: actions.map { ($0.run.runID, $0) })
    return prunedIDs.map { runID in
      if let item = actionsByID[runID] {
        return "\(runID)\t\(item.kind.rawValue)\t\(LocalCompressFormat.bytes(item.affectedBytes))"
      }
      return runID
    }.joined(separator: "\n")
  }

  static func compactJSON<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: (try? encoder.encode(value)) ?? Data("{}".utf8), as: UTF8.self)
  }
}

// MARK: - compress / compress redo documents

private enum CompressFileCodingKeys: String, CodingKey {
  case schema, source, outcome, reason, output, width, height, run, index
  case sourceBytes = "source_bytes"
  case outputBytes = "output_bytes"
  case sourceFormat = "source_format"
  case outputFormat = "output_format"
  case replacedOriginal = "replaced_original"
}

private extension KeyedEncodingContainer {
  mutating func encodeNullable<T: Encodable>(_ value: T?, forKey key: Key) throws {
    if let value {
      try encode(value, forKey: key)
    } else {
      try encodeNil(forKey: key)
    }
  }
}

struct CompressFileItemJSON: Encodable {
  let source: String
  /// compressed, skipped or failed.
  let outcome: String
  let reason: String?
  let output: String?
  let sourceBytes: Int
  let outputBytes: Int?
  let sourceFormat: String?
  let outputFormat: String?
  let width: Int?
  let height: Int?
  let replacedOriginal: Bool
  let run: String?
  let index: Int?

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

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CompressFileCodingKeys.self)
    try encodeFields(into: &container)
  }

  fileprivate func encodeFields(
    into container: inout KeyedEncodingContainer<CompressFileCodingKeys>
  ) throws {
    try container.encode(source, forKey: .source)
    try container.encode(outcome, forKey: .outcome)
    try container.encodeNullable(reason, forKey: .reason)
    try container.encodeNullable(output, forKey: .output)
    try container.encode(sourceBytes, forKey: .sourceBytes)
    try container.encodeNullable(outputBytes, forKey: .outputBytes)
    try container.encodeNullable(sourceFormat, forKey: .sourceFormat)
    try container.encodeNullable(outputFormat, forKey: .outputFormat)
    try container.encodeNullable(width, forKey: .width)
    try container.encodeNullable(height, forKey: .height)
    try container.encode(replacedOriginal, forKey: .replacedOriginal)
    try container.encodeNullable(run, forKey: .run)
    try container.encodeNullable(index, forKey: .index)
  }
}

struct CompressFileLine: Encodable {
  let schema = "pinax.compress.file.v1"
  private let item: CompressFileItemJSON

  init(_ result: LocalCompressResult) {
    self.item = CompressFileItemJSON(result)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CompressFileCodingKeys.self)
    try container.encode(schema, forKey: .schema)
    try item.encodeFields(into: &container)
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

struct CompressDocument: Encodable {
  struct Summary: Encodable {
    let files: Int
    let compressed: Int
    let skipped: Int
    let failed: Int
    let bytesBefore: Int64
    let bytesAfter: Int64

    init(_ totals: LocalCompressTotals) {
      files = totals.files
      compressed = totals.compressed
      skipped = totals.skipped
      failed = totals.failed
      bytesBefore = totals.bytesBefore
      bytesAfter = totals.bytesAfter
    }

    enum CodingKeys: String, CodingKey {
      case files, compressed, skipped, failed
      case bytesBefore = "bytes_before"
      case bytesAfter = "bytes_after"
    }
  }

  let schema = "pinax.compress.v1"
  @ExplicitNull var run: String?
  let files: [CompressFileItemJSON]
  let summary: Summary

  init(run: String?, results: [LocalCompressResult], totals: LocalCompressTotals) {
    self.run = run
    self.files = results.map(CompressFileItemJSON.init)
    self.summary = Summary(totals)
  }
}

// MARK: - compress restore document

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

// MARK: - compress history ls

struct CompressHistoryRunSummary {
  let runID: String
  let createdAt: Date
  let source: LocalCompressSource?
  let files: Int
  let backups: Int
  let restorable: Int
  let bytes: Int64
  let originalsBytes: Int64
  let prunedAt: Date?
  let imported: Bool
  let status: String

  init(run: LocalBackupRun, manifest: LocalCompressManifest?, guessedSource: LocalCompressSource?) {
    runID = run.runID
    createdAt = run.createdAt
    source = manifest?.source ?? guessedSource
    bytes = run.bytes
    originalsBytes = run.backupBytes
    prunedAt = manifest?.prunedAt ?? run.prunedAt
    let isImported = (manifest?.imported == true) || run.imported
    imported = isImported

    let written: [LocalCompressManifest.Entry]
    if let manifest {
      written = manifest.entries.filter { $0.recordDeleted != true && $0.isWritten }
      files = written.count
      backups = written.filter { entry in
        !isImported
          && (entry.backupPath.map { FileManager.default.fileExists(atPath: $0) } ?? false)
      }.count
      restorable = written.filter { entry in
        guard !isImported, !entry.isInPhotos, entry.restoredAt == nil else { return false }
        if !entry.replacedOriginal { return true }
        return entry.backupPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
      }.count
    } else {
      written = []
      files = run.files
      backups = isImported ? 0 : run.backups
      restorable = isImported ? 0 : run.restorable
    }

    let replacedCount = written.filter(\.replacedOriginal).count
    let photosCount = written.filter(\.isInPhotos).count
    let besideCount = written.count - replacedCount - photosCount
    if replacedCount > 0 && prunedAt != nil && originalsBytes == 0 {
      status = "originals_deleted"
    } else if photosCount > 0 && photosCount == written.count {
      status = "added_to_photos"
    } else if isImported {
      status = "another_mac"
    } else if replacedCount == 0 && besideCount > 0 {
      status = "beside_only"
    } else {
      status = "ok"
    }
  }
}

struct CompressHistoryListDocument: Encodable {
  let schema = "pinax.compress.history.v1"
  let root: String
  let runs: [Run]

  struct Run: Encodable {
    let run: String
    let createdAt: String
    @ExplicitNull var source: String?
    let files: Int
    let backups: Int
    let restorable: Int
    let bytes: Int64
    let originalsBytes: Int64
    @ExplicitNull var prunedAt: String?
    let imported: Bool

    enum CodingKeys: String, CodingKey {
      case run, source, files, backups, restorable, bytes, imported
      case createdAt = "created_at"
      case originalsBytes = "originals_bytes"
      case prunedAt = "pruned_at"
    }
  }

  init(root: String, runs: [CompressHistoryRunSummary]) {
    self.root = root
    let formatter = ISO8601DateFormatter()
    self.runs = runs.map {
      Run(
        run: $0.runID,
        createdAt: formatter.string(from: $0.createdAt),
        source: $0.source?.rawValue,
        files: $0.files,
        backups: $0.backups,
        restorable: $0.restorable,
        bytes: $0.bytes,
        originalsBytes: $0.originalsBytes,
        prunedAt: $0.prunedAt.map { formatter.string(from: $0) },
        imported: $0.imported)
    }
  }
}

// MARK: - compress history show

struct CompressHistoryShowDetail {
  struct ImageItem {
    let index: Int?
    let status: String
    let reason: String?
    let original: String
    let output: String?
    let bytesBefore: Int
    let bytesAfter: Int?
    let replacedOriginal: Bool
    let hasBackup: Bool
    let restoredAt: Date?
    let canRestore: Bool
    let canDeleteBackup: Bool
    let imported: Bool
    var addedToPhotos = false
  }

  let runID: String
  let createdAt: Date
  let source: LocalCompressSource?
  let prunedAt: Date?
  let imported: Bool
  let originalsOnAnotherMac: Bool
  let originalsBytes: Int64
  let replacedCount: Int
  let images: [ImageItem]

  init(store: LocalBackupStore, manifest: LocalCompressManifest, source: LocalCompressSource?) {
    runID = manifest.runID
    createdAt = manifest.createdAt
    self.source = source
    prunedAt = manifest.prunedAt
    let isImported = manifest.imported == true
    imported = isImported

    let filesDir = store.folder(of: manifest.runID).appendingPathComponent("files", isDirectory: true)
    let backupDirBytes = Self.directorySize(filesDir)
    originalsBytes = backupDirBytes

    var items: [ImageItem] = []
    var replaced = 0
    for entry in manifest.entries where entry.recordDeleted != true {
      let status: String
      let reason: String?
      let isCompressed: Bool
      if entry.isWritten {
        status = "compressed"
        reason = nil
        isCompressed = true
        if entry.replacedOriginal { replaced += 1 }
      } else if let failure = entry.failure {
        status = "failed"
        reason = failure
        isCompressed = false
      } else {
        continue
      }

      let hasBackup =
        !isImported
        && (entry.backupPath.map { FileManager.default.fileExists(atPath: $0) } ?? false)
      let canRestore =
        !isImported && isCompressed && !entry.isInPhotos && entry.restoredAt == nil
        && (!entry.replacedOriginal || hasBackup)
      let canDeleteBackup =
        !isImported && isCompressed && entry.restoredAt != nil && entry.replacedOriginal
        && hasBackup

      items.append(
        ImageItem(
          index: entry.index,
          status: status,
          reason: reason,
          original: entry.originalPath,
          output: entry.outputPath,
          bytesBefore: entry.originalSize,
          bytesAfter: entry.outputSize,
          replacedOriginal: entry.replacedOriginal,
          hasBackup: hasBackup,
          restoredAt: entry.restoredAt,
          canRestore: canRestore,
          canDeleteBackup: canDeleteBackup,
          imported: isImported,
          addedToPhotos: entry.isInPhotos))
    }

    for unwritten in manifest.unwritten ?? [] {
      items.append(
        ImageItem(
          index: nil,
          status: unwritten.failed ? "failed" : "skipped",
          reason: unwritten.reason,
          original: unwritten.path,
          output: nil,
          bytesBefore: unwritten.size,
          bytesAfter: nil,
          replacedOriginal: false,
          hasBackup: false,
          restoredAt: nil,
          canRestore: false,
          canDeleteBackup: false,
          imported: isImported))
    }

    replacedCount = replaced
    originalsOnAnotherMac =
      isImported && replaced > 0 && manifest.prunedAt == nil && backupDirBytes == 0
    images = items
  }

  private static func directorySize(_ folder: URL) -> Int64 {
    guard
      let enumerator = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
    else { return 0 }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
    }
    return total
  }
}

struct CompressHistoryShowDocument: Encodable {
  let schema = "pinax.compress.history-show.v1"
  let run: String
  let createdAt: String
  @ExplicitNull var source: String?
  @ExplicitNull var prunedAt: String?
  let imported: Bool
  let originalsOnAnotherMac: Bool
  let images: [Image]

  struct Image: Encodable {
    @ExplicitNull var index: Int?
    let status: String
    @ExplicitNull var reason: String?
    let original: String
    @ExplicitNull var output: String?
    let bytesBefore: Int
    @ExplicitNull var bytesAfter: Int?
    let replacedOriginal: Bool
    let hasBackup: Bool
    @ExplicitNull var restoredAt: String?
    let canRestore: Bool
    let canDeleteBackup: Bool
    let imported: Bool
    let addedToPhotos: Bool

    enum CodingKeys: String, CodingKey {
      case index, status, reason, original, output, imported
      case bytesBefore = "bytes_before"
      case bytesAfter = "bytes_after"
      case replacedOriginal = "replaced_original"
      case hasBackup = "has_backup"
      case restoredAt = "restored_at"
      case canRestore = "can_restore"
      case canDeleteBackup = "can_delete_backup"
      case addedToPhotos = "added_to_photos"
    }
  }

  enum CodingKeys: String, CodingKey {
    case schema, run, source, imported, images
    case createdAt = "created_at"
    case prunedAt = "pruned_at"
    case originalsOnAnotherMac = "originals_on_another_mac"
  }

  init(_ detail: CompressHistoryShowDetail) {
    let formatter = ISO8601DateFormatter()
    run = detail.runID
    createdAt = formatter.string(from: detail.createdAt)
    source = detail.source?.rawValue
    prunedAt = detail.prunedAt.map { formatter.string(from: $0) }
    imported = detail.imported
    originalsOnAnotherMac = detail.originalsOnAnotherMac
    images = detail.images.map {
      Image(
        index: $0.index,
        status: $0.status,
        reason: $0.reason,
        original: $0.original,
        output: $0.output,
        bytesBefore: $0.bytesBefore,
        bytesAfter: $0.bytesAfter,
        replacedOriginal: $0.replacedOriginal,
        hasBackup: $0.hasBackup,
        restoredAt: $0.restoredAt.map { formatter.string(from: $0) },
        canRestore: $0.canRestore,
        canDeleteBackup: $0.canDeleteBackup,
        imported: $0.imported,
        addedToPhotos: $0.addedToPhotos)
    }
  }
}

// MARK: - compress history rm, prune

struct CompressHistoryRemoveDocument: Encodable {
  let schema = "pinax.compress.history-rm.v1"
  let mode: String
  let dryRun: Bool
  let removed: [String]
  @ExplicitNull var indices: [Int]?
  let bytes: Int64

  enum CodingKeys: String, CodingKey {
    case schema, mode, removed, indices, bytes
    case dryRun = "dry_run"
  }
}

struct CompressHistoryPruneDocument: Encodable {
  let schema = "pinax.compress.history-prune.v1"
  let dryRun: Bool
  let olderThanSeconds: Int64
  let keepHistory: String
  let pruned: [String]
  let actions: [Action]

  struct Action: Encodable {
    let run: String
    let action: String
    let bytes: Int64
  }

  enum CodingKeys: String, CodingKey {
    case schema, pruned, actions
    case dryRun = "dry_run"
    case olderThanSeconds = "older_than_seconds"
    case keepHistory = "keep_history"
  }

  init(
    dryRun: Bool,
    olderThanSeconds: Int64,
    keepHistory: String,
    pruned: [String],
    actions: [CompressPlannedPrune]
  ) {
    self.dryRun = dryRun
    self.olderThanSeconds = olderThanSeconds
    self.keepHistory = keepHistory
    self.pruned = pruned
    let actionsByID = Dictionary(uniqueKeysWithValues: actions.map { ($0.run.runID, $0) })
    self.actions = pruned.map { runID in
      if let item = actionsByID[runID] {
        return Action(run: runID, action: item.kind.rawValue, bytes: item.affectedBytes)
      }
      return Action(run: runID, action: CompressPruneKind.deleteRun.rawValue, bytes: 0)
    }
  }
}
