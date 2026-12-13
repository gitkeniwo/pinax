import AppKit
import Foundation
@testable import PinaxUI
import SwiftUI
import Testing

/// A scene's window outlives its close; its content must not. Hosted in a
/// real window that is closed (not released, as SwiftUI does) and shown
/// again.
@MainActor
@Suite(.serialized) struct ClosedWindowContentTests {
  @MainActor
  final class Lifecycle {
    var appeared = 0
    var disappeared = 0
  }

  nonisolated private func pumpRunLoop(until date: Date) {
    RunLoop.main.run(until: date)
  }

  private func spin(_ seconds: TimeInterval) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.05))
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  private func host(keepsMounted: Bool = false, _ lifecycle: Lifecycle) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: ClosedWindowContent(keepsMounted: keepsMounted) {
        Text("Content")
          .onAppear { lifecycle.appeared += 1 }
          .onDisappear { lifecycle.disappeared += 1 }
      })
    window.orderFront(nil)
    return window
  }

  @Test("Closing the window tears its content down; showing it again builds it anew")
  func closeUnmountsAndReopenRemounts() async {
    let lifecycle = Lifecycle()
    let window = host(lifecycle)
    await spin(0.3)
    #expect(lifecycle.appeared == 1)

    window.close()
    await spin(0.3)
    #expect(lifecycle.disappeared == 1)

    window.makeKeyAndOrderFront(nil)
    await spin(0.3)
    #expect(lifecycle.appeared == 2)
    #expect(lifecycle.disappeared == 1)
    window.close()
  }

  @Test("Content asked to stay is kept through a close")
  func keepsMountedSurvivesClose() async {
    let lifecycle = Lifecycle()
    let window = host(keepsMounted: true, lifecycle)
    await spin(0.3)
    window.close()
    await spin(0.3)
    #expect(lifecycle.appeared == 1)
    #expect(lifecycle.disappeared == 0)
  }
}
