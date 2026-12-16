import Foundation

/// One image of a compress run, as the history lists it: written,
/// skipped or failed, read from the run's manifest alone.
public struct LocalCompressHistoryImage: Identifiable, Hashable, Sendable {
  public enum Status: Hashable, Sendable {
    case compressed
    case skipped(String)
    case failed(String)
  }

  /// `<run>/<index>` for a recorded file, `<run>/u<n>` for one left as it was.
  public let id: String
  public let runID: String
  /// The file's place in the manifest; nil for a file left as it was.
  public let index: Int?
  /// The file's place in `manifest.unwritten`; nil for a manifest entry.
  public let unwrittenIndex: Int?
  public let original: URL
  public let output: URL?
  public let backup: URL?
  public let status: Status
  public let bytesBefore: Int
  public let bytesAfter: Int?
  /// The original was overwritten or removed.
  public let replacedOriginal: Bool
  public let restoredAt: Date?
  /// True when restored from a library backup; originals are on another Mac.
  public let isImported: Bool
  /// The name the copy was added to Photos under: there is no file of it,
  /// and nothing to restore.
  public var photosName: String? = nil

  public var isInPhotos: Bool { photosName != nil }

  public var name: String { original.lastPathComponent }

  public var ref: LocalBackupRef? { index.map { LocalBackupRef(runID: runID, index: $0) } }

  /// The written copy was saved beside an original that stays.
  public var isBeside: Bool { status == .compressed && !replacedOriginal && !isInPhotos }

  /// The file to show, open or copy: the copy while it is there, else the
  /// original.
  public var current: URL {
    if restoredAt == nil, let output { return output }
    return original
  }

  /// Where a thumbnail is read from: the copy, else the backup, else the
  /// original.
  public var thumbnailSource: URL {
    if restoredAt == nil, let output, FileManager.default.fileExists(atPath: output.path) {
      return output
    }
    if let backup, FileManager.default.fileExists(atPath: backup.path) { return backup }
    return original
  }

  /// Whole percent, negative for a saving.
  public var percent: Int? {
    guard status == .compressed, let bytesAfter, bytesBefore > 0 else { return nil }
    return Int((Double(bytesAfter - bytesBefore) / Double(bytesBefore) * 100).rounded())
  }

  /// The original can be put back: the copy is not restored yet and, for a
  /// replaced original, its backup is still there. Imported runs are never
  /// restorable.
  public var canRestore: Bool {
    guard !isImported, !isInPhotos, status == .compressed, restoredAt == nil, index != nil
    else { return false }
    guard replacedOriginal else { return true }
    return backup.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
  }

  /// Whether this image's backed-up original is still on disk.
  public var hasBackupFile: Bool {
    guard !isImported else { return false }
    return backup.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
  }

  /// The image was restored, its original was replaced, and its backup file
  /// is still on disk: offer Delete Backup.
  public var canDeleteBackup: Bool {
    guard !isImported, status == .compressed, restoredAt != nil, replacedOriginal, index != nil
    else { return false }
    return hasBackupFile
  }
}

/// A row of the history: one batch-window or command-line run, or one
/// day of drop-zone runs.
public struct LocalCompressHistoryRun: Identifiable, Hashable, Sendable {
  /// The run's id, or `day-yyyy-MM-dd` for a drop-zone day.
  public let id: String
  /// The backup runs behind the row, oldest first.
  public let runIDs: [String]
  /// Nil when neither the manifest nor the activity record says.
  public let source: LocalCompressSource?
  /// A drop-zone day: the row shows the day, not a time.
  public let isDay: Bool
  /// The newest run's time, for the order and the When column.
  public let date: Date
  /// The oldest run's time, from which originals expire.
  public let firstDate: Date
  public let images: [LocalCompressHistoryImage]
  /// When the copies of the originals were deleted; nil while any is kept.
  public let prunedAt: Date?
  /// Bytes of the copies of the originals still kept.
  public let originalsBytes: Int64
  /// True when every underlying run was imported from a library backup.
  public let isImported: Bool

  public var compressed: [LocalCompressHistoryImage] { images.filter { $0.status == .compressed } }

  public var bytesBefore: Int64 { compressed.reduce(0) { $0 + Int64($1.bytesBefore) } }
  public var bytesAfter: Int64 { compressed.reduce(0) { $0 + Int64($1.bytesAfter ?? $1.bytesBefore) } }

  /// Whole percent, negative for a saving; nil with nothing compressed.
  public var percent: Int? {
    guard bytesBefore > 0 else { return nil }
    return Int((Double(bytesAfter - bytesBefore) / Double(bytesBefore) * 100).rounded())
  }

  public var replacedCount: Int { compressed.filter(\.replacedOriginal).count }
  public var besideCount: Int { compressed.filter(\.isBeside).count }

  public var photosCount: Int { compressed.filter(\.isInPhotos).count }

  /// Every copy was saved beside an original that stays: there is no
  /// backup to keep or delete.
  public var isBesideOnly: Bool { replacedCount == 0 && besideCount > 0 }

  /// Every copy was added to Photos: there are no files.
  public var isPhotosOnly: Bool {
    photosCount > 0 && replacedCount == 0 && besideCount == 0
  }

  /// The copies of the replaced originals are gone.
  public var originalsDeleted: Bool {
    replacedCount > 0 && prunedAt != nil && originalsBytes == 0
  }

  /// The run was imported from a library backup and its originals are not on
  /// this Mac: visible, never restorable.
  public var originalsOnAnotherMac: Bool {
    isImported && replacedCount > 0 && prunedAt == nil && originalsBytes == 0
  }

  public var restorable: [LocalCompressHistoryImage] { images.filter(\.canRestore) }
  public var restorableReplaced: [LocalCompressHistoryImage] {
    images.filter { $0.replacedOriginal && $0.canRestore }
  }
  public var restorableBeside: [LocalCompressHistoryImage] {
    images.filter { $0.isBeside && $0.canRestore }
  }

  /// The copies of the originals, for Show Originals.
  public var backups: [URL] {
    compressed.compactMap(\.backup).filter { FileManager.default.fileExists(atPath: $0.path) }
  }
}

/// Reads compress runs from their manifests and groups them as the
/// history shows them: one row per run, the drop zone's by day, newest
/// first.
public enum LocalCompressHistory {
  /// - Parameter guessSource: For a manifest without a source: the best
  ///   guess from elsewhere (the activity record).
  public static func load(
    store: LocalBackupStore, calendar: Calendar = .current,
    guessSource: (String) -> LocalCompressSource? = { _ in nil }
  ) -> [LocalCompressHistoryRun] {
    let runs = store.runs()
    var singles: [LocalCompressHistoryRun] = []
    var days: [String: [(LocalBackupRun, LocalCompressManifest, [LocalCompressHistoryImage])]] = [:]
    for run in runs {
      guard !run.recordDeleted, let manifest = try? store.manifest(of: run.runID) else { continue }
      let images = Self.images(of: manifest)
      guard !images.isEmpty else { continue }
      let source = manifest.source ?? guessSource(run.runID)
      if source == .dropZone {
        days[dayKey(run.createdAt, calendar: calendar), default: []].append((run, manifest, images))
      } else {
        singles.append(
          LocalCompressHistoryRun(
            id: run.runID, runIDs: [run.runID], source: source, isDay: false,
            date: run.createdAt, firstDate: run.createdAt, images: images,
            prunedAt: manifest.prunedAt, originalsBytes: run.backupBytes,
            isImported: manifest.imported == true))
      }
    }
    for (day, members) in days {
      let sorted = members.sorted { $0.0.createdAt < $1.0.createdAt }
      let pruned = sorted.compactMap(\.1.prunedAt)
      let bytes = sorted.reduce(Int64(0)) { $0 + $1.0.backupBytes }
      let allImported = sorted.allSatisfy { $0.1.imported == true }
      singles.append(
        LocalCompressHistoryRun(
          id: "day-\(day)", runIDs: sorted.map(\.0.runID), source: .dropZone, isDay: true,
          date: sorted.last!.0.createdAt, firstDate: sorted.first!.0.createdAt,
          images: sorted.flatMap(\.2),
          prunedAt: bytes == 0 ? pruned.max() : nil, originalsBytes: bytes,
          isImported: allImported))
    }
    return singles.sorted { $0.date > $1.date || $0.date == $1.date && $0.id > $1.id }
  }

  /// `yyyy-MM-dd` in the calendar's time zone.
  public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  static func images(of manifest: LocalCompressManifest) -> [LocalCompressHistoryImage] {
    let isImported = manifest.imported == true
    var images: [LocalCompressHistoryImage] = manifest.entries.compactMap { entry in
      guard entry.recordDeleted != true else { return nil }
      let status: LocalCompressHistoryImage.Status
      if entry.isWritten {
        status = .compressed
      } else if let failure = entry.failure {
        status = .failed(failure)
      } else {
        return nil
      }
      return LocalCompressHistoryImage(
        id: "\(manifest.runID)/\(entry.index)", runID: manifest.runID, index: entry.index,
        unwrittenIndex: nil,
        original: url(entry.originalPath),
        output: entry.outputPath.map { URL(fileURLWithPath: $0) },
        backup: entry.backupPath.map { URL(fileURLWithPath: $0) }, status: status,
        bytesBefore: entry.originalSize, bytesAfter: entry.outputSize,
        replacedOriginal: entry.replacedOriginal, restoredAt: entry.restoredAt,
        isImported: isImported, photosName: entry.photosName)
    }
    for (number, file) in (manifest.unwritten ?? []).enumerated() {
      images.append(
        LocalCompressHistoryImage(
          id: "\(manifest.runID)/u\(number)", runID: manifest.runID, index: nil,
          unwrittenIndex: number,
          original: url(file.path), output: nil, backup: nil,
          status: file.failed ? .failed(file.reason) : .skipped(file.reason),
          bytesBefore: file.size, bytesAfter: nil, replacedOriginal: false, restoredAt: nil,
          isImported: isImported))
    }
    return images
  }

  /// A photo from Photos is recorded by its name alone; it is no file of the
  /// folder the app happens to run in.
  private static func url(_ path: String) -> URL {
    URL(fileURLWithPath: path.hasPrefix("/") ? path : "/\(path)")
  }
}
