import ArgumentParser
import CatalogCore
import Darwin
import Foundation

struct BackendCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "backend",
    abstract: "Manage object-store backends.",
    subcommands: [
      BackendAdd.self,
      BackendList.self,
      BackendShow.self,
      BackendSet.self,
      BackendRemove.self,
      BackendSetPrefix.self,
      BackendSetCredentials.self,
      BackendCheckCommand.self,
      BackendImportPicGo.self,
      BackendOldDomainCommand.self,
      BackendMigrateDomain.self,
    ]
  )
}

struct BackendAdd: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "add")

  @Option var slug: String
  @Option var endpoint: String
  @Option var bucket: String
  @Option var urlPrefix: String
  @Option var region = "auto"
  @Flag(name: .long, help: "Register without credentials (read-only); add them later with set-credentials.")
  var noCredentials = false
  @Flag(
    name: .long,
    help: "Accepted for older scripts. Other libraries' credentials are never replaced.")
  var replaceCredentials = false
  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    try addBackend(
      slug: slug,
      endpoint: endpoint,
      bucket: bucket,
      urlPrefix: urlPrefix,
      region: region,
      noCredentials: noCredentials,
      format: format
    )
  }
}

struct BackendList: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "ls")

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let database = try openCatalogDatabase()
    let backends = try CatalogConfiguration.backends(in: database)
    if format == .json {
      print(try encodedJSON(BackendListDocument(backends: backends.map(BackendJSON.init))))
      return
    }
    for backend in backends {
      print("\(backend.slug)\t\(backend.kind)\t\(backend.bucket)\t\(backend.urlPrefix)")
    }
  }
}

struct BackendShow: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "show")

  @Argument var slug: String

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let database = try openCatalogDatabase()
    let backend = try CatalogConfiguration.backend(slug: slug, in: database)
    if format == .json {
      let links = try CatalogConfiguration.domainLinkCounts(backendSlug: slug, in: database)
        .current.links
      print(try encodedJSON(BackendDocument(backend: BackendJSON(backend), urlPrefixLinks: links)))
      return
    }
    print("slug: \(backend.slug)")
    print("kind: \(backend.kind)")
    print("endpoint: \(backend.endpoint)")
    print("bucket: \(backend.bucket)")
    print("region: \(backend.region)")
    print("url-prefix: \(backend.urlPrefix)")
    print("url-prefix-links: \(try CatalogConfiguration.domainLinkCounts(backendSlug: slug, in: database).current.links)")
    print("credentials: ********")
  }
}

struct BackendSet: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "set",
    abstract: "Update a backend's endpoint, bucket, or region."
  )

  @Argument var slug: String
  @Option(name: .long, help: "S3 endpoint URL.") var endpoint: String?
  @Option(name: .long, help: "Bucket name.") var bucket: String?
  @Option(name: .long, help: "Bucket region.") var region: String?
  @Flag(name: .long, help: "Confirm changing the bucket when assets or pending deletions exist.")
  var confirm = false
  @Flag(name: .long, help: "Print what would change without writing.")
  var dryRun = false
  @Option(name: .long) var format: OutputFormat = .table

  mutating func run() throws {
    let output = try output(in: openCatalogDatabase())
    if dryRun {
      FileHandle.standardError.write(Data("Dry run: nothing was written.\n".utf8))
    }
    print(output, terminator: "")
  }

  func output(in database: CatalogDatabasePool) throws -> String {
    let update = try CatalogConfiguration.setBackendConnection(
      slug: slug,
      endpoint: endpoint,
      bucket: bucket,
      region: region,
      confirmed: confirm,
      dryRun: dryRun,
      in: database
    )
    if format == .json {
      return try encodedJSON(BackendSetDocument(dryRun: dryRun, update: update)) + "\n"
    }
    return [
      "slug: \(update.after.slug)",
      "endpoint: \(update.after.endpoint)",
      "bucket: \(update.after.bucket)",
      "region: \(update.after.region)",
      "changed: \(update.changed ? "yes" : "no")",
    ].joined(separator: "\n") + "\n"
  }
}

struct BackendRemove: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "rm",
    abstract: "Remove an unused backend from the catalog."
  )

  @Argument var slug: String
  @Flag(name: .long, help: "Print what would be removed without writing.") var dryRun = false
  @Flag(name: .long, help: "Delete the backend from the catalog.") var confirm = false
  @Flag(name: .long, help: "Keep the stored credentials after removing the backend.")
  var keepCredentials = false
  @Option(name: .long) var format: OutputFormat = .table

  mutating func run() throws {
    let report = try perform(in: openCatalogDatabase())
    print(report.output, terminator: "")
    for note in report.notes {
      FileHandle.standardError.write(Data((note + "\n").utf8))
    }
    if let failure = report.failure { throw failure }
  }

  func perform(
    in database: CatalogDatabasePool,
    deleteKeychain: (String) throws -> Void = { try CredentialStore().delete(for: $0) }
  ) throws -> ManagementReport {
    let mode: DeleteMode = dryRun ? .dryRun : confirm ? .confirmed : .unconfirmed
    let summary = try CatalogConfiguration.deleteBackend(
      slug: slug, dryRun: mode != .confirmed, in: database)
    var credentialsRemoved = false
    var notes: [String] = []
    if !keepCredentials, summary.credentialsMayBeShared {
      notes.append(
        "Stored credentials '\(summary.keychainReference)' are kept: another Pinax library may "
          + "use them. If none does, delete them in Keychain Access or credentials.json.")
    } else if mode == .confirmed, !keepCredentials, !summary.keychainReference.isEmpty {
      do {
        try deleteKeychain(summary.keychainReference)
        credentialsRemoved = true
      } catch {
        notes.append(
          "warning: Could not remove stored credentials '\(summary.keychainReference)': \(error)"
        )
      }
    }
    if mode == .dryRun {
      notes.append("Dry run: nothing was written.")
    }
    let text: String
    if format == .json {
      text = try encodedJSON(
        BackendDeleteDocument(
          dryRun: mode != .confirmed, summary: summary, credentialsRemoved: credentialsRemoved)
      ) + "\n"
    } else {
      text = [
        "slug: \(summary.slug)",
        "bucket: \(summary.bucket)",
        "domains-removed: \(summary.domainCount)",
        "credentials-removed: \(credentialsRemoved ? "yes" : "no")",
      ].joined(separator: "\n") + "\n"
    }
    let failure: CLIError? =
      mode == .unconfirmed
      ? .refused("Nothing was deleted. Pass --confirm to remove backend '\(summary.slug)'.")
      : nil
    return ManagementReport(output: text, notes: notes, failure: failure)
  }
}

struct ManagementReport {
  let output: String
  var notes: [String] = []
  var failure: CLIError?
}
struct BackendSetPrefix: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "set-prefix")

  @Argument var slug: String
  @Argument var newURLPrefix: String
  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let urlPrefix = try BackendValidation.urlPrefix(newURLPrefix)
    let database = try openCatalogDatabase()
    let backend = try CatalogConfiguration.setBackendURLPrefix(
      slug: slug,
      urlPrefix: urlPrefix,
      in: database
    )
    if format == .json {
      print(try backendDocumentJSON(backend, in: database))
      return
    }
    print(backend.urlPrefix)
  }
}

struct BackendSetCredentials: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "set-credentials",
    abstract: "Store credentials for a backend, including one registered with --no-credentials."
  )

  @Option var slug: String
  @Flag(
    name: .long,
    help: "Accepted for older scripts. Other libraries' credentials are never replaced.")
  var replaceCredentials = false
  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let database = try openCatalogDatabase()
    print(try perform(in: database))
  }

  func perform(
    in database: CatalogDatabasePool,
    keychain: any CredentialStorage = CredentialStore(),
    readCredentials: () throws -> BackendCredentials = readCredentials,
    note: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
  ) throws -> String {
    let before = try CatalogConfiguration.backend(slug: slug, in: database).keychainRef
    let after = try CatalogConfiguration.setBackendCredentials(
      slug: slug, credentials: try readCredentials(), keychain: keychain, in: database
    ).keychainRef
    if !before.isEmpty, before != after {
      note(
        "Stored under a new name. The old one, '\(before)', was kept: "
          + "another Pinax library may use it.")
    }
    if format == .json {
      return try encodedJSON(BackendCredentialsDocument(backend: slug, stored: true))
    }
    return slug
  }
}

struct RewriteMapCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "rewrite-map",
    abstract: "Export current and retired URL prefixes for a backend."
  )

  @Option var backend: String

  mutating func run() throws {
    let map = try CatalogConfiguration.rewriteMap(
      backendSlug: backend,
      in: openCatalogDatabase()
    )
    print(try encodedJSON(map))
  }
}

struct BackendImportPicGo: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "import-picgo")

  @Option var path = "~/.picgo/config.json"
  @Flag(name: .long, help: "Register without credentials (read-only); add them later with set-credentials.")
  var noCredentials = false
  @Flag(
    name: .long,
    help: "Accepted for older scripts. Other libraries' credentials are never replaced.")
  var replaceCredentials = false
  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    let fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    let config = try PicGoS3Config(contentsOf: fileURL)
    try addBackend(
      slug: config.slug,
      endpoint: config.endpoint,
      bucket: config.bucket,
      urlPrefix: config.urlPrefix,
      region: config.region,
      meta: config.backendMeta,
      noCredentials: noCredentials,
      format: format
    )
  }
}

struct ProjectCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "project",
    abstract: "Manage upload projects.",
    subcommands: [
      ProjectAdd.self, ProjectList.self, ProjectShow.self, ProjectSet.self, ProjectRemove.self,
      ProjectSourceCommand.self, ProjectLinkCommand.self, ProjectUnlinkCommand.self,
      ProjectMoveCommand.self,
    ]
  )
}

struct ProjectAdd: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "add")

  @Option var slug: String
  @Option var name: String
  @Option var keyPrefix: String
  @Option(help: "Object key template; the default is \(KeyTemplate.defaultTemplate).")
  var keyTemplate: String?
  @Option(help: "Backend to upload to. Not needed when there is only one.")
  var backend: String?
  @Option(name: .long)
  var format: OutputFormat = .table

  func validate() throws {
    do {
      try BackendValidation.slug(slug)
    } catch {
      throw ValidationError(String(describing: error))
    }
    guard !name.isEmpty else { throw ValidationError("Project name must not be empty.") }
  }

  mutating func run() throws {
    let result = try perform(in: openCatalogDatabase())
    writeWarnings(result.warnings)
    print(result.output)
  }

  /// What `run` prints: the slug (or `pinax.project.v1` JSON) on stdout, key
  /// template warnings for stderr.
  func perform(in database: CatalogDatabasePool) throws -> (output: String, warnings: [String]) {
    let project = try CatalogConfiguration.addProject(
      slug: slug,
      name: name,
      keyPrefix: keyPrefix,
      keyTemplate: keyTemplate,
      backendSlug: try backend ?? onlyBackendSlug(in: database),
      to: database
    )
    let warnings = keyTemplateWarnings(for: project)
    if format == .json {
      return (try projectDocumentJSON(slug: project.slug, in: database), warnings)
    }
    return (project.slug, warnings)
  }

  private func onlyBackendSlug(in database: CatalogDatabasePool) throws -> String {
    let slugs = try CatalogConfiguration.backends(in: database).map(\.slug)
    guard let first = slugs.first else {
      throw CLIError.notFound(CatalogConfiguration.noBackendsMessage)
    }
    guard slugs.count == 1 else {
      throw ValidationError(
        "Specify --backend. Available backends: \(slugs.joined(separator: ", ")).")
    }
    return first
  }
}

struct ProjectList: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "ls")

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    print(try output(in: openCatalogDatabase()), terminator: "")
  }

  /// One tab-separated line per project; the key template is the last
  /// column, `default` when the project has none.
  func output(in database: CatalogDatabasePool) throws -> String {
    let backendSlugs = Dictionary(
      uniqueKeysWithValues: try CatalogConfiguration.backends(in: database).compactMap { backend in
        backend.id.map { ($0, backend.slug) }
      }
    )
    let projects = try CatalogConfiguration.projects(in: database)
    if format == .json {
      let records = try projectRecords(projects, backendSlugs: backendSlugs, in: database)
      return try encodedJSON(ProjectListDocument(projects: records)) + "\n"
    }
    return projects.map { project in
      let backend = project.backendID.flatMap { backendSlugs[$0] } ?? "-"
      let template = project.keyTemplate ?? "default"
      return "\(project.slug)\t\(project.name)\t\(project.keyPrefix)\t\(backend)\t\(template)\n"
    }.joined()
  }
}

struct ProjectShow: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "show")

  @Argument var slug: String

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() throws {
    print(try output(in: openCatalogDatabase()), terminator: "")
  }

  /// Table: `key: value` lines, then one `source:` line per source with the
  /// columns of `project source ls`.
  func output(in database: CatalogDatabasePool) throws -> String {
    let settings = try CatalogConfiguration.projectSettings(slug: slug, in: database)
    guard
      let project = try CatalogConfiguration.projects(in: database).first(where: {
        $0.slug == slug
      })
    else { throw CatalogConfigurationError.projectNotFound(slug) }
    let backendSlugs = Dictionary(
      uniqueKeysWithValues: try CatalogConfiguration.backends(in: database).compactMap { backend in
        backend.id.map { ($0, backend.slug) }
      }
    )
    let record = try projectRecords([project], backendSlugs: backendSlugs, in: database)[0]
    if format == .json {
      return try encodedJSON(ProjectDocument(project: record)) + "\n"
    }
    let lines =
      [
        "slug: \(record.slug)",
        "name: \(record.name)",
        "key-prefix: \(record.keyPrefix)",
        "key-template: \(record.keyTemplate ?? "default")",
        "backend: \(record.backend ?? "-")",
        "usage-tracking: \(record.usageTracking)",
        "convert-to-jpeg: "
          + (record.convertToJPEG.isEmpty ? "none" : record.convertToJPEG.joined(separator: ",")),
        "watch: \(settings.autoScan.watch ? "on" : "off")",
        "schedule: \(settings.autoScan.schedule.rawValue)",
        "assets: \(record.assets)",
        "live-references: \(record.liveReferences)",
        "last-scan-at: \(record.lastScanAt ?? "-")",
      ] + settings.sources.map { "source: \(sourceRow($0))" }
    return lines.joined(separator: "\n") + "\n"
  }
}

/// The `project ls` / `show` JSON records: each project's own fields, its
/// settings and its counts.
private func projectRecords(
  _ projects: [Project], backendSlugs: [Int64: String], in database: CatalogDatabasePool
) throws -> [ProjectJSON] {
  let summaries = Dictionary(
    uniqueKeysWithValues: try CatalogConfiguration.projectSummaries(in: database).map {
      ($0.slug, $0)
    })
  return projects.map { project in
    ProjectJSON(
      project, backend: project.backendID.flatMap { backendSlugs[$0] },
      settings: ProjectSettings(meta: project.meta), summary: summaries[project.slug])
  }
}

struct ProjectSet: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "set")

  @Option var slug: String
  @Option var name: String?
  @Option var keyPrefix: String?
  @Option var backend: String?
  @Flag(
    help:
      "Deprecated. Remove the project's backend; uploads then use the only registered one, and with one backend the project gets it back when the catalog is next opened.")
  var noBackend = false
  @Option(help: "Whether the project's usage is tracked: tracked or not-tracked.")
  var usageTracking: UsageTrackingArgument?
  @Option(help: "Object key template; the default is \(KeyTemplate.defaultTemplate).")
  var keyTemplate: String?
  @Flag(help: "Go back to the default key template.")
  var resetKeyTemplate = false
  @Flag(
    inversion: .prefixedNo,
    help: "Compress the uploaded copy of this project's images. The files on disk are never changed.")
  var compress: Bool?
  @Option(help: "Longest edge of a compressed copy in pixels, or none to keep the size.")
  var longestEdge: LongestEdgeArgument?
  @Option(
    help:
      "Quality of a compressed copy, 40 to 100 (default 85); high, medium and small read as 85, 75 and 60."
  )
  var quality: CompressionQuality?
  @Flag(help: "Whether a compressed copy drops the original's metadata, location included.")
  var metadata: MetadataArgument?
  @Option(
    name: .customLong("convert-to-jpeg"),
    help:
      "Formats a compressed upload converts, such as heic,tiff,png, or none, or default (heic,jxl,bmp,tiff,png). Transparent images become PNG."
  )
  var convertToJPEG: ConvertToJPEGArgument?
  @Option(help: "Rescan when the project's source folders change: on or off.")
  var watch: WatchArgument?
  @Option(help: "Rescan on a schedule while the app is open: off, hourly or daily.")
  var schedule: ScheduleArgument?
  @Option(name: .long)
  var format: OutputFormat = .table

  func validate() throws {
    if keyTemplate != nil, resetKeyTemplate {
      throw ValidationError("Give --key-template or --reset-key-template, not both.")
    }
    if backend != nil, noBackend {
      throw ValidationError("Give --backend or --no-backend, not both.")
    }
  }

  private var changesCompression: Bool {
    compress != nil || longestEdge != nil || quality != nil || metadata != nil
      || convertToJPEG != nil
  }

  private var changesAutoScan: Bool {
    watch != nil || schedule != nil
  }

  private var changesProject: Bool {
    name != nil || keyPrefix != nil || backend != nil || keyTemplate != nil || resetKeyTemplate
  }

  mutating func run() throws {
    let result = try perform(in: openCatalogDatabase())
    writeWarnings(result.warnings)
    print(result.output)
  }

  func perform(in database: CatalogDatabasePool) throws -> (output: String, warnings: [String]) {
    // Any other option alone is a change too; with nothing at all given,
    // setProject reports that nothing changed. The project's own fields go
    // first, so a refused change leaves the others as they were.
    var warnings: [String] = []
    let changesOther = noBackend || usageTracking != nil || changesCompression || changesAutoScan
    if changesProject || !changesOther {
      let change: KeyTemplateChange =
        resetKeyTemplate ? .reset : keyTemplate.map { .set($0) } ?? .unchanged
      let project = try CatalogConfiguration.setProject(
        slug: slug,
        name: name,
        keyPrefix: keyPrefix,
        backendSlug: backend,
        keyTemplate: change,
        in: database
      )
      warnings = keyTemplateWarnings(for: project)
    }
    if noBackend {
      _ = try CatalogConfiguration.clearProjectBackend(slug: slug, in: database)
    }
    if let usageTracking {
      try CatalogConfiguration.setUsageTracking(slug: slug, usageTracking.value, in: database)
    }
    if changesCompression {
      try CatalogConfiguration.setCompression(slug: slug, in: database) { compression in
        if let compress { compression.isEnabled = compress }
        if let longestEdge { compression.options.longestEdge = longestEdge.pixels }
        if let quality { compression.options.quality = quality }
        if let metadata { compression.options.removesMetadata = metadata == .removeMetadata }
        if let convertToJPEG { compression.options.convertsToJPEG = convertToJPEG.formats }
      }
    }
    if changesAutoScan {
      var autoScan = try CatalogConfiguration.projectSettings(slug: slug, in: database).autoScan
      if let watch { autoScan.watch = watch == .on }
      if let schedule { autoScan.schedule = schedule.value }
      try CatalogConfiguration.setAutoScan(slug: slug, autoScan, in: database)
    }
    if format == .json {
      return (try projectDocumentJSON(slug: slug, in: database), warnings)
    }
    return (slug, warnings)
  }
}

struct ProjectRemove: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "rm",
    abstract: "Remove a project from the catalog. Assets and remote objects stay."
  )

  @Argument var slug: String
  @Flag(name: .long, help: "Print what would be removed without writing.") var dryRun = false
  @Flag(name: .long, help: "Delete the project from the catalog. Assets and remote objects stay.")
  var confirm = false
  @Option(name: .long) var format: OutputFormat = .table

  mutating func run() throws {
    let report = try perform(in: openCatalogDatabase())
    print(report.output, terminator: "")
    for note in report.notes {
      FileHandle.standardError.write(Data((note + "\n").utf8))
    }
    if let failure = report.failure { throw failure }
  }

  func perform(in database: CatalogDatabasePool) throws -> ManagementReport {
    let mode: DeleteMode = dryRun ? .dryRun : confirm ? .confirmed : .unconfirmed
    let summary = try CatalogConfiguration.deleteProject(
      slug: slug, dryRun: mode != .confirmed, in: database)
    var notes: [String] = []
    if mode == .dryRun {
      notes.append("Dry run: nothing was written.")
    }
    let text: String
    if format == .json {
      text = try encodedJSON(
        ProjectDeleteDocument(dryRun: mode != .confirmed, summary: summary)
      ) + "\n"
    } else {
      text = [
        "slug: \(summary.slug)",
        "name: \(summary.name)",
        "member-assets: \(summary.memberAssetCount)",
        "scans: \(summary.scanCount)",
        "usage-references: \(summary.usageCount)",
      ].joined(separator: "\n") + "\n"
    }
    let failure: CLIError? =
      mode == .unconfirmed
      ? .refused(
        "Nothing was deleted. Pass --confirm to remove project '\(summary.slug)' "
          + "(\(summary.memberAssetCount) memberships, \(summary.scanCount) scans, "
          + "\(summary.usageCount) usage references). Assets and remote objects are kept."
      )
      : nil
    return ManagementReport(output: text, notes: notes, failure: failure)
  }
}

/// `--convert-to-jpeg`: a comma-separated list of formats, `none` or
/// `default`.
struct ConvertToJPEGArgument: ExpressibleByArgument, Equatable {
  let formats: Set<ConvertibleFormat>

  init?(argument: String) {
    switch argument {
    case "none": formats = []
    case "default": formats = ConvertibleFormat.defaults
    default:
      let names = argument.split(separator: ",", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
      let parsed = names.compactMap(ConvertibleFormat.init(rawValue:))
      guard parsed.count == names.count else { return nil }
      formats = Set(parsed)
    }
  }

  static var allValueStrings: [String] {
    ConvertibleFormat.allCases.map(\.rawValue) + ["none", "default"]
  }
}

/// `--longest-edge`: a positive number of pixels, or `none`.
struct LongestEdgeArgument: ExpressibleByArgument, Equatable {
  let pixels: Int?

  init?(argument: String) {
    if argument == "none" {
      pixels = nil
    } else if let value = Int(argument), value > 0 {
      pixels = value
    } else {
      return nil
    }
  }
}

/// `--quality 40…100`, or one of the old names `high`, `medium`, `small`.
extension CompressionQuality: ExpressibleByArgument {
  public init?(argument: String) {
    self.init(parsing: argument)
  }

  public var defaultValueDescription: String { String(percent) }
}

/// `--remove-metadata` / `--keep-metadata`.
enum MetadataArgument: String, EnumerableFlag {
  case removeMetadata
  case keepMetadata
}

/// `--usage-tracking tracked|not-tracked`.
enum UsageTrackingArgument: String, ExpressibleByArgument, CaseIterable {
  case tracked
  case notTracked = "not-tracked"

  init(_ value: UsageTracking) {
    self = value == .tracked ? .tracked : .notTracked
  }

  var value: UsageTracking { self == .tracked ? .tracked : .notTracked }
}

/// `--watch on|off`.
enum WatchArgument: String, ExpressibleByArgument, CaseIterable {
  case on, off
}

/// `--schedule off|hourly|daily`.
enum ScheduleArgument: String, ExpressibleByArgument, CaseIterable {
  case off, hourly, daily

  var value: ProjectAutoScan.Schedule { ProjectAutoScan.Schedule(rawValue: rawValue)! }
}

/// The key template warnings for the project's template and key prefix as saved.
private func keyTemplateWarnings(for project: Project) -> [String] {
  KeyTemplate.evaluate(
    project.keyTemplate ?? KeyTemplate.defaultTemplate, keyPrefix: project.keyPrefix
  ).warnings.map(\.message)
}

private func writeWarnings(_ warnings: [String]) {
  for warning in warnings {
    FileHandle.standardError.write(Data("warning: \(warning)\n".utf8))
  }
}

/// Only `init` and `restore` create a catalog. For every other command a
/// missing one means a wrong `PINAX_DB` or a library not set up yet.
func openCatalogDatabase(createIfNeeded: Bool = false) throws -> CatalogDatabasePool {
  let database = try Database.open(
    at: DBLocation.locate(),
    createIfNeeded: createIfNeeded,
    onLocationWarning: writeDatabaseLocationWarning
  )
  try Database.migrate(database)
  return database
}

func writeDatabaseLocationWarning(_ warning: DatabaseLocationWarning) {
  let problem: String
  switch warning {
  case .unsafeExistingDatabase(let value):
    problem = value
  }
  let message =
    "WARNING: \(problem). Pinax is opening this existing database. "
    + "Move it to local storage to prevent corruption.\n"
  FileHandle.standardError.write(Data(message.utf8))
}

/// Every code path that needs to sign a request reports the same two cases:
/// a backend deliberately registered without credentials (with the exact
/// remedy), versus credentials that were stored and have gone missing.
func credentialMissingMessage(for backend: Backend) -> String {
  if backend.keychainRef.isEmpty {
    return
      "Backend '\(backend.slug)' was registered without credentials. "
      + "Run: pinax backend set-credentials --slug \(backend.slug)"
  }
  return
    "Credentials for backend '\(backend.slug)' are missing. "
    + "Re-store them with: pinax backend set-credentials --slug \(backend.slug)"
}

private func backendDocumentJSON(_ backend: Backend, in database: CatalogDatabasePool) throws
  -> String
{
  let links = try CatalogConfiguration.domainLinkCounts(backendSlug: backend.slug, in: database)
    .current.links
  return try encodedJSON(BackendDocument(backend: BackendJSON(backend), urlPrefixLinks: links))
}

private func projectDocumentJSON(slug: String, in database: CatalogDatabasePool) throws -> String {
  guard
    let project = try CatalogConfiguration.projects(in: database).first(where: {
      $0.slug == slug
    })
  else { throw CatalogConfigurationError.projectNotFound(slug) }
  let backendSlugs = Dictionary(
    uniqueKeysWithValues: try CatalogConfiguration.backends(in: database).compactMap { backend in
      backend.id.map { ($0, backend.slug) }
    }
  )
  let record = try projectRecords([project], backendSlugs: backendSlugs, in: database)[0]
  return try encodedJSON(ProjectDocument(project: record))
}

func addBackend(
  slug: String,
  endpoint: String,
  bucket: String,
  urlPrefix: String,
  region: String,
  meta: String = "{}",
  noCredentials: Bool = false,
  format: OutputFormat = .table
) throws {
  // Before the catalog is opened or anything is asked.
  try BackendValidation.slug(slug)
  let connection = try BackendConnection(
    endpoint: endpoint, bucket: bucket, region: region, urlPrefix: urlPrefix
  ).normalized()
  let database = try openCatalogDatabase()
  let backend = try addBackend(
    slug: slug, connection: connection, meta: meta, noCredentials: noCredentials,
    to: database)
  print(format == .json ? try backendDocumentJSON(backend, in: database) : backend.slug)
}

func addBackend(
  slug: String,
  connection: BackendConnection,
  meta: String = "{}",
  noCredentials: Bool = false,
  to database: CatalogDatabasePool,
  keychain: any CredentialStorage = CredentialStore(),
  readCredentials: () throws -> BackendCredentials = readCredentials
) throws -> Backend {
  if try CatalogConfiguration.backends(in: database).contains(where: { $0.slug == slug }) {
    throw CatalogConfigurationError.backendAlreadyExists(slug)
  }
  if noCredentials {
    // Read-only registration: an empty keychain_ref, nothing stored, nothing
    // prompted for. The importer and the gallery need no credentials at all.
    return try CatalogConfiguration.addBackend(
      slug: slug,
      endpoint: connection.endpoint,
      bucket: connection.bucket,
      region: connection.region,
      urlPrefix: connection.urlPrefix,
      keychainReference: "",
      meta: meta,
      to: database
    )
  }
  let credentials = try readCredentials()
  return try CatalogConfiguration.addBackend(
    slug: slug, connection: connection, credentials: credentials, keychain: keychain, meta: meta,
    to: database)
}

func readCredentials() throws -> BackendCredentials {
  let environment = ProcessInfo.processInfo.environment
  let accessKeyID = environment["PINAX_ACCESS_KEY_ID"]
  let secretAccessKey = environment["PINAX_SECRET_ACCESS_KEY"]
  if let accessKeyID, let secretAccessKey {
    guard !accessKeyID.isEmpty, !secretAccessKey.isEmpty else {
      throw CLIError.credentials("Credential environment variables must not be empty.")
    }
    return BackendCredentials(accessKeyID: accessKeyID, secretAccessKey: secretAccessKey)
  }
  if accessKeyID != nil || secretAccessKey != nil {
    throw CLIError.credentials("Set both PINAX_ACCESS_KEY_ID and PINAX_SECRET_ACCESS_KEY.")
  }
  guard isatty(STDIN_FILENO) == 1 else {
    throw CLIError.credentials(
      "Credentials require a TTY or PINAX_ACCESS_KEY_ID and PINAX_SECRET_ACCESS_KEY."
    )
  }
  let promptedAccessKeyID = try readPlain(prompt: "Access key ID: ")
  let promptedSecretAccessKey = try readSecret(prompt: "Secret access key: ")
  guard !promptedAccessKeyID.isEmpty, !promptedSecretAccessKey.isEmpty else {
    throw CLIError.credentials("Credentials must not be empty.")
  }
  return BackendCredentials(
    accessKeyID: promptedAccessKeyID,
    secretAccessKey: promptedSecretAccessKey
  )
}

private func readPlain(prompt: String) throws -> String {
  FileHandle.standardError.write(Data(prompt.utf8))
  guard let value = readLine() else {
    throw CLIError.credentials("Credential input ended unexpectedly.")
  }
  return value
}

/// What the terminal was before echo was turned off, for the interrupt
/// handler, which can reach nothing else.
private var terminalBeforeSecret = termios()

private func restoreTerminalOnInterrupt(_ signal: Int32) {
  tcsetattr(STDIN_FILENO, TCSAFLUSH, &terminalBeforeSecret)
  _ = write(STDERR_FILENO, "\n", 1)
  _exit(130)
}

func readSecret(prompt: String) throws -> String {
  FileHandle.standardError.write(Data(prompt.utf8))
  var settings = termios()
  guard tcgetattr(STDIN_FILENO, &settings) == 0 else {
    throw CLIError.failure("Could not read terminal settings.")
  }
  terminalBeforeSecret = settings
  settings.c_lflag &= ~tcflag_t(ECHO)
  guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &settings) == 0 else {
    throw CLIError.failure("Could not disable terminal echo.")
  }
  // Ctrl-C ends the process; it must not leave the terminal silent.
  let previousHandler = signal(SIGINT, restoreTerminalOnInterrupt)
  defer {
    signal(SIGINT, previousHandler)
    var restored = terminalBeforeSecret
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &restored)
    FileHandle.standardError.write(Data("\n".utf8))
  }
  guard let value = readLine() else {
    throw CLIError.credentials("Credential input ended unexpectedly.")
  }
  return value
}
