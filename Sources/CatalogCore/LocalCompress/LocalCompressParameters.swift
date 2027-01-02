import Foundation

/// The settings that change the bytes a compress run writes, kept in the
/// run's record so a later drop of the same file can tell whether it was
/// made the way the settings now ask. Where a copy goes is not part of it.
public struct LocalCompressParameters: Codable, Hashable, Sendable {
  public var quality: Int
  public var removesMetadata: Bool
  /// The longest edge limit, in pixels.
  public var longestEdge: Int?
  /// The scale factor applied before the limit.
  public var downscale: Double?
  /// The output format rule: `automatic`, `keep`, `jpeg`, `png` or `webp`.
  public var output: String
  /// The source formats converted, sorted.
  public var converts: [String]
  public var keepsLarger: Bool
  /// The app's setting for transparent images, when the run had one.
  public var transparency: String?

  public init(_ settings: LocalCompressSettings) {
    quality = settings.options.quality.percent
    removesMetadata = settings.options.removesMetadata
    longestEdge = settings.options.longestEdge
    downscale = settings.downscale.flatMap { $0 > 0 && $0 < 1 ? $0 : nil }
    output = settings.output.rawValue
    converts = settings.options.convertsToJPEG.map(\.rawValue).sorted()
    keepsLarger = settings.keepsLarger
    transparency = settings.options.transparency?.rawValue
  }
}

/// Lets one recompress at a time touch a run's manifest, so two files of
/// the same run do not overwrite each other's record.
actor RecompressGate {
  static let shared = RecompressGate()
  private var busy = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func run<T: Sendable>(_ body: @Sendable () async -> T) async -> T {
    if busy {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      busy = true
    }
    let value = await body()
    if waiting.isEmpty {
      busy = false
    } else {
      waiting.removeFirst().resume()
    }
    return value
  }
}
