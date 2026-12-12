import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import CatalogCore

/// The external encoders: finding them, falling back to ImageIO, and the
/// copies mozjpeg and oxipng write. The tests that run them are skipped on
/// a machine without both.
@Suite struct ExternalEncoderTests {
  private typealias F = CompressionFixtures

  static let toolsFound = ExternalTool.cjpeg.location != nil && ExternalTool.oxipng.location != nil

  private static let external = ImageCompressor.Encoders(
    cjpeg: ExternalTool.cjpeg.location, oxipng: ExternalTool.oxipng.location,
    usesLibjpegScale: true)

  private let gps: [CFString: Any] = [
    kCGImagePropertyGPSLatitude: 52.37,
    kCGImagePropertyGPSLatitudeRef: "N",
    kCGImagePropertyGPSLongitude: 4.89,
    kCGImagePropertyGPSLongitudeRef: "E",
  ]

  private func photoJPEG(
    width: Int = 800, height: Int = 600, space: CGColorSpace = F.sRGB,
    properties: [CFString: Any] = [:]
  ) throws -> Data {
    try F.jpeg(F.photo(width: width, height: height, noise: 10, space: space), properties: properties)
  }

  private func compressed(
    _ data: Data, _ options: CompressionOptions, encoders: ImageCompressor.Encoders
  ) throws -> CompressedImage {
    let result = ImageCompressor.compress(
      data, options: options, encoders: encoders, notSmallerSize: nil)
    return try #require(result.compressedImage, "expected a compressed copy, got \(result)")
  }

  /// Whether a JPEG is progressive (SOF2), as mozjpeg writes by default and
  /// ImageIO does not.
  private func isProgressive(_ jpeg: Data) -> Bool {
    guard let (_, end) = ExternalEncoding.leadingSegments(of: jpeg) else { return false }
    let bytes = [UInt8](jpeg)
    var offset = end
    while offset + 4 <= bytes.count, bytes[offset] == 0xFF {
      let marker = bytes[offset + 1]
      if marker == 0xC2 { return true }
      if marker == 0xC0 || marker == 0xDA { return false }
      offset += 2 + (Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3]))
    }
    return false
  }

  // MARK: - Finding the tools

  @Test func environmentVariableComesFirstAndAlone() {
    let tool = ExternalTool.cjpeg
    let everything: (String) -> Bool = { _ in true }
    #expect(
      tool.locate(environment: ["PINAX_CJPEG": "/x/cjpeg"], isExecutable: everything)?.path
        == "/x/cjpeg")
    // Set to something that is not there: not used, and nothing else tried.
    #expect(
      tool.locate(
        environment: ["PINAX_CJPEG": "/missing"], isExecutable: { $0 != "/missing" }) == nil)
    // Empty counts as not set.
    #expect(
      tool.locate(
        environment: ["PINAX_CJPEG": ""], bundleURL: URL(fileURLWithPath: "/A.app"),
        executableURL: nil, isExecutable: everything)?.path == "/A.app/Contents/Helpers/cjpeg")
  }

  @Test func searchOrderAfterTheEnvironment() {
    let app = ExternalTool.oxipng.candidatePaths(
      bundleURL: URL(fileURLWithPath: "/Applications/Pinax.app"),
      executableURL: URL(fileURLWithPath: "/Applications/Pinax.app/Contents/MacOS/Pinax"))
    #expect(
      app == [
        "/Applications/Pinax.app/Contents/Helpers/oxipng",
        "/Applications/Pinax.app/Contents/MacOS/oxipng",
        "/Applications/Pinax.app/Contents/libexec/pinax/oxipng",
        "/opt/homebrew/bin/oxipng",
        "/usr/local/bin/oxipng",
      ])

    let cli = ExternalTool.cjpeg.candidatePaths(
      bundleURL: URL(fileURLWithPath: "/opt/pinax/bin"),
      executableURL: URL(fileURLWithPath: "/opt/pinax/bin/pinax"))
    #expect(
      cli == [
        "/opt/pinax/bin/cjpeg",
        "/opt/pinax/libexec/pinax/cjpeg",
        "/opt/homebrew/opt/mozjpeg/bin/cjpeg",
        "/usr/local/opt/mozjpeg/bin/cjpeg",
      ])

    let found = ExternalTool.cjpeg.locate(
      environment: [:], bundleURL: URL(fileURLWithPath: "/opt/pinax/bin"),
      executableURL: URL(fileURLWithPath: "/opt/pinax/bin/pinax"),
      isExecutable: { $0.hasPrefix("/opt/pinax/libexec") || $0.hasPrefix("/opt/homebrew") })
    #expect(found?.path == "/opt/pinax/libexec/pinax/cjpeg")
  }

  // MARK: - Quality scale

  @Test func imageIOQualityIsThirtyLower() {
    #expect(CompressionQuality(85).imageIOQuality == 0.55)
    #expect(CompressionQuality(75).imageIOQuality == 0.45)
    #expect(CompressionQuality(100).imageIOQuality == 0.70)
    #expect(CompressionQuality(40).imageIOQuality == 0.10)
  }

  // MARK: - Falling back

  @Test func missingOrFailingEncoderFallsBackToImageIO() throws {
    let source = try photoJPEG()
    let options = CompressionOptions(longestEdge: nil, quality: 85)
    let builtIn = try compressed(source, options, encoders: .builtIn)
    let missing = ImageCompressor.Encoders(cjpeg: nil, oxipng: nil, usesLibjpegScale: true)
    let failing = ImageCompressor.Encoders(
      cjpeg: URL(fileURLWithPath: "/usr/bin/false"), oxipng: nil, usesLibjpegScale: true)
    // Exits 0 but writes back the PPM it was given: not a JPEG.
    let wrongOutput = ImageCompressor.Encoders(
      cjpeg: URL(fileURLWithPath: "/bin/cat"), oxipng: nil, usesLibjpegScale: true)
    let unstartable = ImageCompressor.Encoders(
      cjpeg: URL(fileURLWithPath: "/nonexistent/cjpeg"), oxipng: nil, usesLibjpegScale: true)
    let expected = try compressed(source, options, encoders: missing)
    // ImageIO at 0.55 rather than 0.85: a smaller copy.
    #expect(!isProgressive(expected.data))
    #expect(expected.byteSize < builtIn.byteSize)
    for encoders in [failing, wrongOutput, unstartable] {
      let same = try compressed(source, options, encoders: encoders).data == expected.data
      #expect(same, "\(encoders)")
    }
  }

  @Test func failingOxipngKeepsTheQuantizedPNG() throws {
    let source = try F.png(F.appScreenshot(width: 600, height: 400))
    let options = CompressionOptions(longestEdge: nil)
    let builtIn = try compressed(source, options, encoders: .builtIn)
    let failing = ImageCompressor.Encoders(
      cjpeg: nil, oxipng: URL(fileURLWithPath: "/usr/bin/false"), usesLibjpegScale: false)
    let same = try compressed(source, options, encoders: failing).data == builtIn.data
    #expect(same)
  }

  @Test func builtInOptionUsesTheEarlierImageIOEncoder() throws {
    let source = try photoJPEG()
    let options = CompressionOptions(longestEdge: nil, encoders: .builtIn)
    let viaOption = ImageCompressor.compress(source, options: options)
    let viaEncoders = try compressed(source, options, encoders: .builtIn)
    let same = viaOption.compressedImage?.data == viaEncoders.data
    #expect(same)
    #expect(!isProgressive(viaEncoders.data))
  }

  @Test func encodersAreNotStoredNorFingerprinted() throws {
    let automatic = CompressionOptions(quality: 70)
    var builtIn = automatic
    builtIn.encoders = .builtIn
    #expect(automatic.fingerprint == builtIn.fingerprint)
    let json = try JSONEncoder().encode(builtIn)
    #expect(!String(decoding: json, as: UTF8.self).contains("encoders"))
    #expect(try JSONDecoder().decode(CompressionOptions.self, from: json).encoders == .automatic)
  }

  // MARK: - Running processes

  @Test func atMostTwoProcessesRunAtOnce() async throws {
    let sleeper = URL(fileURLWithPath: "/bin/sh")
    let start = Date()
    try await withThrowingTaskGroup(of: Data.self) { group in
      for index in 0..<6 {
        group.addTask {
          try ExternalProcess.run(sleeper, arguments: ["-c", "sleep 0.3; cat"]) { write in
            _ = Array("\(index)".utf8).withUnsafeBytes(write)
          }.get()
        }
      }
      var outputs: [String] = []
      for try await output in group { outputs.append(String(decoding: output, as: UTF8.self)) }
      #expect(outputs.sorted() == (0..<6).map(String.init))
    }
    // Six runs of 0.3 s, two at a time: at least three rounds.
    #expect(Date().timeIntervalSince(start) >= 0.85)
  }

  @Test func largeInputAndOutputDoNotStall() throws {
    let size = 8 << 20
    let input = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let output = try ExternalProcess.run(URL(fileURLWithPath: "/bin/cat"), arguments: []) {
      write in
      _ = input.withUnsafeBytes(write)
    }.get()
    let same = output == input
    #expect(same)
  }

  // MARK: - mozjpeg

  @Test(.enabled(if: toolsFound)) func jpegIsWrittenByMozjpeg() throws {
    let source = try photoJPEG(width: 1200, height: 900)
    let copy = try compressed(source, CompressionOptions(longestEdge: 1000), encoders: Self.external)
    #expect(isProgressive(copy.data))
    #expect(copy.width == 1000 && copy.height == 750)
    let decoded = try #require(F.decoded(copy.data))
    #expect(decoded.width == 1000 && decoded.height == 750)

    // About the same quality as ImageIO at 30 lower, and smaller.
    let fallback = try compressed(
      source, CompressionOptions(longestEdge: 1000),
      encoders: .init(cjpeg: nil, oxipng: nil, usesLibjpegScale: true))
    #expect(copy.byteSize < fallback.byteSize)
  }

  @Test(.enabled(if: toolsFound)) func sameInputGivesTheSameBytes() throws {
    let jpeg = try photoJPEG(width: 1000, height: 700, properties: [kCGImagePropertyGPSDictionary: gps])
    let png = try F.png(F.appScreenshot(width: 800, height: 500))
    let photoPNG = try F.png(F.photo(width: 700, height: 500, noise: 4))
    for (source, keepsMetadata) in [(jpeg, true), (jpeg, false), (png, false), (photoPNG, false)] {
      let options = CompressionOptions(longestEdge: nil, removesMetadata: !keepsMetadata)
      let first = ImageCompressor.compress(source, options: options)
      let second = ImageCompressor.compress(source, options: options)
      let same = first == second
      #expect(same)
      #expect(first.compressedImage != nil, "\(first.skipReason.map { "\($0)" } ?? "")")
    }
  }

  @Test(.enabled(if: toolsFound)) func colorProfileAndOrientationMatchImageIO() throws {
    // Stored sideways, shown upright: orientation 6.
    let properties: [CFString: Any] = [
      kCGImagePropertyOrientation: 6,
      kCGImagePropertyGPSDictionary: gps,
      kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:05:01 10:00:00"],
      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Pinax Test Camera"],
    ]
    let source = try photoJPEG(width: 900, height: 600, space: F.displayP3, properties: properties)

    for removesMetadata in [true, false] {
      let options = CompressionOptions(longestEdge: nil, removesMetadata: removesMetadata)
      let mozjpeg = try compressed(source, options, encoders: Self.external)
      let imageIO = try compressed(
        source, options, encoders: .init(cjpeg: nil, oxipng: nil, usesLibjpegScale: true))
      #expect(isProgressive(mozjpeg.data) && !isProgressive(imageIO.data))
      #expect(mozjpeg.width == 600 && mozjpeg.height == 900)

      let read = F.properties(of: mozjpeg.data)
      let expected = F.properties(of: imageIO.data)
      #expect(read[kCGImagePropertyProfileName] as? String == "Display P3")
      #expect((read[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1 == 1)
      #expect((read[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 600)
      for key in [
        kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary,
        kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
        kCGImagePropertyJFIFDictionary,
      ] {
        // mozjpeg writes progressive JPEG, which the JFIF reading reports.
        let mine = (read[key] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary
        mine?.removeObject(forKey: kCGImagePropertyJFIFIsProgressive)
        let theirs = expected[key] as? NSDictionary
        #expect(mine.map { $0 as NSDictionary } == theirs, "\(key) removesMetadata \(removesMetadata)")
      }
      let exif = read[kCGImagePropertyExifDictionary] as? [CFString: Any]
      #expect((exif?[kCGImagePropertyExifPixelXDimension] as? NSNumber)?.intValue == 600)
      #expect((exif?[kCGImagePropertyExifPixelYDimension] as? NSNumber)?.intValue == 900)
      if removesMetadata {
        #expect(read[kCGImagePropertyGPSDictionary] == nil)
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] == nil)
      } else {
        #expect(read[kCGImagePropertyGPSDictionary] != nil)
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:05:01 10:00:00")
      }
    }
  }

  @Test(.enabled(if: toolsFound)) func grayStaysGray() throws {
    let gray = try F.redrawn(
      F.photo(width: 600, height: 400, noise: 8), bitsPerComponent: 8,
      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!)
    let source = try F.jpeg(gray)
    let copy = try compressed(source, CompressionOptions(longestEdge: nil), encoders: Self.external)
    #expect(isProgressive(copy.data))
    let read = F.properties(of: copy.data)
    #expect(read[kCGImagePropertyColorModel] as? String == "Gray")
  }

  // MARK: - oxipng

  @Test(.enabled(if: toolsFound)) func oxipngIsLosslessAndKeepsChunks() throws {
    let screenshot = try F.appScreenshot(width: 900, height: 600)
    let p3 = try F.redrawn(screenshot, bitsPerComponent: 8, space: F.displayP3)
    let source = try F.encode(
      [p3], type: "public.png", properties: [kCGImagePropertyGPSDictionary: gps])
    for removesMetadata in [true, false] {
      let options = CompressionOptions(longestEdge: nil, removesMetadata: removesMetadata)
      let quantized = try compressed(
        source, options, encoders: .init(cjpeg: nil, oxipng: nil, usesLibjpegScale: true))
      let optimized = try compressed(source, options, encoders: Self.external)
      #expect(optimized.mime == "image/png" && quantized.mime == "image/png")
      #expect(optimized.byteSize <= quantized.byteSize)

      let read = F.properties(of: optimized.data)
      #expect(read[kCGImagePropertyProfileName] as? String == "Display P3")
      #expect((read[kCGImagePropertyGPSDictionary] != nil) == !removesMetadata)

      let a = try #require(F.decoded(optimized.data))
      let b = try #require(F.decoded(quantized.data))
      let samePixels = rgba(a) == rgba(b)
      #expect(samePixels)
    }
  }

  private func rgba(_ image: CGImage) -> [UInt8] {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { buffer in
      let context = CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: F.displayP3,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return bytes
  }
}
