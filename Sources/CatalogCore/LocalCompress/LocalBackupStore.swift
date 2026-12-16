import Darwin
import Foundation

/// Points at one file of one compress run, for restoring or redoing it
/// later, after the card is gone or the app has restarted.
public struct LocalBackupRef: Hashable, Codable, Sendable {
  public let runID: String
  /// The file's place in the run's manifest.
  public let index: Int

  public init(runID: String, index: Int) {
    self.runID = runID
    self.index = index
  }
}

/// Where a compress run was started.
public enum LocalCompressSource: String, CaseIterable, Codable, Hashable, Sendable {
  case dropZone = "drop_zone"
  case batchWindow = "batch_window"
  case commandLine = "command_line"

  /// `Drop zone`, `Batch window`, `Command line`.
  public var title: String {
    switch self {
    case .dropZone: return "Drop zone"
    case .batchWindow: return "Batch window"
    case .commandLine: return "Command line"
    }
  }
}

/// How long a compress run's record stays after its originals are deleted.
public enum LocalHistoryRetention: String, CaseIterable, Codable, Hashable, Sendable {
  case withOriginals = "with_originals"
  case oneWeek = "7d"
  case ninetyDays = "90d"
  case oneYear = "365d"
  case forever = "forever"

  public static let `default`: LocalHistoryRetention = .ninetyDays

  public var label: String {
    switch self {
    case .withOriginals: return "With originals"
    case .oneWeek: return "1 week"
    case .ninetyDays: return "90 days"
    case .oneYear: return "1 year"
    case .forever: return "Forever"
    }
  }

  /// Seconds after originals are deleted, or nil for `.forever`.
  public var duration: TimeInterval? {
    switch self {
    case .withOriginals: return 0
    case .oneWeek: return 7 * 86_400
    case .ninetyDays: return 90 * 86_400
    case .oneYear: return 365 * 86_400
    case .forever: return nil
    }
  }
}

/// One run's record of what it wrote, kept in `<root>/<run>/manifest.json`.
/// It is written before an original is touched and again after each file.
public struct LocalCompressManifest: Codable, Equatable, Sendable {
  public static let currentVersion = 1

  public var version: Int
  public var runID: String
  public var createdAt: Date
  public var entries: [Entry]
  /// `drop_zone`, `batch_window` or `command_line`; absent in manifests
  /// written before it was recorded, and kept as a string so a value this
  /// version does not know still reads.
  public var sourceName: String?
  /// When the copies of the originals were deleted; the manifest stays so
  /// the run is still listed.
  public var prunedAt: Date?
  /// The files the run left as they were: skipped, or failed before
  /// anything was recorded for them.
  public var unwritten: [Unwritten]?
  /// True when restored from a library backup; originals are on another Mac.
  public var imported: Bool?
  /// True when the user deleted the history record while originals stay
  /// until they expire.
  public var recordDeleted: Bool?
  /// What the run compressed with; absent in manifests written before it
  /// was recorded. Entries redone later carry their own.
  public var parameters: LocalCompressParameters?

  public init(
    version: Int = LocalCompressManifest.currentVersion, runID: String, createdAt: Date,
    entries: [Entry], source: LocalCompressSource? = nil, prunedAt: Date? = nil,
    unwritten: [Unwritten]? = nil, imported: Bool? = nil, recordDeleted: Bool? = nil,
    parameters: LocalCompressParameters? = nil
  ) {
    self.version = version
    self.runID = runID
    self.createdAt = createdAt
    self.entries = entries
    self.sourceName = source?.rawValue
    self.prunedAt = prunedAt
    self.unwritten = unwritten
    self.imported = imported
    self.recordDeleted = recordDeleted
    self.parameters = parameters
  }

  /// Nil for a manifest without one, or with a value this version does
  /// not know.
  public var source: LocalCompressSource? { sourceName.flatMap(LocalCompressSource.init(rawValue:)) }

  enum CodingKeys: String, CodingKey {
    case version, runID, createdAt, entries, prunedAt, unwritten, imported, recordDeleted, parameters
    case sourceName = "source"
  }

  /// A file the run did not write.
  public struct Unwritten: Codable, Equatable, Sendable {
    public var path: String
    public var size: Int
    /// Failed rather than skipped.
    public var failed: Bool
    /// `not_smaller`, `already_compressed`…; nil for a failure.
    public var code: String?
    /// `Not smaller`, or the failure's message.
    public var reason: String

    public init(path: String, size: Int, failed: Bool, code: String?, reason: String) {
      self.path = path
      self.size = size
      self.failed = failed
      self.code = code
      self.reason = reason
    }
  }

  public struct Entry: Codable, Equatable, Sendable {
    public var index: Int
    public var originalPath: String
    /// The verified copy of the original; nil when the original was left
    /// in place and needs none.
    public var backupPath: String?
    public var originalSHA256: String
    public var originalSize: Int
    public var originalCreated: Date?
    public var originalModified: Date?
    /// Nil until the copy is written.
    public var outputPath: String?
    public var outputSHA256: String?
    public var outputSize: Int?
    /// Whether the original was overwritten or removed.
    public var replacedOriginal: Bool
    public var restoredAt: Date?
    /// Why the file was not written, when it failed after being recorded.
    public var failure: String?
    /// True when the user deleted this image's record while its original stays
    /// until expiry.
    public var recordDeleted: Bool?
    /// What this copy was made with; absent before it was recorded.
    public var parameters: LocalCompressParameters?
    /// The name the copy was added to Photos under. Such an entry has no
    /// `outputPath`: there is no file to restore, and versions that do not
    /// know this field leave the entry out.
    public var photosName: String?

    public var isInPhotos: Bool { photosName != nil }
    /// The copy was written, to a file or into Photos.
    public var isWritten: Bool { outputPath != nil || isInPhotos }
    public var hasBackup: Bool { backupPath != nil }
  }
}

/// A run as `backups ls` and the backup list show it.
public struct LocalBackupRun: Hashable, Sendable {
  public let runID: String
  public let createdAt: Date
  /// Files the run wrote.
  public let files: Int
  /// Files with a copy of their original.
  public let backups: Int
  /// Files not restored yet.
  public let restorable: Int
  /// Bytes of the run's folder, clones counted whole.
  public let bytes: Int64
  /// Bytes of the originals' copies alone, in `filesFolder`.
  public let backupBytes: Int64
  public let folder: URL
  /// When the copies of the originals were deleted, if they were.
  public var prunedAt: Date? = nil
  /// True when restored from a library backup.
  public var imported: Bool = false
  /// True when the user deleted the record while originals stay until expiry.
  public var recordDeleted: Bool = false

  /// Where the copies of the originals are; a run that left every
  /// original in place has none.
  public var filesFolder: URL { LocalBackupStore.filesFolder(in: folder) }
}

public enum LocalBackupError: Error, Equatable, CustomStringConvertible {
  case runNotFound(String)
  case entryNotFound(String, Int)
  case unreadableManifest(String)
  /// The copy did not read back the same as the original.
  case backupMismatch(path: String)

  public var description: String {
    switch self {
    case .runNotFound(let run): return "No compress run \(run)."
    case .entryNotFound(let run, let index): return "Run \(run) has no file \(index)."
    case .unreadableManifest(let run): return "The record of run \(run) cannot be read."
    case .backupMismatch(let path): return "The backup of \(path) did not match the original."
    }
  }
}

/// The originals compress runs back up, one folder per run under
/// `Originals/`, and their manifests.
public struct LocalBackupStore: Sendable {
  public let root: URL

  public init(root: URL = LocalBackupStore.defaultRoot()) {
    self.root = root
  }

  /// `PINAX_ORIGINALS_DIR` when set, else
  /// `~/Library/Application Support/tech.gitkeniwo.pinax/Originals/`.
  public static func defaultRoot(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    if let value = environment["PINAX_ORIGINALS_DIR"], !value.isEmpty {
      return URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
    }
    return home.appendingPathComponent(
      "Library/Application Support/tech.gitkeniwo.pinax/Originals", isDirectory: true)
  }

  /// `20261211-093828-a1b2`: local time and four random hex digits.
  public static func newRunID(now: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let suffix = String(format: "%04x", UInt16.random(in: 0...UInt16.max))
    return "\(formatter.string(from: now))-\(suffix)"
  }

  public func folder(of runID: String) -> URL {
    root.appendingPathComponent(runID, isDirectory: true)
  }

  func manifestURL(of runID: String) -> URL {
    folder(of: runID).appendingPathComponent("manifest.json")
  }

  // MARK: Manifests

  public func manifest(of runID: String) throws -> LocalCompressManifest {
    guard Self.isRunID(runID) else { throw LocalBackupError.runNotFound(runID) }
    let url = manifestURL(of: runID)
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw LocalBackupError.runNotFound(runID)
    }
    do {
      return try Self.decoder.decode(LocalCompressManifest.self, from: Data(contentsOf: url))
    } catch {
      throw LocalBackupError.unreadableManifest(runID)
    }
  }

  /// Writes the manifest whole, through a temporary file and a rename.
  func write(_ manifest: LocalCompressManifest) throws {
    let folder = folder(of: manifest.runID)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let data = try Self.encoder.encode(manifest)
    try data.write(to: manifestURL(of: manifest.runID), options: .atomic)
  }

  // MARK: Backups

  /// Clones `original` into the run's folder (a full copy across volumes)
  /// and reads the copy back. Throws, leaving no copy, unless it hashes to
  /// `sha256`.
  func backUp(_ original: URL, runID: String, index: Int, sha256: String) throws -> URL {
    let folder = Self.filesFolder(in: folder(of: runID))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let backup = folder.appendingPathComponent("\(index)-\(original.lastPathComponent)")
    try? FileManager.default.removeItem(at: backup)
    try Self.cloneOrCopy(original, to: backup)
    LocalCompressHooks.current.afterBackup?(backup)
    guard (try? Hashing.sha256(ofFileAt: backup)) == sha256 else {
      try? FileManager.default.removeItem(at: backup)
      throw LocalBackupError.backupMismatch(path: original.path)
    }
    return backup
  }

  /// APFS `clonefile`; a plain copy when the volumes differ or cloning is
  /// not supported.
  static func cloneOrCopy(_ source: URL, to destination: URL) throws {
    let result = source.withUnsafeFileSystemRepresentation { from in
      destination.withUnsafeFileSystemRepresentation { to in
        clonefile(from!, to!, UInt32(CLONE_NOFOLLOW))
      }
    }
    if result == 0 { return }
    let code = errno
    guard code == EXDEV || code == ENOTSUP || code == EPERM || code == EINVAL else {
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    try FileManager.default.copyItem(at: source, to: destination)
  }

  // MARK: Listing and removal

  /// Every run with a readable manifest, newest first.
  public func runs() -> [LocalBackupRun] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    return names.filter(Self.isRunID).compactMap { name in
      guard let manifest = try? manifest(of: name) else { return nil }
      let written = manifest.entries.filter(\.isWritten)
      return LocalBackupRun(
        runID: name,
        createdAt: manifest.createdAt,
        files: written.count,
        backups: written.filter(\.hasBackup).count,
        restorable: written.filter { $0.outputPath != nil && $0.restoredAt == nil }.count,
        bytes: Self.size(of: folder(of: name)),
        backupBytes: Self.size(of: Self.filesFolder(in: folder(of: name))),
        folder: folder(of: name), prunedAt: manifest.prunedAt,
        imported: manifest.imported == true, recordDeleted: manifest.recordDeleted == true)
    }
    .sorted { $0.createdAt > $1.createdAt || $0.createdAt == $1.createdAt && $0.runID > $1.runID }
  }

  static func filesFolder(in runFolder: URL) -> URL {
    runFolder.appendingPathComponent("files", isDirectory: true)
  }

  /// Deletes one run's folder: its backups and its manifest.
  public func delete(_ runID: String) throws {
    guard Self.isRunID(runID) else { throw LocalBackupError.runNotFound(runID) }
    let folder = folder(of: runID)
    guard FileManager.default.fileExists(atPath: folder.path) else {
      throw LocalBackupError.runNotFound(runID)
    }
    try FileManager.default.removeItem(at: folder)
  }

  /// Deletes one run's copies of the originals and records when, keeping
  /// its manifest so the run stays in the history. Nothing to delete
  /// leaves the manifest as it is.
  public func deleteOriginals(_ runID: String, now: Date = Date()) throws {
    var manifest = try manifest(of: runID)
    let files = Self.filesFolder(in: folder(of: runID))
    guard FileManager.default.fileExists(atPath: files.path) else { return }
    try FileManager.default.removeItem(at: files)
    if manifest.prunedAt == nil {
      manifest.prunedAt = now
      try write(manifest)
    }
  }

  /// Every visible manifest for library backup export, newest first.
  /// Excludes runs and entries whose records were deleted.
  public func allManifests() -> [LocalCompressManifest] {
    runs().compactMap { run in
      guard !run.recordDeleted, var manifest = try? manifest(of: run.runID) else { return nil }
      manifest.entries.removeAll { $0.recordDeleted == true }
      let hasWritten = manifest.entries.contains { $0.isWritten || $0.failure != nil }
      let hasUnwritten = !(manifest.unwritten ?? []).isEmpty
      guard hasWritten || hasUnwritten else { return nil }
      return manifest
    }
  }

  /// Imports history records from a library backup. Never writes into or over
  /// an existing run folder (keeping the local one on a run-id collision) and
  /// strips backup paths so imported runs are never restorable on this Mac.
  @discardableResult
  public func importManifests(_ manifests: [LocalCompressManifest]) throws -> Int {
    var count = 0
    for source in manifests {
      guard Self.isRunID(source.runID) else { continue }
      let destination = folder(of: source.runID)
      guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
      var copy = source
      copy.imported = true
      copy.recordDeleted = nil
      for index in copy.entries.indices {
        copy.entries[index].backupPath = nil
        copy.entries[index].recordDeleted = nil
      }
      try write(copy)
      count += 1
    }
    return count
  }

  /// Deletes the backed-up original for one entry in a run, keeping the
  /// manifest record. If no backup files remain, removes `files/` and records
  /// `prunedAt`.
  public func deleteBackup(of ref: LocalBackupRef, now: Date = Date()) throws {
    var manifest = try manifest(of: ref.runID)
    guard let position = manifest.entries.firstIndex(where: { $0.index == ref.index }) else {
      throw LocalBackupError.entryNotFound(ref.runID, ref.index)
    }
    if let backupPath = manifest.entries[position].backupPath {
      try removeBackupFileIfInsideRun(backupPath, runID: ref.runID)
      manifest.entries[position].backupPath = nil
    }
    cleanupEmptyFilesFolder(runID: ref.runID, manifest: &manifest, now: now)
    try write(manifest)
  }

  /// Deletes a run's history record while leaving its backed-up originals
  /// until they expire. If the run has no originals left, deletes the folder.
  public func deleteRecord(_ runID: String) throws {
    var manifest = try manifest(of: runID)
    let files = Self.filesFolder(in: folder(of: runID))
    if Self.hasFiles(in: files) {
      manifest.recordDeleted = true
      try write(manifest)
    } else {
      try delete(runID)
    }
  }

  /// Moves a run's backed-up originals to the Trash and deletes its record.
  public func trashOriginalsAndDelete(
    _ runID: String, trash: (URL) throws -> Void = LocalCompressor.moveToTrash
  ) throws {
    guard Self.isRunID(runID) else { throw LocalBackupError.runNotFound(runID) }
    let runFolder = folder(of: runID)
    guard FileManager.default.fileExists(atPath: runFolder.path) else {
      throw LocalBackupError.runNotFound(runID)
    }
    let files = Self.filesFolder(in: runFolder)
    if let names = try? FileManager.default.contentsOfDirectory(atPath: files.path) {
      for name in names {
        try trash(files.appendingPathComponent(name))
      }
    }
    try delete(runID)
  }

  /// Deletes one image's history record, keeping its backed-up original until
  /// the run expires.
  public func deleteImageRecord(_ ref: LocalBackupRef) throws {
    var manifest = try manifest(of: ref.runID)
    guard let position = manifest.entries.firstIndex(where: { $0.index == ref.index }) else {
      throw LocalBackupError.entryNotFound(ref.runID, ref.index)
    }
    let hasBackup = manifest.entries[position].backupPath.map {
      FileManager.default.fileExists(atPath: $0)
    } ?? false
    if hasBackup {
      manifest.entries[position].recordDeleted = true
    } else {
      manifest.entries.remove(at: position)
    }
    try finishManifestUpdate(manifest, runID: ref.runID)
  }

  /// Deletes one unwritten (skipped or failed) image from a run's manifest.
  public func deleteUnwrittenRecord(runID: String, index: Int) throws {
    var manifest = try manifest(of: runID)
    guard var unwritten = manifest.unwritten, unwritten.indices.contains(index) else {
      throw LocalBackupError.entryNotFound(runID, index)
    }
    unwritten.remove(at: index)
    manifest.unwritten = unwritten.isEmpty ? nil : unwritten
    try finishManifestUpdate(manifest, runID: runID)
  }

  /// Deletes one image's record and its backed-up original.
  public func deleteImageAndOriginal(_ ref: LocalBackupRef, now: Date = Date()) throws {
    var manifest = try manifest(of: ref.runID)
    guard let position = manifest.entries.firstIndex(where: { $0.index == ref.index }) else {
      throw LocalBackupError.entryNotFound(ref.runID, ref.index)
    }
    if let backupPath = manifest.entries[position].backupPath {
      try removeBackupFileIfInsideRun(backupPath, runID: ref.runID)
    }
    manifest.entries.remove(at: position)
    cleanupEmptyFilesFolder(runID: ref.runID, manifest: &manifest, now: now)
    try finishManifestUpdate(manifest, runID: ref.runID)
  }

  /// Moves one image's backed-up original to the Trash and deletes its record.
  public func trashImageOriginalAndDelete(
    _ ref: LocalBackupRef, trash: (URL) throws -> Void = LocalCompressor.moveToTrash,
    now: Date = Date()
  ) throws {
    var manifest = try manifest(of: ref.runID)
    guard let position = manifest.entries.firstIndex(where: { $0.index == ref.index }) else {
      throw LocalBackupError.entryNotFound(ref.runID, ref.index)
    }
    if let backupPath = manifest.entries[position].backupPath,
      isInsideFilesFolder(backupPath, runID: ref.runID),
      FileManager.default.fileExists(atPath: backupPath)
    {
      try trash(URL(fileURLWithPath: backupPath))
    }
    manifest.entries.remove(at: position)
    cleanupEmptyFilesFolder(runID: ref.runID, manifest: &manifest, now: now)
    try finishManifestUpdate(manifest, runID: ref.runID)
  }

  private func isInsideFilesFolder(_ path: String, runID: String) -> Bool {
    let filesPath = Self.filesFolder(in: folder(of: runID)).standardizedFileURL.path + "/"
    return URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(filesPath)
  }

  private func removeBackupFileIfInsideRun(_ path: String, runID: String) throws {
    guard isInsideFilesFolder(path, runID: runID),
      FileManager.default.fileExists(atPath: path)
    else { return }
    try FileManager.default.removeItem(atPath: path)
  }

  private func cleanupEmptyFilesFolder(
    runID: String, manifest: inout LocalCompressManifest, now: Date
  ) {
    let files = Self.filesFolder(in: folder(of: runID))
    guard FileManager.default.fileExists(atPath: files.path), !Self.hasFiles(in: files) else {
      return
    }
    try? FileManager.default.removeItem(at: files)
    if manifest.prunedAt == nil { manifest.prunedAt = now }
  }

  private func finishManifestUpdate(_ manifest: LocalCompressManifest, runID: String) throws {
    var manifest = manifest
    let hasVisibleEntries = manifest.entries.contains {
      $0.recordDeleted != true && ($0.isWritten || $0.failure != nil)
    }
    let hasUnwritten = !(manifest.unwritten ?? []).isEmpty
    if hasVisibleEntries || hasUnwritten {
      try write(manifest)
    } else if Self.hasFiles(in: Self.filesFolder(in: folder(of: runID))) {
      manifest.recordDeleted = true
      try write(manifest)
    } else {
      try delete(runID)
    }
  }

  private static func hasFiles(in folder: URL) -> Bool {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
      return false
    }
    return !names.isEmpty
  }

  /// Deletes the copies of the originals of runs made before `now - age`,
  /// keeping their manifests according to `historyRetention`, and removes
  /// expired records. A record never expires while its originals are still
  /// kept. Returns the ids of the runs changed.
  @discardableResult
  public func prune(
    olderThan age: TimeInterval, historyRetention: LocalHistoryRetention = .default,
    now: Date = Date()
  ) -> [String] {
    let cutoff = now.addingTimeInterval(-age)
    var changed: [String] = []
    for run in runs() {
      let hasFiles = FileManager.default.fileExists(atPath: run.filesFolder.path)
      if hasFiles {
        guard run.createdAt < cutoff else { continue }
        if run.recordDeleted || historyRetention == .withOriginals {
          if (try? delete(run.runID)) != nil { changed.append(run.runID) }
        } else if let duration = historyRetention.duration,
          run.createdAt < now.addingTimeInterval(-(age + duration))
        {
          if (try? delete(run.runID)) != nil { changed.append(run.runID) }
        } else {
          if (try? deleteOriginals(run.runID, now: now)) != nil { changed.append(run.runID) }
        }
      } else {
        if run.recordDeleted {
          if (try? delete(run.runID)) != nil { changed.append(run.runID) }
          continue
        }
        guard let duration = historyRetention.duration else { continue }
        if historyRetention == .withOriginals {
          if run.createdAt < cutoff, (try? delete(run.runID)) != nil { changed.append(run.runID) }
        } else if let prunedAt = run.prunedAt {
          if now.timeIntervalSince(prunedAt) >= duration {
            if (try? delete(run.runID)) != nil { changed.append(run.runID) }
          }
        } else if run.createdAt < now.addingTimeInterval(-(age + duration)) {
          if (try? delete(run.runID)) != nil { changed.append(run.runID) }
        }
      }
    }
    return changed
  }

  /// Only names `newRunID` makes are touched, so nothing else under the
  /// root is ever listed or removed.
  static func isRunID(_ name: String) -> Bool {
    let parts = name.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == 8, parts[1].count == 6, parts[2].count == 4 else {
      return false
    }
    return parts[0].allSatisfy(\.isNumber) && parts[1].allSatisfy(\.isNumber)
      && parts[2].allSatisfy(\.isHexDigit)
  }

  static func size(of folder: URL) -> Int64 {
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

  static let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .custom { date, encoder in
      var container = encoder.singleValueContainer()
      try container.encode(date.timeIntervalSince1970)
    }
    return encoder
  }()

  static let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      Date(timeIntervalSince1970: try decoder.singleValueContainer().decode(Double.self))
    }
    return decoder
  }()
}

/// Fault points for tests: each runs at its step and may throw or damage a
/// file to show what the engine then does. Empty outside tests.
public struct LocalCompressHooks: Sendable {
  /// After the original is copied into the backup folder, before it is
  /// read back.
  public var afterBackup: (@Sendable (URL) -> Void)?
  /// After the new bytes are in the temporary file, before it replaces the
  /// original. Throwing stands for a crash at that point.
  public var beforeReplace: (@Sendable (URL) throws -> Void)?

  public init(
    afterBackup: (@Sendable (URL) -> Void)? = nil,
    beforeReplace: (@Sendable (URL) throws -> Void)? = nil
  ) {
    self.afterBackup = afterBackup
    self.beforeReplace = beforeReplace
  }

  @TaskLocal public static var current = LocalCompressHooks()
}
