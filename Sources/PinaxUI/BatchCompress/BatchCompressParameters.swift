import CatalogCore
import Foundation

/// The batch window's settings form: Save to, Size and Images. Turned into
/// the engine's `LocalCompressSettings` for a run.
public struct BatchCompressParameters: Hashable, Sendable {
  /// Convert to: no WebP or JPEG XL here.
  public enum ConvertTo: String, CaseIterable, Hashable, Sendable {
    case keepFormat
    case jpeg
    case png

    var title: String {
      switch self {
      case .keepFormat: return "Keep format"
      case .jpeg: return "JPEG"
      case .png: return "PNG"
      }
    }
  }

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
  public var longestEdge: Int?
  /// The formats that become JPEG with Keep format; carried over from the
  /// settings, not shown here.
  public var convertsToJPEG: Set<ConvertibleFormat>

  public static let downscaleChoices: [Double] = [1, 0.75, 0.5, 0.25]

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
    }
    var formats = settings.options.convertsToJPEG
    adaptive = settings.output != .keepFormat && formats.contains(.png)
    formats.remove(.png)
    convertsToJPEG = settings.output == .keepFormat ? [] : formats
    keepsMetadata = !settings.options.removesMetadata
    keepsLarger = settings.keepsLarger
    downscale = settings.downscale ?? 1
    longestEdge = settings.options.longestEdge
  }

  /// What the engine is asked for.
  public var settings: LocalCompressSettings {
    var formats = convertsToJPEG
    if adaptive { formats.insert(.png) }
    let options = CompressionOptions(
      longestEdge: longestEdge, quality: quality, removesMetadata: !keepsMetadata,
      convertsToJPEG: formats)
    let output: LocalOutputFormat
    switch convertTo {
    case .keepFormat: output = formats.isEmpty ? .keepFormat : .automatic
    case .jpeg: output = .jpeg
    case .png: output = .png
    }
    let same: SameFormatPlacement
    switch sameFormat {
    case .replace: same = .replace
    case .besideOriginal: same = .suffix(SameFormatPlacement.defaultSuffix)
    case .folder(let url): same = .folder(url)
    }
    let changed: ChangedFormatPlacement
    switch changedFormat {
    case .besideOriginal: changed = .nextTo
    case .replace: changed = .replace
    case .folder(let url): changed = .folder(url)
    }
    return LocalCompressSettings(
      options: options, output: output, keepsLarger: keepsLarger,
      placement: LocalPlacement(sameFormat: same, changedFormat: changed),
      downscale: downscale < 1 ? downscale : nil)
  }

  // MARK: Describing a change

  static func downscaleTitle(_ value: Double) -> String { String(format: "%.2f×", value) }

  static func edgeTitle(_ value: Int?) -> String { value.map { "\($0) px" } ?? "No limit" }

  static func onOff(_ value: Bool) -> String { value ? "on" : "off" }

  static func sameFormatTitle(_ value: SameFormat) -> String {
    switch value {
    case .replace: return "Replace original"
    case .besideOriginal: return "Save beside original"
    case .folder(let url): return url.lastPathComponent
    }
  }

  /// The inspector's pop-up: `Replace`, `Beside original`, a folder.
  static func sameFormatShortTitle(_ value: SameFormat) -> String {
    switch value {
    case .replace: return "Replace"
    case .besideOriginal: return "Beside original"
    case .folder(let url): return url.lastPathComponent
    }
  }

  static func changedFormatShortTitle(_ value: ChangedFormat) -> String {
    switch value {
    case .besideOriginal: return "Beside original"
    case .replace: return "Replace"
    case .folder(let url): return url.lastPathComponent
    }
  }

  static func changedFormatTitle(_ value: ChangedFormat) -> String {
    switch value {
    case .besideOriginal: return "Save beside original"
    case .replace: return "Replace original"
    case .folder(let url): return url.lastPathComponent
    }
  }

  /// `Quality 85 → 75`, one for each setting that differs from `old`.
  public func changes(from old: BatchCompressParameters) -> [String] {
    var parts: [String] = []
    if quality != old.quality { parts.append("Quality \(old.quality.percent) → \(quality.percent)") }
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
