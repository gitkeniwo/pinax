import CatalogCore
import Foundation
import Photos

/// Adding photos to Photos, which is all Pinax may do there: it never reads,
/// changes or deletes one. Behind a protocol so that tests never reach the
/// person's library.
public protocol PhotoAdding: Sendable {
  /// Whether Pinax may add photos now.
  var isAllowed: Bool { get }
  /// Asks for permission, once; later calls return what was answered.
  func requestAccess() async -> Bool
  /// Adds the image at `file` as a new photo. `creationDate` is the date
  /// taken, for a file that does not say it itself.
  func add(_ file: URL, creationDate: Date?) async throws
}

/// No library: nothing can be added.
struct NoPhotoLibrary: PhotoAdding {
  var isAllowed: Bool { false }
  func requestAccess() async -> Bool { false }
  func add(_ file: URL, creationDate: Date?) async throws { throw CocoaError(.featureUnsupported) }
}

/// The person's Photos library, with add-only access.
struct SystemPhotoLibrary: PhotoAdding {
  /// The system ends a process that asks without a usage description.
  private var canAsk: Bool {
    Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil
  }

  var isAllowed: Bool {
    canAsk && PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized
  }

  func requestAccess() async -> Bool {
    guard canAsk else { return false }
    return await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized
  }

  func add(_ file: URL, creationDate: Date?) async throws {
    guard isAllowed else { throw CocoaError(.userCancelled) }
    // The completion handler rather than the async method: the change goes
    // through or fails whole, whatever happens to the task waiting for it.
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      PHPhotoLibrary.shared().performChanges {
        let request = PHAssetCreationRequest.forAsset()
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = file.lastPathComponent
        request.addResource(with: .photo, fileURL: file, options: options)
        if let creationDate { request.creationDate = creationDate }
      } completionHandler: { added, error in
        if added {
          continuation.resume()
        } else {
          continuation.resume(throwing: error ?? CocoaError(.fileWriteUnknown))
        }
      }
    }
  }
}

extension LocalCompressAdditions {
  /// Adds `files` to `library`; what it does not take goes to `folder`.
  init(
    files: Set<URL>, library: any PhotoAdding, folder: URL,
    discard: @escaping @Sendable (URL) -> Void = ReceivedImages.discard
  ) {
    self.init(
      files: files, isAllowed: { library.isAllowed },
      add: { try await library.add($0, creationDate: $1) },
      saveInstead: { try ReceivedImages.save($0, to: folder) }, discard: discard)
  }
}

/// The temporary files a batch still needs, deleted at the latest when the
/// batch itself goes.
final class TemporaryImages: @unchecked Sendable {
  private let lock = NSLock()
  private var files: Set<URL> = []

  func hold(_ file: URL) { lock.withLock { _ = files.insert(file) } }

  func discard(_ file: URL) {
    lock.withLock { _ = files.remove(file) }
    ReceivedImages.discard(file)
  }

  deinit { files.forEach(ReceivedImages.discard) }
}
