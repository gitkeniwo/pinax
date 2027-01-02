import Foundation

/// What the app does with an image that has transparent pixels, one setting
/// for every copy it makes. Options without one, as the command line's are,
/// keep transparency and write a PNG or WebP.
public enum TransparentImageHandling: String, CaseIterable, Codable, Hashable, Sendable {
  /// The image is left as it is.
  case leave
  /// With at most `nearlyOpaqueShare` of its pixels transparent, treated as
  /// opaque, which may flatten it onto white as JPEG; else kept transparent.
  case flattenNearlyOpaque
  /// Flattened onto white as JPEG.
  case jpeg
  /// Written as WebP with its transparency; PNG without `cwebp`.
  case webp

  public static let `default` = TransparentImageHandling.flattenNearlyOpaque

  /// The largest share of non-opaque pixels that counts as nearly opaque.
  public static let nearlyOpaqueShare = 0.001

  public static let defaultsKey = "localCompress.transparentImages"

  /// The app's setting as stored.
  public static func stored(in defaults: UserDefaults) -> TransparentImageHandling {
    defaults.string(forKey: defaultsKey).flatMap(TransparentImageHandling.init(rawValue:))
      ?? .default
  }
}
