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

/// Settings ▸ Compress, which the zone, the batch window and the menu bar
/// share, and the compress zone's corner and look (size, layout,
/// appearance): its switch, the batch threshold, where copies go, the
/// image settings and how long originals are kept. Machine-local, in `UserDefaults`, apart from every project's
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
  /// Older builds' format list; only its PNG decides Adaptive's start.
  private static let convertsKey = prefix + "convertsToJPEG"
  private static let convertToKey = prefix + "convertTo"
  private static let adaptiveKey = prefix + "adaptive"
  private static let keepsLargerKey = prefix + "keepsLarger"
  private static let downscaleKey = prefix + "downscale"
  private static let keepsMetadataKey = prefix + "keepsMetadata"
  private static let retentionDaysKey = prefix + "retentionDays"
  private static let historyRetentionKey = prefix + "historyRetention"
  private static let appearanceKey = prefix + "appearance"
  private static let layoutKey = prefix + "layout"
  private static let widthKey = prefix + "width"
  private static let heightKey = prefix + "height"
  /// The upload zone's look, which the compress zone starts from.
  private static let uploadAppearanceKey = "pinax.dropZone.appearance"
  private static let uploadLayoutKey = "pinax.dropZone.layout"
  private static let uploadWidthKey = "pinax.dropZone.width"
  private static let uploadHeightKey = "pinax.dropZone.height"

  public static let thresholdRange = 2...500
  public static let defaultThreshold = 30
  public static let retentionChoices = [1, 3, 7, 14, 30]
  public static let defaultRetentionDays = 7
  /// The formats Keep format still turns into JPEG: camera and print
  /// formats few apps can show.
  public static let keepFormatConversions: Set<ConvertibleFormat> = ConvertibleFormat.defaults
    .subtracting([.png])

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
    didSet {
      let clamped = Self.clampedEdge(longestEdge)
      if clamped != longestEdge {
        longestEdge = clamped
        return
      }
      if oldValue != longestEdge { defaults.set(longestEdge ?? 0, forKey: Self.longestEdgeKey) }
    }
  }

  @Published public var convertTo: BatchCompressParameters.ConvertTo {
    didSet { if oldValue != convertTo { defaults.set(convertTo.rawValue, forKey: Self.convertToKey) } }
  }

  /// Adaptive (PNG ↔ JPEG): an opaque PNG becomes whichever is smaller.
  /// Only with Keep format.
  @Published public var adaptive: Bool {
    didSet { if oldValue != adaptive { defaults.set(adaptive, forKey: Self.adaptiveKey) } }
  }

  @Published public var keepsLarger: Bool {
    didSet { if oldValue != keepsLarger { defaults.set(keepsLarger, forKey: Self.keepsLargerKey) } }
  }

  /// 1 keeps the size; 0.5 halves the sides.
  @Published public var downscale: Double {
    didSet { if oldValue != downscale { defaults.set(downscale, forKey: Self.downscaleKey) } }
  }

  /// The formats that become JPEG with Keep format: the fixed ones, and
  /// PNG with Adaptive.
  public var convertsToJPEG: Set<ConvertibleFormat> {
    adaptive ? Self.keepFormatConversions.union([.png]) : Self.keepFormatConversions
  }

  /// On by default: these are the person's own files.
  @Published public var keepsMetadata: Bool {
    didSet { if oldValue != keepsMetadata { defaults.set(keepsMetadata, forKey: Self.keepsMetadataKey) } }
  }

  @Published public var retentionDays: Int {
    didSet { if oldValue != retentionDays { defaults.set(retentionDays, forKey: Self.retentionDaysKey) } }
  }

  /// How long a compress run's record stays after its originals are deleted.
  @Published public var historyRetention: LocalHistoryRetention {
    didSet {
      if oldValue != historyRetention {
        defaults.set(historyRetention.rawValue, forKey: Self.historyRetentionKey)
      }
    }
  }

  @Published public var appearance: DropZoneAppearance {
    didSet {
      guard oldValue != appearance else { return }
      defaults.set(appearance.rawValue, forKey: Self.appearanceKey)
      lookChanged.send()
    }
  }

  @Published public var layout: DropZoneLayout {
    didSet {
      guard oldValue != layout else { return }
      defaults.set(layout.rawValue, forKey: Self.layoutKey)
      lookChanged.send()
    }
  }

  /// The panel's size, always inside `DropZoneSize`'s ranges.
  @Published public private(set) var size: CGSize {
    didSet {
      guard oldValue != size else { return }
      defaults.set(Double(size.width), forKey: Self.widthKey)
      defaults.set(Double(size.height), forKey: Self.heightKey)
      lookChanged.send()
      placementChanged.send()
    }
  }

  public func setSize(_ size: CGSize) {
    let clamped = DropZoneSize.clamped(size)
    if clamped != self.size { self.size = clamped }
  }

  public func resetSize() {
    setSize(DropZoneSize.defaultSize)
  }

  /// The shell's reaction to the switch.
  public var onEnabledChange: ((Bool) -> Void)?

  private let placementChanged = ChangeEvent()
  private let lookChanged = ChangeEvent()

  /// Size, layout or appearance changed.
  func observeLook(_ handler: @escaping @MainActor () -> Void) -> AnyCancellable {
    lookChanged.observe(handler)
  }

  /// The switch, the corner or the size changed: both zones are placed again, since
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
    _convertTo = Published(
      wrappedValue: BatchCompressParameters.ConvertTo(
        rawValue: defaults.string(forKey: Self.convertToKey) ?? "") ?? .keepFormat)
    _adaptive = Published(
      wrappedValue: defaults.object(forKey: Self.adaptiveKey) as? Bool
        ?? defaults.stringArray(forKey: Self.convertsKey).map { $0.contains(ConvertibleFormat.png.rawValue) }
        ?? true)
    _keepsLarger = Published(
      wrappedValue: defaults.object(forKey: Self.keepsLargerKey) as? Bool ?? false)
    let scale = defaults.object(forKey: Self.downscaleKey) as? Double ?? 1
    _downscale = Published(
      wrappedValue: BatchCompressParameters.downscaleChoices.contains(scale) ? scale : 1)
    _keepsMetadata = Published(
      wrappedValue: defaults.object(forKey: Self.keepsMetadataKey) as? Bool ?? true)
    let days = defaults.object(forKey: Self.retentionDaysKey) as? Int ?? Self.defaultRetentionDays
    _retentionDays = Published(
      wrappedValue: Self.retentionChoices.contains(days) ? days : Self.defaultRetentionDays)
    _historyRetention = Published(
      wrappedValue: LocalHistoryRetention(
        rawValue: defaults.string(forKey: Self.historyRetentionKey) ?? "") ?? .default)
    // Until set, the look is the upload zone's as it is now.
    func string(_ key: String, else fallback: String) -> String {
      defaults.string(forKey: key) ?? defaults.string(forKey: fallback) ?? ""
    }
    func number(_ key: String, else fallback: String, default value: CGFloat) -> Double {
      defaults.object(forKey: key) as? Double ?? defaults.object(forKey: fallback) as? Double
        ?? Double(value)
    }
    _appearance = Published(
      wrappedValue: DropZoneAppearance(
        rawValue: string(Self.appearanceKey, else: Self.uploadAppearanceKey)) ?? .system)
    _layout = Published(
      wrappedValue: DropZoneLayout(rawValue: string(Self.layoutKey, else: Self.uploadLayoutKey))
        ?? .list)
    _size = Published(
      wrappedValue: DropZoneSize.clamped(
        CGSize(
          width: number(
            Self.widthKey, else: Self.uploadWidthKey, default: DropZoneSize.defaultSize.width),
          height: number(
            Self.heightKey, else: Self.uploadHeightKey, default: DropZoneSize.defaultSize.height))))
    // Kept from then on, so a later change to the upload zone stays its own.
    if defaults.object(forKey: Self.widthKey) == nil {
      defaults.set(appearance.rawValue, forKey: Self.appearanceKey)
      defaults.set(layout.rawValue, forKey: Self.layoutKey)
      defaults.set(Double(size.width), forKey: Self.widthKey)
      defaults.set(Double(size.height), forKey: Self.heightKey)
    }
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

  /// Everything a drop on the zone, the batch window and the menu bar's
  /// Compress Images… start from.
  public var settings: LocalCompressSettings {
    var parameters = BatchCompressParameters()
    parameters.quality = quality
    parameters.convertTo = convertTo
    parameters.adaptive = adaptive
    parameters.keepsMetadata = keepsMetadata
    parameters.keepsLarger = keepsLarger
    parameters.downscale = downscale
    parameters.longestEdge = longestEdge
    parameters.convertsToJPEG = Self.keepFormatConversions
    var settings = parameters.settings
    settings.placement = placement
    return settings
  }

  /// Days as the menu names them: `7 days`, `1 day`.
  nonisolated public static func retentionLabel(_ days: Int) -> String {
    days == 1 ? "1 day" : "\(days) days"
  }

  /// Longest edge as typed: nothing, zero or less is no limit.
  nonisolated public static func clampedEdge(_ edge: Int?) -> Int? {
    guard let edge, edge > 0 else { return nil }
    return min(edge, 16_384)
  }
}
