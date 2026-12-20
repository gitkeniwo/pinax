import AppKit
import ApplicationServices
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

/// The system drag pasteboard (`Apple CFPasteboard drag`) behind
/// `DragPasteboardReading`, read through a dedicated `HIServices` `Pasteboard`
/// handle serialized by a lock rather than `NSPasteboard(name: .drag)`.
/// `NSPasteboard(name: .drag)` is a process-wide singleton whose `_typeCache`
/// is not thread-safe; reading it from `DragMonitor`'s detached worker while
/// AppKit accesses it on the main thread throws `NSRangeException` inside
/// `-[NSPasteboard _updateTypeCacheIfNeeded]`.
public struct SystemDragPasteboard: DragPasteboardReading {
  private static let sharedDrag = DragPasteboardRef(name: NSPasteboard.Name.drag.rawValue)
  private let reader: DragPasteboardRef

  public init() {
    self.reader = Self.sharedDrag
  }

  init(name: NSPasteboard.Name) {
    self.reader = DragPasteboardRef(name: name.rawValue)
  }

  public var changeCount: Int {
    reader.changeCount()
  }

  public func fileURLs() -> [URL] {
    reader.fileURLs()
  }

  public func draggedImages() -> DraggedImages {
    reader.draggedImages()
  }
}

/// Lock-serialized `HIServices` `Pasteboard` reader with its own local cache,
/// independent of AppKit's shared `NSPasteboard` singleton. All calls remain
/// safe to run off the main thread.
private final class DragPasteboardRef: @unchecked Sendable {
  private enum ResyncNeeded: Error {
    case pasteboardChanged
  }

  private static let fileURLType = NSPasteboard.PasteboardType.fileURL.rawValue
  private static let maxAttempts = 3

  private let name: String
  private let lock = NSLock()
  private var pasteboard: Pasteboard?
  private var generation = 0

  init(name: String) {
    self.name = name
  }

  func changeCount() -> Int {
    lock.withLock {
      guard let pasteboard = ensurePasteboardLocked() else { return generation }
      syncLocked(pasteboard)
      return generation
    }
  }

  func fileURLs() -> [URL] {
    withSyncedSnapshot(fallback: []) { pasteboard in
      let itemIDs = try itemIdentifiers(on: pasteboard)
      return try itemIDs.compactMap { itemID in
        let flavors = try itemFlavors(on: pasteboard, itemID: itemID)
        guard flavors.contains(Self.fileURLType) else { return nil }
        return try flavorData(on: pasteboard, itemID: itemID, flavor: Self.fileURLType)
          .flatMap(ImageDropReader.decodeFileURL(from:))
      }
    }
  }

  func draggedImages() -> DraggedImages {
    withSyncedSnapshot(fallback: DraggedImages()) { pasteboard in
      let itemIDs = try itemIdentifiers(on: pasteboard)
      var promised = 0
      var isFromPhotos = false
      var fileURLItems: [PasteboardItemID] = []

      for itemID in itemIDs {
        let flavors = try itemFlavors(on: pasteboard, itemID: itemID)
        if !isFromPhotos && ImageDropReader.isFromPhotos(types: flavors) {
          isFromPhotos = true
        }
        let isPromisedImage = try ImageDropReader.promisesImage(
          types: flavors,
          string: { flavor in
            try flavorData(on: pasteboard, itemID: itemID, flavor: flavor)
              .flatMap { String(data: $0, encoding: .utf8) }
          },
          propertyList: { flavor in
            try flavorData(on: pasteboard, itemID: itemID, flavor: flavor).flatMap {
              try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil)
            }
          })
        if isPromisedImage { promised += 1 }
        if flavors.contains(Self.fileURLType) { fileURLItems.append(itemID) }
      }

      if promised == 0, isFromPhotos { return DraggedImages() }
      let urls = try fileURLItems.compactMap { itemID in
        try flavorData(on: pasteboard, itemID: itemID, flavor: Self.fileURLType)
          .flatMap(ImageDropReader.decodeFileURL(from:))
      }
      return DraggedImages(fileURLs: urls, promisedImages: promised, isFromPhotos: isFromPhotos)
    }
  }

  private func withSyncedSnapshot<T>(fallback: T, _ body: (Pasteboard) throws -> T) -> T {
    lock.withLock {
      guard let pasteboard = ensurePasteboardLocked() else { return fallback }
      for _ in 0..<Self.maxAttempts {
        syncLocked(pasteboard)
        do {
          return try body(pasteboard)
        } catch ResyncNeeded.pasteboardChanged {
          continue
        } catch {
          return fallback
        }
      }
      return fallback
    }
  }

  private func ensurePasteboardLocked() -> Pasteboard? {
    if let pasteboard { return pasteboard }
    var created: Pasteboard?
    guard PasteboardCreate(name as CFString, &created) == noErr, let created else {
      return nil
    }
    pasteboard = created
    return created
  }

  private func syncLocked(_ pasteboard: Pasteboard) {
    if PasteboardSynchronize(pasteboard).contains(.modified) {
      generation &+= 1
    }
  }

  private func itemIdentifiers(on pasteboard: Pasteboard) throws -> [PasteboardItemID] {
    var count = 0
    let countStatus = PasteboardGetItemCount(pasteboard, &count)
    if countStatus == badPasteboardSyncErr { throw ResyncNeeded.pasteboardChanged }
    guard countStatus == noErr, count > 0 else { return [] }

    var ids: [PasteboardItemID] = []
    ids.reserveCapacity(count)
    for index in 1...count {
      var itemID: PasteboardItemID?
      let status = PasteboardGetItemIdentifier(pasteboard, index, &itemID)
      if status == badPasteboardSyncErr || status == badPasteboardIndexErr {
        throw ResyncNeeded.pasteboardChanged
      }
      if status == noErr, let itemID {
        ids.append(itemID)
      }
    }
    return ids
  }

  private func itemFlavors(on pasteboard: Pasteboard, itemID: PasteboardItemID) throws -> [String] {
    var flavorsCF: CFArray?
    let status = PasteboardCopyItemFlavors(pasteboard, itemID, &flavorsCF)
    if status == badPasteboardSyncErr || status == badPasteboardItemErr {
      throw ResyncNeeded.pasteboardChanged
    }
    guard status == noErr else { return [] }
    return flavorsCF as? [String] ?? []
  }

  private func flavorData(
    on pasteboard: Pasteboard, itemID: PasteboardItemID, flavor: String
  ) throws -> Data? {
    let cfFlavor = flavor as CFString
    var flags = PasteboardFlavorFlags()
    let flagStatus = PasteboardGetItemFlavorFlags(pasteboard, itemID, cfFlavor, &flags)
    if flagStatus == badPasteboardSyncErr || flagStatus == badPasteboardItemErr {
      throw ResyncNeeded.pasteboardChanged
    }
    // Never trigger promise fulfillment during a passive drag probe.
    guard flagStatus == noErr, !flags.contains(.promised) else { return nil }

    var dataCF: CFData?
    let dataStatus = PasteboardCopyItemFlavorData(pasteboard, itemID, cfFlavor, &dataCF)
    if dataStatus == badPasteboardSyncErr || dataStatus == badPasteboardItemErr {
      throw ResyncNeeded.pasteboardChanged
    }
    guard dataStatus == noErr else { return nil }
    return dataCF as Data?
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
