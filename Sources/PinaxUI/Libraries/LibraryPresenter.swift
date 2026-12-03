import AppKit
import UniformTypeIdentifiers

/// A question or a refusal about libraries, as the alert shows it.
public struct LibraryAlert: Hashable, Sendable {
  public let title: String
  public let message: String
  /// The button that goes on; without one there is only OK.
  public let accept: String?
  /// Return cancels, so that going on takes a click.
  public let cancelIsDefault: Bool

  init(title: String, message: String, accept: String? = nil, cancelIsDefault: Bool = false) {
    self.title = title
    self.message = message
    self.accept = accept
    self.cancelIsDefault = cancelIsDefault
  }

  /// The first is the default one.
  public var buttons: [String] {
    guard let accept else { return ["OK"] }
    return cancelIsDefault ? ["Cancel", accept] : [accept, "Cancel"]
  }

  init(_ confirmation: LibraryConfirmation, name: String) {
    var isLocation = false
    if case .location = confirmation { isLocation = true }
    self.init(
      title: confirmation.title(name), message: confirmation.message,
      accept: confirmation.acceptTitle, cancelIsDefault: isLocation)
  }

  init(_ problem: LibraryProblem, name: String) {
    self.init(
      title: problem.title(name), message: problem.message,
      accept: problem == .missing ? "Locate…" : nil)
  }

  init(_ refusal: LibrarySwitchRefusal, name: String) {
    if case let .problem(problem) = refusal {
      self.init(problem, name: name)
    } else {
      self.init(title: refusal.title(name), message: refusal.message)
    }
  }

  init(_ refusal: LibraryCreationRefusal, name: String) {
    var isFinal = false
    if case .failed = refusal { isFinal = true }
    self.init(
      title: refusal.title(name), message: refusal.message,
      accept: isFinal ? nil : "Choose Another…")
  }

  static func rename(_ name: String) -> LibraryAlert {
    LibraryAlert(
      title: "Rename “\(name)”", message: "Only the name in Pinax changes.", accept: "Rename")
  }

  static func remove(_ name: String) -> LibraryAlert {
    LibraryAlert(
      title: "Remove “\(name)” from the list?", message: "Its files stay where they are.",
      accept: "Remove")
  }

  static func useMoved(_ name: String, place: String) -> LibraryAlert {
    LibraryAlert(
      title: "Use “\(name)” in \(place)?", message: "It was moved there.", accept: "Use")
  }
}

/// The alerts and panels about libraries. They belong to the app, not to a
/// window, so the menu works without one. Tests pass their own answers.
@MainActor
public protocol LibraryPresenting: AnyObject {
  /// Whether the user chose to go on.
  func ask(_ alert: LibraryAlert) async -> Bool
  /// nil when cancelled.
  func askName(_ alert: LibraryAlert, current: String) async -> String?
  /// The folder to create; it may exist already.
  func chooseNewLibrary(name: String, in folder: URL) async -> URL?
  /// A library's folder or its database.
  func chooseLibrary(title: String, prompt: String) async -> URL?
  func reveal(_ url: URL)
  /// Before the main window is brought forward.
  func activateApp()
}

public final class LibraryPresenter: LibraryPresenting {
  nonisolated public init() {}

  public func ask(_ alert: LibraryAlert) async -> Bool {
    await modally { Self.run(Self.make(alert), alert) }
  }

  public func askName(_ alert: LibraryAlert, current: String) async -> String? {
    await modally {
      let panel = Self.make(alert)
      let field = NSTextField(string: current)
      field.frame.size = NSSize(width: 230, height: field.intrinsicContentSize.height)
      field.setAccessibilityLabel("Name")
      let watcher = NameWatcher(button: panel.buttons[0])
      field.delegate = watcher
      panel.accessoryView = field
      panel.window.initialFirstResponder = field
      return withExtendedLifetime(watcher) {
        Self.run(panel, alert) ? field.stringValue : nil
      }
    }
  }

  public func chooseNewLibrary(name: String, in folder: URL) async -> URL? {
    await modally {
      let panel = NSSavePanel()
      panel.title = "New Library"
      panel.prompt = "Create"
      panel.nameFieldStringValue = name
      panel.directoryURL = folder
      panel.canCreateDirectories = true
      let taken = TakenNameWatcher()
      panel.delegate = taken
      let response = panel.runModal()
      return withExtendedLifetime(taken) {
        taken.url ?? (response == .OK ? panel.url : nil)
      }
    }
  }

  public func chooseLibrary(title: String, prompt: String) async -> URL? {
    await modally {
      let panel = NSOpenPanel()
      panel.title = title
      panel.prompt = prompt
      panel.canChooseFiles = true
      panel.canChooseDirectories = true
      panel.canCreateDirectories = false
      panel.allowsMultipleSelection = false
      panel.allowedContentTypes = [UTType(filenameExtension: "sqlite")].compactMap { $0 }
      return panel.runModal() == .OK ? panel.url : nil
    }
  }

  public func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

  public func activateApp() { AppActivation.makeRegularNow() }

  // MARK: - Alerts

  /// Not from within a task: the main queue would stand still, and with it
  /// everything running, until the alert is answered.
  private func modally<Answer>(_ present: @escaping @MainActor () -> Answer) async -> Answer {
    await withCheckedContinuation { continuation in
      RunLoop.main.perform(inModes: [.default]) {
        MainActor.assumeIsolated {
          NSApp.activate(ignoringOtherApps: true)
          continuation.resume(returning: present())
        }
      }
      CFRunLoopWakeUp(CFRunLoopGetMain())
    }
  }

  static func make(_ alert: LibraryAlert) -> NSAlert {
    let panel = NSAlert()
    panel.messageText = alert.title
    panel.informativeText = alert.message
    for title in alert.buttons { panel.addButton(withTitle: title) }
    // AppKit gives a button titled Cancel the Escape key instead.
    panel.buttons[0].keyEquivalent = "\r"
    return panel
  }

  private static func run(_ panel: NSAlert, _ alert: LibraryAlert) -> Bool {
    // A button has one key, and the first one's is Return.
    let cancel = panel.buttons[alert.accept == nil || alert.cancelIsDefault ? 0 : 1]
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      let escape: UInt16 = 53
      guard event.keyCode == escape, event.window === panel.window else { return event }
      cancel.performClick(nil)
      return nil
    }
    defer { if let monitor { NSEvent.removeMonitor(monitor) } }
    let response = panel.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    return alert.buttons.indices.contains(response) && alert.buttons[response] == alert.accept
  }

  /// Rename is off while the name is blank.
  private final class NameWatcher: NSObject, NSTextFieldDelegate {
    private let button: NSButton
    init(button: NSButton) { self.button = button }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      button.isEnabled = !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }

  /// Ends the panel with a name that exists before the system asks whether to
  /// replace it: a library never replaces anything.
  private final class TakenNameWatcher: NSObject, NSOpenSavePanelDelegate {
    private(set) var url: URL?

    func panel(
      _ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool
    ) -> String? {
      guard okFlag, let panel = sender as? NSSavePanel, let folder = panel.directoryURL else {
        return filename
      }
      let url = folder.appendingPathComponent(filename, isDirectory: true)
      guard FileManager.default.fileExists(atPath: url.path) else { return filename }
      self.url = url
      RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated { panel.cancel(nil) }
      }
      return nil
    }
  }
}
