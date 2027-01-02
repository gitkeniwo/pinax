import CoreGraphics
import Foundation
import ImageIO
import Testing
import os

@testable import CatalogCore

/// The external encoders: finding them, falling back to ImageIO, and the
/// copies mozjpeg and oxipng write. The tests that run them are skipped on
/// a machine without both.
@Suite struct ExternalEncoderTests {
  private typealias F = CompressionFixtures

  static let toolsFound = ExternalTool.cjpeg.location != nil && ExternalTool.oxipng.location != nil
  static let cwebpFound = ExternalTool.cwebp.location != nil

  private static let external = ImageCompressor.Encoders(
    cjpeg: ExternalTool.cjpeg.location,
    jpegoptim: ExternalTool.jpegoptim.location,
    oxipng: ExternalTool.oxipng.location,
    pngquant: ExternalTool.pngquant.location,
    cwebp: ExternalTool.cwebp.location,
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

    for (tool, envKey) in [
      (ExternalTool.jpegoptim, "PINAX_JPEGOPTIM"),
      (ExternalTool.pngquant, "PINAX_PNGQUANT"),
      (ExternalTool.cwebp, "PINAX_CWEBP"),
    ] {
      #expect(
        tool.locate(environment: [envKey: "/custom/\(tool.rawValue)"], isExecutable: { _ in true })?
          .path == "/custom/\(tool.rawValue)")
      let paths = tool.candidatePaths(
        bundleURL: URL(fileURLWithPath: "/Applications/Pinax.app"),
        executableURL: URL(fileURLWithPath: "/Applications/Pinax.app/Contents/MacOS/Pinax"))
      #expect(paths.contains("/opt/homebrew/bin/\(tool.rawValue)"))
      #expect(paths.contains("/usr/local/bin/\(tool.rawValue)"))
      #expect(paths.contains("/Applications/Pinax.app/Contents/Helpers/\(tool.rawValue)"))
      #expect(paths.contains("/Applications/Pinax.app/Contents/libexec/pinax/\(tool.rawValue)"))
    }
  }

  // MARK: - Quality scale

  @Test func imageIOQualityIsThirtyLower() {
    #expect(CompressionQuality(30).imageIOQuality == 0.55)
    #expect(CompressionQuality(43).imageIOQuality == 0.45)
    #expect(CompressionQuality(5).imageIOQuality == 0.65)
    #expect(CompressionQuality(100).imageIOQuality == 0.10)
  }

  // MARK: - Falling back

  @Test func missingOrFailingEncoderFallsBackToImageIO() throws {
    let source = try photoJPEG()
    let options = CompressionOptions(longestEdge: nil, quality: 30)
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

  @Test func atMostTwoGeneralProcessesRunAtOnce() async throws {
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

  @Test func jpegoptimLaneRunsFourAtOnceBesideAFullGeneralLane() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-lanes-\(UUID().uuidString)")
    let running = folder.appendingPathComponent("running")
    try FileManager.default.createDirectory(at: running, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    // Holds a general slot until `release` exists.
    let blocker = """
      cd "$0" && touch "blocker-$$" || exit 1
      i=0; while [ ! -e release ]; do i=$((i+1)); [ $i -gt 600 ] && exit 1; sleep 0.05; done
      """
    // Reports how many run beside it, and ends only once four have met.
    let member = """
      cd "$0" && touch "running/$$" || exit 1
      count=$(ls running | wc -l); [ $count -ge 4 ] && touch four
      i=0; while [ ! -e four ]; do i=$((i+1)); [ $i -gt 400 ] && exit 1; sleep 0.05; done
      sleep 0.2; rm "running/$$"; echo $count
      """
    // All on plain threads: while the slots are held, other tests may fill
    // both the cooperative pool and the dispatch pool waiting for them.
    @Sendable func start(
      _ script: String, _ lane: ExternalProcess.Lane, in group: DispatchGroup,
      output: @escaping @Sendable (String) -> Void
    ) {
      group.enter()
      Thread.detachNewThread {
        defer { group.leave() }
        let result = ExternalProcess.run(
          URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, folder.path], lane: lane
        ) { _ in }
        let text = String(decoding: (try? result.get()) ?? Data("failed".utf8), as: UTF8.self)
        output(text.trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }

    let (held, counts, blocked) = await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        let blockers = DispatchGroup()
        let members = DispatchGroup()
        let blocked = OSAllocatedUnfairLock(initialState: [String]())
        let counts = OSAllocatedUnfairLock(initialState: [String]())
        for _ in 0..<2 {
          start(blocker, .general, in: blockers) { text in blocked.withLock { $0.append(text) } }
        }
        var held = 0
        for _ in 0..<600 where held < 2 {
          Thread.sleep(forTimeInterval: 0.05)
          held = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("blocker-") }.count
        }
        for _ in 0..<6 {
          start(member, .jpegoptim, in: members) { text in counts.withLock { $0.append(text) } }
        }
        members.wait()
        FileManager.default.createFile(
          atPath: folder.appendingPathComponent("release").path, contents: nil)
        blockers.wait()
        continuation.resume(
          returning: (held, counts.withLock { $0 }, blocked.withLock { $0 }))
      }
    }
    #expect(held == 2)
    #expect(blocked == ["", ""])
    let numbers = counts.compactMap { Int($0) }
    #expect(numbers.count == 6, "\(counts)")
    #expect(numbers.max() == 4, "\(counts)")
  }

  @Test func onlyTheDecodePathWaitsForTheDecodeGate() throws {
    let source = try photoJPEG(width: 400, height: 300)
    let gate = DispatchSemaphore(value: 0)

    /// Compresses on a thread of its own; signalled when it returns.
    func start(_ encoders: ImageCompressor.Encoders) -> DispatchSemaphore {
      let done = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        _ = ImageCompressor.compress(
          source, options: CompressionOptions(longestEdge: nil), encoders: encoders,
          decodeGate: gate, notSmallerSize: nil)
        done.signal()
      }
      return done
    }

    // A stand-in jpegoptim hands the JPEG back: the fast path, no gate.
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-gate-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appendingPathComponent("jpegoptim")
    try "#!/bin/sh\ncat\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let fast = start(
      .init(cjpeg: nil, jpegoptim: script, oxipng: nil, usesLibjpegScale: true))
    #expect(fast.wait(timeout: .now() + 30) == .success)

    // Without it the bitmap is decoded, which waits for a slot and gives it
    // back.
    let decoding = start(.builtIn)
    #expect(decoding.wait(timeout: .now() + 0.3) == .timedOut)
    gate.signal()
    #expect(decoding.wait(timeout: .now() + 30) == .success)
    #expect(gate.wait(timeout: .now()) == .success)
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
    let oxipngOnly = ImageCompressor.Encoders(
      cjpeg: nil, oxipng: ExternalTool.oxipng.location, usesLibjpegScale: true)
    for removesMetadata in [true, false] {
      let options = CompressionOptions(longestEdge: nil, removesMetadata: removesMetadata)
      let quantized = try compressed(
        source, options, encoders: .init(cjpeg: nil, oxipng: nil, usesLibjpegScale: true))
      let optimized = try compressed(source, options, encoders: oxipngOnly)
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

  @Test(.enabled(if: ExternalTool.pngquant.location != nil))
  func pngquantPreservesDisplayP3AndRespectsMetadata() throws {
    let screenshot = try F.appScreenshot(width: 900, height: 600)
    let p3 = try F.redrawn(screenshot, bitsPerComponent: 8, space: F.displayP3)
    let source = try F.encode(
      [p3], type: "public.png", properties: [kCGImagePropertyGPSDictionary: gps])
    let pngquantAndOxipng = ImageCompressor.Encoders(
      cjpeg: nil, oxipng: ExternalTool.oxipng.location,
      pngquant: ExternalTool.pngquant.location, usesLibjpegScale: true)
    for removesMetadata in [true, false] {
      let options = CompressionOptions(longestEdge: nil, removesMetadata: removesMetadata)
      let copy = try compressed(source, options, encoders: pngquantAndOxipng)
      #expect(copy.mime == "image/png")
      #expect(copy.byteSize < source.count)
      let read = F.properties(of: copy.data)
      #expect(read[kCGImagePropertyProfileName] as? String == "Display P3")
      #expect((read[kCGImagePropertyGPSDictionary] != nil) == !removesMetadata)
    }
  }

  // MARK: - cwebp

  @Test(.enabled(if: cwebpFound)) func webpEncodesOpaqueTransparentAndDisplayP3() throws {
    let cwebpOnly = ImageCompressor.Encoders(
      cjpeg: nil, oxipng: nil, cwebp: ExternalTool.cwebp.location, usesLibjpegScale: true)

    // Opaque JPEG -> WebP via CompressionOptions.outputFormat = .webp
    let jpeg = try photoJPEG(width: 800, height: 600)
    let webpFromJPEG = try compressed(
      jpeg, CompressionOptions(longestEdge: nil, outputFormat: .webp), encoders: cwebpOnly)
    #expect(webpFromJPEG.mime == "image/webp")
    #expect(webpFromJPEG.fileExtension == "webp")
    #expect(webpFromJPEG.width == 800 && webpFromJPEG.height == 600)
    #expect(webpFromJPEG.byteSize < jpeg.count)

    // Transparent PNG -> WebP preserving transparency
    let transparentPhoto = try F.photo(
      width: 600, height: 400, noise: 10, alphaInfo: .premultipliedLast
    ) { x, y in x < 100 && y < 100 ? 0 : 255 }
    let iconPNG = try F.png(transparentPhoto)
    let webpFromPNG = try compressed(
      iconPNG, CompressionOptions(longestEdge: nil, outputFormat: .webp), encoders: cwebpOnly)
    #expect(webpFromPNG.mime == "image/webp")
    let decodedIcon = try #require(F.decoded(webpFromPNG.data))
    #expect(ImageCompressor.hasTransparentPixels(decodedIcon))

    // Display P3 image -> WebP preserving Display P3 ICC profile
    let p3JPEG = try photoJPEG(width: 600, height: 400, space: F.displayP3)
    let webpP3 = try compressed(
      p3JPEG, CompressionOptions(longestEdge: nil, outputFormat: .webp), encoders: cwebpOnly)
    #expect(F.properties(of: webpP3.data)[kCGImagePropertyProfileName] as? String == "Display P3")
    let decodedP3 = try #require(F.decoded(webpP3.data))
    #expect(decodedP3.colorSpace?.name == CGColorSpace.displayP3)

    // FormatRules.prefersWebP converts even with outputFormat == .automatic
    var prefersWebP = ImageCompressor.FormatRules.default
    prefersWebP.prefersWebP = true
    let viaRules = ImageCompressor.compress(
      jpeg, options: CompressionOptions(longestEdge: nil),
      rules: prefersWebP, encoders: cwebpOnly, notSmallerSize: nil)
    #expect(viaRules.compressedImage?.mime == "image/webp")

    // WebP staying WebP applies savings rule (requiresMinimumSavings true vs false)
    let highQWebP = try compressed(
      jpeg, CompressionOptions(longestEdge: nil, quality: 5, outputFormat: .webp),
      encoders: cwebpOnly).data
    var keepSmallSavings = ImageCompressor.FormatRules.keepFormat
    keepSmallSavings.requiresMinimumSavings = false
    let recompressed = ImageCompressor.compress(
      highQWebP, options: CompressionOptions(longestEdge: nil, quality: 64),
      rules: keepSmallSavings, encoders: cwebpOnly, notSmallerSize: nil)
    let shrunkWebP = try #require(recompressed.compressedImage)
    #expect(shrunkWebP.mime == "image/webp")
    #expect(shrunkWebP.byteSize < highQWebP.count)
  }

  @Test func missingCwebpSkipsWebPOutputCleanly() throws {
    let noWebP = ImageCompressor.Encoders(
      cjpeg: nil, oxipng: nil, cwebp: nil, usesLibjpegScale: true)
    let jpeg = try photoJPEG(width: 400, height: 300)
    #expect(
      ImageCompressor.compress(
        jpeg, options: CompressionOptions(longestEdge: nil, outputFormat: .webp),
        encoders: noWebP, notSmallerSize: nil) == .skipped(.unsupportedFormat))
  }

  // MARK: - jpegoptim, pngquant, oxipng metadata flags (mock scripts)

  @Test func jpegoptimFlagsAndFastPathFallback() throws {
    let source = try photoJPEG(width: 400, height: 300)
    let smaller = try F.jpeg(F.photo(width: 400, height: 300, noise: 10), quality: 0.3)
    #expect(smaller.count < source.count)

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-jpegoptim-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let argsFile = tempDir.appendingPathComponent("args.txt")
    let payloadFile = tempDir.appendingPathComponent("out.jpg")
    try smaller.write(to: payloadFile)

    let script = tempDir.appendingPathComponent("jpegoptim")
    try """
    #!/bin/sh
    printf '%s\n' "$@" > "\(argsFile.path)"
    cat > /dev/null
    cat "\(payloadFile.path)"
    """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    let encoders = ImageCompressor.Encoders(
      cjpeg: nil, jpegoptim: script, oxipng: nil, usesLibjpegScale: true)

    var rules = ImageCompressor.FormatRules.default
    rules.requiresMinimumSavings = false

    let stripped = try #require(
      ImageCompressor.compress(
        source, options: CompressionOptions(longestEdge: nil, quality: 30, removesMetadata: true),
        rules: rules, encoders: encoders, notSmallerSize: nil
      ).compressedImage)
    #expect(stripped.data == smaller)
    let stripArgs = try String(contentsOf: argsFile, encoding: .utf8)
      .split(separator: "\n").map(String.init)
    #expect(stripArgs == [
      "--stdin", "--stdout", "--force", "--max", "85", "--auto-mode",
      "--strip-com", "--strip-exif", "--strip-iptc", "--strip-xmp",
    ])

    _ = ImageCompressor.compress(
      source, options: CompressionOptions(longestEdge: nil, quality: 64, removesMetadata: false),
      rules: rules, encoders: encoders, notSmallerSize: nil)
    let keepArgs = try String(contentsOf: argsFile, encoding: .utf8)
      .split(separator: "\n").map(String.init)
    #expect(keepArgs == [
      "--stdin", "--stdout", "--force", "--max", "58", "--auto-mode", "--keep-all",
    ])

    // From 256 KB on, progressive only, unless the quality is low. Bytes
    // after the image's end set the size exactly.
    for (size, strength, max, mode) in [
      (262_143, 64, "58", "--auto-mode"), (262_144, 64, "58", "--all-progressive"),
      (262_144, 100, "18", "--auto-mode"),
    ] as [(Int, CompressionQuality, String, String)] {
      let padded = source + Data(count: size - source.count)
      _ = ImageCompressor.compress(
        padded,
        options: CompressionOptions(longestEdge: nil, quality: strength, removesMetadata: false),
        rules: rules, encoders: encoders, notSmallerSize: nil)
      let args = try String(contentsOf: argsFile, encoding: .utf8)
        .split(separator: "\n").map(String.init)
      #expect(args == ["--stdin", "--stdout", "--force", "--max", max, mode, "--keep-all"])
    }

    // Failing jpegoptim falls back to ImageIO.
    let failing = ImageCompressor.Encoders(
      cjpeg: nil, jpegoptim: URL(fileURLWithPath: "/usr/bin/false"), oxipng: nil,
      usesLibjpegScale: true)
    let fallback = try compressed(
      source, CompressionOptions(longestEdge: nil, quality: 30), encoders: failing)
    #expect(fallback.mime == "image/jpeg")
    #expect(fallback.width == 400 && fallback.height == 300)
  }

  @Test func pngquantFlagsAndOxipngStripSafe() throws {
    let source = try F.png(F.appScreenshot(width: 600, height: 400))
    guard
      case .encoded(let quantizedData) = ImageCompressor.encodeQuantizedPNG(
        try #require(F.decoded(source)), quality: 30, sourceProperties: nil)
    else {
      Issue.record("Expected quantized PNG")
      return
    }

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-pngquant-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let pqArgsFile = tempDir.appendingPathComponent("pq-args.txt")
    let oxiArgsFile = tempDir.appendingPathComponent("oxi-args.txt")
    let payloadFile = tempDir.appendingPathComponent("out.png")
    try quantizedData.write(to: payloadFile)

    let pqScript = tempDir.appendingPathComponent("pngquant")
    try """
    #!/bin/sh
    printf '%s\n' "$@" > "\(pqArgsFile.path)"
    cat > /dev/null
    cat "\(payloadFile.path)"
    """.write(to: pqScript, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pqScript.path)

    let oxiScript = tempDir.appendingPathComponent("oxipng")
    try """
    #!/bin/sh
    printf '%s\n' "$@" > "\(oxiArgsFile.path)"
    cat
    """.write(to: oxiScript, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oxiScript.path)

    let encoders = ImageCompressor.Encoders(
      cjpeg: nil, oxipng: oxiScript, pngquant: pqScript, usesLibjpegScale: true)
    var rules = ImageCompressor.FormatRules.keepFormat
    rules.requiresMinimumSavings = false

    let res = try #require(
      ImageCompressor.compress(
        source, options: CompressionOptions(longestEdge: nil, quality: 85, removesMetadata: true),
        rules: rules, encoders: encoders, notSmallerSize: nil
      ).compressedImage)
    #expect(res.mime == "image/png")

    let pqArgs = try String(contentsOf: pqArgsFile, encoding: .utf8)
      .split(separator: "\n").map(String.init)
    #expect(pqArgs == ["--force", "--speed", "1", "--quality", "0-41", "184", "-"])

    let oxiArgs = try String(contentsOf: oxiArgsFile, encoding: .utf8)
      .split(separator: "\n").map(String.init)
    #expect(oxiArgs == ["-o", "2", "--strip", "safe", "--stdout", "-"])

    // With removesMetadata == false, oxipng omits --strip safe.
    _ = ImageCompressor.compress(
      source, options: CompressionOptions(longestEdge: nil, quality: 30, removesMetadata: false),
      rules: rules, encoders: encoders, notSmallerSize: nil)
    let oxiKeepArgs = try String(contentsOf: oxiArgsFile, encoding: .utf8)
      .split(separator: "\n").map(String.init)
    #expect(oxiKeepArgs == ["-o", "2", "--stdout", "-"])

    // Failing pngquant falls back to built-in quantizer.
    let failingPQ = ImageCompressor.Encoders(
      cjpeg: nil, oxipng: nil, pngquant: URL(fileURLWithPath: "/usr/bin/false"),
      usesLibjpegScale: true)
    let fallback = try #require(
      ImageCompressor.compress(
        source, options: CompressionOptions(longestEdge: nil, quality: 30),
        rules: rules, encoders: failingPQ, notSmallerSize: nil
      ).compressedImage)
    #expect(fallback.mime == "image/png")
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
