import Foundation
import GRDB

/// Two backends' domains that are one once a default port counts as no port.
/// Nothing is merged: which backend keeps it is not Pinax's to choose.
public struct DomainKeyCollisionError: Error, Equatable, LocalizedError, CustomStringConvertible {
  /// The two rows, each as `domain row ID (backend 'slug', role, URL)`.
  public let first: String
  public let second: String

  public var description: String {
    "These domains of two backends are the same one, because a default port is the same as "
      + "no port: \(first) and \(second). Pinax does not merge domains of different backends; "
      + "the catalog was left as it was."
  }

  public var errorDescription: String? { description }
}

/// Rewrites `domain.match_key` so a scheme's default port counts as no port.
///
/// Rows of one backend that become the same domain are merged: its current
/// domain stays, or else the old domain with the lowest `old_order`. The row
/// that stays is only re-keyed, and the prefix history is left as it is.
///
/// This is the `v8_domain_default_port` migration, and a backup written
/// before it is restored through it too. Do not change what it does: a
/// change of rule is a new migration with its own function. That is why it
/// works from the keys already stored instead of calling `DomainKey`.
enum DomainPortRekey {
  private struct Candidate {
    let id: Int64
    let backendID: Int64
    let name: String
  }

  /// The number of rows merged away. Nothing is written when it throws.
  @discardableResult
  static func run(_ db: GRDB.Database) throws -> Int {
    // In the order of preference, so the first row of a key is the one kept.
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT d.id, d.backend_id, d.url_prefix, d.match_key, d.role, b.slug
        FROM domain d LEFT JOIN backend b ON b.id = d.backend_id
        ORDER BY d.role <> 'current', d.old_order IS NULL, d.old_order, d.id
        """)
    var kept: [String: Candidate] = [:]
    var changes: [(id: Int64, key: String)] = []
    var merged: [Int64] = []
    for row in rows {
      let id: Int64 = row["id"]
      let stored: String = row["match_key"]
      let candidate = Candidate(
        id: id, backendID: row["backend_id"],
        name: "domain row \(id) (backend '\(row["slug"] as String? ?? "?")', "
          + "\(row["role"] as String), \(row["url_prefix"] as String))")
      let key = withoutDefaultPort(stored)
      if let other = kept[key] {
        guard other.backendID == candidate.backendID else {
          let pair = [other, candidate].sorted { $0.id < $1.id }
          throw DomainKeyCollisionError(first: pair[0].name, second: pair[1].name)
        }
        merged.append(id)
        continue
      }
      kept[key] = candidate
      if key != stored {
        changes.append((id, key))
      }
    }
    // Merged rows go first: one may hold the key its survivor is to get.
    for id in merged {
      try db.execute(sql: "DELETE FROM domain WHERE id = ?", arguments: [id])
    }
    for change in changes {
      try db.execute(
        sql: "UPDATE domain SET match_key = ? WHERE id = ?",
        arguments: [change.key, change.id])
    }
    return merged.count
  }

  /// `key` already has a lowercase origin and no trailing slash.
  private static func withoutDefaultPort(_ key: String) -> String {
    guard let separator = key.range(of: "://") else { return key }
    let port: Int
    switch key[..<separator.lowerBound] {
    case "http": port = 80
    case "https": port = 443
    default: return key
    }
    let end = key[separator.upperBound...].firstIndex(of: "/") ?? key.endIndex
    guard let colon = key[separator.upperBound..<end].lastIndex(of: ":") else { return key }
    let digits = key[key.index(after: colon)..<end]
    guard digits.allSatisfy({ ("0"..."9").contains($0) }), Int(digits) == port else { return key }
    return String(key[..<colon]) + key[end...]
  }
}
