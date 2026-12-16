import AppKit
import Foundation

/// One `DragMonitor` for every drop zone: each drag sample and each drag's
/// end goes to every zone that is on. The monitor runs while at least one
/// zone is on, so the pasteboard is read once per sample however many zones
/// show.
@MainActor
public final class DragHub {
  public typealias Sample = @MainActor (DraggedImages, NSEvent.ModifierFlags) -> Void
  public typealias Ended = @MainActor () -> Void

  private struct Listener {
    let sample: Sample
    let ended: Ended
    var isActive = false
  }

  private var monitor: DragMonitor!
  private var listeners: [ObjectIdentifier: Listener] = [:]
  public private(set) var isMonitoring = false

  public init(pasteboard: any DragPasteboardReading = SystemDragPasteboard()) {
    monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { [weak self] drag, flags in self?.broadcast(drag, flags) },
      onDragEnded: { [weak self] in self?.broadcastEnd() })
  }

  /// Adds a zone, off until `setActive(_:for:)` turns it on.
  public func register(_ owner: AnyObject, sample: @escaping Sample, ended: @escaping Ended) {
    listeners[ObjectIdentifier(owner)] = Listener(sample: sample, ended: ended)
  }

  public func unregister(_ owner: AnyObject) {
    listeners[ObjectIdentifier(owner)] = nil
    updateMonitor()
  }

  /// A zone turned on or off; the monitor starts with the first zone on and
  /// stops with the last.
  public func setActive(_ active: Bool, for owner: AnyObject) {
    guard var listener = listeners[ObjectIdentifier(owner)] else { return }
    listener.isActive = active
    listeners[ObjectIdentifier(owner)] = listener
    updateMonitor()
  }

  /// The monitor itself, for tests that drive drag events.
  var dragMonitor: DragMonitor { monitor }

  private func updateMonitor() {
    let wanted = listeners.values.contains { $0.isActive }
    guard wanted != isMonitoring else { return }
    isMonitoring = wanted
    if wanted { monitor.start() } else { monitor.stop() }
  }

  private func broadcast(_ drag: DraggedImages, _ flags: NSEvent.ModifierFlags) {
    for listener in listeners.values where listener.isActive { listener.sample(drag, flags) }
  }

  private func broadcastEnd() {
    for listener in listeners.values where listener.isActive { listener.ended() }
  }
}
