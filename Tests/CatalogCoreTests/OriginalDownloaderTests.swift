import CatalogCore
import Foundation
import Testing

@Suite struct OriginalDownloaderTests {
  private struct StubPublicFetcher: PublicObjectFetching {
    let data: Data
    func fetch(_ url: URL) async throws -> (data: Data, mime: String?, contentLength: Int64?) {
      (data: data, mime: "image/jpeg", contentLength: Int64(data.count))
    }
  }

  private struct StubSignedReader: ObjectReading {
    let result: Result<S3StoredObject, Error>
    func getObject(key: String) async throws -> S3StoredObject {
      try result.get()
    }
  }

  @Test func checksumMismatchFallsBackToSignedGetAndSucceeds() async throws {
    let staleBytes = Data("stale-cdn-copy".utf8)
    let freshBytes = Data("optimized-bucket-copy".utf8)
    let freshSHA = Hashing.sha256(of: freshBytes)

    let signedObject = S3StoredObject(
      key: "media/photo.jpg",
      data: freshBytes,
      etag: "\"fresh-etag\"",
      contentType: "image/jpeg",
      cacheControl: "public, max-age=31536000, immutable",
      contentLength: Int64(freshBytes.count),
      lastModified: nil,
      metadata: ["sha256": freshSHA],
      otherHeaders: [:]
    )

    let downloader = OriginalDownloader(
      fetcher: StubPublicFetcher(data: staleBytes),
      signedReader: { slug in
        #expect(slug == "r2")
        return StubSignedReader(result: .success(signedObject))
      }
    )

    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-orig-dl-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let request = DownloadRequest(
      sha256: freshSHA,
      sourceURL: URL(string: "https://cdn.example.invalid/media/photo.jpg")!,
      filename: "photo.jpg",
      backendSlug: "r2",
      objectKey: "media/photo.jpg"
    )
    let savedURL = try await downloader.download(request, to: folder)
    let savedBytes = try Data(contentsOf: savedURL)
    #expect(savedBytes == freshBytes)
    #expect(savedURL.lastPathComponent == "photo.jpg")
  }

  @Test func checksumMismatchThrowsWhenSignedFallbackFailsOrMismatches() async throws {
    let staleBytes = Data("stale-cdn-copy".utf8)
    let wrongSignedBytes = Data("still-wrong-bytes".utf8)
    let expectedSHA = Hashing.sha256(of: Data("expected-copy".utf8))

    let wrongObject = S3StoredObject(
      key: "media/photo.jpg",
      data: wrongSignedBytes,
      etag: "\"wrong-etag\"",
      contentType: "image/jpeg",
      cacheControl: nil,
      contentLength: Int64(wrongSignedBytes.count),
      lastModified: nil,
      metadata: [:],
      otherHeaders: [:]
    )

    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-orig-dl-fail-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let request = DownloadRequest(
      sha256: expectedSHA,
      sourceURL: URL(string: "https://cdn.example.invalid/media/photo.jpg")!,
      filename: "photo.jpg",
      backendSlug: "r2",
      objectKey: "media/photo.jpg"
    )

    // Case 1: signed GET returns bytes with wrong sha256.
    let mismatchDownloader = OriginalDownloader(
      fetcher: StubPublicFetcher(data: staleBytes),
      signedReader: { _ in StubSignedReader(result: .success(wrongObject)) }
    )
    await #expect(throws: OriginalDownloadError.checksumMismatch) {
      _ = try await mismatchDownloader.download(request, to: folder)
    }

    // Case 2: signed GET throws notFound.
    let errorDownloader = OriginalDownloader(
      fetcher: StubPublicFetcher(data: staleBytes),
      signedReader: { _ in StubSignedReader(result: .failure(ObjectReadError.notFound("media/photo.jpg"))) }
    )
    await #expect(throws: OriginalDownloadError.checksumMismatch) {
      _ = try await errorDownloader.download(request, to: folder)
    }
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("photo.jpg").path))
  }
}
