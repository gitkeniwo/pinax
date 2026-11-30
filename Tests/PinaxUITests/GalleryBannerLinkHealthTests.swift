import AppKit
import CatalogCore
import Foundation
@testable import PinaxUI
import SwiftUI
import Testing

@MainActor
@Suite(.serialized)
struct GalleryBannerLinkHealthTests {
  private actor StubProber: PublicLinkProbing {
    private var resultsByHost: [String: PublicLinkCheckResult] = [:]

    func setResult(_ result: PublicLinkCheckResult, forHost host: String) {
      resultsByHost[host] = result
    }

    func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult {
      let host = url.host() ?? ""
      return resultsByHost[host] ?? .reachable(latencyMs: 50, testedKey: testedKey)
    }
  }

  private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
      value = max(value, nextValue())
    }
  }

  private struct BannerHarness: View {
    @ObservedObject var linkHealth: PublicLinkHealthStore
    let onOpenBackendSettings: (String) -> Void
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
      DomainHealthBanner(linkHealth: linkHealth, onOpenBackendSettings: onOpenBackendSettings)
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

  /// Extracts menu item `(title, action)` pairs from a SwiftUI `Menu` containing
  /// a `ForEach<Array<PublicLinkHealthStore.DomainEntry>, String, Button<Text>>`.
  private func menuButtonActions(in view: Any) -> [(title: String, action: () -> Void)] {
    var results: [(String, () -> Void)] = []
    var visited = 0
    func walk(_ node: Any) {
      visited += 1
      if visited > 500 { return }
      let mirror = Mirror(reflecting: node)
      if let data = mirror.descendant("data") as? [PublicLinkHealthStore.DomainEntry],
         let content = mirror.descendant("content") as? (PublicLinkHealthStore.DomainEntry) -> Button<Text>
      {
        for entry in data {
          let button = content(entry)
          let title = DomainHealthBanner.menuItemTitle(for: entry)
          if let action = buttonAction(in: button, label: { "\($0)".contains(title) }) {
            results.append((title, action))
          }
        }
        return
      }
      if mirror.displayStyle == .class { return }
      for child in mirror.children {
        walk(child.value)
      }
    }
    walk(view)
    return results
  }

  private func renderedTextStrings(in root: Any) -> [String] {
    var result: [String] = []
    var visited = 0
    func walk(_ value: Any) {
      visited += 1
      if visited > 500 { return }
      if let text = value as? Text {
        result.append(String(describing: text))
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

  @Test("Single-domain, two-domain, and three-domain banner copy and menu labels")
  func bannerCopyAndMenuLabels() async {
    let prober = StubProber()
    let store = PublicLinkHealthStore(prober: prober, sampleKeyProvider: { _ in "a.jpg" })

    #expect(DomainHealthBanner.bannerCopy(for: store.activeBannerEntries) == nil)

    // 1 domain
    await prober.setResult(
      .unreachable(failure: .dnsFailed, testedKey: "a.jpg"), forHost: "img.example.com")
    await store.checkBackend(slug: "r2", bucket: "b1", urlPrefix: "https://img.example.com")
    let oneCopy = DomainHealthBanner.bannerCopy(for: store.activeBannerEntries)
    #expect(oneCopy?.emphasizedPrefix == "img.example.com")
    #expect(oneCopy?.bodySuffix == " isn't opening. Thumbnails are loading with your access key.")
    #expect(
      oneCopy?.fullSentence
        == "img.example.com isn't opening. Thumbnails are loading with your access key.")

    // 2 domains (sorted by host: cdn.example.net, img.example.com)
    await prober.setResult(
      .unreachable(failure: .http403, testedKey: "a.jpg"), forHost: "cdn.example.net")
    await store.checkBackend(slug: "b2", bucket: "b2", urlPrefix: "https://cdn.example.net")
    let twoCopy = DomainHealthBanner.bannerCopy(for: store.activeBannerEntries)
    #expect(twoCopy?.emphasizedPrefix == "2 domains")
    #expect(
      twoCopy?.bodySuffix
        == " aren't opening: cdn.example.net, img.example.com. Thumbnails are loading with your access key."
    )
    #expect(
      store.activeBannerEntries.map(DomainHealthBanner.menuItemTitle(for:))
        == ["b2 — cdn.example.net", "r2 — img.example.com"])

    // 3 domains -> "and 1 more"
    await prober.setResult(
      .unreachable(failure: .timedOut, testedKey: "a.jpg"), forHost: "media.example.org")
    await store.checkBackend(slug: "s3", bucket: "b3", urlPrefix: "https://media.example.org")
    let threeCopy = DomainHealthBanner.bannerCopy(for: store.activeBannerEntries)
    #expect(threeCopy?.emphasizedPrefix == "3 domains")
    #expect(
      threeCopy?.bodySuffix
        == " aren't opening: cdn.example.net, img.example.com and 1 more. Thumbnails are loading with your access key."
    )

    let banner = DomainHealthBanner(linkHealth: store) { _ in }
    let blob = renderedTextStrings(in: banner.body).joined(separator: "\n")
    #expect(blob.contains("3 domains"))
    #expect(blob.contains("cdn.example.net, img.example.com and 1 more"))
    #expect(blob.contains("Backend Settings"))
  }

  @Test("Banner height is 34 pt, buttons invoke Backend Settings, and Dismiss hides until recovery")
  func bannerActionsDismissAndRecovery() async throws {
    let prober = StubProber()
    let store = PublicLinkHealthStore(prober: prober, sampleKeyProvider: { _ in "a.jpg" })

    var openedSlugs: [String] = []
    let recorder = HeightRecorder()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 60),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView: BannerHarness(
        linkHealth: store,
        onOpenBackendSettings: { openedSlugs.append($0) },
        onHeightChange: { recorder.height = $0 }
      )
      .frame(width: 800)
    )
    window.orderFront(nil)
    defer { window.orderOut(nil) }

    // Empty initially
    await settle { recorder.height == 0 }
    #expect(recorder.height == 0)

    // 1 failing domain -> 34 pt tall
    await prober.setResult(
      .unreachable(failure: .dnsFailed, testedKey: "a.jpg"), forHost: "img.example.com")
    await store.checkBackend(slug: "r2", bucket: "b1", urlPrefix: "https://img.example.com")
    await settle { recorder.height == 34 }
    #expect(recorder.height == 34)

    let singleBanner = DomainHealthBanner(linkHealth: store) { openedSlugs.append($0) }
    let singleSettings = try #require(
      buttonAction(in: singleBanner.body, label: { "\($0)".contains("Backend Settings…") }))
    singleSettings()
    #expect(openedSlugs == ["r2"])

    // Add a second failing domain -> switches to pull-down menu items
    await prober.setResult(
      .unreachable(failure: .http403, testedKey: "a.jpg"), forHost: "cdn.example.net")
    await store.checkBackend(slug: "b2", bucket: "b2", urlPrefix: "https://cdn.example.net")
    await spin(0.15)
    #expect(recorder.height == 34)

    let multiBanner = DomainHealthBanner(linkHealth: store) { openedSlugs.append($0) }
    let menuActions = menuButtonActions(in: multiBanner.body)
    #expect(menuActions.map(\.title) == ["b2 — cdn.example.net", "r2 — img.example.com"])
    menuActions[0].action()
    menuActions[1].action()
    #expect(openedSlugs == ["r2", "b2", "r2"])

    // Dismiss hides banner for both domains
    let dismiss = try #require(
      buttonAction(in: multiBanner.body, label: { "\($0)".contains("Circle") }))
    dismiss()
    await settle { recorder.height == 0 }
    #expect(store.activeBannerEntries.isEmpty)
    #expect(recorder.height == 0)

    // Recovery on img.example.com clears dismissal so a later failure brings the banner back
    await prober.setResult(
      .reachable(latencyMs: 35, testedKey: "a.jpg"), forHost: "img.example.com")
    await store.checkBackend(slug: "r2", bucket: "b1", urlPrefix: "https://img.example.com")
    #expect(store.activeBannerEntries.isEmpty)

    await prober.setResult(
      .unreachable(failure: .dnsFailed, testedKey: "a.jpg"), forHost: "img.example.com")
    await store.checkBackend(slug: "r2", bucket: "b1", urlPrefix: "https://img.example.com")
    await settle { recorder.height == 34 }
    #expect(store.activeBannerEntries.map(\.host) == ["img.example.com"])

    // Passing check clears the banner automatically
    await prober.setResult(
      .reachable(latencyMs: 40, testedKey: "a.jpg"), forHost: "img.example.com")
    await store.checkBackend(slug: "r2", bucket: "b1", urlPrefix: "https://img.example.com")
    await settle { recorder.height == 0 }
    #expect(store.activeBannerEntries.isEmpty)
  }

  @Test("GalleryView mounts DomainHealthBanner below FindStrip and pushes grid down by 34 pt")
  func galleryViewMountsBannerBelowFindStrip() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T09:30:00Z", projectSlug: "blog")

    let prober = StubProber()
    let linkHealth = PublicLinkHealthStore(
      prober: prober, sampleKeyProvider: { _ in "blog/asset-0.png" })

    let model = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbs", isDirectory: true),
        fetcher: { _ in throw URLError(.unsupportedURL) }
      ),
      linkHealth: linkHealth
    )
    model.isSearchPresented = true

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(rootView: GalleryView(model: model))
    window.orderFront(nil)
    defer { window.orderOut(nil) }

    func frameInWindow(matching predicate: (NSView) -> Bool) -> NSRect? {
      var stack: [NSView] = [window.contentView!]
      while let view = stack.popLast() {
        stack.append(contentsOf: view.subviews)
        guard !view.isHiddenOrHasHiddenAncestor else { continue }
        if predicate(view) {
          return view.convert(view.bounds, to: nil)
        }
      }
      return nil
    }

    func isCenterGridScrollView(_ view: NSView) -> Bool {
      guard view is NSScrollView else { return false }
      let rect = view.convert(view.bounds, to: nil)
      return rect.minX > 150 && rect.height > 200
    }

    await settle {
      !model.rows.isEmpty
        && frameInWindow {
          ($0 as? NSTextField)?.placeholderString == "Search filename, key, note"
        } != nil
        && frameInWindow(matching: isCenterGridScrollView) != nil
    }

    let searchBefore = try #require(
      frameInWindow { ($0 as? NSTextField)?.placeholderString == "Search filename, key, note" })
    let gridBefore = try #require(frameInWindow(matching: isCenterGridScrollView))

    // Trigger domain failure -> banner appears between FindStrip and grid, shifting grid down 34 pt
    await prober.setResult(
      .unreachable(failure: .dnsFailed, testedKey: "blog/asset-0.png"), forHost: "img.example.com")
    await linkHealth.checkBackend(
      slug: "r2", bucket: "images", urlPrefix: "https://img.example.com"
    )
    await settle {
      guard let gridAfter = frameInWindow(matching: isCenterGridScrollView) else { return false }
      return abs((gridBefore.height - gridAfter.height) - 34) < 1
    }

    let searchDuring = try #require(
      frameInWindow { ($0 as? NSTextField)?.placeholderString == "Search filename, key, note" })
    let gridDuring = try #require(frameInWindow(matching: isCenterGridScrollView))

    // FindStrip stays in place; only the grid shrinks/moves down by 34 pt.
    #expect(
      abs(searchBefore.minY - searchDuring.minY) < 0.5,
      "searchBefore=\(searchBefore) searchDuring=\(searchDuring)")
    #expect(
      abs((gridBefore.maxY - gridDuring.maxY) - 34) < 1,
      "gridBefore=\(gridBefore) gridDuring=\(gridDuring) searchBefore=\(searchBefore) searchDuring=\(searchDuring)")
    #expect(searchDuring.minY > gridDuring.maxY)

    // Dismissing banner restores the grid's original position while FindStrip stays put.
    linkHealth.dismissBanner(hosts: ["img.example.com"])
    await settle {
      guard let gridAfterDismiss = frameInWindow(matching: isCenterGridScrollView) else {
        return false
      }
      return abs(gridAfterDismiss.height - gridBefore.height) < 1
    }
    let searchAfterDismiss = try #require(
      frameInWindow { ($0 as? NSTextField)?.placeholderString == "Search filename, key, note" })
    #expect(abs(searchBefore.minY - searchAfterDismiss.minY) < 0.5)
  }
}
