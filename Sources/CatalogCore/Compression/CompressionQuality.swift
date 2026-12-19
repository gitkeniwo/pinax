import Foundation

/// The compression strength for a compressed copy, as a whole number from 5 to 100:
/// higher means stronger compression and smaller files (5 = least compression /
/// highest quality, 30 = Normal, 64 = Aggressive, 100 = maximum compression).
///
/// Format-specific encoder parameters (`jpegMaxQuality`, `pngQuantQuality`,
/// `webpQuality`, etc.) are derived from this strength curve.
///
/// Earlier versions stored one of the legacy names (`high`, `medium`, `small`) or
/// a 40–100 quality value; `normal` / `high` read as 30, `medium` as 43, `small`
/// as 62, and `aggressive` as 64.
public struct CompressionQuality: Hashable, Comparable, Sendable, Codable,
  ExpressibleByIntegerLiteral, CustomStringConvertible
{
  public static let range = 5...100
  /// The Normal (30) and Aggressive (64) presets.
  public static let ticks = [30, 64]
  public static let `default` = CompressionQuality(30)

  /// Named presets, with the compression strength each reads as.
  static let legacyNames: [String: Int] = [
    "high": 30,
    "medium": 43,
    "small": 62,
    "normal": 30,
    "aggressive": 64,
  ]

  public let percent: Int

  /// `percent` pulled into `range`.
  public init(_ percent: Int) {
    self.percent = Self.clamp(percent, Self.range.lowerBound, Self.range.upperBound)
  }

  public init(integerLiteral value: Int) {
    self.init(value)
  }

  /// A whole percentage inside `range`, or nil.
  public init?(exactly percent: Int) {
    guard Self.range.contains(percent) else { return nil }
    self.percent = percent
  }

  /// `30`, or one of the named presets (`normal`, `aggressive`, `high`, `medium`, `small`, any case).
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

  /// A stored value: a whole number inside `range`, or a named preset.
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

  /// Converts a legacy 40–100 JPEG quality value (where 95 is near-lossless,
  /// 85 is high, 75 is medium, 60 is small, and 40 is minimum) to the
  /// corresponding 5–100 compression strength.
  public static func fromLegacyQuality(_ legacyQuality: Int) -> CompressionQuality {
    let strength: Int
    if legacyQuality >= 85 {
      strength = 30 - Int((Double(legacyQuality - 85) * 2.5).rounded())
    } else if legacyQuality >= 60 {
      strength = 30 + Int((Double(85 - legacyQuality) * (70.0 / 55.0)).rounded())
    } else {
      strength = 62 + Int((Double(60 - legacyQuality) * 0.8).rounded())
    }
    return CompressionQuality(strength)
  }

  /// Maximum JPEG quality ceiling for `jpegoptim --max` and `cjpeg -quality`.
  /// Strength 30 maps to 85 (Normal); above 70 the curve steepens from 54 down
  /// to 18 at 100.
  public var jpegMaxQuality: Int {
    percent <= 70
      ? Self.clamp(Int((85.0 - Double(percent - 30) * (55.0 / 70.0)).rounded()), 25, 95)
      : Self.clamp(Int((54.0 - Double(percent - 70) * (36.0 / 30.0)).rounded()), 18, 95)
  }

  /// Upper quality bound for `pngquant --quality` (`0-MAX`). Strength 30 maps
  /// to 100, ramping down to 25 at strength 100.
  public var pngQuantMaxQuality: Int {
    Self.clamp(Int((100.0 - Double(percent - 30) * (75.0 / 70.0)).rounded()), 25, 100)
  }

  /// `pngquant --quality` argument (`"0-MAX"`).
  public var pngQuantQuality: String {
    "0-\(pngQuantMaxQuality)"
  }

  /// `pngquant --speed` (1 = slowest/best compression, 4 = default speed at
  /// lower compression strengths).
  public var pngQuantSpeed: Int {
    switch percent {
    case ..<40: return 4
    case 40..<60: return 3
    case 60..<85: return 2
    default: return 1
    }
  }

  /// Optional palette size limit (`ncolors`) for `pngquant` at high
  /// compression strengths (`>= 80`), ramping from 224 down to 64.
  public var pngQuantColors: Int? {
    guard percent >= 80 else { return nil }
    return Self.clamp(224 - (percent - 80) * 8, 64, 256)
  }

  /// WebP `cwebp -q` quality factor (15–90). Strength 30 maps to 60; above 70
  /// the curve steepens from 40 down to 15 at 100.
  public var webpQuality: Int {
    percent <= 70
      ? Self.clamp(Int((75.0 - Double(percent) * 0.5).rounded()), 20, 90)
      : Self.clamp(Int((40.0 - Double(percent - 70) * (25.0 / 30.0)).rounded()), 15, 90)
  }

  /// WebP `cwebp -m` compression method (4 by default, 6 at strength `>= 70`).
  public var webpMethod: Int {
    percent >= 70 ? 6 : 4
  }

  /// The libjpeg quality over 100.
  public var jpegQuality: Double { Double(jpegMaxQuality) / 100 }

  /// The ImageIO quality that matches `jpegMaxQuality` on libjpeg's scale:
  /// 30 lower, floored at 0.10.
  public var imageIOQuality: Double { Double(max(jpegMaxQuality - 30, 10)) / 100 }

  /// `30%`.
  public var description: String { "\(percent)%" }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.percent < rhs.percent }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let number = try? container.decode(Int.self) {
      guard let value = Self(exactly: number) else {
        throw DecodingError.dataCorruptedError(
          in: container, debugDescription: "Quality \(number) is outside 5–100.")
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

  private static func clamp(_ value: Int, _ lower: Int, _ upper: Int) -> Int {
    min(max(value, lower), upper)
  }
}
