import ArgumentParser
import CatalogCore
import Foundation

/// `pinax optimize`: measures (`--dry-run`) or applies (`--apply`) in-place
/// JPEG and PNG recompression for a backend's assets. `perform` and `performApply`
/// produce what `run()` prints, so tests drive the parsed command with stubs.
struct OptimizeCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "optimize",
    abstract: "Measure or apply in-place JPEG and PNG recompression for a backend.",
    discussion: "A JPEG stays a JPEG and a PNG stays a PNG, at the same key."
  )

  @Option(help: "Backend whose images to measure (required for --dry-run).")
  var backend: String?

  @Option(name: .customLong("prefix"), help: "Only keys that start with this.")
  var prefixOption: String?

  @Option(
    help: "Only keys whose last path component is exactly this, case included. Repeatable.")
  var name: [String] = []

  @Option(
    help: ArgumentHelp(
      "Only keys that this glob covers from start to end, case included. * stops at /, ** does "
        + "not, and **/ may be no directory; also ?, [a-z], [!a-z] and \\. No {a,b}. Quote it. "
        + "Repeatable: any one is enough. --prefix and --name still apply.",
      valueName: "glob"))
  var match: [String] = []

  @Option(
    help: ArgumentHelp(
      "Only assets with this catalog ID. Repeatable: any one is enough. "
        + "--prefix, --name and --match still apply.",
      valueName: "id"))
  var asset: [Int64] = []

  @Option(
    help: ArgumentHelp(
      "Only this format: jpeg or png. Both by default.", valueName: "format"))
  var only: OptimizeFormat?

  @Flag(help: "Measure only; nothing in the bucket or on an asset changes.")
  var dryRun = false

  @Flag(help: "Overwrite selected objects from a previous --dry-run.")
  var apply = false

  @Option(help: "Dry-run optimize run ID to apply from (required for --apply).")
  var fromRun: Int64?

  @Option(help: "Directory where originals are saved before overwriting (required for --apply).")
  var originalsDir: String?

  @Option(help: "Maximum objects to overwrite in this confirmation (1 to 100).")
  var limit: Int?

  @Flag(help: "Confirm overwriting objects in the bucket.")
  var confirm = false

  @Option(name: .customLong("sample"), help: "How many images to read and measure, or all.")
  var sampleOption: SampleSize?

  @Option(
    name: .customLong("longest-edge"),
    help: "The longest edge of a copy in pixels, or none to keep the size.")
  var longestEdgeOption: LongestEdge?

  @Option(
    name: .customLong("quality"),
    help: "40 to 100; high, medium and small read as 85, 75 and 60.")
  var qualityOption: CompressionQuality?

  @Flag(help: "Keep EXIF, location and other metadata in a copy.")
  var keepMetadata = false

  @Option(help: "Draws the same sample again; the run's number by default.")
  var seed: UInt64?

  @Option(help: "table or json.")
  var format: OutputFormat = .table

  var prefix: String { prefixOption ?? "" }
  var sample: SampleSize { sampleOption ?? SampleSize(count: 50) }
  var longestEdge: LongestEdge {
    longestEdgeOption ?? LongestEdge(pixels: CompressionOptions.default.longestEdge)
  }
  var quality: CompressionQuality { qualityOption ?? CompressionOptions.default.quality }
  var effectiveLimit: Int { limit ?? CatalogOptimize.maxPerConfirmation }
  var formats: Set<OptimizeFormat> { only.map { [$0] } ?? Set(OptimizeFormat.allCases) }

  func validate() throws {
    if dryRun && apply {
      throw ValidationError("Pass either --dry-run or --apply, not both.")
    }
    if !dryRun && !apply {
      throw ValidationError("Pass --dry-run to measure or --apply to overwrite.")
    }

    if dryRun {
      guard let backend, !backend.isEmpty else {
        throw ValidationError("--dry-run requires --backend.")
      }
      if fromRun != nil || originalsDir != nil || limit != nil || confirm {
        throw ValidationError(
          "--from-run, --originals-dir, --limit and --confirm are only valid with --apply.")
      }
      guard !name.contains(where: { $0.isEmpty || $0.contains("/") }) else {
        throw ValidationError("--name takes a file name, without a slash.")
      }
      for pattern in match {
        do {
          _ = try KeyGlob(pattern)
        } catch {
          throw ValidationError("--match: \(error)")
        }
      }
      guard !asset.contains(where: { $0 <= 0 }) else {
        throw ValidationError("--asset takes a positive asset ID.")
      }
    } else {
      guard fromRun != nil else {
        throw ValidationError("--apply requires --from-run.")
      }
      guard let originalsDir, !originalsDir.isEmpty else {
        throw ValidationError("--apply requires --originals-dir.")
      }
      if effectiveLimit <= 0 || effectiveLimit > CatalogOptimize.maxPerConfirmation {
        throw ValidationError(
          "--limit must be between 1 and \(CatalogOptimize.maxPerConfirmation).")
      }
      if backend != nil || prefixOption != nil || !name.isEmpty || !match.isEmpty || !asset.isEmpty
        || longestEdgeOption != nil || qualityOption != nil || keepMetadata
        || sampleOption != nil || seed != nil || only != nil
      {
        throw ValidationError(
          "--apply inherits backend, selection filters and compression options from --from-run.")
      }
    }
  }

  var options: CompressionOptions {
    CompressionOptions(
      longestEdge: longestEdge.pixels, quality: quality, removesMetadata: !keepMetadata)
  }

  mutating func run() async throws {
    let database = try openCatalogDatabase()
    let recovery = try await OptimizeRecovery.resumePending(
      in: database,
      headClient: { selected in
        S3ObjectInventory(
          backend: selected,
          credentials: try reindexCredentials(for: selected),
          session: OptimizeDryRun.uncachedSession())
      })
    if recovery.resolvedCount > 0 || !recovery.deferred.isEmpty {
      let note =
        "Recovered previous optimize run(s): \(recovery.committed) committed, "
        + "\(recovery.alreadyUpdated) already updated, \(recovery.notApplied) not applied, "
        + "\(recovery.objectChanged.count) changed, \(recovery.deferred.count) deferred.\n"
      FileHandle.standardError.write(Data(note.utf8))
    }

    if dryRun {
      let selected = try CatalogConfiguration.backend(slug: backend!, in: database)
      let reader = S3ObjectInventory(
        backend: selected, credentials: try reindexCredentials(for: selected),
        session: OptimizeDryRun.uncachedSession())
      let output = try await perform(backend: selected, reader: reader, database: database)
      print(output.stdout, terminator: "")
      for warning in output.warnings {
        FileHandle.standardError.write(Data("WARNING: \(warning)\n".utf8))
      }
      return
    }

    let plan = try CatalogOptimize.plan(
      fromRunID: fromRun!, limit: effectiveLimit, in: database)
    if !confirm {
      let preview = try formatApplyPlan(plan)
      print(preview, terminator: "")
      throw CLIError.refused(
        "Pass --confirm to overwrite up to \(plan.limit) objects (nothing was changed).")
    }

    let selected = try CatalogConfiguration.backend(slug: plan.params.backend, in: database)
    let credentials = try reindexCredentials(for: selected)
    let session = OptimizeDryRun.uncachedSession()
    let inventory = S3ObjectInventory(backend: selected, credentials: credentials, session: session)
    let uploader = S3Uploader(backend: selected, credentials: credentials, session: session)
    let output = try await performApply(
      originalsDir: URL(fileURLWithPath: originalsDir!),
      reader: inventory,
      uploader: uploader,
      header: inventory,
      database: database
    )
    print(output.stdout, terminator: "")
    for note in output.stderrNotes {
      FileHandle.standardError.write(Data("\(note)\n".utf8))
    }
  }

  func perform(
    backend: Backend, reader: any ObjectReading, database: CatalogDatabasePool
  ) async throws -> (stdout: String, warnings: [String]) {
    let result = try await OptimizeDryRun.run(
      backend: backend, prefix: prefix, names: name, matches: match, assetIDs: asset,
      formats: formats, options: options, sample: sample.count, seed: seed, reader: reader,
      database: database)
    let report = result.report
    var warnings: [String] = []
    if report.hasManyHashMismatches {
      warnings.append(
        "\(report.count(.hashMismatch)) of \(report.sampled) sampled objects differ from their "
          + "rows' hashes in the catalog. Don't apply anything yet.")
    }
    let unread = report.count(.notFound) + report.count(.readFailed)
    if unread > 0 {
      warnings.append(
        "\(unread) of \(report.sampled) sampled objects could not be read and are left out of "
          + "the numbers. See: pinax runs show \(result.runID)")
    }
    let stdout =
      format == .json
      ? try encodedJSON(OptimizeDocument(result)) + "\n"
      : OptimizeTable.text(result)
    return (stdout, warnings)
  }

  func formatApplyPlan(_ plan: OptimizeApplyPlan) throws -> String {
    if format == .json {
      return try encodedJSON(OptimizeApplyPlanDocument(plan)) + "\n"
    }
    return OptimizeTable.applyPlanText(plan)
  }

  func performApply(
    originalsDir: URL,
    reader: any ObjectReading,
    uploader: any Uploader,
    header: any ObjectHeading,
    database: CatalogDatabasePool
  ) async throws -> (stdout: String, stderrNotes: [String]) {
    let result = try await CatalogOptimize.apply(
      fromRunID: fromRun!,
      originalsDir: originalsDir,
      limit: effectiveLimit,
      reader: reader,
      uploader: uploader,
      header: header,
      database: database
    )
    let stdout =
      format == .json
      ? try encodedJSON(OptimizeApplyDocument(result)) + "\n"
      : OptimizeTable.applyText(result)
    let stderrNotes = ["Cloudflare keeps serving the old copies until you purge its cache."]
    return (stdout, stderrNotes)
  }
}

extension OptimizeFormat: ExpressibleByArgument {
  public init?(argument: String) {
    switch argument.lowercased() {
    case "jpeg", "jpg": self = .jpeg
    case "png": self = .png
    default: return nil
    }
  }

  public static var allValueStrings: [String] { allCases.map(\.rawValue) }
}

/// `--sample`: a count, or nil for `all`.
struct SampleSize: ExpressibleByArgument, Equatable {
  let count: Int?

  init(count: Int?) { self.count = count }

  init?(argument: String) {
    if argument == "all" {
      count = nil
    } else if let value = Int(argument), value > 0 {
      count = value
    } else {
      return nil
    }
  }

  var defaultValueDescription: String { count.map(String.init) ?? "all" }
}

/// `--longest-edge`: pixels, or nil for `none`.
struct LongestEdge: ExpressibleByArgument, Equatable {
  let pixels: Int?

  init(pixels: Int?) { self.pixels = pixels }

  init?(argument: String) {
    if argument == "none" {
      pixels = nil
    } else if let value = Int(argument), value > 0 {
      pixels = value
    } else {
      return nil
    }
  }

  var defaultValueDescription: String { pixels.map(String.init) ?? "none" }
}

// MARK: - Table

enum OptimizeTable {
  private static func parameterLines(_ params: OptimizeRunParams) -> [String] {
    var lines = [
      "backend: \(params.backend)",
      "prefix: \(params.prefix.isEmpty ? "(every key)" : params.prefix)",
    ]
    if !params.names.isEmpty { lines.append("names: \(params.names.joined(separator: ", "))") }
    if !params.matches.isEmpty {
      lines.append("match: \(params.matches.joined(separator: ", "))")
    }
    if !params.assetIDs.isEmpty {
      lines.append("assets: \(params.assetIDs.map(String.init).joined(separator: ", "))")
    }
    lines.append("options: \(params.fingerprint)")
    return lines
  }

  static func text(_ result: OptimizeDryRunResult) -> String {
    let report = result.report
    let params = report.params
    var lines = ["Run \(result.runID) · dry run · nothing was changed"]
      + parameterLines(params)
      + [
        "selected: \(images(report.selection.images, "image")), \(size(report.selection.bytes))",
      ]
    for format in OptimizeFormat.allCases {
      guard let part = report.formats[format.rawValue], part.selection.images > 0 else { continue }
      lines.append(
        "  \(format.label): \(part.selection.images), \(size(part.selection.bytes)) · "
          + "\(part.savings.measured) measured, \(part.count(.smaller)) will shrink")
    }
    lines += [
      "sample: \(report.sampled) (seed \(report.seed)), \(report.savings.measured) read",
      "measured: \(change(report.savings))",
    ]
    if let after = report.estimatedBytesAfter, let saved = report.estimatedSavedBytes {
      lines.append(
        "estimate for all: \(size(report.selection.bytes)) → about \(size(after)), "
          + "saving about \(size(saved))")
    }
    let skipped = OptimizeOutcome.skipReasons.filter { report.count($0) > 0 }
      .map { "\(report.count($0)) \($0.label)" }
    lines.append("would leave: \(skipped.isEmpty ? "none" : skipped.joined(separator: ", "))")
    lines.append("hash mismatches: \(report.count(.hashMismatch))")
    lines.append(
      "not read: \(report.count(.notFound)) not in the bucket, "
        + "\(report.count(.readFailed)) failed")
    let left = report.notIncluded.sorted { $0.key < $1.key }
      .map { "\($0.key) \($0.value.images), \(size($0.value.bytes))" }
    lines.append("not included: \(left.isEmpty ? "none" : left.joined(separator: "; "))")
    lines.append("")
    lines.append("NAME\tSELECTED\tSIZE\tSAMPLE\tBEFORE\tAFTER\tSAVED")
    for row in report.byName {
      let label = row.mergedNames.map { "\(row.name) (\($0) names)" } ?? row.name
      let measured = row.savings.measured > 0
      lines.append(
        [
          label, String(row.selection.images), size(row.selection.bytes), String(row.sampled),
          measured ? size(row.savings.bytesBefore) : "-",
          measured ? size(row.savings.bytesAfter) : "-",
          row.savings.savedRatio.map(percent) ?? "-",
        ].joined(separator: "\t"))
    }
    return lines.joined(separator: "\n") + "\n"
  }

  static func applyPlanText(_ plan: OptimizeApplyPlan) -> String {
    let params = plan.params
    var lines = ["Optimize plan from run \(plan.fromRunID) · confirmation required · nothing was changed"]
      + parameterLines(params)
      + [
        "limit: \(plan.limit) (max \(CatalogOptimize.maxPerConfirmation))",
        "candidates: \(plan.candidates.count) of \(plan.totalRemaining) remaining, \(size(plan.totalBytes))",
        "",
        "KEY\tBYTES",
      ]
    for item in plan.candidates {
      lines.append("\(item.key)\t\(size(item.bytes))")
    }
    return lines.joined(separator: "\n") + "\n"
  }

  static func applyText(_ result: OptimizeApplyResult) -> String {
    let report = result.report
    let params = report.params
    var lines = ["Run \(result.runID) · apply from run \(report.fromRunID)"]
      + parameterLines(params)
      + [
        "originals: \(report.originalsDir)",
        "",
        "KEY\tBEFORE\tAFTER\tOUTCOME",
      ]
    for item in report.items {
      let after = item.bytesAfter.map(size) ?? "-"
      let outcome = item.detail.map { "\(item.outcome) (\($0))" } ?? item.outcome
      lines.append("\(item.key)\t\(size(item.bytesBefore))\t\(after)\t\(outcome)")
    }
    lines.append("")
    lines.append(
      "optimized: \(report.optimized) (\(size(report.bytesBefore)) → \(size(report.bytesAfter)), "
        + "saved \(size(report.savedBytes)))")
    let skippedSummary = OptimizeApplySkipReason.allCases
      .compactMap { reason -> String? in
        let count = report.skipped[reason.rawValue] ?? 0
        return count > 0 ? "\(count) \(reason.label)" : nil
      }
      .joined(separator: ", ")
    lines.append("skipped: \(skippedSummary.isEmpty ? "none" : skippedSummary)")
    lines.append("failed: \(report.failed)")
    return lines.joined(separator: "\n") + "\n"
  }

  private static func change(_ savings: OptimizeSavings) -> String {
    guard let ratio = savings.savedRatio else { return "nothing" }
    return "\(size(savings.bytesBefore)) → \(size(savings.bytesAfter)) (\(percent(ratio)) saved)"
  }

  private static func images(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
  }

  private static func percent(_ ratio: Double) -> String {
    "\(Int((ratio * 100).rounded()))%"
  }

  /// Decimal units, one decimal place, the same in every locale.
  static func size(_ bytes: Int64) -> String {
    if bytes < 1000 { return "\(bytes) B" }
    var value = Double(bytes) / 1000
    for unit in ["kB", "MB", "GB"] {
      if value < 999.95 { return String(format: "%.1f %@", value, unit) }
      value /= 1000
    }
    return String(format: "%.1f TB", value)
  }
}

// MARK: - pinax optimize --format json

struct OptimizeDocument: Encodable {
  let schema = "pinax.optimize.v1"
  let mode = "dry_run"
  let runID: Int64
  let backend: String
  let prefix: String
  let names: [String]
  let matches: [String]
  let assetIDs: [Int64]
  let options: Options
  let seed: UInt64
  let selection: OptimizeTotals
  let sample: Sample
  /// Every reason, zeros included.
  let skipped: [String: Int]
  let hashMismatch: Int
  let readFailures: [String: Int]
  let estimate: Estimate
  let untouched: Untouched
  /// The formats selected, "jpeg" and "png" unless `--only`.
  let selectedFormats: [String]
  /// Each selected format's numbers.
  let formats: [String: Format]
  let byName: [Name]

  struct Options: Encodable {
    let fingerprint: String
    /// Null keeps the size.
    @ExplicitNull var longestEdge: Int?
    let quality: Int
    let keepMetadata: Bool

    enum CodingKeys: String, CodingKey {
      case fingerprint, quality
      case longestEdge = "longest_edge"
      case keepMetadata = "keep_metadata"
    }
  }

  struct Sample: Encodable {
    /// Null for `all`.
    @ExplicitNull var requested: Int?
    let images: Int
    let measured: Int
    let bytesBefore: Int64
    let bytesAfter: Int64
    @ExplicitNull var savedRatio: Double?

    enum CodingKeys: String, CodingKey {
      case requested, images, measured
      case bytesBefore = "bytes_before"
      case bytesAfter = "bytes_after"
      case savedRatio = "saved_ratio"
    }
  }

  struct Estimate: Encodable {
    let estimate = true
    @ExplicitNull var bytesAfter: Int64?
    @ExplicitNull var savedBytes: Int64?

    enum CodingKeys: String, CodingKey {
      case estimate
      case bytesAfter = "bytes_after"
      case savedBytes = "saved_bytes"
    }
  }

  struct Untouched: Encodable {
    /// PNGs left out by `--only jpeg`.
    let png: OptimizeTotals
    /// Every other type, and JPEGs left out by `--only png`.
    let other: OptimizeTotals
    /// What was left alone by format name: "gif", "webp", "png", ….
    let byFormat: [String: OptimizeTotals]

    enum CodingKeys: String, CodingKey {
      case png, other
      case byFormat = "by_format"
    }
  }

  struct Format: Encodable {
    let selection: OptimizeTotals
    let sample: Sample
    let willShrink: Int
    /// Every reason, zeros included.
    let skipped: [String: Int]
    let estimate: Estimate

    enum CodingKeys: String, CodingKey {
      case selection, sample, skipped, estimate
      case willShrink = "will_shrink"
    }
  }

  struct Name: Encodable {
    let name: String
    /// Set only on the row that stands for the names past the limit.
    @ExplicitNull var mergedNames: Int?
    let images: Int
    let bytes: Int64
    let sampled: Int
    let measured: Int
    let sampleBytesBefore: Int64
    let sampleBytesAfter: Int64
    @ExplicitNull var savedRatio: Double?

    enum CodingKeys: String, CodingKey {
      case name, images, bytes, sampled, measured
      case mergedNames = "merged_names"
      case sampleBytesBefore = "sample_bytes_before"
      case sampleBytesAfter = "sample_bytes_after"
      case savedRatio = "saved_ratio"
    }
  }

  init(_ result: OptimizeDryRunResult) {
    let report = result.report
    let params = report.params
    runID = result.runID
    backend = params.backend
    prefix = params.prefix
    names = params.names
    matches = params.matches
    assetIDs = params.assetIDs
    options = Options(
      fingerprint: params.fingerprint, longestEdge: params.longestEdge,
      quality: params.quality.percent, keepMetadata: params.keepMetadata)
    seed = report.seed
    selection = report.selection
    sample = Sample(
      requested: params.sample, images: report.sampled, measured: report.savings.measured,
      bytesBefore: report.savings.bytesBefore, bytesAfter: report.savings.bytesAfter,
      savedRatio: report.savings.savedRatio)
    skipped = Dictionary(
      uniqueKeysWithValues: OptimizeOutcome.skipReasons.map { ($0.rawValue, report.count($0)) })
    hashMismatch = report.count(.hashMismatch)
    readFailures = Dictionary(
      uniqueKeysWithValues: [OptimizeOutcome.notFound, .readFailed].map {
        ($0.rawValue, report.count($0))
      })
    estimate = Estimate(
      bytesAfter: report.estimatedBytesAfter, savedBytes: report.estimatedSavedBytes)
    untouched = Untouched(png: report.png, other: report.other, byFormat: report.notIncluded)
    selectedFormats = params.formats.map(\.rawValue)
    formats = Dictionary(
      uniqueKeysWithValues: report.formats.map { name, part in
        let after = part.estimatedBytesAfter
        return (
          name,
          Format(
            selection: part.selection,
            sample: Sample(
              requested: nil, images: part.sampled, measured: part.savings.measured,
              bytesBefore: part.savings.bytesBefore, bytesAfter: part.savings.bytesAfter,
              savedRatio: part.savings.savedRatio),
            willShrink: part.count(.smaller),
            skipped: Dictionary(
              uniqueKeysWithValues: OptimizeOutcome.skipReasons.map {
                ($0.rawValue, part.count($0))
              }),
            estimate: Estimate(
              bytesAfter: after, savedBytes: after.map { part.selection.bytes - $0 }))
        )
      })
    byName = report.byName.map { row in
      Name(
        name: row.name, mergedNames: row.mergedNames, images: row.selection.images,
        bytes: row.selection.bytes, sampled: row.sampled, measured: row.savings.measured,
        sampleBytesBefore: row.savings.bytesBefore, sampleBytesAfter: row.savings.bytesAfter,
        savedRatio: row.savings.savedRatio)
    }
  }

  enum CodingKeys: String, CodingKey {
    case schema, mode, backend, prefix, names, matches, options, seed, selection, sample, skipped
    case estimate, untouched, formats
    case selectedFormats = "selected_formats"
    case runID = "run_id"
    case assetIDs = "asset_ids"
    case hashMismatch = "hash_mismatch"
    case readFailures = "read_failures"
    case byName = "by_name"
  }
}

struct OptimizeApplyPlanDocument: Encodable {
  let schema = "pinax.optimize.v1"
  let mode = "apply_plan"
  let fromRunID: Int64
  let backend: String
  let prefix: String
  let names: [String]
  let matches: [String]
  let assetIDs: [Int64]
  let options: OptimizeDocument.Options
  let limit: Int
  let maxLimit = CatalogOptimize.maxPerConfirmation
  let totalRemaining: Int
  let candidates: [OptimizeSelectedImage]

  init(_ plan: OptimizeApplyPlan) {
    let params = plan.params
    fromRunID = plan.fromRunID
    backend = params.backend
    prefix = params.prefix
    names = params.names
    matches = params.matches
    assetIDs = params.assetIDs
    options = OptimizeDocument.Options(
      fingerprint: params.fingerprint, longestEdge: params.longestEdge,
      quality: params.quality.percent, keepMetadata: params.keepMetadata)
    limit = plan.limit
    totalRemaining = plan.totalRemaining
    candidates = plan.candidates
  }

  enum CodingKeys: String, CodingKey {
    case schema, mode, backend, prefix, names, matches, options, limit, candidates
    case fromRunID = "from_run_id"
    case assetIDs = "asset_ids"
    case maxLimit = "max_limit"
    case totalRemaining = "total_remaining"
  }
}

struct OptimizeApplyDocument: Encodable {
  let schema = "pinax.optimize.v1"
  let mode = "apply"
  let runID: Int64
  let fromRunID: Int64
  let backend: String
  let prefix: String
  let names: [String]
  let matches: [String]
  let assetIDs: [Int64]
  let options: OptimizeDocument.Options
  let limit: Int
  let originalsDir: String
  let optimized: Int
  let bytesBefore: Int64
  let bytesAfter: Int64
  let savedBytes: Int64
  let skipped: [String: Int]
  let failed: Int
  let items: [OptimizeApplyItem]

  init(_ result: OptimizeApplyResult) {
    let report = result.report
    let params = report.params
    runID = result.runID
    fromRunID = report.fromRunID
    backend = params.backend
    prefix = params.prefix
    names = params.names
    matches = params.matches
    assetIDs = params.assetIDs
    options = OptimizeDocument.Options(
      fingerprint: params.fingerprint, longestEdge: params.longestEdge,
      quality: params.quality.percent, keepMetadata: params.keepMetadata)
    limit = report.limit
    originalsDir = report.originalsDir
    optimized = report.optimized
    bytesBefore = report.bytesBefore
    bytesAfter = report.bytesAfter
    savedBytes = report.savedBytes
    skipped = Dictionary(
      uniqueKeysWithValues: OptimizeApplySkipReason.allCases.map {
        ($0.rawValue, report.skipped[$0.rawValue] ?? 0)
      })
    failed = report.failed
    items = report.items
  }

  enum CodingKeys: String, CodingKey {
    case schema, mode, backend, prefix, names, matches, options, limit, optimized, skipped, failed
    case items
    case runID = "run_id"
    case fromRunID = "from_run_id"
    case assetIDs = "asset_ids"
    case originalsDir = "originals_dir"
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
    case savedBytes = "saved_bytes"
  }
}
