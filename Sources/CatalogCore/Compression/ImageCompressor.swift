import CoreGraphics
import Foundation
import ImageIO

/// Recompresses image bytes into a smaller copy for upload.
///
/// A pure function of its input: it reads no files, touches no network or
/// catalog, and never changes the caller's bytes. The rules:
///
/// - Images are only ever scaled down, to `longestEdge`, never up.
/// - The EXIF orientation is drawn into the pixels and the output says 1.
/// - Sixteen-bit, CMYK and other sources become 8-bit RGB (or 8-bit gray);
///   an RGB or gray color profile such as Display P3 is kept.
/// - JPEG becomes JPEG, but only when the copy saves at least 10% and at
///   least 20 kB; otherwise the result is `.skipped(.notSmaller)` and the
///   original should be uploaded.
/// - A PNG is quantized to an indexed PNG of at most 256 colors, alpha
///   included, under the same savings rule. When that would visibly change
///   it (see `minimumPSNR(for:)`), the PNG copy is not made. An opaque PNG
///   is also tried as JPEG, and the smaller copy that saves enough wins.
///   With nothing left, the result is `.skipped(.tooManyColors)` or
///   `.skipped(.notSmaller)`.
/// - HEIC, WebP, AVIF, JPEG XL, BMP and TIFF are converted when
///   `convertsToJPEG` has their format: to JPEG whatever the size, or, with
///   transparent pixels, to a quantized PNG. When that PNG would visibly
///   change the image, the result is `.skipped(.tooManyColors)`. With
///   `FormatRules.convertsOnlyWhenSmaller` they are under the savings rule too.
/// - A PNG is also left a PNG when `convertsToJPEG` does not have `.png`.
/// - Anything with more than one frame, formats not converted, and other
///   formats (GIF, SVG…) are skipped.
///
/// JPEG is written by mozjpeg's `cjpeg` and a quantized PNG goes through
/// `oxipng -o 2` when those can be found (`ExternalTool`) and the options
/// allow them; otherwise, or when one fails, ImageIO writes the JPEG and the
/// PNG is kept as quantized. Either way the same input and options give
/// the same bytes every time.
public enum ImageCompressor {
  /// The least a copy must save, as a fraction of the source.
  static let minimumSavedPercent = 10
  /// The least a copy must save, in bytes.
  static let minimumSavedBytes = 20_000

  static let outputMime = "image/jpeg"
  static let outputExtension = "jpg"

  /// Which output formats a call allows, beyond `CompressionOptions`. Not
  /// part of the options' fingerprint: two calls that differ here can make
  /// different copies of the same source.
  struct FormatRules: Equatable {
    /// The copy must be in the source's format: a PNG stays PNG, a WebP stays
    /// WebP, and a HEIC (or TIFF…) is skipped as `.unsupportedFormat` rather
    /// than becoming JPEG. For rewriting an object in place, where the key and
    /// Content-Type stay.
    var keepsFormat = false
    /// Whether an opaque PNG may also be tried as JPEG.
    var pngMayBecomeJPEG = true
    /// Only a JPEG copy is made when the source has no transparent pixels;
    /// a PNG source is not also tried as a quantized PNG.
    var prefersJPEG = false
    /// Only a quantized PNG copy is made, whatever the source format.
    var prefersPNG = false
    /// Only a WebP copy is made, whatever the source format (when `cwebp` is available).
    var prefersWebP = false
    /// A source gets its copy even when it saves too little or is larger.
    var keepsAnySize = false
    /// A HEIC (or WebP, TIFF…) is converted only when the copy saves enough,
    /// like a JPEG or PNG. Off for uploads, which convert whatever the size.
    var convertsOnlyWhenSmaller = false
    /// When true, copies must save at least 10% and 20 kB (`savesEnough`); when
    /// false, any `outputByteSize < sourceByteSize` is accepted.
    var requiresMinimumSavings = true

    static let `default` = FormatRules()
    static let keepFormat = FormatRules(keepsFormat: true)
  }

  public static func compress(_ data: Data, options: CompressionOptions) -> CompressionResult {
    compress(data, options: options, rules: .default, notSmallerSize: nil)
  }

  /// The encoders one call uses, resolved from `CompressionOptions.encoders`.
  struct Encoders: Equatable {
    var cjpeg: URL?
    var jpegoptim: URL?
    var oxipng: URL?
    var pngquant: URL?
    var cwebp: URL?
    /// Whether the quality is on the 5–100 compression strength scale, so the
    /// ImageIO fallback receives `imageIOQuality`; when false ImageIO receives
    /// `jpegQuality` directly.
    var usesLibjpegScale: Bool

    static let builtIn = Encoders(
      cjpeg: nil, jpegoptim: nil, oxipng: nil, pngquant: nil, cwebp: nil,
      usesLibjpegScale: false)

    /// The tools found on this machine.
    static var automatic: Encoders {
      let cjpeg = ExternalTool.cjpeg.location
      let jpegoptim = ExternalTool.jpegoptim.location
      let oxipng = ExternalTool.oxipng.location
      let pngquant = ExternalTool.pngquant.location
      let cwebp = ExternalTool.cwebp.location
      if cjpeg == nil { EncoderLog.fallback(.cjpeg, "not found") }
      if jpegoptim == nil { EncoderLog.fallback(.jpegoptim, "not found") }
      if oxipng == nil { EncoderLog.fallback(.oxipng, "not found") }
      if pngquant == nil { EncoderLog.fallback(.pngquant, "not found") }
      if cwebp == nil { EncoderLog.fallback(.cwebp, "not found") }
      return Encoders(
        cjpeg: cjpeg, jpegoptim: jpegoptim, oxipng: oxipng, pngquant: pngquant,
        cwebp: cwebp, usesLibjpegScale: true)
    }

    init(
      cjpeg: URL?,
      jpegoptim: URL? = nil,
      oxipng: URL?,
      pngquant: URL? = nil,
      cwebp: URL? = nil,
      usesLibjpegScale: Bool
    ) {
      self.cjpeg = cjpeg
      self.jpegoptim = jpegoptim
      self.oxipng = oxipng
      self.pngquant = pngquant
      self.cwebp = cwebp
      self.usesLibjpegScale = usesLibjpegScale
    }

    init(_ choice: CompressionEncoders) {
      switch choice {
      case .automatic: self = .automatic
      case .builtIn: self = .builtIn
      }
    }
  }

  /// `compress`, and for a copy that saves too little, its size handed to
  /// `notSmallerSize` before the original is kept. `encoders` replaces the
  /// ones the options name. A copy that needs the full bitmap decoded holds a
  /// slot of `decodeGate` meanwhile; the `jpegoptim` fast path takes none.
  static func compress(
    _ data: Data, options: CompressionOptions, rules: FormatRules = .default,
    encoders: Encoders? = nil,
    decodeGate: DispatchSemaphore? = nil,
    notSmallerSize: ((Int) -> Void)?
  ) -> CompressionResult {
    compressCore(
      data, options: options, rules: rules, encoders: encoders, decodeGate: decodeGate,
      notSmallerSize: notSmallerSize, extractTraits: false
    ).result
  }

  /// `compress` together with the source's format and transparency traits so
  /// callers such as review mode do not need to re-parse or re-decode the bytes.
  static func compressWithTraits(
    _ data: Data, options: CompressionOptions, rules: FormatRules = .default,
    encoders: Encoders? = nil
  ) -> (result: CompressionResult, traits: SourceTraits?) {
    compressCore(
      data, options: options, rules: rules, encoders: encoders, decodeGate: nil,
      notSmallerSize: nil, extractTraits: true)
  }

  private static func compressCore(
    _ data: Data, options: CompressionOptions, rules: FormatRules,
    encoders: Encoders?, decodeGate: DispatchSemaphore?,
    notSmallerSize: ((Int) -> Void)?, extractTraits: Bool
  ) -> (result: CompressionResult, traits: SourceTraits?) {
    let encoders = encoders ?? Encoders(options.encoders)
    if looksLikeMarkup(data) {
      return (.skipped(.unsupportedFormat), nil)
    }

    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard
      let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
      let typeIdentifier = CGImageSourceGetType(source) as String?
    else {
      return (.skipped(.unreadable), nil)
    }

    let frameCount = CGImageSourceGetCount(source)
    if frameCount == 0 {
      return (.skipped(.unreadable), nil)
    }
    let convertibleFormat = SourceFormat(typeIdentifier: typeIdentifier)
      .flatMap { ConvertibleFormat(mime: $0.mime) }
    if frameCount > 1 {
      let traits = extractTraits ? SourceTraits(format: convertibleFormat, isAnimated: true) : nil
      return (.skipped(.animated), traits)
    }

    // JPEG, PNG and WebP can stay in their own format (WebP requires `cwebp`).
    // Other formats are read only when converted, which a rewrite in place never does.
    let format = SourceFormat(typeIdentifier: typeIdentifier)
    var wantsWebP: Bool
    if let format {
      let keepsWebP =
        format == .webp && (rules.keepsFormat || !options.convertsToJPEG.contains(.webp))
      wantsWebP =
        rules.keepsFormat
        ? (format == .webp)
        : (!rules.prefersJPEG && !rules.prefersPNG
          && (rules.prefersWebP || options.outputFormat == .webp || keepsWebP))
    } else {
      wantsWebP = false
    }
    let canProcessFormat: Bool =
      if let format {
        (format.canStayInFormat
          || (!rules.keepsFormat
            && convertibleFormat.map(options.convertsToJPEG.contains) == true))
          && (!wantsWebP || encoders.cwebp != nil)
      } else {
        false
      }
    guard let format, canProcessFormat else {
      let traits: SourceTraits?
      if extractTraits {
        if let convertibleFormat {
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions)
            as? [CFString: Any]
          traits = sourceTraits(
            of: source, format: convertibleFormat, properties: properties,
            sourceOptions: sourceOptions)
        } else {
          traits = SourceTraits(format: nil)
        }
      } else {
        traits = nil
      }
      return (.skipped(.unsupportedFormat), traits)
    }

    guard
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions)
        as? [CFString: Any],
      let storedWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
      let storedHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
      storedWidth > 0, storedHeight > 0
    else {
      return (.skipped(.unreadable), nil)
    }

    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    let swapsAxes = (5...8).contains(orientation)
    let sourceWidth = swapsAxes ? storedHeight : storedWidth
    let sourceHeight = swapsAxes ? storedWidth : storedHeight

    let sourceLongest = max(storedWidth, storedHeight)
    let targetLongest = max(1, min(options.longestEdge ?? sourceLongest, sourceLongest))

    // Fast path for unresized, upright JPEGs via `jpegoptim` (no full bitmap decode).
    if format == .jpeg,
      !wantsWebP,
      !rules.prefersPNG,
      targetLongest == sourceLongest,
      orientation == 1,
      let jpegoptim = encoders.jpegoptim
    {
      switch ExternalEncoding.optimizeJPEG(
        data, maxQuality: options.quality.jpegMaxQuality,
        removesMetadata: options.removesMetadata, jpegoptim: jpegoptim)
      {
      case .success(let optimized):
        let traits =
          extractTraits
          ? SourceTraits(format: convertibleFormat, isTransparent: false)
          : nil
        if !rules.keepsAnySize
          && !hasEnoughSavings(
            sourceByteSize: data.count, outputByteSize: optimized.count,
            requiresMinimumSavings: rules.requiresMinimumSavings)
        {
          notSmallerSize?(optimized.count)
          return (.skipped(.notSmaller), traits)
        }
        let result = CompressedImage(
          data: optimized,
          mime: outputMime,
          fileExtension: outputExtension,
          width: sourceWidth,
          height: sourceHeight,
          sourceByteSize: data.count,
          sourceWidth: sourceWidth,
          sourceHeight: sourceHeight,
          sourceMime: format.mime)
        return (.compressed(result), traits)
      case .failure(let failure):
        EncoderLog.fallback(.jpegoptim, "failed", detail: failure.description)
      }
    }

    // From here the bitmap is decoded. The gate is always taken before a
    // process slot, never while one is held.
    decodeGate?.wait()
    defer { decodeGate?.signal() }

    var decodedPNG: CGImage?
    var isTransparent = false
    var isNearlyOpaque = false
    // ImageIO only sets kCGImagePropertyHasAlpha to true when an alpha channel
    // is present (and omits it when absent), so non-true guarantees opaque.
    if format != .jpeg && (properties[kCGImagePropertyHasAlpha] as? Bool) == true {
      let check: (isTransparent: Bool, isNearlyOpaque: Bool, reusablePNG: CGImage?)? = {
        guard let fullImage = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions) else {
          return nil
        }
        // Counted only as far as the setting needs.
        let limit =
          options.transparency == .flattenNearlyOpaque
          ? Int(
            Double(fullImage.width * fullImage.height)
              * TransparentImageHandling.nearlyOpaqueShare) : 0
        let count = nonOpaquePixels(fullImage, stoppingAbove: limit)
        let reusable: CGImage? =
          if format == .png,
            orientation == 1,
            targetLongest == sourceLongest,
            fullImage.width == storedWidth,
            fullImage.height == storedHeight
          {
            fullImage
          } else {
            nil
          }
        return (count > 0, count <= limit, reusable)
      }()
      guard let check else {
        return (.skipped(.unreadable), nil)
      }
      isTransparent = check.isTransparent
      isNearlyOpaque = check.isNearlyOpaque
      decodedPNG = check.reusablePNG
    }

    // The traits say what the source is, whatever is then done with it.
    let sourceIsTransparent = isTransparent
    var isFlattened = false
    var onlyJPEG = false
    if isTransparent, let handling = options.transparency {
      let mayConvert =
        !rules.keepsFormat && !rules.prefersPNG
        && (convertibleFormat.map(options.convertsToJPEG.contains) ?? false)
      switch handling {
      case .leave:
        let traits =
          extractTraits
          ? SourceTraits(format: convertibleFormat, isTransparent: true) : nil
        return (.skipped(.transparent), traits)
      case .flattenNearlyOpaque:
        if isNearlyOpaque && mayConvert && !wantsWebP {
          isTransparent = false
          isFlattened = true
        }
      case .jpeg:
        if mayConvert && !rules.prefersWebP {
          isTransparent = false
          isFlattened = true
          onlyJPEG = true
          wantsWebP = false
        }
      case .webp:
        if mayConvert && !rules.prefersJPEG && encoders.cwebp != nil {
          wantsWebP = true
        }
      }
    }

    let decoded: CGImage?
    if let fullPNG = decodedPNG {
      // Avoid a second PNG decode when no downscale or orientation transform is needed.
      decoded = fullPNG
      decodedPNG = nil
    } else {
      let thumbnailOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: targetLongest,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }
    guard let decoded else {
      return (.skipped(.unreadable), nil)
    }
    let traits =
      extractTraits
      ? SourceTraits(format: convertibleFormat, isTransparent: sourceIsTransparent)
      : nil
    let metadata = options.removesMetadata ? nil : properties
    let sourceByteSize = data.count

    func compressed(_ data: Data, mime: String, fileExtension: String, image: CGImage)
      -> CompressedImage
    {
      CompressedImage(
        data: data,
        mime: mime,
        fileExtension: fileExtension,
        width: image.width,
        height: image.height,
        sourceByteSize: sourceByteSize,
        sourceWidth: sourceWidth,
        sourceHeight: sourceHeight,
        sourceMime: format.mime)
    }

    var candidates: [CompressedImage] = []
    var tooManyColors = false

    if wantsWebP {
      guard let cwebp = encoders.cwebp else {
        return (.skipped(.unsupportedFormat), traits)
      }
      switch ExternalEncoding.encodeWebP(
        decoded, quality: options.quality, removesMetadata: options.removesMetadata,
        isOpaque: !isTransparent, cwebp: cwebp)
      {
      case .success(let webp):
        candidates.append(
          compressed(webp, mime: "image/webp", fileExtension: "webp", image: decoded))
      case .failure(let failure):
        EncoderLog.fallback(.cwebp, "failed", detail: failure.description)
        return (.skipped(.unreadable), traits)
      }
    } else {
      // A PNG, or a source whose transparency JPEG would lose.
      if !onlyJPEG
        && (format == .png && !(rules.prefersJPEG && !isTransparent) || isTransparent
          || rules.prefersPNG)
      {
        var externalQuantized: Data?
        if let pngquant = encoders.pngquant {
          let pngInput: Data? =
            (format == .png && targetLongest == sourceLongest && orientation == 1)
            ? data
            : encodeLosslessPNG(decoded, sourceProperties: metadata)
          if let pngInput {
            switch ExternalEncoding.quantizePNG(
              pngInput, quality: options.quality, removesMetadata: options.removesMetadata,
              pngquant: pngquant)
            {
            case .success(let quantized):
              externalQuantized = quantized
            case .failure(let failure):
              EncoderLog.fallback(.pngquant, "failed", detail: failure.description)
            }
          }
        }
        if let quantized = externalQuantized {
          let png = optimizedPNG(
            quantized, removesMetadata: options.removesMetadata, encoders: encoders)
          candidates.append(compressed(png, mime: "image/png", fileExtension: "png", image: decoded))
        } else {
          switch encodeQuantizedPNG(decoded, quality: options.quality, sourceProperties: metadata) {
          case .encoded(let png):
            let png = optimizedPNG(
              png, removesMetadata: options.removesMetadata, encoders: encoders)
            candidates.append(
              compressed(png, mime: "image/png", fileExtension: "png", image: decoded))
          case .tooManyColors:
            tooManyColors = true
          case .failed:
            break
          }
        }
      }

      let triesJPEG: Bool
      switch format {
      case _ where rules.prefersPNG: triesJPEG = false
      case .png:
        triesJPEG =
          !isTransparent && !rules.keepsFormat && (rules.pngMayBecomeJPEG || onlyJPEG)
          && options.convertsToJPEG.contains(.png)
      case .jpeg: triesJPEG = true
      case .heic, .heif, .webp, .avif, .jxl, .bmp, .tiff: triesJPEG = !isTransparent
      }
      if triesJPEG {
        guard
          let image = eightBitImage(from: decoded, knownOpaque: format == .png && !isFlattened),
          let encoded = encodeJPEG(
            image, quality: options.quality, sourceProperties: metadata, encoders: encoders)
        else {
          return (.skipped(.unreadable), traits)
        }
        candidates.append(
          compressed(encoded, mime: outputMime, fileExtension: outputExtension, image: image))
      }
    }

    guard let smallest = candidates.min(by: { $0.byteSize < $1.byteSize }) else {
      return (.skipped(tooManyColors ? .tooManyColors : .unreadable), traits)
    }
    let stayingWebP = format == .webp && wantsWebP
    if (format.compressesOnlyWhenSmaller || stayingWebP || rules.convertsOnlyWhenSmaller)
      && !rules.keepsAnySize
      && !hasEnoughSavings(
        sourceByteSize: data.count, outputByteSize: smallest.byteSize,
        requiresMinimumSavings: rules.requiresMinimumSavings)
    {
      notSmallerSize?(smallest.byteSize)
      return (.skipped(.notSmaller), traits)
    }
    return (.compressed(smallest), traits)
  }

  /// What image bytes are, as far as converting them goes.
  public struct SourceTraits: Hashable, Sendable {
    /// The format, when it is one that can be converted.
    public var format: ConvertibleFormat?
    public var isAnimated: Bool
    /// Whether any pixel is visibly transparent.
    public var isTransparent: Bool

    public init(format: ConvertibleFormat?, isAnimated: Bool = false, isTransparent: Bool = false) {
      self.format = format
      self.isAnimated = isAnimated
      self.isTransparent = isTransparent
    }
  }

  /// Nil for bytes that are not a readable image.
  public static func traits(of data: Data) -> SourceTraits? {
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard !looksLikeMarkup(data),
      let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
      let typeIdentifier = CGImageSourceGetType(source) as String?
    else { return nil }
    let frameCount = CGImageSourceGetCount(source)
    guard frameCount > 0 else { return nil }
    let format = SourceFormat(typeIdentifier: typeIdentifier)
      .flatMap { ConvertibleFormat(mime: $0.mime) }
    if frameCount > 1 { return SourceTraits(format: format, isAnimated: true) }
    guard let format else { return SourceTraits(format: nil) }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions)
      as? [CFString: Any]
    return sourceTraits(
      of: source, format: format, properties: properties, sourceOptions: sourceOptions)
  }

  /// Determines transparency for a `ConvertibleFormat`, skipping full pixel
  /// decode whenever `properties` shows no alpha channel.
  private static func sourceTraits(
    of source: CGImageSource,
    format: ConvertibleFormat,
    properties: [CFString: Any]?,
    sourceOptions: CFDictionary
  ) -> SourceTraits? {
    if let properties,
      let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
      let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
      width > 0, height > 0,
      (properties[kCGImagePropertyHasAlpha] as? Bool) != true
    {
      return SourceTraits(format: format, isTransparent: false)
    }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions) else { return nil }
    return SourceTraits(format: format, isTransparent: hasTransparentPixels(image))
  }

  /// The MIME type of JPEG, PNG, HEIC or HEIF bytes, or nil for anything
  /// else. For checking a stored object against its record.
  static func sourceMime(of data: Data) -> String? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let typeIdentifier = CGImageSourceGetType(source) as String?,
      let format = SourceFormat(typeIdentifier: typeIdentifier)
    else { return nil }
    switch format {
    case .jpeg, .png, .heic, .heif: return format.mime
    case .webp, .avif, .jxl, .bmp, .tiff: return nil
    }
  }

  /// Whether a copy of `outputByteSize` saves enough over the source: at
  /// least 10% of it and at least 20 kB, both inclusive.
  static func savesEnough(sourceByteSize: Int, outputByteSize: Int) -> Bool {
    let saved = sourceByteSize - outputByteSize
    return saved >= minimumSavedBytes && saved * 100 >= sourceByteSize * minimumSavedPercent
  }

  private static func hasEnoughSavings(
    sourceByteSize: Int, outputByteSize: Int, requiresMinimumSavings: Bool
  ) -> Bool {
    requiresMinimumSavings
      ? savesEnough(sourceByteSize: sourceByteSize, outputByteSize: outputByteSize)
      : outputByteSize < sourceByteSize
  }

  // MARK: - Formats

  enum SourceFormat: Equatable {
    case jpeg
    case heic
    case heif
    case png
    case webp
    case avif
    case jxl
    case bmp
    case tiff

    init?(typeIdentifier: String) {
      switch typeIdentifier {
      case "public.jpeg": self = .jpeg
      case "public.heic": self = .heic
      case "public.heif": self = .heif
      case "public.png": self = .png
      case "org.webmproject.webp": self = .webp
      case "public.avif", "public.avis": self = .avif
      case "public.jpeg-xl": self = .jxl
      case "com.microsoft.bmp": self = .bmp
      case "public.tiff": self = .tiff
      default: return nil
      }
    }

    var mime: String {
      switch self {
      case .jpeg: return "image/jpeg"
      case .heic: return "image/heic"
      case .heif: return "image/heif"
      case .png: return "image/png"
      case .webp: return "image/webp"
      case .avif: return "image/avif"
      case .jxl: return "image/jxl"
      case .bmp: return "image/bmp"
      case .tiff: return "image/tiff"
      }
    }

    /// Whether the compressor can write a copy in this same format.
    var canStayInFormat: Bool { self == .jpeg || self == .png || self == .webp }

    /// JPEG and PNG are copied only when it pays; a converted format only
    /// with `FormatRules.convertsOnlyWhenSmaller` (or when WebP stays WebP).
    var compressesOnlyWhenSmaller: Bool { self == .jpeg || self == .png }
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

  /// The least alpha that counts as opaque. Exported art often has a few
  /// pixels at 253 or 254, which look no different once flattened.
  static let opaqueAlpha: UInt8 = 250

  /// Whether any pixel is visibly transparent, its alpha under
  /// `opaqueAlpha`. An alpha channel that is opaque everywhere, common in
  /// screenshots, does not count.
  static func hasTransparentPixels(_ image: CGImage) -> Bool {
    nonOpaquePixels(image, stoppingAbove: 0) > 0
  }

  /// How many pixels have an alpha under `opaqueAlpha`, counting no further
  /// than one past `limit`.
  static func nonOpaquePixels(_ image: CGImage, stoppingAbove limit: Int) -> Int {
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast:
      return 0
    default:
      break
    }
    let width = image.width
    let height = image.height
    if width == 0 || height == 0 {
      return 0
    }
    var count = 0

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
              if rowPtr.load(fromByteOffset: offset + alphaOffset, as: UInt8.self) < opaqueAlpha {
                count += 1
              }
              if rowPtr.load(fromByteOffset: offset + 4 + alphaOffset, as: UInt8.self) < opaqueAlpha
              {
                count += 1
              }
              if count > limit { return count }
            }
            offset += 8
          }
          if (width & 1) != 0,
            rowPtr.load(fromByteOffset: tailOffset, as: UInt8.self) < opaqueAlpha
          {
            count += 1
            if count > limit { return count }
          }
        }
        return count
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
      return width * height
    }
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytesPerRow = context.bytesPerRow
    let bytes = pixels.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
    for row in 0..<height {
      let start = bytes + row * bytesPerRow + 3
      for column in 0..<width where start[column * 4] < opaqueAlpha {
        count += 1
        if count > limit { return count }
      }
    }
    return count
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

  /// Encodes `image` as JPEG with orientation 1, with `cjpeg` when
  /// `encoders` has it and ImageIO otherwise or when it fails. The header
  /// is ImageIO's either way: with `sourceProperties`, the source's EXIF,
  /// TIFF, IPTC and GPS fields are copied across; without, the output
  /// carries only what ImageIO always writes, including the image's color
  /// profile.
  static func encodeJPEG(
    _ image: CGImage,
    quality: CompressionQuality,
    sourceProperties: [CFString: Any]?,
    encoders: Encoders
  ) -> Data? {
    if let cjpeg = encoders.cjpeg {
      let properties = metadataProperties(
        width: image.width, height: image.height, sourceProperties: sourceProperties)
      switch ExternalEncoding.encodeJPEG(
        image, quality: quality, properties: properties, cjpeg: cjpeg)
      {
      case .success(let data):
        return data
      case .failure(let failure):
        EncoderLog.fallback(.cjpeg, "failed", detail: failure.description)
      }
    }
    return encodeJPEG(
      image,
      imageIOQuality: encoders.usesLibjpegScale ? quality.imageIOQuality : quality.jpegQuality,
      sourceProperties: sourceProperties)
  }

  /// The built-in encoder of earlier versions: ImageIO, with the
  /// percentage itself as its quality.
  static func encodeJPEG(
    _ image: CGImage,
    quality: CompressionQuality,
    sourceProperties: [CFString: Any]?
  ) -> Data? {
    encodeJPEG(image, imageIOQuality: quality.jpegQuality, sourceProperties: sourceProperties)
  }

  /// `image` as an ImageIO JPEG at `imageIOQuality` (0–1).
  static func encodeJPEG(
    _ image: CGImage,
    imageIOQuality: Double,
    sourceProperties: [CFString: Any]?
  ) -> Data? {
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, "public.jpeg" as CFString, 1, nil)
    else {
      return nil
    }

    var properties = metadataProperties(
      width: image.width, height: image.height, sourceProperties: sourceProperties)
    properties[kCGImageDestinationLossyCompressionQuality] = imageIOQuality
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    return output as Data
  }

  /// Orientation 1, plus with `sourceProperties` the source's EXIF, TIFF,
  /// IPTC and GPS fields, with the pixel size and orientation brought up to
  /// date.
  static func metadataProperties(
    width: Int, height: Int, sourceProperties: [CFString: Any]?
  ) -> [CFString: Any] {
    var properties: [CFString: Any] = [kCGImagePropertyOrientation: 1]
    if let source = sourceProperties {
      if var exif = source[kCGImagePropertyExifDictionary] as? [CFString: Any] {
        exif[kCGImagePropertyExifPixelXDimension] = width
        exif[kCGImagePropertyExifPixelYDimension] = height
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
    return properties
  }

  // MARK: - Quantized PNG

  enum QuantizedPNG: Equatable {
    case encoded(Data)
    /// The palette could not hold the image without visible change.
    case tooManyColors
    case failed
  }

  /// The least PSNR, in dB, a quantized PNG may have against its source:
  /// 50 dB at compression strength 5 down to 36 dB at 100, ~46.3 dB at the
  /// default 30. App screenshots measure about 60–70 dB and icons with
  /// gradients about 50; photos saved as PNG measure 38–45 and show banding
  /// without dithering, so they are refused at the default.
  static func minimumPSNR(for quality: CompressionQuality) -> Double {
    let range = CompressionQuality.range
    let position =
      Double(range.upperBound - quality.percent)
      / Double(range.upperBound - range.lowerBound)
    return 36 + 14 * position
  }

  /// `image` as an indexed PNG of at most 256 colors, or `.tooManyColors`
  /// when that would bring it under `minimumPSNR(for: quality)`.
  ///
  /// Alpha is kept. An RGB color profile is kept (as `sRGB` or `iCCP`);
  /// other images are drawn in sRGB. With `sourceProperties`, the same
  /// EXIF, TIFF, GPS and IPTC fields as the JPEG path are written, as `eXIf`
  /// and an XMP `iTXt` chunk.
  static func encodeQuantizedPNG(
    _ image: CGImage,
    quality: CompressionQuality,
    sourceProperties: [CFString: Any]?
  ) -> QuantizedPNG {
    let width = image.width
    let height = image.height
    let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    var space = sRGB
    if let sourceSpace = image.colorSpace, sourceSpace.model == .rgb,
      !CGColorSpaceUsesExtendedRange(sourceSpace)
    {
      space = sourceSpace
    }
    guard
      let quantized = quantizePixels(
        of: image, width: width, height: height, targetSpace: space,
        minimumPSNR: minimumPSNR(for: quality))
    else {
      return .failed
    }
    guard let result = quantized.result else {
      return .tooManyColors
    }
    space = quantized.colorSpace

    let profile: IndexedPNGWriter.ColorProfile?
    if space.name == CGColorSpace.sRGB {
      profile = .sRGB
    } else if let icc = space.copyICCData() as Data? {
      profile = .icc(icc)
    } else {
      profile = nil
    }
    let metadata = sourceProperties.map {
      pngMetadataChunks(width: width, height: height, sourceProperties: $0)
    } ?? []
    guard
      let png = IndexedPNGWriter.encode(result.image, profile: profile, metadata: metadata)
    else {
      return .failed
    }
    return .encoded(png)
  }

  /// Quantizes `image` directly from its backing bytes when it is already
  /// 8-bit premultiplied RGBA in a non-extended RGB color space, falling back
  /// to a `CGContext` redraw otherwise.
  private static func quantizePixels(
    of image: CGImage,
    width: Int,
    height: Int,
    targetSpace: CGColorSpace,
    minimumPSNR: Double
  ) -> (result: PNGQuantizer.Result?, colorSpace: CGColorSpace)? {
    guard width > 0, height > 0 else { return nil }
    let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    let byteOrder = image.bitmapInfo.intersection(.byteOrderMask)
    if let sourceSpace = image.colorSpace,
      sourceSpace.model == .rgb,
      !CGColorSpaceUsesExtendedRange(sourceSpace),
      sourceSpace.name == CGColorSpace.sRGB || sourceSpace.copyICCData() != nil,
      image.bitsPerComponent == 8,
      image.bitsPerPixel == 32,
      image.alphaInfo == .premultipliedLast,
      !image.bitmapInfo.contains(.floatComponents),
      byteOrder == .byteOrderDefault || byteOrder == .byteOrder32Big,
      let cfData = image.dataProvider?.data,
      let base = CFDataGetBytePtr(cfData)
    {
      let bytesPerRow = image.bytesPerRow
      if bytesPerRow >= width * 4,
        CFDataGetLength(cfData) >= (height - 1) * bytesPerRow + width * 4
      {
        let result = PNGQuantizer.quantize(
          pixels: base, width: width, height: height, bytesPerRow: bytesPerRow,
          minimumPSNR: minimumPSNR)
        return (result, sourceSpace)
      }
    }

    func makeContext(_ space: CGColorSpace) -> CGContext? {
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    guard let context = makeContext(targetSpace) ?? makeContext(sRGB), let pixels = context.data
    else {
      return nil
    }
    let space = context.colorSpace ?? sRGB
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    // CGContext rows run from the top, as PNG's do.
    let bytes = UnsafePointer(
      pixels.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height))
    let result = PNGQuantizer.quantize(
      pixels: bytes, width: width, height: height, bytesPerRow: context.bytesPerRow,
      minimumPSNR: minimumPSNR)
    return (result, space)
  }

  /// `png` after `oxipng -o 2` when `encoders` has it and that makes it
  /// smaller; `png` itself otherwise. Only ever given a quantized PNG: on a
  /// large true-color PNG oxipng takes seconds and hundreds of megabytes.
  static func optimizedPNG(
    _ png: Data, removesMetadata: Bool = false, encoders: Encoders
  ) -> Data {
    guard let oxipng = encoders.oxipng else { return png }
    switch ExternalEncoding.optimizePNG(png, removesMetadata: removesMetadata, oxipng: oxipng) {
    case .success(let optimized):
      return optimized ?? png
    case .failure(let failure):
      EncoderLog.fallback(.oxipng, "failed", detail: failure.description)
      return png
    }
  }

  /// Lossless ImageIO PNG encoding used to feed `pngquant` when the image was
  /// resized, rotated, or converted from another format.
  private static func encodeLosslessPNG(
    _ image: CGImage,
    sourceProperties: [CFString: Any]?
  ) -> Data? {
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, "public.png" as CFString, 1, nil)
    else {
      return nil
    }
    let properties = metadataProperties(
      width: image.width, height: image.height, sourceProperties: sourceProperties)
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    return output as Data
  }

  /// The `eXIf` and XMP `iTXt` chunks ImageIO writes for the same fields as
  /// the JPEG path, taken from a 1×1 blank PNG with EXIF pixel dimensions
  /// patched to `width` × `height`.
  static func pngMetadataChunks(
    width: Int, height: Int, sourceProperties: [CFString: Any]
  ) -> [IndexedPNGWriter.Chunk] {
    let properties = metadataProperties(
      width: width, height: height, sourceProperties: sourceProperties)
    guard properties.count > 1 else { return [] }
    let output = NSMutableData()
    guard
      let context = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
      let blank = context.makeImage(),
      let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
    else { return [] }
    CGImageDestinationAddImage(destination, blank, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return [] }
    return IndexedPNGWriter.chunks(of: output as Data).compactMap { chunk in
      switch chunk.type {
      case "eXIf":
        var patched = chunk.data
        ExternalEncoding.setExifPixelSize(in: &patched, tiffOffset: 0, width: width, height: height)
        return IndexedPNGWriter.Chunk(type: "eXIf", data: patched)
      case "iTXt":
        return chunk
      default:
        return nil
      }
    }
  }
}
