import Foundation

/// Where an image on a drop came from.
public enum ImageOrigin: Hashable, Sendable {
  /// A file on disk, as the Finder drags them.
  case file
  /// Another app's image: a browser's, the screenshot thumbnail's.
  case otherApp
  /// A photo dragged out of Photos.
  case photos

  /// The app handed the image over: it has no place of its own on disk yet.
  public var isReceived: Bool { self != .file }
}

/// An image file and where it came from.
public struct DroppedImage: Hashable, Sendable {
  public var url: URL
  public var origin: ImageOrigin
  /// A temporary copy of a photo: its compressed copy is added to Photos.
  public var addsToPhotos: Bool

  public init(url: URL, origin: ImageOrigin = .file, addsToPhotos: Bool = false) {
    self.url = url
    self.origin = origin
    self.addsToPhotos = addsToPhotos
  }
}

public enum ImageIntakeError: LocalizedError, Equatable {
  /// The other app did not hand its image over.
  case notReceived
  /// Nobody waits for the image any more.
  case cancelled

  public var errorDescription: String? { "Couldn’t get the image." }
}

/// An image another app is still handing over: its file once it is there,
/// in a temporary folder of its own, or an error.
public final class PendingImage: @unchecked Sendable {
  /// What the image is called until its file is there.
  public let name: String
  public let origin: ImageOrigin

  private let lock = NSLock()
  private var result: Result<URL, ImageIntakeError>?
  private var waiting: [CheckedContinuation<URL, any Error>] = []

  public init(name: String, origin: ImageOrigin) {
    self.name = name
    self.origin = origin
  }

  /// The received file; waits until it is there.
  public func file() async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      let result = lock.withLock { () -> Result<URL, ImageIntakeError>? in
        if self.result == nil { waiting.append(continuation) }
        return self.result
      }
      if let result { continuation.resume(with: result.mapError { $0 as any Error }) }
    }
  }

  /// The image arrived, or will not. False when that was settled before.
  @discardableResult
  public func settle(_ result: Result<URL, ImageIntakeError>) -> Bool {
    let continuations = lock.withLock { () -> [CheckedContinuation<URL, any Error>]? in
      guard self.result == nil else { return nil }
      self.result = result
      defer { waiting = [] }
      return waiting
    }
    guard let continuations else { return false }
    for continuation in continuations {
      continuation.resume(with: result.mapError { $0 as any Error })
    }
    return true
  }

  /// Stops waiting; a file that still comes is deleted.
  public func cancel() { settle(.failure(.cancelled)) }

  var isSettled: Bool { lock.withLock { result != nil } }
}
