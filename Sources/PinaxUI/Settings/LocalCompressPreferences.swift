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

/// The compress drop zone's settings: its switch, corner and look (size,
/// layout, appearance), the batch threshold, where copies go, the image settings and how long originals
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
    _convertsToJPEG = Published(
      wrappedValue: (defaults.stringArray(forKey: Self.convertsKey)).map {
        Set($0.compactMap(ConvertibleFormat.init(rawValue:)))
      } ?? ConvertibleFormat.defaults)
    _keepsMetadata = Published(
      wrappedValue: defaults.object(forKey: Self.keepsMetadataKey) as? Bool ?? true)
    let days = defaults.object(forKey: Self.retentionDaysKey) as? Int ?? Self.defaultRetentionDays
    _retentionDays = Published(
      wrappedValue: Self.retentionChoices.contains(days) ? days : Self.defaultRetentionDays)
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
