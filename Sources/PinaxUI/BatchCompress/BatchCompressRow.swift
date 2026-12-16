import CatalogCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One file in the batch window. Holds no image: its URL, sizes, pixel
/// size and where it stands; the thumbnail lives in a bounded cache.
public struct BatchCompressRow: Identifiable, Hashable, Sendable {
  public enum Status: Hashable, Sendable {
    case waiting
    case working
    case compressed
    case skipped(String)
    case failed(String)
    /// Cancelled before it started.
    case notStarted
    case restored
  }

  public let id: UUID
  /// The file as added; after a restore, where the original is again.
  public var source: URL
  public let origin: ImageOrigin
  /// Its copy goes to Photos; `source` is a temporary file until then.
  public var addsToPhotos: Bool
  /// Photos did not take the copy, which was saved to the folder.
  public var isSavedInstead = false
  public var sourceBytes: Int
  public var pixelSize: LocalPixelSize?
  /// `PNG`, `JPEG`…
  public var sourceType: String
  public var status: Status = .waiting
  public var output: URL?
  public var outputBytes: Int?
  public var outputType: String?
  public var backup: LocalBackupRef?
  /// Whether the original was overwritten or removed.
  public var replacedOriginal: Bool = true
  /// The settings this row was last compressed with.
  public var parameters: BatchCompressParameters?

  public init(
    id: UUID = UUID(), source: URL, sourceBytes: Int, pixelSize: LocalPixelSize?,
    origin: ImageOrigin = .file, addsToPhotos: Bool = false
  ) {
    self.id = id
    self.source = source
    self.origin = origin
    self.addsToPhotos = addsToPhotos
    self.sourceBytes = sourceBytes
    self.pixelSize = pixelSize
    self.sourceType = Self.typeName(forExtension: source.pathExtension)
  }

  public var name: String { source.lastPathComponent }

  /// The file to show, open or copy: the copy when there is one.
  public var current: URL { status == .compressed ? (output ?? source) : source }

  /// The written copy was saved beside an original that stays.
  public var isBeside: Bool { status == .compressed && !replacedOriginal && !addsToPhotos }

  /// The copy was added to Photos: there is no file, and nothing to restore.
  public var isInPhotos: Bool { status == .compressed && addsToPhotos }

  /// The file's path for help, or where the copy is when it has none.
  public var fileHelp: String {
    if isInPhotos { return CompressCardStatus.addedToPhotos }
    return addsToPhotos ? name : current.path
  }

  public var isFinished: Bool {
    switch status {
    case .waiting, .working: return false
    default: return true
    }
  }

  public var isSkipped: Bool {
    if case .skipped = status { return true }
    return false
  }

  public var isFailed: Bool {
    if case .failed = status { return true }
    return false
  }

  /// `PNG → JPEG`, or `JPEG`.
  public var formatText: String {
    guard let outputType, outputType != sourceType, status == .compressed else { return sourceType }
    return "\(sourceType) → \(outputType)"
  }

  /// Whole percent, negative for a saving.
  public var percent: Int? {
    guard status == .compressed, let outputBytes, sourceBytes > 0 else { return nil }
    return Int((Double(outputBytes - sourceBytes) / Double(sourceBytes) * 100).rounded())
  }

  mutating func apply(_ result: LocalCompressResult, parameters: BatchCompressParameters) {
    self.parameters = parameters
    if result.photos == .savedToFolder {
      addsToPhotos = false
      isSavedInstead = true
    }
    switch result.outcome {
    case .compressed:
      status = .compressed
      output = result.output
      outputBytes = result.outputBytes
      outputType = result.outputFormat.map(Self.typeName(forMIME:))
      backup = result.backup
      replacedOriginal = result.replacedOriginal
    case .skipped(let skip):
      status = .skipped(skip.title)
      output = nil
      outputBytes = nil
      outputType = nil
      backup = nil
    case .failed(let message):
      status = .failed(message)
      output = nil
      outputBytes = nil
      outputType = nil
      backup = nil
    }
    if result.source.path != "/" { source = result.source }
    if result.sourceBytes > 0 { sourceBytes = result.sourceBytes }
    if let size = result.sourceSize { pixelSize = size }
  }

  // MARK: Reading a file

  /// The row for `url`: its size and pixel size, read from the header only.
  static func read(
    _ url: URL, origin: ImageOrigin = .file, addsToPhotos: Bool = false
  ) -> BatchCompressRow {
    let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    var size: LocalPixelSize?
    if let source = CGImageSourceCreateWithURL(
      url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    {
      let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
      size =
        orientation >= 5
        ? LocalPixelSize(width: height, height: width) : LocalPixelSize(width: width, height: height)
    }
    return BatchCompressRow(
      source: url, sourceBytes: bytes, pixelSize: size, origin: origin, addsToPhotos: addsToPhotos)
  }

  static func typeName(forExtension ext: String) -> String {
    switch ext.lowercased() {
    case "jpg", "jpeg", "jpe": return "JPEG"
    case "png": return "PNG"
    case "heic", "heif": return "HEIC"
    case "webp": return "WebP"
    case "avif": return "AVIF"
    case "jxl": return "JPEG XL"
    case "bmp": return "BMP"
    case "tif", "tiff": return "TIFF"
    default: return ext.uppercased()
    }
  }

  static func typeName(forMIME mime: String) -> String {
    let ext = UTType(mimeType: mime)?.preferredFilenameExtension ?? mime.components(separatedBy: "/").last ?? ""
    return typeName(forExtension: ext)
  }
}

extension BatchCompressRow.Status {
  /// Skipped because Pinax made the file before.
  var isSkipped: Bool {
    if case .skipped(let reason) = self { return reason == LocalCompressSkip.alreadyCompressed.title }
    return false
  }
}
