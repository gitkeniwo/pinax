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

/// A format Optimize can rewrite in place. An object keeps its format: a
/// JPEG stays a JPEG and a PNG stays a PNG, at the same key.
public enum OptimizeFormat: String, Codable, CaseIterable, Comparable, Sendable {
  case jpeg
  case png

  public var mime: String {
    switch self {
    case .jpeg: return "image/jpeg"
    case .png: return "image/png"
    }
  }

  /// "JPEG", "PNG".
  public var label: String { rawValue.uppercased() }

  public init?(mime: String) {
    guard let format = Self.allCases.first(where: { $0.mime == mime }) else { return nil }
    self = format
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
  }
}

/// A backend's active assets under a key prefix and, optionally, with one of a
/// set of file names, a key that matches one of a set of globs, and one of a
/// set of asset IDs.
public struct OptimizeSelection: Sendable {
  /// The JPEG and PNG rows of the chosen formats, in asset-id order.
  public let images: [Asset]
  /// PNG rows that match but are left out by the chosen formats.
  public let png: OptimizeTotals
  /// Matching rows of every other type, a JPEG left out by the chosen
  /// formats included.
  public let other: OptimizeTotals
  /// Matching rows that are left alone, by `formatName(mime:)`: "gif",
  /// "webp", and "png" or "jpeg" when that format is left out.
  public let notIncluded: [String: OptimizeTotals]

  public init(
    images: [Asset], png: OptimizeTotals = OptimizeTotals(),
    other: OptimizeTotals = OptimizeTotals(), notIncluded: [String: OptimizeTotals] = [:]
  ) {
    self.images = images
    self.png = png
    self.other = other
    self.notIncluded = notIncluded
  }

  public var totals: OptimizeTotals {
    OptimizeTotals(images: images.count, bytes: images.reduce(0) { $0 + $1.byteSize })
  }

  /// The selected images of one format.
  public func totals(of format: OptimizeFormat) -> OptimizeTotals {
    var totals = OptimizeTotals()
    for asset in images where asset.mime == format.mime { totals.add(asset.byteSize) }
    return totals
  }

  /// A short, lowercased name for a media type: "gif", "webp", "svg".
  public static func formatName(mime: String) -> String {
    let lowered = mime.lowercased()
    guard let slash = lowered.firstIndex(of: "/") else { return lowered.isEmpty ? "other" : lowered }
    var subtype = String(lowered[lowered.index(after: slash)...])
    if let plus = subtype.firstIndex(of: "+") { subtype = String(subtype[..<plus]) }
    if subtype.hasPrefix("x-") { subtype.removeFirst(2) }
    return subtype.isEmpty ? "other" : subtype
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
    let prefixUpper = prefix.isEmpty ? nil : utf8PrefixUpperBound(prefix)
    let keys: [String] = try database.read { db in
      var sql = """
        SELECT key FROM asset
        WHERE backend_id = ?
          AND state = ?
          AND mime IN ('image/jpeg', 'image/png')
        """
      var arguments: [DatabaseValueConvertible] = [backendID, AssetState.active.rawValue]
      if !prefix.isEmpty {
        sql += "\n          AND key >= ?"
        arguments.append(prefix)
        if let prefixUpper {
          sql += " AND key < ?"
          arguments.append(prefixUpper)
        }
      }
      return try String.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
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
  /// prefix. Only `formats` are selected; the rest are counted.
  ///
  /// - Throws: `KeyGlobError` for a bad pattern in `matches`.
  public static func read(
    backendID: Int64, prefix: String, names: [String], matches: [String] = [],
    assetIDs: [Int64] = [], formats: Set<OptimizeFormat> = Set(OptimizeFormat.allCases),
    in database: CatalogDatabasePool
  ) throws -> OptimizeSelection {
    let globs = try matches.map(KeyGlob.init)
    let prefixUpper = prefix.isEmpty ? nil : utf8PrefixUpperBound(prefix)
    let rows: [Asset] = try database.read { db in
      var prefixClause = ""
      var prefixArgs: [DatabaseValueConvertible] = []
      if !prefix.isEmpty {
        prefixClause = " AND key >= ?"
        prefixArgs.append(prefix)
        if let prefixUpper {
          prefixClause += " AND key < ?"
          prefixArgs.append(prefixUpper)
        }
      }
      if assetIDs.isEmpty {
        return try Asset.fetchAll(
          db,
          sql: """
            SELECT * FROM asset
            WHERE backend_id = ?
              AND state = ?\(prefixClause)
            ORDER BY id
            """,
          arguments: StatementArguments([backendID, AssetState.active.rawValue] + prefixArgs))
      } else {
        let uniqueIDs = Array(Set(assetIDs)).sorted()
        var collected: [Asset] = []
        collected.reserveCapacity(uniqueIDs.count)
        try CatalogAssets.forEachIDChunk(uniqueIDs) { chunk, placeholders in
          var args: [DatabaseValueConvertible] = [backendID, AssetState.active.rawValue]
          args.append(contentsOf: chunk)
          args.append(contentsOf: prefixArgs)
          let chunkRows = try Asset.fetchAll(
            db,
            sql: """
              SELECT * FROM asset
              WHERE backend_id = ?
                AND state = ?
                AND id IN (\(placeholders))\(prefixClause)
              ORDER BY id
              """,
            arguments: StatementArguments(args))
          collected.append(contentsOf: chunkRows)
        }
        return collected
      }
    }
    let wantedNames = Set(names.map { Array($0.utf8) })
    let prefixBytes = Array(prefix.utf8)
    var images: [Asset] = []
    var png = OptimizeTotals()
    var other = OptimizeTotals()
    var notIncluded: [String: OptimizeTotals] = [:]
    for asset in rows where asset.key.utf8.starts(with: prefixBytes) {
      if !wantedNames.isEmpty, !wantedNames.contains(nameUTF8Bytes(of: asset.key)) { continue }
      if !globs.isEmpty, !globs.contains(where: { $0.matches(asset.key) }) { continue }
      let format = OptimizeFormat(mime: asset.mime)
      if let format, formats.contains(format) {
        images.append(asset)
        continue
      }
      notIncluded[formatName(mime: asset.mime), default: OptimizeTotals()].add(asset.byteSize)
      if format == .png {
        png.add(asset.byteSize)
      } else {
        other.add(asset.byteSize)
      }
    }
    return OptimizeSelection(images: images, png: png, other: other, notIncluded: notIncluded)
  }

  private static func nameUTF8Bytes(of key: String) -> [UInt8] {
    let bytes = Array(key.utf8)
    if let lastSlash = bytes.lastIndex(of: UInt8(ascii: "/")) {
      return Array(bytes[(lastSlash + 1)...])
    }
    return bytes
  }

  /// Computes the tightest valid UTF-8 exclusive upper bound for `prefix` so
  /// `key >= prefix AND key < upper` filters strictly in SQLite's BINARY index.
  private static func utf8PrefixUpperBound(_ prefix: String) -> String? {
    var scalars = Array(prefix.unicodeScalars)
    while let last = scalars.popLast() {
      let nextValue: UInt32
      if last.value == 0xD7FF {
        nextValue = 0xE000
      } else if last.value < 0x10FFFF {
        nextValue = last.value + 1
      } else {
        continue
      }
      if let nextScalar = UnicodeScalar(nextValue) {
        scalars.append(nextScalar)
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
      }
    }
    return nil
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
