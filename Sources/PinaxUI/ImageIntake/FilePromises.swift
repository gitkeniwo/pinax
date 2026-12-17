import AppKit
import CatalogCore
import UniformTypeIdentifiers

/// A file another app promised to write: `NSFilePromiseReceiver`, behind a
/// seam so tests need no drag.
protocol FilePromise: AnyObject {
  var fileTypes: [String] { get }
  /// Empty until the files are asked for, and with some apps until they
  /// arrive.
  var fileNames: [String] { get }
  func receivePromisedFiles(
    atDestination destinationDir: URL, options: [AnyHashable: Any],
    operationQueue: OperationQueue, reader: @escaping (URL, (any Error)?) -> Void)
}

extension NSFilePromiseReceiver: FilePromise {}

/// Takes in the files of one promise. Each goes to a temporary folder only
/// this promise writes to; they arrive on a background queue, one by one.
final class FilePromiseIntake: @unchecked Sendable {
  /// How long another app may take. A photo that is only in iCloud is
  /// downloaded first.
  static let timeout: TimeInterval = 600

  static let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "pinax.image-intake"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = 4
    return queue
  }()

  private let lock = NSLock()
  private var promise: (any FilePromise)?
  private let folder: URL
  private var images: [PendingImage] = []
  private var arrivals = 0
  /// Files that came before the images' names were known; nil after that.
  private var early: [(url: URL, error: (any Error)?)]? = []

  private init(_ promise: any FilePromise, folder: URL) {
    self.promise = promise
    self.folder = folder
  }

  /// Asks for the promise's files: one pending image for each that is not a
  /// video, since a Live Photo can bring both.
  static func receive(
    _ promise: any FilePromise, suggestedName: String?, origin: ImageOrigin,
    temporaryDirectory: URL, timeout: TimeInterval = FilePromiseIntake.timeout
  ) -> [PendingImage] {
    let fallback = suggestedName ?? "Image"
    guard let folder = try? ImageIntakeFolder.make(in: temporaryDirectory) else {
      let image = PendingImage(name: fallback, origin: origin)
      image.settle(.failure(.notReceived))
      return [image]
    }
    let intake = FilePromiseIntake(promise, folder: folder)
    promise.receivePromisedFiles(
      atDestination: folder, options: [:], operationQueue: queue
    ) { url, error in
      intake.arrived(url, error)
    }
    let names = promise.fileNames.filter { !ImageIntakeTypes.isVideo(fileName: $0) }
    let images = (names.isEmpty ? [fallback] : names).map { PendingImage(name: $0, origin: origin) }
    let early = intake.lock.withLock {
      defer { intake.early = nil }
      intake.images = images
      return intake.early ?? []
    }
    if !early.isEmpty {
      queue.addOperation { for file in early { intake.arrived(file.url, file.error) } }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { intake.finish() }
    return images
  }

  private func arrived(_ url: URL, _ error: (any Error)?) {
    let isEarly = lock.withLock { () -> Bool in
      early?.append((url, error))
      return early != nil
    }
    if isEarly { return }
    let still = error == nil ? ImageIntakeFolder.still(at: url, in: folder) : nil
    // A Live Photo's video, or what is left of its folder.
    if still != url { try? FileManager.default.removeItem(at: url) }
    let (image, isLast) = lock.withLock { () -> (PendingImage?, Bool) in
      arrivals += 1
      let open = images.filter { !$0.isSettled }
      let image =
        still.flatMap { file in open.first { $0.name == file.lastPathComponent } } ?? open.first
      return (image, arrivals >= max(promise?.fileNames.count ?? 1, 1))
    }
    if let still, image?.settle(.success(still)) != true {
      try? FileManager.default.removeItem(at: still)
    }
    if isLast { finish() }
  }

  /// Nothing more is coming: what has not arrived never will.
  private func finish() {
    let images = lock.withLock {
      promise = nil
      return self.images
    }
    for image in images { image.settle(.failure(.notReceived)) }
  }
}

/// Which promised types and files are images.
enum ImageIntakeTypes {
  /// `identifier` is a type, or the bare file extension some older promises
  /// give.
  static func isImage(_ identifier: String) -> Bool {
    guard let type = UTType(identifier) ?? UTType(filenameExtension: identifier) else {
      return false
    }
    // A Live Photo is a still and a video; its still is taken.
    return type.conforms(to: .image) || type.identifier.contains("live-photo")
  }

  static func isVideo(fileName: String) -> Bool {
    UTType(filenameExtension: (fileName as NSString).pathExtension)?
      .conforms(to: .audiovisualContent) == true
  }

  static func isImage(fileAt url: URL) -> Bool {
    let mime = (try? MimeDetector.mimeType(ofFileAt: url)).flatMap { $0 }
    if let mime { return mime.hasPrefix("image/") }
    return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
  }
}

/// The temporary folders received images are written to. They outlive the
/// drop: a failed upload is tried again from them.
enum ImageIntakeFolder {
  static let prefix = "pinax-dropped-"

  static func make(in temporaryDirectory: URL) throws -> URL {
    let folder = temporaryDirectory.appendingPathComponent(
      "\(prefix)\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// The image in what an app wrote: the file, or the still inside a Live
  /// Photo's folder. Nil for anything else.
  static func still(at url: URL, in folder: URL) -> URL? {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
      return nil
    }
    var image = url
    if isDirectory.boolValue {
      let files =
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil))
        ?? []
      guard
        let found = files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
          .first(where: ImageIntakeTypes.isImage(fileAt:))
      else { return nil }
      image = found
    } else if !ImageIntakeTypes.isImage(fileAt: url) {
      return nil
    }
    var name = image.lastPathComponent
    if image.pathExtension.isEmpty,
      let mime = (try? MimeDetector.mimeType(ofFileAt: image)).flatMap({ $0 }),
      let ext = UTType(mimeType: mime)?.preferredFilenameExtension
    {
      name += ".\(ext)"
    }
    let target = folder.appendingPathComponent(name)
    if target.standardizedFileURL.path == image.standardizedFileURL.path { return image }
    return (try? FileManager.default.moveItem(at: image, to: target)) == nil ? nil : target
  }
}
