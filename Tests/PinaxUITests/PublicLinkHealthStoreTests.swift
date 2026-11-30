import CatalogCore
import CoreGraphics
import Foundation
import ImageIO
import PinaxUI
import Testing
import UniformTypeIdentifiers

@Suite
struct PublicLinkHealthStoreTests {
  private actor StubProber: PublicLinkProbing {
    private var nextResult: PublicLinkCheckResult
    private var delayNanoseconds: UInt64 = 0
    private(set) var callCount = 0
    private(set) var probedURLs: [URL] = []

    init(_ result: PublicLinkCheckResult) {
      self.nextResult = result
    }

    func setResult(_ result: PublicLinkCheckResult) {
      self.nextResult = result
    }

    func setDelay(milliseconds: UInt64) {
      self.delayNanoseconds = milliseconds * 1_000_000
    }

    func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult {
      callCount += 1
      probedURLs.append(url)
      if delayNanoseconds > 0 {
        try? await Task.sleep(nanoseconds: delayNanoseconds)
      }
      return nextResult
    }
  }

  @MainActor
  @Test("Drop Zone, Gallery, and Settings share one result per backend")
  func sharedStateAcrossSurfaces() async {
    let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
    let prober = StubProber(.unreachable(failure: .dnsFailed, testedKey: "202611/hero.png"))
    let store = PublicLinkHealthStore(
      prober: prober,
      sampleKeyProvider: { _ in "202611/hero.png" },
      now: { fixedNow }
    )

    // 1. Drop Zone upload triggers a check
    let uploadedURL = URL(string: "https://img.example.com/202611/hero.png")!
    let dropResult = await store.checkUploadedURL(
      uploadedURL,
      backendSlug: "r2",
      bucket: "image-hosting",
      urlPrefix: "https://img.example.com",
      key: "202611/hero.png"
    )
    #expect(dropResult == .unreachable(failure: .dnsFailed, testedKey: "202611/hero.png"))

    // 2. Settings and Gallery observe the exact same entry
    let bySlug = store.entry(forBackendSlug: "r2")
    let byHost = store.entry(forHost: "IMG.EXAMPLE.COM")
    #expect(bySlug == byHost)
    #expect(bySlug?.state == .checked(.unreachable(failure: .dnsFailed, testedKey: "202611/hero.png"), checkedAt: fixedNow))
    #expect(store.activeBannerEntries.map(\.host) == ["img.example.com"])

    // 3. Settings Check Again succeeds -> clears banner everywhere
    await prober.setResult(.reachable(latencyMs: 142, testedKey: "202611/hero.png"))
    let recheck = await store.checkBackend(
      slug: "r2",
      bucket: "image-hosting",
      urlPrefix: "https://img.example.com"
    )
    #expect(recheck == .reachable(latencyMs: 142, testedKey: "202611/hero.png"))
    #expect(store.activeBannerEntries.isEmpty)
  }

  @MainActor
  @Test("Concurrent checkBackend calls coalesce into a single probe")
  func concurrentCheckBackendCoalesces() async {
    let prober = StubProber(.reachable(latencyMs: 85, testedKey: "202611/a.jpg"))
    await prober.setDelay(milliseconds: 50)
    let store = PublicLinkHealthStore(
      prober: prober,
      sampleKeyProvider: { _ in "202611/a.jpg" }
    )

    async let first = store.checkBackend(
      slug: "r2", bucket: "image-hosting", urlPrefix: "https://img.example.com")
    async let second = store.checkBackend(
      slug: "r2", bucket: "image-hosting", urlPrefix: "https://img.example.com")
    async let third = store.checkBackend(
      slug: "r2", bucket: "image-hosting", urlPrefix: "https://img.example.com")

    let results = await [first, second, third]
    #expect(results.allSatisfy { $0.isReachable })
    #expect(await prober.callCount == 1)
  }

  @MainActor
  @Test("Bursty thumbnail fallbacks trigger only one domain HEAD check")
  func burstyThumbnailFallbacksCoalesce() async {
    let prober = StubProber(.unreachable(failure: .http403, testedKey: "202611/img-0.jpg"))
    await prober.setDelay(milliseconds: 40)
    let store = PublicLinkHealthStore(
      prober: prober,
      backendInfoProvider: { _ in (bucket: "image-hosting", urlPrefix: "https://img.example.com") }
    )

    for index in 0..<25 {
      store.recordSignedFallback(
        sha256: "sha-\(index)",
        backendSlug: "r2",
        objectKey: "202611/img-\(index).jpg",
        outcome: .loadedWithAccessKey
      )
    }

    // Wait for the single coalesced check to complete
    for _ in 0..<40 {
      if store.entry(forBackendSlug: "r2")?.state.result != nil { break }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(await prober.callCount == 1)
    #expect(store.signedReadByAssetSHA.count == 25)
    #expect(store.signedReadByAssetSHA["sha-0"] == .loadedWithAccessKey)
    #expect(store.activeBannerEntries.map(\.host) == ["img.example.com"])
  }

  @MainActor
  @Test("SignedReadFailure formats exact Inspector lines for no credentials, 404, and 403")
  func signedReadFailureInspectorLines() {
    let noCreds = PublicLinkHealthStore.SignedReadFailure.classify(
      SignedThumbnailFallbackError.noCredentials(backendSlug: "r2"),
      backendSlug: "r2"
    )
    #expect(
      noCreds.inspectorLine
        == "Couldn't load it with your access key either: no credentials for r2."
    )

    let missing = PublicLinkHealthStore.SignedReadFailure.classify(
      SignedThumbnailFallbackError.missingObject,
      backendSlug: "r2"
    )
    #expect(
      missing.inspectorLine
        == "Couldn't load it with your access key either: the object is missing from the bucket."
    )

    let rejected = PublicLinkHealthStore.SignedReadFailure.classify(
      SignedThumbnailFallbackError.rejected403,
      backendSlug: "r2"
    )
    #expect(
      rejected.inspectorLine
        == "Couldn't load it with your access key either: access key was rejected (403)."
    )
  }

  @MainActor
  @Test("Banner dismissal hides until status changes or check passes")
  func bannerDismissAndReappear() async {
    let prober = StubProber(.unreachable(failure: .dnsFailed, testedKey: "a.jpg"))
    let store = PublicLinkHealthStore(prober: prober, sampleKeyProvider: { _ in "a.jpg" })

    await store.checkBackend(slug: "r2", bucket: "b", urlPrefix: "https://img.example.com")
    #expect(store.activeBannerEntries.count == 1)

    // Dismiss hides the banner
    store.dismissBanner(hosts: ["img.example.com"])
    #expect(store.activeBannerEntries.isEmpty)

    // Same failure stays dismissed
    await store.checkBackend(slug: "r2", bucket: "b", urlPrefix: "https://img.example.com")
    #expect(store.activeBannerEntries.isEmpty)

    // Different failure kind brings banner back
    await prober.setResult(.unreachable(failure: .http403, testedKey: "a.jpg"))
    await store.checkBackend(slug: "r2", bucket: "b", urlPrefix: "https://img.example.com")
    #expect(store.activeBannerEntries.count == 1)

    // Dismiss again, then pass, then fail with same kind -> reappears because pass cleared dismissal
    store.dismissBanner(hosts: ["img.example.com"])
    #expect(store.activeBannerEntries.isEmpty)

    await prober.setResult(.reachable(latencyMs: 50, testedKey: "a.jpg"))
    await store.checkBackend(slug: "r2", bucket: "b", urlPrefix: "https://img.example.com")
    #expect(store.activeBannerEntries.isEmpty)

    await prober.setResult(.unreachable(failure: .http403, testedKey: "a.jpg"))
    await store.checkBackend(slug: "r2", bucket: "b", urlPrefix: "https://img.example.com")
    #expect(store.activeBannerEntries.count == 1)
  }

  @MainActor
  @Test("relativeCheckedText formats seconds, minutes, and hours")
  func relativeCheckedTextFormatting() {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(PublicLinkHealthStore.relativeCheckedText(from: base, now: base) == "just now")
    #expect(
      PublicLinkHealthStore.relativeCheckedText(from: base, now: base.addingTimeInterval(59))
        == "just now"
    )
    #expect(
      PublicLinkHealthStore.relativeCheckedText(from: base, now: base.addingTimeInterval(60))
        == "1 min ago"
    )
    #expect(
      PublicLinkHealthStore.relativeCheckedText(from: base, now: base.addingTimeInterval(125))
        == "2 min ago"
    )
    #expect(
      PublicLinkHealthStore.relativeCheckedText(from: base, now: base.addingTimeInterval(3600))
        == "1 hr ago"
    )
    #expect(
      PublicLinkHealthStore.relativeCheckedText(from: base, now: base.addingTimeInterval(7200))
        == "2 hr ago"
    )
  }

  @Test("ThumbnailCache invokes signedFallback when public fetch fails and reports outcome")
  func thumbnailCacheSignedFallback() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-fallback-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    guard let jpeg = makeJPEGData() else {
      Issue.record("could not build fixture JPEG")
      return
    }

    let recorder = FallbackRecorder()
    let cache = ThumbnailCache(
      cacheDirectory: directory,
      fetcher: { _ in throw URLError(.cannotFindHost) },
      signedFallback: { slug, key in
        await recorder.recordCall(slug: slug, key: key)
        if key == "missing.jpg" {
          throw SignedThumbnailFallbackError.missingObject
        }
        return jpeg
      },
      onFallback: { request, result in
        Task { await recorder.recordOutcome(sha256: request.sha256, result: result) }
      }
    )

    // Case A: public fails, signed fallback succeeds
    let okReq = ThumbnailRequest(
      sha256: String(repeating: "aa", count: 32),
      sourceURL: URL(string: "https://img.example.com/ok.jpg")!,
      backendSlug: "r2",
      objectKey: "ok.jpg"
    )
    let image = try await cache.image(for: okReq)
    #expect(image != nil)
    #expect(await recorder.calls.count == 1)
    #expect(await recorder.calls.first?.slug == "r2")
    #expect(await recorder.calls.first?.key == "ok.jpg")

    // Case B: public fails, signed fallback also fails
    let badReq = ThumbnailRequest(
      sha256: String(repeating: "bb", count: 32),
      sourceURL: URL(string: "https://img.example.com/missing.jpg")!,
      backendSlug: "r2",
      objectKey: "missing.jpg"
    )
    await #expect(throws: SignedThumbnailFallbackError.missingObject) {
      _ = try await cache.image(for: badReq)
    }

    // Give the onFallback Task a moment to record both outcomes
    for _ in 0..<20 {
      if await recorder.outcomes.count == 2 { break }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    let outcomes = await recorder.outcomes
    #expect(outcomes[okReq.sha256] == true)
    #expect(outcomes[badReq.sha256] == false)
  }

  @Test("PinaxPalette.LinkHealth exposes exact light and dark tokens")
  func paletteLinkHealthTokens() {
    #expect(PinaxPalette.LinkHealth.value(.warningIcon, dark: false).description == "#e3a008")
    #expect(PinaxPalette.LinkHealth.value(.warningIcon, dark: true).description == "#fabd2f")
    #expect(PinaxPalette.LinkHealth.value(.warningText, dark: false).description == "#9a6200")
    #expect(PinaxPalette.LinkHealth.value(.warningText, dark: true).description == "#fabd2f")
    #expect(PinaxPalette.LinkHealth.value(.warningFill, dark: false).description == "#fcf5e1")
    #expect(PinaxPalette.LinkHealth.value(.warningFill, dark: true).description == "#fabd2f@0.12")
    #expect(PinaxPalette.LinkHealth.value(.warningStroke, dark: false).description == "#eedba3")
    #expect(PinaxPalette.LinkHealth.value(.warningStroke, dark: true).description == "#fabd2f@0.32")
    #expect(PinaxPalette.LinkHealth.value(.warningGlyph, dark: false).description == "#ffffff")
    #expect(PinaxPalette.LinkHealth.value(.warningGlyph, dark: true).description == "#1c1c1e")
    #expect(PinaxPalette.LinkHealth.value(.successIcon, dark: false).description == "#3a9a4c")
    #expect(PinaxPalette.LinkHealth.value(.successIcon, dark: true).description == "#6cbf7a")
    #expect(PinaxPalette.LinkHealth.value(.linkAccent, dark: false).description == "#2f6f7a")
    #expect(PinaxPalette.LinkHealth.value(.linkAccent, dark: true).description == "#83a598")
    #expect(PinaxPalette.LinkHealth.value(.secondaryText, dark: false).description == "#6e6e73")
    #expect(PinaxPalette.LinkHealth.value(.secondaryText, dark: true).description == "#98989d")
    #expect(PinaxPalette.LinkHealth.value(.uncheckedIcon, dark: false).description == "#a1a1a6")
    #expect(PinaxPalette.LinkHealth.value(.uncheckedIcon, dark: true).description == "#8e8e93")
    #expect(PinaxPalette.LinkHealth.value(.bannerBodyText, dark: false).description == "#3a3a3c")
    #expect(PinaxPalette.LinkHealth.value(.bannerBodyText, dark: true).description == "#e5e5ea")
  }

  private actor FallbackRecorder {
    struct Call: Equatable {
      let slug: String
      let key: String
    }
    var calls: [Call] = []
    var outcomes: [String: Bool] = [:]

    func recordCall(slug: String, key: String) {
      calls.append(Call(slug: slug, key: key))
    }

    func recordOutcome(sha256: String, result: Result<Void, Error>) {
      switch result {
      case .success: outcomes[sha256] = true
      case .failure: outcomes[sha256] = false
      }
    }
  }

  private func makeJPEGData() -> Data? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
      data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
      space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ), let cgImage = context.makeImage() else {
      return nil
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      data, UTType.jpeg.identifier as CFString, 1, nil
    ) else {
      return nil
    }
    CGImageDestinationAddImage(destination, cgImage, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }
}
