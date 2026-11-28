import Foundation
import GRDB

/// Fills the `domain` table from `backend.url_prefix` and
/// `backend_prefix_history`.
///
/// This is part of the `v7_domain` migration, and a backup written before it
/// is restored through it too. Do not change what it does: a change of rule
/// is a new migration with its own function. That is why it keeps its own
/// copy of the match-key rule instead of calling `DomainKey`.
public enum DomainBackfill {
  /// Adds the rows the old columns describe, skipping every domain that
  /// already has one, so it can run over a partly filled table. Never fails
  /// on what the old columns hold: a prefix that is empty, repeated, or
  /// already another backend's is left out.
  public static func run(_ db: GRDB.Database) throws {
    let history = try Row.fetchAll(
      db,
      sql: """
        SELECT id, backend_id, url_prefix, retired_at FROM backend_prefix_history ORDER BY id
        """)
    // Every current prefix first: it wins over any retired spelling of it.
    for backend in try Row.fetchAll(
      db, sql: "SELECT id, url_prefix, created_at FROM backend ORDER BY id")
    {
      let backendID: Int64 = backend["id"]
      let prefix: String = backend["url_prefix"]
      guard let key = matchKey(prefix), try !exists(key, db),
        try !hasCurrent(backendID, db)
      else { continue }
      // A current domain the history already names was an old domain once;
      // it goes back to that place in the list when it is retired again.
      let firstRetired: Int64? = history.first {
        ($0["backend_id"] as Int64) == backendID && matchKey($0["url_prefix"]) == key
      }.map { $0["id"] }
      try db.execute(
        sql: """
          INSERT INTO domain (backend_id, url_prefix, match_key, role, added_at, old_order)
          VALUES (?, ?, ?, 'current', ?, ?)
          """,
        arguments: [backendID, prefix, key, backend["created_at"] as String, firstRetired])
    }
    for row in history {
      let prefix: String = row["url_prefix"]
      guard let key = matchKey(prefix), try !exists(key, db) else { continue }
      let retiredAt: String = row["retired_at"]
      try db.execute(
        sql: """
          INSERT INTO domain
            (backend_id, url_prefix, match_key, role, added_at, retired_at, old_order)
          VALUES (?, ?, ?, 'old', ?, ?, ?)
          """,
        arguments: [
          row["backend_id"] as Int64, prefix, key, retiredAt, retiredAt, row["id"] as Int64,
        ])
    }
  }

  /// Scheme and host without ASCII case, the path exactly, no trailing slash.
  private static func matchKey(_ prefix: String) -> String? {
    var value = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    while value.last == "/" { value.removeLast() }
    guard !value.isEmpty else { return nil }
    var origin = 0
    if let separator = value.range(of: "://") {
      let end = value[separator.upperBound...].firstIndex(of: "/") ?? value.endIndex
      origin = value.utf8.distance(from: value.startIndex, to: end)
    }
    var bytes = Array(value.utf8)
    for offset in 0..<origin where (65...90).contains(bytes[offset]) {
      bytes[offset] += 32
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func exists(_ key: String, _ db: GRDB.Database) throws -> Bool {
    try Bool.fetchOne(
      db, sql: "SELECT EXISTS (SELECT 1 FROM domain WHERE match_key = ?)", arguments: [key])
      ?? false
  }

  private static func hasCurrent(_ backendID: Int64, _ db: GRDB.Database) throws -> Bool {
    try Bool.fetchOne(
      db,
      sql: "SELECT EXISTS (SELECT 1 FROM domain WHERE backend_id = ? AND role = 'current')",
      arguments: [backendID]) ?? false
  }
}
