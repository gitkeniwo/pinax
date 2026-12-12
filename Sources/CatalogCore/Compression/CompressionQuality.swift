import Foundation

/// The JPEG quality of a compressed copy, as a whole number from 40 to 100:
/// higher is sharper and larger. It is libjpeg's scale, handed to mozjpeg's
/// `cjpeg -quality`. ImageIO's scale is not the same: at equal image quality
/// its number is about 30 higher, so the built-in fallback encoder receives
/// `imageIOQuality`.
///
/// Earlier versions stored one of three names; `high`, `medium` and `small`
/// still read as 85, 75 and 60 wherever a quality is read.
public struct CompressionQuality: Hashable, Comparable, Sendable, Codable,
  ExpressibleByIntegerLiteral, CustomStringConvertible
{
  public static let range = 40...100
  /// Where the three named steps of earlier versions sit.
  public static let ticks = [60, 75, 85]
  public static let `default` = CompressionQuality(85)

  /// The names earlier versions stored, with the percentage each reads as.
  static let legacyNames: [String: Int] = ["high": 85, "medium": 75, "small": 60]

  public let percent: Int

  /// `percent` pulled into `range`.
  public init(_ percent: Int) {
    self.percent = min(max(percent, Self.range.lowerBound), Self.range.upperBound)
  }

  public init(integerLiteral value: Int) {
    self.init(value)
  }

  /// A whole percentage inside `range`, or nil.
  public init?(exactly percent: Int) {
    guard Self.range.contains(percent) else { return nil }
    self.percent = percent
  }

  /// `85`, or one of the old names `high`, `medium`, `small` (any case).
  public init?(parsing text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
    if let legacy = Self.legacyNames[trimmed] {
      self.init(legacy)
    } else if let number = Int(trimmed) {
      self.init(exactly: number)
    } else {
      return nil
    }
  }

  /// A stored value: a whole number inside `range`, or an old name.
  init?(json value: Any?) {
    switch value {
    case let number as NSNumber where !CFNumberIsFloatType(number):
      self.init(exactly: number.intValue)
    case let text as String:
      self.init(parsing: text)
    default:
      return nil
    }
  }

  /// The percentage over 100, as ImageIO's own quality. What the built-in
  /// encoder used before the scale was libjpeg's.
  public var jpegQuality: Double { Double(percent) / 100 }

  /// The ImageIO quality that matches this one on libjpeg's scale:
  /// 30 lower, from 0.10 at 40 to 0.70 at 100. Measured: mozjpeg at 85 and
  /// ImageIO at 0.55 give about the same PSNR and DSSIM, as do 75 and 0.45.
  public var imageIOQuality: Double { Double(max(percent - 30, 10)) / 100 }

  /// `85%`.
  public var description: String { "\(percent)%" }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.percent < rhs.percent }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let number = try? container.decode(Int.self) {
      guard let value = Self(exactly: number) else {
        throw DecodingError.dataCorruptedError(
          in: container, debugDescription: "Quality \(number) is outside 40–100.")
      }
      self = value
    } else {
      let text = try container.decode(String.self)
      guard let value = Self(parsing: text) else {
        throw DecodingError.dataCorruptedError(
          in: container, debugDescription: "Unknown quality \(text).")
      }
      self = value
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(percent)
  }
}
