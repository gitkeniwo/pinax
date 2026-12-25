import AppKit
import CatalogCore
import UniformTypeIdentifiers

/// What a drag carries that a zone can take: files on disk, or images
/// another app promises. From types alone, never the images' data.
public struct DraggedImages: Equatable, Sendable {
  /// Files on the drag. Beside a promise these are for the preview only:
  /// Photos puts small preview files here.
  public var fileURLs: [URL]
  public var promisedImages: Int
  public var isFromPhotos: Bool

  public init(fileURLs: [URL] = [], promisedImages: Int = 0, isFromPhotos: Bool = false) {
    self.fileURLs = fileURLs
    self.promisedImages = promisedImages
    self.isFromPhotos = isFromPhotos
  }

  public var count: Int { promisedImages > 0 ? promisedImages : fileURLs.count }
  public var isEmpty: Bool { count == 0 }
}

/// A drop, as both zones and the batch window take it.
public enum ImageDrop: Sendable {
  /// Files and folders that stay where they are.
  case files([URL])
  /// Images another app is handing over.
  case images([PendingImage])
}

/// Reads drags and drops off a pasteboard.
///
/// A promise of an image always wins over a file on the same drag. Photos
/// offers both, and its file is a preview of 1024 pixels; only the promise
/// is the photo. So a Photos drag without an image promise (a video) is
/// nothing, and a promise that fails is a failure, not the preview.
enum ImageDropReader {
  static let photosAsset = NSPasteboard.PasteboardType("com.apple.photos.object-reference.asset")
  static let promisedType = NSPasteboard.PasteboardType(
    "com.apple.pasteboard.promised-file-content-type")
  private static let suggestedName = NSPasteboard.PasteboardType(
    "com.apple.pasteboard.promised-suggested-file-name")
  static let promiseTypeIdentifiers: [String] = NSFilePromiseReceiver.readableDraggedTypes
  private static let promiseTypes = promiseTypeIdentifiers.map {
    NSPasteboard.PasteboardType($0)
  }
  private static let imageTypes: [NSPasteboard.PasteboardType] = [
    .init(UTType.jpeg.identifier), .png, .tiff,
  ]

  /// What a drop target registers for.
  static var draggedTypes: [NSPasteboard.PasteboardType] {
    [.fileURL] + promiseTypes + imageTypes
  }

  /// What the drag holds, for the drag monitor and the drag-over state.
  static func draggedImages(on pasteboard: NSPasteboard) -> DraggedImages {
    let items = pasteboard.pasteboardItems ?? []
    let promised = items.filter(promisesImage).count
    let isFromPhotos = isFromPhotos(items)
    if promised == 0, isFromPhotos { return DraggedImages() }
    return DraggedImages(
      fileURLs: fileURLs(on: pasteboard), promisedImages: promised, isFromPhotos: isFromPhotos)
  }

  /// Files supported by the Upload Zone (extension check only, no disk I/O).
  static func uploadableFiles(_ urls: [URL]) -> [URL] {
    urls.filter { MimeDetector.mimeType(forExtension: $0.pathExtension) != nil }
  }

  /// Files and folders accepted by the Compress Zone: static raster image
  /// extensions from `LocalCompressor.imageExtensions`, plus directories which
  /// `LocalCompressor.collect` scans recursively.
  static func compressibleURLs(_ urls: [URL]) -> [URL] {
    urls.filter(isCompressibleURL)
  }

  static func isCompressibleURL(_ url: URL) -> Bool {
    if LocalCompressor.imageExtensions.contains(url.pathExtension.lowercased()) {
      return true
    }
    if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) {
      return values.isDirectory == true && values.isPackage != true
    }
    return url.hasDirectoryPath
  }

  /// Whether a drop would give anything: a promised image, an accepted file,
  /// or the data of an image.
  static func canRead(
    _ pasteboard: NSPasteboard,
    acceptsFiles: ([URL]) -> Bool = { !$0.isEmpty }
  ) -> Bool {
    let dragged = draggedImages(on: pasteboard)
    if dragged.promisedImages > 0 { return true }
    if !dragged.fileURLs.isEmpty, acceptsFiles(dragged.fileURLs) { return true }
    let items = pasteboard.pasteboardItems ?? []
    return !isFromPhotos(items) && items.contains { imageType(of: $0) != nil }
  }

  /// Takes the drop in. Promised files are asked for here and arrive later,
  /// off the main thread.
  static func read(
    _ pasteboard: NSPasteboard,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory,
    promises: (NSPasteboard) -> [any FilePromise] = promises(on:)
  ) -> ImageDrop? {
    let items = pasteboard.pasteboardItems ?? []
    let promising = items.filter(promisesImage)
    let origin: ImageOrigin = isFromPhotos(items) ? .photos : .otherApp
    let received = promises(pasteboard).filter { $0.fileTypes.contains(where: ImageIntakeTypes.isImage) }
    if !received.isEmpty {
      // The same items in the same order, unless one was left out.
      let names =
        promising.count == received.count
        ? promising.map { $0.string(forType: suggestedName) } : []
      return .images(
        received.enumerated().flatMap { index, promise in
          FilePromiseIntake.receive(
            promise, suggestedName: names.indices.contains(index) ? names[index] : nil,
            origin: origin, temporaryDirectory: temporaryDirectory)
        })
    }
    if origin == .photos {
      guard !promising.isEmpty else { return nil }
      return .images(
        promising.map {
          let image = PendingImage(name: $0.string(forType: suggestedName) ?? "Image", origin: origin)
          image.settle(.failure(.notReceived))
          return image
        })
    }
    let files = fileURLs(on: pasteboard)
    if !files.isEmpty { return .files(files) }
    let images = items.compactMap { item in
      imageType(of: item).flatMap { type in item.data(forType: type).map { (type, $0) } }
    }
    guard !images.isEmpty else { return nil }
    return .images(write(images, to: temporaryDirectory))
  }

  static func promises(on pasteboard: NSPasteboard) -> [any FilePromise] {
    pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]
      ?? []
  }

  // MARK: Items

  private static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
    pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      as? [URL] ?? []
  }

  static func isFromPhotos(_ pasteboard: NSPasteboard) -> Bool {
    isFromPhotos(pasteboard.pasteboardItems ?? [])
  }

  static func isFromPhotos(types: [String]) -> Bool {
    types.contains(photosAsset.rawValue)
  }

  /// The type a promise names is itself a short string on the pasteboard;
  /// the promised file is not touched.
  static func promisesImage(
    types: [String],
    string: (String) throws -> String?,
    propertyList: (String) throws -> Any?
  ) rethrows -> Bool {
    guard types.contains(where: promiseTypeIdentifiers.contains) else { return false }
    if types.contains(promisedType.rawValue), let type = try string(promisedType.rawValue) {
      return ImageIntakeTypes.isImage(type)
    }
    for type in promiseTypeIdentifiers where types.contains(type) {
      if (try propertyList(type) as? [String])?.contains(where: ImageIntakeTypes.isImage) == true {
        return true
      }
    }
    return false
  }

  static func decodeFileURL(from data: Data) -> URL? {
    let trimmed = data.last == 0 ? data.prefix(while: { $0 != 0 }) : data[...]
    guard !trimmed.isEmpty,
      let url = URL(dataRepresentation: Data(trimmed), relativeTo: nil),
      url.isFileURL
    else { return nil }
    return (url as NSURL).isFileReferenceURL() ? ((url as NSURL).filePathURL ?? url) : url
  }

  private static func isFromPhotos(_ items: [NSPasteboardItem]) -> Bool {
    items.contains { isFromPhotos(types: $0.types.map(\.rawValue)) }
  }

  private static func promisesImage(_ item: NSPasteboardItem) -> Bool {
    let types = item.types.map(\.rawValue)
    return promisesImage(
      types: types,
      string: { item.string(forType: .init($0)) },
      propertyList: { item.propertyList(forType: .init($0)) })
  }

  /// JPEG or PNG, whichever the app lists first, before TIFF.
  private static func imageType(of item: NSPasteboardItem) -> NSPasteboard.PasteboardType? {
    item.types.first { $0 != .tiff && imageTypes.contains($0) }
      ?? (item.types.contains(.tiff) ? .tiff : nil)
  }

  private static func write(
    _ images: [(type: NSPasteboard.PasteboardType, data: Data)], to temporaryDirectory: URL
  ) -> [PendingImage] {
    let now = Date()
    let pending = images.enumerated().map { index, image in
      let ext = UTType(image.type.rawValue)?.preferredFilenameExtension ?? "png"
      let stem = PasteboardUploads.timestampedName(prefix: "dropped-", now: now)
      return PendingImage(
        name: index == 0 ? "\(stem).\(ext)" : "\(stem) \(index + 1).\(ext)", origin: .otherApp)
    }
    FilePromiseIntake.queue.addOperation {
      for (image, target) in zip(images, pending) {
        do {
          let file = try ImageIntakeFolder.make(in: temporaryDirectory)
            .appendingPathComponent(target.name)
          try image.data.write(to: file, options: .atomic)
          target.settle(.success(file))
        } catch {
          target.settle(.failure(.notReceived))
        }
      }
    }
    return pending
  }
}
