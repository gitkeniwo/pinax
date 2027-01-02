import AppKit
import CatalogCore
import Combine
import Foundation
@testable import PinaxUI
import Testing

/// Tests for the lowered 280 pt minimum height and the "Separate size while dragging"
/// feature across settings types, preferences, live preview geometry, and real panels.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct DropZoneSeparateDraggingSizeTests {
  // MARK: - DropZoneSize & DropZoneDraggingSize

  @Test("DropZoneSize minimum height is 280 pt and DropZoneDraggingSize clamps to compact ranges")
  func sizeRangesAndClamping() {
    #expect(DropZoneSize.widthRange == 280...560)
    #expect(DropZoneSize.heightRange == 280...800)
    #expect(DropZoneSize.defaultSize == CGSize(width: 340, height: 420))
    #expect(DropZoneSize.rangeDescription == "Width 280–560, height 280–800")
    #expect(DropZoneSettingsPane.sizeSubtitle.contains("Width 280–560, height 280–800"))
    #expect(DropZoneSize.clamped(CGSize(width: 100, height: 100)) == CGSize(width: 280, height: 280))
    #expect(DropZoneSize.clamped(CGSize(width: 300, height: 280)) == CGSize(width: 300, height: 280))

    #expect(DropZoneDraggingSize.widthRange == 200...420)
    #expect(DropZoneDraggingSize.heightRange == 180...420)
    #expect(DropZoneDraggingSize.defaultSize == CGSize(width: 240, height: 220))
    #expect(DropZoneDraggingSize.rangeDescription == "Width 200–420, height 180–420")
    #expect(DropZoneSettingsPane.draggingSizeSubtitle.contains("Width 200–420, height 180–420"))
    #expect(
      DropZoneDraggingSize.clamped(CGSize(width: 50, height: 50))
        == CGSize(width: 200, height: 180))
    #expect(
      DropZoneDraggingSize.clamped(CGSize(width: 900, height: 900))
        == CGSize(width: 420, height: 420))
  }

  // MARK: - Preferences persistence & change events

  @Test("PreferencesStore persists dropZoneUsesSeparateDraggingSize and dropZoneDraggingSize and notifies observers")
  func uploadPreferencesPersistence() throws {
    let defaults = try makeDefaults("upload-prefs")
    let store = PreferencesStore(defaults: defaults)
    #expect(!store.dropZoneUsesSeparateDraggingSize)
    #expect(store.dropZoneDraggingSize == DropZoneDraggingSize.defaultSize)

    var lookEvents = 0
    var placementEvents = 0
    let c1 = store.observeDropZoneLook { lookEvents += 1 }
    let c2 = store.observeDropZonePlacement { placementEvents += 1 }
    defer { _ = (c1, c2) }

    store.dropZoneUsesSeparateDraggingSize = true
    #expect(lookEvents == 1)
    #expect(placementEvents == 1)

    store.setDropZoneDraggingSize(CGSize(width: 260, height: 200))
    #expect(store.dropZoneDraggingSize == CGSize(width: 260, height: 200))
    #expect(lookEvents == 2)
    #expect(placementEvents == 2)

    // Clamping
    store.setDropZoneDraggingSize(CGSize(width: 100, height: 999))
    #expect(store.dropZoneDraggingSize == CGSize(width: 200, height: 420))

    let reopened = PreferencesStore(defaults: defaults)
    #expect(reopened.dropZoneUsesSeparateDraggingSize)
    #expect(reopened.dropZoneDraggingSize == CGSize(width: 200, height: 420))
  }

  @Test("LocalCompressPreferences persists usesSeparateDraggingSize and draggingSize and notifies observers")
  func compressPreferencesPersistence() throws {
    let defaults = try makeDefaults("compress-prefs")
    let compress = LocalCompressPreferences(defaults: defaults)
    #expect(!compress.usesSeparateDraggingSize)
    #expect(compress.draggingSize == DropZoneDraggingSize.defaultSize)

    var lookEvents = 0
    var placementEvents = 0
    let c1 = compress.observeLook { lookEvents += 1 }
    let c2 = compress.observePlacement { placementEvents += 1 }
    defer { _ = (c1, c2) }

    compress.usesSeparateDraggingSize = true
    #expect(lookEvents == 1)
    #expect(placementEvents == 1)

    compress.setDraggingSize(CGSize(width: 250, height: 210))
    #expect(compress.draggingSize == CGSize(width: 250, height: 210))
    #expect(lookEvents == 2)
    #expect(placementEvents == 2)

    compress.setDraggingSize(CGSize(width: 50, height: 900))
    #expect(compress.draggingSize == CGSize(width: 200, height: 420))

    let reopened = LocalCompressPreferences(defaults: defaults)
    #expect(reopened.usesSeparateDraggingSize)
    #expect(reopened.draggingSize == CGSize(width: 200, height: 420))
  }

  // MARK: - Settings Preview Geometry & Caption

  @Test("Settings preview switches size and caption between compact dragging size and results size")
  func previewSizeAndCaption() {
    typealias G = DropZonePreviewGeometry
    let results = CGSize(width: 330, height: 491)
    let dragging = CGSize(width: 240, height: 220)

    // Toggle OFF: always results size, unchanged caption.
    for stage in DropZonePreviewStage.allCases {
      let size = G.previewSize(
        stage: stage, usesSeparateDraggingSize: false, resultsSize: results, draggingSize: dragging)
      #expect(size == results)
      #expect(
        G.sizeLabel(for: size, stage: stage, usesSeparateDraggingSize: false) == "330 × 491 pt")
    }

    // Toggle ON + Empty / Dragging: dragging size + "Dragging size" caption.
    for stage in [DropZonePreviewStage.empty, .dragging] {
      let size = G.previewSize(
        stage: stage, usesSeparateDraggingSize: true, resultsSize: results, draggingSize: dragging)
      #expect(size == dragging)
      #expect(
        G.sizeLabel(for: size, stage: stage, usesSeparateDraggingSize: true)
          == "240 × 220 pt · Dragging size")
    }

    // Toggle ON + Review / Results: results size + "Results & Review size" caption.
    for stage in [DropZonePreviewStage.review, .results] {
      let size = G.previewSize(
        stage: stage, usesSeparateDraggingSize: true, resultsSize: results, draggingSize: dragging)
      #expect(size == results)
      #expect(
        G.sizeLabel(for: size, stage: stage, usesSeparateDraggingSize: true)
          == "330 × 491 pt · Results & Review size")
    }

    #expect(G.usesCompactMode(for: .empty, usesSeparateDraggingSize: true))
    #expect(G.usesCompactMode(for: .dragging, usesSeparateDraggingSize: true))
    #expect(!G.usesCompactMode(for: .review, usesSeparateDraggingSize: true))
    #expect(!G.usesCompactMode(for: .results, usesSeparateDraggingSize: true))
    #expect(!G.usesCompactMode(for: .dragging, usesSeparateDraggingSize: false))

    // Drag art scales cleanly inside compact panel content heights.
    #expect(ZoneDragArt.scale(forContentHeight: 166) < 0.85)
    #expect(ZoneDragArt.scale(forContentHeight: 126) >= 0.35)
  }

  @Test("Settings previews sync compact mode with separate dragging size and stage")
  func previewCompactModeSync() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-sep-preview-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let upload = DropZonePreviewController(directory: directory)
    upload.show(.dragging, projects: [], projectSlug: nil)
    #expect(!upload.state.isCompactMode)
    upload.setUsesSeparateDraggingSize(true)
    #expect(upload.state.isCompactMode)
    #expect(upload.model.cards.count == 6)
    upload.show(.results, projects: [], projectSlug: nil)
    #expect(!upload.state.isCompactMode)
    upload.show(.dragging, projects: [], projectSlug: nil)
    #expect(upload.state.isCompactMode)
    upload.setUsesSeparateDraggingSize(false)
    #expect(!upload.state.isCompactMode)
    #expect(upload.state.isDropTargeted)

    let defaults = try makeDefaults("preview-compact")
    let compressPrefs = LocalCompressPreferences(defaults: defaults)
    let compress = CompressZonePreviewController(preferences: compressPrefs, directory: directory)
    compress.show(.dragging)
    #expect(!compress.state.isCompactMode)
    compress.setUsesSeparateDraggingSize(true)
    #expect(compress.state.isCompactMode)
    compress.show(.results)
    #expect(!compress.state.isCompactMode)
    compress.show(.empty)
    #expect(compress.state.isCompactMode)
    compress.setUsesSeparateDraggingSize(false)
    #expect(!compress.state.isCompactMode)
  }

  // MARK: - Real Upload Panel Sizing & Anchoring

  @Test("Upload panel uses compact size when empty or appearing from hidden on drag, keeps results size when already showing cards, expands anchored to corner, and writes back edge resizes to active slot")
  func uploadPanelCompactAndExpansion() async throws {
    let defaults = try makeDefaults("upload-panel")
    let preferences = PreferencesStore(defaults: defaults)
    preferences.dropZoneCorner = .topRight
    preferences.setDropZoneSize(CGSize(width: 360, height: 440))
    preferences.setDropZoneDraggingSize(CGSize(width: 240, height: 220))
    preferences.dropZoneUsesSeparateDraggingSize = true

    let thumbnails = ThumbnailCache(
      cacheDirectory: FileManager.default.temporaryDirectory
        .appendingPathComponent("pinax-sep-drag-\(UUID().uuidString)", isDirectory: true),
      fetcher: { _ in throw URLError(.unsupportedURL) })
    let model = DropZoneModel(service: InstantUploadService(), thumbnails: thumbnails)
    model.copiesURLsAutomatically = false
    let controller = DropZoneController(model: model, preferences: preferences)
    controller.viewState.reducesMotion = true
    defer { controller.setEnabled(false) }

    // 1. Empty panel appears at draggingSize.
    model.revealOnDemand()
    await waitUntil { controller.panelWindow?.isVisible == true }
    let panel = try #require(controller.panelWindow)
    #expect(controller.isCompactMode)
    #expect(panel.contentLayoutRect.size == CGSize(width: 240, height: 220))
    #expect(panel.contentMinSize == CGSize(width: 200, height: 180))
    #expect(panel.contentMaxSize.width == 420)
    #expect(panel.contentMaxSize.height <= 420)

    let compactFrame = panel.frame

    // 2. Direct edge resize in compact mode writes back to dropZoneDraggingSize, not dropZoneSize.
    var placed = controller.placementRecomputations
    panel.setFrame(NSRect(origin: panel.frame.origin, size: CGSize(width: 260, height: 210)), display: false)
    NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: panel)
    await waitUntil { controller.placementRecomputations >= placed + 2 }
    #expect(preferences.dropZoneDraggingSize == CGSize(width: 260, height: 210))
    #expect(preferences.dropZoneSize == CGSize(width: 360, height: 440))

    let resizedCompactFrame = panel.frame
    #expect(abs(resizedCompactFrame.maxX - compactFrame.maxX) < 1)
    #expect(abs(resizedCompactFrame.maxY - compactFrame.maxY) < 1)

    // 3. Drop lands -> expands to results size, anchored to topRight corner.
    model.drop(fileURLs: [URL(fileURLWithPath: "/pinax-sep/a.png")])
    await waitUntil { !controller.isCompactMode && panel.frame.size == CGSize(width: 360, height: 440) }
    #expect(!controller.isCompactMode)
    #expect(!controller.viewState.isCompactMode)
    #expect(panel.contentMinSize == CGSize(width: 280, height: 280))
    #expect(panel.contentMaxSize.width == 560)
    let expandedFrame = panel.frame
    #expect(expandedFrame.size == CGSize(width: 360, height: 440))
    // Top-right corner stays anchored.
    #expect(abs(expandedFrame.maxX - resizedCompactFrame.maxX) < 1)
    #expect(abs(expandedFrame.maxY - resizedCompactFrame.maxY) < 1)

    // 4. Direct edge resize in results mode writes back to dropZoneSize, not dropZoneDraggingSize.
    placed = controller.placementRecomputations
    panel.setFrame(NSRect(origin: panel.frame.origin, size: CGSize(width: 380, height: 300)), display: false)
    NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: panel)
    await waitUntil { controller.placementRecomputations >= placed + 2 }
    #expect(preferences.dropZoneSize == CGSize(width: 380, height: 300))
    #expect(preferences.dropZoneDraggingSize == CGSize(width: 260, height: 210))

    // 5. Already visible with cards + new drag starts -> MUST keep Results size (do not shrink!).
    model.dragDidChange(fileURLs: [URL(fileURLWithPath: "/pinax-sep/b.png")], modifiers: [])
    await spin(0.1)
    #expect(!controller.isCompactMode)
    #expect(!controller.viewState.isCompactMode)
    #expect(panel.frame.size == CGSize(width: 380, height: 300))
    model.dragDidEnd()

    // 6. Panel hides, then a new drag starts from hidden (even with existing cards) -> appears compact!
    model.dismiss()
    await waitUntil { !panel.isVisible }
    #expect(!model.cards.isEmpty)

    model.dragDidChange(fileURLs: [URL(fileURLWithPath: "/pinax-sep/c.png")], modifiers: [])
    await waitUntil { panel.isVisible }
    #expect(controller.isCompactMode)
    #expect(controller.viewState.isCompactMode)
    #expect(panel.frame.size == CGSize(width: 260, height: 210))
    // Compact with history draws the empty state, not the clipped results list.
    await waitUntil {
      controller.viewState.layoutFrames[DropZoneLayoutKey.Part(card: nil, role: .emptyState)]
        != nil
    }
    #expect(
      controller.viewState.layoutFrames[DropZoneLayoutKey.Part(card: nil, role: .emptyState)]
        != nil)
    for card in model.cards {
      #expect(
        controller.viewState.layoutFrames[DropZoneLayoutKey.Part(card: card.id, role: .card)]
          == nil)
    }
    model.dragDidEnd()
    await waitUntil { !panel.isVisible }
    #expect(!controller.viewState.isCompactMode)
  }

  @Test("A panel shown again while it fades out takes the size its content calls for")
  func shownAgainWhileHiding() async throws {
    let defaults = try makeDefaults("shown-while-hiding")
    let preferences = PreferencesStore(defaults: defaults)
    preferences.setDropZoneSize(CGSize(width: 360, height: 440))
    preferences.setDropZoneDraggingSize(CGSize(width: 240, height: 220))
    preferences.dropZoneUsesSeparateDraggingSize = true

    let thumbnails = ThumbnailCache(
      cacheDirectory: FileManager.default.temporaryDirectory
        .appendingPathComponent("pinax-sep-drag-\(UUID().uuidString)", isDirectory: true),
      fetcher: { _ in throw URLError(.unsupportedURL) })
    let model = DropZoneModel(service: InstantUploadService(), thumbnails: thumbnails)
    model.copiesURLsAutomatically = false
    let controller = DropZoneController(model: model, preferences: preferences)
    controller.viewState.reducesMotion = false
    defer { controller.setEnabled(false) }

    model.revealOnDemand()
    await waitUntil { controller.panelWindow?.isVisible == true }
    let panel = try #require(controller.panelWindow)
    await spin(0.5)
    #expect(panel.frame.size == CGSize(width: 240, height: 220))

    // Cards arrive while the empty panel is still fading out.
    model.dismiss()
    // The sink runs on the next turn of the main queue: let it start the fade.
    await waitUntil { panel.alphaValue < 1 || controller.windowChanges.last == .disappeared(animated: true) }
    #expect(controller.windowChanges.last == .disappeared(animated: true))
    model.drop(fileURLs: [URL(fileURLWithPath: "/pinax-sep/a.png")])
    await waitUntil { panel.frame.size == CGSize(width: 360, height: 440) }
    #expect(!controller.isCompactMode)
    #expect(panel.isVisible)
    #expect(panel.frame.size == CGSize(width: 360, height: 440))
  }

  // MARK: - Real Compress Panel Sizing

  @Test("Compress panel uses compact dragging size when empty and writes back edge resizes to active slot")
  func compressPanelCompactSizing() async throws {
    let defaults = try makeDefaults("compress-panel")
    let preferences = PreferencesStore(defaults: defaults)
    preferences.isDropZoneEnabled = false
    let compressPrefs = preferences.localCompress
    compressPrefs.isEnabled = true
    compressPrefs.corner = .bottomRight
    compressPrefs.setSize(CGSize(width: 350, height: 430))
    compressPrefs.setDraggingSize(CGSize(width: 230, height: 200))
    compressPrefs.usesSeparateDraggingSize = true

    let model = CompressZoneModel(preferences: compressPrefs, preview: true)
    let controller = CompressZoneController(model: model, preferences: preferences, hub: DragHub())
    controller.viewState.reducesMotion = true
    defer { controller.setEnabled(false) }

    model.revealOnDemand()
    await waitUntil { controller.panelWindow?.isVisible == true }
    let panel = try #require(controller.panelWindow)
    #expect(controller.isCompactMode)
    #expect(controller.viewState.isCompactMode)
    #expect(panel.frame.size == CGSize(width: 230, height: 200))
    #expect(panel.contentMinSize == CGSize(width: 200, height: 180))

    // Edge resize in compact mode updates compress.draggingSize, leaving compress.size intact.
    let placed = controller.placementRecomputations
    panel.setFrame(NSRect(origin: panel.frame.origin, size: CGSize(width: 250, height: 190)), display: false)
    NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: panel)
    await waitUntil { controller.placementRecomputations >= placed + 2 }
    #expect(compressPrefs.draggingSize == CGSize(width: 250, height: 190))
    #expect(compressPrefs.size == CGSize(width: 350, height: 430))
  }

  @Test("Compress panel with history opens compact from a hidden drag and shows results on demand")
  func compressPanelCompactStateWithHistory() async throws {
    let defaults = try makeDefaults("compress-history")
    let preferences = PreferencesStore(defaults: defaults)
    preferences.isDropZoneEnabled = false
    let compressPrefs = preferences.localCompress
    compressPrefs.isEnabled = true
    compressPrefs.corner = .bottomRight
    compressPrefs.setSize(CGSize(width: 280, height: 338))
    compressPrefs.setDraggingSize(CGSize(width: 240, height: 220))
    compressPrefs.usesSeparateDraggingSize = true

    let model = CompressZoneModel(preferences: compressPrefs, preview: true)
    model.seedPreview(
      cards: [
        CompressZoneModel.Card(
          original: URL(fileURLWithPath: "/pinax-sep/history.jpg"),
          phase: .waiting)
      ],
      draggedFileURLs: [])
    let controller = CompressZoneController(model: model, preferences: preferences, hub: DragHub())
    controller.viewState.reducesMotion = true
    defer { controller.setEnabled(false) }

    // Hidden with history, a drag brings it up compact and the view hides the list.
    model.dragDidChange(fileURLs: [URL(fileURLWithPath: "/pinax-sep/drag.jpg")], modifiers: [])
    await waitUntil { controller.panelWindow?.isVisible == true }
    let panel = try #require(controller.panelWindow)
    #expect(controller.isCompactMode)
    #expect(controller.viewState.isCompactMode)
    #expect(panel.frame.size == CGSize(width: 240, height: 220))
    let compactView = CompressZoneView(
      model: model, state: controller.viewState, isPreview: true)
    #expect(compactView.showsEmptyState)
    model.dragDidEnd()
    await waitUntil { !panel.isVisible }
    #expect(!controller.viewState.isCompactMode)

    // Shown on demand with its history, it is at results size again.
    model.revealOnDemand()
    await waitUntil { panel.isVisible }
    #expect(!controller.isCompactMode)
    #expect(!controller.viewState.isCompactMode)
    #expect(panel.frame.size == CGSize(width: 280, height: 338))
    let resultsView = CompressZoneView(
      model: model, state: controller.viewState, isPreview: true)
    #expect(!resultsView.showsEmptyState)
  }

  // MARK: - Helpers

  private func makeDefaults(_ tag: String) throws -> UserDefaults {
    let suite = "pinaxui-sep-drag-\(tag)-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  nonisolated private func pumpRunLoop(until date: Date) {
    RunLoop.main.run(until: date)
  }

  private func spin(_ seconds: TimeInterval) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.05))
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  private func waitUntil(_ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(10)
    while !condition(), Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.02))
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

private final class InstantUploadService: DropZoneService, @unchecked Sendable {
  func projects() throws -> [Project] { [] }

  func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    PreparedDrop(fileURL: fileURL, projectSlug: projectSlug)
  }

  func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome {
    let name = prepared.fileURL.lastPathComponent
    return UploadOutcome(
      sha256: String(repeating: "0d", count: 32), key: name,
      url: "https://img.example.com/\(name)", mime: "image/png", originalFilename: name,
      byteSize: 1024, width: 400, height: 300, uploadedAt: "2026-12-25T20:00:00Z",
      deduplicated: false, dryRun: false)
  }

  func moveAsset(sha256: String, fromProject: String?, toProject: String?, confirmed: Bool) async throws {}
}
