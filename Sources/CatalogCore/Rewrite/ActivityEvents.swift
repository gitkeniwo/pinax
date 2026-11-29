import Foundation

// MARK: - Activity Run Params & Summaries

/// General params for maintenance and library runs (`scan`, `missing`, `delete`,
/// `upload`, `import`, `doctor`, `reindex`, `backup`, `restore`, `command_test`, `db_upgrade`).
public struct ActivityRunParams: Codable, Equatable, Sendable {
  public var subject: String?
  public var subtitle: String?
  public var backend: String?
  public var project: String?

  public init(
    subject: String? = nil, subtitle: String? = nil, backend: String? = nil, project: String? = nil
  ) {
    self.subject = subject
    self.subtitle = subtitle
    self.backend = backend
    self.project = project
  }
}

/// Params for a coalesced daily single-file upload run (`upload_daily`).
public struct DailyUploadRunParams: Codable, Equatable, Sendable {
  public var backend: String
  public var bucket: String?
  /// Local calendar day `yyyy-MM-dd`.
  public var day: String

  public init(backend: String, bucket: String? = nil, day: String) {
    self.backend = backend
    self.bucket = bucket
    self.day = day
  }
}

/// Running summary for a coalesced daily upload run (`upload_daily`).
public struct DailyUploadRunSummary: Codable, Equatable, Sendable {
  public var uploaded: Int
  public var reused: Int
  public var failed: Int
  public var firstAt: String
  public var lastAt: String

  public init(
    uploaded: Int = 0, reused: Int = 0, failed: Int = 0, firstAt: String = "", lastAt: String = ""
  ) {
    self.uploaded = uploaded
    self.reused = reused
    self.failed = failed
    self.firstAt = firstAt
    self.lastAt = lastAt
  }

  public var total: Int { uploaded + reused + failed }

  enum CodingKeys: String, CodingKey {
    case uploaded, reused, failed
    case firstAt = "first_at"
    case lastAt = "last_at"
  }
}

/// Summary for a multi-file upload batch run (`upload`).
public struct UploadBatchSummary: Codable, Equatable, Sendable {
  public var uploaded: Int
  public var reused: Int
  public var failed: Int

  public init(uploaded: Int = 0, reused: Int = 0, failed: Int = 0) {
    self.uploaded = uploaded
    self.reused = reused
    self.failed = failed
  }
}

/// Summary for a check-missing run (`missing`).
public struct MissingRunSummary: Codable, Equatable, Sendable {
  public var checked: Int
  public var missing: Int
  public var inUse: Int
  public var unverified: Int
  public var removed: Int

  public init(
    checked: Int = 0, missing: Int = 0, inUse: Int = 0, unverified: Int = 0, removed: Int = 0
  ) {
    self.checked = checked
    self.missing = missing
    self.inUse = inUse
    self.unverified = unverified
    self.removed = removed
  }

  enum CodingKeys: String, CodingKey {
    case checked, missing, unverified, removed
    case inUse = "in_use"
  }
}

/// Summary for a permanent deletion run (`delete`).
public struct DeleteRunSummary: Codable, Equatable, Sendable {
  public var deleted: Int
  public var removed: Int
  public var failed: Int

  public init(deleted: Int = 0, removed: Int = 0, failed: Int = 0) {
    self.deleted = deleted
    self.removed = removed
    self.failed = failed
  }
}

/// Summary for a usage scan / sync / command test run (`scan`, `usage_sync`, `command_test`).
public struct ScanRunSummary: Codable, Equatable, Sendable {
  public var files: Int
  public var refs: Int
  public var warnings: Int
  public var errors: Int

  public init(files: Int = 0, refs: Int = 0, warnings: Int = 0, errors: Int = 0) {
    self.files = files
    self.refs = refs
    self.warnings = warnings
    self.errors = errors
  }
}

/// Summary for maintenance / import runs (`doctor`, `reindex`, `backup`, `restore`, `db_upgrade`, `import`).
public struct MaintenanceRunSummary: Codable, Equatable, Sendable {
  public var ok: Int
  public var warnings: Int
  public var errors: Int
  public var detail: String?

  public init(ok: Int = 0, warnings: Int = 0, errors: Int = 0, detail: String? = nil) {
    self.ok = ok
    self.warnings = warnings
    self.errors = errors
    self.detail = detail
  }
}

// MARK: - Generic Activity Events

public struct ActivityStartedEvent: Codable, Equatable, Sendable {
  public var subject: String?
  public var detail: String?

  public init(subject: String? = nil, detail: String? = nil) {
    self.subject = subject
    self.detail = detail
  }
}

public struct ActivityFinishedEvent: Codable, Equatable, Sendable {
  public var detail: String?
  public var hasIssues: Bool
  public var failed: Bool

  public init(detail: String? = nil, hasIssues: Bool = false, failed: Bool = false) {
    self.detail = detail
    self.hasIssues = hasIssues
    self.failed = failed
  }

  enum CodingKeys: String, CodingKey {
    case detail, failed
    case hasIssues = "has_issues"
  }
}

// MARK: - Upload Events (`upload`, `upload_daily`)

public struct AssetUploadedEvent: Codable, Equatable, Sendable {
  public var filename: String
  public var key: String
  public var bytes: Int64
  public var originalBytes: Int64?

  public init(filename: String, key: String, bytes: Int64, originalBytes: Int64? = nil) {
    self.filename = filename
    self.key = key
    self.bytes = bytes
    self.originalBytes = originalBytes
  }

  enum CodingKeys: String, CodingKey {
    case filename, key, bytes
    case originalBytes = "original_bytes"
  }
}

public struct AssetUploadReusedEvent: Codable, Equatable, Sendable {
  public var filename: String
  public var existingKey: String

  public init(filename: String, existingKey: String) {
    self.filename = filename
    self.existingKey = existingKey
  }

  enum CodingKeys: String, CodingKey {
    case filename
    case existingKey = "existing_key"
  }
}

public struct AssetUploadFailedEvent: Codable, Equatable, Sendable {
  public var filename: String
  public var reason: String

  public init(filename: String, reason: String) {
    self.filename = filename
    self.reason = reason
  }
}

// MARK: - Missing Events (`missing`)

public struct MissingFoundEvent: Codable, Equatable, Sendable {
  public var key: String
  public var statusDetail: String
  public var inUse: Bool

  public init(key: String, statusDetail: String, inUse: Bool = false) {
    self.key = key
    self.statusDetail = statusDetail
    self.inUse = inUse
  }

  enum CodingKeys: String, CodingKey {
    case key
    case statusDetail = "status_detail"
    case inUse = "in_use"
  }
}

public struct MissingUnverifiedEvent: Codable, Equatable, Sendable {
  public var key: String
  public var error: String

  public init(key: String, error: String) {
    self.key = key
    self.error = error
  }
}

public struct MissingRecordRemovedEvent: Codable, Equatable, Sendable {
  public var key: String
  public var detail: String

  public init(key: String, detail: String = "record + thumbnail") {
    self.key = key
    self.detail = detail
  }
}

// MARK: - Delete Events (`delete`)

public struct ObjectDeletedEvent: Codable, Equatable, Sendable {
  public var key: String
  public var bytes: Int64

  public init(key: String, bytes: Int64) {
    self.key = key
    self.bytes = bytes
  }
}

public struct ObjectDeleteFailedEvent: Codable, Equatable, Sendable {
  public var key: String
  public var reason: String

  public init(key: String, reason: String) {
    self.key = key
    self.reason = reason
  }
}

public struct RecordRemovedEvent: Codable, Equatable, Sendable {
  public var key: String
  public var detail: String

  public init(key: String, detail: String = "record + thumbnail") {
    self.key = key
    self.detail = detail
  }
}

// MARK: - Scan Events (`scan`, `usage_sync`, `command_test`)

public struct ScanSourceFinishedEvent: Codable, Equatable, Sendable {
  public var source: String
  public var files: Int
  public var refs: Int

  public init(source: String, files: Int, refs: Int) {
    self.source = source
    self.files = files
    self.refs = refs
  }
}

public struct ScanWarningEvent: Codable, Equatable, Sendable {
  public var source: String
  public var message: String

  public init(source: String, message: String) {
    self.source = source
    self.message = message
  }
}

public struct ScanFailedEvent: Codable, Equatable, Sendable {
  public var source: String
  public var error: String

  public init(source: String, error: String) {
    self.source = source
    self.error = error
  }
}

// MARK: - Maintenance Item Event (`doctor`, `reindex`, `backup`, `restore`, `db_upgrade`, `import`)

public struct MaintenanceItemEvent: Codable, Equatable, Sendable {
  public var verb: String
  public var object: String?
  public var detail: String?
  public var level: RunLevel

  public init(verb: String, object: String? = nil, detail: String? = nil, level: RunLevel = .info) {
    self.verb = verb
    self.object = object
    self.detail = detail
    self.level = level
  }
}
