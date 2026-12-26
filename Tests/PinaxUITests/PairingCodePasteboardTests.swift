import AppKit
import Foundation
@testable import PinaxUI
import Testing

@MainActor
@Suite struct PairingCodePasteboardTests {
  @Test("Copy writes string and ConcealedType, shows Copied briefly, and clears after delay when unchanged")
  func copyAndAutoClear() async throws {
    let systemPasteboard = NSPasteboard.withUniqueName()
    defer { systemPasteboard.releaseGlobally() }
    let notifications = NotificationCenter()

    let (feedbackStream, fireFeedback) = AsyncStream<Void>.makeStream()
    let (clearStream, fireClear) = AsyncStream<Void>.makeStream()
    let pasteboard = PairingCodePasteboard(
      pasteboard: systemPasteboard, notificationCenter: notifications
    ) { delay in
      if delay == PairingCodePasteboard.copiedFeedbackDelay {
        for await _ in feedbackStream { return }
      } else {
        for await _ in clearStream { return }
      }
    }

    let code = "pinax-pair:1:secret"
    pasteboard.copy(code)

    #expect(systemPasteboard.string(forType: .string) == code)
    #expect(systemPasteboard.data(forType: PairingCodePasteboard.concealedType) != nil)
    #expect(pasteboard.showsCopied)
    #expect(pasteboard.isArmed(for: code))

    fireFeedback.yield()
    for _ in 0..<200 where pasteboard.showsCopied { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!pasteboard.showsCopied)
    #expect(pasteboard.isArmed(for: code))

    fireClear.yield()
    for _ in 0..<200 where pasteboard.isArmed(for: code) {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(!pasteboard.isArmed(for: code))
    #expect(systemPasteboard.string(forType: .string) == nil)
  }

  @Test("Auto-clear leaves newer clipboard contents untouched")
  func doesNotClearIfOverwritten() async throws {
    let systemPasteboard = NSPasteboard.withUniqueName()
    defer { systemPasteboard.releaseGlobally() }
    let notifications = NotificationCenter()

    let (clearStream, fireClear) = AsyncStream<Void>.makeStream()
    let pasteboard = PairingCodePasteboard(
      pasteboard: systemPasteboard, notificationCenter: notifications
    ) { delay in
      if delay == PairingCodePasteboard.clearDelay {
        for await _ in clearStream { return }
      }
    }

    let code = "pinax-pair:1:secret"
    pasteboard.copy(code)
    #expect(pasteboard.isArmed(for: code))

    systemPasteboard.clearContents()
    systemPasteboard.setString("something else", forType: .string)

    fireClear.yield()
    for _ in 0..<200 where pasteboard.isArmed(for: code) {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(systemPasteboard.string(forType: .string) == "something else")
  }

  @Test("App termination clears the clipboard only when changeCount still matches")
  func clearsOnTerminate() {
    let systemPasteboard = NSPasteboard.withUniqueName()
    defer { systemPasteboard.releaseGlobally() }
    let notifications = NotificationCenter()

    let pasteboard = PairingCodePasteboard(
      pasteboard: systemPasteboard, notificationCenter: notifications
    ) { _ in try await Task.sleep(for: .seconds(600)) }

    let code = "pinax-pair:1:secret"
    pasteboard.copy(code)
    notifications.post(name: NSApplication.willTerminateNotification, object: nil)
    #expect(systemPasteboard.string(forType: .string) == nil)
    #expect(!pasteboard.isArmed(for: code))

    pasteboard.copy(code)
    systemPasteboard.clearContents()
    systemPasteboard.setString("user copied", forType: .string)
    notifications.post(name: NSApplication.willTerminateNotification, object: nil)
    #expect(systemPasteboard.string(forType: .string) == "user copied")
  }
}
