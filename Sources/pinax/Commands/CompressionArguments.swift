import ArgumentParser
import CatalogCore
import Foundation

/// `--longest-edge`: pixels, or nil for `none`.
struct LongestEdge: ExpressibleByArgument, Equatable {
  let pixels: Int?

  init(pixels: Int?) { self.pixels = pixels }

  init?(argument: String) {
    if argument.lowercased() == "none" {
      pixels = nil
    } else if let value = Int(argument), value > 0 {
      pixels = value
    } else {
      return nil
    }
  }

  var defaultValueDescription: String { pixels.map(String.init) ?? "none" }
}

/// `--compression 5…100`, or `normal` (=30), `aggressive` (=64) (and legacy names).
extension CompressionQuality: ExpressibleByArgument {
  static let cliHelp = "5 to 100 (normal=30, aggressive=64; default 30)."
  static let projectSetHelp = "Compression strength of a compressed copy: \(cliHelp)"

  public init?(argument: String) {
    self.init(parsing: argument)
  }

  public var defaultValueDescription: String { String(percent) }
}

/// Backward-compatible `--quality 40…100`, or one of the legacy names
/// `high`, `medium`, `small`.
struct LegacyCompressionQuality: ExpressibleByArgument, Equatable {
  let quality: CompressionQuality

  init(quality: CompressionQuality) {
    self.quality = quality
  }

  init?(argument: String) {
    let trimmed = argument.trimmingCharacters(in: .whitespaces).lowercased()
    switch trimmed {
    case "high", "medium", "small":
      guard let parsed = CompressionQuality(parsing: trimmed) else { return nil }
      quality = parsed
    default:
      guard let number = Int(trimmed), (40...100).contains(number) else { return nil }
      quality = CompressionQuality.fromLegacyQuality(number)
    }
  }

  var defaultValueDescription: String { String(quality.percent) }
}

/// `--output-format automatic|webp`.
extension CompressionOutputFormat: ExpressibleByArgument {
  static let cliHelp = "Output format for compressed uploads: automatic or webp (default automatic)."

  public init?(argument: String) {
    switch argument.trimmingCharacters(in: .whitespaces).lowercased() {
    case "automatic", "auto": self = .automatic
    case "webp": self = .webp
    default: return nil
    }
  }

  public static var allValueStrings: [String] {
    allCases.map(\.rawValue)
  }
}

/// `--scale`: percentage (`75%`), decimal (`0.75`), or `none` (no scaling).
struct ScaleFactor: ExpressibleByArgument, Equatable {
  /// Scaling factor in `(0, 1)`, or `nil` when unscaled (`none`, `100%`, `1`).
  let factor: Double?

  init(factor: Double?) {
    if let factor, factor > 0, factor < 1 {
      self.factor = factor
    } else {
      self.factor = nil
    }
  }

  init?(argument: String) {
    let trimmed = argument.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.lowercased() == "none" {
      factor = nil
      return
    }
    if trimmed.hasSuffix("%") {
      let number = trimmed.dropLast()
      guard !number.isEmpty, !number.contains(where: \.isWhitespace),
        let percent = Double(number), percent.isFinite, percent > 0, percent <= 100
      else {
        return nil
      }
      factor = percent == 100 ? nil : percent / 100
      return
    }
    guard let value = Double(trimmed), value.isFinite, value > 0, value <= 1 else {
      return nil
    }
    factor = value == 1 ? nil : value
  }

  var defaultValueDescription: String {
    guard let factor else { return "none" }
    let percent = factor * 100
    if percent == percent.rounded() {
      return "\(Int(percent))%"
    }
    return String(format: "%g%%", percent)
  }
}

/// `--strip-metadata` / `--keep-metadata`.
enum MetadataPreference: String, EnumerableFlag {
  case stripMetadata
  case keepMetadata

  var removesMetadata: Bool { self == .stripMetadata }
}

/// `--same-format` / `--new-format`: `replace`, `beside` (`next-to`), or a folder path.
enum PlacementChoice: ExpressibleByArgument, Equatable {
  case replace
  case beside
  case folder(URL)

  init?(argument: String) {
    let trimmed = argument.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    switch trimmed.lowercased() {
    case "replace":
      self = .replace
    case "beside", "next-to":
      self = .beside
    default:
      self = .folder(
        URL(fileURLWithPath: (argument as NSString).expandingTildeInPath, isDirectory: true))
    }
  }

  var sameFormatPlacement: SameFormatPlacement {
    switch self {
    case .replace: return .replace
    case .beside: return .suffix(SameFormatPlacement.defaultSuffix)
    case .folder(let url): return .folder(url)
    }
  }

  var changedFormatPlacement: ChangedFormatPlacement {
    switch self {
    case .replace: return .replace
    case .beside: return .nextTo
    case .folder(let url): return .folder(url)
    }
  }

  var defaultValueDescription: String {
    switch self {
    case .replace: return "replace"
    case .beside: return "beside"
    case .folder(let url): return url.path
    }
  }
}
