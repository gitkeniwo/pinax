import Darwin
import Foundation
import GRDB

public enum DatabaseLocationWarning: Equatable, Sendable {
  case unsafeExistingDatabase(problem: String)
}

/// Why a database does not belong where it is.
public enum LibraryLocationHazard: Equatable, Sendable {
  /// In a folder that a service copies elsewhere; nil when it is not known
  /// which one.
  case synced(SyncService?)
  case networkVolume
}

public enum SyncService: String, Equatable, Sendable {
  case iCloudDrive = "iCloud Drive"
  case dropbox = "Dropbox"
  case googleDrive = "Google Drive"
  case oneDrive = "OneDrive"

  public var name: String { rawValue }

  /// By the name of its folder in `~/Library/CloudStorage`, such as
  /// `GoogleDrive-someone@example.com`.
  init?(cloudStorageFolder name: String) {
    let name = name.lowercased()
    if name.hasPrefix("dropbox") {
      self = .dropbox
    } else if name.hasPrefix("googledrive") {
      self = .googleDrive
    } else if name.hasPrefix("onedrive") {
      self = .oneDrive
    } else if name.hasPrefix("icloud") {
      self = .iCloudDrive
    } else {
      return nil
    }
  }
}

/// What macOS says about an existing file or folder.
public struct LocationProbe: Sendable {
  public var isInICloud: @Sendable (URL) -> Bool
  public var isOnNetworkVolume: @Sendable (URL) -> Bool

  public init(
    isInICloud: @escaping @Sendable (URL) -> Bool,
    isOnNetworkVolume: @escaping @Sendable (URL) -> Bool
  ) {
    self.isInICloud = isInICloud
    self.isOnNetworkVolume = isOnNetworkVolume
  }

  public static let system = LocationProbe(
    isInICloud: {
      (try? $0.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    },
    isOnNetworkVolume: {
      var st = statfs()
      guard statfs($0.path, &st) == 0 else { return false }
      return (st.f_flags & UInt32(MNT_LOCAL)) == 0
    })
}

public enum DatabasePathSafety {
  public static func problem(
    at databaseURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    probe: LocationProbe = .system
  ) -> String? {
    let assessment = assessHazard(at: databaseURL, homeDirectory: homeDirectory, probe: probe)
    switch assessment.hazard {
    case .synced:
      return "The database path is inside a synced storage directory: \(assessment.path)"
    case .networkVolume:
      return "The database path is on a network filesystem: \(assessment.path)"
    case nil:
      return nil
    }
  }

  public static func hazard(
    at databaseURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    probe: LocationProbe = .system
  ) -> LibraryLocationHazard? {
    assessHazard(at: databaseURL, homeDirectory: homeDirectory, probe: probe).hazard
  }

  private static func assessHazard(
    at databaseURL: URL,
    homeDirectory: URL,
    probe: LocationProbe
  ) -> (hazard: LibraryLocationHazard?, path: String) {
    let path = DBLocation.realPath(of: databaseURL.path)
    let home = DBLocation.realPath(of: homeDirectory.path)
    // Most Macs' volumes ignore case.
    func isInside(_ root: String) -> Bool {
      (path + "/").range(of: root + "/", options: [.anchored, .caseInsensitive]) != nil
    }
    let cloudStorage = "\(home)/Library/CloudStorage"
    if isInside(cloudStorage) {
      let folder = path.dropFirst(cloudStorage.count).split(separator: "/").first
      return (.synced(folder.flatMap { SyncService(cloudStorageFolder: String($0)) }), path)
    }
    if isInside("\(home)/Library/Mobile Documents") { return (.synced(.iCloudDrive), path) }
    if isInside("\(home)/Dropbox") { return (.synced(.dropbox), path) }

    var existing = URL(fileURLWithPath: path)
    while Darwin.access(existing.path, F_OK) != 0, existing.path != "/" {
      existing.deleteLastPathComponent()
    }
    // Documents and Desktop keep their usual paths while iCloud syncs them,
    // so the folders on the way there are asked too (stopping before `home`
    // and `/` since macOS never syncs the home directory itself, `/Users`, or `/`).
    var folder = existing
    while folder.path != home && folder.path != "/" {
      if probe.isInICloud(folder) { return (.synced(.iCloudDrive), path) }
      folder.deleteLastPathComponent()
    }
    return (probe.isOnNetworkVolume(existing) ? .networkVolume : nil, path)
  }

  static func refuseNewDatabase(
    at databaseURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    probe: LocationProbe = .system,
    fileManager: FileManager = .default
  ) throws {
    guard !fileManager.fileExists(atPath: databaseURL.path),
      let problem = problem(at: databaseURL, homeDirectory: homeDirectory, probe: probe)
    else {
      return
    }
    throw DatabaseLocationError.unsafePath(problem)
  }

  /// - Parameter creating: an empty file that is there does not count as an
  ///   existing database.
  static func prepareToOpen(
    at databaseURL: URL,
    creating: Bool = false,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    probe: LocationProbe = .system,
    fileManager: FileManager = .default
  ) throws -> DatabaseLocationWarning? {
    guard let problem = problem(at: databaseURL, homeDirectory: homeDirectory, probe: probe)
    else {
      return nil
    }
    guard !creating, fileManager.fileExists(atPath: databaseURL.path) else {
      throw DatabaseLocationError.unsafePath(problem)
    }
    return .unsafeExistingDatabase(problem: problem)
  }
}

public enum DoctorStatus: String, Codable, Equatable, Sendable {
  case pass
  /// A legitimate state worth stating, not a fault — e.g. a backend
  /// registered without credentials for read-only use.
  case info
  case warning
  case failure
}

public struct DoctorCheck: Codable, Equatable, Sendable {
  public let name: String
  public let status: DoctorStatus
  public let detail: String

  public init(name: String, status: DoctorStatus, detail: String) {
    self.name = name
    self.status = status
    self.detail = detail
  }
}

public struct DoctorReport: Codable, Equatable, Sendable {
  public let schema: Int
  public let checks: [DoctorCheck]

  public init(schema: Int = 1, checks: [DoctorCheck]) {
    self.schema = schema
    self.checks = checks
  }

  public var hasFailures: Bool {
    checks.contains { $0.status == .failure }
  }
}

public enum CatalogDoctor {
  /// The report when there is no catalog to check.
  public static func report(noCatalog error: CatalogFileError) -> DoctorReport {
    DoctorReport(checks: [
      DoctorCheck(name: "catalog", status: .failure, detail: error.description)
    ])
  }

  public static func run(
    database: CatalogDatabasePool,
    databaseURL: URL,
    credentialExists: (String) throws -> Bool,
    now: Date = Date(),
    recordRun: Bool = true
  ) throws -> DoctorReport {
    var checks: [DoctorCheck] = []
    if let problem = DatabasePathSafety.problem(at: databaseURL) {
      checks.append(DoctorCheck(name: "database-location", status: .failure, detail: problem))
    } else {
      checks.append(
        DoctorCheck(
          name: "database-location",
          status: .pass,
          detail: databaseURL.standardizedFileURL.path
        ))
    }

    do {
      try database.read { db in
        let integrity = try String.fetchAll(db, sql: "PRAGMA integrity_check").joined(separator: "; ")
        checks.append(
          DoctorCheck(
            name: "integrity-check",
            status: integrity == "ok" ? .pass : .failure,
            detail: integrity
          ))
        let journalMode = (try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? "unknown")
          .lowercased()
        checks.append(
          DoctorCheck(
            name: "journal-mode",
            status: journalMode == "wal" ? .pass : .failure,
            detail: journalMode
          ))

        let projectCount = try Project.fetchCount(db)
        let assetCount = projectCount == 0 ? try Asset.fetchCount(db) : 0
        let unscanned = try String.fetchAll(
          db,
          sql: "SELECT slug FROM project WHERE last_scan_id IS NULL ORDER BY slug"
        )
        let usageScanStatus: DoctorStatus
        let usageScanDetail: String
        if projectCount == 0, assetCount > 0 {
          let assetLabel = assetCount == 1 ? "1 asset" : "\(assetCount) assets"
          usageScanStatus = .warning
          usageScanDetail =
            "\(assetLabel), 0 projects. Reindex does not restore projects, tags, or usage history."
        } else if projectCount == 0 {
          usageScanStatus = .pass
          usageScanDetail = "No projects exist."
        } else if unscanned.isEmpty {
          usageScanStatus = .pass
          usageScanDetail = "All projects have completed scans."
        } else {
          usageScanStatus = .warning
          usageScanDetail = unscanned.joined(separator: ", ")
        }
        checks.append(
          DoctorCheck(
            name: "usage-scans",
            status: usageScanStatus,
            detail: usageScanDetail
          ))

        let orphansByProject = try Row.fetchAll(
          db,
          sql: """
            SELECT p.slug AS slug, COUNT(*) AS n
            FROM usage u
            JOIN project p ON p.id = u.project_id
            WHERE u.asset_id IS NOT NULL
              AND NOT EXISTS (
                SELECT 1 FROM asset_project ap
                WHERE ap.asset_id = u.asset_id AND ap.project_id = u.project_id
              )
            GROUP BY p.slug
            ORDER BY p.slug
            """
        )
        if orphansByProject.isEmpty {
          checks.append(
            DoctorCheck(
              name: "usage-membership",
              status: .pass,
              detail: "Every referenced asset is a member of its referencing project."
            ))
        } else {
          let detail = orphansByProject.map { row in
            "\(row["slug"] as String): \(row["n"] as Int)"
          }.joined(separator: ", ")
          checks.append(
            DoctorCheck(
              name: "usage-membership",
              status: .warning,
              detail:
                "Projects reference assets that are not members of the project; their manifests "
                  + "omit these images while the site still uses them: \(detail). "
                  + "Re-add membership to repair."
            ))
        }

        let backends = try Backend.order(Column("slug")).fetchAll(db)
        var missingCredentials: [String] = []
        var credentialLess: [String] = []
        for backend in backends {
          if backend.keychainRef.isEmpty {
            // Registered with --no-credentials: read-only is a legitimate
            // state, not a fault.
            credentialLess.append(backend.slug)
          } else if try !credentialExists(backend.keychainRef) {
            missingCredentials.append(backend.slug)
          }
        }
        var detail = ""
        var status = DoctorStatus.pass
        if missingCredentials.isEmpty && credentialLess.isEmpty {
          detail = "All backend credentials are available."
        } else {
          var parts: [String] = []
          if !missingCredentials.isEmpty {
            status = .warning
            parts.append("missing credentials: " + missingCredentials.joined(separator: ", "))
          } else {
            status = .info
          }
          if !credentialLess.isEmpty {
            parts.append(
              "registered without credentials (read-only): "
                + credentialLess.joined(separator: ", "))
          }
          detail = parts.joined(separator: "; ")
        }
        checks.append(
          DoctorCheck(
            name: "backend-credentials",
            status: status,
            detail: detail
          ))

        // Absent when there is nothing to report, so the report is unchanged.
        if backends.isEmpty {
          checks.append(
            DoctorCheck(
              name: "backends", status: .warning,
              detail: CatalogConfiguration.noBackendsMessage))
        }
        if backends.count > 1 {
          let slugs = try String.fetchAll(
            db, sql: "SELECT slug FROM project WHERE backend_id IS NULL ORDER BY slug")
          if !slugs.isEmpty {
            checks.append(
              DoctorCheck(
                name: "project-backend", status: .warning,
                detail:
                  "Projects without a backend, so an upload has to name one. Set one with "
                  + "pinax project set --slug SLUG --backend BACKEND: "
                  + slugs.joined(separator: ", ")))
          }
        }

        checks.append(try domainCurrentCheck(db))
        checks.append(try domainHistoryCheck(db))

        // Deletes still owed to the bucket. Absent when there are none,
        // so the report is unchanged; rows removed with keep_remote are not
        // owed anything.
        let owed = try CatalogDeletion.pending(db).filter { !$0.keepRemote }
        if let oldest = owed.map(\.requestedAt).min() {
          let items = owed.map { item in
            "\(item.backendSlug):\(item.key) (\(item.lastError ?? "not tried yet"))"
          }
          checks.append(
            DoctorCheck(
              name: "pending-deletions",
              status: .warning,
              detail:
                "\(owed.count) removed from the catalog, not yet deleted from the bucket "
                + "(oldest \(oldest)): \(items.joined(separator: "; "))"
            ))
        }
      }
    } catch {
      if recordRun, (try? database.read { try $0.tableExists("run") }) == true {
        if let runID = try? RunLog.start(
          kind: .doctor, dryRun: false, params: ActivityRunParams(), in: database, now: now)
        {
          let message = String(describing: error)
          _ = try? RunLog.append(
            [
              .activityStarted(ActivityStartedEvent(subject: "catalog")),
              .maintenanceItem(
                MaintenanceItemEvent(verb: "Failed", object: "doctor", detail: message, level: .error)),
              .activityFinished(ActivityFinishedEvent(detail: message, failed: true)),
            ],
            to: runID, in: database, now: now)
          try? RunLog.finish(
            runID, state: .failed,
            summary: MaintenanceRunSummary(errors: 1, detail: message),
            in: database, now: now)
        }
      }
      throw error
    }

    checks.append(encodersCheck())

    let report = DoctorReport(checks: checks)
    if recordRun, (try? database.read { try $0.tableExists("run") }) == true {
      let runID = try RunLog.start(
        kind: .doctor, dryRun: false, params: ActivityRunParams(), in: database, now: now)
      var events: [RunEvent] = [.activityStarted(ActivityStartedEvent(subject: "catalog"))]
      var okCount = 0
      var warningCount = 0
      var errorCount = 0
      for check in checks {
        let verb: String
        let level: RunLevel
        switch check.status {
        case .pass:
          verb = "Passed"
          level = .info
          okCount += 1
        case .info:
          verb = "Checked"
          level = .info
          okCount += 1
        case .warning:
          verb = "Warning"
          level = .warning
          warningCount += 1
        case .failure:
          verb = "Failed"
          level = .error
          errorCount += 1
        }
        events.append(
          .maintenanceItem(
            MaintenanceItemEvent(verb: verb, object: check.name, detail: check.detail, level: level)))
      }
      var summaryParts: [String] = []
      if okCount > 0 { summaryParts.append("\(okCount) passed") }
      if warningCount > 0 {
        summaryParts.append("\(warningCount) \(warningCount == 1 ? "warning" : "warnings")")
      }
      if errorCount > 0 {
        summaryParts.append("\(errorCount) \(errorCount == 1 ? "failure" : "failures")")
      }
      let detail = summaryParts.isEmpty ? "0 checks" : summaryParts.joined(separator: ", ")
      events.append(
        .activityFinished(
          ActivityFinishedEvent(
            detail: detail, hasIssues: warningCount > 0, failed: errorCount > 0)))
      try RunLog.append(events, to: runID, in: database, now: now)
      try RunLog.finish(
        runID,
        state: errorCount > 0 ? .failed : .finished,
        summary: MaintenanceRunSummary(
          ok: okCount, warnings: warningCount, errors: errorCount, detail: detail),
        in: database,
        now: now)
    }
    return report
  }

  /// `backend.url_prefix` is a copy of the backend's current domain.
  /// Reported, never repaired.
  private static func domainCurrentCheck(_ db: GRDB.Database) throws -> DoctorCheck {
    let mismatches = try CatalogDomains.currentMismatches(in: db)
    guard !mismatches.isEmpty else {
      return DoctorCheck(
        name: "domain-current", status: .pass,
        detail: "Every backend's URL prefix is its current domain.")
    }
    let detail = mismatches.map { mismatch in
      "\(mismatch.backend): URL prefix \(mismatch.urlPrefix), current domain "
        + (mismatch.current ?? "none")
    }
    return DoctorCheck(
      name: "domain-current", status: .warning, detail: detail.joined(separator: "; "))
  }

  /// An older version of Pinax writes old domains to
  /// `backend_prefix_history` only, where this version does not look.
  private static func domainHistoryCheck(_ db: GRDB.Database) throws -> DoctorCheck {
    let missing = try CatalogDomains.historyOnlyPrefixes(in: db)
    guard !missing.isEmpty else {
      return DoctorCheck(
        name: "domain-history", status: .pass,
        detail: "Every domain in the prefix history is registered.")
    }
    let commands = missing.map { "pinax backend old-domain add \($0.backend) \($0.prefix)" }
    return DoctorCheck(
      name: "domain-history", status: .warning,
      detail:
        "Old domains an older version of Pinax recorded are not registered. Add them with: "
        + commands.joined(separator: "; "))
  }

  /// Non-blocking check for the optional external encoders (`cjpeg` and
  /// `oxipng`). Missing tools fall back to ImageIO and report `.warning`, never
  /// `.failure`.
  public static func encodersCheck(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    bundleURL: URL = Bundle.main.bundleURL,
    executableURL: URL? = Bundle.main.executableURL,
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> DoctorCheck {
    let cjpeg = locateEncoder(
      named: "cjpeg",
      envKey: "PINAX_CJPEG",
      homebrewPaths: [
        "/opt/homebrew/opt/mozjpeg/bin/cjpeg",
        "/usr/local/opt/mozjpeg/bin/cjpeg",
      ],
      environment: environment,
      bundleURL: bundleURL,
      executableURL: executableURL,
      isExecutable: isExecutable)
    let oxipng = locateEncoder(
      named: "oxipng",
      envKey: "PINAX_OXIPNG",
      homebrewPaths: [
        "/opt/homebrew/bin/oxipng",
        "/usr/local/bin/oxipng",
      ],
      environment: environment,
      bundleURL: bundleURL,
      executableURL: executableURL,
      isExecutable: isExecutable)
    return encodersCheck(cjpeg: cjpeg, oxipng: oxipng)
  }

  static func locateEncoder(
    named name: String,
    envKey: String,
    homebrewPaths: [String],
    environment: [String: String],
    bundleURL: URL,
    executableURL: URL?,
    isExecutable: (String) -> Bool
  ) -> URL? {
    if let override = environment[envKey], !override.isEmpty {
      return isExecutable(override) ? URL(fileURLWithPath: override) : nil
    }
    var candidates: [String] = [
      bundleURL.appendingPathComponent("Contents/Helpers/\(name)").path
    ]
    if let executable = executableURL?.resolvingSymlinksInPath() {
      let folder = executable.deletingLastPathComponent()
      candidates.append(folder.appendingPathComponent(name).path)
      candidates.append(
        folder.deletingLastPathComponent()
          .appendingPathComponent("libexec/pinax/\(name)").standardizedFileURL.path)
    }
    candidates.append(contentsOf: homebrewPaths)
    for path in candidates where isExecutable(path) {
      return URL(fileURLWithPath: path)
    }
    return nil
  }

  static func encodersCheck(cjpeg: URL?, oxipng: URL?) -> DoctorCheck {
    let status: DoctorStatus = (cjpeg != nil && oxipng != nil) ? .pass : .warning
    let cjpegDetail = cjpeg.map { "cjpeg: \($0.path)" } ?? "cjpeg: missing (falls back to ImageIO)"
    let oxipngDetail =
      oxipng.map { "oxipng: \($0.path)" } ?? "oxipng: missing (falls back to ImageIO)"
    return DoctorCheck(name: "encoders", status: status, detail: "\(cjpegDetail), \(oxipngDetail)")
  }
}

public struct CatalogBackupTables: Codable, Sendable {
  public let backends: [Backend]
  public let backendPrefixHistory: [BackendPrefixHistory]
  /// Nil in a backup written before the `domain` table; restore then fills
  /// the table from `backends` and `backendPrefixHistory`.
  public let domains: [CatalogDomain]?
  public let assets: [Asset]
  public let projects: [Project]
  public let assetProjects: [AssetProject]
  public let tags: [Tag]
  public let assetTags: [AssetTag]
  public let scans: [Scan]
  public let usages: [Usage]
  /// `v2_favorite_label`: the favourite asset ids and the label rows —
  /// `Asset` does not carry the `favorite` column, so it is exported here.
  public let assetFavorites: [Int64]
  public let assetLabels: [AssetLabelRow]
  /// Whether the decoded document carried the two `v2_favorite_label` keys.
  /// Not encoded: `create` always writes both.
  var hasFavoriteLabelKeys = true

  enum CodingKeys: String, CodingKey {
    case backends, domains, assets, projects, tags, scans, usages
    case backendPrefixHistory = "backend_prefix_history"
    case assetProjects = "asset_projects"
    case assetTags = "asset_tags"
    case assetFavorites = "asset_favorites"
    case assetLabels = "asset_labels"
  }
}

extension CatalogBackupTables {
  /// Backups written before `v2_favorite_label` (2026-09-24) lack
  /// `asset_favorites` and `asset_labels`; they decode as empty here and
  /// `CatalogBackup` rejects the omission when its migrations include v2.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    backends = try container.decode([Backend].self, forKey: .backends)
    backendPrefixHistory = try container.decode(
      [BackendPrefixHistory].self, forKey: .backendPrefixHistory)
    domains = try container.decodeIfPresent([CatalogDomain].self, forKey: .domains)
    assets = try container.decode([Asset].self, forKey: .assets)
    projects = try container.decode([Project].self, forKey: .projects)
    assetProjects = try container.decode([AssetProject].self, forKey: .assetProjects)
    tags = try container.decode([Tag].self, forKey: .tags)
    assetTags = try container.decode([AssetTag].self, forKey: .assetTags)
    scans = try container.decode([Scan].self, forKey: .scans)
    usages = try container.decode([Usage].self, forKey: .usages)
    let favorites = try container.decodeIfPresent([Int64].self, forKey: .assetFavorites)
    let labels = try container.decodeIfPresent([AssetLabelRow].self, forKey: .assetLabels)
    assetFavorites = favorites ?? []
    assetLabels = labels ?? []
    hasFavoriteLabelKeys = favorites != nil && labels != nil
  }
}

public struct AssetLabelRow: Codable, Equatable, Sendable {
  public let assetID: Int64
  public let label: String

  enum CodingKeys: String, CodingKey {
    case label
    case assetID = "asset_id"
  }
}

public struct CatalogBackup: Codable, Sendable {
  public let schema: Int
  public let generatedAt: String
  public let migrations: [String]
  public let tables: CatalogBackupTables
  /// Optional compress history records (manifests only, never backed-up image
  /// files). Absent in older backups and ignored by older app versions.
  public let compressHistory: [LocalCompressManifest]?

  enum CodingKeys: String, CodingKey {
    case schema, migrations, tables
    case generatedAt = "generated_at"
    case compressHistory = "compress_history"
  }

  public init(
    schema: Int = 1,
    generatedAt: String,
    migrations: [String],
    tables: CatalogBackupTables,
    compressHistory: [LocalCompressManifest]? = nil
  ) {
    self.schema = schema
    self.generatedAt = generatedAt
    self.migrations = migrations
    self.tables = tables
    self.compressHistory = compressHistory
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    schema = try container.decode(Int.self, forKey: .schema)
    generatedAt = try container.decode(String.self, forKey: .generatedAt)
    migrations = try container.decode([String].self, forKey: .migrations)
    tables = try container.decode(CatalogBackupTables.self, forKey: .tables)
    compressHistory = try container.decodeIfPresent(
      [LocalCompressManifest].self, forKey: .compressHistory)
    if migrations.contains(CatalogBackups.favoriteLabelMigration), !tables.hasFavoriteLabelKeys {
      throw DecodingError.keyNotFound(
        CatalogBackupTables.CodingKeys.assetFavorites,
        DecodingError.Context(
          codingPath: [CodingKeys.tables],
          debugDescription:
            "A backup made after \(CatalogBackups.favoriteLabelMigration) must carry "
            + "asset_favorites and asset_labels."))
    }
  }
}

public enum CatalogBackups {
  public static func create(
    from database: CatalogDatabasePool,
    now: Date = Date(),
    recordRun: Bool = true,
    compressHistory: [LocalCompressManifest]? = nil
  ) throws -> CatalogBackup {
    let backup: CatalogBackup
    do {
      backup = try database.read { db in
        let migrations = try String.fetchAll(
          db,
          sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid"
        )
        return CatalogBackup(
          generatedAt: ThreadLocalFormatters.internetISO8601String(from: now),
          migrations: migrations,
          tables: CatalogBackupTables(
            backends: try Backend.order(Column("id")).fetchAll(db),
            backendPrefixHistory: try BackendPrefixHistory.order(Column("id")).fetchAll(db),
            domains: try CatalogDomain.order(Column("id")).fetchAll(db),
            assets: try Asset.order(Column("id")).fetchAll(db),
            projects: try Project.order(Column("id")).fetchAll(db),
            assetProjects: try AssetProject.order(Column("asset_id"), Column("project_id")).fetchAll(
              db),
            tags: try Tag.order(Column("id")).fetchAll(db),
            assetTags: try AssetTag.order(Column("asset_id"), Column("tag_id")).fetchAll(db),
            scans: try Scan.order(Column("id")).fetchAll(db),
            usages: try Usage.order(Column("id")).fetchAll(db),
            assetFavorites: try Int64.fetchAll(
              db, sql: "SELECT id FROM asset WHERE favorite = 1 ORDER BY id"),
            assetLabels: try Row.fetchAll(
              db, sql: "SELECT asset_id, label FROM asset_label ORDER BY asset_id, label"
            ).map { AssetLabelRow(assetID: $0["asset_id"], label: $0["label"]) }
          ),
          compressHistory: compressHistory
        )
      }
    } catch {
      if recordRun, (try? database.read { try $0.tableExists("run") }) == true {
        if let runID = try? RunLog.start(
          kind: .backup, dryRun: false, params: ActivityRunParams(), in: database, now: now)
        {
          let message = String(describing: error)
          _ = try? RunLog.append(
            [
              .activityStarted(ActivityStartedEvent(subject: "catalog")),
              .maintenanceItem(
                MaintenanceItemEvent(verb: "Failed", object: "backup", detail: message, level: .error)),
              .activityFinished(ActivityFinishedEvent(detail: message, failed: true)),
            ],
            to: runID, in: database, now: now)
          try? RunLog.finish(
            runID, state: .failed,
            summary: MaintenanceRunSummary(errors: 1, detail: message),
            in: database, now: now)
        }
      }
      throw error
    }

    if recordRun, (try? database.read { try $0.tableExists("run") }) == true {
      let detail =
        "\(backup.tables.assets.count) assets, \(backup.tables.projects.count) projects, \(backup.tables.backends.count) backends"
      let runID = try RunLog.start(
        kind: .backup, dryRun: false, params: ActivityRunParams(subtitle: detail), in: database, now: now)
      try RunLog.append(
        [
          .activityStarted(ActivityStartedEvent(subject: "catalog")),
          .maintenanceItem(
            MaintenanceItemEvent(verb: "Exported", object: "backup", detail: detail, level: .info)),
          .activityFinished(ActivityFinishedEvent(detail: detail)),
        ],
        to: runID, in: database, now: now)
      try RunLog.finish(
        runID, state: .finished,
        summary: MaintenanceRunSummary(ok: 1, detail: detail),
        in: database, now: now)
    }
    return backup
  }

  /// Restores a backup into an empty catalog and records a `.restore` run if
  /// `recordRun` is true and the `run` table exists.
  @discardableResult
  public static func restore(
    _ backup: CatalogBackup,
    into database: CatalogDatabasePool,
    sourceName: String? = nil,
    recordRun: Bool,
    now: Date = Date()
  ) throws -> CatalogTableCounts {
    do {
      let counts = try restore(backup, into: database)
      if recordRun {
        try recordRestoreSuccess(counts: counts, sourceName: sourceName, in: database, now: now)
      }
      return counts
    } catch {
      if recordRun {
        recordRestoreFailure(sourceName: sourceName, error: error, in: database, now: now)
      }
      throw error
    }
  }

  /// Replaces an existing catalog with a backup and records a `.restore` run
  /// if `recordRun` is true and the `run` table exists.
  @discardableResult
  public static func replace(
    _ backup: CatalogBackup,
    into database: CatalogDatabasePool,
    confirmed: CatalogTableCounts,
    sourceName: String? = nil,
    recordRun: Bool,
    now: Date = Date()
  ) throws -> CatalogTableCounts {
    do {
      let counts = try replace(backup, into: database, confirmed: confirmed)
      if recordRun {
        try recordRestoreSuccess(counts: counts, sourceName: sourceName, in: database, now: now)
      }
      return counts
    } catch {
      if recordRun {
        recordRestoreFailure(sourceName: sourceName, error: error, in: database, now: now)
      }
      throw error
    }
  }

  private static func recordRestoreSuccess(
    counts: CatalogTableCounts,
    sourceName: String?,
    in database: CatalogDatabasePool,
    now: Date
  ) throws {
    guard (try? database.read { try $0.tableExists("run") }) == true else { return }
    let detail = "\(counts.assets) assets, \(counts.projects) projects, \(counts.backends) backends"
    let runID = try RunLog.start(
      kind: .restore,
      dryRun: false,
      params: ActivityRunParams(subject: sourceName, subtitle: detail),
      in: database,
      now: now
    )
    try RunLog.append(
      [
        .activityStarted(ActivityStartedEvent(subject: sourceName ?? "catalog")),
        .maintenanceItem(
          MaintenanceItemEvent(
            verb: "Restored", object: sourceName ?? "catalog", detail: detail, level: .info)),
        .activityFinished(ActivityFinishedEvent(detail: detail)),
      ],
      to: runID, in: database, now: now)
    try RunLog.finish(
      runID,
      state: .finished,
      summary: MaintenanceRunSummary(ok: 1, detail: detail),
      in: database,
      now: now
    )
  }

  public static func recordRestoreFailure(
    sourceName: String?,
    error: Error,
    in database: CatalogDatabasePool,
    now: Date = Date()
  ) {
    guard (try? database.read { try $0.tableExists("run") }) == true else { return }
    guard let runID = try? RunLog.start(
      kind: .restore,
      dryRun: false,
      params: ActivityRunParams(subject: sourceName),
      in: database,
      now: now
    ) else { return }
    let message = String(describing: error)
    _ = try? RunLog.append(
      [
        .activityStarted(ActivityStartedEvent(subject: sourceName ?? "catalog")),
        .maintenanceItem(
          MaintenanceItemEvent(
            verb: "Failed", object: sourceName ?? "restore", detail: message, level: .error)),
        .activityFinished(ActivityFinishedEvent(detail: message, failed: true)),
      ],
      to: runID, in: database, now: now)
    try? RunLog.finish(
      runID,
      state: .failed,
      summary: MaintenanceRunSummary(errors: 1, detail: message),
      in: database,
      now: now
    )
  }
}
