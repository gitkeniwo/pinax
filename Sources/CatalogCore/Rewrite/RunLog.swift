import Foundation
import GRDB

/// High-level grouping of runs for filtering.
public enum RunCategory: String, CaseIterable, Codable, Equatable, Sendable {
  case migrations
  case maintenance
  case library

  public var title: String {
    switch self {
    case .migrations: return "Migrations"
    case .maintenance: return "Maintenance"
    case .library: return "Library"
    }
  }

  public var kinds: [RunKind] {
    RunKind.allCases.filter { $0.category == self }
  }
}

/// What kind of work a run did.
public enum RunKind: String, CaseIterable, Codable, Equatable, Sendable {
  // Migrations
  case rewrite
  case domainMigrate = "domain_migrate"
  case externalMigrate = "external_migrate"
  /// Recompressing a backend's objects at the same keys.
  case optimize
  // Maintenance
  case scan
  case usageSync = "usage_sync"
  case missing
  case doctor
  case reindex
  case backup
  case restore
  case commandTest = "command_test"
  case dbUpgrade = "db_upgrade"
  // Library
  case upload
  case uploadDaily = "upload_daily"
  case `import`
  case delete
  /// Compressing files on disk: one batch or command.
  case localCompress = "local_compress"
  /// The drop zone's compressing, one run per day.
  case localCompressDaily = "local_compress_daily"

  public var category: RunCategory {
    switch self {
    case .rewrite, .domainMigrate, .externalMigrate, .optimize:
      return .migrations
    case .scan, .usageSync, .missing, .doctor, .reindex, .backup, .restore, .commandTest, .dbUpgrade:
      return .maintenance
    case .upload, .uploadDaily, .import, .delete, .localCompress, .localCompressDaily:
      return .library
    }
  }
}

/// SQL filter options for listing runs.
public struct RunQuery: Equatable, Sendable {
  public var category: RunCategory?
  public var kinds: [RunKind]?
  public var state: RunState?
  public var warningsOnly: Bool
  public var includePreviews: Bool
  public var limit: Int?

  public init(
    category: RunCategory? = nil,
    kinds: [RunKind]? = nil,
    state: RunState? = nil,
    warningsOnly: Bool = false,
    includePreviews: Bool = true,
    limit: Int? = nil
  ) {
    self.category = category
    self.kinds = kinds
    self.state = state
    self.warningsOnly = warningsOnly
    self.includePreviews = includePreviews
    self.limit = limit
  }
}

public enum RunState: String, Codable, Equatable, Sendable {
  case running, finished, failed, interrupted
  /// Stopped by the person.
  case cancelled
}

public enum RunLevel: String, Codable, Equatable, Sendable, Comparable {
  case info, warning, error

  private var rank: Int {
    switch self {
    case .info: return 0
    case .warning: return 1
    case .error: return 2
    }
  }

  public static func < (lhs: RunLevel, rhs: RunLevel) -> Bool { lhs.rank < rhs.rank }
}

/// One `run` row. `params` and `summary` are the stored JSON.
public struct RunRecord: Equatable, Sendable {
  public let id: Int64
  public let kind: RunKind
  public let backendID: Int64?
  public internal(set) var state: RunState
  public let dryRun: Bool
  public let fromRunID: Int64?
  public let pid: Int32?
  public let startedAt: String
  public let finishedAt: String?
  public let params: String
  public let summary: String?
  public internal(set) var hasWarnings: Bool

  init(row: Row) throws {
    id = row["id"]
    let kindValue: String = row["kind"]
    guard let kind = RunKind(rawValue: kindValue) else { throw RunLogError.corrupt("kind \(kindValue)") }
    self.kind = kind
    backendID = row["backend_id"]
    let stateValue: String = row["state"]
    guard let state = RunState(rawValue: stateValue) else {
      throw RunLogError.corrupt("state \(stateValue)")
    }
    self.state = state
    dryRun = row["dry_run"]
    fromRunID = row["from_run_id"]
    pid = row["pid"]
    startedAt = row["started_at"]
    finishedAt = row["finished_at"]
    params = row["params"]
    summary = row["summary"]
    hasWarnings = (row["has_warnings"] as Bool?) ?? false
  }
}

/// One stored event with its place in the run. Encodes as the raw log line
/// `{seq, at, level, type, data}`.
public struct RunEventRecord: Equatable, Sendable, Encodable {
  public let seq: Int
  public let at: String
  public let level: RunLevel
  public let event: RunEvent

  public init(seq: Int, at: String, level: RunLevel, event: RunEvent) {
    self.seq = seq
    self.at = at
    self.level = level
    self.event = event
  }

  enum CodingKeys: String, CodingKey { case seq, at, level, type, data }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(seq, forKey: .seq)
    try container.encode(at, forKey: .at)
    try container.encode(level, forKey: .level)
    try event.encodeTypeAndData(into: &container, type: .type, data: .data)
  }

  /// One JSONL line, keys sorted.
  public var jsonLine: String {
    // Every payload is plain strings and numbers; encoding cannot fail.
    String(decoding: (try? RunLog.encodeJSON(self)) ?? Data(), as: UTF8.self)
  }
}

public enum RunLogError: Error, Equatable, CustomStringConvertible {
  case corrupt(String)
  case unknownEventType(String)

  public var description: String {
    switch self {
    case let .corrupt(what): return "The run log holds an unreadable \(what)."
    case let .unknownEventType(type): return "The run log holds an unknown event type \(type)."
    }
  }
}

/// The `run` and `run_event` tables.
public enum RunLog {
  private enum ThreadCacheKey {
    static let encoder = "CatalogCore.RunLog.encoder"
    static let decoder = "CatalogCore.RunLog.decoder"
    static let fractionalISO = "CatalogCore.RunLog.fractionalISO"
    static let internetISO = "CatalogCore.RunLog.internetISO"
  }

  private static func threadLocal<Value: AnyObject>(
    key: String, make: () -> Value
  ) -> Value {
    let dictionary = Thread.current.threadDictionary
    if let existing = dictionary[key] as? Value {
      return existing
    }
    let created = make()
    dictionary[key] = created
    return created
  }

  static var encoder: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }

  static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
    let encoder = threadLocal(key: ThreadCacheKey.encoder) { Self.encoder }
    return try encoder.encode(value)
  }

  static func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    let decoder = threadLocal(key: ThreadCacheKey.decoder) { JSONDecoder() }
    return try decoder.decode(type, from: data)
  }

  static func json<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try encodeJSON(value), as: UTF8.self)
  }

  static func timestamp(_ date: Date) -> String {
    let formatter = threadLocal(key: ThreadCacheKey.fractionalISO) {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      return formatter
    }
    return formatter.string(from: date)
  }

  /// Starts a run in state `running` with this process's pid.
  public static func start(
    kind: RunKind, backendID: Int64? = nil, dryRun: Bool, fromRunID: Int64? = nil,
    params: some Encodable, in database: CatalogDatabasePool, now: Date = Date()
  ) throws -> Int64 {
    let paramsJSON = try json(params)
    return try database.write { db in
      try db.execute(
        sql: """
          INSERT INTO run (kind, backend_id, state, dry_run, from_run_id, pid, started_at, params)
          VALUES (?, ?, 'running', ?, ?, ?, ?, ?)
          """,
        arguments: [
          kind.rawValue, backendID, dryRun, fromRunID, Int64(getpid()), timestamp(now), paramsJSON,
        ])
      return db.lastInsertedRowID
    }
  }

  /// Appends `event` with the next `seq` of the run.
  @discardableResult
  public static func append(
    _ event: RunEvent, to runID: Int64, in database: CatalogDatabasePool, now: Date = Date()
  ) throws -> RunEventRecord {
    try append([event], to: runID, in: database, now: now)[0]
  }

  /// Appends `events` in order with consecutive `seq` values starting after the
  /// run's current maximum `seq`, all in a single write transaction.
  @discardableResult
  public static func append(
    _ events: [RunEvent], to runID: Int64, in database: CatalogDatabasePool, now: Date = Date()
  ) throws -> [RunEventRecord] {
    guard !events.isEmpty else { return [] }
    let at = timestamp(now)
    let encoded = try events.map { (event: $0, data: try $0.dataJSON()) }
    return try database.write { db in
      try appendEncoded(encoded, to: runID, at: at, in: db)
    }
  }

  /// Appends `events` inside an existing write transaction.
  @discardableResult
  static func append(
    _ events: [RunEvent], to runID: Int64, in db: GRDB.Database, now: Date = Date()
  ) throws -> [RunEventRecord] {
    guard !events.isEmpty else { return [] }
    let at = timestamp(now)
    let encoded = try events.map { (event: $0, data: try $0.dataJSON()) }
    return try appendEncoded(encoded, to: runID, at: at, in: db)
  }

  private static func appendEncoded(
    _ encoded: [(event: RunEvent, data: String)],
    to runID: Int64,
    at: String,
    in db: GRDB.Database
  ) throws -> [RunEventRecord] {
    var nextSeq =
      try Int.fetchOne(
        db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM run_event WHERE run_id = ?",
        arguments: [runID]) ?? 1
    let statement = try db.cachedStatement(
      sql: "INSERT INTO run_event (run_id, seq, at, level, type, data) VALUES (?, ?, ?, ?, ?, ?)"
    )
    var records: [RunEventRecord] = []
    records.reserveCapacity(encoded.count)
    for item in encoded {
      let seq = nextSeq
      nextSeq += 1
      try statement.execute(arguments: [
        runID, seq, at, item.event.level.rawValue, item.event.type, item.data,
      ])
      records.append(RunEventRecord(seq: seq, at: at, level: item.event.level, event: item.event))
    }
    return records
  }

  public static func finish(
    _ runID: Int64, state: RunState, summary: some Encodable, in database: CatalogDatabasePool,
    now: Date = Date()
  ) throws {
    let summaryJSON = try json(summary)
    try database.write { db in
      try db.execute(
        sql: "UPDATE run SET state = ?, finished_at = ?, summary = ? WHERE id = ?",
        arguments: [state.rawValue, timestamp(now), summaryJSON, runID])
    }
  }

  /// Ends a run that stopped on an error, keeping whatever summary it has.
  public static func fail(_ runID: Int64, in database: CatalogDatabasePool, now: Date = Date()) {
    try? database.write { db in
      try db.execute(
        sql: "UPDATE run SET state = 'failed', finished_at = ? WHERE id = ? AND state = 'running'",
        arguments: [timestamp(now), runID])
    }
  }

  static func parseTimestamp(_ stamp: String) -> Date? {
    let fractional = threadLocal(key: ThreadCacheKey.fractionalISO) {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      return formatter
    }
    if let date = fractional.date(from: stamp) {
      return date
    }
    let internet = threadLocal(key: ThreadCacheKey.internetISO) {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime]
      return formatter
    }
    return internet.date(from: stamp)
  }

  /// Appends a single-file upload event to the local calendar day's coalesced
  /// `upload_daily` run for `backend`, creating the run if none exists yet.
  @discardableResult
  public static func appendDailyUpload(
    backend: String,
    backendID: Int64? = nil,
    bucket: String? = nil,
    event: RunEvent,
    in database: CatalogDatabasePool,
    now: Date = Date(),
    calendar: Calendar = .current
  ) throws -> (runID: Int64, record: RunEventRecord) {
    let components = calendar.dateComponents([.year, .month, .day], from: now)
    let day = String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    let at = timestamp(now)
    let data = try event.dataJSON()
    let paramsJSON = try json(DailyUploadRunParams(backend: backend, bucket: bucket, day: day))

    return try database.write { db in
      let existing = try Row.fetchOne(
        db,
        sql: """
          SELECT id, started_at, summary FROM run
          WHERE kind = 'upload_daily'
            AND json_extract(params, '$.day') = ?
            AND json_extract(params, '$.backend') = ?
          ORDER BY id DESC
          LIMIT 1
          """,
        arguments: [day, backend]
      )

      let runID: Int64
      var summary: DailyUploadRunSummary
      if let existing {
        runID = existing["id"]
        let startedAt: String = existing["started_at"]
        if let rawSummary: String = existing["summary"],
          let decoded = try? decodeJSON(DailyUploadRunSummary.self, from: Data(rawSummary.utf8))
        {
          summary = decoded
        } else {
          summary = DailyUploadRunSummary(firstAt: startedAt, lastAt: at)
        }
      } else {
        try db.execute(
          sql: """
            INSERT INTO run (kind, backend_id, state, dry_run, from_run_id, pid, started_at, finished_at, params)
            VALUES ('upload_daily', ?, 'finished', 0, NULL, ?, ?, ?, ?)
            """,
          arguments: [backendID, Int64(getpid()), at, at, paramsJSON]
        )
        runID = db.lastInsertedRowID
        summary = DailyUploadRunSummary(firstAt: at, lastAt: at)
      }

      let seq =
        try Int.fetchOne(
          db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM run_event WHERE run_id = ?",
          arguments: [runID]) ?? 1
      try db.execute(
        sql: "INSERT INTO run_event (run_id, seq, at, level, type, data) VALUES (?, ?, ?, ?, ?, ?)",
        arguments: [runID, seq, at, event.level.rawValue, event.type, data]
      )

      switch event {
      case .assetUploaded: summary.uploaded += 1
      case .assetUploadReused: summary.reused += 1
      case .assetUploadFailed: summary.failed += 1
      default: break
      }
      if summary.firstAt.isEmpty { summary.firstAt = at }
      summary.lastAt = at
      let summaryJSON = try json(summary)
      try db.execute(
        sql: "UPDATE run SET finished_at = ?, summary = ? WHERE id = ?",
        arguments: [at, summaryJSON, runID]
      )

      let record = RunEventRecord(seq: seq, at: at, level: event.level, event: event)
      return (runID: runID, record: record)
    }
  }

  /// Whether a process with this pid exists.
  public static func processExists(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
  }

  private static let warningsPredicateSQL = """
    (run.state IN ('failed', 'interrupted')
      OR EXISTS (
        SELECT 1 FROM run_event e
        WHERE e.run_id = run.id AND e.level IN ('warning', 'error')
      ))
    """

  private static let runSelectSQL = """
    SELECT run.*,
      \(warningsPredicateSQL) AS has_warnings
    FROM run
    """

  private static func buildQuerySQL(_ query: RunQuery) -> (sql: String, arguments: StatementArguments) {
    var clauses: [String] = []
    var values: [DatabaseValueConvertible] = []

    if query.category != nil || query.kinds != nil {
      let allowed: [RunKind]
      if let category = query.category, let kinds = query.kinds {
        allowed = kinds.filter { $0.category == category }
      } else if let kinds = query.kinds {
        allowed = kinds
      } else if let category = query.category {
        allowed = category.kinds
      } else {
        allowed = []
      }
      if allowed.isEmpty {
        clauses.append("1 = 0")
      } else {
        let placeholders = allowed.map { _ in "?" }.joined(separator: ", ")
        clauses.append("run.kind IN (\(placeholders))")
        values.append(contentsOf: allowed.map(\.rawValue))
      }
    }

    if let state = query.state {
      clauses.append("run.state = ?")
      values.append(state.rawValue)
    }

    if !query.includePreviews {
      clauses.append("run.dry_run = 0")
    }

    if query.warningsOnly {
      clauses.append(warningsPredicateSQL)
    }

    var sql = runSelectSQL
    if !clauses.isEmpty {
      sql += "\nWHERE " + clauses.joined(separator: " AND ")
    }
    sql += "\nORDER BY COALESCE(run.finished_at, run.started_at) DESC, run.id DESC LIMIT ?"
    values.append(query.limit ?? -1)
    return (sql, StatementArguments(values))
  }

  /// Runs, newest activity first. A `running` run whose process is gone becomes
  /// `interrupted` here, in the table.
  public static func runs(
    query: RunQuery = RunQuery(), in database: CatalogDatabasePool,
    processExists: (Int32) -> Bool = processExists
  ) throws -> [RunRecord] {
    try markInterrupted(in: database, processExists: processExists)
    let (sql, arguments) = buildQuerySQL(query)
    return try database.read { db in
      try Row.fetchAll(db, sql: sql, arguments: arguments).map(RunRecord.init(row:))
    }
  }

  /// Backward-compatible overload accepting `limit`.
  public static func runs(
    limit: Int?, in database: CatalogDatabasePool,
    processExists: (Int32) -> Bool = processExists
  ) throws -> [RunRecord] {
    try runs(query: RunQuery(limit: limit), in: database, processExists: processExists)
  }

  /// Runs, newest activity first, without touching the table: a `running` run
  /// whose process is gone reads as `interrupted` (as `runs` would mark it)
  /// but stays as stored — the activity panel's read.
  public static func listedRuns(
    query: RunQuery = RunQuery(), in database: CatalogDatabasePool,
    processExists: (Int32) -> Bool = processExists
  ) throws -> [RunRecord] {
    let (sql, arguments) = buildQuerySQL(query)
    return try database.read { db in
      try Row.fetchAll(db, sql: sql, arguments: arguments).map(RunRecord.init(row:))
    }.map { run in
      guard run.state == .running, run.pid.map({ !processExists($0) }) ?? true else { return run }
      var shown = run
      shown.state = .interrupted
      shown.hasWarnings = true
      return shown
    }
  }

  /// Backward-compatible overload accepting `limit`.
  public static func listedRuns(
    limit: Int?, in database: CatalogDatabasePool,
    processExists: (Int32) -> Bool = processExists
  ) throws -> [RunRecord] {
    try listedRuns(query: RunQuery(limit: limit), in: database, processExists: processExists)
  }

  public static func run(
    _ id: Int64, in database: CatalogDatabasePool,
    processExists: (Int32) -> Bool = processExists
  ) throws -> RunRecord? {
    try markInterrupted(in: database, processExists: processExists)
    return try database.read { db in
      try Row.fetchOne(db, sql: "\(runSelectSQL) WHERE run.id = ?", arguments: [id])
        .map(RunRecord.init(row:))
    }
  }

  /// Formats a run's events as plain text (`HH:mm:ss  summaryLine`, one per line) for export.
  public static func exportText(
    run: RunRecord, events: [RunEventRecord], timeZone: TimeZone = .current
  ) -> String {
    let timeFormatter = DateFormatter()
    timeFormatter.locale = Locale(identifier: "en_GB")
    timeFormatter.timeZone = timeZone
    timeFormatter.dateFormat = "HH:mm:ss"
    return events.map { record in
      let time = parseTimestamp(record.at).map { timeFormatter.string(from: $0) } ?? ""
      if time.isEmpty { return record.event.summaryLine }
      return "\(time)  \(record.event.summaryLine)"
    }.joined(separator: "\n")
  }

  /// Formats a run's events as JSONL (one raw JSON event per line) for export.
  public static func exportJSONL(events: [RunEventRecord]) -> String {
    events.map(\.jsonLine).joined(separator: "\n")
  }

  public static func events(of runID: Int64, in database: CatalogDatabasePool) throws -> [RunEventRecord] {
    try database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT seq, at, level, type, data FROM run_event WHERE run_id = ? ORDER BY seq",
        arguments: [runID]
      ).map(eventRecord(row:))
    }
  }

  /// The events of a run after `seq`, in order — the activity panel's
  /// incremental read. Read-only.
  public static func events(
    of runID: Int64, after seq: Int, in database: CatalogDatabasePool
  ) throws -> [RunEventRecord] {
    try database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT seq, at, level, type, data FROM run_event WHERE run_id = ? AND seq > ? ORDER BY seq",
        arguments: [runID, seq]
      ).map(eventRecord(row:))
    }
  }

  static func eventRecord(row: Row) throws -> RunEventRecord {
    let levelValue: String = row["level"]
    guard let level = RunLevel(rawValue: levelValue) else {
      throw RunLogError.corrupt("level \(levelValue)")
    }
    return RunEventRecord(
      seq: row["seq"], at: row["at"], level: level,
      event: try RunEvent(type: row["type"], data: row["data"]))
  }

  private static func markInterrupted(
    in database: CatalogDatabasePool, processExists: (Int32) -> Bool
  ) throws {
    let running = try database.read { db in
      try Row.fetchAll(db, sql: "SELECT id, pid FROM run WHERE state = 'running'")
        .map { (id: $0["id"] as Int64, pid: $0["pid"] as Int32?) }
    }
    let gone = running.filter { run in run.pid.map { !processExists($0) } ?? true }
    guard !gone.isEmpty else { return }
    try database.write { db in
      for run in gone {
        try db.execute(
          sql: "UPDATE run SET state = 'interrupted' WHERE id = ? AND state = 'running'",
          arguments: [run.id])
      }
    }
  }
}
