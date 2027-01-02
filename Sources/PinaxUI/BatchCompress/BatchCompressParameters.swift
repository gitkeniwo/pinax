import CatalogCore
import Foundation

/// The batch window's settings form: Save to, Size and Images. Turned into
/// the engine's `LocalCompressSettings` for a run.
public struct BatchCompressParameters: Hashable, Sendable {
  /// Convert to: Keep format, JPEG, PNG, or WebP.
  public typealias ConvertTo = LocalCompressConvertTo

  /// When the format stays.
  public enum SameFormat: Hashable, Sendable {
    case replace
    case besideOriginal
    case folder(URL)
  }

  /// When the format changes.
  public enum ChangedFormat: Hashable, Sendable {
    case besideOriginal
    case replace
    case folder(URL)
  }

  public var sameFormat: SameFormat
  public var changedFormat: ChangedFormat
  public var quality: CompressionQuality
  public var convertTo: ConvertTo
  /// Adaptive (PNG ↔ JPEG): an opaque PNG becomes whichever is smaller.
  /// Only with Keep format.
  public var adaptive: Bool
  public var keepsMetadata: Bool
  public var keepsLarger: Bool
  public var downscale: Double
  /// The app's setting for transparent images, carried through.
  public var transparency: TransparentImageHandling?
  public var longestEdge: Int?
  /// The formats that become JPEG with Keep format; carried over from the
  /// settings, not shown here.
  public var convertsToJPEG: Set<ConvertibleFormat>

  public static let downscaleChoices: [Double] = LocalCompressDefaults.downscaleChoices

  public init(_ settings: LocalCompressSettings = .default) {
    switch settings.placement.sameFormat {
    case .replace: sameFormat = .replace
    case .suffix: sameFormat = .besideOriginal
    case .folder(let url): sameFormat = .folder(url)
    }
    switch settings.placement.changedFormat {
    case .nextTo: changedFormat = .besideOriginal
    case .replace: changedFormat = .replace
    case .folder(let url): changedFormat = .folder(url)
    }
    quality = settings.options.quality
    switch settings.output {
    case .automatic, .keepFormat: convertTo = .keepFormat
    case .jpeg: convertTo = .jpeg
    case .png: convertTo = .png
    case .webp: convertTo = .webp
    }
    var formats = settings.options.convertsToJPEG
    adaptive = settings.output != .keepFormat && formats.contains(.png)
    formats.remove(.png)
    convertsToJPEG = settings.output == .keepFormat ? [] : formats
    keepsMetadata = !settings.options.removesMetadata
    keepsLarger = settings.keepsLarger
    downscale = settings.downscale ?? 1
    transparency = settings.options.transparency
    longestEdge = settings.options.longestEdge
  }

  /// What the engine is asked for.
  public var settings: LocalCompressSettings {
    let same: SameFormatPlacement =
      switch sameFormat {
      case .replace: .replace
      case .besideOriginal: .suffix(SameFormatPlacement.defaultSuffix)
      case .folder(let url): .folder(url)
      }
    let changed: ChangedFormatPlacement =
      switch changedFormat {
      case .besideOriginal: .nextTo
      case .replace: .replace
      case .folder(let url): .folder(url)
      }
    var settings = LocalCompressDefaults.settings(
      quality: quality,
      longestEdge: longestEdge,
      convertTo: convertTo,
      adaptive: adaptive,
      keepsMetadata: keepsMetadata,
      keepsLarger: keepsLarger,
      downscale: downscale,
      convertsToJPEG: convertsToJPEG,
      placement: LocalPlacement(sameFormat: same, changedFormat: changed))
    settings.options.transparency = transparency
    return settings
  }

  // MARK: Describing a change

  static func downscaleTitle(_ value: Double) -> String { String(format: "%.2f×", value) }

  static func edgeTitle(_ value: Int?) -> String { value.map { "\($0) px" } ?? "No limit" }

  static func onOff(_ value: Bool) -> String { value ? "on" : "off" }

  static func sameFormatTitle(_ value: SameFormat) -> String {
    switch value {
    case .replace: return "Replace original"
    case .besideOriginal: return "Save next to original"
    case .folder(let url): return url.lastPathComponent
    }
  }

  /// The inspector's pop-up: `Replace`, `Next to original`, a folder.
  static func sameFormatShortTitle(_ value: SameFormat) -> String {
    switch value {
    case .replace: return "Replace"
    case .besideOriginal: return "Next to original"
    case .folder(let url): return url.lastPathComponent
    }
  }

  static func changedFormatShortTitle(_ value: ChangedFormat) -> String {
    switch value {
    case .besideOriginal: return "Next to original"
    case .replace: return "Replace"
    case .folder(let url): return url.lastPathComponent
    }
  }

  static func changedFormatTitle(_ value: ChangedFormat) -> String {
    switch value {
    case .besideOriginal: return "Save next to original"
    case .replace: return "Replace original"
    case .folder(let url): return url.lastPathComponent
    }
  }

  /// `Compression 30 → 64`, one for each setting that differs from `old`.
  public func changes(from old: BatchCompressParameters) -> [String] {
    var parts: [String] = []
    if quality != old.quality { parts.append("Compression \(old.quality.percent) → \(quality.percent)") }
    if convertTo != old.convertTo {
      parts.append("Convert to \(old.convertTo.title) → \(convertTo.title)")
    }
    if adaptive != old.adaptive { parts.append("Adaptive \(Self.onOff(adaptive))") }
    if keepsMetadata != old.keepsMetadata { parts.append("Keep metadata \(Self.onOff(keepsMetadata))") }
    if keepsLarger != old.keepsLarger { parts.append("Keep if larger \(Self.onOff(keepsLarger))") }
    if downscale != old.downscale {
      parts.append(
        "Downscale \(Self.downscaleTitle(old.downscale)) → \(Self.downscaleTitle(downscale))")
    }
    if longestEdge != old.longestEdge {
      parts.append(
        "Longest edge \(Self.edgeTitle(old.longestEdge)) → \(Self.edgeTitle(longestEdge))")
    }
    if sameFormat != old.sameFormat || changedFormat != old.changedFormat {
      parts.append("Save to")
    }
    return parts
  }
}

extension BatchCompressParameters.ConvertTo {
  var title: String {
    switch self {
    case .keepFormat: return "Keep format"
    case .jpeg: return "JPEG"
    case .png: return "PNG"
    case .webp: return "WebP"
    }
  }
}
