import ArgumentParser
import CatalogCore
import Foundation
import GRDB

struct DoctorCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "doctor",
    abstract: "Check catalog integrity and operational safety."
  )

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let databaseURL = DBLocation.locate()
    if let problem = DatabasePathSafety.problem(at: databaseURL) {
      throw CLIError.refused("FATAL: \(problem). Pinax refuses to open this database.")
    }
    let report = try report(at: databaseURL)
    // The JSON document carries the warnings itself.
    if format == .json { print(try encodedJSON(DoctorDocument(report))) }
    for check in report.checks where format == .table {
      let line = "\(check.status.rawValue.uppercased())\t\(check.name)\t\(check.detail)\n"
      let handle = check.status == .warning ? FileHandle.standardError : FileHandle.standardOutput
      handle.write(Data(line.utf8))
    }
    if report.hasFailures {
      throw ExitCode.failure
    }
  }

  private func report(at databaseURL: URL) throws -> DoctorReport {
    let database: CatalogDatabasePool
    do {
      database = try Database.open(at: databaseURL, createIfNeeded: false)
    } catch let error as CatalogFileError {
      switch error {
      case .missing, .notSetUp: return CatalogDoctor.report(noCatalog: error)
      case .notSQLite, .notPinax, .readOnly, .unreadable: throw error
      }
    }
    try Database.migrate(database)
    let keychain = CredentialStore()
    return try CatalogDoctor.run(
      database: database,
      databaseURL: databaseURL,
      credentialExists: { try keychain.contains($0) }
    )
  }
}

enum BackupCompressHistoryOption: String, EnumerableFlag {
  case includeCompressHistory
  case noCompressHistory

  static func name(for value: BackupCompressHistoryOption) -> NameSpecification {
    switch value {
    case .includeCompressHistory: return .customLong("include-compress-history")
    case .noCompressHistory: return .customLong("no-compress-history")
    }
  }
}

struct BackupCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "backup",
    abstract: "Export the complete catalog database as versioned JSON."
  )

  @Option(name: [.short, .long]) var output: String?

  @Flag(
    help:
      "Include local compress history records (never image files) in the backup. Defaults to true.")
  var compressHistory: BackupCompressHistoryOption?

  var includeCompressHistory: Bool {
    compressHistory != .noCompressHistory
  }

  mutating func run() throws {
    let backup = try BackupCommandOperations.create(
      from: openCatalogDatabase(),
      includeCompressHistory: includeCompressHistory)
    let data = Data((try encodedJSON(backup) + "\n").utf8)
    if let output {
      try data.write(to: URL(fileURLWithPath: output), options: .atomic)
    } else {
      FileHandle.standardOutput.write(data)
    }
  }
}

enum BackupCommandOperations {
  static func create(
    from database: CatalogDatabasePool,
    originalsStore: LocalBackupStore = LocalBackupStore(),
    includeCompressHistory: Bool = true
  ) throws -> CatalogBackup {
    let manifests = includeCompressHistory ? originalsStore.allManifests() : []
    return try CatalogBackups.create(
      from: database,
      compressHistory: manifests.isEmpty ? nil : manifests)
  }
}

struct RestoreCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "restore",
    abstract: "Restore a catalog backup into an empty catalog (for moving to another Mac)."
  )

  @Argument var file: String

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let keychain = CredentialStore()
    let fileURL = URL(fileURLWithPath: file)
    var predecoded: CatalogBackup?
    if try CatalogFile.state(at: DBLocation.locate()) != .catalog {
      // A backup that cannot be used must not leave an empty catalog behind.
      let decoded = try CatalogBackups.decode(try Data(contentsOf: fileURL))
      try CatalogBackups.validateForNewCatalog(decoded)
      predecoded = decoded
    }
    let output = try RestoreCommandOperations.restore(
      file: fileURL,
      backup: predecoded,
      into: openCatalogDatabase(createIfNeeded: true),
      format: format,
      credentialExists: { try keychain.contains($0) })
    print(output, terminator: "")
  }
}

/// `pinax restore` without the process: the same `CatalogBackups.restore`
/// the app calls, then the two follow-ups.
enum RestoreCommandOperations {
  static func restore(
    file: URL,
    backup predecoded: CatalogBackup? = nil,
    into database: CatalogDatabasePool,
    format: OutputFormat = .table,
    credentialExists: (String) throws -> Bool,
    folderExists: (String) -> Bool = CatalogBackups.directoryExists,
    originalsStore: LocalBackupStore = LocalBackupStore()
  ) throws -> String {
    let backup: CatalogBackup
    let counts: CatalogTableCounts
    do {
      let decoded = try predecoded ?? CatalogBackups.decode(try Data(contentsOf: file))
      counts = try CatalogBackups.restore(
        decoded, into: database, sourceName: file.lastPathComponent, recordRun: true)
      backup = decoded
    } catch {
      CatalogBackups.recordRestoreFailure(
        sourceName: file.lastPathComponent, error: error, in: database)
      throw error
    }
    let importedCompressHistory: Int
    if let history = backup.compressHistory, !history.isEmpty {
      importedCompressHistory = try originalsStore.importManifests(history)
    } else {
      importedCompressHistory = 0
    }
    let followUps = try CatalogBackups.followUps(
      in: database, credentialExists: credentialExists, folderExists: folderExists)
    if format == .json {
      return try encodedJSON(
        RestoreDocument(
          counts: counts,
          followUps: followUps,
          compressHistoryImported: importedCompressHistory)) + "\n"
    }
    var lines = counts.tables.map { "\($0.name)\t\($0.count)" }
    lines.append("favorite\t\(counts.favorites)")
    if importedCompressHistory > 0 {
      lines.append("Compress history runs imported: \(importedCompressHistory)")
    }
    let backends = followUps.backendsWithoutCredentials
    lines.append(
      "Backends without credentials on this Mac: \(backends.count)"
        + (backends.isEmpty ? "" : " (\(backends.joined(separator: ", "))); "
          + "add them in Settings ▸ Backends"))
    let projects = followUps.projectsWithMissingSources
    lines.append(
      "Projects whose source folders are not on this Mac: \(projects.count)"
        + (projects.isEmpty ? "" : " (\(projects.map(\.projectSlug).joined(separator: ", "))); "
          + "use Locate… in Settings ▸ Projects or `pinax project source set`"))
    return lines.joined(separator: "\n") + "\n"
  }
}

struct ReindexCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "reindex",
    abstract: "Rebuild asset rows from S3 object metadata."
  )

  @Option var backend: String
  @Flag var dryRun = false

  mutating func run() async throws {
    let database = try openCatalogDatabase()
    let selectedBackend = try resolveReindexBackend(
      slug: backend,
      persistIfMissing: !dryRun,
      in: database
    )
    let credentials = try reindexCredentials(
      for: selectedBackend,
      usingLegacyEntry: try isWithoutAssets(selectedBackend, in: database))
    let inventory = S3ObjectInventory(backend: selectedBackend, credentials: credentials)
    let result = try await CatalogReindex.run(
      backend: selectedBackend,
      inventory: inventory,
      database: database,
      dryRun: dryRun
    )
    print(try encodedJSON(result))
    for item in result.missingMetadata {
      let fields = item.missing.joined(separator: ", ")
      FileHandle.standardError.write(
        Data("WARNING: \(item.key) is missing metadata: \(fields)\n".utf8)
      )
    }
    if !dryRun, !selectedBackend.keychainRef.isEmpty,
      (try? CredentialStore().contains(selectedBackend.keychainRef)) == false
    {
      FileHandle.standardError.write(
        Data((credentialMissingMessage(for: selectedBackend) + "\n").utf8))
    }
  }
}

/// Whether a backend's assets are still to be recovered.
func isWithoutAssets(_ backend: Backend, in database: CatalogDatabasePool) throws -> Bool {
  guard let id = backend.id else { return true }
  return try database.read { try Asset.filter(Column("backend_id") == id).isEmpty($0) }
}

/// The backend to reindex. One that is gone is rebuilt from the environment,
/// with a new Keychain reference that has no credentials yet.
func resolveReindexBackend(
  slug: String,
  persistIfMissing: Bool,
  in database: CatalogDatabasePool,
  environment: [String: String] = ProcessInfo.processInfo.environment
) throws -> Backend {
  if let backend = try CatalogConfiguration.backends(in: database).first(where: { $0.slug == slug })
  {
    return backend
  }
  guard let endpoint = environment["PINAX_S3_ENDPOINT"],
    let bucket = environment["PINAX_S3_BUCKET"],
    let urlPrefix = environment["PINAX_S3_URL_PREFIX"]
  else {
    throw CLIError.notFound(
      "Backend '\(slug)' does not exist. Disaster recovery requires PINAX_S3_ENDPOINT, "
        + "PINAX_S3_BUCKET, and PINAX_S3_URL_PREFIX."
    )
  }
  try BackendValidation.slug(slug)
  let connection = try BackendConnection(
    endpoint: endpoint, bucket: bucket, region: environment["PINAX_S3_REGION"] ?? "auto",
    urlPrefix: urlPrefix
  ).normalized()
  let keychainReference = CatalogConfiguration.newKeychainReference(forBackend: slug)
  guard persistIfMissing else {
    let timestamp = ISO8601DateFormatter().string(from: Date())
    return Backend(
      slug: slug,
      kind: "s3",
      endpoint: connection.endpoint,
      bucket: connection.bucket,
      region: connection.region,
      urlPrefix: connection.urlPrefix,
      keychainRef: keychainReference,
      createdAt: timestamp,
      updatedAt: timestamp
    )
  }
  return try CatalogConfiguration.addBackend(
    slug: slug,
    endpoint: connection.endpoint,
    bucket: connection.bucket,
    region: connection.region,
    urlPrefix: connection.urlPrefix,
    keychainReference: keychainReference,
    to: database
  )
}

/// The backend's own credentials, else the environment's.
/// - Parameter usingLegacyEntry: after those, reads the entry an older version
///   kept for this slug. It may be another library's, so only a recovery asks
///   for it.
func reindexCredentials(
  for backend: Backend,
  usingLegacyEntry: Bool = false,
  keychain: any CredentialStorage = CredentialStore(),
  environment: [String: String] = ProcessInfo.processInfo.environment
) throws -> BackendCredentials {
  if !backend.keychainRef.isEmpty,
    let credentials = try keychain.load(for: backend.keychainRef)
  {
    return credentials
  }
  if let accessKeyID = environment["PINAX_ACCESS_KEY_ID"],
    let secretAccessKey = environment["PINAX_SECRET_ACCESS_KEY"],
    !accessKeyID.isEmpty,
    !secretAccessKey.isEmpty
  {
    return BackendCredentials(accessKeyID: accessKeyID, secretAccessKey: secretAccessKey)
  }
  if usingLegacyEntry, !backend.keychainRef.isEmpty,
    let credentials = try keychain.load(
      for: CatalogConfiguration.legacyKeychainReference(forBackend: backend.slug))
  {
    return credentials
  }
  throw CLIError.credentials(credentialMissingMessage(for: backend))
}
