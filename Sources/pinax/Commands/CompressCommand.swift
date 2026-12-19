import ArgumentParser
import CatalogCore
import Foundation

/// `pinax compress`: compresses image files on disk, and restores them
/// from the backups it keeps.
struct CompressCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "compress",
    abstract: "Compress image files on disk, and restore the originals.",
    discussion: """
      By default, `compress files` and `compress redo` follow Settings ▸ \
      Compress (pass --builtin-defaults to ignore them). Originals that are \
      overwritten or removed are backed up first and kept until pruned or \
      deleted with `compress history rm`. Set PINAX_ORIGINALS_DIR to keep \
      them elsewhere.
      """,
    subcommands: [
      CompressFilesCommand.self,
      CompressRestoreCommand.self,
      CompressRedoCommand.self,
      CompressHistoryCommand.self,
      CompressBackupsCommand.self,
    ],
    defaultSubcommand: CompressFilesCommand.self
  )
}

/// Output format conversion choice for `--convert` / `--output`.
enum CompressConvertOption: String, ExpressibleByArgument, CaseIterable {
  case keep
  case jpeg
  case png
  case webp
  case auto

  init?(argument: String) {
    switch argument.lowercased() {
    case "keep": self = .keep
    case "jpeg", "jpg": self = .jpeg
    case "png": self = .png
    case "webp": self = .webp
    case "auto", "automatic": self = .auto
    default: return nil
    }
  }
}

/// Output stream/document formats for `compress files` and `compress redo`.
enum CompressOutputFormat: String, ExpressibleByArgument, CaseIterable {
  case table
  case json
  case jsonl
}

/// The settings shared by compressing and redoing.
struct CompressSettingsOptions: ParsableArguments {
  @Option(help: ArgumentHelp(CompressionQuality.cliHelp))
  var compression: CompressionQuality?

  @Option(help: .hidden)
  var quality: LegacyCompressionQuality?

  @Option(
    help: ArgumentHelp(
      "keep, jpeg, png, webp, or auto. keep converts camera and print formats (and PNG with "
        + "--adaptive) to JPEG when smaller; auto is an alias for keep with --adaptive; "
        + "webp converts to WebP.",
      valueName: "format"))
  var convert: CompressConvertOption?

  @Option(
    name: [.customLong("output"), .customLong("output-format")],
    help: ArgumentHelp("Output image format (alias for --convert).", valueName: "format"))
  var output: CompressConvertOption?

  @Flag(
    inversion: .prefixedNo,
    help: "Convert opaque PNGs to JPEG when smaller (with --convert keep).")
  var adaptive: Bool?

  @Option(help: "The longest edge in pixels, or none to keep the size.")
  var longestEdge: LongestEdge?

  @Option(help: ArgumentHelp("Scale down: percentage (75%), decimal (0.75), or none.", valueName: "factor"))
  var scale: ScaleFactor?

  @Flag(help: "Keep or remove EXIF, location and other metadata (color profile stays).")
  var metadata: MetadataPreference?

  @Flag(name: .customLong("remove-metadata"), help: .hidden)
  var removeMetadata = false

  @Flag(
    inversion: .prefixedNo,
    help: "Keep a copy even when it saves little or is larger.")
  var keepLarger: Bool?

  @Flag(
    name: .customLong("builtin-defaults"),
    help: "Ignore Settings ▸ Compress and start from built-in defaults.")
  var builtinDefaults = false

  func validate() throws {
    if compression != nil && quality != nil {
      throw ValidationError("Pass only one of --compression and --quality.")
    }
    if convert != nil && output != nil {
      throw ValidationError("Pass only one of --convert and --output.")
    }
    if metadata != nil && removeMetadata {
      throw ValidationError(
        "Pass only one of --strip-metadata, --keep-metadata and --remove-metadata.")
    }
    if (convert ?? output) == .auto && adaptive == false {
      let flag = convert != nil ? "--convert" : "--output"
      throw ValidationError("\(flag) auto cannot be combined with --no-adaptive.")
    }
  }

  func baselineSnapshot() -> LocalCompressSnapshot {
    builtinDefaults ? LocalCompressSnapshot() : LocalCompressDefaults.load()
  }

  func settings(
    placement: LocalPlacement, baseline: LocalCompressSnapshot? = nil
  ) -> LocalCompressSettings {
    let base = baseline ?? baselineSnapshot()
    let convertTo: LocalCompressConvertTo
    let resolvedAdaptive: Bool
    switch convert ?? output {
    case .keep:
      convertTo = .keepFormat
      resolvedAdaptive = adaptive ?? base.adaptive
    case .jpeg:
      convertTo = .jpeg
      resolvedAdaptive = adaptive ?? base.adaptive
    case .png:
      convertTo = .png
      resolvedAdaptive = adaptive ?? base.adaptive
    case .webp:
      convertTo = .webp
      resolvedAdaptive = adaptive ?? base.adaptive
    case .auto:
      convertTo = .keepFormat
      resolvedAdaptive = true
    case nil:
      convertTo = base.convertTo
      resolvedAdaptive = adaptive ?? base.adaptive
    }

    let resolvedQuality = compression ?? quality?.quality ?? base.quality
    let resolvedLongestEdge: Int? = longestEdge != nil ? longestEdge!.pixels : base.longestEdge
    let resolvedDownscale: Double = scale != nil ? (scale!.factor ?? 1) : base.downscale
    let resolvedKeepsMetadata: Bool =
      removeMetadata ? false : (metadata.map { !$0.removesMetadata } ?? base.keepsMetadata)
    let resolvedKeepsLarger = keepLarger ?? base.keepsLarger

    return LocalCompressDefaults.settings(
      quality: resolvedQuality,
      longestEdge: resolvedLongestEdge,
      convertTo: convertTo,
      adaptive: resolvedAdaptive,
      keepsMetadata: resolvedKeepsMetadata,
      keepsLarger: resolvedKeepsLarger,
      downscale: resolvedDownscale,
      placement: placement)
  }
}

/// Where compressed copies are written, shared by `compress files` and `compress redo`.
struct CompressPlacementOptions: ParsableArguments {
  @Flag(help: "Overwrite originals that keep their format; back them up first.")
  var inPlace = false

  @Flag(help: "With --in-place, also remove an original whose copy is in another format.")
  var replaceConverted = false

  @Flag(help: "Save each copy beside its original.")
  var beside = false

  @Flag(name: .customLong("next-to"), help: .hidden)
  var nextTo = false

  @Option(help: ArgumentHelp("Save copies in this folder.", valueName: "folder"))
  var out: String?

  @Option(
    help: ArgumentHelp(
      "Where same-format copies go: replace, beside, or a folder (with --builtin-defaults, "
        + "an unspecified side defaults to beside).",
      valueName: "target"))
  var sameFormat: PlacementChoice?

  @Option(
    help: ArgumentHelp(
      "Where format-converted copies go: replace, beside, or a folder (with --builtin-defaults, "
        + "an unspecified side defaults to beside).",
      valueName: "target"))
  var newFormat: PlacementChoice?

  private var usesBesideShortcut: Bool { beside || nextTo }
  private var hasShortcut: Bool { inPlace || usesBesideShortcut || out != nil }
  private var hasGranular: Bool { sameFormat != nil || newFormat != nil }
  var hasPlacementFlag: Bool { hasShortcut || hasGranular }

  func validate() throws {
    let shortcuts = [inPlace, usesBesideShortcut, out != nil].filter { $0 }.count
    if shortcuts > 1 {
      throw ValidationError("Pass only one of --in-place, --beside and --out.")
    }
    if hasShortcut && hasGranular {
      throw ValidationError(
        "Cannot combine --in-place, --beside or --out with --same-format or --new-format.")
    }
    if replaceConverted && !inPlace {
      throw ValidationError("--replace-converted needs --in-place.")
    }
    if let out, out.isEmpty {
      throw ValidationError("--out needs a folder.")
    }
  }

  func resolvePlacement(fallback: LocalPlacement) -> LocalPlacement {
    if inPlace {
      return LocalPlacement(
        sameFormat: .replace,
        changedFormat: replaceConverted ? .replace : .nextTo)
    }
    if usesBesideShortcut {
      return .besideOriginals
    }
    if let out {
      return .folder(
        URL(fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true))
    }
    if hasGranular {
      return LocalPlacement(
        sameFormat: sameFormat?.sameFormatPlacement ?? fallback.sameFormat,
        changedFormat: newFormat?.changedFormatPlacement ?? fallback.changedFormat)
    }
    return fallback
  }

  static func validateDestinationFolders(in placement: LocalPlacement) throws {
    var folders: [URL] = []
    if case .folder(let url) = placement.sameFormat { folders.append(url) }
    if case .folder(let url) = placement.changedFormat, !folders.contains(url) {
      folders.append(url)
    }
    for folder in folders {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        throw CLIError.notFound("No folder at \(folder.path).")
      }
    }
  }
}

/// `7d`, `12h`, `30m`.
struct BackupAge: ExpressibleByArgument, Equatable {
  let seconds: TimeInterval

  init?(argument: String) {
    guard let unit = argument.last, let value = Double(argument.dropLast()), value >= 0 else {
      return nil
    }
    switch unit {
    case "d": seconds = value * 86_400
    case "h": seconds = value * 3_600
    case "m": seconds = value * 60
    default: return nil
    }
  }
}

extension LocalHistoryRetention: ExpressibleByArgument {
  public init?(argument: String) {
    switch argument.trimmingCharacters(in: .whitespaces).lowercased() {
    case "with-originals", "with_originals": self = .withOriginals
    case "7d": self = .oneWeek
    case "90d": self = .ninetyDays
    case "365d": self = .oneYear
    case "forever": self = .forever
    default: return nil
    }
  }

  public var defaultValueDescription: String { cliName }

  public static var allValueStrings: [String] {
    ["with-originals", "7d", "90d", "365d", "forever"]
  }

  var cliName: String {
    self == .withOriginals ? "with-originals" : rawValue
  }
}

/// Records the run in the library's activity panel when there is a
/// library; compressing works without one.
func openActivity(subject: String) -> LocalCompressActivity? {
  guard let database = try? openCatalogDatabase() else { return nil }
  return LocalCompressActivity(database: database, mode: .perRun(subject: subject))
}

func loadGuessedCompressSources(whenNeeded needsGuess: Bool) -> [String: LocalCompressSource] {
  guard needsGuess, let database = try? openCatalogDatabase() else { return [:] }
  return RunLog.localCompressSources(in: database)
}

func orderedUnique<T: Hashable>(_ values: [T]) -> [T] {
  var seen = Set<T>()
  return values.filter { seen.insert($0).inserted }
}
