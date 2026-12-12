import AppKit
import CatalogCore
import SwiftUI

/// The one Compress History window: every way in brings it to the front,
/// or opens it, and may open a run in it.
@MainActor
public final class CompressHistoryWindow: NSObject, NSWindowDelegate {
  /// Makes the model when the window opens; nil until the library has.
  public var makeModel: (() -> CompressHistoryModel)?
  private var window: NSWindow?
  public private(set) var model: CompressHistoryModel?

  public override init() {}

  public var isAvailable: Bool { makeModel != nil }

  /// Opens the window, or brings it to the front and rereads the runs;
  /// with `backupRuns`, the row holding them opens and scrolls into view.
  public func show(revealing backupRuns: [String] = []) {
    if let window, let model {
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
      Task {
        await model.load()
        model.reveal(backupRuns: backupRuns)
      }
      return
    }
    guard let model = makeModel?() else { return }
    self.model = model
    model.reveal(backupRuns: backupRuns)
    let window = NSWindow(
      contentRect: NSRect(
        x: 0, y: 0, width: CompressHistoryMetrics.width, height: CompressHistoryMetrics.height),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.title = "Compress History"
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(
      width: CompressHistoryMetrics.minWidth, height: CompressHistoryMetrics.minHeight)
    window.toolbarStyle = .unified
    window.setFrameAutosaveName("CompressHistory")
    let controller = NSHostingController(rootView: CompressHistoryView(model: model))
    controller.sizingOptions = []
    controller.sceneBridgingOptions = [.title, .toolbars]
    window.contentViewController = controller
    if !window.setFrameUsingName("CompressHistory") {
      window.setContentSize(
        NSSize(width: CompressHistoryMetrics.width, height: CompressHistoryMetrics.height))
      window.center()
    }
    // Setting the content controller and restoring a saved frame can both
    // undo the minimum, so it is applied last.
    window.contentMinSize = NSSize(
      width: CompressHistoryMetrics.minWidth, height: CompressHistoryMetrics.minHeight)
    var content = window.contentRect(forFrameRect: window.frame)
    if content.width < CompressHistoryMetrics.minWidth
      || content.height < CompressHistoryMetrics.minHeight
    {
      content.size.width = max(content.width, CompressHistoryMetrics.minWidth)
      content.size.height = max(content.height, CompressHistoryMetrics.minHeight)
      window.setContentSize(content.size)
    }
    window.delegate = self
    self.window = window
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }

  public func windowWillClose(_ notification: Notification) {
    window?.delegate = nil
    window = nil
    model = nil
  }
}
