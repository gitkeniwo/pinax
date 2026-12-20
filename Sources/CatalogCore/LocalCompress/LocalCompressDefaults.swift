import Foundation

/// How `Settings ▸ Compress` chooses an output format.
public enum LocalCompressConvertTo: String, CaseIterable, Hashable, Sendable {
  case keepFormat
  case jpeg
  case png
  case webp
}

/// Where a copy in the source's own format goes, as Settings stores it.
public enum LocalCompressSameFormatChoice: String, CaseIterable, Hashable, Sendable {
  case replace
  case beside
  case folder
}

/// Where a copy in another format goes, as Settings stores it.
public enum LocalCompressChangedFormatChoice: String, CaseIterable, Hashable, Sendable {
  case beside
  case replace
  case folder
}

/// A point-in-time reading of `Settings ▸ Compress` and related defaults.
public struct LocalCompressSnapshot: Hashable, Sendable {
  public let sameFormat: LocalCompressSameFormatChoice
  public let sameFormatFolder: URL?
  public let changedFormat: LocalCompressChangedFormatChoice
  public let changedFormatFolder: URL?
  public let quality: CompressionQuality
  public let longestEdge: Int?
  public let convertTo: LocalCompressConvertTo
  public let adaptive: Bool
  public let keepsLarger: Bool
  public let downscale: Double
  public let keepsMetadata: Bool
  public let retentionDays: Int
  public let historyRetention: LocalHistoryRetention
  public let includeCompressHistory: Bool

  public init(
    sameFormat: LocalCompressSameFormatChoice = .replace,
    sameFormatFolder: URL? = nil,
    changedFormat: LocalCompressChangedFormatChoice = .beside,
    changedFormatFolder: URL? = nil,
    quality: CompressionQuality = .default,
    longestEdge: Int? = nil,
    convertTo: LocalCompressConvertTo = .keepFormat,
    adaptive: Bool = true,
    keepsLarger: Bool = false,
    downscale: Double = 1,
    keepsMetadata: Bool = false,
    retentionDays: Int = LocalCompressDefaults.defaultRetentionDays,
    historyRetention: LocalHistoryRetention = .default,
    includeCompressHistory: Bool = true
  ) {
    self.sameFormat = sameFormat
    self.sameFormatFolder = sameFormatFolder
    self.changedFormat = changedFormat
    self.changedFormatFolder = changedFormatFolder
    self.quality = quality
    self.longestEdge = longestEdge
    self.convertTo = convertTo
    self.adaptive = adaptive
    self.keepsLarger = keepsLarger
    self.downscale = downscale
    self.keepsMetadata = keepsMetadata
    self.retentionDays = retentionDays
    self.historyRetention = historyRetention
    self.includeCompressHistory = includeCompressHistory
  }

  /// Seconds a backup is kept.
  public var retention: TimeInterval { TimeInterval(retentionDays) * 86_400 }

  /// The formats that become JPEG with Keep format: the fixed ones, and PNG
  /// with Adaptive.
  public var convertsToJPEG: Set<ConvertibleFormat> {
    adaptive
      ? LocalCompressDefaults.keepFormatConversions.union([.png])
      : LocalCompressDefaults.keepFormatConversions
  }

  /// The placement these settings describe. A folder choice with no folder
  /// falls back to the default for that case.
  public var placement: LocalPlacement {
    LocalCompressDefaults.placement(
      sameFormat: sameFormat,
      sameFormatFolder: sameFormatFolder,
      changedFormat: changedFormat,
      changedFormatFolder: changedFormatFolder)
  }

  /// The engine settings matching these preferences.
  public var settings: LocalCompressSettings {
    LocalCompressDefaults.settings(
      quality: quality,
      longestEdge: longestEdge,
      convertTo: convertTo,
      adaptive: adaptive,
      keepsMetadata: keepsMetadata,
      keepsLarger: keepsLarger,
      downscale: downscale,
      placement: placement)
  }
}

/// Shared `UserDefaults` keys, constants, and reading logic for local
/// compression preferences across the app and CLI.
public enum LocalCompressDefaults: Sendable {
  public static let appSuiteName = "gitkeniwo.PinaxApp"
  public static let suiteEnvKey = "PINAX_COMPRESS_DEFAULTS_SUITE"

  public static let retentionChoices = [1, 3, 7, 14, 30]
  public static let defaultRetentionDays = 7
  /// The formats Keep format still turns into JPEG: camera and print
  /// formats few apps can show.
  public static let keepFormatConversions: Set<ConvertibleFormat> = ConvertibleFormat.defaults
    .subtracting([.png])
  public static let downscaleChoices: [Double] = [1, 0.9, 0.85, 0.8, 0.75, 0.7, 0.6, 0.5, 0.4, 0.25]

  public enum Keys: Sendable {
    public static let prefix = "pinax.compressZone."
    public static let sameFormat = prefix + "sameFormat"
    public static let sameFormatFolder = prefix + "sameFormatFolder"
    public static let changedFormat = prefix + "changedFormat"
    public static let changedFormatFolder = prefix + "changedFormatFolder"
    public static let compression = prefix + "compression"
    public static let quality = prefix + "quality"
    public static let longestEdge = prefix + "longestEdge"
    /// Older builds' format list; only its PNG decides Adaptive's start.
    public static let convertsToJPEG = prefix + "convertsToJPEG"
    public static let convertTo = prefix + "convertTo"
    public static let adaptive = prefix + "adaptive"
    public static let keepsLarger = prefix + "keepsLarger"
    public static let downscale = prefix + "downscale"
    public static let keepsMetadata = prefix + "keepsMetadata"
    public static let retentionDays = prefix + "retentionDays"
    public static let historyRetention = prefix + "historyRetention"
    public static let includeCompressHistory = "pinax.backup.includeCompressHistory"
  }

  /// Returns the suite named by `PINAX_COMPRESS_DEFAULTS_SUITE` when set and
  /// non-empty; otherwise the app suite (`gitkeniwo.PinaxApp`) or `.standard`.
  public static func sharedDefaults(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> UserDefaults {
    if let suite = environment[suiteEnvKey], !suite.isEmpty,
      let custom = UserDefaults(suiteName: suite)
    {
      return custom
    }
    return UserDefaults(suiteName: appSuiteName) ?? .standard
  }

  public static func load(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> LocalCompressSnapshot {
    load(from: sharedDefaults(environment: environment))
  }

  public static func load(from defaults: UserDefaults) -> LocalCompressSnapshot {
    let sameFormat =
      LocalCompressSameFormatChoice(rawValue: defaults.string(forKey: Keys.sameFormat) ?? "")
      ?? .replace
    let sameFormatFolder = folderURL(defaults.string(forKey: Keys.sameFormatFolder))
    let changedFormat =
      LocalCompressChangedFormatChoice(rawValue: defaults.string(forKey: Keys.changedFormat) ?? "")
      ?? .beside
    let changedFormatFolder = folderURL(defaults.string(forKey: Keys.changedFormatFolder))
    let quality: CompressionQuality
    if let stored = integer(forKey: Keys.compression, in: defaults) {
      quality = CompressionQuality(stored)
    } else if let legacyQuality = integer(forKey: Keys.quality, in: defaults) {
      quality = CompressionQuality.fromLegacyQuality(legacyQuality)
    } else {
      quality = .default
    }
    let longestEdge = clampedEdge(defaults.object(forKey: Keys.longestEdge) as? Int)
    let convertTo =
      LocalCompressConvertTo(rawValue: defaults.string(forKey: Keys.convertTo) ?? "")
      ?? .keepFormat
    let adaptive =
      defaults.object(forKey: Keys.adaptive) as? Bool
      ?? defaults.stringArray(forKey: Keys.convertsToJPEG).map {
        $0.contains(ConvertibleFormat.png.rawValue)
      }
      ?? true
    let keepsLarger = defaults.object(forKey: Keys.keepsLarger) as? Bool ?? false
    let scale = defaults.object(forKey: Keys.downscale) as? Double ?? 1
    let downscale = downscaleChoices.contains(scale) ? scale : 1
    let keepsMetadata = defaults.object(forKey: Keys.keepsMetadata) as? Bool ?? false
    let days = defaults.object(forKey: Keys.retentionDays) as? Int ?? defaultRetentionDays
    let retentionDays = retentionChoices.contains(days) ? days : defaultRetentionDays
    let historyRetention =
      LocalHistoryRetention(rawValue: defaults.string(forKey: Keys.historyRetention) ?? "")
      ?? .default
    let includeCompressHistory =
      defaults.object(forKey: Keys.includeCompressHistory) as? Bool ?? true

    return LocalCompressSnapshot(
      sameFormat: sameFormat,
      sameFormatFolder: sameFormatFolder,
      changedFormat: changedFormat,
      changedFormatFolder: changedFormatFolder,
      quality: quality,
      longestEdge: longestEdge,
      convertTo: convertTo,
      adaptive: adaptive,
      keepsLarger: keepsLarger,
      downscale: downscale,
      keepsMetadata: keepsMetadata,
      retentionDays: retentionDays,
      historyRetention: historyRetention,
      includeCompressHistory: includeCompressHistory)
  }

  /// Longest edge as stored: nothing, zero or less is no limit.
  public static func clampedEdge(_ edge: Int?) -> Int? {
    guard let edge, edge > 0 else { return nil }
    return min(edge, 16_384)
  }

  /// Days as named in menus: `7 days`, `1 day`.
  public static func retentionLabel(_ days: Int) -> String {
    days == 1 ? "1 day" : "\(days) days"
  }

  /// Maps UI placement choices to `LocalPlacement`, falling back to the default
  /// when `.folder` has no chosen directory.
  public static func placement(
    sameFormat: LocalCompressSameFormatChoice,
    sameFormatFolder: URL?,
    changedFormat: LocalCompressChangedFormatChoice,
    changedFormatFolder: URL?
  ) -> LocalPlacement {
    let same: SameFormatPlacement =
      switch sameFormat {
      case .replace: .replace
      case .beside: .suffix(SameFormatPlacement.defaultSuffix)
      case .folder: sameFormatFolder.map { .folder($0) } ?? .replace
      }
    let changed: ChangedFormatPlacement =
      switch changedFormat {
      case .beside: .nextTo
      case .replace: .replace
      case .folder: changedFormatFolder.map { .folder($0) } ?? .nextTo
      }
    return LocalPlacement(sameFormat: same, changedFormat: changed)
  }

  /// Maps preference/form fields into `LocalCompressSettings`.
  public static func settings(
    quality: CompressionQuality,
    longestEdge: Int?,
    convertTo: LocalCompressConvertTo,
    adaptive: Bool,
    keepsMetadata: Bool,
    keepsLarger: Bool,
    downscale: Double,
    convertsToJPEG: Set<ConvertibleFormat> = keepFormatConversions,
    placement: LocalPlacement
  ) -> LocalCompressSettings {
    var formats = convertsToJPEG
    if adaptive { formats.insert(.png) }
    let options = CompressionOptions(
      longestEdge: longestEdge,
      quality: quality,
      removesMetadata: !keepsMetadata,
      convertsToJPEG: formats)
    let output: LocalOutputFormat =
      switch convertTo {
      case .keepFormat: formats.isEmpty ? .keepFormat : .automatic
      case .jpeg: .jpeg
      case .png: .png
      case .webp: .webp
      }
    return LocalCompressSettings(
      options: options,
      output: output,
      keepsLarger: keepsLarger,
      placement: placement,
      downscale: downscale < 1 ? downscale : nil)
  }

  /// Saves `quality` under `Keys.compression` so subsequent loads use it
  /// rather than any legacy `Keys.quality`.
  public static func save(_ quality: CompressionQuality, to defaults: UserDefaults) {
    defaults.set(quality.percent, forKey: Keys.compression)
  }

  private static func integer(forKey key: String, in defaults: UserDefaults) -> Int? {
    guard let number = defaults.object(forKey: key) as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      !CFNumberIsFloatType(number)
    else { return nil }
    return number.intValue
  }

  private static func folderURL(_ path: String?) -> URL? {
    guard let path, !path.isEmpty else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }
}
