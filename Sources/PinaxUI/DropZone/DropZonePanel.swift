import AppKit
import Combine
import OSLog
import SwiftUI

/// The floating, never-focus-stealing surface for both the drop target and
/// the results list (one window, not two). An `NSPanel` rather
/// than a scene: `.nonactivatingPanel` keeps focus with the app the user is
/// dragging out of, which a SwiftUI `Window` cannot promise.
final class DropZonePanel: NSPanel {
  static let defaultSize = DropZoneSize.defaultSize
  /// Visible on every Space and over full-screen apps, stationary in Mission
  /// Control and out of window cycling. `.moveToActiveSpace` is mutually
  /// exclusive with `.canJoinAllSpaces`, so recovery re-asserts this set
  /// instead of switching behaviors.
  static let defaultCollectionBehavior: NSWindow.CollectionBehavior = [
    .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
  ]

  /// False while unattended: the panel must not take key focus from the app
  /// the user is dragging out of. On only while a review waits, so Esc and
  /// Return reach its Cancel and Upload.
  var allowsBecomingKey = false

  init(contentView: NSView, size: CGSize) {
    super.init(
      contentRect: NSRect(origin: .zero, size: size),
      // Resizable: the edge and the corner grip change the size
      // inside Settings' ranges; the size left at is written back.
      styleMask: [.nonactivatingPanel, .borderless, .resizable],
      backing: .buffered,
      defer: false
    )
    self.contentView = contentView
    isFloatingPanel = false
    level = .floating
    // `.stationary` + `.ignoresCycle` keep the panel out of Space/window-cycle
    // focus restoration so switching to another Space or app doesn't flash
    // the panel and snap back to the gallery's Space.
    collectionBehavior = Self.defaultCollectionBehavior
    becomesKeyOnlyIfNeeded = true
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    isMovableByWindowBackground = true
    hidesOnDeactivate = false
    contentMinSize = CGSize(
      width: DropZoneSize.widthRange.lowerBound, height: DropZoneSize.heightRange.lowerBound)
    contentMaxSize = CGSize(
      width: DropZoneSize.widthRange.upperBound, height: DropZoneSize.heightRange.upperBound)
  }

  /// The zone must never take key focus while unattended, even when clicked.
  override var canBecomeKey: Bool { allowsBecomingKey }
  override var canBecomeMain: Bool { false }
}

/// Owns the upload zone's panel and keeps its visibility in step with the
/// model. Pure AppKit glue; every decision lives in `DropZoneModel`
/// (visibility) and `PreferencesStore` + `DropZoneStacking` (where the
/// panel sits). Placement is always *recomputed* from live screen geometry
/// — never nudged incrementally — so a screen change re-places the panel
/// instead of stranding it off-screen. Drags reach it through the one
/// `DragHub` every zone shares.
@MainActor
public final class DropZoneController: ObservableObject {
  public let model: DropZoneModel
  private let preferences: PreferencesStore
  let hub: DragHub
  private let host: DropZonePanelHost
  private var modelCancellable: AnyCancellable?

  /// The view-side state of the one panel: its drop flag, hover preview and
  /// the look the preferences push (layout).
  var viewState: DropZoneViewState { host.viewState }
  var applyLookCount: Int { host.applyLookCount }
  var placementCheckCount: Int { host.placementCheckCount }
  /// Test seam: how many times placement was recomputed from live screen
  /// geometry. The property is that the panel re-places itself after a
  /// screen change — this counts the re-placement itself, which no assertion
  /// on "the corner setting was read" can stand in for.
  public var placementRecomputations: Int { host.placementRecomputations }
  /// Test seam: each show and hide of the window, and whether it animated.
  var windowChanges: [DropZonePanelMotion.WindowChange] { host.windowChanges }
  /// Sliding in: the frame is on its way to where placement put it.
  /// Test seam too — a frame read before this clears is mid-slide.
  public var isAppearing: Bool { host.isAppearing }

  /// - Parameter hub: the drag monitor shared with the other zones; a zone
  ///   made on its own gets its own.
  public init(model: DropZoneModel, preferences: PreferencesStore, hub: DragHub? = nil) {
    self.model = model
    self.preferences = preferences
    let hub = hub ?? DragHub()
    self.hub = hub
    let compress = preferences.localCompress
    self.host = DropZonePanelHost(
      preferences: preferences,
      look: .upload(preferences),
      corner: { preferences.dropZoneCorner },
      frame: { visibleFrame, activeSize in
        let otherSize = CGSize(
          width: compress.size.width,
          height: compress.usesSeparateDraggingSize
            ? max(compress.size.height, compress.draggingSize.height) : compress.size.height)
        return DropZoneStacking.frames(
          upload: preferences.dropZoneCorner,
          compress: compress.isEnabled ? compress.corner : nil,
          uploadSize: activeSize, compressSize: otherSize,
          visibleFrame: visibleFrame
        ).upload
      },
      content: { state in
        let hosting = NSHostingView(rootView: DropZoneView(model: model, state: state))
        // The panel sets the size; the root fills whatever it is.
        hosting.sizingOptions = []
        return hosting
      },
      onPointerEnter: { [weak model] in model?.pointerDidEnter() },
      onPointerExit: { [weak model] in model?.pointerDidExit() },
      onPointerActivity: { [weak model] in model?.pointerDidInteract() },
      maxHeight: { visibleFrame, isCompact in
        let otherHeight = compress.usesSeparateDraggingSize
          ? max(compress.size.height, compress.draggingSize.height) : compress.size.height
        return DropZoneStacking.maxHeight(
          ownCorner: preferences.dropZoneCorner,
          otherCorner: compress.isEnabled ? compress.corner : nil,
          otherHeight: otherHeight, visibleFrame: visibleFrame,
          maxLimit: CGFloat(
            isCompact
              ? DropZoneDraggingSize.heightRange.upperBound
              : DropZoneSize.heightRange.upperBound))
      },
      extraPlacementEvents: [compress.observePlacement])
    hub.register(
      self,
      sample: { [weak model] drag, modifiers in
        model?.dragDidChange(drag, modifiers: modifiers)
      },
      ended: { [weak model] in model?.dragDidEnd() })
    modelCancellable = model.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.refreshWindowVisibility() }
  }

  public func setEnabled(_ enabled: Bool) {
    hub.setActive(enabled, for: self)
    if !enabled {
      model.disable()
      refreshWindowVisibility()
    }
  }

  /// The panel's current frame, nil while it has never been shown. Read-only
  /// exposure for tests; placement itself stays private.
  public var panelFrame: NSRect? { host.panel?.frame }
  /// The panel's content view, nil while it has never been shown. Read-only
  /// exposure for tests: its tracking area is the pointer wiring.
  public var panelContentView: NSView? { host.panel?.contentView }
  /// The panel itself, nil while it has never been shown. Read-only
  /// exposure for tests (its appearance, its frame).
  var panelWindow: NSPanel? { host.panel }
  /// Whether the panel is currently in compact dragging/empty mode; for tests.
  var isCompactMode: Bool { host.isCompactMode }

  private func refreshWindowVisibility() {
    host.refresh(
      visible: model.isWindowVisible, reviewing: model.isReviewing,
      hasCards: !model.cards.isEmpty, isDragActive: model.isDragActive)
  }
}

/// One zone's look and size, as Settings ▸ Drop Zone ▸ Look keeps them:
/// the upload zone's in `PreferencesStore`, the compress zone's in
/// `LocalCompressPreferences`.
@MainActor
struct DropZoneLookSource {
  let layout: @MainActor () -> DropZoneLayout
  let transparency: @MainActor () -> Int
  let appearance: @MainActor () -> DropZoneAppearance
  let size: @MainActor () -> CGSize
  let setSize: @MainActor (CGSize) -> Void
  let usesSeparateDraggingSize: @MainActor () -> Bool
  let draggingSize: @MainActor () -> CGSize
  let setDraggingSize: @MainActor (CGSize) -> Void
  let observe: @MainActor (@escaping @MainActor () -> Void) -> AnyCancellable

  static func upload(_ preferences: PreferencesStore) -> DropZoneLookSource {
    DropZoneLookSource(
      layout: { preferences.dropZoneLayout },
      transparency: { preferences.dropZoneTransparency },
      appearance: { preferences.dropZoneAppearance },
      size: { preferences.dropZoneSize },
      setSize: { preferences.setDropZoneSize($0) },
      usesSeparateDraggingSize: { preferences.dropZoneUsesSeparateDraggingSize },
      draggingSize: { preferences.dropZoneDraggingSize },
      setDraggingSize: { preferences.setDropZoneDraggingSize($0) },
      observe: { preferences.observeDropZoneLook($0) })
  }

  static func compress(_ preferences: LocalCompressPreferences) -> DropZoneLookSource {
    DropZoneLookSource(
      layout: { preferences.layout },
      transparency: { preferences.transparency },
      appearance: { preferences.appearance },
      size: { preferences.size },
      setSize: { preferences.setSize($0) },
      usesSeparateDraggingSize: { preferences.usesSeparateDraggingSize },
      draggingSize: { preferences.draggingSize },
      setDraggingSize: { preferences.setDraggingSize($0) },
      observe: { preferences.observeLook($0) })
  }
}

/// One zone's floating panel: made on first show, slid in from its corner,
/// faded out, re-placed on every screen or setting change, and given the
/// look Settings ▸ Drop Zone sets. The zones differ only in what they host
/// and where they sit, which the controller hands in.
@MainActor
final class DropZonePanelHost {
  let viewState = DropZoneViewState()
  private let preferences: PreferencesStore
  private let look: DropZoneLookSource
  private let corner: @MainActor () -> DropZoneCorner
  /// The zone's frame inside a screen's visible frame for its active size.
  private let frame: @MainActor (NSRect, CGSize) -> NSRect
  private let content: @MainActor (DropZoneViewState) -> NSView
  private let onPointerEnter: @MainActor () -> Void
  private let onPointerExit: @MainActor () -> Void
  private let onPointerActivity: @MainActor () -> Void
  /// The tallest this zone can stand: the Settings range, or less where
  /// two zones share a side and the snap on release would shrink it.
  private let maxHeight: @MainActor (NSRect, Bool) -> CGFloat
  private(set) var panel: DropZonePanel?
  /// Whether the panel is currently using its compact dragging/empty size.
  private(set) var isCompactMode = false {
    didSet {
      // The view hides the results list in compact mode, so a shrinking panel
      // never draws a clipped list. Publish only on an actual change.
      if viewState.isCompactMode != isCompactMode {
        viewState.isCompactMode = isCompactMode
      }
    }
  }
  /// Test seam: whether AppKit puts the panel on the active Space. Production
  /// asks `NSWindow.isOnActiveSpace`; tests can simulate a stranded panel.
  var panelIsOnActiveSpace: (NSPanel) -> Bool = { $0.isOnActiveSpace }
  private var lastVisible = false
  private var lastHasCards = false
  private var lastIsDragActive = false
  /// The hover preview beside the panel: its own window, attached to the
  /// panel, never taking a click.
  private(set) var besideWindow: NSPanel?
  private let besidePlacement = DropZoneBesidePlacement()
  private var besideCancellable: AnyCancellable?
  /// The side preview's window waiting out its view's fade before it goes.
  private var besideDetach: Task<Void, Never>?
  /// How long that takes. A test stretches it.
  var besideFade: Duration = .seconds(DropZoneChromeMotion.groundFade)
  private static let log = Logger(subsystem: "app.pinax", category: "drop-zone")
  private var lookCancellable: AnyCancellable?
  private var placementCancellables: [AnyCancellable] = []
  private var screenObserver: (any NSObjectProtocol)?
  private var reduceMotionObserver: (any NSObjectProtocol)?
  private var activeSpaceObserver: (any NSObjectProtocol)?
  private var resizeObserver: (any NSObjectProtocol)?
  private var resizeStartObserver: (any NSObjectProtocol)?
  private(set) var applyLookCount = 0
  private(set) var placementCheckCount = 0
  private(set) var panelRebuildCount = 0
  /// The display the visible panel was last placed on. With "follow cursor"
  /// on, a drag that crosses between displays re-places the zone onto the
  /// display the cursor is now on.
  private var placedScreenID: CGDirectDisplayID?
  /// A review was waiting on screen at the last look: the panel took key
  /// once, as it began.
  private var wasReviewing = false
  private(set) var placementRecomputations = 0
  private(set) var windowChanges: [DropZonePanelMotion.WindowChange] = []
  /// Fading out: still on screen until the fade ends. A show meanwhile
  /// bumps the generation so the fade's end leaves the panel up.
  private var isHiding = false
  private(set) var isAppearing = false
  private var hideGeneration = 0

  init(
    preferences: PreferencesStore,
    look: DropZoneLookSource,
    corner: @escaping @MainActor () -> DropZoneCorner,
    frame: @escaping @MainActor (NSRect, CGSize) -> NSRect,
    content: @escaping @MainActor (DropZoneViewState) -> NSView,
    onPointerEnter: @escaping @MainActor () -> Void,
    onPointerExit: @escaping @MainActor () -> Void,
    onPointerActivity: @escaping @MainActor () -> Void,
    maxHeight: @escaping @MainActor (NSRect, Bool) -> CGFloat,
    extraPlacementEvents: [(@escaping @MainActor () -> Void) -> AnyCancellable] = []
  ) {
    self.preferences = preferences
    self.look = look
    self.corner = corner
    self.frame = frame
    self.content = content
    self.onPointerEnter = onPointerEnter
    self.onPointerExit = onPointerExit
    self.onPointerActivity = onPointerActivity
    self.maxHeight = maxHeight
    viewState.isPanelHidden = true
    lookCancellable = look.observe { [weak self] in
      self?.applyLook()
    }
    placementCancellables.append(
      preferences.observeDropZonePlacement { [weak self] in self?.replaceIfVisible() })
    for event in extraPlacementEvents {
      placementCancellables.append(event { [weak self] in self?.replaceIfVisible() })
    }
    // Undock, dock, resolution change: re-place whatever is on screen now.
    // The panel never survives this on a cached origin.
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.replaceIfVisible() }
    }
    // Reduce Motion stills the upload arc and the fresh glow.
    reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.viewState.reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      }
    }
    // WindowServer can leave a reused panel assigned to the Space it was last
    // ordered on. Pull a visible panel back when the active Space changes.
    activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.activeSpaceDidChange() }
    }
  }

  deinit {
    if let screenObserver {
      NotificationCenter.default.removeObserver(screenObserver)
    }
    if let reduceMotionObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver)
    }
    if let activeSpaceObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(activeSpaceObserver)
    }
    if let resizeStartObserver {
      NotificationCenter.default.removeObserver(resizeStartObserver)
    }
    if let resizeObserver {
      NotificationCenter.default.removeObserver(resizeObserver)
    }
  }

  private var activeSize: CGSize {
    isCompactMode ? look.draggingSize() : look.size()
  }

  private func computeCompactMode(
    wasAlreadyVisible: Bool, hasCards: Bool, isDragActive: Bool
  ) -> Bool {
    guard look.usesSeparateDraggingSize() else { return false }
    if !hasCards { return true }
    if isDragActive {
      return wasAlreadyVisible ? isCompactMode : true
    }
    return false
  }

  func refresh(visible: Bool, reviewing: Bool, hasCards: Bool, isDragActive: Bool) {
    lastVisible = visible
    lastHasCards = hasCards
    lastIsDragActive = isDragActive
    if visible {
      viewState.isPanelHidden = false
      let wasAlreadyVisible = (panel?.isVisible == true) && !isHiding
      isCompactMode = computeCompactMode(
        wasAlreadyVisible: wasAlreadyVisible, hasCards: hasCards, isDragActive: isDragActive)
      var panel = ensurePanel()
      let screen = targetScreen()
      let screenID = screen?.displayID
      let crossedScreens =
        preferences.dropZoneFollowsCursor && screenID != nil && screenID != placedScreenID
      if isHiding {
        // Shown again while fading out: back to full, where it is.
        hideGeneration += 1
        isHiding = false
        animateAlpha(of: panel, to: 1)
        logState("shown", of: panel)
      }
      // By the window itself, not by what changed here: a panel shown again
      // while it fades out is still on screen at its old size.
      let needsResize =
        panel.isVisible && !panel.inLiveResize
        && screen.map { panel.frame.size != frame($0.visibleFrame, activeSize).size } == true
      if !panel.isVisible || crossedScreens || needsResize {
        position(panel, on: screen, animated: needsResize && !crossedScreens)
        if !panel.isVisible {
          panel.collectionBehavior = DropZonePanel.defaultCollectionBehavior
          appear(panel, corner: corner())
          logState("shown", of: panel)
        }
      }
      // A visible panel can still be parked on the Space it was last ordered
      // on. Re-assert its Space behavior and bring it back; rebuild it only if
      // AppKit still refuses the reused window.
      var panelRebuilt = false
      if panel.isVisible, !panelIsOnActiveSpace(panel) {
        let previous = panel
        panel = recoverPanelOnActiveSpace(reviewing: reviewing) ?? panel
        panelRebuilt = panel !== previous
      }
      panel.allowsBecomingKey = reviewing
      if reviewing, !wasReviewing, !panelRebuilt { panel.makeKey() }
      wasReviewing = reviewing
    } else {
      if let panel, panel.isVisible, !isHiding {
        disappear(panel)
      } else if panel == nil || panel?.isVisible == false {
        viewState.isPanelHidden = true
        isCompactMode = false
      }
      panel?.allowsBecomingKey = false
      wasReviewing = false
      placedScreenID = nil
    }
  }

  /// Fades the panel in while it slides out of its corner into place;
  /// at once under Reduce Motion.
  private func appear(_ panel: DropZonePanel, corner: DropZoneCorner) {
    let reduces = viewState.reducesMotion
    guard !reduces else {
      panel.alphaValue = 1
      panel.orderFrontRegardless()
      windowChanges.append(.appeared(animated: false))
      return
    }
    let target = panel.frame.origin
    let offset = DropZonePanelMotion.appearOffset(corner: corner)
    panel.alphaValue = 0
    panel.setFrameOrigin(NSPoint(x: target.x + offset.dx, y: target.y + offset.dy))
    panel.orderFrontRegardless()
    isAppearing = true
    NSAnimationContext.runAnimationGroup { context in
      context.duration = DropZonePanelMotion.appearDuration
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      panel.animator().alphaValue = 1
      panel.animator().setFrameOrigin(target)
    } completionHandler: { [weak self] in
      MainActor.assumeIsolated { self?.isAppearing = false }
    }
    windowChanges.append(.appeared(animated: true))
  }

  /// Fades the panel out, then orders it out — unless it was asked back
  /// meanwhile; at once under Reduce Motion.
  private func disappear(_ panel: DropZonePanel) {
    guard !viewState.reducesMotion else {
      detachBesideWindow()
      panel.orderOut(nil)
      panel.alphaValue = 1
      viewState.isPanelHidden = true
      isCompactMode = false
      windowChanges.append(.disappeared(animated: false))
      return
    }
    isHiding = true
    hideGeneration += 1
    let generation = hideGeneration
    NSAnimationContext.runAnimationGroup { context in
      context.duration = DropZonePanelMotion.disappearDuration
      context.timingFunction = CAMediaTimingFunction(name: .easeIn)
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self, weak panel] in
      MainActor.assumeIsolated {
        guard let self, let panel, self.hideGeneration == generation else { return }
        self.isHiding = false
        self.detachBesideWindow()
        panel.orderOut(nil)
        panel.alphaValue = 1
        self.viewState.isPanelHidden = true
        self.isCompactMode = false
      }
    }
    windowChanges.append(.disappeared(animated: true))
  }

  private func animateAlpha(of panel: DropZonePanel, to alpha: CGFloat) {
    guard !viewState.reducesMotion else {
      panel.alphaValue = alpha
      return
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = DropZonePanelMotion.appearDuration
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      panel.animator().alphaValue = alpha
    }
  }

  /// The active Space changed: a visible panel WindowServer left behind on
  /// the old Space is pulled back, and rebuilt if AppKit still refuses it.
  private func activeSpaceDidChange() {
    if let panel { logState("active Space changed", of: panel) }
    guard lastVisible, let panel, panel.isVisible, !isHiding,
      !panelIsOnActiveSpace(panel)
    else { return }
    recoverPanelOnActiveSpace(reviewing: wasReviewing)
  }

  /// Re-asserts the shared-Space behavior, places the panel on the current
  /// Space's screen and orders it front. If AppKit still reports the reused
  /// window off the active Space, replaces it with a fresh `DropZonePanel`.
  @discardableResult
  private func recoverPanelOnActiveSpace(reviewing: Bool) -> DropZonePanel? {
    guard let panel, !panelIsOnActiveSpace(panel) else { return nil }
    logState("recovering", of: panel)
    panel.collectionBehavior = DropZonePanel.defaultCollectionBehavior
    position(panel, on: targetScreen())
    panel.orderFrontRegardless()
    if panelIsOnActiveSpace(panel) { return panel }
    return rebuildPanelOnActiveSpace(reviewing: reviewing)
  }

  private func rebuildPanelOnActiveSpace(reviewing: Bool) -> DropZonePanel {
    panelRebuildCount += 1
    if let panel { logState("rebuilding", of: panel) }
    tearDownPanel()
    let rebuilt = ensurePanel()
    rebuilt.collectionBehavior = DropZonePanel.defaultCollectionBehavior
    rebuilt.alphaValue = 1
    position(rebuilt, on: targetScreen())
    rebuilt.orderFrontRegardless()
    viewState.isPanelHidden = false
    rebuilt.allowsBecomingKey = reviewing
    if reviewing { rebuilt.makeKey() }
    logState("rebuilt", of: rebuilt)
    return rebuilt
  }

  /// One line per event, to follow the panel across Spaces in Console.
  private func logState(_ event: String, of panel: NSPanel) {
    let number = panel.windowNumber
    let isVisible = panel.isVisible
    let isOnActiveSpace = panel.isOnActiveSpace
    Self.log.notice(
      "\(event, privacy: .public): window \(number), visible \(isVisible), on active Space \(isOnActiveSpace)"
    )
  }

  /// Removes everything attached to the old panel before replacing it.
  private func tearDownPanel() {
    detachBesideWindow()
    besideWindow = nil
    besideCancellable = nil
    if let resizeStartObserver {
      NotificationCenter.default.removeObserver(resizeStartObserver)
      self.resizeStartObserver = nil
    }
    if let resizeObserver {
      NotificationCenter.default.removeObserver(resizeObserver)
      self.resizeObserver = nil
    }
    panel?.orderOut(nil)
    panel = nil
    isHiding = false
    hideGeneration += 1
    isAppearing = false
    placedScreenID = nil
  }

  /// Re-runs placement unconditionally for an already-visible panel — the
  /// reaction to a preference change (new corner) or a screen-parameters
  /// change (undock, resolution, Dock moved). Incremental "nudging" is
  /// deliberately absent: a panel stranded off-screen by a removed display
  /// is fixed by the same recomputation that honors a new corner.
  func replaceIfVisible() {
    placementCheckCount += 1
    guard let panel, panel.isVisible else { return }
    position(panel, on: targetScreen(followsCursor: preferences.dropZoneFollowsCursor))
  }

  private func ensurePanel() -> DropZonePanel {
    if let panel { return panel }
    let size = activeSize
    let hosting = content(viewState)
    let panel = DropZonePanel(
      contentView: PointerTrackingView(
        content: hosting, size: size,
        onEnter: onPointerEnter,
        onExit: onPointerExit, onActivity: onPointerActivity),
      size: size)
    self.panel = panel
    updateSizeLimits()
    // The other zone may have changed size since: limit again as a drag starts.
    resizeStartObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willStartLiveResizeNotification, object: panel, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.updateSizeLimits() }
    }
    // A live resize from an edge ends here.
    resizeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didEndLiveResizeNotification, object: panel, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.panelDidEndResize() }
    }
    applyLook(recomputeCompact: false)
    besideCancellable = viewState.hover.$beside
      .receive(on: DispatchQueue.main)
      .sink { [weak self] beside in
        MainActor.assumeIsolated {
          if beside != nil {
            self?.besideDetach?.cancel()
            self?.placeBeside()
          } else {
            self?.detachBesideWindowAfterFade()
          }
        }
      }
    return panel
  }

  /// The pointer left: the preview fades out in its window, which goes
  /// once it has. A preview that returns first cancels this.
  private func detachBesideWindowAfterFade() {
    besideDetach?.cancel()
    let fade = besideFade
    besideDetach = Task { @MainActor [weak self] in
      try? await Task.sleep(for: fade)
      guard !Task.isCancelled else { return }
      self?.detachBesideWindow()
    }
  }

  /// Unhooks the side preview from the panel and takes its window off
  /// screen. The window is kept for the next hover unless a rebuild discards it.
  private func detachBesideWindow() {
    besideDetach?.cancel()
    besideDetach = nil
    guard let window = besideWindow else { return }
    if let parent = window.parent {
      parent.removeChildWindow(window)
    }
    window.orderOut(nil)
  }

  /// Puts the preview's window against the panel's side that faces the
  /// screen's middle, as tall as the panel, and attaches it.
  private func placeBeside() {
    guard let panel, panel.isVisible, viewState.hover.beside != nil else { return }
    let window = besideWindow ?? makeBesideWindow()
    let visible = (panel.screen ?? targetScreen())?.visibleFrame ?? panel.frame
    let side: HorizontalEdge = panel.frame.midX > visible.midX ? .leading : .trailing
    if besidePlacement.side != side { besidePlacement.side = side }
    let size = DropZoneBesideView.size(panel: viewState.panelSize)
    let frame = NSRect(
      x: side == .leading ? panel.frame.minX - size.width : panel.frame.maxX,
      y: panel.frame.maxY + DesignMetrics.dropZone.besideMargin - size.height,
      width: size.width, height: size.height)
    if window.frame != frame { window.setFrame(frame, display: false) }
    window.appearance = panel.appearance
    if window.parent !== panel { panel.addChildWindow(window, ordered: .above) }
  }

  private func makeBesideWindow() -> NSPanel {
    let window = DropZoneBesidePanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
      defer: false)
    window.becomesKeyOnlyIfNeeded = true
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.hidesOnDeactivate = false
    window.level = .floating
    window.collectionBehavior = DropZonePanel.defaultCollectionBehavior
    let hosting = NSHostingView(
      rootView: DropZoneBesideRoot(
        hover: viewState.hover, state: viewState, placement: besidePlacement))
    hosting.sizingOptions = []
    window.contentView = hosting
    besideWindow = window
    return window
  }

  /// The size the user left the panel at, clamped, becomes this zone's
  /// active Settings size (Dragging & Empty size in compact mode, Results
  /// size otherwise); the panel then takes the clamped size and is placed
  /// at its corner again.
  private func panelDidEndResize() {
    guard let panel else { return }
    if isCompactMode {
      look.setDraggingSize(panel.contentLayoutRect.size)
    } else {
      look.setSize(panel.contentLayoutRect.size)
    }
    applyLook()
    replaceIfVisible()
  }

  /// Settings ▸ Drop Zone ▸ Look and Size: Light and Dark force the
  /// panel's appearance — the behind-window material and the SwiftUI
  /// palette both follow it — and Match System leaves it to the system.
  /// Only this panel's appearance is touched, never the app's.
  private func applyLook(recomputeCompact: Bool = true) {
    applyLookCount += 1
    viewState.layout = look.layout()
    viewState.transparency = look.transparency()
    panel?.appearance = look.appearance().nsAppearance
    if recomputeCompact {
      if lastVisible {
        let wasAlreadyVisible = (panel?.isVisible == true) && !isHiding
        isCompactMode = computeCompactMode(
          wasAlreadyVisible: wasAlreadyVisible, hasCards: lastHasCards,
          isDragActive: lastIsDragActive)
      } else if !look.usesSeparateDraggingSize() {
        isCompactMode = false
      }
    }
    updateSizeLimits()
    // Settings ▸ Size; a live resize in progress is left alone.
    let size = effectiveSize()
    if let panel, !panel.inLiveResize, panel.contentLayoutRect.size != size {
      panel.setContentSize(size)
    }
    if viewState.panelSize != size { viewState.panelSize = size }
  }

  /// The size Settings keeps, or less where two zones share one side of
  /// the screen the panel is on.
  private func effectiveSize() -> CGSize {
    let size = activeSize
    guard let visibleFrame = (panel?.screen ?? targetScreen())?.visibleFrame else {
      return size
    }
    return frame(visibleFrame, size).size
  }

  /// Stops a drag at the limit the release would snap to, so the panel
  /// never grows past it and back.
  func updateSizeLimits() {
    guard let panel else { return }
    let widthRange = isCompactMode ? DropZoneDraggingSize.widthRange : DropZoneSize.widthRange
    let heightRange = isCompactMode ? DropZoneDraggingSize.heightRange : DropZoneSize.heightRange
    panel.contentMinSize = CGSize(width: widthRange.lowerBound, height: heightRange.lowerBound)
    guard let visibleFrame = (panel.screen ?? targetScreen())?.visibleFrame else {
      panel.contentMaxSize = CGSize(width: widthRange.upperBound, height: heightRange.upperBound)
      return
    }
    let limit = max(
      heightRange.lowerBound,
      min(heightRange.upperBound, maxHeight(visibleFrame, isCompactMode)))
    panel.contentMaxSize = CGSize(width: widthRange.upperBound, height: limit)
  }

  private func position(_ panel: DropZonePanel, on screen: NSScreen?, animated: Bool = false) {
    guard let visibleFrame = screen?.visibleFrame else { return }
    updateSizeLimits()
    let target = frame(visibleFrame, activeSize)
    if !panel.inLiveResize {
      if viewState.panelSize != target.size { viewState.panelSize = target.size }
      if animated && !viewState.reducesMotion && panel.isVisible && !isAppearing {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = DropZonePanelMotion.appearDuration
          context.timingFunction = CAMediaTimingFunction(name: .easeOut)
          panel.animator().setFrame(target, display: true)
        }
      } else if isAppearing {
        if panel.contentLayoutRect.size != target.size {
          panel.setContentSize(target.size)
        }
        // Through the animator, so the slide still under way cannot carry
        // the panel back to where it was headed.
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          panel.animator().setFrameOrigin(target.origin)
        }
      } else if panel.frame != target {
        panel.setFrame(target, display: true)
      }
    }
    placedScreenID = screen?.displayID
    placementRecomputations += 1
  }

  /// "Follow cursor across screens" on: the display under the mouse (that is
  /// where a live drag is). Off: the main display.
  private func targetScreen(followsCursor: Bool? = nil) -> NSScreen? {
    if followsCursor ?? preferences.dropZoneFollowsCursor {
      let location = NSEvent.mouseLocation
      if let containing = NSScreen.screens.first(where: { NSMouseInRect(location, $0.frame, false) }) {
        return containing
      }
    }
    return NSScreen.main
  }
}

/// Hosts the zone and reports the pointer: entering and leaving, and every
/// interaction inside (moving, clicking, scrolling, dragging), which the
/// idle countdown counts from. `.activeAlways` because the panel never
/// becomes key. Its edges and corners, where the panel resizes, show the
/// matching resize cursor.
private final class PointerTrackingView: NSView {
  /// The strip along each edge, in points, where a drag resizes the panel.
  static let edgeThickness: CGFloat = 5

  private let onEnter: @MainActor () -> Void
  private let onExit: @MainActor () -> Void
  private let onActivity: @MainActor () -> Void
  private var eventMonitor: Any?

  init(
    content: NSView, size: CGSize, onEnter: @escaping @MainActor () -> Void,
    onExit: @escaping @MainActor () -> Void, onActivity: @escaping @MainActor () -> Void
  ) {
    self.onEnter = onEnter
    self.onExit = onExit
    self.onActivity = onActivity
    super.init(frame: NSRect(origin: .zero, size: size))
    // The lowest layer blends with what is behind the panel.
    if GlassSupport.panelUsesBehindWindowMaterial {
      let glass = GlassSupport.makeBehindWindowView(
        cornerRadius: DesignMetrics.dropZone.panelRadius)
      glass.frame = bounds
      glass.autoresizingMask = [.width, .height]
      addSubview(glass)
    }
    content.frame = bounds
    content.autoresizingMask = [.width, .height]
    addSubview(content)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
        owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  deinit {
    if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
  }

  override func mouseEntered(with event: NSEvent) { onEnter() }
  override func mouseExited(with event: NSEvent) { onExit() }
  override func mouseMoved(with event: NSEvent) { onActivity() }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    eventMonitor = nil
    guard window != nil else { return }
    // Clicks, scrolls and drags land in the content views; watch them here.
    eventMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]
    ) { [weak self] event in
      if let self, let window = self.window, event.window === window {
        MainActor.assumeIsolated { self.onActivity() }
      }
      return event
    }
  }

  // MARK: Resize cursors

  enum Edge: CaseIterable {
    case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight
  }

  /// Where each edge or corner strip lies, in this view's coordinates.
  static func strip(_ edge: Edge, in bounds: NSRect) -> NSRect {
    let t = edgeThickness
    switch edge {
    case .left: return NSRect(x: 0, y: t, width: t, height: bounds.height - 2 * t)
    case .right: return NSRect(x: bounds.maxX - t, y: t, width: t, height: bounds.height - 2 * t)
    case .bottom: return NSRect(x: t, y: 0, width: bounds.width - 2 * t, height: t)
    case .top: return NSRect(x: t, y: bounds.maxY - t, width: bounds.width - 2 * t, height: t)
    case .bottomLeft: return NSRect(x: 0, y: 0, width: t, height: t)
    case .bottomRight: return NSRect(x: bounds.maxX - t, y: 0, width: t, height: t)
    case .topLeft: return NSRect(x: 0, y: bounds.maxY - t, width: t, height: t)
    case .topRight: return NSRect(x: bounds.maxX - t, y: bounds.maxY - t, width: t, height: t)
    }
  }

  static func cursor(for edge: Edge) -> NSCursor {
    if #available(macOS 15.0, *) {
      let position: NSCursor.FrameResizePosition =
        switch edge {
        case .left: .left
        case .right: .right
        case .top: .top
        case .bottom: .bottom
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
      return .frameResize(position: position, directions: .all)
    }
    switch edge {
    case .left, .right: return .resizeLeftRight
    case .top, .bottom: return .resizeUpDown
    default: return .crosshair
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas where area.options.contains(.cursorUpdate) {
      removeTrackingArea(area)
    }
    for (index, edge) in Edge.allCases.enumerated() {
      addTrackingArea(
        NSTrackingArea(
          rect: Self.strip(edge, in: bounds),
          options: [.cursorUpdate, .activeAlways],
          owner: self, userInfo: ["edge": index]))
    }
  }

  override func cursorUpdate(with event: NSEvent) {
    guard let index = event.trackingArea?.userInfo?["edge"] as? Int,
      Edge.allCases.indices.contains(index)
    else {
      super.cursorUpdate(with: event)
      return
    }
    Self.cursor(for: Edge.allCases[index]).set()
  }
}

private extension NSScreen {
  var displayID: CGDirectDisplayID? {
    deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
  }
}

/// The side preview's child window. It only draws, so it must never become
/// key or main — a plain `NSPanel` logs a `makeKeyWindow` warning when its
/// parent is ordered front.
private final class DropZoneBesidePanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Which side of its panel the side preview stands on.
@MainActor
final class DropZoneBesidePlacement: ObservableObject {
  @Published var side: HorizontalEdge = .leading
}

/// The side preview's window content.
struct DropZoneBesideRoot: View {
  let hover: DropZoneHoverPreview
  @ObservedObject var state: DropZoneViewState
  @ObservedObject var placement: DropZoneBesidePlacement

  var body: some View {
    DropZoneBesideView(hover: hover, side: placement.side, panelSize: state.panelSize)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}
