import Foundation
import GRDB

/// Two domains that are one once a default port counts as no port. Nothing
/// is merged: which one to keep is not Pinax's to choose.
public struct DomainKeyCollisionError: Error, Equatable, LocalizedError, CustomStringConvertible {
  /// The two rows, each as `domain row ID (backend 'slug', role, URL)`.
  public let first: String
  public let second: String

  public var description: String {
    "These two domains are the same one, because a default port is the same as no port: "
      + "\(first) and \(second). Pinax does not merge them; the catalog was left as it was."
  }

  public var errorDescription: String? { description }
}

/// Rewrites `domain.match_key` so a scheme's default port counts as no port.
///
/// This is the `v8_domain_default_port` migration, and a backup written
/// before it is restored through it too. Do not change what it does: a
/// change of rule is a new migration with its own function. That is why it
/// works from the keys already stored instead of calling `DomainKey`.
enum DomainPortRekey {
  static func run(_ db: GRDB.Database) throws {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT d.id, d.url_prefix, d.match_key, d.role, b.slug
        FROM domain d LEFT JOIN backend b ON b.id = d.backend_id ORDER BY d.id
        """)
    var seen: [String: String] = [:]
    var changes: [(id: Int64, key: String)] = []
    for row in rows {
      let id: Int64 = row["id"]
      let stored: String = row["match_key"]
      let key = withoutDefaultPort(stored)
      let name =
        "domain row \(id) (backend '\(row["slug"] as String? ?? "?")', "
        + "\(row["role"] as String), \(row["url_prefix"] as String))"
      if let other = seen[key] {
        throw DomainKeyCollisionError(first: other, second: name)
      }
      seen[key] = name
      if key != stored {
        changes.append((id, key))
      }
    }
    // No two final keys are equal, so no update can hit another row's.
    for change in changes {
      try db.execute(
        sql: "UPDATE domain SET match_key = ? WHERE id = ?",
        arguments: [change.key, change.id])
    }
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
