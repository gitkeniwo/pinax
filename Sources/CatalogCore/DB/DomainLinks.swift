import Foundation
import GRDB

/// The one rule for "a link on a domain", shared
/// by every count (Settings' Domains, Projects' Links use, Usage's domain
/// menu, the move sheet's projects) and by the rewrite engine's prefix
/// rules: a raw URL of a project's latest scan that starts with the prefix
/// and `/`, scheme and host ignoring case, the path as stored. In the
/// catalog or not, it counts.
public enum DomainLinks {
  /// `url` sits under `prefix` + `/` — `RewriteRule.prefix`'s own test.
  public static func isUnder(_ url: String, prefix: String) -> Bool {
    RewriteRules.isUnder(url, prefix: RewriteRules.trimmingTrailingSlashes(prefix))
  }

  /// The SQL form of `isUnder` on `column`: the rule itself, as
  /// `sqlFunction`, so a count can never disagree with a rewrite.
  static func condition(_ column: String, prefix: String) -> (sql: String, arguments: StatementArguments) {
    ("\(sqlFunction.name)(\(column), ?)", [RewriteRules.trimmingTrailingSlashes(prefix)])
  }

  /// `pinax_url_under(url, prefix)`; `prefix` has no trailing `/`. Every
  /// connection `Database.open` makes has it.
  static let sqlFunction = DatabaseFunction("pinax_url_under", argumentCount: 2, pure: true) {
    values in
    guard let url = String.fromDatabaseValue(values[0]),
      let prefix = String.fromDatabaseValue(values[1])
    else { return false }
    return RewriteRules.isUnder(url, prefix: prefix)
  }

  /// Links under each prefix, in every project or in `project` only.
  public static func counts(
    prefixes: [String], project: String? = nil, in database: DatabasePool
  ) throws -> [String: Int] {
    try database.read { db in try counts(prefixes: prefixes, project: project, db: db) }
  }

  static func counts(prefixes: [String], project: String?, db: GRDB.Database) throws -> [String: Int] {
    var result: [String: Int] = [:]
    for prefix in prefixes where result[prefix] == nil {
      let match = condition("u.raw_url", prefix: prefix)
      var sql = """
        SELECT COUNT(*) FROM usage u JOIN project p ON p.id = u.project_id
        WHERE u.last_scan_id = p.last_scan_id AND \(match.sql)
        """
      var arguments = match.arguments
      if let project {
        sql += " AND p.slug = ?"
        arguments += [project]
      }
      result[prefix] = try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0
    }
    return result
  }

  /// Links under any of `prefixes`, by project slug; projects with none
  /// are left out.
  public static func countsByProject(prefixes: [String], in database: DatabasePool) throws -> [String: Int] {
    guard !prefixes.isEmpty else { return [:] }
    let matches = prefixes.map { condition("u.raw_url", prefix: $0) }
    var arguments: StatementArguments = []
    for match in matches { arguments += match.arguments }
    return try database.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT p.slug AS slug, COUNT(*) AS links FROM usage u JOIN project p ON p.id = u.project_id
          WHERE u.last_scan_id = p.last_scan_id AND (\(matches.map(\.sql).joined(separator: " OR ")))
          GROUP BY p.slug
          """,
        arguments: arguments)
      return Dictionary(uniqueKeysWithValues: rows.map { ($0["slug"] as String, $0["links"] as Int) })
    }
  }
}

extension String {
  /// A–Z to a–z, nothing else: what SQLite's `lower` does.
  var asciiLowercased: String {
    String(String.UnicodeScalarView(unicodeScalars.map { (65...90).contains($0.value) ? Unicode.Scalar($0.value + 32)! : $0 }))
  }
}
