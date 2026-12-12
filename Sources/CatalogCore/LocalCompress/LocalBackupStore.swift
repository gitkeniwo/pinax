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

/// One run's record of what it wrote, kept in `<root>/<run>/manifest.json`.
/// It is written before an original is touched and again after each file.
public struct LocalCompressManifest: Codable, Equatable, Sendable {
  public static let currentVersion = 1

  public var version: Int
  public var runID: String
  public var createdAt: Date
  public var entries: [Entry]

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
      let written = manifest.entries.filter { $0.outputPath != nil }
      return LocalBackupRun(
        runID: name,
        createdAt: manifest.createdAt,
        files: written.count,
        backups: written.filter(\.hasBackup).count,
        restorable: written.filter { $0.restoredAt == nil }.count,
        bytes: Self.size(of: folder(of: name)),
        backupBytes: Self.size(of: Self.filesFolder(in: folder(of: name))),
        folder: folder(of: name))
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

  /// Deletes the runs made before `now - age`. Returns their ids.
  @discardableResult
  public func prune(olderThan age: TimeInterval, now: Date = Date()) -> [String] {
    let cutoff = now.addingTimeInterval(-age)
    var removed: [String] = []
    for run in runs() where run.createdAt < cutoff {
      if (try? delete(run.runID)) != nil { removed.append(run.runID) }
    }
    return removed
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
