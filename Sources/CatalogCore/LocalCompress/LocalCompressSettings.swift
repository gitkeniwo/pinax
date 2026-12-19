import Foundation

/// The format a local copy is written in.
public enum LocalOutputFormat: String, CaseIterable, Codable, Hashable, Sendable {
  /// What `convertsToJPEG` says: a JPEG stays JPEG, a format in the set
  /// becomes JPEG (or PNG when transparent) when that is smaller, and an opaque PNG becomes
  /// whichever of PNG and JPEG is smaller.
  case automatic
  /// A JPEG stays JPEG and a PNG stays PNG; other formats are skipped.
  case keepFormat = "keep"
  /// JPEG, unless the image has transparent pixels.
  case jpeg
  /// A quantized PNG.
  case png
  /// WebP via `cwebp`.
  case webp

  public var displayName: String {
    switch self {
    case .automatic: return "Automatic"
    case .keepFormat: return "Keep Format"
    case .jpeg: return "JPEG"
    case .png: return "PNG"
    case .webp: return "WebP"
    }
  }
}

/// Where a copy in the source's own format goes.
public enum SameFormatPlacement: Hashable, Codable, Sendable {
  /// Over the original, which is backed up first.
  case replace
  /// Beside the original, its name ending in `suffix` (`photo-min.jpg`).
  case suffix(String)
  /// Into a folder, under the original's name.
  case folder(URL)

  public static let defaultSuffix = "-min"
}

/// Where a copy in another format goes (`photo.png` → `photo.jpg`).
public enum ChangedFormatPlacement: Hashable, Codable, Sendable {
  /// Beside the original, which stays.
  case nextTo
  /// Beside the original, which is backed up and removed.
  case replace
  /// Into a folder.
  case folder(URL)
}

/// The two placement settings, one for each case.
public struct LocalPlacement: Hashable, Codable, Sendable {
  public var sameFormat: SameFormatPlacement
  public var changedFormat: ChangedFormatPlacement

  public init(
    sameFormat: SameFormatPlacement = .replace, changedFormat: ChangedFormatPlacement = .nextTo
  ) {
    self.sameFormat = sameFormat
    self.changedFormat = changedFormat
  }

  /// Same format over the original, another format beside it.
  public static let `default` = LocalPlacement()
  /// Nothing is overwritten or removed: `photo-min.jpg`, `photo.jpg`.
  public static let besideOriginals = LocalPlacement(
    sameFormat: .suffix(SameFormatPlacement.defaultSuffix), changedFormat: .nextTo)

  public static func folder(_ url: URL) -> LocalPlacement {
    LocalPlacement(sameFormat: .folder(url), changedFormat: .folder(url))
  }

  /// Every copy takes its original's place, whatever its format.
  public static let replacingOriginals = LocalPlacement(
    sameFormat: .replace, changedFormat: .replace)

  /// Whether any copy can overwrite or remove an original.
  public var mayReplaceOriginals: Bool {
    sameFormat == .replace || changedFormat == .replace
  }
}

/// How local files are compressed, kept apart from each project's upload
/// settings.
public struct LocalCompressSettings: Hashable, Codable, Sendable {
  /// The compressor's options. By default the size is kept and metadata
  /// is stripped (keeping ICC color profile and orientation).
  public var options: CompressionOptions
  public var output: LocalOutputFormat
  /// Keep a copy that saves too little, or is even larger.
  public var keepsLarger: Bool
  public var placement: LocalPlacement
  /// Scales each image by this factor (0.5 halves its sides) before
  /// `options.longestEdge` applies; nil or 1 keeps the size.
  public var downscale: Double?

  public init(
    options: CompressionOptions = LocalCompressSettings.defaultOptions,
    output: LocalOutputFormat = .automatic,
    keepsLarger: Bool = false,
    placement: LocalPlacement = .default,
    downscale: Double? = nil
  ) {
    self.options = options
    self.output = output
    self.keepsLarger = keepsLarger
    self.placement = placement
    self.downscale = downscale
  }

  /// The same settings with every copy in its original's place.
  public var replacingOriginals: LocalCompressSettings {
    var settings = self
    settings.placement = .replacingOriginals
    return settings
  }

  /// Default strength (30%), no size limit, the default conversions, metadata stripped.
  public static let defaultOptions = CompressionOptions(
    longestEdge: nil,
    quality: .default,
    removesMetadata: true,
    convertsToJPEG: ConvertibleFormat.defaults)

  public static let `default` = LocalCompressSettings()

  /// What the compressor is asked for.
  var compressorOptions: CompressionOptions { compressorOptions(sourceLongestEdge: nil) }

  /// What the compressor is asked for an image whose longest side is
  /// `sourceLongestEdge` pixels: `downscale` becomes a longest edge, the
  /// smaller of it and `options.longestEdge`.
  func compressorOptions(sourceLongestEdge: Int?) -> CompressionOptions {
    var options = self.options
    if let downscale, downscale > 0, downscale < 1, let sourceLongestEdge, sourceLongestEdge > 0 {
      let scaled = max(1, Int((Double(sourceLongestEdge) * downscale).rounded()))
      options.longestEdge = min(options.longestEdge ?? scaled, scaled)
    }
    switch output {
    case .automatic, .keepFormat: break
    case .jpeg, .png: options.convertsToJPEG = Set(ConvertibleFormat.allCases)
    case .webp:
      options.convertsToJPEG = Set(ConvertibleFormat.allCases)
      options.outputFormat = .webp
    }
    return options
  }

  var formatRules: ImageCompressor.FormatRules {
    var rules: ImageCompressor.FormatRules
    switch output {
    case .automatic:
      rules = .default
      rules.convertsOnlyWhenSmaller = true
    case .keepFormat:
      rules = .keepFormat
      rules.convertsOnlyWhenSmaller = true
    case .jpeg:
      rules = .default
      rules.prefersJPEG = true
    case .png:
      rules = .default
      rules.prefersPNG = true
    case .webp:
      rules = .default
      rules.prefersWebP = true
    }
    rules.keepsAnySize = keepsLarger
    rules.requiresMinimumSavings = false
    return rules
  }
}
