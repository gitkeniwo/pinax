import AppKit
import Foundation

/// The drag pasteboard seam. Every member can be a synchronous XPC round trip
/// to the pasteboard server, which is why `DragMonitor` gates on `changeCount`
/// and resolves URLs away from the main thread.
public protocol DragPasteboardReading: Sendable {
  var changeCount: Int { get }
  func fileURLs() -> [URL]
  /// The files, and the images another app promises.
  func draggedImages() -> DraggedImages
}

extension DragPasteboardReading {
  public func draggedImages() -> DraggedImages { DraggedImages(fileURLs: fileURLs()) }
}

/// `NSPasteboard(name: .drag)` behind `DragPasteboardReading`. The pasteboard
/// object is looked up per call so the conforming type stays a plain value.
public struct SystemDragPasteboard: DragPasteboardReading {
  public init() {}

  public var changeCount: Int {
    NSPasteboard(name: .drag).changeCount
  }

  public func fileURLs() -> [URL] {
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    return NSPasteboard(name: .drag)
      .readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
  }

  public func draggedImages() -> DraggedImages {
    ImageDropReader.draggedImages(on: NSPasteboard(name: .drag))
  }
}

/// Detects drags of files and of other apps' images anywhere on the system via global (and local) mouse
/// monitors — global *mouse* monitoring needs no Accessibility permission —
/// and reports them to the model. The pasteboard discipline lives in
/// `dragEventOccurred`: compare `changeCount`, never let a second read queue
/// behind a slow one, resolve off the main thread, and hop back with plain
/// values only. Within one drag session the pasteboard never changes, so the
/// session's URLs are cached and every subsequent drag event re-samples with
/// the modifier flags held *now* — a mid-drag ⌥ press or release must reach
/// the model without a single extra pasteboard read.
@MainActor
public final class DragMonitor {
  private final class DragEventGate: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlight = false
    private var gestureHasUnchangedCount = false
    private var hasCachedURLs = false
    private var lastFlags: UInt = 0
    private var lastProbeUptimeNs: UInt64 = 0
    private let throttleNs: UInt64 = 80_000_000
    /// Probes this gesture that found the pasteboard untouched. The source
    /// app may write the drag pasteboard a moment after the first drag
    /// events (Finder often does), so one such probe does not end the
    /// gesture: it keeps probing at the throttle until this many have
    /// found nothing, about a second of dragging.
    private var unchangedProbes = 0
    private let maxUnchangedProbes = 12

    func shouldForwardMonitorEvent(
      type: NSEvent.EventType,
      flags: UInt,
      nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) -> Bool {
      lock.withLock {
        switch type {
        case .leftMouseUp:
          inFlight = false
          gestureHasUnchangedCount = false
          unchangedProbes = 0
          hasCachedURLs = false
          lastFlags = 0
          lastProbeUptimeNs = 0
          return true
        case .leftMouseDragged:
          if inFlight { return false }
          if hasCachedURLs {
            if flags != lastFlags {
              lastFlags = flags
              lastProbeUptimeNs = nowNs
              return true
            }
            if nowNs &- lastProbeUptimeNs < throttleNs {
              return false
            }
            lastProbeUptimeNs = nowNs
            return true
          }
          if gestureHasUnchangedCount {
            return false
          }
          if lastProbeUptimeNs != 0, nowNs &- lastProbeUptimeNs < throttleNs {
            return false
          }
          lastProbeUptimeNs = nowNs
          return true
        default:
          return false
        }
      }
    }

    var shouldSkipDirectDragEvent: Bool {
      lock.withLock { inFlight || gestureHasUnchangedCount }
    }

    func markInFlight() {
      lock.withLock { inFlight = true }
    }

    func markReadResult(hasURLs: Bool, flags: UInt) {
      lock.withLock {
        inFlight = false
        hasCachedURLs = hasURLs
        gestureHasUnchangedCount = !hasURLs
        lastFlags = flags
      }
    }

    func markUnchangedResult(hasCachedURLs: Bool, flags: UInt) {
      lock.withLock {
        inFlight = false
        self.hasCachedURLs = hasCachedURLs
        if !hasCachedURLs {
          unchangedProbes += 1
          if unchangedProbes >= maxUnchangedProbes { gestureHasUnchangedCount = true }
        }
        lastFlags = flags
      }
    }

    func reset() {
      lock.withLock {
        inFlight = false
        gestureHasUnchangedCount = false
        unchangedProbes = 0
        hasCachedURLs = false
        lastFlags = 0
        lastProbeUptimeNs = 0
      }
    }
  }

  private let pasteboard: any DragPasteboardReading
  private let onSample: @MainActor (DraggedImages, NSEvent.ModifierFlags) -> Void
  private let onDragEnded: @MainActor () -> Void

  private let gate = DragEventGate()
  private var inFlight = false
  private var lastResolvedChangeCount = 0
  /// What the current drag session holds. One drag writes the drag
  /// pasteboard exactly once, so its changeCount — and therefore this —
  /// are stable for the session; the flags are not, and they are what keeps
  /// changing per event.
  private var cachedDrag = DraggedImages()
  private var globalMonitor: Any?
  private var localMonitor: Any?
  private(set) var dispatchedMonitorTaskCount = 0

  public init(
    pasteboard: any DragPasteboardReading = SystemDragPasteboard(),
    onSample: @escaping @MainActor (DraggedImages, NSEvent.ModifierFlags) -> Void,
    onDragEnded: @escaping @MainActor () -> Void
  ) {
    self.pasteboard = pasteboard
    self.onSample = onSample
    self.onDragEnded = onDragEnded
  }

  /// Baselines the pasteboard's `changeCount` so a drag that ended before the
  /// monitor existed (its content is still sitting there, stale) never shows
  /// the zone. Exposed separately from the monitors so tests need no NSEvent.
  public func baselinePasteboard() {
    lastResolvedChangeCount = pasteboard.changeCount
    gate.reset()
  }

  public func start() {
    baselinePasteboard()
    installMonitors()
  }

  public func stop() {
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    globalMonitor = nil
    localMonitor = nil
    cachedDrag = DraggedImages()
    inFlight = false
    gate.reset()
  }

  private func installMonitors() {
    let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
    let gate = self.gate
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
      // NSEvent is not Sendable; filter and throttle before hopping to MainActor.
      let type = event.type
      let flags = event.modifierFlags.rawValue
      guard gate.shouldForwardMonitorEvent(type: type, flags: flags) else { return }
      Task { @MainActor [weak self] in
        self?.dispatchedMonitorTaskCount += 1
        self?.receive(type, flags: NSEvent.ModifierFlags(rawValue: flags))
      }
    }
    // Global monitors see nothing while our own app is active (e.g. a drag
    // started from the gallery), so a local monitor covers that half.
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      let type = event.type
      let flags = event.modifierFlags.rawValue
      if gate.shouldForwardMonitorEvent(type: type, flags: flags) {
        Task { @MainActor [weak self] in
          self?.dispatchedMonitorTaskCount += 1
          self?.receive(type, flags: NSEvent.ModifierFlags(rawValue: flags))
        }
      }
      return event
    }
  }

  /// Test seam for the synchronous `NSEvent` monitor pre-filter + task dispatch.
  @discardableResult
  func handleMonitorEvent(
    type: NSEvent.EventType, flags: NSEvent.ModifierFlags = [],
    nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) -> Bool {
    guard gate.shouldForwardMonitorEvent(type: type, flags: flags.rawValue, nowNs: nowNs) else {
      return false
    }
    dispatchedMonitorTaskCount += 1
    receive(type, flags: flags)
    return true
  }

  private func receive(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags) {
    switch type {
    case .leftMouseDragged:
      dragEventOccurred(flags: flags)
    case .leftMouseUp:
      mouseUpOccurred()
    default:
      break
    }
  }

  public func dragEventOccurred(flags: NSEvent.ModifierFlags = []) {
    guard !inFlight, !gate.shouldSkipDirectDragEvent else { return }
    inFlight = true
    gate.markInFlight()
    let pasteboard = self.pasteboard
    let known = lastResolvedChangeCount
    let flagBits = flags.rawValue
    // The gate is part of the XPC cost, so it runs off the main thread too:
    // reading `changeCount` here, 60 times a second, is exactly the freeze
    // that discipline exists to prevent. Only the one-time
    // `baselinePasteboard()` read ever touches the pasteboard on the main
    // actor.
    Task.detached(priority: .userInitiated) {
      let changeCount = pasteboard.changeCount
      guard changeCount != known else {
        let flags = NSEvent.ModifierFlags(rawValue: flagBits)
        await MainActor.run { self.finishUnchangedSample(flags: flags) }
        return
      }
      let drag = pasteboard.draggedImages()
      let flags = NSEvent.ModifierFlags(rawValue: flagBits)
      await MainActor.run { self.finishRead(drag, changeCount: changeCount, flags: flags) }
    }
  }

  private func finishRead(_ drag: DraggedImages, changeCount: Int, flags: NSEvent.ModifierFlags) {
    inFlight = false
    lastResolvedChangeCount = changeCount
    cachedDrag = drag
    gate.markReadResult(hasURLs: !drag.isEmpty, flags: flags.rawValue)
    onSample(drag, flags)
  }

  /// The drag session continues with an untouched pasteboard: its URLs are
  /// already known, so this re-samples with the flags held *now* and touches
  /// no pasteboard API at all (the rule against reading the drag pasteboard
  /// on the main thread concerns XPC reads; this path performs none). This
  /// is what makes a mid-drag modifier press/release reach the model and
  /// keeps the model publishing during a drag, which the follow-cursor
  /// placement rides on.
  private func finishUnchangedSample(flags: NSEvent.ModifierFlags) {
    inFlight = false
    gate.markUnchangedResult(hasCachedURLs: !cachedDrag.isEmpty, flags: flags.rawValue)
    guard !cachedDrag.isEmpty else { return }
    onSample(cachedDrag, flags)
  }

  public func mouseUpOccurred() {
    // The session is over: without this, any later mouse drag with an
    // unchanged pasteboard would resurrect this session's sample.
    cachedDrag = DraggedImages()
    inFlight = false
    gate.reset()
    onDragEnded()
  }
}
