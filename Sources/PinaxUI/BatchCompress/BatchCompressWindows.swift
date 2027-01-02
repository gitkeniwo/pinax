import AppKit
import CatalogCore
import SwiftUI

/// Opens Compress Images windows: empty from the menu bar (⇧⌘K), or with
/// files from elsewhere in the app. Each window is one batch.
@MainActor
public final class BatchCompressWindows: NSObject, NSWindowDelegate {
  /// The settings a new batch starts from and Reset goes back to.
  public var defaults: () -> LocalCompressSettings = { .default }
  /// Where images from other apps are saved.
  public var receivedFolder: () -> URL = { OriginalDownloader.defaultFolder }
  /// Whether photos from Photos are added there, and how.
  public var addsToPhotos: () -> Bool = { false }
  public var photoLibrary: any PhotoAdding = NoPhotoLibrary()
  /// Where each run is recorded.
  public var activity: () -> LocalCompressActivity? = { nil }
  /// After a run: the activity panel rereads its runs.
  public var onActivity: () -> Void = {}
  /// The toolbar's history button, with the window's backup runs.
  public var showHistory: (([String]) -> Void)?
  /// Makes each batch's engine; tests point it at a temporary backup root.
  public var makeCompressor: () -> LocalCompressor = { LocalCompressor() }

  private var windows: [(window: NSWindow, model: BatchCompressModel)] = []

  public override init() {}

  /// The open batches, frontmost first.
  public var models: [BatchCompressModel] { windows.map(\.model) }

  /// Compress Images…: brings a window still preparing to the front, or
  /// opens an empty one.
  @discardableResult
  public func show() -> BatchCompressModel {
    if let entry = windows.first(where: { $0.model.phase == .preparing }) {
      bringToFront(entry.window)
      return entry.model
    }
    return makeWindow()
  }

  /// Opens a window with `urls` (files or folders, searched recursively)
  /// in its list: an empty window takes them, otherwise a new one opens,
  /// so the window holds just these files. With `start`, compressing
  /// begins once they are listed.
  @discardableResult
  public func open(urls: [URL], start: Bool = false) -> BatchCompressModel {
    open(images: urls.map { DroppedImage(url: $0) }, start: start)
  }

  /// The same for images that know where they came from.
  @discardableResult
  public func open(images: [DroppedImage], start: Bool = false) -> BatchCompressModel {
    let model =
      windows.first(where: {
        $0.model.phase == .preparing && $0.model.rows.isEmpty && !$0.model.isAdding
      })
      .map { entry -> BatchCompressModel in
        bringToFront(entry.window)
        return entry.model
      } ?? makeWindow()
    Task {
      await model.add(images)
      if start { model.start() }
    }
    return model
  }

  /// The window showing `model`, brought to the front; false once that
  /// window has closed.
  @discardableResult
  public func reveal(_ model: BatchCompressModel) -> Bool {
    guard let entry = windows.first(where: { $0.model === model }) else { return false }
    bringToFront(entry.window)
    return true
  }

  /// Opens a new window on a batch whose window was closed, as it was.
  public func reopen(_ model: BatchCompressModel) {
    if !reveal(model) { showWindow(model) }
  }

  private func makeWindow() -> BatchCompressModel {
    let model = BatchCompressModel(
      compressor: makeCompressor(), defaults: defaults, activity: activity)
    model.receivedFolder = receivedFolder
    model.addsToPhotos = addsToPhotos
    model.photoLibrary = photoLibrary
    model.onActivity = { [weak self] in self?.onActivity() }
    model.showHistory = { [weak self] runIDs in self?.showHistory?(runIDs) }
    showWindow(model)
    return model
  }

  private func showWindow(_ model: BatchCompressModel) {
    let window = NSWindow(
      contentRect: NSRect(
        x: 0, y: 0, width: BatchCompressMetrics.width, height: BatchCompressMetrics.height),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.title = "Compress Images"
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(
      width: BatchCompressMetrics.minWidth, height: BatchCompressMetrics.minHeight)
    window.toolbarStyle = .unified
    // SwiftUI draws the toolbar (Grid | Table, zoom, the inspector toggle)
    // and the title with its `84 images · 96,2 MB` subtitle.
    let controller = NSHostingController(rootView: BatchCompressView(model: model))
    controller.sizingOptions = []
    controller.sceneBridgingOptions = [.title, .toolbars]
    window.contentViewController = controller
    window.setContentSize(
      NSSize(width: BatchCompressMetrics.width, height: BatchCompressMetrics.height))
    window.delegate = self
    model.closeWindow = { [weak window] in window?.performClose(nil) }
    if let last = windows.last?.window {
      window.setFrameTopLeftPoint(
        window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
    } else {
      window.center()
    }
    windows.insert((window, model), at: 0)
    bringToFront(window)
  }

  private func bringToFront(_ window: NSWindow) {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }

  public func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow,
      let index = windows.firstIndex(where: { $0.window === window })
    else { return }
    windows[index].model.close()
    windows.remove(at: index)
    window.delegate = nil
  }

  public func windowDidBecomeKey(_ notification: Notification) {
    guard let window = notification.object as? NSWindow,
      let index = windows.firstIndex(where: { $0.window === window }), index > 0
    else { return }
    windows.insert(windows.remove(at: index), at: 0)
  }
}
