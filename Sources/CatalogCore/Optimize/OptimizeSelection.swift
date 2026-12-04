import Foundation
import GRDB

/// A count of objects and their size.
public struct OptimizeTotals: Codable, Equatable, Sendable {
  public var images: Int
  public var bytes: Int64

  public init(images: Int = 0, bytes: Int64 = 0) {
    self.images = images
    self.bytes = bytes
  }

  mutating func add(_ size: Int64) {
    images += 1
    bytes += size
  }
}

/// A one-level directory prefix suggestion with the count of active JPEG and
/// PNG images beneath it.
public struct OptimizePrefixCompletion: Equatable, Sendable {
  public let prefix: String
  public let count: Int

  public init(prefix: String, count: Int) {
    self.prefix = prefix
    self.count = count
  }
}

/// A backend's active assets under a key prefix and, optionally, with one of a
/// set of file names, a key that matches one of a set of globs, and one of a
/// set of asset IDs.
public struct OptimizeSelection: Sendable {
  /// The JPEG rows, in asset-id order.
  public let images: [Asset]
  /// PNG rows that match, which are left alone.
  public let png: OptimizeTotals
  /// Matching rows of every other type, also left alone.
  public let other: OptimizeTotals

  public var totals: OptimizeTotals {
    OptimizeTotals(images: images.count, bytes: images.reduce(0) { $0 + $1.byteSize })
  }

  /// The part of a key after its last `/`.
  public static func name(of key: String) -> String {
    key.lastIndex(of: "/").map { String(key[key.index(after: $0)...]) } ?? key
  }

  /// Up to the first two directory components of a key, ending with `/`, or
  /// `"(root)"` when the key has no directory component.
  public static func folder(of key: String) -> String {
    let parts = key.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count > 1 else { return "(root)" }
    let dirs = parts.dropLast().prefix(2)
    return dirs.joined(separator: "/") + "/"
  }

  /// Lists next-level directory prefixes under `prefix` for active JPEG and
  /// PNG assets on `backendID`, ordered by image count descending. An empty
  /// `prefix` lists first-level folders; a partial segment matches folders
  /// starting with `prefix`.
  public static func prefixCompletions(
    backendID: Int64, prefix: String, in database: CatalogDatabasePool
  ) throws -> [OptimizePrefixCompletion] {
    let keys: [String] = try database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT key FROM asset
          WHERE backend_id = ?
            AND state = ?
            AND mime IN ('image/jpeg', 'image/png')
          """,
        arguments: [backendID, AssetState.active.rawValue]
      )
    }
    let base: String
    if let lastSlash = prefix.lastIndex(of: "/") {
      base = String(prefix[...lastSlash])
    } else {
      base = ""
    }
    let baseBytes = Array(base.utf8)
    let prefixBytes = Array(prefix.utf8)
    var counts: [String: Int] = [:]
    for key in keys {
      let keyBytes = Array(key.utf8)
      guard keyBytes.starts(with: prefixBytes) else { continue }
      let remainder = key[key.utf8.index(key.startIndex, offsetBy: baseBytes.count)...]
      guard let nextSlash = remainder.firstIndex(of: "/") else { continue }
      let candidate = base + String(remainder[...nextSlash])
      counts[candidate, default: 0] += 1
    }
    return counts.map { OptimizePrefixCompletion(prefix: $0.key, count: $0.value) }
      .sorted { lhs, rhs in
        if lhs.count != rhs.count { return lhs.count > rhs.count }
        return lhs.prefix < rhs.prefix
      }
  }

  /// Keys are compared byte for byte, as the bucket does: case matters, and
  /// so does how a character is composed. A row has to pass the prefix, the
  /// names, the globs and the asset IDs: an empty `names` keeps every name, an
  /// empty `matches` every key, an empty `assetIDs` every ID, and any one entry
  /// of a list is enough. A glob covers the whole key, not what follows the
  /// prefix.
  ///
  /// - Throws: `KeyGlobError` for a bad pattern in `matches`.
  public static func read(
    backendID: Int64, prefix: String, names: [String], matches: [String] = [],
    assetIDs: [Int64] = [], in database: CatalogDatabasePool
  ) throws -> OptimizeSelection {
    let globs = try matches.map(KeyGlob.init)
    let rows = try database.read { db in
      try Asset
        .filter(Column("backend_id") == backendID && Column("state") == AssetState.active.rawValue)
        .order(Column("id"))
        .fetchAll(db)
    }
    let wanted = Set(names.map { Data($0.utf8) })
    let wantedIDs = Set(assetIDs)
    var images: [Asset] = []
    var png = OptimizeTotals()
    var other = OptimizeTotals()
    for asset in rows where asset.key.utf8.starts(with: prefix.utf8) {
      if !wantedIDs.isEmpty, !(asset.id.map(wantedIDs.contains) ?? false) { continue }
      if !wanted.isEmpty, !wanted.contains(Data(name(of: asset.key).utf8)) { continue }
      if !globs.isEmpty, !globs.contains(where: { $0.matches(asset.key) }) { continue }
      switch asset.mime {
      case "image/jpeg": images.append(asset)
      case "image/png": png.add(asset.byteSize)
      default: other.add(asset.byteSize)
      }
    }
    return OptimizeSelection(images: images, png: png, other: other)
  }

  /// `count` of the images in an order that depends only on `seed` and the
  /// selection; all of them when `count` is nil or too large.
  public func sample(_ count: Int?, seed: UInt64) -> [Asset] {
    var pool = images
    let wanted = max(0, min(count ?? pool.count, pool.count))
    // SplitMix64 and a partial Fisher-Yates shuffle, written out so that a
    // seed keeps naming the same sample across Swift versions.
    var state = seed
    for index in 0..<wanted {
      state &+= 0x9E37_79B9_7F4A_7C15
      var value = state
      value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
      value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
      value ^= value >> 31
      pool.swapAt(index, index + Int(value % UInt64(pool.count - index)))
    }
    return Array(pool.prefix(wanted))
  }
}
