import ArgumentParser
import CatalogCore
import Foundation

struct MissingCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "missing",
    abstract: "Check catalog records against the bucket and clean up confirmed-missing unused records.",
    discussion: """
      Verifies each catalog asset and unfinished deletion against the bucket using \
      S3 HEAD requests only. Without --apply, prints what is missing without modifying \
      the local database. With --apply, removes only confirmed-missing (HEAD 404) unused \
      records from the local catalog; records still used in documents and unverified \
      records are kept, and the bucket is never modified.
      """
  )

  @Option(name: .long, help: "Backend slug (optional when only one backend exists).")
  var backend: String?

  @Flag(name: .long, help: "Remove confirmed-missing unused records from the local catalog.")
  var apply = false

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() async throws {
    let database = try openCatalogDatabase()
    let result = try await MissingCommandOperations.run(
      backendSlug: backend,
      apply: apply,
      format: format,
      checkerFactory: { selectedBackend in
        let credentials = try reindexCredentials(for: selectedBackend)
        return S3MissingObjectChecker(backend: selectedBackend, credentials: credentials)
      },
      in: database
    )
    print(result.output)
  }
}

struct MissingCommandResult: Equatable, Sendable {
  let report: MissingObjectsReport
  let removal: MissingRemovalResult?
  let output: String
}

enum MissingCommandOperations {
  static func resolveBackend(
    slug: String?,
    in database: CatalogDatabasePool
  ) throws -> Backend {
    let backends = try CatalogConfiguration.backends(in: database)
    if let slug {
      guard let selected = backends.first(where: { $0.slug == slug }) else {
        throw CatalogConfigurationError.backendNotFound(slug)
      }
      return selected
    }
    switch backends.count {
    case 0:
      throw CLIError.notFound("No backends configured. Run `pinax backend add` first.")
    case 1:
      return backends[0]
    default:
      let slugs = backends.map(\.slug).joined(separator: ", ")
      throw CLIError(
        exitCode: CLIExit.usage,
        description: "Multiple backends configured (\(slugs)). Pass --backend <slug>.")
    }
  }

  static func run(
    backendSlug: String? = nil,
    apply: Bool = false,
    format: OutputFormat = .table,
    checkerFactory: (Backend) throws -> any ObjectHeadChecking,
    in database: CatalogDatabasePool
  ) async throws -> MissingCommandResult {
    let selectedBackend = try resolveBackend(slug: backendSlug, in: database)
    let checker = try checkerFactory(selectedBackend)
    return try await run(
      backend: selectedBackend,
      apply: apply,
      format: format,
      checker: checker,
      in: database
    )
  }

  static func run(
    backend: Backend,
    apply: Bool = false,
    format: OutputFormat = .table,
    checker: any ObjectHeadChecking,
    in database: CatalogDatabasePool
  ) async throws -> MissingCommandResult {
    let report = try await CatalogMissingObjects.check(
      backend: backend,
      checker: checker,
      in: database
    )
    let removal: MissingRemovalResult?
    if apply {
      removal = try await CatalogMissingObjects.remove(report.removable, in: database)
    } else {
      removal = nil
    }
    let output = try formatOutput(report: report, removal: removal, apply: apply, format: format)
    return MissingCommandResult(report: report, removal: removal, output: output)
  }

  // MARK: - Formatting

  private static func formatOutput(
    report: MissingObjectsReport,
    removal: MissingRemovalResult?,
    apply: Bool,
    format: OutputFormat
  ) throws -> String {
    switch format {
    case .json:
      return try encodedJSON(MissingDocument(report: report, removal: removal, apply: apply))
    case .table:
      return formatTable(report: report, removal: removal, apply: apply)
    }
  }

  private static func formatTable(
    report: MissingObjectsReport,
    removal: MissingRemovalResult?,
    apply: Bool
  ) -> String {
    if !report.hasFindings {
      let noun = report.checkedCount == 1 ? "record is" : "records are"
      return "All \(report.checkedCount) \(noun) in \(report.bucket) (\(report.backendSlug))."
    }

    var lines: [String] = []
    let checkedNoun = report.checkedCount == 1 ? "record" : "records"
    lines.append(
      "Backend: \(report.backendSlug) (\(report.bucket)) — checked \(report.checkedCount) \(checkedNoun)"
    )

    if !report.removable.isEmpty {
      lines.append("")
      let heading = apply ? "Removed" : "Removable"
      lines.append("\(heading) (\(report.removable.count)):")
      for record in report.removable {
        lines.append("  \(record.key)\t\(statusLabel(for: record.kind))\t\(record.byteSize) B")
      }
    }

    if !report.skippedUsed.isEmpty {
      lines.append("")
      let recordNoun = report.skippedUsed.count == 1 ? "record" : "records"
      let fileNoun = report.affectedFileCount == 1 ? "file" : "files"
      lines.append(
        "Skipped — still used in documents (\(report.skippedUsed.count) \(recordNoun), \(report.affectedFileCount) \(fileNoun)):"
      )
      for record in report.skippedUsed {
        lines.append("  \(record.key)")
        for reference in record.references {
          if let line = reference.line {
            lines.append("    \(reference.displayPath) (L\(line))")
          } else {
            lines.append("    \(reference.displayPath)")
          }
        }
      }
    }

    if !report.unverified.isEmpty {
      lines.append("")
      lines.append("Could not verify (\(report.unverified.count)):")
      for record in report.unverified {
        lines.append("  \(record.key)\t\(record.errorSummary)")
      }
    }

    lines.append("")
    if let removal {
      let removedNoun = removal.totalRemoved == 1 ? "record" : "records"
      if removal.totalRemoved > 0 {
        lines.append(
          "Removed \(removal.totalRemoved) \(removedNoun) (\(removal.removedCatalogCount) catalog, \(removal.removedPendingCount) unfinished deletion)."
        )
      } else {
        lines.append("Removed 0 records.")
      }
      if removal.skippedNewlyUsedCount > 0 {
        lines.append("Skipped \(removal.skippedNewlyUsedCount) newly used in documents.")
      }
      if !report.skippedUsed.isEmpty {
        lines.append("Kept \(report.skippedUsed.count) still used in documents.")
      }
      if !report.unverified.isEmpty {
        lines.append("Left \(report.unverified.count) unverified.")
      }
    } else if !report.removable.isEmpty {
      let noun = report.removable.count == 1 ? "record" : "records"
      lines.append("Dry run: pass --apply to remove \(report.removable.count) \(noun).")
    } else {
      lines.append("Nothing to remove.")
    }

    return lines.joined(separator: "\n")
  }

  private static func statusLabel(for kind: MissingRemovableRecord.Kind) -> String {
    switch kind {
    case .asset(_, .archived):
      return "Archived"
    case .asset(_, .active):
      return "Active"
    case .pendingDeletion:
      return "Unfinished deletion"
    }
  }
}

// MARK: - JSON Document

private struct MissingDocument: Encodable {
  let schema = "pinax.missing.v1"
  let backend: String
  let bucket: String
  let dryRun: Bool
  let checked: Int
  let removable: [MissingRemovableJSON]
  let skippedUsed: [MissingUsedJSON]
  let unverified: [MissingUnverifiedJSON]
  @ExplicitNull var removed: MissingRemovalJSON?

  init(report: MissingObjectsReport, removal: MissingRemovalResult?, apply: Bool) {
    backend = report.backendSlug
    bucket = report.bucket
    dryRun = !apply
    checked = report.checkedCount
    removable = report.removable.map(MissingRemovableJSON.init)
    skippedUsed = report.skippedUsed.map(MissingUsedJSON.init)
    unverified = report.unverified.map(MissingUnverifiedJSON.init)
    removed = removal.map(MissingRemovalJSON.init)
  }

  enum CodingKeys: String, CodingKey {
    case schema, backend, bucket, checked, removable, unverified, removed
    case dryRun = "dry_run"
    case skippedUsed = "skipped_used"
  }
}

private struct MissingRemovableJSON: Encodable {
  let kind: String
  let id: Int64
  let status: String
  let key: String
  let sha256: String
  let bytes: Int64

  init(_ record: MissingRemovableRecord) {
    switch record.kind {
    case let .asset(assetID, state):
      kind = "asset"
      id = assetID
      status = state.rawValue
    case let .pendingDeletion(pendingID):
      kind = "pending-deletion"
      id = pendingID
      status = "unfinished-deletion"
    }
    key = record.key
    sha256 = record.sha256
    bytes = record.byteSize
  }
}

private struct MissingUsedJSON: Encodable {
  let assetID: Int64
  let key: String
  let sha256: String
  let bytes: Int64
  let fileCount: Int
  let references: [MissingReferenceJSON]

  init(_ record: MissingUsedRecord) {
    assetID = record.assetID
    key = record.key
    sha256 = record.sha256
    bytes = record.byteSize
    fileCount = record.fileCount
    references = record.references.map(MissingReferenceJSON.init)
  }

  enum CodingKeys: String, CodingKey {
    case key, sha256, bytes, references
    case assetID = "asset_id"
    case fileCount = "file_count"
  }
}

private struct MissingReferenceJSON: Encodable {
  let project: String
  let path: String
  @ExplicitNull var line: Int?
  let sourceRef: String

  init(_ reference: MissingDocumentReference) {
    project = reference.projectSlug
    path = reference.relativePath
    line = reference.line
    sourceRef = reference.sourceReference
  }

  enum CodingKeys: String, CodingKey {
    case project, path, line
    case sourceRef = "source_ref"
  }
}

private struct MissingUnverifiedJSON: Encodable {
  let kind: String
  let key: String
  let error: String

  init(_ record: MissingUnverifiedRecord) {
    switch record.kind {
    case .asset:
      kind = "asset"
    case .pendingDeletion:
      kind = "pending-deletion"
    }
    key = record.key
    error = record.errorSummary
  }
}

private struct MissingRemovalJSON: Encodable {
  let total: Int
  let catalog: Int
  let pendingDeletion: Int
  let skippedNewlyUsed: Int

  init(_ result: MissingRemovalResult) {
    total = result.totalRemoved
    catalog = result.removedCatalogCount
    pendingDeletion = result.removedPendingCount
    skippedNewlyUsed = result.skippedNewlyUsedCount
  }

  enum CodingKeys: String, CodingKey {
    case total, catalog
    case pendingDeletion = "pending_deletion"
    case skippedNewlyUsed = "skipped_newly_used"
  }
}
