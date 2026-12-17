import CatalogCore
import Foundation

/// Gives images received from other apps a place on disk, where they are
/// compressed.
enum ReceivedImages {
  /// Moves `file` out of its temporary folder into `folder`, made if it is
  /// missing. A name already taken gets ` 2`, ` 3`…; nothing is overwritten.
  static func save(_ file: URL, to folder: URL) throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    while true {
      let target = OriginalDownloader.availableURL(for: file.lastPathComponent, in: folder)
      do {
        // A move fails when a file has appeared there since.
        try FileManager.default.moveItem(at: file, to: target)
        removeFolder(of: file)
        return target
      } catch CocoaError.fileWriteFileExists {
        continue
      }
    }
  }

  /// Deletes a received file nobody wants.
  static func discard(_ file: URL) {
    guard PasteboardUploads.isPastedImageFile(file) else { return }
    try? FileManager.default.removeItem(at: file)
    removeFolder(of: file)
  }

  /// The temporary folder goes with its last file.
  private static func removeFolder(of file: URL) {
    let folder = file.deletingLastPathComponent()
    guard folder.lastPathComponent.hasPrefix(ImageIntakeFolder.prefix) else { return }
    rmdir(folder.path)
  }
}
