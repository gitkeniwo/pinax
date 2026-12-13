import AppKit
import CatalogCore
import CryptoKit
import Foundation
@testable import PinaxUI
import Testing

@MainActor
@Suite(.serialized) struct AppActivationAndDelegateMemoryTests {
  private func randomSHA256() -> String {
    let data = Data(UUID().uuidString.utf8)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func makeTestApp() async throws -> (
    app: PinaxAppModel, databaseDir: URL, suite: String
  ) {
    _ = NSApplication.shared
    let (database, dir) = try makeUITestDatabase()
    let suite = "pinaxui-lifecycle-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let app = PinaxAppModel(
      dockIcon: inertDockIcon,
      defaults: defaults,
      databaseOpener: { database }
    )
    await app.start()
    return (app, dir, suite)
  }

  @Test("PinaxAppDelegate.windowWillClose clears ThumbnailCache memory while preserving disk files")
  func windowWillCloseClearsMemoryCacheAndKeepsDisk() async throws {
    let (app, dir, suite) = try await makeTestApp()
    defer {
      try? FileManager.default.removeItem(at: dir)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    let gallery = try #require(app.gallery)
    let sha = randomSHA256()
    let req = ThumbnailRequest(
      sha256: sha,
      sourceURL: URL(string: "https://img.example.com/test/\(sha).jpg")!
    )
    let diskURL = gallery.thumbnails.fileURL(for: req)
    defer {
      gallery.thumbnails.clearMemoryCache()
      try? FileManager.default.removeItem(at: diskURL)
      try? FileManager.default.removeItem(at: gallery.thumbnails.infoURL(for: req))
    }

    let jpeg = try #require(makeJPEGData(width: 512, height: 512))
    let stored = try #require(await gallery.thumbnails.store(data: jpeg, for: req))
    #expect(gallery.thumbnails.peekMemoryImage(for: sha) === stored)
    let diskPath = diskURL.path
    #expect(FileManager.default.fileExists(atPath: diskPath))

    let delegate = PinaxAppDelegate()
    delegate.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.identifier = NSUserInterfaceItemIdentifier("pinax.gallery")
    window.orderFront(nil)
    AppActivation.syncActivationPolicy()

    // Closing the gallery window drops policy to .accessory and clears memory cache immediately.
    window.close()
    withExtendedLifetime(delegate) {}

    #expect(gallery.thumbnails.peekMemoryImage(for: sha) == nil)
    #expect(FileManager.default.fileExists(atPath: diskPath))
    let reloaded = await gallery.thumbnails.cachedImage(for: req)
    #expect(reloaded != nil)
  }

  @Test("Closing gallery window clears ThumbnailCache memory even if Settings stays open")
  func closingGalleryWhileSettingsRemainsOpenClearsMemoryCache() async throws {
    let (app, dir, suite) = try await makeTestApp()
    defer {
      try? FileManager.default.removeItem(at: dir)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    let gallery = try #require(app.gallery)
    let sha = randomSHA256()
    let req = ThumbnailRequest(
      sha256: sha,
      sourceURL: URL(string: "https://img.example.com/test/\(sha).jpg")!
    )
    defer {
      gallery.thumbnails.clearMemoryCache()
      try? FileManager.default.removeItem(at: gallery.thumbnails.fileURL(for: req))
      try? FileManager.default.removeItem(at: gallery.thumbnails.infoURL(for: req))
    }

    let jpeg = try #require(makeJPEGData(width: 512, height: 512))
    _ = try #require(await gallery.thumbnails.store(data: jpeg, for: req))
    #expect(gallery.thumbnails.peekMemoryImage(for: sha) != nil)

    let delegate = PinaxAppDelegate()
    delegate.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))

    let settings = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    settings.isReleasedWhenClosed = false
    settings.identifier = NSUserInterfaceItemIdentifier("com_apple_SwiftUI.Settings_window")
    settings.orderFront(nil)
    defer { settings.close() }

    let galleryWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    galleryWindow.isReleasedWhenClosed = false
    galleryWindow.identifier = NSUserInterfaceItemIdentifier("pinax.gallery")
    galleryWindow.orderFront(nil)

    AppActivation.syncActivationPolicy()
    galleryWindow.close()
    withExtendedLifetime(delegate) {}

    #expect(gallery.thumbnails.peekMemoryImage(for: sha) == nil)
    #expect(FileManager.default.fileExists(atPath: gallery.thumbnails.fileURL(for: req).path))
  }

  @Test("AppActivation dropping to accessory invalidates memory cache; non-activating panel close in accessory does not")
  func syncActivationPolicyAccessoryHookAndNonActivatingPanel() async throws {
    let (app, dir, suite) = try await makeTestApp()
    defer {
      try? FileManager.default.removeItem(at: dir)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    let gallery = try #require(app.gallery)
    let sha = randomSHA256()
    let req = ThumbnailRequest(
      sha256: sha,
      sourceURL: URL(string: "https://img.example.com/test/\(sha).jpg")!
    )
    defer {
      gallery.thumbnails.clearMemoryCache()
      try? FileManager.default.removeItem(at: gallery.thumbnails.fileURL(for: req))
      try? FileManager.default.removeItem(at: gallery.thumbnails.infoURL(for: req))
    }

    let jpeg = try #require(makeJPEGData(width: 512, height: 512))
    _ = try #require(await gallery.thumbnails.store(data: jpeg, for: req))

    let settingsWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    settingsWindow.isReleasedWhenClosed = false
    settingsWindow.identifier = NSUserInterfaceItemIdentifier("com_apple_SwiftUI.Settings_window")
    settingsWindow.orderFront(nil)
    AppActivation.syncActivationPolicy()

    // Excluding the last activating window drops to .accessory and clears memory cache.
    AppActivation.syncActivationPolicy(excluding: settingsWindow)
    settingsWindow.close()
    #expect(gallery.thumbnails.peekMemoryImage(for: sha) == nil)

    // Re-warming while already .accessory (e.g. menu bar RecentCell) is not cleared when
    // a non-activating panel/popover closes.
    _ = try #require(await gallery.thumbnails.cachedImage(for: req, tier: .compact))
    #expect(gallery.thumbnails.peekMemoryImage(for: sha, tier: .compact) != nil)

    let delegate = PinaxAppDelegate()
    delegate.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
    let utility = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    utility.isReleasedWhenClosed = false
    utility.orderFront(nil)
    utility.close()
    withExtendedLifetime(delegate) {}

    #expect(gallery.thumbnails.peekMemoryImage(for: sha, tier: .compact) != nil)
  }

  @Test("Returning to foreground bumps Externals reload epoch after memory cache clear")
  func returningRegularBumpsExternalsReloadEpoch() async throws {
    let (app, dir, suite) = try await makeTestApp()
    defer {
      try? FileManager.default.removeItem(at: dir)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    let gallery = try #require(app.gallery)
    let rawURL = "https://img.example.com/blog/rehydrate-\(UUID().uuidString).png"
    let req = ExternalsModel.thumbnailRequest(URL(string: rawURL)!, rawURL: rawURL)
    defer {
      gallery.thumbnails.clearMemoryCache()
      try? FileManager.default.removeItem(at: gallery.thumbnails.fileURL(for: req))
      try? FileManager.default.removeItem(at: gallery.thumbnails.infoURL(for: req))
    }

    let png = pngData(width: 8, height: 8)
    let ref = ExternalReference(
      projectSlug: "blog",
      sourceReference: "posts/a.md#L1",
      rawURL: rawURL,
      kind: "markdown",
      domain: .yours,
      match: ExternalDomainMatch(backendSlug: "r2", prefix: "https://img.example.com", isCurrent: true)
    )
    _ = try #require(await gallery.thumbnails.store(data: png, for: req))

    let localExternals = ExternalsModel(
      reader: StaticExternalReader(references: [ref]),
      thumbnails: gallery.thumbnails
    )
    await localExternals.load()
    await localExternals.loadThumbnailTask(ref)
    if case .loaded = localExternals.thumbnail(ref) {
    } else {
      Issue.record("Expected loaded external thumbnail")
    }

    let initialEpoch = localExternals.thumbnailReloadEpoch
    gallery.thumbnails.clearMemoryCache()
    localExternals.handleMemoryCacheCleared()
    #expect(localExternals.thumbnail(ref) == .loading)

    localExternals.reloadThumbnailsIfNeeded()
    #expect(localExternals.thumbnailReloadEpoch == initialEpoch &+ 1)

    await localExternals.loadThumbnailTask(ref)
    if case .loaded = localExternals.thumbnail(ref) {
    } else {
      Issue.record("Expected external thumbnail to rehydrate from disk")
    }
  }
}

private struct StaticExternalReader: ExternalUsageReading {
  let references: [ExternalReference]
  func externalReferences(project: String?) async throws -> ExternalReferenceSet {
    ExternalReferenceSet(references: references, projectSources: [:])
  }
}
