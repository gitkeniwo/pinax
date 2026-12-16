import AppKit
import CatalogCore
import CoreGraphics
import Foundation
import GRDB
@testable import PinaxUI
import SwiftUI
import Testing

@Suite(.serialized, .timeLimit(.minutes(3))) struct Phase4PerformanceTests {
  private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-p4-\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func thumbRequest(_ index: Int) -> ThumbnailRequest {
    let sha = String(format: "%064x", index)
    return ThumbnailRequest(
      sha256: sha,
      sourceURL: URL(string: "https://img.example.com/originals/\(sha).png")!)
  }

  private func waitUntil(_ condition: @escaping @Sendable () async -> Bool) async {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
      if await condition() { return }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  @MainActor
  private func waitUntilMain(_ condition: @escaping @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  // MARK: - 1. ThumbnailCache & ThumbnailDecodePool

  @Test("Cancelled download and decode waiters are removed from waiting queues immediately")
  func cancellationRemovesWaitersImmediately() async throws {
    let dir = try makeTempDir("cancel-waiters")
    defer { try? FileManager.default.removeItem(at: dir) }
    let jpeg = try #require(makeJPEGData())

    // 1) Download slot cancellation
    let gate = AsyncGate()
    let cache = ThumbnailCache(
      cacheDirectory: dir,
      fetcher: { _ in
        await gate.wait()
        return jpeg
      },
      maxConcurrentDownloads: 1,
      decodeConcurrency: 1,
      beforeDecode: nil)

    let first = Task { try await cache.image(for: thumbRequest(1)) }
    await waitUntil { await gate.waiterCount == 1 }
    let second = Task { try await cache.image(for: thumbRequest(2)) }
    let third = Task { try await cache.image(for: thumbRequest(3)) }
    await waitUntil { await cache.waitingDownloadCount == 2 }

    second.cancel()
    await waitUntil { await cache.waitingDownloadCount == 1 }
    #expect(await cache.waitingDownloadCount == 1)
    await #expect(throws: CancellationError.self) {
      _ = try await second.value
    }

    await gate.open()
    #expect(try await first.value != nil)
    #expect(try await third.value != nil)

    // 2) Decode pool cancellation
    let decodeGate = BlockingGate()
    let decodeCache = ThumbnailCache(
      cacheDirectory: dir.appendingPathComponent("decode"),
      fetcher: { _ in jpeg },
      maxConcurrentDownloads: 4,
      decodeConcurrency: 1,
      beforeDecode: decodeGate.enter)

    decodeGate.close()
    let d1 = Task { try await decodeCache.image(for: thumbRequest(11)) }
    await waitUntil { decodeGate.entered == 1 }
    let d2 = Task { try await decodeCache.image(for: thumbRequest(12)) }
    let d3 = Task { try await decodeCache.image(for: thumbRequest(13)) }
    await waitUntil { await decodeCache.decodePool.queued == 2 }

    d2.cancel()
    await waitUntil { await decodeCache.decodePool.queued == 1 }
    #expect(await decodeCache.decodePool.queued == 1)
    await #expect(throws: CancellationError.self) {
      _ = try await d2.value
    }

    decodeGate.open()
    #expect(try await d1.value != nil)
    #expect(try await d3.value != nil)
    #expect(decodeGate.entered == 2, "cancelled waiter skipped decode work completely")
  }

  @Test("Decode pool serves queued waiters in LIFO order so visible cells decode first")
  func decodePoolIsLIFO() async throws {
    let dir = try makeTempDir("lifo")
    defer { try? FileManager.default.removeItem(at: dir) }
    let gate = BlockingGate()
    let pool = ThumbnailDecodePool(limit: 1, beforeWork: gate.enter)
    let order = OrderRecorder()

    gate.close()
    let t1 = Task { try await pool.run { order.record(1) } }
    await waitUntil { gate.entered == 1 }

    // Enqueue 2, 3, 4 sequentially so waiting queue order is [2, 3, 4].
    let t2 = Task { try await pool.run { order.record(2) } }
    await waitUntil { await pool.queued == 1 }
    let t3 = Task { try await pool.run { order.record(3) } }
    await waitUntil { await pool.queued == 2 }
    let t4 = Task { try await pool.run { order.record(4) } }
    await waitUntil { await pool.queued == 3 }

    gate.open()
    _ = try await (t1.value, t2.value, t3.value, t4.value)
    #expect(order.values == [1, 4, 3, 2])
  }

  @Test("ThumbnailCache coalesces concurrent requests and refcounts cancellation per caller")
  func coalescingAndRefcountedCancellation() async throws {
    let dir = try makeTempDir("coalesce")
    defer { try? FileManager.default.removeItem(at: dir) }
    let jpeg = try #require(makeJPEGData())
    let gate = AsyncGate()
    let fetchCalls = LockedInt()

    let cache = ThumbnailCache(
      cacheDirectory: dir,
      fetcher: { _ in
        fetchCalls.increment()
        return try await withTaskCancellationHandler {
          await gate.wait()
          try Task.checkCancellation()
          return jpeg
        } onCancel: {
          Task { await gate.open() }
        }
      })

    let req = thumbRequest(42)
    let callerA = Task { try await cache.image(for: req) }
    let callerB = Task { try await cache.image(for: req) }
    await waitUntil { await gate.waiterCount == 1 }
    #expect(fetchCalls.value == 1, "concurrent callers share one fetch")

    // Cancelling caller A returns CancellationError immediately while caller B stays alive.
    callerA.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await callerA.value
    }
    #expect(await cache.inFlightRequestCount == 1)

    await gate.open()
    #expect(try await callerB.value != nil)
    #expect(fetchCalls.value == 1)
    #expect(await cache.inFlightRequestCount == 0)

    // Cancelling all callers cancels the shared fetch.
    let cancelGate = AsyncGate()
    let cancelledProbe = LockedBool()
    let cancelCache = ThumbnailCache(
      cacheDirectory: dir.appendingPathComponent("cancel-all"),
      fetcher: { _ in
        try await withTaskCancellationHandler {
          await cancelGate.wait()
          try Task.checkCancellation()
          return jpeg
        } onCancel: {
          cancelledProbe.setTrue()
          Task { await cancelGate.open() }
        }
      })

    let req2 = thumbRequest(43)
    let c1 = Task { try await cancelCache.image(for: req2) }
    let c2 = Task { try await cancelCache.image(for: req2) }
    await waitUntil { await cancelGate.waiterCount == 1 }
    c1.cancel()
    c2.cancel()
    await #expect(throws: CancellationError.self) { _ = try await c1.value }
    await #expect(throws: CancellationError.self) { _ = try await c2.value }
    await waitUntil { cancelledProbe.value }
    #expect(cancelledProbe.value)
    #expect(await cancelCache.inFlightRequestCount == 0)
  }

  @Test("ThumbnailCache store(fileAt:) and disk LRU pruning respect capacity")
  func storeFromFileAndDiskLRU() async throws {
    let dir = try makeTempDir("disk-lru")
    defer { try? FileManager.default.removeItem(at: dir) }
    let jpeg = try #require(makeJPEGData(width: 512, height: 512))
    let file = dir.appendingPathComponent("local.jpg")
    try jpeg.write(to: file)

    let cacheDir = dir.appendingPathComponent("cache")
    let cache = ThumbnailCache(
      cacheDirectory: cacheDir,
      fetcher: { _ in throw URLError(.unsupportedURL) },
      maxConcurrentDownloads: 2,
      decodeConcurrency: 2,
      diskCapacity: 5000,
      beforeDecode: nil)

    let req1 = thumbRequest(100)
    let img1 = await cache.store(fileAt: file, for: req1)
    #expect(img1 != nil)
    #expect(cache.peekMemoryImage(for: req1.sha256) != nil)

    // Write additional thumbnails exceeding the 5000-byte disk cap and verify oldest is evicted.
    try await Task.sleep(for: .milliseconds(20))
    let req2 = thumbRequest(101)
    let req3 = thumbRequest(102)
    _ = await cache.store(data: jpeg, for: req2)
    try await Task.sleep(for: .milliseconds(20))
    _ = await cache.store(data: jpeg, for: req3)
    let diskFile1 = cache.fileURL(for: req1)
    let diskFile2 = cache.fileURL(for: req2)
    let diskFile3 = cache.fileURL(for: req3)
    // Pad sizes so total exceeds 5000 bytes deterministically.
    try Data(repeating: 1, count: 3000).write(to: diskFile1)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: diskFile1.path)
    try Data(repeating: 2, count: 3000).write(to: diskFile2)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 2000)], ofItemAtPath: diskFile2.path)
    try Data(repeating: 3, count: 3000).write(to: diskFile3)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 3000)], ofItemAtPath: diskFile3.path)

    cache.pruneDiskCacheIfNeeded()
    #expect(!FileManager.default.fileExists(atPath: diskFile1.path))
    #expect(!FileManager.default.fileExists(atPath: diskFile2.path))
    #expect(FileManager.default.fileExists(atPath: diskFile3.path))
  }

  // MARK: - 2. OriginalImageCache Incremental LRU

  @Test("OriginalImageCache evicts incrementally with a single initial directory scan")
  func originalImageCacheIncrementalLRU() async throws {
    let dir = try makeTempDir("orig-lru")
    defer { try? FileManager.default.removeItem(at: dir) }
    let cache = OriginalImageCache(
      cacheDirectory: dir,
      capacity: 16,
      fetcher: { url in Data(repeating: UInt8(url.absoluteString.count % 200), count: 8) })

    func req(_ ch: String) -> OriginalImageRequest {
      let sha = String(repeating: ch, count: 64)
      return OriginalImageRequest(
        sha256: sha,
        sourceURL: URL(string: "https://images.example.com/\(sha).png")!,
        filename: "\(sha).png")
    }

    let r1 = req("a")
    let r2 = req("b")
    let r3 = req("c")
    let r4 = req("d")
    let u1 = try await cache.file(for: r1)
    try await Task.sleep(for: .milliseconds(10))
    let u2 = try await cache.file(for: r2)
    try await Task.sleep(for: .milliseconds(10))
    _ = await cache.cachedFile(for: r1)
    try await Task.sleep(for: .milliseconds(10))
    let u3 = try await cache.file(for: r3)
    try await Task.sleep(for: .milliseconds(10))
    let u4 = try await cache.file(for: r4)

    #expect(!FileManager.default.fileExists(atPath: u2.path))
    #expect(!FileManager.default.fileExists(atPath: u1.path))
    #expect(FileManager.default.fileExists(atPath: u3.path))
    #expect(FileManager.default.fileExists(atPath: u4.path))
    #expect(await cache.totalByteCount() <= 16)
    #expect(await cache.directoryScanCount == 1, "directory enumerated once, never per write")
  }

  // MARK: - 3. QuickLook Non-Blocking Open & Neighbor Prefetch

  @MainActor
  @Test("QuickLook opens immediately off-main and prefetches neighbor placeholders without fetching neighbor originals")
  func quickLookNonBlockingAndNeighborPrefetch() async throws {
    _ = NSApplication.shared
    let (database, dir) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }
    for index in 0..<3 {
      try seedAsset(
        database, index: index, uploadedAt: "2026-08-0\(index + 1)T00:00:00Z",
        width: 800, height: 600)
    }
    let thumbnails = ThumbnailCache(
      cacheDirectory: dir.appendingPathComponent("thumbs"),
      fetcher: { _ in throw URLError(.unsupportedURL) })
    let probe = OriginalFetchProbe()
    let placeholders = dir.appendingPathComponent("placeholders", isDirectory: true)
    let panel = FakeQuickLookPanel()
    let model = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: thumbnails,
      quickLook: QuickLookController(
        thumbnails: thumbnails,
        originals: probe.cache(in: dir.appendingPathComponent("originals")),
        placeholderDirectory: placeholders,
        panel: { panel }))
    await model.loadInitialData()
    for row in model.rows {
      _ = await thumbnails.store(
        data: pngData(width: 800, height: 600),
        for: ThumbnailRequest(
          sha256: row.item.asset.sha256, sourceURL: URL(string: row.item.url)!))
    }

    model.select(model.rows[1])
    model.toggleQuickLookFromCommand()
    // Frame 0 uses the disk thumbnail without blocking @MainActor on CGContext/ImageIO.
    #expect(panel.isVisible)
    #expect(panel.currentItem?.previewItemURL != nil)

    // Off-main placeholder for row 1 and neighbor placeholders for rows 0 and 2 are generated.
    let expectedFiles = Set(model.rows.map { "\($0.item.asset.sha256).jpg" })
    await waitUntil {
      let files = (try? FileManager.default.contentsOfDirectory(atPath: placeholders.path)) ?? []
      return Set(files) == expectedFiles
    }
    let files = try FileManager.default.contentsOfDirectory(atPath: placeholders.path)
    #expect(Set(files) == expectedFiles)
    #expect(probe.started.count == 1, "neighbor prefetch does not download neighbor originals")

    // Arrow-keying to neighbor hits already-prefetched placeholder immediately.
    panel.press(quickLookKey(String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!), 124))
    #expect(panel.currentItem?.previewItemURL?.deletingLastPathComponent() == placeholders)

    model.toggleQuickLookFromCommand()
    await waitUntilMain { !panel.isVisible }
  }

  // MARK: - 4. LibraryList Cache & SourceWatcher Off-Main Filtering

  @Test("LibraryList caches decoded plist across repeated reads and invalidates on change")
  func libraryListCachesDecodedPlist() throws {
    let dir = try makeTempDir("liblist")
    defer { try? FileManager.default.removeItem(at: dir) }
    let suite = "pinaxui-p4-liblist-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

    let list = LibraryList(
      defaults: defaults,
      defaultCatalogURL: dir.appendingPathComponent("Default/catalog.sqlite"))
    try list.register(dir.appendingPathComponent("Alpha/catalog.sqlite"))
    try list.register(dir.appendingPathComponent("Beta/catalog.sqlite"))
    let baselineDecodes = list.decodeCount

    for _ in 0..<6 {
      let items = try list.libraries()
      #expect(items.count == 2)
    }
    #expect(list.decodeCount == baselineDecodes, "repeated reads reuse cached [Library]")

    // External UserDefaults mutation invalidates cache cleanly.
    let raw = try #require(defaults.data(forKey: "pinax.libraries"))
    var decoded = try PropertyListDecoder().decode([Library].self, from: raw)
    decoded[0].name = "Alpha Renamed"
    defaults.set(try PropertyListEncoder().encode(decoded), forKey: "pinax.libraries")
    let updated = try list.libraries()
    #expect(updated.contains(where: { $0.name == "Alpha Renamed" }))
    #expect(list.decodeCount == baselineDecodes + 1)
  }

  @MainActor
  @Test("SourceWatcher filters ignored paths off-main and skips no-op restarts")
  func sourceWatcherOffMainAndNoOpSkip() async throws {
    let dir = try makeTempDir("watcher")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("site", isDirectory: true)
    for sub in [".git", "node_modules", "drafts", "posts"] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
    }
    let clock = ManualScanClock()
    var changes: [String] = []
    let watcher = SourceWatcher(
      clock: clock,
      onChange: { changes.append($0) },
      onMissing: { _, _ in })
    let projects = [
      AutoScanProject(
        slug: "blog",
        sources: [
          ProjectSource(
            label: "src", path: root.path, include: ["**/*.md"], exclude: ["drafts/**"])
        ],
        autoScan: ProjectAutoScan(watch: true),
        lastScanAt: nil)
    ]

    watcher.update(projects)
    #expect(watcher.streamStartCount == 1)

    // Repeated updates with unchanged watches skip restarting streams.
    watcher.update(projects)
    watcher.update(projects)
    #expect(watcher.streamStartCount == 1)

    // Ignored writes are filtered off-main without hopping to @MainActor.
    try Data("x".utf8).write(to: root.appendingPathComponent(".git/index.md"))
    try Data("x".utf8).write(to: root.appendingPathComponent("node_modules/pkg.md"))
    try Data("x".utf8).write(to: root.appendingPathComponent("drafts/wip.md"))
    try Data("x".utf8).write(to: root.appendingPathComponent("posts/notes.txt"))
    try await Task.sleep(for: .milliseconds(350))
    #expect(watcher.mainActorForwardCount == 0)
    #expect(!watcher.isPending(project: "blog"))

    // Relevant file forwards to @MainActor and arms debouncer.
    try Data("x".utf8).write(to: root.appendingPathComponent("posts/hello.md"))
    await waitUntilMain { watcher.isPending(project: "blog") }
    #expect(watcher.mainActorForwardCount >= 1)
    watcher.update([])
  }

  // MARK: - 5. DragMonitor Throttle & Isolation

  @MainActor
  @Test("DragMonitor throttles sustained non-file and same-flag drags before spawning Tasks")
  func dragMonitorThrottle() async throws {
    let pasteboard = P4DragPasteboard()
    let recorder = DragSampleRecorder()
    var ends = 0
    let monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { urls, flags in recorder.append((urls.fileURLs, flags)) },
      onDragEnded: { ends += 1 })
    monitor.baselinePasteboard()

    // Non-file drag: the pasteboard is probed at the throttle, a bounded
    // number of times (the source app may write it late), then the rest of
    // the gesture skips Task & XPC.
    let t0: UInt64 = 1_000_000_000
    for i in 0..<50 {
      let reads = pasteboard.changeCountReads
      if monitor.handleMonitorEvent(
        type: .leftMouseDragged, flags: [], nowNs: t0 + UInt64(i) * 40_000_000)
      {
        await waitUntilMain { pasteboard.changeCountReads == reads + 1 }
        try await Task.sleep(for: .milliseconds(5))
      }
    }
    #expect(monitor.dispatchedMonitorTaskCount == 12)
    #expect(pasteboard.changeCountReads == 13, "1 baseline + 12 drag probes")
    #expect(recorder.count == 0)

    // Mouse up always dispatches immediately and resets gesture state.
    monitor.handleMonitorEvent(type: .leftMouseUp, flags: [], nowNs: t0 + 3_000_000_000)
    #expect(monitor.dispatchedMonitorTaskCount == 13)
    #expect(ends == 1)

    // File drag: rapid same-flag drag events within 80ms are throttled, modifier change passes.
    pasteboard.advance(dropping: [URL(fileURLWithPath: "/tmp/p4.png")])
    let t1: UInt64 = 5_000_000_000
    monitor.handleMonitorEvent(type: .leftMouseDragged, flags: [], nowNs: t1)
    await waitUntilMain { recorder.count == 1 }
    monitor.handleMonitorEvent(type: .leftMouseDragged, flags: [], nowNs: t1 + 16_000_000)
    monitor.handleMonitorEvent(type: .leftMouseDragged, flags: [], nowNs: t1 + 32_000_000)
    #expect(monitor.dispatchedMonitorTaskCount == 14)

    // Modifier press breaks through immediately.
    monitor.handleMonitorEvent(type: .leftMouseDragged, flags: .option, nowNs: t1 + 40_000_000)
    #expect(monitor.dispatchedMonitorTaskCount == 15)
  }

  @MainActor
  @Test("DragMonitor still shows a drag whose pasteboard is written after the first drag events")
  func dragMonitorLatePasteboard() async throws {
    let pasteboard = P4DragPasteboard()
    let recorder = DragSampleRecorder()
    let monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { urls, flags in recorder.append((urls.fileURLs, flags)) },
      onDragEnded: {})
    monitor.baselinePasteboard()

    // The first drag event arrives before the source app writes the drag.
    let t0: UInt64 = 1_000_000_000
    monitor.handleMonitorEvent(type: .leftMouseDragged, flags: [], nowNs: t0)
    await waitUntilMain { pasteboard.changeCountReads == 2 }
    try await Task.sleep(for: .milliseconds(5))
    #expect(recorder.count == 0)

    // Then it writes; the next probe past the throttle finds the files.
    pasteboard.advance(dropping: [URL(fileURLWithPath: "/tmp/late.png")])
    monitor.handleMonitorEvent(type: .leftMouseDragged, flags: [], nowNs: t0 + 100_000_000)
    await waitUntilMain { recorder.count == 1 }
    #expect(recorder.count == 1)
  }

  @MainActor
  @Test("Unrelated preferences do not trigger DropZone sync/look or closed MenuBar rebuilds, and layout capture gates off")
  func preferenceIsolationMenuBarAndLayoutCapture() async throws {
    let (database, dir) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z")
    let suite = "pinaxui-p4-prefs-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

    let app = PinaxAppModel(
      dockIcon: inertDockIcon, defaults: defaults, databaseOpener: { database })
    await app.start()
    let controller = try #require(app.dropZone)
    let initialSyncs = app.dropZoneBehaviourSyncCount
    let initialLook = controller.applyLookCount
    let initialPlacement = controller.placementCheckCount

    // Mutate unrelated gallery/UI preferences -> DropZone must not react.
    app.preferences.gridColumns = 6
    app.preferences.tableRowHeight = 56
    app.preferences.gallerySort = AssetSort(field: .byteSize, direction: .ascending)
    app.preferences.sidebarNavigator = .collections
    app.preferences.gridOverlays.metadataVisibility = .off
    app.preferences.gridOverlays.showsFilename = false
    try await Task.sleep(for: .milliseconds(30))

    #expect(app.dropZoneBehaviourSyncCount == initialSyncs)
    #expect(controller.applyLookCount == initialLook)
    #expect(controller.placementCheckCount == initialPlacement)

    // Mutate DropZone-specific preferences -> targeted hooks respond.
    app.preferences.dropZoneModifier = .command
    app.preferences.dropZoneCorner = .topRight
    #expect(app.dropZoneBehaviourSyncCount == initialSyncs + 1)
    #expect(controller.placementCheckCount == initialPlacement + 1)

    // MenuBar stats skip redundant CatalogStats loads when stamp is unchanged.
    let initialStatsLoads = app.menuBarStatsLoadCount
    await app.refreshMenuBarOnOpen()
    await app.refreshMenuBarOnOpen()
    #expect(app.menuBarStatsLoadCount == initialStatsLoads)

    // Closed MenuBarPanelModel skips MenuBarSummary/MenuBarLibrary rebuilds on background changes.
    let panelModel = MenuBarPanelModel()
    _ = panelModel.resolveSnapshot(app: app, fixedLibrary: nil)
    let buildsBeforeClose = panelModel.snapshotBuildCount
    panelModel.setAttachedForTesting(isOpen: false, app: app)
    app.preferences.menuBarChartUnit = .month
    app.preferences.currentProjectSlug = "blog"
    app.preferences.gridColumns = 3
    try await Task.sleep(for: .milliseconds(30))
    #expect(panelModel.snapshotBuildCount == buildsBeforeClose)

    // Opening rebuilds the snapshot cleanly.
    panelModel.setAttachedForTesting(isOpen: true, app: app)
    #expect(panelModel.snapshotBuildCount == buildsBeforeClose + 1)

    // Gated DropZoneLayoutCapture emits zero layout frames when disabled.
    let wasEnabled = DropZoneLayoutCapture.isEnabled
    DropZoneLayoutCapture.isEnabled = false
    defer { DropZoneLayoutCapture.isEnabled = wasEnabled }
    let state = DropZoneViewState()
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: DropZonePanel.defaultSize),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: DropZoneView(model: controller.model, state: state))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(80))
    #expect(state.layoutFrames.isEmpty)
    #expect(state.motions.isEmpty)
  }
}

private actor AsyncGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  var waiterCount: Int { waiters.count }

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { continuation in
      waiters.append(continuation)
    }
  }

  func open() {
    isOpen = true
    let list = waiters
    waiters.removeAll()
    for waiter in list { waiter.resume() }
  }
}

private final class BlockingGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var closed = false
  private var count = 0

  var entered: Int { condition.withLock { count } }

  func close() { condition.withLock { closed = true } }

  func open() {
    condition.withLock {
      closed = false
      condition.broadcast()
    }
  }

  var enter: @Sendable () -> Void {
    { [self] in
      condition.withLock {
        count += 1
        while closed { condition.wait() }
      }
    }
  }
}

private final class OrderRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [Int] = []
  var values: [Int] { lock.withLock { items } }
  func record(_ value: Int) { lock.withLock { items.append(value) } }
}

private final class LockedInt: @unchecked Sendable {
  private let lock = NSLock()
  private var backing = 0
  func increment() { lock.withLock { backing += 1 } }
  var value: Int { lock.withLock { backing } }
}

private final class LockedBool: @unchecked Sendable {
  private let lock = NSLock()
  private var backing = false
  func setTrue() { lock.withLock { backing = true } }
  var value: Bool { lock.withLock { backing } }
}

private final class P4DragPasteboard: DragPasteboardReading, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private var urls: [URL] = []
  private var reads = 0

  var changeCountReads: Int { lock.withLock { reads } }

  var changeCount: Int {
    lock.withLock {
      reads += 1
      return count
    }
  }

  func advance(dropping urls: [URL]) {
    lock.withLock {
      count += 1
      self.urls = urls
    }
  }

  func fileURLs() -> [URL] {
    lock.withLock { urls }
  }
}

@MainActor
private final class DragSampleRecorder {
  private var items: [([URL], NSEvent.ModifierFlags)] = []
  var count: Int { items.count }
  func append(_ sample: ([URL], NSEvent.ModifierFlags)) { items.append(sample) }
}
