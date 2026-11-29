import AppKit
import CatalogCore
import Foundation
@testable import PinaxUI
import SwiftUI
import Testing

@MainActor
@Suite(.serialized)
struct InspectorLinkHealthTests {
  private actor StubProber: PublicLinkProbing {
    private var nextResult: PublicLinkCheckResult

    init(_ result: PublicLinkCheckResult) {
      self.nextResult = result
    }

    func setResult(_ result: PublicLinkCheckResult) {
      self.nextResult = result
    }

    func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult {
      nextResult
    }
  }

  private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
      value = max(value, nextValue())
    }
  }

  private struct NoticeHarness: View {
    @ObservedObject var linkHealth: PublicLinkHealthStore
    let details: CatalogAssetDetails
    let onOpenBackendSettings: () -> Void
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
      InspectorLinkHealthNotice(
        linkHealth: linkHealth,
        details: details,
        onOpenBackendSettings: onOpenBackendSettings
      )
      .background(
        GeometryReader { geo in
          Color.clear.preference(key: HeightKey.self, value: geo.size.height)
        }
      )
      .onPreferenceChange(HeightKey.self, perform: onHeightChange)
    }
  }

  @MainActor
  private final class HeightRecorder {
    var height: CGFloat = -1
  }

  private func makeFixture(
    prober: StubProber = StubProber(.reachable(latencyMs: 42, testedKey: "blog/asset-0.png"))
  ) async throws -> (
    app: PinaxAppModel, gallery: GalleryModel, linkHealth: PublicLinkHealthStore, directory: URL
  ) {
    let (database, directory) = try makeUITestDatabase()
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T09:30:00Z", projectSlug: "blog")
    let defaults = try #require(UserDefaults(suiteName: "pinaxui-inspector-lh-\(UUID().uuidString)"))
    let app = PinaxAppModel(
      dockIcon: inertDockIcon,
      defaults: defaults,
      databaseOpener: { database }
    )
    await app.start()
    let linkHealth = PublicLinkHealthStore(
      prober: prober,
      sampleKeyProvider: { _ in "blog/asset-0.png" }
    )
    let gallery = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbs", isDirectory: true),
        fetcher: { _ in throw URLError(.unsupportedURL) }
      ),
      linkHealth: linkHealth
    )
    await gallery.loadInitialData()
    gallery.select(gallery.rows[0], mode: .replace)
    await settle { gallery.selectedDetails != nil }
    return (app, gallery, linkHealth, directory)
  }

  nonisolated private func pumpRunLoop(until date: Date) {
    RunLoop.main.run(until: date)
  }

  private func spin(_ seconds: TimeInterval = 0.25) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.05))
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  private func settle(until condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(5)
    while !condition(), Date() < deadline {
      await spin(0.05)
    }
    await spin(0.15)
  }

  private func hostInspector(_ gallery: GalleryModel, identityProbe: (() -> Void)? = nil) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: GalleryWidthBudget.inspectorWidth, height: 900),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView: AssetInspectorView(model: gallery, identityProbe: identityProbe)
    )
    window.orderFront(nil)
    return window
  }

  private func renderedTextStrings(in root: Any) -> [String] {
    var result: [String] = []
    var visited = 0
    func walk(_ value: Any) {
      visited += 1
      if visited > 500 { return }
      if let text = value as? Text {
        let described = String(describing: text)
        result.append(described)
        return
      }
      let mirror = Mirror(reflecting: value)
      if mirror.displayStyle == .class { return }
      for child in mirror.children {
        walk(child.value)
      }
    }
    walk(root)
    return result
  }

  private func bodyTextBlob(for notice: InspectorLinkHealthNotice) -> String {
    renderedTextStrings(in: notice.body)
      .joined(separator: "\n")
      .replacingOccurrences(of: "\\'", with: "'")
  }

  @Test("Notice is hidden when unchecked or reachable, appears on failure, and disappears on pass")
  func noticeVisibilityLifecycle() async throws {
    let prober = StubProber(.unreachable(failure: .dnsFailed, testedKey: "blog/asset-0.png"))
    let fixture = try await makeFixture(prober: prober)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }

    var identityAppearCount = 0
    let inspectorWindow = hostInspector(fixture.gallery) { identityAppearCount += 1 }
    defer { inspectorWindow.orderOut(nil) }

    let details = try #require(fixture.gallery.selectedDetails)
    let recorder = HeightRecorder()
    let noticeWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 260, height: 200),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    noticeWindow.contentView = NSHostingView(
      rootView: NoticeHarness(
        linkHealth: fixture.linkHealth,
        details: details,
        onOpenBackendSettings: {},
        onHeightChange: { recorder.height = $0 }
      )
      .frame(width: 260)
    )
    noticeWindow.orderFront(nil)
    defer { noticeWindow.orderOut(nil) }

    // 1. Unchecked: notice is absent (zero height, empty view body).
    await settle { recorder.height == 0 }
    #expect(recorder.height == 0)
    #expect(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth) == nil)

    // 2. Reachable check: notice stays hidden.
    await prober.setResult(.reachable(latencyMs: 64, testedKey: "blog/asset-0.png"))
    await fixture.linkHealth.checkBackend(
      slug: "r2", bucket: "images", urlPrefix: "https://img.example.com"
    )
    await spin(0.2)
    #expect(recorder.height == 0)
    #expect(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth) == nil)

    // 3. Failing check: notice appears immediately and Inspector keeps its root identity.
    await prober.setResult(.unreachable(failure: .dnsFailed, testedKey: "blog/asset-0.png"))
    await fixture.linkHealth.checkBackend(
      slug: "r2", bucket: "images", urlPrefix: "https://img.example.com"
    )
    await settle { recorder.height > 0 }
    #expect(recorder.height > 40)
    #expect(identityAppearCount == 1)

    let notice = InspectorLinkHealthNotice(
      linkHealth: fixture.linkHealth,
      details: details,
      onOpenBackendSettings: {}
    )
    let blob = bodyTextBlob(for: notice)
    #expect(blob.contains("Public link doesn't open"))
    #expect(blob.contains("img.example.com: DNS lookup failed."))
    #expect(blob.contains("Preview loaded with your access key."))
    #expect(blob.contains("Backend Settings…"))

    // 4. Subsequent passing check: notice disappears automatically; root identity remains intact.
    await prober.setResult(.reachable(latencyMs: 80, testedKey: "blog/asset-0.png"))
    await fixture.linkHealth.checkBackend(
      slug: "r2", bucket: "images", urlPrefix: "https://img.example.com"
    )
    await settle { recorder.height == 0 }
    #expect(recorder.height == 0)
    #expect(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth) == nil)
    #expect(identityAppearCount == 1)
  }

  @Test("State A vs State B signed-read failure copy matches spec verbatim")
  func stateAAndStateBCopy() async throws {
    let prober = StubProber(.unreachable(failure: .http403, testedKey: "blog/asset-0.png"))
    let fixture = try await makeFixture(prober: prober)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }

    await fixture.linkHealth.checkBackend(
      slug: "r2", bucket: "images", urlPrefix: "https://img.example.com"
    )
    let details = try #require(fixture.gallery.selectedDetails)
    let sha = details.item.asset.sha256

    // State A: loaded with access key
    fixture.linkHealth.recordSignedFallback(
      sha256: sha,
      backendSlug: "r2",
      objectKey: details.item.asset.key,
      urlPrefix: "https://img.example.com",
      bucket: "images",
      outcome: .loadedWithAccessKey
    )
    let stateA = try #require(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth))
    #expect(stateA.reasonLine == "img.example.com: HTTP 403 Forbidden.")
    #expect(stateA.signedReadLine == "Preview loaded with your access key.")

    // State B: no credentials
    fixture.linkHealth.recordSignedFallback(
      sha256: sha,
      backendSlug: "r2",
      objectKey: details.item.asset.key,
      outcome: .failed(.noCredentials(backendSlug: "r2"))
    )
    let noCreds = try #require(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth))
    #expect(
      noCreds.signedReadLine
        == "Couldn't load it with your access key either: no credentials for r2.")

    // State B: missing object
    fixture.linkHealth.recordSignedFallback(
      sha256: sha,
      backendSlug: "r2",
      objectKey: details.item.asset.key,
      outcome: .failed(.missingObject)
    )
    let missing = try #require(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth))
    #expect(
      missing.signedReadLine
        == "Couldn't load it with your access key either: the object is missing from the bucket.")

    // State B: rejected 403
    fixture.linkHealth.recordSignedFallback(
      sha256: sha,
      backendSlug: "r2",
      objectKey: details.item.asset.key,
      outcome: .failed(.rejected403)
    )
    let rejected = try #require(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth))
    #expect(
      rejected.signedReadLine
        == "Couldn't load it with your access key either: access key was rejected (403).")

    let notice = InspectorLinkHealthNotice(
      linkHealth: fixture.linkHealth,
      details: details,
      onOpenBackendSettings: {}
    )
    #expect(
      bodyTextBlob(for: notice).contains(
        "Couldn't load it with your access key either: access key was rejected (403)."))
  }

  @Test("Backend Settings… button invokes callback with the asset's backend slug")
  func backendSettingsCallback() async throws {
    let prober = StubProber(.unreachable(failure: .tlsError, testedKey: "blog/asset-0.png"))
    let fixture = try await makeFixture(prober: prober)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }

    await fixture.linkHealth.checkBackend(
      slug: "r2", bucket: "images", urlPrefix: "https://img.example.com"
    )
    let details = try #require(fixture.gallery.selectedDetails)

    var openedSlug: String?
    fixture.gallery.onOpenBackendSettings = { openedSlug = $0 }
    let notice = InspectorLinkHealthNotice(
      linkHealth: fixture.linkHealth,
      details: details,
      onOpenBackendSettings: { [gallery = fixture.gallery] in
        gallery.onOpenBackendSettings?(details.item.backend.slug)
      }
    )
    let action = try #require(
      buttonAction(in: notice.body, label: { "\($0)".contains("Backend Settings…") }))
    action()
    #expect(openedSlug == "r2")
  }

  @Test("Host matching ignores unrelated domains and honors any passing check for that host")
  func hostMatchingRules() async throws {
    let prober = StubProber(.unreachable(failure: .timedOut, testedKey: "blog/asset-0.png"))
    let fixture = try await makeFixture(prober: prober)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }

    let details = try #require(fixture.gallery.selectedDetails)

    // Backend slug is "r2" whose current prefix was moved to new.example.com and failed,
    // while the selected asset's link is still on img.example.com -> notice must not show.
    await fixture.linkHealth.checkBackend(
      slug: "r2", bucket: "images", urlPrefix: "https://new.example.com"
    )
    #expect(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth) == nil)

    // Another backend with host img.example.com fails -> fallback match by host shows notice.
    await fixture.linkHealth.checkBackend(
      slug: "cdn-mirror", bucket: "images", urlPrefix: "https://img.example.com"
    )
    let shown = try #require(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth))
    #expect(shown.reasonLine == "img.example.com: No response in 10 s.")
    #expect(shown.backendSlug == "r2")

    // Any passing check for img.example.com hides the notice immediately.
    await prober.setResult(.reachable(latencyMs: 30, testedKey: "blog/asset-0.png"))
    await fixture.linkHealth.checkBackend(
      slug: "cdn-primary", bucket: "images", urlPrefix: "https://img.example.com"
    )
    #expect(
      InspectorLinkHealthNotice.presentation(for: details, in: fixture.linkHealth) == nil)
  }
}
