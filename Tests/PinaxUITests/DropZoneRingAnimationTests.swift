import AppKit
import CatalogCore
import Foundation
import QuartzCore
import SwiftUI
@testable import PinaxUI
import Testing

/// Core Animation status rings in `StatusThumbnail` and `CompressStatusThumbnail`:
/// render-server animations without per-frame `NSHostingView.layout()`, and
/// clean pause/removal when Reduce Motion is on or the window is hidden/occluded.
@MainActor
@Suite(.serialized) struct DropZoneRingAnimationTests {
  /// Headless CI windows never report `.visible` occlusion, so tests decide it.
  private var occlusion: OcclusionStub { OcclusionStub.shared }

  init() { OcclusionStub.shared.set(visible: true) }

  @Test("Upload and landing rings attach Core Animation strokeEnd/opacity animations and respect Reduce Motion")
  func uploadAndLandingRingAnimations() async throws {
    let state = motionState()
    let directory = makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = DropZoneModel.preview(directory: directory)
    let uploadingCard = DropZoneModel.UploadCard(
      filename: "upload.png",
      fileURL: URL(fileURLWithPath: "/pinax-ring/upload.png"),
      phase: .uploading,
      thumbnail: nil,
      landedAt: nil,
      projectSlug: nil)
    var activeUploadingCard = uploadingCard
    let uploadStartedAt = Date()
    model.seedPreview(cards: [activeUploadingCard], draggedFileURLs: [], projects: [], selectedProjectSlug: nil)

    let host = CountingHostingView(rootView: DropZoneView(model: model, state: state, isPreview: true))
    let window = makeFloatingPanel(contentView: host, origin: CGPoint(x: 600, y: 320))
    defer { window.orderOut(nil) }

    await spin(until: {
      ringViews(in: host).first?.hasActiveAnimations == true
    })
    let initialRingView = try #require(ringViews(in: host).first)
    #expect(initialRingView.hasActiveAnimations)
    let strokeAnim = try #require(
      initialRingView.activeLayer.animation(forKey: StatusRingNSView.uploadStrokeEndKey) as? CABasicAnimation)
    #expect(strokeAnim.keyPath == "strokeEnd")
    #expect((strokeAnim.toValue as? Double) == UploadRing.ceiling)

    // Reduce Motion removes the animation and shows a still full ring.
    state.reducesMotion = true
    await spin(until: { !initialRingView.hasActiveAnimations })
    #expect(!initialRingView.hasActiveAnimations)
    #expect(
      initialRingView.activeLayer.animationKeys() == nil
        || initialRingView.activeLayer.animationKeys()?.isEmpty == true)
    #expect(initialRingView.activeLayer.strokeEnd == 1)

    // Turning Reduce Motion back off resumes the upload animation (refresh card if parallel CPU delayed past fillDuration).
    if Date().timeIntervalSince(uploadStartedAt) >= UploadRing.fillDuration - 2 {
      activeUploadingCard = DropZoneModel.UploadCard(
        filename: "upload-fresh.png",
        fileURL: URL(fileURLWithPath: "/pinax-ring/upload-fresh.png"),
        phase: .uploading,
        thumbnail: nil,
        landedAt: nil,
        projectSlug: nil)
      model.seedPreview(cards: [activeUploadingCard], draggedFileURLs: [], projects: [], selectedProjectSlug: nil)
    }
    state.reducesMotion = false
    await spin(until: { ringViews(in: host).first?.hasActiveAnimations == true })
    let resumedRing = try #require(ringViews(in: host).first)
    #expect(resumedRing.activeLayer.animation(forKey: StatusRingNSView.uploadStrokeEndKey) != nil)

    // Landing attaches close + fade opacity animations.
    let outcome = UploadOutcome(
      sha256: String(repeating: "aa", count: 32),
      key: "blog/upload.png",
      url: "https://img.example.com/blog/upload.png",
      mime: "image/png",
      originalFilename: "upload.png",
      byteSize: 1200,
      width: 800,
      height: 600,
      uploadedAt: "2026-12-13T00:00:00Z",
      deduplicated: false,
      dryRun: false)
    var landedCard = activeUploadingCard
    landedCard.phase = .done(outcome)
    landedCard.landedAt = Date()
    model.seedPreview(cards: [landedCard], draggedFileURLs: [], projects: [], selectedProjectSlug: nil)

    await spin(until: {
      ringViews(in: host).first?.containerLayer.animation(forKey: StatusRingNSView.landingOpacityKey) != nil
    })
    let landingRing = try #require(ringViews(in: host).first)
    let fadeAnim = try #require(
      landingRing.containerLayer.animation(forKey: StatusRingNSView.landingOpacityKey) as? CABasicAnimation)
    #expect(fadeAnim.keyPath == "opacity")
    #expect((fadeAnim.toValue as? Float) == 0)
  }

  @Test("Compressing rings in both Upload and Compress thumbnails animate lineDashPhase and respect Reduce Motion")
  func compressingRingAnimationsBothZones() async throws {
    let state = motionState()
    let uploadCard = DropZoneModel.UploadCard(
      filename: "a.png",
      fileURL: URL(fileURLWithPath: "/pinax-ring/a.png"),
      phase: .compressing,
      thumbnail: nil,
      landedAt: nil,
      projectSlug: nil)
    let compressCard = CompressZoneModel.Card(
      original: URL(fileURLWithPath: "/pinax-ring/b.png"),
      phase: .compressing,
      originalBytes: 1000)

    let uploadHost = CountingHostingView(
      rootView: CompressingPairView(
        uploadCard: uploadCard,
        compressCard: compressCard,
        state: state))
    let window = makeFloatingPanel(contentView: uploadHost, origin: CGPoint(x: 600, y: 320))
    defer { window.orderOut(nil) }

    await spin(until: {
      ringViews(in: uploadHost).count == 2
        && ringViews(in: uploadHost).allSatisfy(\.hasActiveAnimations)
    })
    let rings = ringViews(in: uploadHost)
    #expect(rings.count == 2)
    for ring in rings {
      #expect(ring.activeLayer.lineCap == .round)
      #expect(ring.activeLayer.lineDashPattern?.count == 2)
      let anim = try #require(
        ring.activeLayer.animation(forKey: StatusRingNSView.compressingDashPhaseKey) as? CABasicAnimation)
      #expect(anim.keyPath == "lineDashPhase")
      #expect(anim.repeatCount == .infinity)
    }

    state.reducesMotion = true
    await spin(until: { rings.allSatisfy { !$0.hasActiveAnimations } })
    for ring in rings {
      #expect(!ring.hasActiveAnimations)
      #expect(ring.activeLayer.lineDashPhase == 0)
    }

    state.reducesMotion = false
    await spin(until: { rings.allSatisfy(\.hasActiveAnimations) })
    for ring in rings {
      #expect(ring.activeLayer.animation(forKey: StatusRingNSView.compressingDashPhaseKey) != nil)
    }
  }

  @Test("Ring animations pause/remove when window is hidden, occluded, hidden ancestor, or detached, and resume cleanly")
  func windowVisibilityAndOcclusionPauseAndResume() async throws {
    let state = motionState()
    let compressCard = CompressZoneModel.Card(
      original: URL(fileURLWithPath: "/pinax-ring/c.png"),
      phase: .compressing,
      originalBytes: 1000)
    let host = CountingHostingView(
      rootView: CompressStatusThumbnailWrapper(card: compressCard, state: state))
    let panelFrame = NSRect(x: 600, y: 320, width: 220, height: 220)
    let window = NSPanel(
      contentRect: panelFrame,
      styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered,
      defer: false)
    window.level = .floating
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }

    await spin(until: {
      ringViews(in: host).first?.hasActiveAnimations == true
    })
    let ring = try #require(ringViews(in: host).first)
    #expect(ring.hasActiveAnimations)

    // 1. Window hidden via orderOut removes animations immediately.
    window.orderOut(nil)
    #expect(!window.isVisible)
    #expect(!ring.hasActiveAnimations)
    // Re-showing resumes animations cleanly.
    window.orderFrontRegardless()
    await spin(until: { ring.hasActiveAnimations })
    #expect(ring.hasActiveAnimations)

    // 2. Occlusion reported by the window server removes animations.
    occlusion.set(visible: false, notify: window)
    #expect(!ring.hasActiveAnimations)

    // Uncovering resumes animations.
    occlusion.set(visible: true, notify: window)
    #expect(ring.hasActiveAnimations)

    // 3. Hiding an ancestor view removes animations; unhiding resumes.
    host.isHidden = true
    #expect(!ring.hasActiveAnimations)
    host.isHidden = false
    await spin(until: { ring.hasActiveAnimations })
    #expect(ring.hasActiveAnimations)

    // 4. Detaching from window (`window == nil`) removes animations.
    window.contentView = nil
    #expect(ring.window == nil)
    #expect(!ring.hasActiveAnimations)
  }

  @Test("Animating rings trigger zero NSHostingView.layout() passes per frame")
  func zeroPerFrameHostingLayoutDuringAnimation() async throws {
    let state = motionState()
    let directory = makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = DropZoneModel.preview(directory: directory)
    model.seedPreview(
      cards: [
        DropZoneModel.UploadCard(
          filename: "compressing.jpg",
          fileURL: URL(fileURLWithPath: "/pinax-ring/compressing.jpg"),
          phase: .compressing,
          thumbnail: nil,
          landedAt: nil,
          projectSlug: nil),
        DropZoneModel.UploadCard(
          filename: "uploading.jpg",
          fileURL: URL(fileURLWithPath: "/pinax-ring/uploading.jpg"),
          phase: .uploading,
          thumbnail: nil,
          landedAt: nil,
          projectSlug: nil),
      ],
      draggedFileURLs: [],
      projects: [],
      selectedProjectSlug: nil)

    let host = CountingHostingView(rootView: DropZoneView(model: model, state: state, isPreview: true))
    let window = makeFloatingPanel(contentView: host, origin: CGPoint(x: 600, y: 320))
    defer { window.orderOut(nil) }

    await spin(until: {
      ringViews(in: host).count == 2
        && ringViews(in: host).allSatisfy(\.hasActiveAnimations)
    })
    // Allow initial SwiftUI/AppKit layout pass to settle.
    await spin(duration: 0.1)
    host.layoutCount = 0

    // Pump for ~18 display frames; Core Animation runs on render server with 0 layout invalidations.
    await spin(duration: 0.3)
    #expect(host.layoutCount == 0, "expected 0 NSHostingView.layout() calls, got \(host.layoutCount)")
  }

  @Test("DropZoneController pauses periodic status timelines when its panel hides and unpauses when shown")
  func controllerUpdatesPanelHiddenState() async throws {
    let directory = makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let thumbnails = ThumbnailCache(
      cacheDirectory: directory,
      fetcher: { _ in throw URLError(.unsupportedURL) })
    let model = DropZoneModel(service: IdleRingTestService(), thumbnails: thumbnails)
    model.copiesURLsAutomatically = false
    let suite = "pinaxui-ring-panel-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let controller = DropZoneController(
      model: model,
      preferences: PreferencesStore(defaults: defaults))

    #expect(controller.viewState.isPanelHidden)

    model.revealOnDemand()
    await spin(until: { controller.panelWindow?.isVisible == true })
    #expect(!controller.viewState.isPanelHidden)

    model.dismiss()
    await spin(until: { controller.panelWindow?.isVisible == false })
    #expect(controller.viewState.isPanelHidden)

    model.revealOnDemand()
    await spin(until: { controller.panelWindow?.isVisible == true })
    #expect(!controller.viewState.isPanelHidden)
    controller.setEnabled(false)
  }

  @Test("StatusRingNSView draws clockwise from 12 o'clock matching UploadRingShape")
  func ringOrientationClockwiseFromTop() throws {
    let ring = StatusRingNSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
    let window = makeFloatingPanel(
      contentView: ring,
      origin: CGPoint(x: 600, y: 320),
      size: CGSize(width: 40, height: 40))
    defer { window.orderOut(nil) }
    ring.configure(
      radius: 8,
      mode: .uploading(startedAt: Date().addingTimeInterval(-100)),
      reducesMotion: false,
      trackColor: NSColor.clear.cgColor,
      activeColor: NSColor.red.cgColor)
    ring.layoutSubtreeIfNeeded()

    // Freeze at 20% fill (12 o'clock clockwise, before 3 o'clock) and render in a window.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    ring.activeLayer.removeAllAnimations()
    ring.activeLayer.strokeEnd = 0.2
    CATransaction.commit()

    let rep = try #require(ring.bitmapImageRepForCachingDisplay(in: ring.bounds))
    ring.cacheDisplay(in: ring.bounds, to: rep)

    let width = Int(rep.pixelsWide)
    let height = Int(rep.pixelsHigh)
    var topRight = 0
    var topLeft = 0
    var bottomRight = 0
    var bottomLeft = 0
    for y in 0..<height {
      for x in 0..<width {
        guard let color = rep.colorAt(x: x, y: y), color.redComponent > 0.7 else { continue }
        switch (x >= width / 2, y < height / 2) {
        case (true, true): topRight += 1
        case (false, true): topLeft += 1
        case (true, false): bottomRight += 1
        case (false, false): bottomLeft += 1
        }
      }
    }
    #expect(topRight > 0)
    // Round lineCap at 12 o'clock extends ~1.2 pt into topLeft; bottom half stays untouched.
    #expect(topRight > topLeft * 5)
    #expect(bottomRight == 0)
    #expect(bottomLeft == 0)
  }

  @Test("DropZoneStatusTimeline renders in both List and Shelf when paused or live")
  func statusTimelinePausedAndLive() async throws {
    let directory = makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = DropZoneModel.preview(directory: directory)
    let outcome = UploadOutcome(
      sha256: String(repeating: "bb", count: 32),
      key: "blog/shot.png",
      url: "https://img.example.com/blog/shot.png",
      mime: "image/png",
      originalFilename: "shot.png",
      byteSize: 1024,
      width: 400,
      height: 300,
      uploadedAt: "2026-12-13T00:00:00Z",
      deduplicated: false,
      dryRun: false)
    let card = DropZoneModel.UploadCard(
      filename: "shot.png",
      fileURL: URL(fileURLWithPath: "/pinax-ring/shot.png"),
      phase: .done(outcome),
      thumbnail: nil,
      landedAt: Date(),
      projectSlug: nil)
    model.seedPreview(cards: [card], draggedFileURLs: [], projects: [], selectedProjectSlug: nil)

    for isPaused in [false, true] {
      for layout in [DropZoneLayout.list, .shelf] {
        let state = DropZoneViewState()
        state.isPanelHidden = isPaused
        state.layout = layout
        let host = CountingHostingView(rootView: DropZoneView(model: model, state: state))
        let window = makeFloatingPanel(contentView: host, origin: CGPoint(x: 600, y: 320))
        defer { window.orderOut(nil) }
        await spin(until: {
          (state.layoutFrames[DropZoneLayoutKey.Part(card: card.id, role: .statusText)]?.width ?? 0) > 0
        })
        let statusFrame = try #require(
          state.layoutFrames[DropZoneLayoutKey.Part(card: card.id, role: .statusText)])
        #expect(statusFrame.width > 0 && statusFrame.height > 0)
      }
    }
  }

  // MARK: - Helpers

  /// A view state with motion on. `DropZoneViewState` reads the host's Reduce
  /// Motion setting, which is on for CI runners; animation tests decide it themselves.
  private func motionState() -> DropZoneViewState {
    let state = DropZoneViewState()
    state.reducesMotion = false
    return state
  }

  private func makeDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-ring-tests-\(UUID().uuidString)", isDirectory: true)
  }

  private func makeFloatingPanel(
    contentView: NSView, origin: CGPoint, size: CGSize? = nil
  ) -> NSPanel {
    let window = NSPanel(
      contentRect: NSRect(origin: origin, size: size ?? DropZonePanel.defaultSize),
      styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered,
      defer: false)
    window.level = .floating
    window.contentView = contentView
    window.orderFrontRegardless()
    return window
  }

  private func ringViews(in root: NSView) -> [StatusRingNSView] {
    var found: [StatusRingNSView] = []
    if let ring = root as? StatusRingNSView { found.append(ring) }
    for child in root.subviews {
      found.append(contentsOf: ringViews(in: child))
    }
    return found
  }

  nonisolated private func pumpRunLoop(until date: Date) {
    RunLoop.main.run(until: date)
  }

  private func spin(duration: TimeInterval) async {
    let deadline = Date().addingTimeInterval(duration)
    while Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.02))
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.02))
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    pumpRunLoop(until: Date().addingTimeInterval(0.02))
  }
}

/// Routes `StatusRingNSView.windowIsUnoccluded` to a test-controlled flag.
private final class OcclusionStub: @unchecked Sendable {
  static let shared = OcclusionStub()
  private var visible = true

  func set(visible: Bool, notify window: NSWindow? = nil) {
    self.visible = visible
    StatusRingNSView.windowIsUnoccluded = { [self] _ in self.visible }
    if let window {
      NotificationCenter.default.post(
        name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }
  }
}

private final class CountingHostingView<Content: View>: NSHostingView<Content> {
  var layoutCount = 0

  override func layout() {
    layoutCount += 1
    super.layout()
  }
}

private struct CompressingPairView: View {
  let uploadCard: DropZoneModel.UploadCard
  let compressCard: CompressZoneModel.Card
  @ObservedObject var state: DropZoneViewState

  var body: some View {
    HStack(spacing: 12) {
      StatusThumbnail(
        card: uploadCard,
        width: 54,
        height: 54,
        radius: 9,
        knob: 20,
        reducesMotion: state.reducesMotion,
        retry: DropZoneCardAction(id: "retry", symbol: "arrow.clockwise", help: "Retry", perform: {}))
      CompressStatusThumbnail(
        card: compressCard,
        kind: .compressing,
        width: 54,
        height: 54,
        radius: 9,
        knob: 20,
        reducesMotion: state.reducesMotion)
    }
    .padding(16)
  }
}

private struct CompressStatusThumbnailWrapper: View {
  let card: CompressZoneModel.Card
  @ObservedObject var state: DropZoneViewState

  var body: some View {
    CompressStatusThumbnail(
      card: card,
      kind: .compressing,
      width: 54,
      height: 54,
      radius: 9,
      knob: 20,
      reducesMotion: state.reducesMotion)
      .padding(24)
  }
}

private final class IdleRingTestService: DropZoneService, @unchecked Sendable {
  func projects() throws -> [Project] { [] }
  func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    PreparedDrop(fileURL: fileURL, projectSlug: projectSlug)
  }
  func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome {
    throw CancellationError()
  }
  func moveAsset(
    sha256: String, fromProject: String?, toProject: String?, confirmed: Bool
  ) async throws {}
}
