import SwiftUI

/// Root view for the gallery window: shows opening progress or the open
/// failure, and otherwise the gallery, driven by the shared app model so the
/// drop zone uploads land in the same catalog and cache.
public struct GalleryRootView: View {
  @ObservedObject public var app: PinaxAppModel
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  public init(app: PinaxAppModel) {
    self.app = app
  }

  public var body: some View {
    // Only while the window is open: the scene keeps its closed window,
    // and the grid's cells and thumbnails with it. First-run setup keeps
    // its place through a close.
    ClosedWindowContent(keepsMounted: app.gallery?.isSettingUp == true) {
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
      app.openSettingsWindow = { [openSettings] in openSettings() }
      await app.startAndAsk()
    }
  }
}

/// What the window shows in place of a library that is not open.
struct LibraryNotOpenView: View {
  private typealias Metrics = DesignMetrics.setup

  @ObservedObject var app: PinaxAppModel

  var body: some View {
    if case let .failed(failure) = app.openState {
      let kind = EmptyStateKind.libraryNotOpen(
        title: failure.title, message: failure.message(app.libraryName))
      let text = EmptyStates.text(for: kind)
      ContentUnavailableView {
        Label(text.title, systemImage: EmptyStates.symbol(for: kind))
      } description: {
        Text(text.description ?? "")
          .frame(maxWidth: Metrics.notOpenTextMaxWidth)
      } actions: {
        VStack(spacing: Metrics.startButtonSpacing) {
          ForEach(app.libraryNotOpenActions, id: \.self) { button($0) }
        }
        .frame(width: Metrics.startButtonWidth)
      }
    } else {
      // Also while an alert asks about the library.
      ProgressView("Opening library…")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @ViewBuilder
  private func button(_ action: LibraryNotOpenAction) -> some View {
    let button = Button {
      Task { await app.performLibraryNotOpen(action) }
    } label: {
      Text(action.title).frame(maxWidth: .infinity)
    }
    if action == .tryAgain {
      button.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
    } else {
      button
    }
  }
}
