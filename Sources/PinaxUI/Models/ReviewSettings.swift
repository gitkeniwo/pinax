import CatalogCore

/// The settings a reviewed file's copy is made with.
public struct ReviewSettings: Equatable, Sendable {
  public var quality: CompressionQuality
  /// `nil` keeps the size.
  public var longestEdge: Int?
  /// The share of the original's size chosen during the review; nil while
  /// the longest edge is still the project's.
  public var downscale: Double?
  public var keepsMetadata: Bool

  public init(_ options: CompressionOptions = .default, downscale: Double? = nil) {
    self.downscale = downscale
    quality = options.quality
    longestEdge = options.longestEdge
    keepsMetadata = !options.removesMetadata
  }
}

/// What the user changed on one reviewed card, over what its project says.
/// It lasts as long as the review.
public struct ReviewOverrides: Equatable, Sendable {
  public enum Change: Equatable, Sendable {
    case quality(CompressionQuality)
    /// A share of the original's size; 1 keeps it.
    case downscale(Double)
    case keepsMetadata(Bool)
  }

  public private(set) var quality: CompressionQuality?
  public private(set) var downscale: Double?
  public private(set) var keepsMetadata: Bool?

  public init() {}

  public mutating func set(_ change: Change) {
    switch change {
    case .quality(let value): quality = value
    case .downscale(let value): downscale = value
    case .keepsMetadata(let value): keepsMetadata = value
    }
  }

  /// `sourceLongestEdge` turns a chosen share into pixels, in place of the
  /// project's longest edge.
  func apply(to options: inout CompressionOptions, sourceLongestEdge: Int?) {
    if let quality { options.quality = quality }
    if let downscale, downscale >= 1 {
      options.longestEdge = nil
    } else if let downscale, let sourceLongestEdge {
      options.longestEdge = max(1, Int((Double(sourceLongestEdge) * downscale).rounded()))
    }
    if let keepsMetadata { options.removesMetadata = !keepsMetadata }
  }

  func applied(to settings: ReviewSettings) -> ReviewSettings {
    var result = settings
    if let quality { result.quality = quality }
    if let downscale { result.downscale = downscale }
    if let keepsMetadata { result.keepsMetadata = keepsMetadata }
    return result
  }
}
