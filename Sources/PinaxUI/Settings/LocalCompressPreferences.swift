import CatalogCore
import Combine
import Foundation

/// Where a copy in the source's own format goes, as Settings offers it.
public enum CompressSameFormatChoice: String, CaseIterable, Sendable {
  case replace
  case beside
  case folder

  public var label: String {
    switch self {
    case .replace: "Replace original"
    case .beside: "Save beside original"
    case .folder: "Choose Folder…"
    }
  }
}

/// Where a copy in another format goes, as Settings offers it.
public enum CompressChangedFormatChoice: String, CaseIterable, Sendable {
  case beside
  case replace
  case folder

  public var label: String {
    switch self {
    case .beside: "Save beside original"
    case .replace: "Replace original"
    case .folder: "Choose Folder…"
    }
  }
}

/// The compress drop zone's settings: its switch and corner, the batch
/// threshold, where copies go, the image settings and how long originals
/// are kept. Machine-local, in `UserDefaults`, apart from every project's
/// upload settings.
@MainActor
public final class LocalCompressPreferences: ObservableObject {
  private static let prefix = "pinax.compressZone."
  private static let enabledKey = prefix + "enabled"
  private static let cornerKey = prefix + "corner"
  private static let thresholdKey = prefix + "batchThreshold"
  private static let sameFormatKey = prefix + "sameFormat"
  private static let sameFormatFolderKey = prefix + "sameFormatFolder"
  private static let changedFormatKey = prefix + "changedFormat"
  private static let changedFormatFolderKey = prefix + "changedFormatFolder"
  private static let qualityKey = prefix + "quality"
  private static let longestEdgeKey = prefix + "longestEdge"
  private static let convertsKey = prefix + "convertsToJPEG"
  private static let keepsMetadataKey = prefix + "keepsMetadata"
  private static let retentionDaysKey = prefix + "retentionDays"

  public static let thresholdRange = 2...500
  public static let defaultThreshold = 30
  public static let retentionChoices = [1, 3, 7, 14, 30]
  public static let defaultRetentionDays = 7
  public static let longestEdgeChoices = [4096, 3072, 2048, 1600]

  private let defaults: UserDefaults

  /// Off by default: the zone overwrites files, so it is never on unasked.
  @Published public var isEnabled: Bool {
    didSet {
      guard oldValue != isEnabled else { return }
      defaults.set(isEnabled, forKey: Self.enabledKey)
      placementChanged.send()
      onEnabledChange?(isEnabled)
    }
  }

  @Published public var corner: DropZoneCorner {
    didSet {
      guard oldValue != corner else { return }
      defaults.set(corner.rawValue, forKey: Self.cornerKey)
      placementChanged.send()
    }
  }

  /// More images than this in one drop go to the batch window.
  @Published public var batchThreshold: Int {
    didSet {
      let clamped = Self.clampedThreshold(batchThreshold)
      if clamped != batchThreshold {
        batchThreshold = clamped
        return
      }
      guard oldValue != batchThreshold else { return }
      defaults.set(batchThreshold, forKey: Self.thresholdKey)
    }
  }

  @Published public var sameFormat: CompressSameFormatChoice {
    didSet { if oldValue != sameFormat { defaults.set(sameFormat.rawValue, forKey: Self.sameFormatKey) } }
  }

  @Published public var sameFormatFolder: URL? {
    didSet { defaults.set(sameFormatFolder?.path, forKey: Self.sameFormatFolderKey) }
  }

  @Published public var changedFormat: CompressChangedFormatChoice {
    didSet {
      if oldValue != changedFormat { defaults.set(changedFormat.rawValue, forKey: Self.changedFormatKey) }
    }
  }

  @Published public var changedFormatFolder: URL? {
    didSet { defaults.set(changedFormatFolder?.path, forKey: Self.changedFormatFolderKey) }
  }

  @Published public var quality: CompressionQuality {
    didSet { if oldValue != quality { defaults.set(quality.percent, forKey: Self.qualityKey) } }
  }

  /// nil = no limit.
  @Published public var longestEdge: Int? {
    didSet { if oldValue != longestEdge { defaults.set(longestEdge ?? 0, forKey: Self.longestEdgeKey) } }
  }

  @Published public var convertsToJPEG: Set<ConvertibleFormat> {
    didSet {
      guard oldValue != convertsToJPEG else { return }
      defaults.set(ConvertibleFormat.ordered(convertsToJPEG).map(\.rawValue), forKey: Self.convertsKey)
    }
  }

  /// On by default: these are the person's own files.
  @Published public var keepsMetadata: Bool {
    didSet { if oldValue != keepsMetadata { defaults.set(keepsMetadata, forKey: Self.keepsMetadataKey) } }
  }

  @Published public var retentionDays: Int {
    didSet { if oldValue != retentionDays { defaults.set(retentionDays, forKey: Self.retentionDaysKey) } }
  }

  /// The shell's reaction to the switch.
  public var onEnabledChange: ((Bool) -> Void)?

  private let placementChanged = ChangeEvent()

  /// The switch or the corner changed: both zones are placed again, since
  /// two on one side share its height.
  func observePlacement(_ handler: @escaping @MainActor () -> Void) -> AnyCancellable {
    placementChanged.observe(handler)
  }

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    _isEnabled = Published(wrappedValue: defaults.object(forKey: Self.enabledKey) as? Bool ?? false)
    _corner = Published(
      wrappedValue: DropZoneCorner(rawValue: defaults.string(forKey: Self.cornerKey) ?? "")
        ?? .bottomRight)
    _batchThreshold = Published(
      wrappedValue: Self.clampedThreshold(
        defaults.object(forKey: Self.thresholdKey) as? Int ?? Self.defaultThreshold))
    _sameFormat = Published(
      wrappedValue: CompressSameFormatChoice(
        rawValue: defaults.string(forKey: Self.sameFormatKey) ?? "") ?? .replace)
    _sameFormatFolder = Published(
      wrappedValue: defaults.string(forKey: Self.sameFormatFolderKey).map {
        URL(fileURLWithPath: $0, isDirectory: true)
      })
    _changedFormat = Published(
      wrappedValue: CompressChangedFormatChoice(
        rawValue: defaults.string(forKey: Self.changedFormatKey) ?? "") ?? .beside)
    _changedFormatFolder = Published(
      wrappedValue: defaults.string(forKey: Self.changedFormatFolderKey).map {
        URL(fileURLWithPath: $0, isDirectory: true)
      })
    _quality = Published(
      wrappedValue: (defaults.object(forKey: Self.qualityKey) as? Int).map { CompressionQuality($0) }
        ?? .default)
    let edge = defaults.object(forKey: Self.longestEdgeKey) as? Int ?? 0
    _longestEdge = Published(wrappedValue: edge > 0 ? edge : nil)
    _convertsToJPEG = Published(
      wrappedValue: (defaults.stringArray(forKey: Self.convertsKey)).map {
        Set($0.compactMap(ConvertibleFormat.init(rawValue:)))
      } ?? ConvertibleFormat.defaults)
    _keepsMetadata = Published(
      wrappedValue: defaults.object(forKey: Self.keepsMetadataKey) as? Bool ?? true)
    let days = defaults.object(forKey: Self.retentionDaysKey) as? Int ?? Self.defaultRetentionDays
    _retentionDays = Published(
      wrappedValue: Self.retentionChoices.contains(days) ? days : Self.defaultRetentionDays)
  }

  static func clampedThreshold(_ value: Int) -> Int {
    min(max(value, thresholdRange.lowerBound), thresholdRange.upperBound)
  }

  /// Seconds a backup is kept.
  public var retention: TimeInterval { TimeInterval(retentionDays) * 86_400 }

  /// The placement the settings describe. A folder choice with no folder
  /// chosen falls back to the default for that case.
  public var placement: LocalPlacement {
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

  /// Everything a drop on the zone is compressed with.
  public var settings: LocalCompressSettings {
    LocalCompressSettings(
      options: CompressionOptions(
        longestEdge: longestEdge, quality: quality, removesMetadata: !keepsMetadata,
        convertsToJPEG: convertsToJPEG),
      output: .automatic, keepsLarger: false, placement: placement)
  }

  /// Days as the menu names them: `7 days`, `1 day`.
  nonisolated public static func retentionLabel(_ days: Int) -> String {
    days == 1 ? "1 day" : "\(days) days"
  }

  /// The longest-edge menu's words: `No limit`, `2048 px`.
  nonisolated public static func longestEdgeLabel(_ edge: Int?) -> String {
    edge.map { "\($0) px" } ?? "No limit"
  }
}
