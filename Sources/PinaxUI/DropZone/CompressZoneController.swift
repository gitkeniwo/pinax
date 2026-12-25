import AppKit
import Combine
import SwiftUI

/// Owns the compress zone's panel: the same floating, non-activating panel
/// as the upload zone, its own model, the drags of the one `DragHub` both
/// share. The key that gates drags and following the pointer are the
/// upload zone's settings; the corner, size, layout and appearance are its
/// own.
@MainActor
public final class CompressZoneController {
  public let model: CompressZoneModel
  private let preferences: PreferencesStore
  private let hub: DragHub
  private let host: DropZonePanelHost
  private var cancellables: [AnyCancellable] = []

  public init(model: CompressZoneModel, preferences: PreferencesStore, hub: DragHub) {
    self.model = model
    self.preferences = preferences
    self.hub = hub
    let compress = preferences.localCompress
    self.host = DropZonePanelHost(
      preferences: preferences,
      look: .compress(compress),
      corner: { compress.corner },
      frame: { visibleFrame, activeSize in
        if preferences.isDropZoneEnabled {
          let otherSize = CGSize(
            width: preferences.dropZoneSize.width,
            height: preferences.dropZoneUsesSeparateDraggingSize
              ? max(preferences.dropZoneSize.height, preferences.dropZoneDraggingSize.height)
              : preferences.dropZoneSize.height)
          return DropZoneStacking.frames(
            upload: preferences.dropZoneCorner, compress: compress.corner,
            uploadSize: otherSize, compressSize: activeSize,
            visibleFrame: visibleFrame
          ).compress
            ?? .zero
        } else {
          return DropZoneStacking.frames(
            upload: compress.corner, compress: nil, size: activeSize,
            visibleFrame: visibleFrame
          ).upload
        }
      },
      content: { state in
        let hosting = NSHostingView(rootView: CompressZoneView(model: model, state: state))
        hosting.sizingOptions = []
        return hosting
      },
      onPointerEnter: { [weak model] in model?.pointerDidEnter() },
      onPointerExit: { [weak model] in model?.pointerDidExit() },
      onPointerActivity: { [weak model] in model?.pointerDidInteract() },
      maxHeight: { visibleFrame, isCompact in
        let otherHeight = preferences.dropZoneUsesSeparateDraggingSize
          ? max(preferences.dropZoneSize.height, preferences.dropZoneDraggingSize.height)
          : preferences.dropZoneSize.height
        return DropZoneStacking.maxHeight(
          ownCorner: compress.corner,
          otherCorner: preferences.isDropZoneEnabled ? preferences.dropZoneCorner : nil,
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
    cancellables.append(
      model.objectWillChange
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() })
  }

  public func setEnabled(_ enabled: Bool) {
    hub.setActive(enabled, for: self)
    if !enabled {
      model.disable()
      refresh()
    }
  }

  /// The upload zone was turned on or off: one side may now be shared, or
  /// no longer.
  public func uploadZoneDidToggle() {
    host.replaceIfVisible()
  }

  /// The panel's frame, nil while it has never been shown; for tests.
  public var panelFrame: NSRect? { host.panel?.frame }
  var panelWindow: NSPanel? { host.panel }
  var isCompactMode: Bool { host.isCompactMode }
  var viewState: DropZoneViewState { host.viewState }
  var placementRecomputations: Int { host.placementRecomputations }

  private func refresh() {
    host.refresh(
      visible: model.isWindowVisible, reviewing: false,
      hasCards: !model.cards.isEmpty || model.batch != nil, isDragActive: model.isDragActive)
  }
}
