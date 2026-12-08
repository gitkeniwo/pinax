import CoreGraphics
import Foundation
import ImageIO

/// Recompresses image bytes into a smaller JPEG for upload.
///
/// A pure function of its input: it reads no files, touches no network or
/// catalog, and never changes the caller's bytes. The rules:
///
/// - Images are only ever scaled down, to `longestEdge`, never up.
/// - The EXIF orientation is drawn into the pixels and the output says 1.
/// - Sixteen-bit, CMYK and other sources become 8-bit RGB (or 8-bit gray);
///   an RGB or gray color profile such as Display P3 is kept.
/// - JPEG becomes JPEG, and an opaque PNG becomes JPEG, but only when the copy
///   saves at least 10% and at least 20 kB; otherwise the result is
///   `.skipped(.notSmaller)` and the original should be uploaded.
/// - HEIC always becomes JPEG, whatever the size, because browsers cannot
///   show HEIC.
/// - PNGs with any transparent pixel, anything with more than one frame, and
///   other formats (GIF, WebP, SVG, TIFF…) are skipped.
public enum ImageCompressor {
  /// The least a copy must save, as a fraction of the source.
  static let minimumSavedPercent = 10
  /// The least a copy must save, in bytes.
  static let minimumSavedBytes = 20_000

  static let outputMime = "image/jpeg"
  static let outputExtension = "jpg"

  public static func compress(_ data: Data, options: CompressionOptions) -> CompressionResult {
    compress(data, options: options, notSmallerSize: nil)
  }

  /// `compress`, and for a copy that saves too little, its size handed to
  /// `notSmallerSize` before the original is kept.
  static func compress(
    _ data: Data, options: CompressionOptions, notSmallerSize: ((Int) -> Void)?
  ) -> CompressionResult {
    if looksLikeMarkup(data) {
      return .skipped(.unsupportedFormat)
    }

    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard
      let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
      let typeIdentifier = CGImageSourceGetType(source) as String?
    else {
      return .skipped(.unreadable)
    }

    let frameCount = CGImageSourceGetCount(source)
    if frameCount == 0 {
      return .skipped(.unreadable)
    }
    if frameCount > 1 {
      return .skipped(.animated)
    }

    guard let format = SourceFormat(typeIdentifier: typeIdentifier) else {
      return .skipped(.unsupportedFormat)
    }

    guard
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions)
        as? [CFString: Any],
      let storedWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
      let storedHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
      storedWidth > 0, storedHeight > 0
    else {
      return .skipped(.unreadable)
    }

    var decodedPNG: CGImage?
    if format == .png {
      guard let fullImage = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions) else {
        return .skipped(.unreadable)
      }
      if hasTransparentPixels(fullImage) {
        return .skipped(.transparent)
      }
      decodedPNG = fullImage
    }

    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    let swapsAxes = (5...8).contains(orientation)
    let sourceWidth = swapsAxes ? storedHeight : storedWidth
    let sourceHeight = swapsAxes ? storedWidth : storedHeight

    let sourceLongest = max(storedWidth, storedHeight)
    let targetLongest = max(1, min(options.longestEdge ?? sourceLongest, sourceLongest))
    let decoded: CGImage?
    if let fullPNG = decodedPNG,
      orientation == 1,
      targetLongest == sourceLongest,
      fullPNG.width == storedWidth,
      fullPNG.height == storedHeight
    {
      // Avoid a second PNG decode when no downscale or orientation transform is needed.
      decoded = fullPNG
    } else {
      let thumbnailOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: targetLongest,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }
    guard
      let decoded,
      let image = eightBitImage(from: decoded, knownOpaque: format == .png),
      let encoded = encodeJPEG(
        image,
        quality: options.quality,
        sourceProperties: options.removesMetadata ? nil : properties)
    else {
      return .skipped(.unreadable)
    }

    if format.compressesOnlyWhenSmaller
      && !savesEnough(sourceByteSize: data.count, outputByteSize: encoded.count)
    {
      notSmallerSize?(encoded.count)
      return .skipped(.notSmaller)
    }

    return .compressed(
      CompressedImage(
        data: encoded,
        mime: outputMime,
        fileExtension: outputExtension,
        width: image.width,
        height: image.height,
        sourceByteSize: data.count,
        sourceWidth: sourceWidth,
        sourceHeight: sourceHeight,
        sourceMime: format.mime))
  }

  /// Whether a copy of `outputByteSize` saves enough over the source: at
  /// least 10% of it and at least 20 kB, both inclusive.
  static func savesEnough(sourceByteSize: Int, outputByteSize: Int) -> Bool {
    let saved = sourceByteSize - outputByteSize
    return saved >= minimumSavedBytes && saved * 100 >= sourceByteSize * minimumSavedPercent
  }

  // MARK: - Formats

  enum SourceFormat: Equatable {
    case jpeg
    case heic
    case heif
    case png

    init?(typeIdentifier: String) {
      switch typeIdentifier {
      case "public.jpeg": self = .jpeg
      case "public.heic": self = .heic
      case "public.heif": self = .heif
      case "public.png": self = .png
      default: return nil
      }
    }

    var mime: String {
      switch self {
      case .jpeg: return "image/jpeg"
      case .heic: return "image/heic"
      case .heif: return "image/heif"
      case .png: return "image/png"
      }
    }

    /// HEIC is converted whatever the size; the others only when it pays.
    var compressesOnlyWhenSmaller: Bool {
      switch self {
      case .jpeg, .png: return true
      case .heic, .heif: return false
      }
    }
  }

  /// SVG and other XML: ImageIO cannot decode them, but they are a known
  /// format to leave alone rather than unreadable bytes.
  private static func looksLikeMarkup(_ data: Data) -> Bool {
    var bytes = data.prefix(64)[...]
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
      bytes = bytes.dropFirst(3)
    }
    let first = bytes.first { !($0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D) }
    return first == UInt8(ascii: "<")
  }

  // MARK: - Pixels

  /// Whether any pixel is less than fully opaque. An alpha channel that is
  /// opaque everywhere, common in screenshots, does not count.
  static func hasTransparentPixels(_ image: CGImage) -> Bool {
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast:
      return false
    default:
      break
    }
    let width = image.width
    let height = image.height
    if width == 0 || height == 0 {
      return false
    }

    if let alphaOffset = directAlphaByteOffset(for: image),
      let cfData = image.dataProvider?.data,
      let base = CFDataGetBytePtr(cfData)
    {
      let bytesPerRow = image.bytesPerRow
      if bytesPerRow >= width * 4,
        CFDataGetLength(cfData) >= (height - 1) * bytesPerRow + width * 4
      {
        let wordMask: UInt64 =
          alphaOffset == 3 ? 0xFF00_0000_FF00_0000 : 0x0000_00FF_0000_00FF
        let pairLimit = (width & ~1) * 4
        let tailOffset = (width - 1) * 4 + alphaOffset
        for row in 0..<height {
          let rowPtr = UnsafeRawPointer(base.advanced(by: row * bytesPerRow))
          var offset = 0
          while offset < pairLimit {
            let word = rowPtr.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            if (word & wordMask) != wordMask {
              return true
            }
            offset += 8
          }
          if (width & 1) != 0,
            rowPtr.load(fromByteOffset: tailOffset, as: UInt8.self) != 0xFF
          {
            return true
          }
        }
        return false
      }
    }

    guard
      let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let pixels = context.data
    else {
      // Cannot inspect it: treat as transparent so it is left alone.
      return true
    }
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytesPerRow = context.bytesPerRow
    let bytes = pixels.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
    for row in 0..<height {
      let start = bytes + row * bytesPerRow + 3
      for column in 0..<width where start[column * 4] != 0xFF {
        return true
      }
    }
    return false
  }

  /// Byte offset of alpha inside a 32-bit 8-bpc pixel when the data provider
  /// layout is standard 8-bit RGBA/ARGB/BGRA, or nil to fall back to `CGContext`.
  private static func directAlphaByteOffset(for image: CGImage) -> Int? {
    guard image.bitsPerComponent == 8, image.bitsPerPixel == 32 else { return nil }
    let byteOrder = image.bitmapInfo.intersection(.byteOrderMask)
    switch (image.alphaInfo, byteOrder) {
    case (.last, .byteOrderDefault), (.last, .byteOrder32Big),
      (.premultipliedLast, .byteOrderDefault), (.premultipliedLast, .byteOrder32Big):
      return 3
    case (.first, .byteOrderDefault), (.first, .byteOrder32Big),
      (.premultipliedFirst, .byteOrderDefault), (.premultipliedFirst, .byteOrder32Big):
      return 0
    case (.first, .byteOrder32Little), (.premultipliedFirst, .byteOrder32Little):
      return 3
    default:
      return nil
    }
  }

  /// Redraws `image` as opaque 8-bit RGB or gray, keeping its color profile
  /// when it is an RGB or gray one and using sRGB otherwise (CMYK, Lab,
  /// extended range). Any transparency is flattened onto white.
  static func eightBitImage(from image: CGImage, knownOpaque: Bool = false) -> CGImage? {
    let isOpaqueAlpha: Bool
    switch image.alphaInfo {
    case .none, .noneSkipLast, .noneSkipFirst:
      isOpaqueAlpha = true
    case .last, .premultipliedLast, .first, .premultipliedFirst:
      isOpaqueAlpha = knownOpaque
    case .alphaOnly:
      isOpaqueAlpha = false
    @unknown default:
      isOpaqueAlpha = false
    }

    if isOpaqueAlpha,
      image.bitsPerComponent == 8,
      let sourceSpace = image.colorSpace,
      !CGColorSpaceUsesExtendedRange(sourceSpace),
      (sourceSpace.model == .rgb && (image.bitsPerPixel == 32 || image.bitsPerPixel == 24))
        || (sourceSpace.model == .monochrome && image.bitsPerPixel == 8)
    {
      return image
    }

    let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    var space = sRGB
    if let sourceSpace = image.colorSpace,
      sourceSpace.model == .rgb || sourceSpace.model == .monochrome,
      !CGColorSpaceUsesExtendedRange(sourceSpace)
    {
      space = sourceSpace
    }

    func makeContext(_ space: CGColorSpace) -> CGContext? {
      let isGray = space.model == .monochrome
      return CGContext(
        data: nil,
        width: image.width,
        height: image.height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: isGray
          ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    guard let context = makeContext(space) ?? makeContext(sRGB) else {
      return nil
    }
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(rect)
    context.interpolationQuality = .high
    context.draw(image, in: rect)
    return context.makeImage()
  }

  // MARK: - Encoding

  /// Encodes `image` as JPEG with orientation 1. With `sourceProperties`, the
  /// source's EXIF, TIFF, IPTC and GPS fields are copied across; without,
  /// the output carries only what ImageIO always writes, including the
  /// image's color profile.
  static func encodeJPEG(
    _ image: CGImage,
    quality: CompressionQuality,
    sourceProperties: [CFString: Any]?
  ) -> Data? {
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, "public.jpeg" as CFString, 1, nil)
    else {
      return nil
    }

    var properties: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: quality.jpegQuality,
      kCGImagePropertyOrientation: 1,
    ]
    if let source = sourceProperties {
      if var exif = source[kCGImagePropertyExifDictionary] as? [CFString: Any] {
        exif[kCGImagePropertyExifPixelXDimension] = image.width
        exif[kCGImagePropertyExifPixelYDimension] = image.height
        properties[kCGImagePropertyExifDictionary] = exif
      }
      if var tiff = source[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
        tiff[kCGImagePropertyTIFFOrientation] = 1
        properties[kCGImagePropertyTIFFDictionary] = tiff
      }
      for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
        if let dictionary = source[key] {
          properties[key] = dictionary
        }
      }
    }

    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    return output as Data
  }
}
