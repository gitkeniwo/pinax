import CatalogCore
import Foundation
import GRDB
import ImageIO
@testable import PinaxUI
import Testing

/// A reviewed card's convert pill: which cards have one, what choosing does,
/// and that the choice reaches the upload.
@MainActor
@Suite struct DropZoneConvertTests {
  // MARK: Which cards have a pill

  private func prepared(
    _ format: ConvertibleFormat?, transparent: Bool = false, animated: Bool = false,
    converts: Set<ConvertibleFormat> = ConvertibleFormat.defaults,
    reason: PreparedDrop.OriginalReason? = nil
  ) -> PreparedDrop {
    PreparedDrop(
      fileURL: Self.url("a"), projectSlug: nil, sourceByteSize: 640_000, sourceWidth: 1920,
      sourceHeight: 480, originalReason: reason,
      traits: .init(format: format, isAnimated: animated, isTransparent: transparent),
      convertsToJPEG: converts)
  }

  @Test("No pill for a JPEG, a transparent PNG, an animation or a stored image")
  func whoGetsAPill() {
    func choice(_ prepared: PreparedDrop) -> DropZoneConvertChoice? {
      DropZoneConvertChoice(prepared: prepared)
    }
    #expect(choice(prepared(nil)) == nil)
    #expect(choice(prepared(.png, transparent: true)) == nil)
    #expect(choice(prepared(.webp, animated: true)) == nil)
    #expect(choice(prepared(.heic, reason: .inLibrary)) == nil)
    for format in ConvertibleFormat.allCases {
      #expect(choice(prepared(format)) != nil, "\(format)")
    }
  }

  @Test("The menu and labels by source")
  func menu() throws {
    let webp = try #require(DropZoneConvertChoice(prepared: prepared(.webp)))
    #expect(webp.listLabel == "WEBP")
    #expect(webp.keepsOriginal)
    #expect(webp.items(checked: false).map(\.title) == ["Convert to JPEG", "Keep WebP"])
    #expect(webp.items(checked: false).map(\.isChecked) == [false, true])
    #expect(webp.items(checked: false).map(\.note) == [nil, "Uploaded as it is"])

    let png = try #require(DropZoneConvertChoice(prepared: prepared(.png)))
    #expect(png.items(checked: true).map(\.title) == ["Keep PNG", "Convert to JPEG"])
    #expect(png.items(checked: true).map(\.note) == [nil, nil])
    #expect(!png.keepsOriginal)

    let clear = try #require(
      DropZoneConvertChoice(prepared: prepared(.tiff, transparent: true)))
    #expect(clear.items(checked: true).first?.title == "Convert to PNG")

    // A kept format says its size, not that it could not be compressed.
    let kept = DropZoneCardStatus.Review(prepared: prepared(.webp), useOriginal: true)
    #expect(kept.listText == PinaxFormat.fileSize(640_000))
  }

  // MARK: The override

  @Test("Choosing makes the card's copy again, recomputes the total, and is what Upload sends")
  func override() async throws {
    let service = ConvertService()
    let model = makeModel(service)
    model.drop(fileURLs: [Self.url("banner.webp")], modifiers: [.shift])
    await waitUntil { model.cards.first?.phase.isReview == true }
    let id = model.cards[0].id
    #expect(model.cards[0].phase == .review(useOriginal: true), "nothing to compress yet")
    #expect(DropZoneConvertChoice.isEnabled(model.cards[0]))
    #expect(model.reviewSummary.uploadBytes == 640_000)

    model.setConverts(id, true)
    await waitUntil { model.cards[0].prepared?.compression != nil }
    #expect(service.requested == [ConvertibleFormat.defaults.union([.webp])])
    #expect(model.cards[0].phase == .review(useOriginal: false))
    #expect(model.reviewSummary.uploadBytes == 188_000)
    let choice = try #require(
      model.cards[0].prepared.flatMap(DropZoneConvertChoice.init(prepared:)))
    #expect(choice.listLabel == "WEBP → JPEG")
    #expect(choice.shelfLabel == "WEBP→JPG")
    #expect(choice.shortLabel == "→ JPEG")
    #expect(choice.shortHelp == "WEBP → JPEG · Change Format")

    // Compress off: the pill is off too, and a choice is not taken.
    model.setCompresses(id, false)
    #expect(!DropZoneConvertChoice.isEnabled(model.cards[0]))
    model.setConverts(id, false)
    #expect(service.requested.count == 1)
    model.setCompresses(id, true)

    model.uploadReviewed()
    await waitUntil { service.sent.count == 1 }
    #expect(service.sent.first?.formats.contains(.webp) == true)
    #expect(service.sent.first?.useOriginal == false)
  }

  @Test("Upload while the copy is being made again waits for it")
  func uploadWaits() async {
    let service = ConvertService()
    let model = makeModel(service)
    model.drop(fileURLs: [Self.url("banner.webp")], modifiers: [.shift])
    await waitUntil { model.cards.first?.phase.isReview == true }

    service.hold()
    model.setConverts(model.cards[0].id, true)
    model.uploadReviewed()
    #expect(model.cards[0].phase == .compressing)
    #expect(service.sent.isEmpty)
    service.release()
    await waitUntil { service.sent.count == 1 }
    #expect(service.sent.first?.formats.contains(.webp) == true)
    #expect(service.sent.first?.useOriginal == false)
  }

  @Test("The app's service compresses with the card's own set and stores its fingerprint")
  func reachesTheUpload() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try CatalogConfiguration.setCompression(slug: "blog", in: database) { $0.isEnabled = true }
    let file = directory.appendingPathComponent("scan.tiff")
    try Self.writeTIFF(to: file)
    let catalog = UploadCatalog(
      database: database,
      credentialsLoader: { _ in BackendCredentials(accessKeyID: "key", secretAccessKey: "secret") },
      uploaderFactory: { _, _ in AcceptingUploader() })

    let first = try await catalog.prepareForReview(file, projectSlug: "blog")
    #expect(first.traits?.format == .tiff)
    #expect(first.compression?.mime == "image/jpeg")

    let kept = try await catalog.prepareForReview(file, projectSlug: "blog", convertsToJPEG: [])
    #expect(kept.compression == nil)
    #expect(DropZoneConvertChoice(prepared: kept)?.keepsOriginal == true)

    let png = try await catalog.prepareForReview(
      file, projectSlug: "blog", convertsToJPEG: [.tiff])
    let outcome = try await catalog.upload(png, useOriginal: false)
    #expect(outcome.mime == "image/jpeg")
    #expect(outcome.compression?.options.fingerprint == "e2048-q85-m1-ctiff")
  }

  // MARK: Fixtures

  private static func url(_ name: String) -> URL {
    URL(fileURLWithPath: "/pinax-dz-convert/\(name)")
  }

  private static func writeTIFF(to url: URL) throws {
    let context = try #require(
      CGContext(
        data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.3, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
    let destination = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
  }

  private func makeModel(_ service: ConvertService) -> DropZoneModel {
    let thumbnails = ThumbnailCache(
      cacheDirectory: FileManager.default.temporaryDirectory
        .appendingPathComponent("pinaxui-convert-\(UUID().uuidString)", isDirectory: true),
      fetcher: { _ in throw URLError(.unsupportedURL) })
    let model = DropZoneModel(service: service, thumbnails: thumbnails)
    model.copiesURLsAutomatically = false
    return model
  }

  private func waitUntil(_ condition: @escaping () -> Bool) async {
    for _ in 0..<500 {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

/// A 640 kB WebP: a copy only when its set has WebP.
private final class ConvertService: DropZoneService, @unchecked Sendable {
  struct Sent {
    let formats: Set<ConvertibleFormat>
    let useOriginal: Bool
  }

  private let lock = NSLock()
  private var asked: [Set<ConvertibleFormat>] = []
  private var uploads: [Sent] = []
  private var held = false

  var requested: [Set<ConvertibleFormat>] { lock.withLock { asked } }
  var sent: [Sent] { lock.withLock { uploads } }
  func hold() { lock.withLock { held = true } }
  func release() { lock.withLock { held = false } }

  func projects() throws -> [Project] { [] }

  func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    drop(fileURL, ConvertibleFormat.defaults)
  }

  func prepareForReview(
    _ fileURL: URL, projectSlug: String?, convertsToJPEG: Set<ConvertibleFormat>
  ) async throws -> PreparedDrop {
    lock.withLock { asked.append(convertsToJPEG) }
    // Gives up after ten seconds, so a broken test fails instead of hanging.
    for _ in 0..<2_000 where lock.withLock({ held }) {
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return drop(fileURL, convertsToJPEG)
  }

  private func drop(_ fileURL: URL, _ formats: Set<ConvertibleFormat>) -> PreparedDrop {
    let copy = CardCompression(
      sourceByteSize: 640_000, sourceWidth: 1920, sourceHeight: 480, sourceMime: "image/webp",
      byteSize: 188_000, width: 1920, height: 480, mime: "image/jpeg", options: .default)
    return PreparedDrop(
      fileURL: fileURL, projectSlug: nil, compression: formats.contains(.webp) ? copy : nil,
      sourceByteSize: 640_000, sourceWidth: 1920, sourceHeight: 480, compressesByDefault: true,
      traits: .init(format: .webp), convertsToJPEG: formats)
  }

  func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome {
    lock.withLock {
      uploads.append(Sent(formats: prepared.convertsToJPEG, useOriginal: useOriginal))
    }
    return UploadOutcome(
      sha256: String(repeating: "1", count: 64), key: "banner.jpg",
      url: "https://img.example.com/banner.jpg", mime: "image/jpeg",
      originalFilename: "banner.webp", byteSize: 188_000, width: 1920, height: 480,
      uploadedAt: "2026-08-22T00:00:00Z", deduplicated: false, dryRun: false)
  }

  func moveAsset(
    sha256: String, fromProject: String?, toProject: String?, confirmed: Bool
  ) async throws {}
}

private struct AcceptingUploader: Uploader {
  func upload(_ request: UploadRequest) async throws -> UploadResult {
    UploadResult(key: request.key, etag: "etag")
  }

  func exists(key: String) async throws -> Bool { false }
}
