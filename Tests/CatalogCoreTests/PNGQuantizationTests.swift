import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import CatalogCore

/// PNG to indexed PNG: the quantizer, the writer and how the compressor
/// chooses between a palette PNG, JPEG and the original.
@Suite struct PNGQuantizationTests {
  private typealias F = CompressionFixtures

  private func compress(
    _ data: Data, _ options: CompressionOptions = CompressionOptions(longestEdge: nil),
    rules: ImageCompressor.FormatRules = .default
  ) -> CompressionResult {
    CompressionFixtures.compressBuiltIn(data, options: options, rules: rules, notSmallerSize: nil)
  }

  /// IHDR's bit depth and color type.
  private func header(of png: Data) -> (bitDepth: UInt8, colorType: UInt8)? {
    guard let ihdr = IndexedPNGWriter.chunks(of: png).first, ihdr.type == "IHDR" else {
      return nil
    }
    let bytes = [UInt8](ihdr.data)
    return (bytes[8], bytes[9])
  }

  private func paletteSize(of png: Data) -> Int? {
    IndexedPNGWriter.chunks(of: png).first { $0.type == "PLTE" }.map { $0.data.count / 3 }
  }

  /// Every alpha value of `image`, drawn in sRGB.
  private func alphas(of image: CGImage) throws -> [UInt8] {
    let context = try #require(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: F.sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = try #require(context.data).bindMemory(
      to: UInt8.self, capacity: image.width * image.height * 4)
    return (0..<(image.width * image.height)).map { bytes[$0 * 4 + 3] }
  }

  @Test func shrinksAnAppScreenshotByMoreThanFortyPercent() throws {
    let source = try F.png(F.appScreenshot(width: 1440, height: 900))
    let copy = try #require(compress(source).compressedImage)
    #expect(copy.mime == "image/png")
    #expect(copy.fileExtension == "png")
    #expect(copy.sourceMime == "image/png")
    #expect(copy.byteSize * 100 <= source.count * 60, "\(source.count) → \(copy.byteSize)")
    #expect(header(of: copy.data)?.colorType == 3)
    #expect((paletteSize(of: copy.data) ?? 999) <= 256)

    let decoded = try #require(F.decoded(copy.data))
    #expect(decoded.width == 1440 && decoded.height == 900)
    #expect(decoded.colorSpace?.model == .indexed)
    // An sRGB source is tagged sRGB.
    #expect(IndexedPNGWriter.chunks(of: copy.data).contains { $0.type == "sRGB" })
  }

  @Test func keepsAFewColorImageExactlyAtTheSmallestBitDepth() throws {
    let image = try F.screenshot(width: 1440, height: 900)
    let copy = try #require(compress(try F.png(image)).compressedImage)
    #expect(header(of: copy.data)?.bitDepth == 4)
    let decoded = try #require(F.decoded(copy.data))
    for (x, y) in [(5, 5), (700, 20), (1430, 890), (400, 600)] {
      let expected = try #require(F.pixel(of: image, x: x, y: y))
      let actual = try #require(F.pixel(of: decoded, x: x, y: y))
      #expect(expected == actual)
    }
  }

  @Test func keepsTheAlphaOfAnIcon() throws {
    let source = try F.png(F.icon(size: 1024))
    let copy = try #require(compress(source).compressedImage)
    #expect(copy.mime == "image/png")
    #expect(copy.width == 1024 && copy.height == 1024)
    #expect(IndexedPNGWriter.chunks(of: copy.data).contains { $0.type == "tRNS" })

    let decoded = try #require(F.decoded(copy.data))
    #expect(decoded.width == 1024 && decoded.height == 1024)
    let values = try alphas(of: decoded)
    #expect(values[0] == 0, "a corner stays clear")
    #expect(values[512 * 1024 + 512] == 255, "the middle stays opaque")
    #expect(values.contains { $0 > 0 && $0 < 255 }, "the shadow stays translucent")
  }

  @Test func refusesAPhotoSavedAsPNGWhenItMustStayPNG() throws {
    let source = try F.png(F.photo(width: 800, height: 600, noise: 10))
    #expect(compress(source, rules: .keepFormat) == .skipped(.tooManyColors))
    var noJPEG = ImageCompressor.FormatRules.default
    noJPEG.pngMayBecomeJPEG = false
    #expect(compress(source, rules: noJPEG) == .skipped(.tooManyColors))
    // Allowed to, it becomes JPEG as before.
    #expect(compress(source).compressedImage?.mime == "image/jpeg")
  }

  @Test func neverTurnsAPNGIntoJPEGWhenKeepingTheFormat() throws {
    let sources = [
      try F.png(F.appScreenshot(width: 1440, height: 900)),
      try F.png(F.photo(width: 800, height: 600, noise: 2)),
      try F.png(F.photo(width: 800, height: 600, noise: 10, alphaInfo: .premultipliedLast)),
    ]
    for source in sources {
      for quality in [40, 85, 100] {
        let result = compress(
          source, CompressionOptions(longestEdge: nil, quality: CompressionQuality(quality)),
          rules: .keepFormat)
        if let copy = result.compressedImage {
          #expect(copy.mime == "image/png")
        }
      }
    }
    if F.canEncodeHEIC {
      let heic = try F.heic(F.photo(width: 400, height: 300))
      #expect(compress(heic, rules: .keepFormat) == .skipped(.unsupportedFormat))
    }
  }

  @Test func aStricterQualityRefusesMore() {
    #expect(ImageCompressor.minimumPSNR(for: 40) == 36)
    #expect(ImageCompressor.minimumPSNR(for: 100) == 50)
    #expect(ImageCompressor.minimumPSNR(for: 60) < ImageCompressor.minimumPSNR(for: 85))
  }

  @Test func scalesDownAndKeepsTheProfileAndMetadata() throws {
    let image = try F.appScreenshot(width: 1440, height: 900)
    let gps: [CFString: Any] = [
      kCGImagePropertyGPSLatitude: 52.37, kCGImagePropertyGPSLatitudeRef: "N",
    ]
    let source = try F.encode(
      [F.redrawn(image, bitsPerComponent: 8, space: F.displayP3)], type: "public.png",
      properties: [kCGImagePropertyGPSDictionary: gps])

    let kept = try #require(
      compress(source, CompressionOptions(longestEdge: 720, removesMetadata: false))
        .compressedImage)
    #expect(kept.mime == "image/png")
    #expect(kept.width == 720 && kept.height == 450)
    let decoded = try #require(F.decoded(kept.data))
    #expect(decoded.colorSpace?.baseColorSpace?.name == CGColorSpace.displayP3)
    #expect(F.properties(of: kept.data)[kCGImagePropertyGPSDictionary] != nil)

    let stripped = try #require(
      compress(source, CompressionOptions(longestEdge: 720)).compressedImage)
    #expect(F.properties(of: stripped.data)[kCGImagePropertyGPSDictionary] == nil)
    #expect(IndexedPNGWriter.chunks(of: stripped.data).contains { $0.type == "iCCP" })
  }

  @Test func preservesEXIFDimensionsAndXMPMetadataWithAndWithoutDownscaling() throws {
    let image = try F.appScreenshot(width: 1200, height: 800)
    let gps: [CFString: Any] = [
      kCGImagePropertyGPSLatitude: 52.37,
      kCGImagePropertyGPSLatitudeRef: "N",
      kCGImagePropertyGPSLongitude: 4.89,
      kCGImagePropertyGPSLongitudeRef: "E",
    ]
    let exifInput: [CFString: Any] = [
      kCGImagePropertyExifDateTimeOriginal: "2026:11:01 10:00:00",
      kCGImagePropertyExifUserComment: "pinax-png-metadata",
      kCGImagePropertyExifPixelXDimension: 1200,
      kCGImagePropertyExifPixelYDimension: 800,
    ]
    let tiffInput: [CFString: Any] = [
      kCGImagePropertyTIFFMake: "Pinax Test Camera",
      kCGImagePropertyTIFFOrientation: 1,
    ]
    let iptcInput: [CFString: Any] = [
      kCGImagePropertyIPTCCaptionAbstract: "PNG metadata check",
      kCGImagePropertyIPTCCopyrightNotice: "Copyright 2026 Pinax",
    ]
    let source = try F.encode(
      [image], type: "public.png",
      properties: [
        kCGImagePropertyExifDictionary: exifInput,
        kCGImagePropertyTIFFDictionary: tiffInput,
        kCGImagePropertyGPSDictionary: gps,
        kCGImagePropertyIPTCDictionary: iptcInput,
      ])

    for (longestEdge, expectedWidth, expectedHeight) in [
      (nil as Int?, 1200, 800),
      (600 as Int?, 600, 400),
    ] {
      let options = CompressionOptions(
        longestEdge: longestEdge, removesMetadata: false, convertsToJPEG: [])
      let copy = try #require(compress(source, options).compressedImage)
      #expect(copy.mime == "image/png")
      #expect(copy.width == expectedWidth)
      #expect(copy.height == expectedHeight)

      let chunks = IndexedPNGWriter.chunks(of: copy.data)
      let exifChunk = try #require(chunks.first { $0.type == "eXIf" })
      let itxtChunk = try #require(chunks.first { $0.type == "iTXt" })
      let xmp = String(decoding: itxtChunk.data, as: UTF8.self)
      #expect(xmp.contains("<exif:PixelXDimension>\(expectedWidth)</exif:PixelXDimension>"))
      #expect(xmp.contains("<exif:PixelYDimension>\(expectedHeight)</exif:PixelYDimension>"))

      let outputProps = F.properties(of: copy.data)
      let outputExif = try #require(outputProps[kCGImagePropertyExifDictionary] as? [CFString: Any])
      #expect((outputExif[kCGImagePropertyExifPixelXDimension] as? NSNumber)?.intValue == expectedWidth)
      #expect((outputExif[kCGImagePropertyExifPixelYDimension] as? NSNumber)?.intValue == expectedHeight)
      #expect(outputExif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:11:01 10:00:00")
      #expect(outputExif[kCGImagePropertyExifUserComment] as? String == "pinax-png-metadata")

      let outputGPS = try #require(outputProps[kCGImagePropertyGPSDictionary] as? [CFString: Any])
      #expect((outputGPS[kCGImagePropertyGPSLatitude] as? Double).map { abs($0 - 52.37) < 0.001 } == true)
      #expect(outputGPS[kCGImagePropertyGPSLatitudeRef] as? String == "N")
      #expect((outputGPS[kCGImagePropertyGPSLongitude] as? Double).map { abs($0 - 4.89) < 0.001 } == true)
      #expect(outputGPS[kCGImagePropertyGPSLongitudeRef] as? String == "E")

      let outputTIFF = try #require(outputProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
      #expect(outputTIFF[kCGImagePropertyTIFFMake] as? String == "Pinax Test Camera")
      #expect((outputTIFF[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue == 1)

      let outputIPTC = try #require(outputProps[kCGImagePropertyIPTCDictionary] as? [CFString: Any])
      #expect(outputIPTC[kCGImagePropertyIPTCCaptionAbstract] as? String == "PNG metadata check")
      #expect(outputIPTC[kCGImagePropertyIPTCCopyrightNotice] as? String == "Copyright 2026 Pinax")

      // Compare pngMetadataChunks directly against a full-size blank PNG encoded via ImageIO.
      let sourceProps = F.properties(of: source)
      let expectedProps = ImageCompressor.metadataProperties(
        width: expectedWidth, height: expectedHeight, sourceProperties: sourceProps)
      let referenceOutput = NSMutableData()
      let blankContext = try #require(
        CGContext(
          data: nil, width: expectedWidth, height: expectedHeight, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
      let blankImage = try #require(blankContext.makeImage())
      let destination = try #require(
        CGImageDestinationCreateWithData(referenceOutput, "public.png" as CFString, 1, nil))
      CGImageDestinationAddImage(destination, blankImage, expectedProps as CFDictionary)
      #expect(CGImageDestinationFinalize(destination))
      let referenceChunks = IndexedPNGWriter.chunks(of: referenceOutput as Data).filter {
        $0.type == "eXIf" || $0.type == "iTXt"
      }
      #expect([exifChunk, itxtChunk] == referenceChunks)
    }

    // GPS-only / IPTC-only sources (without input EXIF dict) must also patch synthesized eXIf dimensions.
    let gpsOnlyChunks = ImageCompressor.pngMetadataChunks(
      width: 640, height: 480, sourceProperties: [kCGImagePropertyGPSDictionary: gps])
    let gpsProps = ImageCompressor.metadataProperties(
      width: 640, height: 480, sourceProperties: [kCGImagePropertyGPSDictionary: gps])
    let gpsRefOutput = NSMutableData()
    let gpsCtx = try #require(
      CGContext(
        data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    let gpsBlank = try #require(gpsCtx.makeImage())
    let gpsDest = try #require(
      CGImageDestinationCreateWithData(gpsRefOutput, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(gpsDest, gpsBlank, gpsProps as CFDictionary)
    #expect(CGImageDestinationFinalize(gpsDest))
    let gpsRefChunks = IndexedPNGWriter.chunks(of: gpsRefOutput as Data).filter {
      $0.type == "eXIf" || $0.type == "iTXt"
    }
    #expect(gpsOnlyChunks == gpsRefChunks)
  }

  @Test func encodeQuantizedPNGDirectFastPathMatchesRedrawn() throws {
    for space in [F.sRGB, F.displayP3] {
      let width = 127
      let height = 97
      // Intentionally padded bytesPerRow (> width * 4) so row-stride handling is exercised.
      let paddedBytesPerRow = width * 4 + 32
      let directContext = try #require(
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: paddedBytesPerRow, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      directContext.clear(CGRect(x: 0, y: 0, width: width, height: height))
      directContext.setFillColor(
        CGColor(colorSpace: space, components: [0.15, 0.55, 0.78, 0.7])!)
      directContext.fill(CGRect(x: 12, y: 18, width: 70, height: 55))
      directContext.setFillColor(
        CGColor(colorSpace: space, components: [0.90, 0.30, 0.20, 1.0])!)
      directContext.fill(CGRect(x: 40, y: 30, width: 45, height: 40))
      let directImage = try #require(directContext.makeImage())

      // Non-fast-path layout (premultipliedFirst + byteOrder32Little) forces the CGContext copy path.
      let fallbackContext = try #require(
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: space,
          bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue))
      fallbackContext.setBlendMode(.copy)
      fallbackContext.draw(directImage, in: CGRect(x: 0, y: 0, width: width, height: height))
      let fallbackImage = try #require(fallbackContext.makeImage())

      let directResult = ImageCompressor.encodeQuantizedPNG(
        directImage, quality: .default, sourceProperties: nil)
      let fallbackResult = ImageCompressor.encodeQuantizedPNG(
        fallbackImage, quality: .default, sourceProperties: nil)
      #expect(directResult == fallbackResult)
      guard case .encoded(let bytes) = directResult else {
        Issue.record("Expected encoded PNG")
        return
      }
      let decoded = try #require(F.decoded(bytes))
      #expect(decoded.width == width && decoded.height == height)
    }
  }
}
