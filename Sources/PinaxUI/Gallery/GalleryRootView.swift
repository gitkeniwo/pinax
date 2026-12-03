import SwiftUI

/// Root view for the gallery window: shows opening progress or the open
/// failure, and otherwise the gallery, driven by the shared app model so the
/// drop zone uploads land in the same catalog and cache.
public struct GalleryRootView: View {
  @ObservedObject public var app: PinaxAppModel
  @Environment(\.openWindow) private var openWindow

  public init(app: PinaxAppModel) {
    self.app = app
  }

  public var body: some View {
    Group {
      if let gallery = app.gallery {
        GalleryView(model: gallery)
          .usageEmptyScanConfirmation(app.usageSync, presenter: .gallery)
          .commandApprovalSheet(app.usageSync, presenter: .gallery)
          .catalogRestoreSheets(app, presenter: .gallery)
      } else {
        LibraryNotOpenView(app: app)
      }
    }
    // No minimum width here: SwiftUI's minimum follows the visible columns
    // and the window's floor is an AppKit constraint, both set by
    // GalleryView (GalleryWidthBudget explains why a fixed one jumps).
    .frame(minHeight: 560)
    .task {
      // The drop zone's panel is outside every scene and cannot open one.
      app.openGalleryWindow = { [openWindow] in openWindow(id: "gallery") }
      await app.start()
    }
  }
}

/// What the window shows in place of a library that is not open.
private struct LibraryNotOpenView: View {
  @ObservedObject var app: PinaxAppModel

  var body: some View {
    switch app.openState {
    case .opening, .open:
      ProgressView("Opening library…")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    case let .confirming(confirmation):
      ContentUnavailableView(
        .libraryNotOpen(
          title: confirmation.title(app.libraryName), message: confirmation.message)
      ) {
        Button(confirmation.acceptTitle) { Task { await app.confirmOpening() } }
        Button("Cancel") { app.declineOpening() }
      }
    case let .failed(failure):
      ContentUnavailableView(
        .libraryNotOpen(title: failure.title, message: failure.message(app.libraryName))
      ) {
        Button("Try Again") { Task { await app.retryOpening() } }
        if failure != .previousStillClosing, failure != .problem(.missing) {
          Button("Show in Finder") { app.revealCatalogInFinder() }
        }
      }
    }
  }
}
