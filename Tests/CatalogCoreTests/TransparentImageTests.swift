import CoreGraphics
import Foundation
import Testing

@testable import CatalogCore

private typealias F = CompressionFixtures

/// The app's setting for images with transparent pixels, and that a copy
/// made under one setting does not stand in for another.
@Suite struct TransparentImageTests {
  /// 500 × 400, noisier than a palette holds, its first `clear` pixels fully
  /// transparent. 0.1 % of it is 200 pixels.
  private static func photo(clear: Int) throws -> Data {
    try F.png(
      try F.photo(
        width: 500, height: 400, noise: 24, alphaInfo: .premultipliedLast,
        alpha: { x, y in y * 500 + x < clear ? 0 : 255 }))
  }

  private static func compress(
    _ data: Data, _ handling: TransparentImageHandling?
  ) -> CompressionResult {
    F.compressBuiltIn(data, options: CompressionOptions(transparency: handling))
  }

  @Test("Without the setting, as on the command line, transparency is kept")
  func unset() throws {
    #expect(Self.compress(try Self.photo(clear: 50), nil) == .skipped(.tooManyColors))
    #expect(CompressionOptions().transparency == nil)
  }

  @Test("Don't compress leaves any image with a transparent pixel, and no other")
  func leave() throws {
    #expect(Self.compress(try Self.photo(clear: 1), .leave) == .skipped(.transparent))
    #expect(Self.compress(try Self.photo(clear: 0), .leave).compressedImage?.mime == "image/jpeg")
  }

  @Test("Flatten takes an image up to 0.1 % transparent as opaque, filled white")
  func flatten() throws {
    let image = try #require(
      Self.compress(try Self.photo(clear: 200), .flattenNearlyOpaque).compressedImage)
    #expect(image.mime == "image/jpeg")
    // One pixel more, and it stays a PNG, which here cannot be made.
    #expect(
      Self.compress(try Self.photo(clear: 201), .flattenNearlyOpaque) == .skipped(.tooManyColors))
  }

  @Test("Convert to JPEG flattens every transparent image; a format left out stays")
  func jpeg() throws {
    let icon = try F.png(try F.icon(size: 512))
    #expect(Self.compress(icon, nil).compressedImage.map(\.mime) != "image/jpeg")
    let clear = try Self.photo(clear: 100_000)
    let flattened = try #require(Self.compress(clear, .jpeg).compressedImage)
    #expect(flattened.mime == "image/jpeg")
    // The clear upper half is white.
    let decoded = try #require(F.decoded(flattened.data))
    let corner = try #require(F.pixel(of: decoded, x: 100, y: 100))
    #expect(corner.r > 245 && corner.g > 245 && corner.b > 245, "\(corner)")
    #expect(
      F.compressBuiltIn(clear, options: CompressionOptions(convertsToJPEG: [], transparency: .jpeg))
        == .skipped(.tooManyColors))
    // A rewrite in place keeps the format whatever the setting.
    #expect(
      F.compressBuiltIn(
        clear, options: CompressionOptions(transparency: .jpeg), rules: .keepFormat,
        notSmallerSize: nil) == .skipped(.tooManyColors))
  }

  @Test("Convert to WebP without cwebp falls back to PNG")
  func webpWithoutTool() throws {
    let icon = try F.png(try F.icon(size: 512))
    #expect(Self.compress(icon, .webp) == Self.compress(icon, nil))
  }

  @Test(
    "Convert to WebP keeps transparency in a WebP",
    .enabled(if: ExternalTool.cwebp.location != nil))
  func webp() throws {
    let result = ImageCompressor.compress(
      try Self.photo(clear: 100_000), options: CompressionOptions(transparency: .webp))
    let image = try #require(result.compressedImage, "\(result)")
    #expect(image.mime == "image/webp")
    #expect(ImageCompressor.hasTransparentPixels(try #require(F.decoded(image.data))))
  }

  @Test("Options stored before the setting decode without it; the fingerprint does not change")
  func stored() throws {
    let old = try JSONDecoder().decode(
      CompressionOptions.self, from: try JSONEncoder().encode(CompressionOptions()))
    #expect(old.transparency == nil)
    let options = CompressionOptions(transparency: .jpeg)
    #expect(options.fingerprint == CompressionOptions().fingerprint)
    #expect(
      try JSONDecoder().decode(CompressionOptions.self, from: JSONEncoder().encode(options))
        .transparency == .jpeg)
    let defaults = try #require(UserDefaults(suiteName: "transparent-\(UUID().uuidString)"))
    #expect(TransparentImageHandling.stored(in: defaults) == .flattenNearlyOpaque)
  }

  @Test("A copy made under another setting is not reused for a transparent source")
  func reuse() async throws {
    let fixture = try CompressionFixture()
    defer { fixture.remove() }
    let url = try fixture.write(try Self.photo(clear: 100), as: "clear.png")
    func upload(_ handling: TransparentImageHandling) async throws -> UploadOutcome {
      try await fixture.pipeline().upload(
        fileURL: url, date: fixture.date,
        compression: CompressionOptions(transparency: handling))
    }

    let flattened = try await upload(.flattenNearlyOpaque)
    #expect(flattened.mime == "image/jpeg")
    #expect(flattened.compression?.options.transparency == .flattenNearlyOpaque)
    #expect(try await upload(.flattenNearlyOpaque).deduplicated)
    // Left alone now: the original goes, not the flattened copy.
    let left = try await upload(.leave)
    #expect(left.mime == "image/png")
    #expect(!left.deduplicated)
  }

  @Test("An opaque source's copy serves every setting")
  func opaqueReuse() async throws {
    let fixture = try CompressionFixture()
    defer { fixture.remove() }
    let url = try fixture.write(try Self.photo(clear: 0), as: "opaque.png")
    let first = try await fixture.pipeline().upload(
      fileURL: url, date: fixture.date, compression: CompressionOptions())
    let second = try await fixture.pipeline().upload(
      fileURL: url, date: fixture.date, compression: CompressionOptions(transparency: .jpeg))
    #expect(second.deduplicated)
    #expect(second.sha256 == first.sha256)
    #expect(fixture.uploader.requests.count == 1)
  }
}
