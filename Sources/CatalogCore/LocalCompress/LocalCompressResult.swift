import Foundation

/// Why a local file was left as it was.
public enum LocalCompressSkip: Hashable, Sendable {
  /// It carries Pinax's marker from an earlier run.
  case alreadyCompressed
  case compressor(SkipReason)

  /// `already_compressed`, `not_smaller`…
  public var code: String {
    switch self {
    case .alreadyCompressed: return "already_compressed"
    case .compressor(let reason):
      switch reason {
      case .transparent: return "transparent"
      case .animated: return "animated"
      case .unsupportedFormat: return "unsupported_format"
      case .notSmaller: return "not_smaller"
      case .tooManyColors: return "too_many_colors"
      case .unreadable: return "unreadable"
      }
    }
  }

  /// `Already compressed`, `Not smaller`…
  public var title: String {
    switch self {
    case .alreadyCompressed: return "Already compressed"
    case .compressor(let reason):
      switch reason {
      case .transparent: return "Transparent"
      case .animated: return "Animated"
      case .unsupportedFormat: return "Format not supported"
      case .notSmaller: return "Not smaller"
      case .tooManyColors: return "Too many colors"
      case .unreadable: return "Unreadable"
      }
    }
  }
}

/// A pixel size.
public struct LocalPixelSize: Hashable, Codable, Sendable {
  public let width: Int
  public let height: Int

  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }
}

/// What happened to one file. Holds no image bytes: a card or a table row
/// keeps this and its own small thumbnail only.
public struct LocalCompressResult: Hashable, Sendable {
  public enum Outcome: Hashable, Sendable {
    /// Written, or for a dry run, would be written.
    case compressed
    case skipped(LocalCompressSkip)
    case failed(String)
  }

  /// What became of a file whose copy was meant for Photos.
  public enum PhotosOutcome: Hashable, Sendable {
    /// Its copy is a new photo; there is no file.
    case added
    /// Skipped or failed: nothing was added.
    case notAdded
    /// Photos did not take it, so it was compressed in the folder.
    case savedToFolder
  }

  public let source: URL
  public let outcome: Outcome
  /// Where the copy is (or would be). Nil when nothing was written.
  public let output: URL?
  public let sourceBytes: Int
  public let outputBytes: Int?
  public let sourceSize: LocalPixelSize?
  public let outputSize: LocalPixelSize?
  /// MIME types: `image/png` → `image/jpeg`.
  public let sourceFormat: String?
  public let outputFormat: String?
  /// The original was overwritten or removed (or would be).
  public let replacedOriginal: Bool
  /// For restoring or redoing; nil for a dry run and for files not written.
  public let backup: LocalBackupRef?
  /// Nil for a file that was never meant for Photos.
  public var photos: PhotosOutcome?

  public init(
    source: URL, outcome: Outcome, output: URL? = nil, sourceBytes: Int, outputBytes: Int? = nil,
    sourceSize: LocalPixelSize? = nil, outputSize: LocalPixelSize? = nil,
    sourceFormat: String? = nil, outputFormat: String? = nil, replacedOriginal: Bool = false,
    backup: LocalBackupRef? = nil, photos: PhotosOutcome? = nil
  ) {
    self.source = source
    self.outcome = outcome
    self.output = output
    self.sourceBytes = sourceBytes
    self.outputBytes = outputBytes
    self.sourceSize = sourceSize
    self.outputSize = outputSize
    self.sourceFormat = sourceFormat
    self.outputFormat = outputFormat
    self.replacedOriginal = replacedOriginal
    self.backup = backup
    self.photos = photos
  }

  /// How the file is named in records: its path, or just its name when it
  /// was only a temporary copy of a photo.
  var recordedPath: String {
    switch photos {
    case .added, .notAdded: return source.lastPathComponent
    case .savedToFolder, nil: return source.path
    }
  }

  public var isCompressed: Bool { outcome == .compressed }

  public var skip: LocalCompressSkip? {
    if case .skipped(let skip) = outcome { return skip }
    return nil
  }

  /// Bytes saved; negative when the copy is larger.
  public var savedBytes: Int { outputBytes.map { sourceBytes - $0 } ?? 0 }

  /// Whether the copy is in another format than the source.
  public var changedFormat: Bool {
    guard let sourceFormat, let outputFormat else { return false }
    return Self.normalized(sourceFormat) != Self.normalized(outputFormat)
  }

  static func normalized(_ mime: String) -> String { mime == "image/heif" ? "image/heic" : mime }
}

/// The totals a summary line shows: `38 images · 41 MB → 5.1 MB · −88%`.
public struct LocalCompressTotals: Hashable, Codable, Sendable {
  public var files = 0
  public var compressed = 0
  public var skipped = 0
  public var failed = 0
  /// Sizes of the compressed files only, before and after.
  public var bytesBefore: Int64 = 0
  public var bytesAfter: Int64 = 0

  public init() {}

  public init(_ results: [LocalCompressResult]) {
    for result in results { add(result) }
  }

  public mutating func add(_ result: LocalCompressResult) {
    files += 1
    switch result.outcome {
    case .compressed:
      compressed += 1
      bytesBefore += Int64(result.sourceBytes)
      bytesAfter += Int64(result.outputBytes ?? result.sourceBytes)
    case .skipped: skipped += 1
    case .failed: failed += 1
    }
  }

  /// Whole percent saved, negative for a saving: −88. Nil with nothing
  /// compressed.
  public var percentChange: Int? {
    guard bytesBefore > 0 else { return nil }
    return Int((Double(bytesAfter - bytesBefore) / Double(bytesBefore) * 100).rounded())
  }

  enum CodingKeys: String, CodingKey {
    case files, compressed, skipped, failed
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
  }
}

/// What restoring one file did.
public enum LocalRestoreOutcome: Hashable, Sendable {
  /// The original is back, byte for byte, with its dates; a copy beside it
  /// or in another format went to the Trash.
  case restored
  /// Already restored earlier; nothing changed.
  case alreadyRestored
  /// The copy changed after Pinax wrote it, so it is left alone.
  case outputChanged
  /// The copy is gone, so Pinax cannot tell that restoring is safe.
  case outputMissing
  /// The run's backups were deleted or have expired.
  case backupExpired
  /// The backup no longer reads back as the original.
  case backupDamaged
  /// Something else is now where the original was.
  case originalPathTaken
  /// The copy was added to Photos, where the original still is.
  case addedToPhotos
  case failed(String)

  public var code: String {
    switch self {
    case .restored: return "restored"
    case .alreadyRestored: return "already_restored"
    case .outputChanged: return "output_changed"
    case .outputMissing: return "output_missing"
    case .backupExpired: return "backup_expired"
    case .backupDamaged: return "backup_damaged"
    case .originalPathTaken: return "original_path_taken"
    case .addedToPhotos: return "added_to_photos"
    case .failed: return "failed"
    }
  }

  public var isRefusal: Bool {
    switch self {
    case .restored, .alreadyRestored, .failed: return false
    default: return true
    }
  }
}

/// One file's restore.
public struct LocalRestoreResult: Hashable, Sendable {
  public let ref: LocalBackupRef
  public let original: URL?
  public let outcome: LocalRestoreOutcome
}
