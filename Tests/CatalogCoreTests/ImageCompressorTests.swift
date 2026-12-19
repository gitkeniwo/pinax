import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import CatalogCore

/// The upload compressor: sizes, orientation, color profiles, metadata,
/// which formats are skipped and when a copy saves enough. Every image is
/// drawn in code by `CompressionFixtures`.
@Suite struct ImageCompressorTests {
  private typealias F = CompressionFixtures

  private let gps: [CFString: Any] = [
    kCGImagePropertyGPSLatitude: 52.37,
    kCGImagePropertyGPSLatitudeRef: "N",
    kCGImagePropertyGPSLongitude: 4.89,
    kCGImagePropertyGPSLongitudeRef: "E",
  ]

  /// A photo saved at full JPEG quality, so any of the three steps shrinks it.
  private func photoJPEG(
    width: Int = 800,
    height: Int = 600,
    space: CGColorSpace = F.sRGB,
    properties: [CFString: Any] = [:]
  ) throws -> Data {
    try F.jpeg(F.photo(width: width, height: height, noise: 10, space: space), properties: properties)
  }

  private func compressed(_ data: Data, _ options: CompressionOptions) throws -> CompressedImage {
    let result = CompressionFixtures.compressBuiltIn(data, options: options)
    return try #require(result.compressedImage, "expected a compressed copy, got \(result)")
  }

  // MARK: - Size

  @Test func shrinksToTheLongestEdge() throws {
    let landscape = try compressed(
      photoJPEG(width: 1200, height: 900), CompressionOptions(longestEdge: 800))
    #expect(landscape.width == 800)
    #expect(landscape.height == 600)
    #expect(landscape.sourceWidth == 1200)
    #expect(landscape.sourceHeight == 900)

    let portrait = try compressed(
      photoJPEG(width: 900, height: 1200), CompressionOptions(longestEdge: 800))
    #expect(portrait.width == 600)
    #expect(portrait.height == 800)
  }

  @Test func neverEnlarges() throws {
    let source = try photoJPEG(width: 600, height: 450)
    for edge in [2048, nil] as [Int?] {
      let image = try compressed(source, CompressionOptions(longestEdge: edge))
      #expect(image.width == 600)
      #expect(image.height == 450)
    }
  }

  // MARK: - Orientation, color, metadata

  @Test(arguments: [true, false])
  func drawsTheOrientationIntoThePixels(removesMetadata: Bool) throws {
    // Stored 800 × 600 with red on the left; orientation 6 shows it turned
    // a quarter clockwise, so the red half is on top.
    var random = F.SplitMix64(seed: 3)
    let stored = try F.image(width: 800, height: 600) { x, _ in
      let jitter = Int(random.next() % 21) - 10
      return x < 400 ? (220 + jitter, 30, 30, 255) : (30, 30, 220 + jitter, 255)
    }
    let source = try F.jpeg(stored, properties: [kCGImagePropertyOrientation: 6])

    let image = try compressed(
      source, CompressionOptions(longestEdge: nil, removesMetadata: removesMetadata))
    #expect(image.width == 600)
    #expect(image.height == 800)
    #expect(image.sourceWidth == 600)
    #expect(image.sourceHeight == 800)

    let properties = F.properties(of: image.data)
    #expect((properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
    let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
    #expect((tiff?[kCGImagePropertyTIFFOrientation] as? Int ?? 1) == 1)

    let decoded = try #require(F.decoded(image.data))
    #expect(decoded.width == 600)
    #expect(decoded.height == 800)
    let top = try #require(F.pixel(of: decoded, x: 300, y: 200))
    let bottom = try #require(F.pixel(of: decoded, x: 300, y: 600))
    #expect(top.r > 150 && top.b < 100, "top should be red, got \(top)")
    #expect(bottom.b > 150 && bottom.r < 100, "bottom should be blue, got \(bottom)")
  }

  @Test(arguments: [true, false])
  func keepsTheDisplayP3Profile(removesMetadata: Bool) throws {
    let source = try photoJPEG(space: F.displayP3)
    #expect(F.properties(of: source)[kCGImagePropertyProfileName] as? String == "Display P3")

    let image = try compressed(source, CompressionOptions(removesMetadata: removesMetadata))
    #expect(F.properties(of: image.data)[kCGImagePropertyProfileName] as? String == "Display P3")
    let decoded = try #require(F.decoded(image.data))
    #expect(decoded.colorSpace?.name == CGColorSpace.displayP3)
  }

  private func photoWithLocation() throws -> Data {
    try photoJPEG(properties: [
      kCGImagePropertyGPSDictionary: gps,
      kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifDateTimeOriginal: "2026:11:01 10:00:00"
      ],
      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test Camera"],
    ])
  }

  @Test func removingMetadataDropsLocationAndCameraFields() throws {
    let source = try photoWithLocation()
    #expect(F.properties(of: source)[kCGImagePropertyGPSDictionary] != nil)

    let image = try compressed(source, CompressionOptions(removesMetadata: true))
    let properties = F.properties(of: image.data)
    #expect(properties[kCGImagePropertyGPSDictionary] == nil)
    let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
    #expect(exif?[kCGImagePropertyExifDateTimeOriginal] == nil)
    let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
    #expect(tiff?[kCGImagePropertyTIFFMake] == nil)
  }

  @Test func keepingMetadataCopiesLocationAndCameraFields() throws {
    let image = try compressed(
      photoWithLocation(), CompressionOptions(longestEdge: 400, removesMetadata: false))
    let properties = F.properties(of: image.data)
    let location = try #require(properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])
    #expect((location[kCGImagePropertyGPSLatitude] as? Double).map { abs($0 - 52.37) < 0.001 } == true)
    #expect(location[kCGImagePropertyGPSLatitudeRef] as? String == "N")
    let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
    #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:11:01 10:00:00")
    #expect(exif[kCGImagePropertyExifPixelXDimension] as? Int == 400)
    let tiff = try #require(properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
    #expect(tiff[kCGImagePropertyTIFFMake] as? String == "Test Camera")
  }

  @Test func convertsSixteenBitAndCMYKToEightBitRGB() throws {
    let photo = try F.photo(width: 600, height: 400, noise: 10)

    let sixteenBit = try F.png(F.redrawn(photo, bitsPerComponent: 16, space: F.sRGB))
    #expect(F.decoded(sixteenBit)?.bitsPerComponent == 16)
    let fromSixteen = try #require(
      F.decoded(compressed(sixteenBit, CompressionOptions(longestEdge: nil)).data))
    #expect(fromSixteen.bitsPerComponent == 8)
    #expect(fromSixteen.colorSpace?.model == .rgb)

    let cmyk = try F.jpeg(
      F.redrawn(photo, bitsPerComponent: 8, space: CGColorSpaceCreateDeviceCMYK()))
    #expect(F.decoded(cmyk)?.colorSpace?.model == .cmyk)
    let fromCMYK = try #require(
      F.decoded(compressed(cmyk, CompressionOptions(longestEdge: nil)).data))
    #expect(fromCMYK.bitsPerComponent == 8)
    #expect(fromCMYK.colorSpace?.model == .rgb)
  }

  // MARK: - Formats

  @Test func refusesAPhotoPNGWithOneTransparentPixel() throws {
    // Transparent, so JPEG is not tried; a photo, so the palette is refused.
    let image = try F.photo(width: 400, height: 300, noise: 10, alphaInfo: .premultipliedLast) {
      x, y in x == 17 && y == 23 ? 0 : 255
    }
    let result = CompressionFixtures.compressBuiltIn(try F.png(image), options: .default)
    #expect(result == .skipped(.tooManyColors))
  }

  @Test func convertsAnOpaquePNGToJPEG() throws {
    // An alpha channel that is opaque everywhere, as many screenshots have.
    let image = try F.photo(width: 800, height: 600, noise: 10, alphaInfo: .premultipliedLast)
    let source = try F.png(image)
    let stored = try #require(F.decoded(source))
    #expect([.last, .premultipliedLast, .first, .premultipliedFirst].contains(stored.alphaInfo))

    let copy = try compressed(source, .default)
    #expect(copy.mime == "image/jpeg")
    #expect(copy.fileExtension == "jpg")
    #expect(copy.sourceMime == "image/png")
    #expect(copy.sourceByteSize == source.count)
    #expect(copy.byteSize < source.count)
    #expect(F.properties(of: copy.data)[kCGImagePropertyJFIFDictionary] != nil)
  }

  @Test func leavesAScreenshotPNGThatWouldNotShrink() throws {
    // Already tiny: the indexed copy cannot save 20 kB.
    let source = try F.png(F.screenshot(width: 480, height: 300))
    #expect(CompressionFixtures.compressBuiltIn(source, options: .default) == .skipped(.notSmaller))
    let unresized = CompressionOptions(longestEdge: nil, quality: 62)
    #expect(CompressionFixtures.compressBuiltIn(source, options: unresized) == .skipped(.notSmaller))
  }

  @Test func leavesAJPEGThatWouldNotShrink() throws {
    let source = try F.jpeg(F.photo(width: 800, height: 600, noise: 10), quality: 0.5)
    let options = CompressionOptions(longestEdge: nil, quality: 30)
    #expect(CompressionFixtures.compressBuiltIn(source, options: options) == .skipped(.notSmaller))
  }

  @Test(.enabled(if: CompressionFixtures.canEncodeHEIC))
  func alwaysConvertsHEICEvenWhenItSavesNothing() throws {
    let source = try F.heic(F.photo(width: 64, height: 64, noise: 0))
    #expect(source.count < ImageCompressor.minimumSavedBytes)

    let copy = try compressed(source, .default)
    #expect(copy.mime == "image/jpeg")
    #expect(copy.fileExtension == "jpg")
    #expect(copy.sourceMime == "image/heic")
    #expect(!ImageCompressor.savesEnough(sourceByteSize: source.count, outputByteSize: copy.byteSize))
    #expect(CGImageSourceGetType(CGImageSourceCreateWithData(copy.data as CFData, nil)!) as String?
      == "public.jpeg")
  }

  @Test func skipsAnimatedGIF() throws {
    let red = try F.image(width: 64, height: 64) { _, _ in (220, 30, 30, 255) }
    let blue = try F.image(width: 64, height: 64) { _, _ in (30, 30, 220, 255) }
    let source = try F.gif([red, blue])
    #expect(CompressionFixtures.compressBuiltIn(source, options: .default) == .skipped(.animated))
  }

  @Test func skipsStillGIFAndSVG() throws {
    let still = try F.gif([F.image(width: 64, height: 64) { _, _ in (30, 30, 220, 255) }])
    #expect(CompressionFixtures.compressBuiltIn(still, options: .default) == .skipped(.unsupportedFormat))

    let svg = Data(
      #"<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"/>"#
        .utf8)
    #expect(CompressionFixtures.compressBuiltIn(svg, options: .default) == .skipped(.unsupportedFormat))
  }

  @Test func reportsBytesThatAreNotAnImage() {
    #expect(CompressionFixtures.compressBuiltIn(Data(), options: .default) == .skipped(.unreadable))
    let noise = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    #expect(CompressionFixtures.compressBuiltIn(noise, options: .default) == .skipped(.unreadable))
  }

  // MARK: - Quality and threshold

  @Test func qualityStepsGetSmallerInOrder() throws {
    let source = try photoJPEG()
    let sizes = try ([30, 43, 64] as [CompressionQuality]).map {
      try compressed(source, CompressionOptions(longestEdge: nil, quality: $0)).byteSize
    }
    #expect(sizes[0] > sizes[1])
    #expect(sizes[1] > sizes[2])
    #expect(
      ([5, 30, 43, 62, 64, 70, 100] as [CompressionQuality]).map(\.jpegQuality)
        == [0.95, 0.85, 0.75, 0.60, 0.58, 0.54, 0.18])
  }

  @Test func aCopyMustSaveTenPercent() {
    #expect(ImageCompressor.savesEnough(sourceByteSize: 1_000_000, outputByteSize: 900_000))
    #expect(!ImageCompressor.savesEnough(sourceByteSize: 1_000_000, outputByteSize: 900_001))
  }

  @Test func aCopyMustSaveTwentyKilobytes() {
    #expect(ImageCompressor.savesEnough(sourceByteSize: 100_000, outputByteSize: 80_000))
    #expect(!ImageCompressor.savesEnough(sourceByteSize: 100_000, outputByteSize: 80_001))
    #expect(!ImageCompressor.savesEnough(sourceByteSize: 50_000, outputByteSize: 60_000))
  }

  @Test func requiresMinimumSavingsFalseAcceptsAnySmallerCopy() throws {
    // A small photo JPEG where savings are under 20 KB / 10%.
    let source = try F.jpeg(F.photo(width: 200, height: 150, noise: 10), quality: 0.85)
    #expect(source.count < ImageCompressor.minimumSavedBytes)

    let options = CompressionOptions(longestEdge: nil, quality: 30)
    #expect(
      CompressionFixtures.compressBuiltIn(source, options: options) == .skipped(.notSmaller))

    var rules = ImageCompressor.FormatRules.default
    rules.requiresMinimumSavings = false
    let small = try #require(
      CompressionFixtures.compressBuiltIn(
        source, options: options, rules: rules, notSmallerSize: nil
      ).compressedImage)
    #expect(small.byteSize < source.count)
  }

  // MARK: - Options

  @Test func fingerprintIsStable() {
    #expect(
      CompressionOptions.default
        == CompressionOptions(longestEdge: 2048, quality: 30, removesMetadata: true))
    #expect(
      CompressionOptions.default.fingerprint == "v2-e2048-s30-m1-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions(longestEdge: nil, quality: 64, removesMetadata: false).fingerprint
        == "v2-enone-s64-m0-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions(longestEdge: 3840, quality: 43).fingerprint
        == "v2-e3840-s43-m1-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions(outputFormat: .webp).fingerprint
        == "v2-e2048-s30-m1-cheic.jxl.bmp.tiff.png-owebp")

    var all = Set<String>()
    for edge in [1600, 2048, 2560, 3840, nil] as [Int?] {
      for quality in [30, 43, 64] as [CompressionQuality] {
        for removes in [true, false] {
          for outputFormat in CompressionOutputFormat.allCases {
            all.insert(
              CompressionOptions(
                longestEdge: edge, quality: quality, removesMetadata: removes,
                outputFormat: outputFormat
              ).fingerprint)
          }
        }
      }
    }
    #expect(all.count == 60)
  }

  @Test func outputFormatCodableCompatibility() throws {
    let webpOptions = CompressionOptions(quality: 64, outputFormat: .webp)
    let encoded = try JSONEncoder().encode(webpOptions)
    let decoded = try JSONDecoder().decode(CompressionOptions.self, from: encoded)
    #expect(decoded == webpOptions)

    // Missing outputFormat in legacy JSON defaults to .automatic.
    let legacyJSON = Data(
      #"{"longestEdge":2048,"quality":30,"removesMetadata":true}"#.utf8)
    let decodedLegacy = try JSONDecoder().decode(CompressionOptions.self, from: legacyJSON)
    #expect(decodedLegacy.outputFormat == .automatic)
  }

  @Test("Compression strength is 5 to 100; presets and legacy names map cleanly")
  func qualityPercentages() throws {
    #expect(CompressionQuality.default.percent == 30)
    #expect(CompressionOptions.default.quality == 30)
    #expect(CompressionQuality.ticks == [30, 64])
    #expect(CompressionQuality(parsing: "normal")?.percent == 30)
    #expect(CompressionQuality(parsing: "Aggressive")?.percent == 64)
    #expect(CompressionQuality(parsing: "high")?.percent == 30)
    #expect(CompressionQuality(parsing: "Medium")?.percent == 43)
    #expect(CompressionQuality(parsing: "small")?.percent == 62)
    #expect(CompressionQuality(parsing: "5")?.percent == 5)
    #expect(CompressionQuality(parsing: "100")?.percent == 100)
    #expect(CompressionQuality(parsing: "4") == nil)
    #expect(CompressionQuality(parsing: "101") == nil)
    #expect(CompressionQuality(parsing: "30.5") == nil)
    #expect(CompressionQuality(parsing: "huge") == nil)
    #expect(CompressionQuality(json: NSNumber(value: 50))?.percent == 50)
    #expect(CompressionQuality(json: NSNumber(value: 0.7)) == nil)
    #expect(CompressionQuality(json: "small")?.percent == 62)
    #expect(CompressionQuality(json: NSNumber(value: 4)) == nil)
    #expect(CompressionQuality(1).percent == 5 && CompressionQuality(500).percent == 100)
    #expect(CompressionQuality(30).description == "30%")

    // Legacy 40..100 quality migration.
    #expect(CompressionQuality.fromLegacyQuality(100).percent == 5)
    #expect(CompressionQuality.fromLegacyQuality(95).percent == 5)
    #expect(CompressionQuality.fromLegacyQuality(85).percent == 30)
    #expect(CompressionQuality.fromLegacyQuality(75).percent == 43)
    #expect(CompressionQuality.fromLegacyQuality(60).percent == 62)
    #expect(CompressionQuality.fromLegacyQuality(40).percent == 78)

    // Compression curves.
    #expect(CompressionQuality(30).jpegMaxQuality == 85)
    #expect(CompressionQuality(64).jpegMaxQuality == 58)
    #expect(CompressionQuality(70).jpegMaxQuality == 54)
    #expect(CompressionQuality(100).jpegMaxQuality == 18)
    #expect(CompressionQuality(5).jpegMaxQuality == 95)

    #expect(CompressionQuality(30).pngQuantMaxQuality == 100)
    #expect(CompressionQuality(30).pngQuantQuality == "0-100")
    #expect(CompressionQuality(100).pngQuantQuality == "0-25")
    #expect(CompressionQuality(30).pngQuantSpeed == 4)
    #expect(CompressionQuality(45).pngQuantSpeed == 3)
    #expect(CompressionQuality(70).pngQuantSpeed == 2)
    #expect(CompressionQuality(90).pngQuantSpeed == 1)
    #expect(CompressionQuality(79).pngQuantColors == nil)
    #expect(CompressionQuality(80).pngQuantColors == 224)
    #expect(CompressionQuality(100).pngQuantColors == 64)

    #expect(CompressionQuality(30).webpQuality == 60)
    #expect(CompressionQuality(70).webpQuality == 40)
    #expect(CompressionQuality(100).webpQuality == 15)
    #expect(CompressionQuality(69).webpMethod == 4)
    #expect(CompressionQuality(70).webpMethod == 6)

    // Codable writes a number and reads a number or a named preset.
    #expect(
      String(decoding: try JSONEncoder().encode([CompressionQuality(50)]), as: UTF8.self) == "[50]")
    let decoded = try JSONDecoder().decode(
      [CompressionQuality].self, from: Data(#"[50, "high", "aggressive", "small"]"#.utf8))
    #expect(decoded.map(\.percent) == [50, 30, 64, 62])
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode([CompressionQuality].self, from: Data("[4]".utf8))
    }
  }

  @Test("Legacy fingerprints remain distinct from v2 fingerprints")
  func legacyFingerprints() {
    #expect(
      CompressionOptions.normalizedFingerprint("e2048-qhigh-m1")
        == "e2048-q30-m1-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions.normalizedFingerprint("enone-qmedium-m0")
        == "enone-q43-m0-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions.normalizedFingerprint("e3840-qsmall-m1")
        == "e3840-q62-m1-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions.normalizedFingerprint("e2048-q72-m1")
        == "e2048-q72-m1-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions.normalizedFingerprint("e2048-qhuge-m1")
        == "e2048-qhuge-m1-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions.normalizedFingerprint("e2048-qhigh-m1")
        != CompressionOptions.default.fingerprint)
  }

  @Test("A few pixels just short of opaque do not keep a PNG from becoming a JPEG")
  func nearlyOpaquePNGBecomesJPEG() throws {
    func convert(alpha: Int) throws -> CompressionResult {
      let image = try F.photo(width: 400, height: 300, noise: 2, alphaInfo: .premultipliedLast) {
        x, y in (y == 150 && (x == 10 || x == 11)) ? alpha : 255
      }
      var rules = ImageCompressor.FormatRules.default
      rules.prefersJPEG = true
      rules.keepsAnySize = true
      return ImageCompressor.compress(
        try F.png(image), options: CompressionOptions(longestEdge: nil, quality: 75),
        rules: rules, encoders: .builtIn, notSmallerSize: nil)
    }
    guard case .compressed(let nearly) = try convert(alpha: 253) else {
      Issue.record("Not compressed")
      return
    }
    #expect(nearly.mime == "image/jpeg")
    if case .compressed(let transparent) = try convert(alpha: 200) {
      #expect(transparent.mime == "image/png")
    }
  }

  // MARK: - Fast paths

  @Test("Opaque PNG single-decode and 8-bit fast-path match standard compression semantics across pixel layouts")
  func opaquePNGAndPixelLayoutFastPaths() throws {
    // 1. Unscaled opaque 8-bit RGBA PNG (hits single-decode reuse + 8-bit RGB fast path).
    let opaqueImage = try F.photo(width: 801, height: 601, noise: 12, alphaInfo: .premultipliedLast)
    let opaquePNG = try F.png(opaqueImage)
    let unscaled = try compressed(opaquePNG, CompressionOptions(longestEdge: nil, quality: 75))
    #expect(unscaled.width == 801)
    #expect(unscaled.height == 601)
    #expect(unscaled.sourceMime == "image/png")

    // 2. Odd-width PNG with a single non-opaque trailing pixel at (width - 1, height - 1).
    let tailTransparent = try F.photo(width: 401, height: 301, noise: 10, alphaInfo: .premultipliedLast) {
      x, y in (x == 400 && y == 300) ? 200 : 255
    }
    #expect(
      CompressionFixtures.compressBuiltIn(try F.png(tailTransparent), options: .default)
        == .skipped(.tooManyColors))

    // 3. Direct BGRA (premultipliedFirst + byteOrder32Little) CGImage alpha inspection.
    let width = 33
    let height = 17
    let bgraInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let ctxOpaque = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: F.sRGB, bitmapInfo: bgraInfo))
    ctxOpaque.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
    ctxOpaque.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let bgraOpaque = try #require(ctxOpaque.makeImage())
    #expect(!ImageCompressor.hasTransparentPixels(bgraOpaque))

    let ctxTailAlpha = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: F.sRGB, bitmapInfo: bgraInfo))
    ctxTailAlpha.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
    ctxTailAlpha.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if let raw = ctxTailAlpha.data?.assumingMemoryBound(to: UInt8.self) {
      // BGRA little-endian puts alpha at byte offset 3.
      raw[(height - 1) * ctxTailAlpha.bytesPerRow + (width - 1) * 4 + 3] = 200
    }
    let bgraTransparent = try #require(ctxTailAlpha.makeImage())
    #expect(ImageCompressor.hasTransparentPixels(bgraTransparent))

    // 4. Display P3 unscaled opaque PNG preserves Display P3 profile via 8-bit fast path.
    let p3Photo = try F.photo(width: 800, height: 600, noise: 10, space: F.displayP3, alphaInfo: .premultipliedLast)
    let p3PNG = try F.png(p3Photo)
    let p3Copy = try compressed(p3PNG, CompressionOptions(longestEdge: nil, quality: 75))
    let decodedP3 = try #require(F.decoded(p3Copy.data))
    #expect(decodedP3.colorSpace?.name == CGColorSpace.displayP3)
  }

  @Test("HasAlpha fast-path skips full decode for opaque images while preserving traits and downscaling")
  func hasAlphaFastPathAndCompressWithTraits() throws {
    // 1. Opaque RGB PNG (no alpha channel -> HasAlpha omitted) with and without downscale + orientation.
    let photo = try F.photo(width: 900, height: 600, noise: 12, alphaInfo: .noneSkipLast)
    let opaquePNG = try F.encode([photo], type: "public.png", properties: [kCGImagePropertyOrientation: 6])
    #expect(ImageCompressor.traits(of: opaquePNG) == .init(format: .png, isTransparent: false))
    let scaledOpaque = try compressed(
      opaquePNG, CompressionOptions(longestEdge: 600, quality: 80, encoders: .builtIn))
    #expect(scaledOpaque.width == 400 && scaledOpaque.height == 600)
    #expect(scaledOpaque.sourceWidth == 600 && scaledOpaque.sourceHeight == 900)
    #expect(scaledOpaque.mime == "image/jpeg")

    // 2. Opaque TIFF & BMP (no alpha channel).
    let tiff = try F.encode([photo], type: "public.tiff")
    let bmp = try F.encode([photo], type: "com.microsoft.bmp")
    #expect(ImageCompressor.traits(of: tiff) == .init(format: .tiff, isTransparent: false))
    #expect(ImageCompressor.traits(of: bmp) == .init(format: .bmp, isTransparent: false))

    // 3. Opaque HEIC (no alpha channel) when supported.
    if F.canEncodeHEIC {
      let heic = try F.heic(photo)
      #expect(ImageCompressor.traits(of: heic) == .init(format: .heic, isTransparent: false))
      let heicResult = ImageCompressor.compressWithTraits(
        heic, options: CompressionOptions(longestEdge: 600, encoders: .builtIn))
      #expect(heicResult.traits == .init(format: .heic, isTransparent: false))
      #expect(heicResult.result.compressedImage?.mime == "image/jpeg")
    }

    // 4. Transparent PNG downscaled (releases fullImage before creating thumbnail).
    let iconPNG = try F.png(try F.icon(size: 600))
    #expect(ImageCompressor.traits(of: iconPNG) == .init(format: .png, isTransparent: true))
    let iconResult = ImageCompressor.compressWithTraits(
      iconPNG, options: CompressionOptions(longestEdge: 300, encoders: .builtIn))
    #expect(iconResult.traits == .init(format: .png, isTransparent: true))
    #expect(iconResult.result.compressedImage?.width == 300)
    #expect(iconResult.result.compressedImage?.height == 300)
    #expect(iconResult.result.compressedImage?.mime == "image/png")

    // 5. Skipped unsupported format (TIFF excluded from convertsToJPEG) still yields traits.
    let keptTiff = ImageCompressor.compressWithTraits(
      tiff, options: CompressionOptions(convertsToJPEG: [], encoders: .builtIn))
    #expect(keptTiff.result == .skipped(.unsupportedFormat))
    #expect(keptTiff.traits == .init(format: .tiff, isTransparent: false))

    // 6. JPEG, animated GIF, and SVG traits via compressWithTraits match traits(of:).
    let jpeg = try photoJPEG(width: 200, height: 150)
    #expect(
      ImageCompressor.compressWithTraits(jpeg, options: CompressionOptions(encoders: .builtIn)).traits
        == ImageCompressor.traits(of: jpeg))
    let frame = try F.image(width: 32, height: 32) { _, _ in (200, 50, 50, 255) }
    let gif = try F.gif([frame, frame])
    let gifRes = ImageCompressor.compressWithTraits(gif, options: CompressionOptions(encoders: .builtIn))
    #expect(gifRes.result == .skipped(.animated))
    #expect(gifRes.traits == ImageCompressor.traits(of: gif))
    let svg = Data("<svg/>".utf8)
    let svgRes = ImageCompressor.compressWithTraits(svg, options: CompressionOptions(encoders: .builtIn))
    #expect(svgRes.result == .skipped(.unsupportedFormat))
    #expect(svgRes.traits == nil)
  }

  // MARK: - HasAlpha shortcut

  enum AlphaSource: String, CaseIterable, CustomTestStringConvertible {
    case pngRGBA, pngGrayAlpha, pngIndexedTRNS, tiffAlpha, heicAlpha, bmp32Alpha, gifTransparentIndex

    var testDescription: String { rawValue }
  }

  /// A 64 × 64 image whose left quarter is fully transparent.
  private func transparentRGBA() throws -> CGImage {
    try F.image(width: 64, height: 64, alphaInfo: .premultipliedLast) { x, y in
      x < 16 ? (0, 0, 0, 0) : (200 + x % 40, 40 + y, 90, 255)
    }
  }

  private func grayAlphaImage() throws -> CGImage {
    let width = 64, height = 64
    var bytes = [UInt8](repeating: 0, count: width * height * 2)
    for y in 0..<height {
      for x in 0..<width {
        let o = (y * width + x) * 2
        let alpha: UInt8 = x < 16 ? 0 : 255
        bytes[o] = x < 16 ? 0 : UInt8(80 + (x + y) % 100)
        bytes[o + 1] = alpha
      }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return try #require(
      CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 16,
        bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
  }

  private func indexedTRNSPNG() throws -> Data {
    let width = 64, height = 64
    let palette: [IndexedImage.Color] = [
      .init(r: 0, g: 0, b: 0, a: 0), .init(r: 220, g: 30, b: 30, a: 255),
      .init(r: 30, g: 30, b: 220, a: 255),
    ]
    var indices = [UInt8]()
    for y in 0..<height {
      for x in 0..<width { indices.append(x < 16 ? 0 : (y < 32 ? 1 : 2)) }
    }
    let image = IndexedImage(width: width, height: height, palette: palette, indices: indices)
    return try #require(IndexedPNGWriter.encode(image, profile: .sRGB))
  }

  private func alphaSourceData(_ kind: AlphaSource) throws -> Data? {
    switch kind {
    case .pngRGBA: return try F.png(transparentRGBA())
    case .pngGrayAlpha: return try F.png(grayAlphaImage())
    case .pngIndexedTRNS: return try indexedTRNSPNG()
    case .tiffAlpha: return try F.encode([transparentRGBA()], type: "public.tiff")
    case .heicAlpha:
      guard F.canEncodeHEIC else { return nil }
      return try F.heic(transparentRGBA())
    case .bmp32Alpha: return try F.encode([transparentRGBA()], type: "com.microsoft.bmp")
    case .gifTransparentIndex: return try F.gif([transparentRGBA()])
    }
  }

  @Test(arguments: AlphaSource.allCases)
  func transparentSourcesAreNeverTreatedAsOpaque(_ kind: AlphaSource) throws {
    guard let data = try alphaSourceData(kind) else { return }  // no HEIC encoder here
    let properties = F.properties(of: data)
    #expect(properties[kCGImagePropertyHasAlpha] as? Bool == true, "\(kind): ImageIO omitted HasAlpha")

    if kind == .gifTransparentIndex {
      // GIF is not a convertible format: never decoded for traits, never turned into JPEG.
      #expect(properties[kCGImagePropertyHasAlpha] as? Bool == true)
      #expect(ImageCompressor.traits(of: data) == .init(format: nil))
      #expect(
        ImageCompressor.compressWithTraits(data, options: CompressionOptions(encoders: .builtIn)).result
          == .skipped(.unsupportedFormat))
      return
    }
    let traits = try #require(ImageCompressor.traits(of: data))
    #expect(traits.isTransparent, "\(kind): traits(of:) read a transparent image as opaque")

    let outcome = ImageCompressor.compressWithTraits(
      data, options: CompressionOptions(longestEdge: nil, encoders: .builtIn))
    #expect(outcome.traits?.isTransparent == true, "\(kind): compress read it as opaque")
    if let copy = outcome.result.compressedImage {
      #expect(copy.mime != "image/jpeg", "\(kind): transparency lost to JPEG")
    }
  }

  @Test func alphaChannelWithOnlyOpaquePixelsReadsOpaque() throws {
    let image = try F.image(width: 64, height: 64, alphaInfo: .premultipliedLast) { x, y in
      (200 + x % 40, 40 + y, 90, 255)
    }
    let data = try F.png(image)
    #expect(F.properties(of: data)[kCGImagePropertyHasAlpha] as? Bool == true)
    #expect(ImageCompressor.traits(of: data) == .init(format: .png, isTransparent: false))
  }
}
