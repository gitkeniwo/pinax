import Foundation

/// Which encoders `ImageCompressor` writes with.
public enum CompressionEncoders: String, Hashable, Codable, Sendable {
  /// mozjpeg's `cjpeg` for JPEG and `oxipng` after PNG quantization, when
  /// they can be found (see `ExternalTool`); ImageIO otherwise, or when one
  /// fails. The quality means the same with either.
  case automatic
  /// ImageIO only, with the quality handed to it unchanged, as earlier
  /// versions did. For tests that need the same bytes on every machine.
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
  /// becomes JPEG, or PNG when it has transparent pixels; a source in a
  /// format left out is uploaded as it is. PNG is different: leaving it out
  /// still shrinks a PNG, but keeps it a PNG.
  public var convertsToJPEG: Set<ConvertibleFormat>
  /// Which encoders write the copy. Not stored and not part of the
  /// fingerprint: a copy made by either is an equivalent copy.
  public var encoders: CompressionEncoders

  public init(
    longestEdge: Int? = 2048,
    quality: CompressionQuality = .default,
    removesMetadata: Bool = true,
    convertsToJPEG: Set<ConvertibleFormat> = ConvertibleFormat.defaults,
    encoders: CompressionEncoders = .automatic
  ) {
    self.longestEdge = longestEdge
    self.quality = quality
    self.removesMetadata = removesMetadata
    self.convertsToJPEG = convertsToJPEG
    self.encoders = encoders
  }

  private enum CodingKeys: String, CodingKey {
    case longestEdge, quality, removesMetadata, convertsToJPEG
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    longestEdge = try values.decodeIfPresent(Int.self, forKey: .longestEdge)
    quality = try values.decode(CompressionQuality.self, forKey: .quality)
    removesMetadata = try values.decode(Bool.self, forKey: .removesMetadata)
    convertsToJPEG =
      try values.decodeIfPresent(Set<ConvertibleFormat>.self, forKey: .convertsToJPEG)
      ?? ConvertibleFormat.defaults
    encoders = .automatic
  }

  public static let `default` = CompressionOptions()

  /// A short, stable string naming these options, such as
  /// `e2048-q85-m1-cheic.jxl.bmp.tiff.png`.
  /// Two uploads of the same source with the same fingerprint produce an
  /// equivalent copy, so the second can reuse the first.
  public var fingerprint: String {
    let edge = longestEdge.map { String($0) } ?? "none"
    return "e\(edge)-q\(quality.percent)-m\(removesMetadata ? 1 : 0)-"
      + Self.convertPart(convertsToJPEG)
  }

  private static func convertPart(_ formats: Set<ConvertibleFormat>) -> String {
    let names = ConvertibleFormat.ordered(formats).map(\.rawValue)
    return "c" + (names.isEmpty ? "none" : names.joined(separator: "."))
  }

  /// The formats a fingerprint was made with; the defaults for one written
  /// before it recorded them.
  static func convertedFormats(inFingerprint fingerprint: String) -> Set<ConvertibleFormat> {
    guard let part = fingerprint.split(separator: "-").first(where: { $0.hasPrefix("c") })
    else { return ConvertibleFormat.defaults }
    return Set(
      part.dropFirst().split(separator: ".").compactMap { ConvertibleFormat(rawValue: String($0)) })
  }

  /// `fingerprint` as it would be written today. Earlier versions named
  /// the quality (`e2048-qhigh-m1`); those names become their percentage,
  /// so a copy made at the old high step matches one asked for at 85. They
  /// also had no list of converted formats, which means the defaults.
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
