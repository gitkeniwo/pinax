import Foundation
import GRDB

public enum UsageCatalogError: Error, Equatable, CustomStringConvertible {
  case unsupportedSchema(Int)
  case projectMismatch(expected: String, actual: String)
  case projectNotFound(String)
  case emptyScanRejected(previousFoundCount: Int)
  case invalidDocumentField(String)

  public var description: String {
    switch self {
    case let .unsupportedSchema(schema):
      return "Unsupported usage schema \(schema)."
    case let .projectMismatch(expected, actual):
      return "Usage document is for project '\(actual)', not '\(expected)'."
    case let .projectNotFound(slug):
      return "Project '\(slug)' does not exist."
    case let .emptyScanRejected(previousFoundCount):
      return
        "The empty scan was rejected because the previous scan found \(previousFoundCount) refs. Use --allow-empty to accept it."
    case let .invalidDocumentField(field):
      return "Invalid usage document field '\(field)'."
    }
  }
}

public struct UsageReference: Codable, Equatable, Sendable {
  public let rawURL: String
  public let sourceReference: String
  public let kind: String

  public init(rawURL: String, sourceReference: String, kind: String = "markdown") {
    self.rawURL = rawURL
    self.sourceReference = sourceReference
    self.kind = kind
  }

  enum CodingKeys: String, CodingKey {
    case kind
    case rawURL = "raw_url"
    case sourceReference = "source_ref"
  }
}

public struct UsageDocument: Codable, Equatable, Sendable {
  public let schema: Int
  public let project: String
  public let sourceRevision: String?
  public let coverage: [String]
  public let refs: [UsageReference]

  public init(
    schema: Int = 1,
    project: String,
    sourceRevision: String? = nil,
    coverage: [String] = [],
    refs: [UsageReference]
  ) {
    self.schema = schema
    self.project = project
    self.sourceRevision = sourceRevision
    self.coverage = coverage
    self.refs = refs
  }

  enum CodingKeys: String, CodingKey {
    case schema, project, coverage, refs
    case sourceRevision = "source_rev"
  }

  public init(from decoder: Decoder) throws {
    do {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      schema = try container.decode(Int.self, forKey: .schema)
      guard schema == 1 else { throw UsageCatalogError.unsupportedSchema(schema) }
      project = try container.decode(String.self, forKey: .project)
      sourceRevision = try container.decodeIfPresent(String.self, forKey: .sourceRevision)
      coverage = try container.decodeIfPresent([String].self, forKey: .coverage) ?? []
      refs = try container.decodeIfPresent([UsageReference].self, forKey: .refs) ?? []
    } catch let error as UsageCatalogError {
      throw error
    } catch let error as DecodingError {
      throw UsageCatalogError.invalidDocumentField(Self.fieldPath(for: error))
    }
  }

  private static func fieldPath(for error: DecodingError) -> String {
    let path: [CodingKey]
    switch error {
    case let .keyNotFound(key, context):
      path = context.codingPath + [key]
    case let .typeMismatch(_, context), let .valueNotFound(_, context):
      path = context.codingPath
    case let .dataCorrupted(context):
      path = context.codingPath
    @unknown default:
      return "unknown"
    }
    guard !path.isEmpty else { return "document" }
    return path.map { key in
      key.intValue.map { "[\($0)]" } ?? key.stringValue
    }.joined(separator: ".").replacingOccurrences(of: ".[", with: "[")
  }
}

public struct UsageSyncResult: Equatable, Sendable {
  public let scanID: Int64
  public let foundCount: Int

  public init(scanID: Int64, foundCount: Int) {
    self.scanID = scanID
    self.foundCount = foundCount
  }
}

public struct UsageReportItem: Codable, Equatable, Sendable {
  public let rawURL: String
  public let sourceReference: String
  public let kind: String
  public let sha256: String?
  public let key: String?
  public let firstSeen: String
  public let lastSeen: String

  public init(
    rawURL: String,
    sourceReference: String,
    kind: String,
    sha256: String?,
    key: String?,
    firstSeen: String,
    lastSeen: String
  ) {
    self.rawURL = rawURL
    self.sourceReference = sourceReference
    self.kind = kind
    self.sha256 = sha256
    self.key = key
    self.firstSeen = firstSeen
    self.lastSeen = lastSeen
  }

  enum CodingKeys: String, CodingKey {
    case kind, sha256, key
    case rawURL = "raw_url"
    case sourceReference = "source_ref"
    case firstSeen = "first_seen"
    case lastSeen = "last_seen"
  }
}

public struct UsageReport: Codable, Equatable, Sendable {
  public let schema: Int
  public let project: String
  public let items: [UsageReportItem]
  public let hasCompletedScan: Bool

  public init(
    schema: Int = 1,
    project: String,
    items: [UsageReportItem],
    hasCompletedScan: Bool = true
  ) {
    self.schema = schema
    self.project = project
    self.items = items
    self.hasCompletedScan = hasCompletedScan
  }

  enum CodingKeys: String, CodingKey {
    case schema, project, items
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    schema = try container.decode(Int.self, forKey: .schema)
    project = try container.decode(String.self, forKey: .project)
    items = try container.decode([UsageReportItem].self, forKey: .items)
    hasCompletedScan = true
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(schema, forKey: .schema)
    try container.encode(project, forKey: .project)
    try container.encode(items, forKey: .items)
  }
}

public struct OrphanReport: Sendable {
  public let assets: [CatalogAssetItem]
  /// Under-scanned projects; a not-tracked project is never one.
  public let unscannedProjects: [String]
  /// Every project each candidate — in `assets` or `untracked` — belongs
  /// to, by asset id, slugs sorted. A candidate in no project has no entry.
  public let projectSlugs: [Int64: [String]]
  /// Candidates whose every project is not tracked: used
  /// where Pinax cannot scan, so never orphan candidates. Report order.
  public let untracked: [CatalogAssetItem]
  /// The not-tracked projects in the report's scope, sorted.
  public let notTrackedProjects: [String]
  /// Every not-tracked project, whatever the scope, sorted: a candidate
  /// also in one of these is judged by its tracked projects alone.
  public let notTrackedSlugs: [String]

  public init(
    assets: [CatalogAssetItem],
    unscannedProjects: [String],
    projectSlugs: [Int64: [String]] = [:],
    untracked: [CatalogAssetItem] = [],
    notTrackedProjects: [String] = [],
    notTrackedSlugs: [String] = []
  ) {
    self.assets = assets
    self.unscannedProjects = unscannedProjects
    self.projectSlugs = projectSlugs
    self.untracked = untracked
    self.notTrackedProjects = notTrackedProjects
    self.notTrackedSlugs = notTrackedSlugs
  }

  /// The not-tracked projects the `untracked` assets are in, sorted.
  public var untrackedProjects: [String] {
    Array(Set(untracked.flatMap { $0.asset.id.flatMap { projectSlugs[$0] } ?? [] })).sorted()
  }
}

public enum CatalogUsage {
  public static func sync(
    _ document: UsageDocument,
    project expectedProject: String,
    in database: CatalogDatabasePool,
    now: Date = Date(),
    allowEmpty: Bool = false,
    recordRun: Bool = false
  ) throws -> UsageSyncResult {
    let runID: Int64?
    if recordRun {
      let id = try RunLog.start(
        kind: .usageSync,
        dryRun: false,
        params: ActivityRunParams(subject: expectedProject),
        in: database,
        now: now
      )
      try RunLog.append(
        .activityStarted(ActivityStartedEvent(subject: expectedProject)),
        to: id, in: database, now: now
      )
      runID = id
    } else {
      runID = nil
    }

    do {
      let result = try performSync(
        document, project: expectedProject, in: database, now: now, allowEmpty: allowEmpty)
      if let runID {
        let distinctFiles = Set(
          document.refs.map { MissingDocumentReference.parse(sourceReference: $0.sourceReference).relativePath }
        ).count
        let filesLabel = "\(distinctFiles) \(distinctFiles == 1 ? "file" : "files")"
        let refsLabel = "\(result.foundCount) \(result.foundCount == 1 ? "ref" : "refs")"
        try RunLog.append(
          [
            .scanSourceFinished(
              ScanSourceFinishedEvent(source: expectedProject, files: distinctFiles, refs: result.foundCount)),
            .activityFinished(ActivityFinishedEvent(detail: "\(filesLabel), \(refsLabel)")),
          ],
          to: runID, in: database, now: now
        )
        try RunLog.finish(
          runID,
          state: .finished,
          summary: ScanRunSummary(files: distinctFiles, refs: result.foundCount, warnings: 0, errors: 0),
          in: database,
          now: now
        )
      }
      return result
    } catch {
      if let runID {
        let message = String(describing: error)
        _ = try? RunLog.append(
          [
            .scanFailed(ScanFailedEvent(source: expectedProject, error: message)),
            .activityFinished(ActivityFinishedEvent(detail: message, failed: true)),
          ],
          to: runID, in: database, now: now
        )
        try? RunLog.finish(
          runID,
          state: .failed,
          summary: ScanRunSummary(errors: 1),
          in: database,
          now: now
        )
      }
      throw error
    }
  }

  private static func performSync(
    _ document: UsageDocument,
    project expectedProject: String,
    in database: CatalogDatabasePool,
    now: Date,
    allowEmpty: Bool
  ) throws -> UsageSyncResult {
    guard document.schema == 1 else {
      throw UsageCatalogError.unsupportedSchema(document.schema)
    }
    guard document.project == expectedProject else {
      throw UsageCatalogError.projectMismatch(expected: expectedProject, actual: document.project)
    }
    let timestamp = timestamp(now)
    return try database.write { db in
      guard var project = try Project.filter(Column("slug") == expectedProject).fetchOne(db) else {
        throw UsageCatalogError.projectNotFound(expectedProject)
      }
      guard let projectID = project.id else {
        throw UsageCatalogError.projectNotFound(expectedProject)
      }
      if !allowEmpty, document.refs.isEmpty, let previousScanID = project.lastScanID {
        let previousFoundCount =
          try Int.fetchOne(
            db,
            sql: "SELECT found_count FROM scan WHERE id = ?",
            arguments: [previousScanID]
          ) ?? 0
        if previousFoundCount > 0 {
          throw UsageCatalogError.emptyScanRejected(previousFoundCount: previousFoundCount)
        }
      }
      let domains = try CatalogDomains.resolving(in: db)
      let coverageData = try JSONEncoder().encode(document.coverage)
      var scan = Scan(
        projectID: projectID,
        startedAt: timestamp,
        sourceRevision: document.sourceRevision,
        coverage: String(decoding: coverageData, as: UTF8.self)
      )
      scan = try scan.insertAndFetch(db)
      guard let scanID = scan.id else { throw UsageCatalogError.projectNotFound(expectedProject) }

      let assetIDByURL = try resolveAssetIDs(
        for: document.refs.lazy.map(\.rawURL), domains: domains, in: db)

      var existingIdentities = Set<UsageReference.Identity>()
      let identityCursor = try Row.fetchCursor(
        db,
        sql: "SELECT source_ref, raw_url, kind FROM usage WHERE project_id = ?",
        arguments: [projectID])
      while let row = try identityCursor.next() {
        existingIdentities.insert(
          UsageReference.Identity(
            sourceReference: row["source_ref"],
            rawURL: row["raw_url"],
            kind: row["kind"]))
      }

      let upsertStmt = try db.cachedStatement(sql: """
        INSERT INTO usage
          (project_id, asset_id, raw_url, source_ref, kind, first_seen, last_seen, last_scan_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(project_id, source_ref, raw_url, kind) DO UPDATE SET
          asset_id = excluded.asset_id,
          last_seen = excluded.last_seen,
          last_scan_id = excluded.last_scan_id
        """)

      for reference in document.refs {
        let assetID = assetIDByURL[reference.rawURL]
        let identity = UsageReference.Identity(
          sourceReference: reference.sourceReference,
          rawURL: reference.rawURL,
          kind: reference.kind)
        if let assetID,
          !existingIdentities.contains(identity),
          var existing =
            try Usage
            .filter(Column("project_id") == projectID)
            .filter(Column("source_ref") == reference.sourceReference)
            .filter(Column("kind") == reference.kind)
            .filter(Column("asset_id") == assetID)
            .filter(Column("last_scan_id") != scanID)
            .order(Column("first_seen"))
            .fetchOne(db),
          existing.rawURL != reference.rawURL
        {
          existingIdentities.remove(
            UsageReference.Identity(
              sourceReference: existing.sourceReference,
              rawURL: existing.rawURL,
              kind: existing.kind))
          existingIdentities.insert(identity)
          existing.rawURL = reference.rawURL
          existing.lastSeen = timestamp
          existing.lastScanID = scanID
          try existing.update(db)
          continue
        }
        existingIdentities.insert(identity)
        try upsertStmt.execute(
          arguments: [
            projectID, assetID, reference.rawURL, reference.sourceReference, reference.kind,
            timestamp, timestamp, scanID,
          ])
      }

      scan.finishedAt = timestamp
      scan.foundCount = document.refs.count
      try scan.update(db)
      project.lastScanID = scanID
      project.updatedAt = timestamp
      try project.update(db)
      return UsageSyncResult(scanID: scanID, foundCount: document.refs.count)
    }
  }

  private struct BackendKey: Hashable {
    let backendID: Int64
    let key: String
  }

  private static func resolveAssetIDs<S: Sequence<String>>(
    for rawURLs: S, domains: [CatalogDomain], in db: GRDB.Database
  ) throws -> [String: Int64] {
    let distinctURLs = Set(rawURLs)
    guard !distinctURLs.isEmpty, !domains.isEmpty else { return [:] }
    let compiled = URLResolver.CompiledDomains(domains: domains)
    var matchesByURL: [String: [(backendID: Int64, key: String)]] = [:]
    var keysByBackend: [Int64: Set<String>] = [:]
    for rawURL in distinctURLs {
      let candidates = compiled.matches(rawURL)
      if !candidates.isEmpty {
        matchesByURL[rawURL] = candidates
        for target in candidates {
          keysByBackend[target.backendID, default: []].insert(target.key)
        }
      }
    }
    guard !keysByBackend.isEmpty else { return [:] }
    var assetIDByBackendKey: [BackendKey: Int64] = [:]
    for (backendID, keys) in keysByBackend {
      try CatalogAssets.forEachChunk(keys) { chunk, placeholders in
        let rows = try Row.fetchAll(
          db,
          sql: "SELECT key, id FROM asset WHERE backend_id = ? AND key IN (\(placeholders))",
          arguments: StatementArguments([backendID] + chunk))
        for row in rows {
          assetIDByBackendKey[BackendKey(backendID: backendID, key: row["key"])] = row["id"]
        }
      }
    }
    var resolved: [String: Int64] = [:]
    resolved.reserveCapacity(matchesByURL.count)
    for (rawURL, candidates) in matchesByURL {
      for target in candidates {
        if let id = assetIDByBackendKey[BackendKey(backendID: target.backendID, key: target.key)] {
          resolved[rawURL] = id
          break
        }
      }
    }
    return resolved
  }

  /// The one rule that ties a usage URL to an asset: the key on whichever
  /// backend's domain the URL is on — current or old, the project's upload
  /// backend or not — looked up by `(backend, key)`. `sync` and
  /// `relinkUnmatched` both go through here, so a relink can never disagree
  /// with a rescan.
  static func usageAssetID(
    for rawURL: String, domains: [CatalogDomain], db: GRDB.Database
  ) throws -> Int64? {
    for target in URLResolver.matches(rawURL, domains: domains) {
      if let id = try Int64.fetchOne(
        db,
        sql: "SELECT id FROM asset WHERE backend_id = ? AND key = ?",
        arguments: [target.backendID, target.key])
      {
        return id
      }
    }
    return nil
  }

  /// After a claim, point the unmatched rows of each project's
  /// latest scan at the assets that now exist — by `usageAssetID`, the
  /// rule `sync` uses — without reading any file or starting a scan. Every
  /// newly linked asset's `updated_at` is stamped so `changeStamp` moves and
  /// the app refetches. Returns how many usage rows were linked.
  @discardableResult
  public static func relinkUnmatched(
    projects slugs: [String]? = nil,
    in database: CatalogDatabasePool,
    now: Date = Date()
  ) async throws -> Int {
    let stamp = timestamp(now)
    return try await database.write { db in
      try relinkUnmatched(projects: slugs, stamp: stamp, db: db)
    }
  }

  static func relinkUnmatched(
    projects slugs: [String]?, stamp: String, db: GRDB.Database
  ) throws -> Int {
    var request = Project.order(Column("slug"))
    if let slugs {
      request = request.filter(slugs.contains(Column("slug")))
    }
    var linked = 0
    var linkedAssets = Set<Int64>()
    let domains = try CatalogDomains.resolving(in: db)
    var unmatchedRows: [(id: Int64, rawURL: String)] = []
    for project in try request.fetchAll(db) {
      guard let projectID = project.id, let scanID = project.lastScanID else { continue }
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT id, raw_url FROM usage
          WHERE project_id = ? AND last_scan_id = ? AND asset_id IS NULL
          ORDER BY id
          """,
        arguments: [projectID, scanID])
      for row in rows {
        unmatchedRows.append((row["id"], row["raw_url"]))
      }
    }
    guard !unmatchedRows.isEmpty else { return 0 }
    let resolved = try resolveAssetIDs(
      for: unmatchedRows.lazy.map(\.rawURL), domains: domains, in: db)
    if !resolved.isEmpty {
      let updateStmt = try db.cachedStatement(sql: "UPDATE usage SET asset_id = ? WHERE id = ?")
      for item in unmatchedRows {
        guard let assetID = resolved[item.rawURL] else { continue }
        try updateStmt.execute(arguments: [assetID, item.id])
        linked += 1
        linkedAssets.insert(assetID)
      }
      try CatalogAssets.forEachIDChunk(linkedAssets.sorted()) { chunk, placeholders in
        try db.execute(
          sql: "UPDATE asset SET updated_at = ? WHERE id IN (\(placeholders)) AND updated_at < ?",
          arguments: StatementArguments([stamp] + chunk + [stamp]))
      }
    }
    return linked
  }

  public static func report(
    project slug: String,
    in database: CatalogDatabasePool
  ) throws -> UsageReport {
    try database.read { db in
      try fetchReport(project: slug, in: db)
    }
  }

  public static func report(
    project slug: String,
    in database: CatalogDatabasePool
  ) async throws -> UsageReport {
    try await database.read { db in
      try fetchReport(project: slug, in: db)
    }
  }

  private static func fetchReport(
    project slug: String,
    in db: GRDB.Database
  ) throws -> UsageReport {
    guard let project = try Project.filter(Column("slug") == slug).fetchOne(db),
      let projectID = project.id
    else {
      throw UsageCatalogError.projectNotFound(slug)
    }
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT u.raw_url, u.source_ref, u.kind, a.sha256, a.key, u.first_seen, u.last_seen
        FROM usage u
        LEFT JOIN asset a ON a.id = u.asset_id
        WHERE u.project_id = ? AND u.last_scan_id = ?
        ORDER BY u.source_ref, u.raw_url, u.kind
        """,
      arguments: [projectID, project.lastScanID]
    )
    return UsageReport(
      project: slug,
      items: rows.map { row in
        UsageReportItem(
          rawURL: row["raw_url"],
          sourceReference: row["source_ref"],
          kind: row["kind"],
          sha256: row["sha256"],
          key: row["key"],
          firstSeen: row["first_seen"],
          lastSeen: row["last_seen"]
        )
      },
      hasCompletedScan: project.lastScanID != nil
    )
  }

  public static func orphans(
    project slug: String? = nil,
    minimumScans: Int = 2,
    in database: CatalogDatabasePool
  ) throws -> OrphanReport {
    try database.read { db in
      try fetchOrphans(project: slug, minimumScans: minimumScans, in: db)
    }
  }

  public static func orphans(
    project slug: String? = nil,
    minimumScans: Int = 2,
    in database: CatalogDatabasePool
  ) async throws -> OrphanReport {
    try await database.read { db in
      try fetchOrphans(project: slug, minimumScans: minimumScans, in: db)
    }
  }

  private static func fetchOrphans(
    project slug: String?,
    minimumScans: Int,
    in db: GRDB.Database
  ) throws -> OrphanReport {
    let project: Project?
    if let slug {
      guard let found = try Project.filter(Column("slug") == slug).fetchOne(db) else {
        throw UsageCatalogError.projectNotFound(slug)
      }
      project = found
    } else {
      project = nil
    }
    let assets: [Asset]
    if let projectID = project?.id {
      assets = try Asset.fetchAll(
        db,
        sql: """
          SELECT DISTINCT a.*
          FROM asset a
          JOIN asset_project ap ON ap.asset_id = a.id
          WHERE a.state = 'active' AND a.pinned = 0 AND a.favorite = 0 AND ap.project_id = ?
            AND NOT EXISTS (
              SELECT 1 FROM usage u
              JOIN project p ON p.id = u.project_id
              WHERE u.asset_id = a.id
                AND u.project_id = ?
                AND u.last_scan_id IS NOT NULL
                AND u.last_scan_id = p.last_scan_id
            )
          ORDER BY a.uploaded_at, a.id
          """,
        arguments: [projectID, projectID]
      )
    } else {
      assets = try Asset.fetchAll(
        db,
        sql: """
          SELECT a.*
          FROM asset a
          WHERE a.state = 'active' AND a.pinned = 0 AND a.favorite = 0
            AND NOT EXISTS (
              SELECT 1 FROM usage u
              JOIN project p ON p.id = u.project_id
              WHERE u.asset_id = a.id
                AND u.last_scan_id IS NOT NULL
                AND u.last_scan_id = p.last_scan_id
            )
          ORDER BY a.uploaded_at, a.id
          """
      )
    }
    let backendByID: [Int64: Backend]
    if assets.isEmpty {
      backendByID = [:]
    } else {
      let backendIDs = Set(assets.map(\.backendID))
      let backends = try Backend.filter(backendIDs.contains(Column("id"))).fetchAll(db)
      backendByID = Dictionary(
        uniqueKeysWithValues: backends.compactMap { backend in backend.id.map { ($0, backend) } }
      )
    }
    let notTracked = Set(
      try Project.fetchAll(db)
        .filter { ProjectSettings(meta: $0.meta).usageTracking == .notTracked }
        .map(\.slug))
    var unscanned: [String]
    if let project {
      let scanCount =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM scan WHERE project_id = ? AND finished_at IS NOT NULL",
          arguments: [project.id]
        ) ?? 0
      unscanned = scanCount < minimumScans ? [project.slug] : []
    } else {
      unscanned = try String.fetchAll(
        db,
        sql: """
          SELECT p.slug
          FROM project p
          LEFT JOIN scan s ON s.project_id = p.id AND s.finished_at IS NOT NULL
          GROUP BY p.id
          HAVING COUNT(s.id) < ?
          ORDER BY p.slug
          """,
        arguments: [minimumScans]
      )
    }
    let candidateIDs = assets.compactMap(\.id)
    var projectSlugs: [Int64: [String]] = [:]
    if !candidateIDs.isEmpty {
      try CatalogAssets.forEachIDChunk(candidateIDs) { chunk, placeholders in
        let rows = try Row.fetchAll(
          db,
          sql: """
            SELECT ap.asset_id, p.slug
            FROM asset_project ap
            JOIN project p ON p.id = ap.project_id
            WHERE ap.asset_id IN (\(placeholders))
            ORDER BY p.slug
            """,
          arguments: StatementArguments(chunk)
        )
        for row in rows {
          let assetID: Int64 = row["asset_id"]
          projectSlugs[assetID, default: []].append(row["slug"])
        }
      }
    }
    unscanned.removeAll(where: notTracked.contains)
    // A candidate in no project, or in any tracked one, stays a candidate:
    // the tracked projects' scans decide it.
    var candidates: [CatalogAssetItem] = []
    var untracked: [CatalogAssetItem] = []
    for asset in assets {
      guard let backend = backendByID[asset.backendID] else { continue }
      let item = CatalogAssetItem(asset: asset, backend: backend)
      let slugs = asset.id.flatMap { projectSlugs[$0] } ?? []
      if !slugs.isEmpty && slugs.allSatisfy(notTracked.contains) {
        untracked.append(item)
      } else {
        candidates.append(item)
      }
    }
    return OrphanReport(
      assets: candidates,
      unscannedProjects: unscanned,
      projectSlugs: projectSlugs,
      untracked: untracked,
      notTrackedProjects: notTracked.filter { project == nil || $0 == project?.slug }.sorted(),
      notTrackedSlugs: notTracked.sorted()
    )
  }

  public static func externals(
    project slug: String? = nil,
    in database: CatalogDatabasePool
  ) throws -> [UsageReportItem] {
    try database.read { db in
      var conditions = ["u.asset_id IS NULL", "u.last_scan_id = p.last_scan_id"]
      var arguments: [DatabaseValueConvertible?] = []
      if let slug {
        guard try Project.filter(Column("slug") == slug).fetchCount(db) == 1 else {
          throw UsageCatalogError.projectNotFound(slug)
        }
        conditions.append("p.slug = ?")
        arguments.append(slug)
      }
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT u.raw_url, u.source_ref, u.kind, u.first_seen, u.last_seen
          FROM usage u
          JOIN project p ON p.id = u.project_id
          WHERE \(conditions.joined(separator: " AND "))
          ORDER BY p.slug, u.source_ref, u.raw_url, u.kind
          """,
        arguments: StatementArguments(arguments)
      )
      return rows.map { row in
        UsageReportItem(
          rawURL: row["raw_url"],
          sourceReference: row["source_ref"],
          kind: row["kind"],
          sha256: nil,
          key: nil,
          firstSeen: row["first_seen"],
          lastSeen: row["last_seen"]
        )
      }
    }
  }

  private static func timestamp(_ date: Date) -> String {
    ThreadLocalFormatters.internetISO8601String(from: date)
  }
}
