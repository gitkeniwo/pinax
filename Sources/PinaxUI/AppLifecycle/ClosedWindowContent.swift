import AppKit
import SwiftUI

/// Builds `content` only while its window is open.
///
/// SwiftUI keeps the window of a `Window` or `Settings` scene after the user
/// closes it: the window is ordered out, not released, and its whole view
/// graph stays alive with it (the grid's cells and their decoded
/// thumbnails, the open Settings page's previews). This swaps the content
/// for an empty view when the window closes and builds it again when the
/// window comes back. Whatever outlives a close (selection, the open page,
/// the window's frame) lives in the models and the window, not in the
/// content's own view state.
struct ClosedWindowContent<Content: View>: View {
  /// Keeps the content built through a close, e.g. while a flow inside it
  /// would lose its place.
  var keepsMounted = false
  /// The content's value, cheap to make: it is shown, and its graph
  /// built, only while the window is open.
  let content: Content

  @State private var isWindowOpen = true

  init(keepsMounted: Bool = false, @ViewBuilder content: () -> Content) {
    self.keepsMounted = keepsMounted
    self.content = content()
  }

  var body: some View {
    Group {
      if isWindowOpen || keepsMounted {
        content
      } else {
        Color.clear
      }
    }
    .background(WindowOpenProbe(isOpen: $isWindowOpen))
  }
}

/// Reports whether the window it sits in is open: closed on
/// `willClose`, open again once the window becomes key or main or is on
/// screen.
private struct WindowOpenProbe: NSViewRepresentable {
  @Binding var isOpen: Bool

  func makeNSView(context: Context) -> ProbeView {
    let view = ProbeView()
    view.onChange = { open in
      guard isOpen != open else { return }
      isOpen = open
    }
    return view
  }

  func updateNSView(_ nsView: ProbeView, context: Context) {
    nsView.onChange = { open in
      guard isOpen != open else { return }
      isOpen = open
    }
  }

  static func dismantleNSView(_ nsView: ProbeView, coordinator: ()) {
    nsView.stopObserving()
  }

  final class ProbeView: NSView {
    var onChange: (Bool) -> Void = { _ in }
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stopObserving()
      guard let window else { return }
      let center = NotificationCenter.default
      observers.append(
        center.addObserver(
          forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.onChange(false) }
        })
      for name in [
        NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
        NSWindow.didChangeOcclusionStateNotification,
      ] {
        observers.append(
          center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
              guard let window = note.object as? NSWindow, window.isVisible else { return }
              self?.onChange(true)
            }
          })
      }
    }

    func stopObserving() {
      observers.forEach(NotificationCenter.default.removeObserver)
      observers.removeAll()
    }
  }
}
