import Darwin
import Foundation

/// What a file keeps when Pinax writes a new version of it: its dates and
/// extended attributes, Finder tags included.
struct LocalFileAttributes: Sendable {
  var created: Date?
  var modified: Date?
  var extendedAttributes: [String: Data]

  /// Attributes that describe the old bytes, or that Pinax sets itself.
  static let notCopied: Set<String> = [
    LocalFileWriter.markerName, "com.apple.ResourceFork", "com.apple.decmpfs",
  ]

  static func read(_ url: URL) -> LocalFileAttributes {
    let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
    var attributes: [String: Data] = [:]
    for name in LocalFileWriter.extendedAttributeNames(url) where !notCopied.contains(name) {
      if let value = LocalFileWriter.extendedAttribute(name, of: url) { attributes[name] = value }
    }
    return LocalFileAttributes(
      created: values?.creationDate, modified: values?.contentModificationDate,
      extendedAttributes: attributes)
  }

  /// Sets the attributes on `url`, dates last so nothing moves them after.
  func apply(to url: URL) {
    for (name, value) in extendedAttributes {
      LocalFileWriter.setExtendedAttribute(name, value, on: url)
    }
    var values = URLResourceValues()
    if let created { values.creationDate = created }
    if let modified { values.contentModificationDate = modified }
    var target = url
    try? target.setResourceValues(values)
  }
}

/// Writes files on the person's disk: always a temporary file in the same
/// folder first, then a swap or a move, so a crash midway leaves the
/// original whole.
enum LocalFileWriter {
  /// Set on every copy Pinax writes; a file that has it is skipped as
  /// already compressed. The value is the run's id.
  static let markerName = "tech.gitkeniwo.pinax.compressed"

  /// Writes `data` over `original` through `FileManager.replaceItemAt`, and
  /// gives the result `attributes` and the marker.
  static func replace(
    _ original: URL, with data: Data, attributes: LocalFileAttributes, marker: String?
  ) throws {
    let temporary = try writeTemporary(data, beside: original)
    do {
      try LocalCompressHooks.current.beforeReplace?(temporary)
      _ = try FileManager.default.replaceItemAt(
        original, withItemAt: temporary, backupItemName: nil, options: [.usingNewMetadataOnly])
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw error
    }
    finish(original, attributes: attributes, marker: marker)
  }

  /// Writes `data` as a new file at `destination`, which must not exist.
  static func create(
    _ destination: URL, with data: Data, attributes: LocalFileAttributes, marker: String?
  ) throws {
    let temporary = try writeTemporary(data, beside: destination)
    do {
      try LocalCompressHooks.current.beforeReplace?(temporary)
      try FileManager.default.moveItem(at: temporary, to: destination)
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw error
    }
    finish(destination, attributes: attributes, marker: marker)
  }

  private static func writeTemporary(_ data: Data, beside url: URL) throws -> URL {
    let temporary = url.deletingLastPathComponent()
      .appendingPathComponent(".\(url.lastPathComponent).pinax-\(UUID().uuidString.prefix(8)).tmp")
    try data.write(to: temporary, options: .withoutOverwriting)
    return temporary
  }

  private static func finish(_ url: URL, attributes: LocalFileAttributes, marker: String?) {
    var attributes = attributes
    if let marker { attributes.extendedAttributes[markerName] = Data(marker.utf8) }
    attributes.apply(to: url)
  }

  // MARK: Extended attributes

  static func hasMarker(_ url: URL) -> Bool {
    extendedAttribute(markerName, of: url) != nil
  }

  static func removeMarker(_ url: URL) {
    _ = url.withUnsafeFileSystemRepresentation { path in
      removexattr(path!, markerName, XATTR_NOFOLLOW)
    }
  }

  static func extendedAttributeNames(_ url: URL) -> [String] {
    url.withUnsafeFileSystemRepresentation { path -> [String] in
      guard let path else { return [] }
      let length = listxattr(path, nil, 0, XATTR_NOFOLLOW)
      guard length > 0 else { return [] }
      var buffer = [CChar](repeating: 0, count: length)
      guard listxattr(path, &buffer, length, XATTR_NOFOLLOW) == length else { return [] }
      return buffer.split(separator: 0).map { String(cString: Array($0) + [0]) }
    }
  }

  static func extendedAttribute(_ name: String, of url: URL) -> Data? {
    url.withUnsafeFileSystemRepresentation { path -> Data? in
      guard let path else { return nil }
      let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
      guard length >= 0 else { return nil }
      var data = Data(count: length)
      let read = data.withUnsafeMutableBytes {
        getxattr(path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW)
      }
      return read == length ? data : nil
    }
  }

  static func setExtendedAttribute(_ name: String, _ value: Data, on url: URL) {
    _ = url.withUnsafeFileSystemRepresentation { path in
      value.withUnsafeBytes { setxattr(path!, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
    }
  }
}
