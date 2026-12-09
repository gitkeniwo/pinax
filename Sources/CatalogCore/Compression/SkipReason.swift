import Foundation

/// Why the compressor left an image alone. The caller uploads the original.
public enum SkipReason: String, Codable, Hashable, Sendable {
  /// A PNG with at least one pixel that is not fully opaque. No longer
  /// returned: transparent PNGs are quantized like any other. Kept so
  /// stored values still read.
  case transparent
  /// More than one frame: animated GIF, PNG, WebP or HEIC sequences.
  case animated
  /// A format the compressor does not rewrite, such as GIF or SVG, or one
  /// the options do not convert.
  case unsupportedFormat
  /// The recompressed copy did not save enough to be worth it.
  case notSmaller
  /// A PNG that a 256-color palette cannot hold without visible change,
  /// such as a photo saved as PNG, and that no other format was allowed to
  /// shrink.
  case tooManyColors
  /// The bytes could not be decoded or encoded as an image.
  case unreadable
}
