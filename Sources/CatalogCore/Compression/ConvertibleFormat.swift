import Foundation

/// A source format that an upload can be converted from. The case order is
/// the order the formats are listed in, and written in fingerprints.
public enum ConvertibleFormat: String, CaseIterable, Codable, Hashable, Sendable {
  case heic, webp, avif, jxl, bmp, tiff, png

  /// What a project converts until it says otherwise. WebP and AVIF are
  /// left out: browsers show them and they are small already.
  public static let defaults: Set<ConvertibleFormat> = [.heic, .jxl, .bmp, .tiff, .png]

  /// HEIF counts as HEIC. Nil for JPEG, GIF, SVG and anything else.
  public init?(mime: String) {
    switch mime {
    case "image/heic", "image/heif": self = .heic
    case "image/webp": self = .webp
    case "image/avif": self = .avif
    case "image/jxl": self = .jxl
    case "image/bmp": self = .bmp
    case "image/tiff": self = .tiff
    case "image/png": self = .png
    default: return nil
    }
  }

  public var displayName: String {
    switch self {
    case .heic: return "HEIC"
    case .webp: return "WebP"
    case .avif: return "AVIF"
    case .jxl: return "JPEG XL"
    case .bmp: return "BMP"
    case .tiff: return "TIFF"
    case .png: return "PNG"
    }
  }

  /// The set's members in listing order.
  public static func ordered(_ formats: Set<ConvertibleFormat>) -> [ConvertibleFormat] {
    allCases.filter(formats.contains)
  }
}
