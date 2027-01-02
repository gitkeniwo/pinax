import AppKit
import CatalogCore
import Foundation
import SwiftUI
@testable import PinaxUI
import Testing

/// The panel's own motion (window, drag-over, cards, review bar) and the
/// settings preview's Replay.
///
/// Serialized: hosted windows do not survive interleaving at suspension
/// points (LayoutStabilityTests).
@MainActor
@Suite(.serialized) struct DropZonePanelMotionTests {
  typealias Step = DropZonePreviewController.ReplayStep

  // MARK: - Panel motion

  @Test("Reduce Motion makes every panel animation instant; otherwise each one moves")
  func reduceMotionAnimations() {
    typealias M = DropZonePanelMotion
    for reduces in [false, true] {
      #expect((M.appear(reducesMotion: reduces) == nil) == reduces)
      #expect((M.disappear(reducesMotion: reduces) == nil) == reduces)
      #expect((M.drag(reducesMotion: reduces) == nil) == reduces)
      #expect((M.cardShift(reducesMotion: reduces) == nil) == reduces)
      #expect((M.cardRemoval(reducesMotion: reduces) == nil) == reduces)
      #expect((M.status(reducesMotion: reduces) == nil) == reduces)
      for showing in [false, true] {
        #expect((M.reviewBar(showing: showing, reducesMotion: reduces) == nil) == reduces)
      }
      for index in 0..<12 {
        #expect((M.cardInsertion(index: index, reducesMotion: reduces) == nil) == reduces)
      }
    }
  }

  @Test("The hosted panel reports its surface motion still under Reduce Motion, moving otherwise")
  func hostedReport() async throws {
    let directory = makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = DropZoneModel.preview(directory: directory)
    model.seedPreview(
      cards: DropZonePreviewSamples.cards(
        for: .results, pictures: DropZonePreviewSamples.pictures(in: directory),
        projectSlug: nil, now: Date()),
      draggedFileURLs: [], projects: [], selectedProjectSlug: nil)
    for reduces in [false, true] {
      let state = DropZoneViewState()
      state.reducesMotion = reduces
      let window = host(DropZoneView(model: model, state: state))
      defer { window.orderOut(nil) }
      await spin { state.panelMotion != nil }
      let report = try #require(state.panelMotion)
      #expect(report.dragFades == !reduces, "\(report)")
      #expect(report.cardsSlideIn == !reduces, "\(report)")
      #expect(report.cardsFadeOut == !reduces, "\(report)")
      #expect(report.statusFades == !reduces, "\(report)")
      #expect(report.reviewBarSlides == !reduces, "\(report)")
    }
  }

  @Test("Cancel in review: the cards fade out and the empty state fades back; at once under Reduce Motion")
  func cancelFadesCardsOut() async throws {
    for reduces in [false, true] {
      let thumbnails = ThumbnailCache(
        cacheDirectory: FileManager.default.temporaryDirectory
          .appendingPathComponent("pinaxui-motion-\(UUID().uuidString)", isDirectory: true),
        fetcher: { _ in throw URLError(.unsupportedURL) })
      let service = MotionSpyService()
      let model = DropZoneModel(service: service, thumbnails: thumbnails)
      model.copiesURLsAutomatically = false
      let state = DropZoneViewState()
      state.reducesMotion = reduces
      let window = host(DropZoneView(model: model, state: state))
      defer { window.orderOut(nil) }
      model.drop(
        fileURLs: ["a.jpg", "b.png"].map { URL(fileURLWithPath: "/pinax-dz-motion/\($0)") },
        modifiers: [.shift])
      await spin { model.cards.count == 2 && model.cards.allSatisfy(\.phase.isReview) }
      #expect(model.isReviewing)

      model.cancelReview()
      await spin { state.layoutFrames[DropZoneLayoutKey.Part(card: nil, role: .reviewBar)] == nil }
      #expect(model.cards.isEmpty)
      #expect(service.uploads == 0)
      let report = try #require(state.panelMotion)
      #expect(report.cardsFadeOut == !reduces, "\(report)")
    }
  }

  @Test("The panel slides out of its own corner")
  func appearOffsetFollowsCorner() {
    for corner in DropZoneCorner.allCases {
      let offset = DropZonePanelMotion.appearOffset(corner: corner)
      #expect(offset.dx * offset.dx + offset.dy * offset.dy > 0)
      let left = corner == .topLeft || corner == .bottomLeft
      let top = corner == .topLeft || corner == .topRight
      #expect((offset.dx < 0) == left, "\(corner)")
      // AppKit's y grows upward.
      #expect((offset.dy > 0) == top, "\(corner)")
    }
  }

  @Test("Under Reduce Motion the window shows and goes at once; otherwise it fades, and goes once the fade ends")
  func windowShowAndHide() async throws {
    for reduces in [true, false] {
      let model = DropZoneModel(
        service: MotionSpyService(),
        thumbnails: ThumbnailCache(
          cacheDirectory: makeDirectory(), fetcher: { _ in throw URLError(.unsupportedURL) }))
      model.copiesURLsAutomatically = false
      let defaults = try #require(UserDefaults(suiteName: "pinaxui-motion-\(UUID().uuidString)"))
      let controller = DropZoneController(
        model: model, preferences: PreferencesStore(defaults: defaults))
      controller.viewState.reducesMotion = reduces

      model.revealOnDemand()
      await spin { controller.panelWindow?.isVisible == true }
      #expect(controller.windowChanges == [.appeared(animated: !reduces)])

      model.dismiss()
      await spin { controller.windowChanges.count == 2 }
      #expect(controller.windowChanges.last == .disappeared(animated: !reduces))
      if reduces {
        #expect(controller.panelWindow?.isVisible == false)
      } else {
        // Still fading right after the hide; gone once the fade ends.
        #expect(controller.panelWindow?.isVisible == true)
        await spin { controller.panelWindow?.isVisible == false }
        #expect(controller.panelWindow?.isVisible == false)
        #expect(controller.panelWindow?.alphaValue == 1)
      }
      controller.panelWindow?.orderOut(nil)
    }
  }

  // MARK: - Replay

  @Test("Replay: cards drop in, compress, upload and finish, in that order, and it ends on Results")
  func replayOrderAndEnd() async throws {
    let directory = makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (preview, service, copied) = makePreview(directory)
    preview.show(.review, projects: [], projectSlug: nil)
    var seen: [(steps: [Step], phases: [DropZoneModel.UploadCard.Phase], ids: [UUID])] = []
    preview.replayPause = { _ in
      seen.append((preview.replaySteps, preview.model.cards.map(\.phase), preview.model.cards.map(\.id)))
      await Task.yield()
    }

    await preview.runReplay(projects: [], projectSlug: nil)

    #expect(preview.replaySteps == [.inserted, .compressing, .uploading, .done])
    // The empty lead, then a hold after each step but the last.
    #expect(seen.map(\.steps.count) == [0, 1, 2, 3])
    #expect(seen.first?.phases.isEmpty == true)
    #expect(seen.dropFirst().allSatisfy { $0.phases.count == 3 })
    #expect(seen[1].phases.allSatisfy { $0 == .waiting })
    #expect(seen[2].phases.allSatisfy { $0 == .compressing })
    #expect(seen[3].phases.allSatisfy { $0 == .uploading })
    // The same three cards throughout: only their state changes.
    #expect(Set(seen.dropFirst().map(\.ids)).count == 1)
    #expect(seen.last?.ids == preview.model.cards.map(\.id))

    #expect(preview.stage == .results)
    #expect(!preview.isReplaying)
    #expect(!preview.model.isReviewing)
    let cards = preview.model.cards
    try #require(cards.count == 3)
    let outcomes = cards.compactMap { card -> UploadOutcome? in
      if case .done(let outcome) = card.phase { return outcome }
      return nil
    }
    #expect(outcomes.count == 3)
    #expect(cards[0].compression != nil, "one copy smaller")
    #expect(cards[1].compression == nil && outcomes[1].deduplicated == false, "one sent as it was")
    #expect(outcomes[2].deduplicated, "one already in the library")

    #expect(service.uploads == 0)
    #expect(service.prepares == 0)
    #expect(service.moves == 0)
    #expect(copied.strings.isEmpty)
  }

  @Test("While a replay runs the button waits and a second press does nothing; after, it can run again")
  func replayDisablesButton() async {
    let directory = makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (preview, _, _) = makePreview(directory)
    #expect(preview.canReplay)
    var duringRun: [Bool] = []
    preview.replayPause = { _ in
      duringRun.append(preview.canReplay)
      // A press mid-run.
      preview.replay(projects: [], projectSlug: nil)
      await Task.yield()
    }

    await preview.runReplay(projects: [], projectSlug: nil)

    #expect(duringRun.count == 4)
    #expect(duringRun.allSatisfy { !$0 })
    #expect(preview.replaySteps == [.inserted, .compressing, .uploading, .done])
    #expect(preview.canReplay)
  }

  @Test("Choosing a state mid-replay ends the replay there and shows that state")
  func choosingStateStopsReplay() async {
    let directory = makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (preview, _, _) = makePreview(directory)
    preview.replayPause = { _ in
      if preview.replaySteps == [.inserted, .compressing] {
        preview.show(.empty, projects: [], projectSlug: nil)
      }
      await Task.yield()
    }

    await preview.runReplay(projects: [], projectSlug: nil)

    #expect(preview.replaySteps == [.inserted, .compressing])
    #expect(preview.stage == .empty)
    #expect(preview.model.cards.isEmpty)
    #expect(preview.canReplay)
  }

  @Test("DropZonePanel stays stationary, non-cycling, and non-activating across Spaces")
  @MainActor func panelSpaceAndFocusIsolation() {
    let expected: NSWindow.CollectionBehavior = [
      .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    #expect(DropZonePanel.defaultCollectionBehavior == expected)
    let panel = DropZonePanel(contentView: NSView(), size: DropZonePanel.defaultSize)
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(panel.level == .floating)
    #expect(panel.collectionBehavior == expected)
    #expect(!panel.isFloatingPanel)
    #expect(!panel.hidesOnDeactivate)
    #expect(panel.becomesKeyOnlyIfNeeded)
    #expect(!panel.canBecomeKey)
    #expect(!panel.canBecomeMain)
  }

  @Test("A visible panel left off the active Space is pulled back, or rebuilt when AppKit refuses")
  func activeSpaceRecovery() async throws {
    let preferences = PreferencesStore(defaults: try makeDefaults())
    let host = makePanelHost(preferences: preferences)
    host.viewState.reducesMotion = true
    defer {
      host.refresh(visible: false, reviewing: false, hasCards: false, isDragActive: false)
      host.panel?.orderOut(nil)
    }

    host.refresh(visible: true, reviewing: false, hasCards: false, isDragActive: false)
    let original = try #require(host.panel)
    #expect(original.isVisible)
    #expect(host.panelRebuildCount == 0)

    // First refresh check and recovery's guard see it off-Space; re-asserting
    // the collection behavior and ordering front brings it back.
    var checks = 0
    host.panelIsOnActiveSpace = { panel in
      guard panel === original else { return true }
      checks += 1
      return checks >= 3
    }
    host.refresh(visible: true, reviewing: false, hasCards: false, isDragActive: false)
    #expect(host.panel === original)
    #expect(original.isVisible)
    #expect(host.panelRebuildCount == 0)
    #expect(checks == 3)

    // AppKit keeps refusing the reused window: it is replaced on the active Space.
    host.panelIsOnActiveSpace = { panel in panel !== original }
    host.refresh(visible: true, reviewing: false, hasCards: false, isDragActive: false)
    #expect(host.panelRebuildCount == 1)
    let rebuilt = try #require(host.panel)
    #expect(rebuilt !== original)
    #expect(rebuilt.isVisible)
    #expect(rebuilt.collectionBehavior == DropZonePanel.defaultCollectionBehavior)
    #expect(!original.isVisible)
  }

  @Test("An active-Space rebuild uses the current review state, not the previous one")
  func activeSpaceRebuildUsesCurrentReviewState() async throws {
    let preferences = PreferencesStore(defaults: try makeDefaults())
    let host = makePanelHost(preferences: preferences)
    host.viewState.reducesMotion = true
    defer {
      host.refresh(visible: false, reviewing: false, hasCards: false, isDragActive: false)
      host.panel?.orderOut(nil)
    }

    host.refresh(visible: true, reviewing: true, hasCards: false, isDragActive: false)
    let original = try #require(host.panel)
    #expect(original.canBecomeKey)

    // Review ends in the same refresh that rebuilds a stranded panel: the new
    // panel must not inherit the previous review's key eligibility.
    host.panelIsOnActiveSpace = { panel in panel !== original }
    host.refresh(visible: true, reviewing: false, hasCards: false, isDragActive: false)
    let rebuilt = try #require(host.panel)
    #expect(rebuilt !== original)
    #expect(host.panelRebuildCount == 1)
    #expect(!rebuilt.canBecomeKey)
  }

  @Test("The beside preview window cannot become key or main and detaches with hover or hide")
  func besideWindowLifecycle() async throws {
    let preferences = PreferencesStore(defaults: try makeDefaults())
    let host = makePanelHost(preferences: preferences)
    let cardID = UUID()
    host.viewState.reducesMotion = true
    defer {
      host.viewState.hover.cardHover(false, cardID: cardID, image: nil)
      host.refresh(visible: false, reviewing: false, hasCards: false, isDragActive: false)
      host.panel?.orderOut(nil)
    }

    host.refresh(visible: true, reviewing: false, hasCards: false, isDragActive: false)
    await spin { host.panel?.isVisible == true }
    let panel = try #require(host.panel)

    let image = try #require(makeImage())
    host.viewState.hover.delay = .zero
    host.viewState.hover.cardFrames[cardID] = CGRect(x: 0, y: 60, width: 200, height: 90)
    host.viewState.hover.cardHover(true, cardID: cardID, image: image)
    await spin { host.besideWindow?.parent === panel }
    let beside = try #require(host.besideWindow)

    #expect(!beside.canBecomeKey)
    #expect(!beside.canBecomeMain)
    #expect(beside.becomesKeyOnlyIfNeeded)
    #expect(beside.ignoresMouseEvents)
    #expect(!beside.isOpaque)
    #expect(beside.backgroundColor == .clear)
    #expect(beside.level == .floating)
    #expect(beside.collectionBehavior == DropZonePanel.defaultCollectionBehavior)

    // Pointer leaves the card: the window stays while its preview fades,
    // and a preview that returns keeps it.
    host.besideFade = .seconds(60)
    host.viewState.hover.cardHover(false, cardID: cardID, image: nil)
    try await Task.sleep(for: .milliseconds(100))
    #expect(beside.parent === panel)
    #expect(beside.isVisible)
    host.besideFade = .milliseconds(300)
    host.viewState.hover.cardHover(true, cardID: cardID, image: image)
    host.viewState.hover.cardHover(false, cardID: cardID, image: nil)
    try await Task.sleep(for: .milliseconds(50))
    host.viewState.hover.cardHover(true, cardID: cardID, image: image)
    try await Task.sleep(for: .milliseconds(500))
    #expect(beside.parent === panel)

    // Gone for good, the child window is unhooked and hidden.
    host.viewState.hover.cardHover(false, cardID: cardID, image: nil)
    await spin { beside.parent == nil && !beside.isVisible }
    #expect(beside.parent == nil)
    #expect(!beside.isVisible)

    // Hover again, then hide the panel: the child leaves with its parent.
    host.viewState.hover.cardHover(true, cardID: cardID, image: image)
    await spin { beside.parent === panel }
    #expect(beside.parent === panel)
    host.refresh(visible: false, reviewing: false, hasCards: false, isDragActive: false)
    await spin { !panel.isVisible && beside.parent == nil }
    #expect(!panel.isVisible)
    #expect(beside.parent == nil)
    #expect(!beside.isVisible)
  }

  // MARK: - Helpers

  private func makeDefaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "pinaxui-panel-motion-\(UUID().uuidString)"))
  }

  private func makePanelHost(preferences: PreferencesStore) -> DropZonePanelHost {
    DropZonePanelHost(
      preferences: preferences,
      look: .upload(preferences),
      corner: { .topRight },
      frame: { visibleFrame, size in
        NSRect(
          x: visibleFrame.maxX - size.width, y: visibleFrame.maxY - size.height,
          width: size.width, height: size.height)
      },
      content: { _ in
        NSView(frame: NSRect(origin: .zero, size: DropZonePanel.defaultSize))
      },
      onPointerEnter: {},
      onPointerExit: {},
      onPointerActivity: {},
      maxHeight: { _, _ in CGFloat(DropZoneSize.heightRange.upperBound) },
      extraPlacementEvents: []
    )
  }

  private func makeImage() -> CGImage? {
    let context = CGContext(
      data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    return context?.makeImage()
  }

  private func makeDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("pinaxui-panel-motion-\(UUID().uuidString)", isDirectory: true)
  }

  private func makePreview(
    _ directory: URL
  ) -> (DropZonePreviewController, MotionSpyService, MotionCopySpy) {
    let service = MotionSpyService()
    let copied = MotionCopySpy()
    let preview = DropZonePreviewController(
      directory: directory, service: service, urlCopier: { copied.strings.append($0) })
    return (preview, service, copied)
  }

  private func host(_ view: some View) -> NSWindow {
    let window = NSPanel(
      contentRect: NSRect(origin: .zero, size: DropZonePanel.defaultSize),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: view)
    window.orderFrontRegardless()
    return window
  }

  nonisolated private func pumpRunLoop(until date: Date) {
    RunLoop.main.run(until: date)
  }

  private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.02))
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

private final class MotionSpyService: DropZoneService, @unchecked Sendable {
  private let lock = NSLock()
  private var counts = (uploads: 0, prepares: 0, moves: 0)

  var uploads: Int { lock.withLock { counts.uploads } }
  var prepares: Int { lock.withLock { counts.prepares } }
  var moves: Int { lock.withLock { counts.moves } }

  func projects() throws -> [Project] { [] }

  func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    lock.withLock { counts.prepares += 1 }
    return PreparedDrop(fileURL: fileURL, projectSlug: projectSlug)
  }

  func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome {
    lock.withLock { counts.uploads += 1 }
    throw CancellationError()
  }

  func moveAsset(
    sha256: String, fromProject: String?, toProject: String?, confirmed: Bool
  ) async throws {
    lock.withLock { counts.moves += 1 }
  }
}

@MainActor
private final class MotionCopySpy {
  var strings: [String] = []
}
