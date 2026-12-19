import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import CatalogCore

private typealias F = CompressionFixtures

/// 32 × 32 images in the formats ImageIO reads but cannot write: opaque, and
/// with the right half clear.
private enum Encoded {
  static let webp = data("UklGRh4AAABXRUJQVlA4TBEAAAAvH8AHAAfQx170q/+BiOh/AAA=")
  static let clearWebP = data(
    "UklGRigAAABXRUJQVlA4TBsAAAAvH8AHEA8wj3MxX/Mf8BALJvOXjqA/ov9RvAEA")
  static let avif = data(
    "AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUEAAAEzbWV0YQAAAAAAAAAoaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAGxpYmF2aWYAAAAADnBpdG0AAAAAAAEAAAAsaWxvYwAAAABEAAACAAEAAAABAAABowAAAB4AAgAAAAEAAAFbAAAASAAAAEFpaW5mAAAAAAACAAAAGmluZmUCAAAAAAEAAGF2MDFDb2xvcgAAAAAZaW5mZQIAAAAAAgAARXhpZkV4aWYAAAAAGmlyZWYAAAAAAAAADmNkc2MAAgABAAEAAABqaXBycAAAAEtpcGNvAAAAFGlzcGUAAAAAAAAAIAAAACAAAAAQcGl4aQAAAAADCAgIAAAADGF2MUOBIAAAAAAAE2NvbHJuY2x4AAEADQAGgAAAABdpcG1hAAAAAAAAAAEAAQQBAoMEAAAAbm1kYXQAAAAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAAIKADAAQAAAABAAAAIAAAAAASAAoIOBE/9hAQ0GkyEBZABhhhhAABLaPMRv2wUQg="
  )
  static let jxl = data(
    "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAATanhscAAAAAD/CkdAQHEhAAAARmJyb2JFeGlmG0cAAARqePcVBByNRx7BiCb6Ojk+qP07Hai0wDLLUzYJheB70Oxyexv9RzkKhui04KtYjo93nHsBAAAAACpqeGxwgAAAAQgEAQBgAEsYixUAlB9jjP/xDzAEMMrW4CKmkf8FDg=="
  )

  private static func data(_ base64: String) -> Data { Data(base64Encoded: base64)! }
}

@Suite struct ConvertFormatsTests {
  /// One opaque source per format that is converted rather than shrunk.
  private static func sources() throws -> [(ConvertibleFormat, Data)] {
    let photo = try F.photo(width: 96, height: 64)
    var sources: [(ConvertibleFormat, Data)] = [
      (.webp, Encoded.webp), (.avif, Encoded.avif), (.jxl, Encoded.jxl),
      (.bmp, try F.encode([photo], type: "com.microsoft.bmp")),
      (.tiff, try F.encode([photo], type: "public.tiff")),
    ]
    if F.canEncodeHEIC { sources.append((.heic, try F.heic(photo))) }
    return sources
  }

  private static func options(_ formats: Set<ConvertibleFormat>) -> CompressionOptions {
    CompressionOptions(convertsToJPEG: formats)
  }

  @Test("A format in the set becomes JPEG whatever the size; one left out is skipped")
  func eachFormatOnAndOff() throws {
    for (format, data) in try Self.sources() {
      let on = CompressionFixtures.compressBuiltIn(data, options: Self.options([format]))
      let image = try #require(on.compressedImage, "\(format): \(on)")
      #expect(image.mime == "image/jpeg", "\(format)")
      #expect(ConvertibleFormat(mime: image.sourceMime) == format, "\(format)")
      let others = Set(ConvertibleFormat.allCases).subtracting([format])
      #expect(
        CompressionFixtures.compressBuiltIn(data, options: Self.options(others))
          == .skipped(.unsupportedFormat), "\(format)")
    }
  }

  @Test("A rewrite in place reads none of the converted formats")
  func keepingTheFormat() throws {
    for (format, data) in try Self.sources() {
      #expect(
        CompressionFixtures.compressBuiltIn(
          data, options: Self.options([format]), rules: .keepFormat, notSmallerSize: nil)
          == .skipped(.unsupportedFormat), "\(format)")
    }
  }

  @Test("A transparent WebP or TIFF becomes a PNG that keeps its alpha")
  func transparentBecomesPNG() throws {
    let tiff = try F.encode([try F.icon(size: 96)], type: "public.tiff")
    for (format, data) in [(ConvertibleFormat.webp, Encoded.clearWebP), (.tiff, tiff)] {
      let result = CompressionFixtures.compressBuiltIn(data, options: Self.options([format]))
      let image = try #require(result.compressedImage, "\(format): \(result)")
      #expect(image.mime == "image/png", "\(format)")
      #expect(image.fileExtension == "png", "\(format)")
      let decoded = try #require(F.decoded(image.data))
      #expect(ImageCompressor.hasTransparentPixels(decoded), "\(format)")
    }
  }

  @Test("A transparent source a palette cannot hold is left as it is")
  func transparentPhotoIsSkipped() throws {
    let photo = try F.photo(
      width: 256, height: 192, noise: 24, alphaInfo: .premultipliedLast,
      alpha: { x, _ in x })
    let tiff = try F.encode([photo], type: "public.tiff")
    #expect(
      CompressionFixtures.compressBuiltIn(tiff, options: Self.options([.tiff])) == .skipped(.tooManyColors))
  }

  @Test("With PNG out of the set a PNG stays PNG")
  func pngOnAndOff() throws {
    let source = try F.png(try F.photo(width: 800, height: 600))
    let on = try #require(
      CompressionFixtures.compressBuiltIn(source, options: .default).compressedImage)
    #expect(on.mime == "image/jpeg")
    #expect(
      CompressionFixtures.compressBuiltIn(source, options: Self.options([])) == .skipped(.tooManyColors))
  }

  @Test func traits() throws {
    #expect(ImageCompressor.traits(of: Encoded.webp) == .init(format: .webp))
    #expect(
      ImageCompressor.traits(of: Encoded.clearWebP) == .init(format: .webp, isTransparent: true))
    let jpeg = try F.jpeg(try F.photo(width: 32, height: 32))
    #expect(ImageCompressor.traits(of: jpeg) == .init(format: nil))
    let still = try F.photo(width: 32, height: 32)
    #expect(ImageCompressor.traits(of: try F.gif([still, still]))?.isAnimated == true)
    #expect(ImageCompressor.traits(of: Data("<svg/>".utf8)) == nil)
  }

  @Test("Files uploaded as they are have a type")
  func mimeTypes() throws {
    let bmp = try F.encode([try F.photo(width: 16, height: 16)], type: "com.microsoft.bmp")
    #expect(MimeDetector.mimeType(of: Encoded.avif, fileExtension: "") == "image/avif")
    #expect(MimeDetector.mimeType(of: Encoded.jxl, fileExtension: "") == "image/jxl")
    #expect(MimeDetector.mimeType(of: bmp, fileExtension: "") == "image/bmp")
  }

  // MARK: - Local rules

  /// A noisy photo stored as a very low quality HEIC: its JPEG is larger.
  private static func growingHEIC() throws -> Data {
    try F.heic(try F.photo(width: 640, height: 480, noise: 48), quality: 0.05)
  }

  @Test(
    "Locally a HEIC whose JPEG is not smaller is skipped, unless asked for",
    .enabled(if: F.canEncodeHEIC))
  func growingHEICLocally() throws {
    let source = try Self.growingHEIC()
    func run(_ settings: LocalCompressSettings) -> CompressionResult {
      F.compressBuiltIn(
        source, options: settings.compressorOptions, rules: settings.formatRules,
        notSmallerSize: nil)
    }

    #expect(run(LocalCompressSettings(output: .automatic)) == .skipped(.notSmaller))
    #expect(LocalCompressSettings(output: .keepFormat).formatRules.convertsOnlyWhenSmaller)

    let jpeg = try #require(run(LocalCompressSettings(output: .jpeg)).compressedImage)
    #expect(jpeg.mime == "image/jpeg")
    #expect(jpeg.byteSize > source.count)

    let kept = try #require(run(LocalCompressSettings(keepsLarger: true)).compressedImage)
    #expect(kept.mime == "image/jpeg")
    #expect(kept.byteSize > source.count)

    #expect(!LocalCompressSettings(output: .png).formatRules.convertsOnlyWhenSmaller)
  }

  @Test("On upload the same HEIC is converted though it grows", .enabled(if: F.canEncodeHEIC))
  func growingHEICOnUpload() throws {
    let source = try Self.growingHEIC()
    let image = try #require(
      F.compressBuiltIn(source, options: LocalCompressSettings.defaultOptions).compressedImage)
    #expect(image.mime == "image/jpeg")
    #expect(image.byteSize > source.count)
  }

  @Test("A local HEIC that is not smaller is left untouched on disk", .enabled(if: F.canEncodeHEIC))
  func growingHEICFile() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-heic-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try Self.growingHEIC()
    let url = folder.appendingPathComponent("photo.heic")
    try source.write(to: url)

    let compressor = LocalCompressor(
      store: LocalBackupStore(root: folder.appendingPathComponent(".originals")))
    let run = await compressor.compress([url])

    #expect(run.results.first?.outcome == .skipped(.compressor(.notSmaller)))
    #expect(try Data(contentsOf: url) == source)
    #expect(
      !FileManager.default.fileExists(atPath: folder.appendingPathComponent("photo.jpg").path))
  }

  // MARK: - Fingerprint and settings

  @Test("The fingerprint lists the set in a fixed order and reads back")
  func fingerprintRoundTrip() {
    #expect(CompressionOptions.default.fingerprint == "v2-e2048-s30-m1-cheic.jxl.bmp.tiff.png")
    #expect(Self.options([]).fingerprint == "v2-e2048-s30-m1-cnone")
    #expect(Self.options([.png, .webp]).fingerprint == "v2-e2048-s30-m1-cwebp.png")
    for formats in [[], [.avif], ConvertibleFormat.defaults, Set(ConvertibleFormat.allCases)]
      as [Set<ConvertibleFormat>]
    {
      let fingerprint = Self.options(formats).fingerprint
      #expect(CompressionOptions.convertedFormats(inFingerprint: fingerprint) == formats)
      #expect(CompressionOptions.normalizedFingerprint(fingerprint) == fingerprint)
    }
  }

  @Test("A fingerprint from before the set means the defaults")
  func oldFingerprints() {
    #expect(
      CompressionOptions.normalizedFingerprint("e2048-q85-m1")
        == "e2048-q85-m1-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions.normalizedFingerprint("e2048-qhigh-m1")
        == "e2048-q30-m1-cheic.jxl.bmp.tiff.png")
    #expect(
      CompressionOptions.convertedFormats(inFingerprint: "enone-q60-m0")
        == ConvertibleFormat.defaults)
  }

  @Test("The stored set reads tolerantly")
  func storedSet() throws {
    func formats(_ json: String) -> Set<ConvertibleFormat> {
      ProjectSettings(meta: #"{"compression": {"convertToJPEG": "# + json + "}}")
        .compression.options.convertsToJPEG
    }
    #expect(formats(#"["webp", "heic"]"#) == [.heic, .webp])
    #expect(formats("[]") == [])
    #expect(formats(#"["webp", "gif", "HEIC"]"#) == [.webp])
    for invalid in [#""webp""#, "3", "null", "[1, 2]"] {
      #expect(formats(invalid) == ConvertibleFormat.defaults, "\(invalid)")
    }
    #expect(ProjectSettings(meta: "{}").compression.options.convertsToJPEG == ConvertibleFormat.defaults)

    let fixture = try CompressionFixture()
    defer { fixture.remove() }
    try CatalogConfiguration.setCompression(slug: "blog", in: fixture.database) {
      $0.options.convertsToJPEG = Set<ConvertibleFormat>([.png, .avif])
    }
    let settings = try CatalogConfiguration.projectSettings(slug: "blog", in: fixture.database)
    #expect(settings.compression.options.convertsToJPEG == [.avif, .png])
  }

  // MARK: - Upload

  @Test("A HEIC left out of the set is uploaded as it is", .enabled(if: F.canEncodeHEIC))
  func heicKept() async throws {
    let fixture = try CompressionFixture()
    defer { fixture.remove() }
    let source = try F.heic(try F.photo(width: 96, height: 64))
    let url = try fixture.write(source, as: "photo.heic")

    let outcome = try await fixture.pipeline().upload(
      fileURL: url, date: fixture.date, compression: Self.options([.png]))

    #expect(outcome.mime == "image/heic")
    #expect(outcome.byteSize == Int64(source.count))
    #expect(outcome.compression == nil)
  }

  @Test("The stored fingerprint is the set the copy was made with")
  func storedFingerprint() async throws {
    let fixture = try CompressionFixture()
    defer { fixture.remove() }
    let url = try fixture.write(Encoded.webp, as: "banner.webp")
    let options = Self.options(ConvertibleFormat.defaults.union([.webp]))

    let outcome = try await fixture.pipeline().upload(
      fileURL: url, date: fixture.date, compression: options)

    #expect(outcome.mime == "image/jpeg")
    let asset = try #require(try fixture.assets().first)
    #expect(asset.meta.contains(#""fingerprint":"v2-e2048-s30-m1-cheic.webp.jxl.bmp.tiff.png""#))
    #expect(UploadCompressionFacts(asset: asset)?.options.convertsToJPEG == options.convertsToJPEG)
  }
}
