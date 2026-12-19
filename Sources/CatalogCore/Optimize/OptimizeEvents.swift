import Foundation

/// What an optimize run was asked to do: the `run.params` JSON.
public struct OptimizeRunParams: Codable, Equatable, Sendable {
  /// By slug: restoring a backup nulls `run.backend_id`.
  public var backend: String
  public var prefix: String
  public var names: [String]
  /// Globs over the whole key.
  public var matches: [String]
  /// Asset IDs to select; empty keeps all.
  public var assetIDs: [Int64]
  /// Nil keeps the size.
  public var longestEdge: Int?
  public var quality: CompressionQuality
  public var keepMetadata: Bool
  /// The options' fingerprint without the upload's convert set, which
  /// Optimize never uses: it keeps every object's format. Runs recorded
  /// before carry the set at the end.
  public var fingerprint: String
  /// The formats selected; a run recorded before PNG was optimized selected
  /// JPEG alone.
  public var formats: [OptimizeFormat]
  /// Nil measures every selected image.
  public var sample: Int?
  /// Nil seeds the sample with the run's number.
  public var seed: UInt64?

  public init(
    backend: String, prefix: String, names: [String], matches: [String] = [],
    assetIDs: [Int64] = [], formats: Set<OptimizeFormat> = Set(OptimizeFormat.allCases),
    options: CompressionOptions, sample: Int?, seed: UInt64?
  ) {
    self.backend = backend
    self.prefix = prefix
    self.names = names
    self.matches = matches
    self.assetIDs = assetIDs
    longestEdge = options.longestEdge
    quality = options.quality
    keepMetadata = !options.removesMetadata
    fingerprint = Self.fingerprint(of: options)
    self.formats = formats.sorted()
    self.sample = sample
    self.seed = seed
  }

  enum CodingKeys: String, CodingKey {
    case backend, prefix, names, matches, quality, fingerprint, formats, sample, seed
    case assetIDs = "asset_ids"
    case longestEdge = "longest_edge"
    case keepMetadata = "keep_metadata"
  }

  /// `options.fingerprint` without its convert set: "v2-e2048-s30-m1".
  public static func fingerprint(of options: CompressionOptions) -> String {
    options.fingerprint.split(separator: "-", omittingEmptySubsequences: false)
      .filter { !$0.hasPrefix("c") }
      .joined(separator: "-")
  }

  /// Compression options reconstructed from the stored run parameters.
  public var compressionOptions: CompressionOptions {
    CompressionOptions(
      longestEdge: longestEdge,
      quality: quality,
      removesMetadata: !keepMetadata
    )
  }

  /// A run recorded without `matches` or `asset_ids` had none.
  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    backend = try values.decode(String.self, forKey: .backend)
    prefix = try values.decode(String.self, forKey: .prefix)
    names = try values.decode([String].self, forKey: .names)
    matches = try values.decodeIfPresent([String].self, forKey: .matches) ?? []
    assetIDs = try values.decodeIfPresent([Int64].self, forKey: .assetIDs) ?? []
    longestEdge = try values.decodeIfPresent(Int.self, forKey: .longestEdge)
    quality = try values.decode(CompressionQuality.self, forKey: .quality)
    keepMetadata = try values.decode(Bool.self, forKey: .keepMetadata)
    fingerprint = try values.decode(String.self, forKey: .fingerprint)
    formats = try values.decodeIfPresent([OptimizeFormat].self, forKey: .formats) ?? [.jpeg]
    sample = try values.decodeIfPresent(Int.self, forKey: .sample)
    seed = try values.decodeIfPresent(UInt64.self, forKey: .seed)
  }
}

/// One selected row as it was when the run read it.
public struct OptimizeSelectedImage: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var sha256: String
  public var bytes: Int64

  public init(assetID: Int64, key: String, sha256: String, bytes: Int64) {
    self.assetID = assetID
    self.key = key
    self.sha256 = sha256
    self.bytes = bytes
  }

  enum CodingKeys: String, CodingKey {
    case key, sha256, bytes
    case assetID = "asset_id"
  }
}

/// The whole selection, not only the sample.
public struct OptimizeSelectedEvent: Codable, Equatable, Sendable {
  /// The seed the sample was drawn with.
  public var seed: UInt64
  /// How many images the sample holds.
  public var sample: Int
  public var images: [OptimizeSelectedImage]

  public init(seed: UInt64, sample: Int, images: [OptimizeSelectedImage]) {
    self.seed = seed
    self.sample = sample
    self.images = images
  }
}

/// What measuring one object found.
public enum OptimizeOutcome: String, Codable, CaseIterable, Sendable {
  /// A copy smaller by the compressor's threshold that could replace it.
  case smaller
  case notSmaller = "not_smaller"
  case transparent
  /// A PNG a 256-color palette cannot hold without visible change.
  case tooManyColors = "too_many_colors"
  case animated
  case unsupportedFormat = "unsupported_format"
  case unreadable
  /// The copy would not be the format the object is served as.
  case formatWouldChange = "format_would_change"
  /// Another asset on the backend already has the copy's hash, as its own or
  /// as its original's.
  case duplicateHash = "duplicate_hash"
  /// The object has headers or metadata a replacement would not keep.
  case unsupportedHeaders = "unsupported_headers"
  /// The bucket's bytes do not hash to the row's `sha256`.
  case hashMismatch = "hash_mismatch"
  case notFound = "not_found"
  case readFailed = "read_failed"

  /// Why an object that was read would be left as it is.
  public static let skipReasons: [OptimizeOutcome] = [
    .notSmaller, .tooManyColors, .transparent, .animated, .unsupportedFormat, .unreadable, .formatWouldChange,
    .duplicateHash, .unsupportedHeaders,
  ]

  /// False when the object never arrived, so nothing is known about it.
  public var wasRead: Bool { self != .notFound && self != .readFailed }

  /// The words after "Left <key> — " and in the report's table.
  public var label: String {
    switch self {
    case .smaller: return "smaller"
    case .notSmaller: return "not smaller"
    case .transparent: return "transparent"
    case .tooManyColors: return "too many colors"
    case .animated: return "animated"
    case .unsupportedFormat: return "unsupported format"
    case .unreadable: return "unreadable"
    case .formatWouldChange: return "format would change"
    case .duplicateHash: return "another asset has the new hash"
    case .unsupportedHeaders: return "unsupported headers"
    case .hashMismatch: return "the bucket’s bytes differ from the catalog"
    case .notFound: return "not in the bucket"
    case .readFailed: return "couldn’t be read"
    }
  }

  var level: RunLevel {
    switch self {
    case .smaller, .notSmaller, .transparent, .tooManyColors, .animated: return .info
    case .unsupportedFormat, .unreadable, .formatWouldChange, .duplicateHash, .unsupportedHeaders,
      .hashMismatch:
      return .warning
    case .notFound, .readFailed: return .error
    }
  }
}

/// One sampled object. The `after` fields are set whenever the compressor made
/// a copy, including one that a later check rules out.
public struct ObjectMeasuredEvent: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var outcome: OptimizeOutcome
  /// The row's size.
  public var bytesBefore: Int64
  public var bytesAfter: Int64?
  public var widthBefore: Int?
  public var heightBefore: Int?
  public var widthAfter: Int?
  public var heightAfter: Int?
  public var sha256After: String?
  /// The headers that rule the object out, or why it could not be read.
  public var detail: String?

  public init(
    assetID: Int64, key: String, outcome: OptimizeOutcome, bytesBefore: Int64,
    bytesAfter: Int64? = nil, widthBefore: Int? = nil, heightBefore: Int? = nil,
    widthAfter: Int? = nil, heightAfter: Int? = nil, sha256After: String? = nil,
    detail: String? = nil
  ) {
    self.assetID = assetID
    self.key = key
    self.outcome = outcome
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
    self.widthBefore = widthBefore
    self.heightBefore = heightBefore
    self.widthAfter = widthAfter
    self.heightAfter = heightAfter
    self.sha256After = sha256After
    self.detail = detail
  }

  enum CodingKeys: String, CodingKey {
    case key, outcome, detail
    case assetID = "asset_id"
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
    case widthBefore = "width_before"
    case heightBefore = "height_before"
    case widthAfter = "width_after"
    case heightAfter = "height_after"
    case sha256After = "sha256_after"
  }
}

/// Recorded after saving and verifying the original, immediately before the
/// conditional PUT, so crash recovery can tell whether the PUT landed.
public struct ObjectPlannedEvent: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var etag: String
  public var sha256Before: String
  public var sha256After: String
  public var bytesBefore: Int64
  public var bytesAfter: Int64
  public var widthBefore: Int?
  public var heightBefore: Int?
  public var widthAfter: Int
  public var heightAfter: Int
  public var sourceMime: String

  public init(
    assetID: Int64,
    key: String,
    etag: String,
    sha256Before: String,
    sha256After: String,
    bytesBefore: Int64,
    bytesAfter: Int64,
    widthBefore: Int?,
    heightBefore: Int?,
    widthAfter: Int,
    heightAfter: Int,
    sourceMime: String
  ) {
    self.assetID = assetID
    self.key = key
    self.etag = etag
    self.sha256Before = sha256Before
    self.sha256After = sha256After
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
    self.widthBefore = widthBefore
    self.heightBefore = heightBefore
    self.widthAfter = widthAfter
    self.heightAfter = heightAfter
    self.sourceMime = sourceMime
  }

  enum CodingKeys: String, CodingKey {
    case key, etag
    case assetID = "asset_id"
    case sha256Before = "sha256_before"
    case sha256After = "sha256_after"
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
    case widthBefore = "width_before"
    case heightBefore = "height_before"
    case widthAfter = "width_after"
    case heightAfter = "height_after"
    case sourceMime = "source_mime"
  }
}

/// Recorded in the same SQLite transaction that updates the asset row.
public struct ObjectCommittedEvent: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var sha256Before: String
  public var sha256After: String
  public var bytesBefore: Int64
  public var bytesAfter: Int64

  public init(
    assetID: Int64,
    key: String,
    sha256Before: String,
    sha256After: String,
    bytesBefore: Int64,
    bytesAfter: Int64
  ) {
    self.assetID = assetID
    self.key = key
    self.sha256Before = sha256Before
    self.sha256After = sha256After
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
  }

  enum CodingKeys: String, CodingKey {
    case key
    case assetID = "asset_id"
    case sha256Before = "sha256_before"
    case sha256After = "sha256_after"
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
  }
}

/// Why an object was skipped during an apply run.
public enum OptimizeApplySkipReason: String, Codable, CaseIterable, Sendable {
  case notSmaller = "not_smaller"
  case transparent
  /// A PNG a 256-color palette cannot hold without visible change.
  case tooManyColors = "too_many_colors"
  case animated
  case unsupportedFormat = "unsupported_format"
  case unreadable
  case formatWouldChange = "format_would_change"
  case duplicateHash = "duplicate_hash"
  case unsupportedHeaders = "unsupported_headers"
  case changedSinceDryRun = "changed_since_dry_run"
  case hashMismatch = "hash_mismatch"
  case originalsConflict = "originals_conflict"
  case changedInBucket = "skipped_changed_in_bucket"

  /// Permanent skips are excluded from subsequent apply batches of the same dry run.
  public var isPermanent: Bool {
    self == .formatWouldChange || self == .unsupportedHeaders
  }

  public var label: String {
    switch self {
    case .notSmaller: return "not smaller"
    case .transparent: return "transparent"
    case .tooManyColors: return "too many colors"
    case .animated: return "animated"
    case .unsupportedFormat: return "unsupported format"
    case .unreadable: return "unreadable"
    case .formatWouldChange: return "format would change"
    case .duplicateHash: return "another asset has the new hash"
    case .unsupportedHeaders: return "unsupported headers"
    case .changedSinceDryRun: return "changed since measuring"
    case .hashMismatch: return "the bucket’s bytes differ from the catalog"
    case .originalsConflict: return "originals folder has a different file"
    case .changedInBucket: return "changed in bucket (412)"
    }
  }

  var level: RunLevel {
    switch self {
    case .notSmaller, .transparent, .tooManyColors, .animated: return .info
    case .unsupportedFormat, .unreadable, .formatWouldChange, .duplicateHash, .unsupportedHeaders,
      .changedSinceDryRun, .hashMismatch, .originalsConflict, .changedInBucket:
      return .warning
    }
  }

  init(_ reason: SkipReason) {
    switch reason {
    case .notSmaller: self = .notSmaller
    case .transparent: self = .transparent
    case .tooManyColors: self = .tooManyColors
    case .animated: self = .animated
    case .unsupportedFormat: self = .unsupportedFormat
    case .unreadable: self = .unreadable
    }
  }
}

public struct ObjectSkippedEvent: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var reason: OptimizeApplySkipReason
  public var bytesBefore: Int64
  public var detail: String?

  public init(
    assetID: Int64,
    key: String,
    reason: OptimizeApplySkipReason,
    bytesBefore: Int64,
    detail: String? = nil
  ) {
    self.assetID = assetID
    self.key = key
    self.reason = reason
    self.bytesBefore = bytesBefore
    self.detail = detail
  }

  enum CodingKeys: String, CodingKey {
    case key, reason, detail
    case assetID = "asset_id"
    case bytesBefore = "bytes_before"
  }
}

public struct ObjectFailedEvent: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var bytesBefore: Int64
  public var error: String

  public init(assetID: Int64, key: String, bytesBefore: Int64, error: String) {
    self.assetID = assetID
    self.key = key
    self.bytesBefore = bytesBefore
    self.error = error
  }

  enum CodingKeys: String, CodingKey {
    case key, error
    case assetID = "asset_id"
    case bytesBefore = "bytes_before"
  }
}

/// Recorded when crash recovery (or lost-response resolution) confirms a
/// planned replacement landed in the bucket and commits the catalog row.
public struct ObjectRecoveredEvent: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var sha256Before: String
  public var sha256After: String
  public var bytesBefore: Int64
  public var bytesAfter: Int64
  /// True when the catalog row already held `sha256After`.
  public var alreadyUpdated: Bool

  public init(
    assetID: Int64,
    key: String,
    sha256Before: String,
    sha256After: String,
    bytesBefore: Int64,
    bytesAfter: Int64,
    alreadyUpdated: Bool = false
  ) {
    self.assetID = assetID
    self.key = key
    self.sha256Before = sha256Before
    self.sha256After = sha256After
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
    self.alreadyUpdated = alreadyUpdated
  }

  enum CodingKeys: String, CodingKey {
    case key
    case assetID = "asset_id"
    case sha256Before = "sha256_before"
    case sha256After = "sha256_after"
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
    case alreadyUpdated = "already_updated"
  }
}

/// Recorded when recovery finds a planned replacement did not land or another
/// version is now at the key.
public struct ObjectRecoveryNoteEvent: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var detail: String?

  public init(assetID: Int64, key: String, detail: String? = nil) {
    self.assetID = assetID
    self.key = key
    self.detail = detail
  }

  enum CodingKeys: String, CodingKey {
    case key, detail
    case assetID = "asset_id"
  }
}
