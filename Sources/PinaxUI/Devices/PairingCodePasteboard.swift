import AppKit
import Combine
import Foundation

/// Copies a pairing code to the pasteboard marked concealed, clears it after a
/// minute if nothing else was copied meanwhile, and clears it on quit.
@MainActor
final class PairingCodePasteboard: ObservableObject {
  nonisolated static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
  nonisolated static let clearDelay = Duration.seconds(60)
  nonisolated static let copiedFeedbackDelay = Duration.milliseconds(1600)

  @Published private(set) var showsCopied = false
  @Published private(set) var armedText: String?

  private let pasteboard: NSPasteboard
  private let notificationCenter: NotificationCenter
  private let sleep: @Sendable (Duration) async throws -> Void
  private var copiedChangeCount: Int?
  private var clearTask: Task<Void, Never>?
  private var feedbackTask: Task<Void, Never>?
  private var terminateObserver: (any NSObjectProtocol)?

  init(
    pasteboard: NSPasteboard = .general,
    notificationCenter: NotificationCenter = .default,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.pasteboard = pasteboard
    self.notificationCenter = notificationCenter
    self.sleep = sleep
    terminateObserver = notificationCenter.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: nil
    ) { [weak self] _ in
      if Thread.isMainThread {
        MainActor.assumeIsolated { self?.clearIfUnchanged() }
      } else {
        DispatchQueue.main.sync {
          MainActor.assumeIsolated { self?.clearIfUnchanged() }
        }
      }
    }
  }

  deinit {
    clearTask?.cancel()
    feedbackTask?.cancel()
    if let terminateObserver { notificationCenter.removeObserver(terminateObserver) }
  }

  func isArmed(for text: String) -> Bool {
    armedText == text
  }

  func copy(_ text: String) {
    let item = NSPasteboardItem()
    item.setString(text, forType: .string)
    item.setData(Data(), forType: Self.concealedType)
    pasteboard.clearContents()
    pasteboard.writeObjects([item])
    copiedChangeCount = pasteboard.changeCount
    armedText = text
    showsCopied = true

    feedbackTask?.cancel()
    feedbackTask = Task { [weak self, sleep] in
      guard (try? await sleep(Self.copiedFeedbackDelay)) != nil, !Task.isCancelled else { return }
      self?.showsCopied = false
    }

    clearTask?.cancel()
    clearTask = Task { [weak self, sleep] in
      guard (try? await sleep(Self.clearDelay)) != nil, !Task.isCancelled else { return }
      self?.clearIfUnchanged()
    }
  }

  func clearIfUnchanged() {
    clearTask?.cancel()
    clearTask = nil
    guard let count = copiedChangeCount else {
      armedText = nil
      return
    }
    copiedChangeCount = nil
    armedText = nil
    if pasteboard.changeCount == count {
      pasteboard.clearContents()
    }
  }
}
