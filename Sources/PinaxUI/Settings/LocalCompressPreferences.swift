import CatalogCore
import Combine
import Foundation

/// Where a copy in the source's own format goes, as Settings offers it.
public typealias CompressSameFormatChoice = LocalCompressSameFormatChoice

extension CompressSameFormatChoice {
  public var label: String {
    switch self {
    case .replace: "Replace original"
    case .beside: "Save next to original"
    case .folder: "Choose Folder…"
    }
  }
}

/// Where a copy in another format goes, as Settings offers it.
public typealias CompressChangedFormatChoice = LocalCompressChangedFormatChoice

extension CompressChangedFormatChoice {
  public var label: String {
    switch self {
    case .beside: "Save next to original"
    case .replace: "Replace original"
    case .folder: "Choose Folder…"
    }
  }
}

/// Where images from other apps are saved before they are compressed there.
public enum CompressReceivedChoice: String, CaseIterable, Hashable, Sendable {
  case downloads
  case folder

  public var label: String {
    switch self {
    case .downloads: "Downloads"
    case .folder: "Choose Folder…"
    }
  }
}

/// What becomes of the compressed copies of photos dragged out of Photos.
public enum CompressPhotosChoice: String, CaseIterable, Hashable, Sendable {
  /// Saved with the images from other apps.
  case sameFolder
  /// Added to Photos as new photos.
  case addToPhotos

  /// Where the copies go; `folder` is the one for images from other apps.
  public func label(folder: URL) -> String {
    switch self {
    case .sameFolder: folder.lastPathComponent
    case .addToPhotos: "Photos library"
    }
  }
}

/// How compression strength is displayed in sliders, presets, and labels.
/// The underlying value is always `CompressionQuality` (`5...100` strength).
public enum CompressionScaleMode: String, CaseIterable, Hashable, Sendable {
  case quality
  case compression

  public static let storageKey = "pinax.localCompress.scaleMode"

  public var rowTitle: String {
    switch self {
    case .quality: "Quality"
    case .compression: "Compression"
    }
  }

  public func formattedPercent(for strength: Int) -> String {
    switch self {
    case .quality: "\(100 - strength)%"
    case .compression: "−\(strength)%"
    }
  }

  public var accessibilityHint: String {
    switch self {
    case .quality:
      "Higher percentage keeps more quality, lower makes smaller files."
    case .compression:
      "Higher negative percentage compresses more strongly for smaller files."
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
  private typealias Keys = LocalCompressDefaults.Keys

  private static let prefix = Keys.prefix
  private static let enabledKey = prefix + "enabled"
  private static let cornerKey = prefix + "corner"
  private static let thresholdKey = prefix + "batchThreshold"
  private static let receivedKey = prefix + "received"
  private static let receivedFolderKey = prefix + "receivedFolder"
  private static let photosKey = prefix + "photos"
  private static let appearanceKey = prefix + "appearance"
  private static let layoutKey = prefix + "layout"
  private static let transparencyKey = prefix + "transparency"
  private static let widthKey = prefix + "width"
  private static let heightKey = prefix + "height"
  private static let usesSeparateDraggingSizeKey = prefix + "usesSeparateDraggingSize"
  private static let draggingWidthKey = prefix + "draggingWidth"
  private static let draggingHeightKey = prefix + "draggingHeight"
  /// The upload zone's look, which the compress zone starts from.
  private static let uploadAppearanceKey = "pinax.dropZone.appearance"
  private static let uploadLayoutKey = "pinax.dropZone.layout"
  private static let uploadWidthKey = "pinax.dropZone.width"
  private static let uploadHeightKey = "pinax.dropZone.height"

  public static let thresholdRange = 2...500
  public static let defaultThreshold = 30
  public static let retentionChoices = LocalCompressDefaults.retentionChoices
  public static let defaultRetentionDays = LocalCompressDefaults.defaultRetentionDays
  /// The formats Keep format still turns into JPEG: camera and print
  /// formats few apps can show.
  public static let keepFormatConversions: Set<ConvertibleFormat> =
    LocalCompressDefaults.keepFormatConversions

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
    didSet { if oldValue != sameFormat { defaults.set(sameFormat.rawValue, forKey: Keys.sameFormat) } }
  }

  @Published public var sameFormatFolder: URL? {
    didSet { defaults.set(sameFormatFolder?.path, forKey: Keys.sameFormatFolder) }
  }

  @Published public var changedFormat: CompressChangedFormatChoice {
    didSet {
      if oldValue != changedFormat { defaults.set(changedFormat.rawValue, forKey: Keys.changedFormat) }
    }
  }

  @Published public var changedFormatFolder: URL? {
    didSet { defaults.set(changedFormatFolder?.path, forKey: Keys.changedFormatFolder) }
  }

  @Published public var received: CompressReceivedChoice {
    didSet { if oldValue != received { defaults.set(received.rawValue, forKey: Self.receivedKey) } }
  }

  /// The folder chosen for images from other apps.
  @Published public var receivedChosenFolder: URL? {
    didSet { defaults.set(receivedChosenFolder?.path, forKey: Self.receivedFolderKey) }
  }

  /// Where images from other apps go: Downloads, also when the folder
  /// choice has no folder.
  public var receivedFolder: URL {
    (received == .folder ? receivedChosenFolder : nil) ?? OriginalDownloader.defaultFolder
  }

  @Published public private(set) var photos: CompressPhotosChoice {
    didSet { if oldValue != photos { defaults.set(photos.rawValue, forKey: Self.photosKey) } }
  }

  /// Sets where photos from Photos go. Adding to Photos asks `library` for
  /// permission; refused, the choice goes back and the result is false.
  @discardableResult
  public func choosePhotos(_ choice: CompressPhotosChoice, library: any PhotoAdding) async -> Bool {
    photos = choice
    guard choice == .addToPhotos, await !library.requestAccess() else { return true }
    photos = .sameFolder
    return false
  }

  @Published public var quality: CompressionQuality {
    didSet { if oldValue != quality { LocalCompressDefaults.save(quality, to: defaults) } }
  }

  @Published public var scaleMode: CompressionScaleMode {
    didSet {
      if oldValue != scaleMode {
        defaults.set(scaleMode.rawValue, forKey: CompressionScaleMode.storageKey)
      }
    }
  }

  /// nil = no limit.
  @Published public var longestEdge: Int? {
    didSet {
      let clamped = Self.clampedEdge(longestEdge)
      if clamped != longestEdge {
        longestEdge = clamped
        return
      }
      if oldValue != longestEdge { defaults.set(longestEdge ?? 0, forKey: Keys.longestEdge) }
    }
  }

  @Published public var convertTo: BatchCompressParameters.ConvertTo {
    didSet { if oldValue != convertTo { defaults.set(convertTo.rawValue, forKey: Keys.convertTo) } }
  }

  /// Adaptive (PNG ↔ JPEG): an opaque PNG becomes whichever is smaller.
  /// Only with Keep format.
  @Published public var adaptive: Bool {
    didSet { if oldValue != adaptive { defaults.set(adaptive, forKey: Keys.adaptive) } }
  }

  @Published public var keepsLarger: Bool {
    didSet { if oldValue != keepsLarger { defaults.set(keepsLarger, forKey: Keys.keepsLarger) } }
  }

  /// 1 keeps the size; 0.5 halves the sides.
  /// The stored `transparentImages`, for work off the main actor.
  var transparencyReader: @Sendable () -> TransparentImageHandling? {
    // `UserDefaults` is safe to read from any thread.
    nonisolated(unsafe) let defaults = defaults
    return { TransparentImageHandling.stored(in: defaults) }
  }

  /// What every copy the app makes does with transparent images.
  @Published public var transparentImages: TransparentImageHandling {
    didSet {
      if oldValue != transparentImages {
        defaults.set(transparentImages.rawValue, forKey: TransparentImageHandling.defaultsKey)
      }
    }
  }

  @Published public var downscale: Double {
    didSet { if oldValue != downscale { defaults.set(downscale, forKey: Keys.downscale) } }
  }

  /// The formats that become JPEG with Keep format: the fixed ones, and
  /// PNG with Adaptive.
  public var convertsToJPEG: Set<ConvertibleFormat> {
    adaptive ? Self.keepFormatConversions.union([.png]) : Self.keepFormatConversions
  }

  /// Off by default (matching `LocalCompressDefaults`).
  @Published public var keepsMetadata: Bool {
    didSet { if oldValue != keepsMetadata { defaults.set(keepsMetadata, forKey: Keys.keepsMetadata) } }
  }

  @Published public var retentionDays: Int {
    didSet { if oldValue != retentionDays { defaults.set(retentionDays, forKey: Keys.retentionDays) } }
  }

  /// How long a compress run's record stays after its originals are deleted.
  @Published public var historyRetention: LocalHistoryRetention {
    didSet {
      if oldValue != historyRetention {
        defaults.set(historyRetention.rawValue, forKey: Keys.historyRetention)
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

  /// Settings ▸ Drop Zone ▸ Look ▸ Transparency, on its 5 % steps.
  @Published public var transparency: Int {
    didSet {
      let clamped = DropZoneTransparency.clamped(transparency)
      if clamped != transparency { transparency = clamped }
      guard oldValue != clamped else { return }
      defaults.set(clamped, forKey: Self.transparencyKey)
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

  /// Whether the compress zone uses a separate compact size when empty or
  /// starting a drag. Off by default.
  @Published public var usesSeparateDraggingSize: Bool {
    didSet {
      guard oldValue != usesSeparateDraggingSize else { return }
      defaults.set(usesSeparateDraggingSize, forKey: Self.usesSeparateDraggingSizeKey)
      lookChanged.send()
      placementChanged.send()
    }
  }

  /// The compress zone's compact size when empty or starting a drag, always
  /// inside `DropZoneDraggingSize`'s ranges.
  @Published public private(set) var draggingSize: CGSize {
    didSet {
      guard oldValue != draggingSize else { return }
      defaults.set(Double(draggingSize.width), forKey: Self.draggingWidthKey)
      defaults.set(Double(draggingSize.height), forKey: Self.draggingHeightKey)
      lookChanged.send()
      placementChanged.send()
    }
  }

  public func setDraggingSize(_ size: CGSize) {
    let clamped = DropZoneDraggingSize.clamped(size)
    if clamped != self.draggingSize { self.draggingSize = clamped }
  }

  public func resetDraggingSize() {
    setDraggingSize(DropZoneDraggingSize.defaultSize)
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
    _received = Published(
      wrappedValue: CompressReceivedChoice(
        rawValue: defaults.string(forKey: Self.receivedKey) ?? "") ?? .downloads)
    _receivedChosenFolder = Published(
      wrappedValue: defaults.string(forKey: Self.receivedFolderKey).flatMap {
        $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
      })
    _photos = Published(
      wrappedValue: CompressPhotosChoice(rawValue: defaults.string(forKey: Self.photosKey) ?? "")
        ?? .sameFolder)
    let snapshot = LocalCompressDefaults.load(from: defaults)
    _sameFormat = Published(wrappedValue: snapshot.sameFormat)
    _sameFormatFolder = Published(wrappedValue: snapshot.sameFormatFolder)
    _changedFormat = Published(wrappedValue: snapshot.changedFormat)
    _changedFormatFolder = Published(wrappedValue: snapshot.changedFormatFolder)
    _quality = Published(wrappedValue: snapshot.quality)
    _scaleMode = Published(
      wrappedValue: CompressionScaleMode(
        rawValue: defaults.string(forKey: CompressionScaleMode.storageKey) ?? "") ?? .quality)
    _longestEdge = Published(wrappedValue: snapshot.longestEdge)
    _convertTo = Published(wrappedValue: snapshot.convertTo)
    _adaptive = Published(wrappedValue: snapshot.adaptive)
    _keepsLarger = Published(wrappedValue: snapshot.keepsLarger)
    _downscale = Published(wrappedValue: snapshot.downscale)
    _transparentImages = Published(wrappedValue: TransparentImageHandling.stored(in: defaults))
    _keepsMetadata = Published(wrappedValue: snapshot.keepsMetadata)
    _retentionDays = Published(wrappedValue: snapshot.retentionDays)
    _historyRetention = Published(wrappedValue: snapshot.historyRetention)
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
    _transparency = Published(
      wrappedValue: DropZoneTransparency.clamped(
        defaults.object(forKey: Self.transparencyKey) as? Int
          ?? DropZoneTransparency.standard))
    _size = Published(
      wrappedValue: DropZoneSize.clamped(
        CGSize(
          width: number(
            Self.widthKey, else: Self.uploadWidthKey, default: DropZoneSize.defaultSize.width),
          height: number(
            Self.heightKey, else: Self.uploadHeightKey, default: DropZoneSize.defaultSize.height))))
    _usesSeparateDraggingSize = Published(
      wrappedValue: defaults.object(forKey: Self.usesSeparateDraggingSizeKey) as? Bool ?? false)
    _draggingSize = Published(
      wrappedValue: DropZoneDraggingSize.clamped(
        CGSize(
          width: defaults.object(forKey: Self.draggingWidthKey) as? Double
            ?? DropZoneDraggingSize.defaultSize.width,
          height: defaults.object(forKey: Self.draggingHeightKey) as? Double
            ?? DropZoneDraggingSize.defaultSize.height)))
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
    LocalCompressDefaults.placement(
      sameFormat: sameFormat,
      sameFormatFolder: sameFormatFolder,
      changedFormat: changedFormat,
      changedFormatFolder: changedFormatFolder)
  }

  /// Everything a drop on the zone, the batch window and the menu bar's
  /// Compress Images… start from.
  public var settings: LocalCompressSettings {
    var settings = LocalCompressDefaults.settings(
      quality: quality,
      longestEdge: longestEdge,
      convertTo: convertTo,
      adaptive: adaptive,
      keepsMetadata: keepsMetadata,
      keepsLarger: keepsLarger,
      downscale: downscale,
      placement: placement)
    settings.options.transparency = transparentImages
    return settings
  }

  /// Days as the menu names them: `7 days`, `1 day`.
  nonisolated public static func retentionLabel(_ days: Int) -> String {
    LocalCompressDefaults.retentionLabel(days)
  }

  /// Longest edge as typed: nothing, zero or less is no limit.
  nonisolated public static func clampedEdge(_ edge: Int?) -> Int? {
    LocalCompressDefaults.clampedEdge(edge)
  }
}
