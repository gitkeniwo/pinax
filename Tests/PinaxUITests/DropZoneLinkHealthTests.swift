import AppKit
import CatalogCore
import Combine
import CoreGraphics
import Foundation
@testable import PinaxUI
import SwiftUI
import Testing

@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct DropZoneLinkHealthTests {
  private actor GatedProber: PublicLinkProbing {
    private var nextResult: PublicLinkCheckResult
    private var gated = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var callCount = 0

    init(_ result: PublicLinkCheckResult) {
      self.nextResult = result
    }

    func setGated(_ value: Bool) {
      gated = value
    }

    func setResult(_ result: PublicLinkCheckResult) {
      nextResult = result
    }

    func release() {
      gated = false
      let pending = waiters
      waiters.removeAll()
      for waiter in pending {
        waiter.resume()
      }
    }

    func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult {
      callCount += 1
      if gated {
        await withCheckedContinuation { continuation in
          waiters.append(continuation)
        }
      }
      return nextResult
    }
  }

  private struct StubDropZoneService: DropZoneService {
    func projects() throws -> [Project] {
      [
        Project(
          slug: "blog", name: "Blog", keyPrefix: "blog", backendID: 1,
          createdAt: "2026-08-01T00:00:00Z", updatedAt: "2026-08-01T00:00:00Z"),
      ]
    }

    func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
      PreparedDrop(fileURL: fileURL, projectSlug: projectSlug)
    }

    func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome {
      let name = prepared.fileURL.lastPathComponent
      return UploadOutcome(
        sha256: Hashing.sha256(of: Data(name.utf8)),
        key: "202611/\(name)",
        url: "https://img.example.com/202611/\(name)",
        mime: "image/png",
        originalFilename: name,
        byteSize: 2_400_000,
        width: 2400,
        height: 1600,
        uploadedAt: "2026-11-29T00:00:00Z",
        deduplicated: false,
        dryRun: false
      )
    }

    func moveAsset(
      sha256: String, fromProject: String?, toProject: String?, confirmed: Bool
    ) async throws {}

    func backendInfo(forProjectSlug projectSlug: String?) -> DropZoneBackendInfo? {
      DropZoneBackendInfo(
        slug: "r2",
        bucket: "image-hosting",
        urlPrefix: "https://img.example.com"
      )
    }
  }

  @Test("List and Shelf status text, compression handling, and tooltips match specification")
  func listAndShelfStatusAndTooltips() async throws {
    let prober = GatedProber(.unreachable(failure: .dnsFailed, testedKey: "202611/a.png"))
    let store = PublicLinkHealthStore(prober: prober)
    _ = await store.checkUploadedURL(
      URL(string: "https://img.example.com/202611/a.png")!,
      backendSlug: "r2",
      bucket: "image-hosting",
      urlPrefix: "https://img.example.com",
      key: "202611/a.png"
    )

    let plainOutcome = UploadOutcome(
      sha256: String(repeating: "aa", count: 32),
      key: "202611/a.png",
      url: "https://img.example.com/202611/a.png",
      mime: "image/png",
      originalFilename: "a.png",
      byteSize: 1200,
      width: 800,
      height: 600,
      uploadedAt: "2026-11-29T00:00:00Z",
      deduplicated: false,
      dryRun: false
    )
    let plainCard = DropZoneModel.UploadCard(
      filename: "a.png",
      fileURL: URL(fileURLWithPath: "/tmp/a.png"),
      phase: .done(plainOutcome),
      thumbnail: nil,
      landedAt: Date(),
      projectSlug: "blog",
      backendSlug: "r2"
    )
    let plainStatus = DropZoneCardStatus(card: plainCard, linkHealth: store)
    #expect(plainStatus.kind == .uploaded)
    #expect(plainStatus.listText == "Public link down")
    #expect(plainStatus.shelfText == "Link down")
    #expect(
      plainStatus.help
        == """
        Uploaded to r2, but the public link doesn't open.
        img.example.com: DNS lookup failed.
        Click to open Backend Settings.
        """
    )
    #expect(plainStatus.shelfHelp == plainStatus.help)

    // With compression + format change, List keeps percentage and drops format change from row;
    // Shelf drops both percentage and format change from row; tooltip includes both.
    await prober.setResult(.unreachable(failure: .http403, testedKey: "202611/hero-sunset.png"))
    _ = await store.checkUploadedURL(
      URL(string: "https://img.example.com/202611/hero-sunset.png")!,
      backendSlug: "r2",
      bucket: "image-hosting",
      urlPrefix: "https://img.example.com",
      key: "202611/hero-sunset.png"
    )
    let compressed = CardCompression(
      sourceByteSize: 4_100_000,
      sourceWidth: 2400,
      sourceHeight: 1600,
      sourceMime: "image/png",
      byteSize: 697_000,
      width: 2400,
      height: 1600,
      mime: "image/jpeg",
      options: CompressionOptions(longestEdge: nil, quality: 85, removesMetadata: true)
    )
    let compressedCard = DropZoneModel.UploadCard(
      filename: "hero-sunset.png",
      fileURL: URL(fileURLWithPath: "/tmp/hero-sunset.png"),
      phase: .done(plainOutcome),
      thumbnail: nil,
      landedAt: Date(),
      projectSlug: "blog",
      compression: compressed,
      backendSlug: nil // Also verifies fallback matching via DomainHost.host(outcome.url)
    )
    let compressedStatus = DropZoneCardStatus(card: compressedCard, linkHealth: store)
    #expect(compressedStatus.listText == "Public link down · −83%")
    #expect(compressedStatus.shelfText == "Link down")
    #expect(
      compressedStatus.help
        == """
        Uploaded to r2, but the public link doesn't open.
        img.example.com: HTTP 403 Forbidden.
        Compressed −83% · PNG → JPEG.
        Click to open Backend Settings.
        """
    )
    #expect(compressedStatus.shelfHelp == compressedStatus.help)

    // Compression with same format omits formatChange from tooltip
    let sameFormatCompression = CardCompression(
      sourceByteSize: 1_000_000,
      sourceWidth: 1600,
      sourceHeight: 1000,
      sourceMime: "image/jpeg",
      byteSize: 500_000,
      width: 1600,
      height: 1000,
      mime: "image/jpeg",
      options: CompressionOptions(longestEdge: nil, quality: 85, removesMetadata: true)
    )
    let sameFormatCard = DropZoneModel.UploadCard(
      filename: "same.jpg",
      fileURL: URL(fileURLWithPath: "/tmp/same.jpg"),
      phase: .done(plainOutcome),
      thumbnail: nil,
      landedAt: Date(),
      projectSlug: "blog",
      compression: sameFormatCompression,
      backendSlug: "r2"
    )
    let sameFormatStatus = DropZoneCardStatus(card: sameFormatCard, linkHealth: store)
    #expect(
      sameFormatStatus.help
        == """
        Uploaded to r2, but the public link doesn't open.
        img.example.com: HTTP 403 Forbidden.
        Compressed −50%.
        Click to open Backend Settings.
        """
    )
  }

  @Test("Card shows Just now while HEAD check runs, swaps to warning on failure, opens settings on click, and clears on recovery")
  func liveLifecycleAndClickAndRecovery() async throws {
    let prober = GatedProber(.unreachable(failure: .dnsFailed, testedKey: "202611/shot.png"))
    await prober.setGated(true)
    let store = PublicLinkHealthStore(
      prober: prober,
      sampleKeyProvider: { _ in "202611/shot.png" }
    )
    let cacheDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-dzlh-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: cacheDir) }
    let thumbnails = ThumbnailCache(cacheDirectory: cacheDir)
    let model = DropZoneModel(
      service: StubDropZoneService(),
      thumbnails: thumbnails,
      linkHealth: store
    )
    model.copiesURLsAutomatically = false
    model.loadProjects()
    model.selectedProjectSlug = "blog"

    var openedSlugs: [String] = []
    model.onOpenBackendSettings = { openedSlugs.append($0) }

    var modelChangeCount = 0
    let cancellable = model.objectWillChange.sink { _ in
      modelChangeCount += 1
    }
    defer { cancellable.cancel() }

    model.drop(fileURLs: [URL(fileURLWithPath: "/tmp/shot.png")])
    await waitUntil { model.cards.first.map { !$0.phase.isPending } == true }
    await waitUntil { await prober.callCount == 1 }

    // While HEAD check is in flight: shows "Just now", no warning
    let card = try #require(model.cards.first)
    #expect(DropZoneCardStatus(card: card, linkHealth: store).listText == "Just now")
    #expect(DropZoneCardStatus(card: card, linkHealth: store).shelfText == "Just now")
    #expect(DropZoneCardStatus(card: card, linkHealth: store).linkWarning == nil)

    // Release HEAD probe failure -> warning appears and model notifies observers
    let changesBeforeFailure = modelChangeCount
    await prober.release()
    await waitUntil { store.entry(forBackendSlug: "r2")?.state.result != nil }

    #expect(modelChangeCount > changesBeforeFailure)
    #expect(DropZoneCardStatus(card: card, linkHealth: store).listText == "Public link down")
    #expect(DropZoneCardStatus(card: card, linkHealth: store).shelfText == "Link down")

    // List view renders "Public link down" button (12 pt) and invokes callback on click
    let state = DropZoneViewState()
    let listView = ResultCardView(card: card, model: model, state: state)
    let listButtons = collectViews(listView.body, as: DropZoneLinkWarningButton.self)
    #expect(listButtons.count == 1)
    let listWarningButton = try #require(listButtons.first)
    #expect(listWarningButton.title == "Public link down")
    #expect(listWarningButton.iconSize == 12)
    #expect(listWarningButton.fontSize == 12)
    listWarningButton.action()
    #expect(openedSlugs == ["r2"])

    // Shelf view renders "Link down" button (11/11.5 pt) and invokes callback on click
    let shelfView = ShelfCellView(card: card, model: model, state: state)
    // Once in each of the cell's fits: beside the token, and above it.
    let shelfButtons = collectViews(shelfView.body, as: DropZoneLinkWarningButton.self)
    #expect(shelfButtons.count == 2)
    #expect(Set(shelfButtons.map(\.title)) == ["Link down"])
    let shelfWarningButton = try #require(shelfButtons.first)
    #expect(shelfWarningButton.title == "Link down")
    #expect(shelfWarningButton.iconSize == 11)
    #expect(shelfWarningButton.fontSize == 11.5)
    shelfWarningButton.action()
    #expect(openedSlugs == ["r2", "r2"])

    // Recovery clears warning back to "Just now"
    await prober.setResult(.reachable(latencyMs: 95, testedKey: "202611/shot.png"))
    _ = await store.checkBackend(
      slug: "r2",
      bucket: "image-hosting",
      urlPrefix: "https://img.example.com"
    )
    let recoveredStatus = DropZoneCardStatus(card: card, linkHealth: store)
    #expect(recoveredStatus.linkWarning == nil)
    #expect(recoveredStatus.listText == "Just now")
    #expect(recoveredStatus.shelfText == "Just now")
    #expect(
      collectViews(ResultCardView(card: card, model: model, state: state).body, as: DropZoneLinkWarningButton.self)
        .isEmpty
    )
    #expect(
      collectViews(ShelfCellView(card: card, model: model, state: state).body, as: DropZoneLinkWarningButton.self)
        .isEmpty
    )
  }

  @Test("Warning status line in List keeps the exact same card height as normal uploaded cards")
  func listWarningCardHeightMatchesNormalCard() async throws {
    let prober = GatedProber(.reachable(latencyMs: 40, testedKey: "202611/a.png"))
    let store = PublicLinkHealthStore(prober: prober)
    let cacheDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-dzlh-height-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: cacheDir) }

    let model = DropZoneModel(
      service: StubDropZoneService(),
      thumbnails: ThumbnailCache(cacheDirectory: cacheDir),
      linkHealth: store
    )
    model.copiesURLsAutomatically = false
    model.loadProjects()
    model.selectedProjectSlug = "blog"

    let outcome = UploadOutcome(
      sha256: String(repeating: "ab", count: 32),
      key: "202611/a.png",
      url: "https://img.example.com/202611/a.png",
      mime: "image/png",
      originalFilename: "a.png",
      byteSize: 1200,
      width: 800,
      height: 600,
      uploadedAt: "2026-11-29T00:00:00Z",
      deduplicated: false,
      dryRun: false
    )
    let card = DropZoneModel.UploadCard(
      filename: "a.png",
      fileURL: URL(fileURLWithPath: "/tmp/a.png"),
      phase: .done(outcome),
      thumbnail: nil,
      landedAt: Date(),
      projectSlug: "blog",
      backendSlug: "r2"
    )

    let normalHeight = await hostedCardHeight(ResultCardView(card: card, model: model, state: DropZoneViewState()), id: card.id)

    await prober.setResult(.unreachable(failure: .dnsFailed, testedKey: "202611/a.png"))
    _ = await store.checkUploadedURL(
      URL(string: outcome.url)!,
      backendSlug: "r2",
      bucket: "image-hosting",
      urlPrefix: "https://img.example.com",
      key: outcome.key
    )
    let warningHeight = await hostedCardHeight(
      ResultCardView(card: card, model: model, state: DropZoneViewState()), id: card.id)
    #expect(normalHeight > 0)
    #expect(
      Swift.abs(normalHeight - warningHeight) <= 1.0,
      "normal=\(normalHeight) warning=\(warningHeight)")
  }

  nonisolated private func pumpRunLoop(until date: Date) {
    RunLoop.main.run(until: date)
  }

  private func hostedCardHeight(_ cardView: ResultCardView, id: UUID) async -> CGFloat {
    let box = HeightBox()
    let width = DropZonePanel.defaultSize.width - 2 * DesignMetrics.spacing.m
    let root = cardView
      .frame(width: width)
      .fixedSize(horizontal: false, vertical: true)
      .coordinateSpace(name: DropZoneView.space)
      .onPreferenceChange(DropZoneLayoutKey.self) { frames in
        if let rect = frames[DropZoneLayoutKey.Part(card: id, role: .card)] {
          box.height = rect.height
        }
      }
    let host = NSHostingView(rootView: root)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 240),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    let deadline = Date().addingTimeInterval(2)
    while box.height == 0 && Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.02))
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return box.height
  }

  private func waitUntil(_ condition: @escaping () async -> Bool) async {
    for _ in 0..<200 {
      if await condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

@MainActor
private final class HeightBox {
  var height: CGFloat = 0
}
