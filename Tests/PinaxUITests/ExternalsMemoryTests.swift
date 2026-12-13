import CatalogCore
import CoreGraphics
import Foundation
@testable import PinaxUI
import Testing

@MainActor
@Suite struct ExternalsMemoryTests {
  private struct StaticReader: ExternalUsageReading {
    let references: [ExternalReference]
    func externalReferences(project: String?) async throws -> ExternalReferenceSet {
      ExternalReferenceSet(references: references, projectSources: [:])
    }
  }

  private final class FetchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
  }

  private func yoursRow(_ name: String) -> ExternalReference {
    ExternalReference(
      projectSlug: "blog",
      sourceReference: "posts/a.md#L1",
      rawURL: "https://img.example.com/blog/\(name)",
      kind: "markdown",
      domain: .yours,
      match: ExternalDomainMatch(
        backendSlug: "r2", prefix: "https://img.example.com", isCurrent: true)
    )
  }

  private func otherRow(_ name: String) -> ExternalReference {
    ExternalReference(
      projectSlug: "blog",
      sourceReference: "posts/a.md#L2",
      rawURL: "https://elsewhere.example.org/\(name)",
      kind: "markdown",
      domain: .other,
      match: nil
    )
  }

  @Test("ExternalsModel does not retain CGImages after ThumbnailCache invalidation and rehydrates from disk")
  func externalsDoesNotRetainCGImageAfterInvalidation() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-ext-mem-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let jpeg = try #require(makeJPEGData(width: 600, height: 400))
    let fetches = FetchCounter()
    let thumbnails = ThumbnailCache(cacheDirectory: dir, fetcher: { _ in
      fetches.increment()
      return jpeg
    })
    let row = yoursRow("hero.jpg")
    let model = ExternalsModel(reader: StaticReader(references: [row]), thumbnails: thumbnails)
    await model.load()

    weak var weakImage: AnyObject?
    await {
      await model.loadThumbnailTask(row)
      guard case let .loaded(image, info) = model.thumbnail(row) else {
        Issue.record("Expected loaded external thumbnail")
        return
      }
      weakImage = image
      #expect(info?.pixelWidth == 600)
    }()
    #expect(fetches.value == 1)
    #expect(weakImage != nil)

    await thumbnails.invalidateMemoryCache()
    #expect(weakImage == nil, "ExternalsModel must not retain CGImage after cache invalidation")
    #expect(model.thumbnail(row) == .loading)
    #expect(model.imageInfo(row)?.pixelWidth == 600)

    // Rehydrates from disk without hitting network.
    await model.loadThumbnailTask(row)
    #expect(fetches.value == 1)
    if case let .loaded(rehydrated, info) = model.thumbnail(row) {
      #expect(rehydrated.width == 512)
      #expect(info?.pixelWidth == 600)
    } else {
      Issue.record("Expected thumbnail to rehydrate from disk")
    }
  }

  @Test("ExternalsModel respects ThumbnailCache 64 MB eviction without pinning older CGImages")
  func externalsRespectsNSCacheEviction() async throws {
    final class WeakRef {
      weak var object: AnyObject?
      init(_ object: AnyObject?) { self.object = object }
    }

    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-ext-evict-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let jpeg = try #require(makeJPEGData(width: 512, height: 512))
    let fetches = FetchCounter()
    let thumbnails = ThumbnailCache(cacheDirectory: dir, fetcher: { _ in
      fetches.increment()
      return jpeg
    })

    let rows = (0..<80).map { yoursRow("img-\($0).jpg") }
    let model = ExternalsModel(reader: StaticReader(references: rows), thumbnails: thumbnails)
    await model.load()

    var weakRefs: [String: WeakRef] = [:]
    for row in rows {
      await {
        await model.loadThumbnailTask(row)
        if case let .loaded(image, _) = model.thumbnail(row) {
          weakRefs[row.rawURL] = WeakRef(image)
        }
      }()
    }
    #expect(fetches.value == 80)

    // Under the 64 MB cost limit (~1 MB per 512x512 image), NSCache must evict entries
    // and every evicted CGImage must actually deallocate (never pinned by ExternalsModel).
    let resident = rows.filter {
      thumbnails.peekMemoryImage(for: ExternalsModel.urlKey($0.rawURL)) != nil
    }
    let evicted = rows.filter {
      thumbnails.peekMemoryImage(for: ExternalsModel.urlKey($0.rawURL)) == nil
    }
    #expect(resident.count < rows.count)
    #expect(resident.count <= 64)
    #expect(!evicted.isEmpty)
    for row in evicted {
      #expect(weakRefs[row.rawURL]?.object == nil, "evicted CGImage remained retained for \(row.rawURL)")
      #expect(model.imageInfo(row)?.pixelWidth == 512)
    }

    // Scrolling back rehydrates an evicted row from disk without re-fetching.
    let target = try #require(evicted.first)
    await model.loadThumbnailTask(target)
    #expect(fetches.value == 80)
    if case .loaded = model.thumbnail(target) {
    } else {
      Issue.record("Expected evicted row to rehydrate from disk")
    }
  }

  @Test("Other Domains loaded previews release CGImages on invalidation, rehydrate from disk, and never auto-fetch if disk is gone")
  func otherDomainsRehydratesFromDiskWithoutAutoFetch() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-ext-other-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let jpeg = try #require(makeJPEGData(width: 512, height: 512))
    let fetches = FetchCounter()
    let thumbnails = ThumbnailCache(cacheDirectory: dir, fetcher: { _ in
      fetches.increment()
      return jpeg
    })
    let row = otherRow("external.jpg")
    let model = ExternalsModel(reader: StaticReader(references: [row]), thumbnails: thumbnails)
    await model.load()
    model.domain = .other

    model.loadPreview(row)
    let deadline = Date().addingTimeInterval(5)
    while model.preview(row) == nil || model.preview(row) == .loading, Date() < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(fetches.value == 1)
    #expect(model.previewCapsule?.loaded == 1)

    await thumbnails.invalidateMemoryCache()
    #expect(model.preview(row) == .loading)
    #expect(model.previewCapsule?.loaded == 1)

    // Rehydrates from disk without touching network.
    await model.loadThumbnailTask(row)
    #expect(fetches.value == 1)
    if case .loaded = model.preview(row) {
    } else {
      Issue.record("Expected Other Domains preview to rehydrate from disk")
    }

    // If disk cache is gone too, Other Domains never contacts host automatically.
    try? FileManager.default.removeItem(at: dir)
    await thumbnails.invalidateMemoryCache()
    await model.loadThumbnailTask(row)
    #expect(fetches.value == 1)
    #expect(model.preview(row) == nil)
  }
}
