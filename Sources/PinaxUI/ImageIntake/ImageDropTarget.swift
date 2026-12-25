import AppKit
import SwiftUI

extension View {
  /// Takes files from the Finder and images from other apps dropped
  /// anywhere on this view. `onDrop` gets the keys down as the drop lands.
  func imageDropTarget(
    accepts: @escaping @MainActor () -> Bool = { true },
    acceptsFiles: @escaping @MainActor ([URL]) -> Bool = { !$0.isEmpty },
    onDrop: @escaping @MainActor (ImageDrop, NSEvent.ModifierFlags) -> Void,
    isTargeted: @escaping @MainActor (Bool) -> Void
  ) -> some View {
    background {
      ImageDropTarget(
        accepts: accepts, acceptsFiles: acceptsFiles, onDrop: onDrop, isTargeted: isTargeted)
        .accessibilityHidden(true)
    }
  }
}

/// AppKit's dragging destination, since SwiftUI's drop modifiers do not
/// hand out file promises. It sits behind the content: a drag passes every
/// view that takes no drops.
private struct ImageDropTarget: NSViewRepresentable {
  let accepts: @MainActor () -> Bool
  let acceptsFiles: @MainActor ([URL]) -> Bool
  let onDrop: @MainActor (ImageDrop, NSEvent.ModifierFlags) -> Void
  let isTargeted: @MainActor (Bool) -> Void

  func makeNSView(context: Context) -> ImageDropTargetView {
    let view = ImageDropTargetView(frame: .zero)
    updateNSView(view, context: context)
    return view
  }

  func updateNSView(_ view: ImageDropTargetView, context: Context) {
    view.accepts = accepts
    view.acceptsFiles = acceptsFiles
    view.onDrop = onDrop
    view.onTargeted = isTargeted
  }
}

final class ImageDropTargetView: NSView {
  var accepts: @MainActor () -> Bool = { true }
  var acceptsFiles: @MainActor ([URL]) -> Bool = { !$0.isEmpty }
  var onDrop: @MainActor (ImageDrop, NSEvent.ModifierFlags) -> Void = { _, _ in }
  var onTargeted: @MainActor (Bool) -> Void = { _ in }
  /// Reads a drop; a test hands in its own promises and folder.
  var read: @MainActor (NSPasteboard) -> ImageDrop? = { ImageDropReader.read($0) }
  private var isTargeted = false {
    didSet { if isTargeted != oldValue { onTargeted(isTargeted) } }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    registerForDraggedTypes(ImageDropReader.draggedTypes)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Clicks go to the content in front.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    isTargeted = accepts() && ImageDropReader.canRead(
      sender.draggingPasteboard, acceptsFiles: acceptsFiles)
    return operation(for: sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    operation(for: sender)
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) { isTargeted = false }

  override func draggingEnded(_ sender: any NSDraggingInfo) { isTargeted = false }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    isTargeted = false
    guard accepts(), let drop = read(sender.draggingPasteboard) else { return false }
    if case .files(let urls) = drop, !acceptsFiles(urls) { return false }
    onDrop(drop, NSEvent.modifierFlags)
    return true
  }

  /// A copy; with ⌘ or ⌃ down, which leave only their own operations,
  /// whichever of those the source allows. Never a move.
  private func operation(for sender: any NSDraggingInfo) -> NSDragOperation {
    guard isTargeted else { return [] }
    let allowed = sender.draggingSourceOperationMask
    return [.copy, .generic, .link, .private].first { allowed.contains($0) } ?? []
  }
}
