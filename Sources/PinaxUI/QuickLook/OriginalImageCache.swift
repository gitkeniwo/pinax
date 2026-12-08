import CatalogCore
import Foundation

public typealias OriginalImageFetcher = @Sendable (URL) async throws -> Data

public struct OriginalImageRequest: Sendable, Hashable {
  public let sha256: String
  public let sourceURL: URL
  public let filename: String

  public init(sha256: String, sourceURL: URL, filename: String) {
    self.sha256 = sha256
    self.sourceURL = sourceURL
    self.filename = filename
  }

  var fileExtension: String {
    let filenameExtension = (filename as NSString).pathExtension
    let candidate = filenameExtension.isEmpty ? sourceURL.pathExtension : filenameExtension
    let safe = candidate.lowercased().filter { $0.isLetter || $0.isNumber }
    return safe.isEmpty ? "image" : safe
  }

  var cachePathComponent: String {
    "\(sha256.prefix(2))/\(sha256)/original.\(fileExtension)"
  }
}

/// A bounded, disposable cache for original image bytes used only by Quick Look.
/// Its LRU timestamp lives on the cache files themselves; no cache bytes or
/// bookkeeping ever enter the catalog.
public actor OriginalImageCache {
  public static let defaultCapacity: Int64 = 1_073_741_824

  private struct CacheEntry {
    let url: URL
    let size: Int64
    var lastAccess: Date
  }

  private let directory: URL
  private let fetcher: OriginalImageFetcher
  private let capacity: Int64
  private var index: [String: CacheEntry]?
  private var totalBytes: Int64 = 0
  private(set) var directoryScanCount = 0

  public init(
    cacheDirectory: URL? = nil,
    capacity: Int64 = OriginalImageCache.defaultCapacity,
    fetcher: OriginalImageFetcher? = nil
  ) {
    let base =
      cacheDirectory
      ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("tech.gitkeniwo.pinax/originals", isDirectory: true)
    self.directory =
      base ?? FileManager.default.temporaryDirectory.appendingPathComponent("pinax-originals")
    self.capacity = max(0, capacity)
    self.fetcher = fetcher ?? Self.defaultFetcher
  }

  public static let defaultFetcher: OriginalImageFetcher = { url in
    let (data, response) = try await PinaxHTTP.session.data(from: url)
    return try RemoteImageStatusError.check(data, response)
  }

  public nonisolated func fileURL(for request: OriginalImageRequest) -> URL {
    directory.appendingPathComponent(request.cachePathComponent)
  }

  public func cachedFile(for request: OriginalImageRequest) -> URL? {
    let url = fileURL(for: request)
    guard FileManager.default.fileExists(atPath: url.path) else {
      removeFromIndex(path: url.path)
      return nil
    }
    let now = Date()
    touch(url, date: now)
    if index != nil {
      let key = url.standardizedFileURL.path
      if var existing = index?[key] {
        existing.lastAccess = now
        index?[key] = existing
      } else if let size = Self.fileSize(at: url) {
        index?[key] = CacheEntry(url: url, size: size, lastAccess: now)
        totalBytes += size
      }
    }
    return url
  }

  public func file(for request: OriginalImageRequest) async throws -> URL {
    if let hit = cachedFile(for: request) { return hit }
    try Task.checkCancellation()
    let data = try await fetcher(request.sourceURL)
    try Task.checkCancellation()

    let destination = fileURL(for: request)
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: destination, options: .atomic)
    do {
      try Task.checkCancellation()
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
    let now = Date()
    touch(destination, date: now)
    ensureIndexLoaded()
    recordEntry(url: destination, size: Int64(data.count), lastAccess: now)
    evictIfNeeded(protecting: destination)
    return destination
  }

  /// A permanently deleted image: its folder goes.
  public func forget(sha256: String) {
    try? FileManager.default.removeItem(
      at: directory.appendingPathComponent("\(sha256.prefix(2))/\(sha256)", isDirectory: true))
    if var current = index {
      let keys = current.keys.filter { key in
        URL(fileURLWithPath: key).deletingLastPathComponent().lastPathComponent == sha256
      }
      for key in keys {
        if let removed = current.removeValue(forKey: key) {
          totalBytes = max(0, totalBytes - removed.size)
        }
      }
      index = current
    }
  }

  public func totalByteCount() -> Int64 {
    ensureIndexLoaded()
    return totalBytes
  }

  private func touch(_ url: URL, date: Date = Date()) {
    try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
  }

  private func ensureIndexLoaded() {
    guard index == nil else { return }
    directoryScanCount += 1
    var loaded: [String: CacheEntry] = [:]
    var total: Int64 = 0
    for entry in cacheEntries() {
      let key = entry.url.standardizedFileURL.path
      loaded[key] = CacheEntry(url: entry.url, size: entry.size, lastAccess: entry.date)
      total += entry.size
    }
    index = loaded
    totalBytes = total
  }

  private func recordEntry(url: URL, size: Int64, lastAccess: Date) {
    let key = url.standardizedFileURL.path
    if let previous = index?[key] {
      totalBytes = max(0, totalBytes - previous.size)
    }
    index?[key] = CacheEntry(url: url, size: size, lastAccess: lastAccess)
    totalBytes += size
  }

  private func removeFromIndex(path: String) {
    let key = URL(fileURLWithPath: path).standardizedFileURL.path
    guard let removed = index?.removeValue(forKey: key) else { return }
    totalBytes = max(0, totalBytes - removed.size)
  }

  private static func fileSize(at url: URL) -> Int64? {
    let values = try? url.resourceValues(forKeys: [.fileSizeKey])
    return values?.fileSize.map(Int64.init)
  }

  private func evictIfNeeded(protecting protectedURL: URL) {
    guard totalBytes > capacity, var current = index else { return }
    let protectedKey = protectedURL.standardizedFileURL.path
    let sorted = current.filter { $0.key != protectedKey }
      .sorted { $0.value.lastAccess < $1.value.lastAccess }
    for (key, entry) in sorted where totalBytes > capacity {
      do {
        try FileManager.default.removeItem(at: entry.url)
        current.removeValue(forKey: key)
        totalBytes = max(0, totalBytes - entry.size)
      } catch let error as CocoaError where error.code == .fileNoSuchFile {
        current.removeValue(forKey: key)
        totalBytes = max(0, totalBytes - entry.size)
      } catch {}
    }
    index = current
  }

  private func cacheEntries() -> [(url: URL, size: Int64, date: Date)] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
    guard
      let enumerator = FileManager.default.enumerator(
        at: directory, includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles])
    else { return [] }

    return enumerator.compactMap { value in
      guard let url = value as? URL,
        let values = try? url.resourceValues(forKeys: keys),
        values.isRegularFile == true
      else { return nil }
      return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
    }
  }
}
