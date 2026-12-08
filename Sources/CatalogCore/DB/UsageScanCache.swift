import Foundation

/// Standalone file-system sidecar cache for `UsageScanner`, stored under
/// `~/Library/Caches/tech.gitkeniwo.pinax/scan-cache/` (never in SQLite).
///
/// Each entry records raw `(line, rawURL)` extractions per source file keyed by
/// `(mtimeSec, mtimeNsec, byteSize, inode)` so domain/backend filtering (`keeps`)
/// always runs live against current catalog domains.
struct UsageScanCache: Sendable {
  struct CachedURL: Equatable, Sendable {
    let line: Int
    let rawURL: String
  }

  struct CachedFileEntry: Equatable, Sendable {
    let mtimeSec: Int64
    let mtimeNsec: Int64
    let byteSize: Int64
    let inode: UInt64
    let skipped: Bool
    let urls: [CachedURL]

    func matches(mtimeSec: Int64, mtimeNsec: Int64, byteSize: Int64, inode: UInt64) -> Bool {
      self.mtimeSec == mtimeSec
        && self.mtimeNsec == mtimeNsec
        && self.byteSize == byteSize
        && self.inode == inode
    }
  }

  static let formatVersion = "1"
  private static let magic: [UInt8] = [0x50, 0x58, 0x53, 0x43]  // "PXSC"
  private static let binaryVersion: UInt32 = 1

  var entries: [String: CachedFileEntry]

  init(entries: [String: CachedFileEntry] = [:]) {
    self.entries = entries
  }

  @TaskLocal static var testingCacheDirectory: URL?

  /// Resolves the cache directory, or returns `nil` when disabled via
  /// `PINAX_SCAN_CACHE_DIR=off` / `0`.
  static func cacheDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    if let override = testingCacheDirectory {
      return override
    }
    if let configured = environment["PINAX_SCAN_CACHE_DIR"] {
      let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed == "off" || trimmed == "0" {
        return nil
      }
      if !trimmed.isEmpty {
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
      }
    }
    return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("tech.gitkeniwo.pinax/scan-cache", isDirectory: true)
  }

  static func cacheKey(
    sourceRootPath: String,
    include: [String],
    exclude: [String]
  ) -> String {
    let canonicalRoot = DBLocation.realPath(of: sourceRootPath)
    let sortedInclude = include.sorted().joined(separator: "\u{001F}")
    let sortedExclude = exclude.sorted().joined(separator: "\u{001F}")
    let payload = "\(canonicalRoot)\0\(sortedInclude)\0\(sortedExclude)\0\(formatVersion)"
    return Hashing.sha256(of: Data(payload.utf8))
  }

  static func cacheFileURL(
    sourceRootPath: String,
    include: [String],
    exclude: [String],
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    guard let dir = cacheDirectory(environment: environment) else { return nil }
    let key = cacheKey(sourceRootPath: sourceRootPath, include: include, exclude: exclude)
    return dir.appendingPathComponent("\(key).bin", isDirectory: false)
  }

  static func load(from fileURL: URL) -> UsageScanCache {
    guard let data = try? Data(contentsOf: fileURL),
      let decoded = decode(data)
    else {
      return UsageScanCache()
    }
    return decoded
  }

  func save(to fileURL: URL) {
    let dir = fileURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = encode()
    try? data.write(to: fileURL, options: .atomic)
  }

  // MARK: - Binary Serialization

  func encode() -> Data {
    var buffer = Data()
    buffer.reserveCapacity(16 + entries.count * 48)
    buffer.append(contentsOf: Self.magic)
    appendUInt32(Self.binaryVersion, to: &buffer)
    appendUInt32(UInt32(entries.count), to: &buffer)

    for relativePath in entries.keys.sorted() {
      guard let entry = entries[relativePath] else { continue }
      appendString(relativePath, to: &buffer)
      appendInt64(entry.mtimeSec, to: &buffer)
      appendInt64(entry.mtimeNsec, to: &buffer)
      appendInt64(entry.byteSize, to: &buffer)
      appendUInt64(entry.inode, to: &buffer)
      buffer.append(entry.skipped ? 1 : 0)
      appendUInt32(UInt32(entry.urls.count), to: &buffer)
      for item in entry.urls {
        appendUInt32(UInt32(clamping: max(0, item.line)), to: &buffer)
        appendString(item.rawURL, to: &buffer)
      }
    }
    return buffer
  }

  static func decode(_ data: Data) -> UsageScanCache? {
    return data.withUnsafeBytes { raw -> UsageScanCache? in
      guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
      let count = raw.count
      var cursor = 0

      func readBytes(_ n: Int) -> UnsafeBufferPointer<UInt8>? {
        guard n >= 0, cursor <= count - n else { return nil }
        let slice = UnsafeBufferPointer(start: base.advanced(by: cursor), count: n)
        cursor += n
        return slice
      }

      func readUInt8() -> UInt8? {
        guard cursor < count else { return nil }
        let val = base[cursor]
        cursor += 1
        return val
      }

      func readUInt32() -> UInt32? {
        guard let slice = readBytes(4) else { return nil }
        var val: UInt32 = 0
        for i in 0..<4 { val |= UInt32(slice[i]) << (i * 8) }
        return val
      }

      func readUInt64() -> UInt64? {
        guard let slice = readBytes(8) else { return nil }
        var val: UInt64 = 0
        for i in 0..<8 { val |= UInt64(slice[i]) << (i * 8) }
        return val
      }

      func readInt64() -> Int64? {
        readUInt64().map { Int64(bitPattern: $0) }
      }

      func readString() -> String? {
        guard let len = readUInt32() else { return nil }
        guard len <= 16 * 1024 * 1024, let slice = readBytes(Int(len)) else { return nil }
        return String(bytes: slice, encoding: .utf8)
      }

      guard let magicBytes = readBytes(4), magicBytes.elementsEqual(Self.magic),
        let version = readUInt32(), version == Self.binaryVersion,
        let entryCount = readUInt32()
      else { return nil }

      var entries: [String: CachedFileEntry] = [:]
      entries.reserveCapacity(min(Int(entryCount), 65_536))

      for _ in 0..<entryCount {
        guard let path = readString(),
          let mtimeSec = readInt64(),
          let mtimeNsec = readInt64(),
          let byteSize = readInt64(),
          let inode = readUInt64(),
          let skippedByte = readUInt8(),
          skippedByte == 0 || skippedByte == 1,
          let urlCount = readUInt32()
        else { return nil }

        var urls: [CachedURL] = []
        urls.reserveCapacity(min(Int(urlCount), 4096))
        for _ in 0..<urlCount {
          guard let line = readUInt32(), let rawURL = readString() else { return nil }
          urls.append(CachedURL(line: Int(line), rawURL: rawURL))
        }
        entries[path] = CachedFileEntry(
          mtimeSec: mtimeSec,
          mtimeNsec: mtimeNsec,
          byteSize: byteSize,
          inode: inode,
          skipped: skippedByte == 1,
          urls: urls)
      }

      guard cursor == count else { return nil }
      return UsageScanCache(entries: entries)
    }
  }

  private func appendUInt32(_ value: UInt32, to data: inout Data) {
    var le = value.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }

  private func appendUInt64(_ value: UInt64, to data: inout Data) {
    var le = value.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }

  private func appendInt64(_ value: Int64, to data: inout Data) {
    appendUInt64(UInt64(bitPattern: value), to: &data)
  }

  private func appendString(_ value: String, to data: inout Data) {
    let utf8 = value.utf8
    appendUInt32(UInt32(utf8.count), to: &data)
    data.append(contentsOf: utf8)
  }
}
