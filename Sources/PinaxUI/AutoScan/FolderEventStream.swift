import CoreServices
import Foundation

struct FolderEvent: Equatable, Sendable {
  var path: String
  var flags: FSEventStreamEventFlags

  func has(_ flag: Int) -> Bool { flags & FSEventStreamEventFlags(flag) != 0 }
}

/// One FSEvents stream over one folder, with file-level events, delivered on
/// a dedicated `.utility` serial queue off `@MainActor`. Stops when released.
final class FolderEventStream {
  private static let defaultQueue = DispatchQueue(
    label: "PinaxUI.FolderEventStream", qos: .utility)

  private final class Handler: @unchecked Sendable {
    let deliver: @Sendable ([FolderEvent]) -> Void
    init(_ deliver: @escaping @Sendable ([FolderEvent]) -> Void) { self.deliver = deliver }
  }

  private var stream: FSEventStreamRef?

  /// Nil when the system will not start a stream.
  init?(
    path: String,
    queue: DispatchQueue = FolderEventStream.defaultQueue,
    deliver: @escaping @Sendable ([FolderEvent]) -> Void
  ) {
    let handler = Handler(deliver)
    // The stream owns the handler and releases it with itself.
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passRetained(handler).toOpaque(), retain: nil,
      release: { info in
        if let info { Unmanaged<AnyObject>.fromOpaque(info).release() }
      },
      copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
      guard let info else { return }
      let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
      let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
      let events = (0..<count).compactMap { index in
        (paths[index] as? String).map { FolderEvent(path: $0, flags: flags[index]) }
      }
      // Delivering may end this very stream, and with it the handler.
      withExtendedLifetime(handler) {
        handler.deliver(events)
      }
    }
    let flags =
      kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
      | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes
    guard
      let created = FSEventStreamCreate(
        nil, callback, &context, [path] as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
        FSEventStreamCreateFlags(flags))
    else {
      Unmanaged.passUnretained(handler).release()
      return nil
    }
    FSEventStreamSetDispatchQueue(created, queue)
    guard FSEventStreamStart(created) else {
      FSEventStreamInvalidate(created)
      FSEventStreamRelease(created)
      return nil
    }
    stream = created
  }

  deinit {
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
  }
}
