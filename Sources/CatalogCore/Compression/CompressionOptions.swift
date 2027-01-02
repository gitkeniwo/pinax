import Foundation

/// Which output container `ImageCompressor` produces for compressed uploads.
public enum CompressionOutputFormat: String, CaseIterable, Codable, Hashable, Sendable {
  /// Automatic format selection: JPEG (or quantized PNG when transparent/smaller).
  case automatic
  /// Convert supported images to WebP via `cwebp`.
  case webp
}

/// Which encoders `ImageCompressor` writes with.
public enum CompressionEncoders: String, Hashable, Codable, Sendable {
  /// External CLI encoders (`jpegoptim`, `cjpeg`, `pngquant`, `oxipng`,
  /// `cwebp`) when they can be found (see `ExternalTool`); ImageIO and the
  /// built-in PNG quantizer otherwise, or when one fails.
  case automatic
  /// Built-in ImageIO and PNG quantizer only, for tests that need the same
  /// bytes on every machine.
  case builtIn
}

/// How an upload copy is recompressed.
public struct CompressionOptions: Hashable, Codable, Sendable {
  /// The longest edge of the output in pixels, or `nil` to keep the size.
  /// Images are only ever made smaller, never larger.
  public var longestEdge: Int?
  public var quality: CompressionQuality
  /// When on, the output keeps only its color profile. When off, the EXIF,
  /// TIFF, IPTC and GPS fields of the source are copied to the output.
  public var removesMetadata: Bool
  /// The source formats that are converted. A source in one of these
  /// becomes JPEG (or WebP when `outputFormat == .webp`), or PNG when it has
  /// transparent pixels in automatic mode; a source in a format left out is
  /// uploaded as it is. PNG and WebP are different: leaving them out still
  /// shrinks them, keeping their own format.
  public var convertsToJPEG: Set<ConvertibleFormat>
  /// Preferred output format for converted/compressed uploads.
  public var outputFormat: CompressionOutputFormat
  /// The app's setting for images with transparent pixels; nil keeps them
  /// transparent. Not part of the fingerprint, which it would change for
  /// opaque images too: a stored copy records it beside the fingerprint.
  public var transparency: TransparentImageHandling?
  /// Which encoders write the copy. Not stored and not part of the
  /// fingerprint: a copy made by either is an equivalent copy.
  public var encoders: CompressionEncoders

  public init(
    longestEdge: Int? = 2048,
    quality: CompressionQuality = .default,
    removesMetadata: Bool = true,
    convertsToJPEG: Set<ConvertibleFormat> = ConvertibleFormat.defaults,
    outputFormat: CompressionOutputFormat = .automatic,
    encoders: CompressionEncoders = .automatic,
    transparency: TransparentImageHandling? = nil
  ) {
    self.longestEdge = longestEdge
    self.quality = quality
    self.removesMetadata = removesMetadata
    self.convertsToJPEG = convertsToJPEG
    self.outputFormat = outputFormat
    self.encoders = encoders
    self.transparency = transparency
  }

  private enum CodingKeys: String, CodingKey {
    case longestEdge, quality, removesMetadata, convertsToJPEG, outputFormat, transparency
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    longestEdge = try values.decodeIfPresent(Int.self, forKey: .longestEdge)
    quality = try values.decode(CompressionQuality.self, forKey: .quality)
    removesMetadata = try values.decode(Bool.self, forKey: .removesMetadata)
    convertsToJPEG =
      try values.decodeIfPresent(Set<ConvertibleFormat>.self, forKey: .convertsToJPEG)
      ?? ConvertibleFormat.defaults
    outputFormat =
      try values.decodeIfPresent(CompressionOutputFormat.self, forKey: .outputFormat)
      ?? .automatic
    transparency = try values.decodeIfPresent(
      TransparentImageHandling.self, forKey: .transparency)
    encoders = .automatic
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(longestEdge, forKey: .longestEdge)
    try container.encode(quality, forKey: .quality)
    try container.encode(removesMetadata, forKey: .removesMetadata)
    try container.encode(convertsToJPEG, forKey: .convertsToJPEG)
    if outputFormat != .automatic {
      try container.encode(outputFormat, forKey: .outputFormat)
    }
    try container.encodeIfPresent(transparency, forKey: .transparency)
  }

  public static let `default` = CompressionOptions()

  /// A short, stable string naming these options, such as
  /// `v2-e2048-s30-m1-cheic.jxl.bmp.tiff.png` (with `-owebp` when
  /// `outputFormat == .webp`). Two uploads of the same source with the same
  /// fingerprint produce an equivalent copy, so the second can reuse the first.
  public var fingerprint: String {
    let edge = longestEdge.map { String($0) } ?? "none"
    let base =
      "v2-e\(edge)-s\(quality.percent)-m\(removesMetadata ? 1 : 0)-"
      + Self.convertPart(convertsToJPEG)
    return outputFormat == .webp ? "\(base)-owebp" : base
  }

  private static func convertPart(_ formats: Set<ConvertibleFormat>) -> String {
    let names = ConvertibleFormat.ordered(formats).map(\.rawValue)
    return "c" + (names.isEmpty ? "none" : names.joined(separator: "."))
  }

  /// The formats a fingerprint was made with; the defaults for one written
  /// before it recorded them.
  static func convertedFormats(inFingerprint fingerprint: String) -> Set<ConvertibleFormat> {
    guard
      let part = fingerprint.split(separator: "-").last(where: { part in
        guard part.hasPrefix("c") else { return false }
        let rest = part.dropFirst()
        return rest == "none"
          || (!rest.isEmpty
            && rest.split(separator: ".").allSatisfy {
              ConvertibleFormat(rawValue: String($0)) != nil
            })
      })
    else { return ConvertibleFormat.defaults }
    return Set(
      part.dropFirst().split(separator: ".").compactMap { ConvertibleFormat(rawValue: String($0)) })
  }

  /// `fingerprint` as it would be written today for matching against stored
  /// v1 or v2 records. Legacy v1 fingerprints remain distinct from `v2-...`
  /// fingerprints because the compression scale and encoder curves changed.
  public static func normalizedFingerprint(_ fingerprint: String) -> String {
    var parts = fingerprint.split(separator: "-", omittingEmptySubsequences: false)
      .map { part -> String in
        guard part.hasPrefix("q"),
          let percent = CompressionQuality.legacyNames[String(part.dropFirst())]
        else { return String(part) }
        return "q\(percent)"
      }
    if parts.count == 3 { parts.append(convertPart(ConvertibleFormat.defaults)) }
    return parts.joined(separator: "-")
  }
}
