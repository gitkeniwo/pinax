import Foundation
import GRDB

/// The domains of every backend: the one place that reads and writes the
/// `domain` table.
///
/// `backend.url_prefix` stays a copy of the backend's current domain, and
/// every change is also written to `backend_prefix_history`, which older
/// versions of Pinax read.
public enum CatalogDomains {
  // MARK: - Reading

  /// Every domain: by backend, each backend's current domain first, then
  /// its old domains oldest first.
  public static func all(in db: GRDB.Database) throws -> [CatalogDomain] {
    try CatalogDomain.fetchAll(
      db,
      sql: "SELECT * FROM domain ORDER BY backend_id, role <> 'current', old_order, id")
  }

  /// What links are resolved against: `all`, then each backend's
  /// `url_prefix` where it has no row of its own for it. A backend
  /// registered with a domain that was already taken has none, and the
  /// links Pinax writes for its images must still resolve to them.
  static func resolving(in db: GRDB.Database) throws -> [CatalogDomain] {
    var domains = try all(in: db)
    for backend in try Backend.order(Column("id")).fetchAll(db) {
      guard let backendID = backend.id, let key = DomainKey.make(backend.urlPrefix),
        !domains.contains(where: { $0.backendID == backendID && $0.matchKey == key })
      else { continue }
      domains.append(
        CatalogDomain(
          backendID: backendID, urlPrefix: backend.urlPrefix, matchKey: key, role: .current,
          addedAt: backend.createdAt))
    }
    return domains
  }

  /// A backend's old domains, in the order they first became old ones.
  public static func oldPrefixes(backendID: Int64, in db: GRDB.Database) throws -> [String] {
    try String.fetchAll(
      db,
      sql: """
        SELECT url_prefix FROM domain WHERE backend_id = ? AND role = 'old' ORDER BY old_order, id
        """,
      arguments: [backendID])
  }

  /// `oldPrefixes` of every backend that has any.
  public static func oldPrefixesByBackend(in db: GRDB.Database) throws -> [Int64: [String]] {
    var result: [Int64: [String]] = [:]
    for domain in try all(in: db) where domain.role == .old {
      result[domain.backendID, default: []].append(domain.urlPrefix)
    }
    return result
  }

  /// The slug of a backend other than `backendID` that has `prefix` as a
  /// domain. `backend.url_prefix` is asked too: a backend registered with a
  /// domain that was already taken has no row of its own for it. Conflicts
  /// already in the catalog are left alone; only the entries that add a
  /// domain refuse.
  static func otherBackendOwning(
    _ prefix: String, besides backendID: Int64?, in db: GRDB.Database
  ) throws -> String? {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT id, slug, url_prefix FROM backend
        UNION ALL
        SELECT b.id, b.slug, d.url_prefix FROM domain d JOIN backend b ON b.id = d.backend_id
        ORDER BY 1
        """)
    for row in rows {
      let id: Int64 = row["id"]
      if id != backendID, DomainMigration.sameDomain(row["url_prefix"], prefix) {
        return row["slug"]
      }
    }
    return nil
  }

  // MARK: - Writing

  /// Adds an old domain to a backend. One the backend already has as an old
  /// domain is left as it is; its current domain and another backend's
  /// domains are refused. `prefix` is stored as given.
  public static func add(
    prefix: String, backend slug: String, in database: DatabasePool, now: Date = Date()
  ) throws {
    try database.write { db in
      let backend = try fetchBackend(slug, db)
      let backendID = backend.id!
      let key = DomainKey.make(prefix)
      guard key != DomainKey.make(backend.urlPrefix) else {
        throw CatalogConfigurationError.oldDomainIsCurrent(prefix)
      }
      if let owner = try otherBackendOwning(prefix, besides: backendID, in: db) {
        throw CatalogConfigurationError.domainOfOtherBackend(prefix: prefix, backend: owner)
      }
      guard let key else { throw CatalogConfigurationError.invalidOldDomain(prefix) }
      if let existing = try domain(key: key, db) {
        guard existing.role == .old else {
          throw CatalogConfigurationError.oldDomainIsCurrent(prefix)
        }
        return
      }
      try insertOld(prefix, key: key, backendID: backendID, at: timestamp(now), db)
      try appendHistory(prefix, backendID: backendID, retiredAt: timestamp(now), db)
    }
  }

  /// Removes an old domain, named as it is stored. The current domain is
  /// not one.
  public static func remove(
    prefix: String, backend slug: String, in database: DatabasePool
  ) throws {
    try database.write { db in
      let backendID = try fetchBackend(slug, db).id!
      guard
        let row = try CatalogDomain
          .filter(
            Column("backend_id") == backendID && Column("url_prefix") == prefix
              && Column("role") == CatalogDomain.Role.old.rawValue
          )
          .fetchOne(db)
      else {
        throw CatalogConfigurationError.oldDomainNotFound(backend: slug, prefix: prefix)
      }
      try row.delete(db)
      // Every history spelling of this domain, so none is left behind for
      // an older version, or for `doctor` to report.
      let spellings = try BackendPrefixHistory.filter(Column("backend_id") == backendID)
        .fetchAll(db)
        .filter { DomainKey.make($0.urlPrefix) == row.matchKey }
      for spelling in spellings {
        try spelling.delete(db)
      }
    }
  }

  /// Makes `prefix` the backend's current domain, whether or not it was one
  /// of its old domains, and retires the one it replaces. Nothing changes
  /// when `prefix` is already `backend.url_prefix`. `prefix` is stored as
  /// given.
  @discardableResult
  public static func makeCurrent(
    prefix: String, backend slug: String, in database: DatabasePool, now: Date = Date()
  ) throws -> Backend {
    let timestamp = timestamp(now)
    return try database.write { db in
      var backend = try fetchBackend(slug, db)
      let backendID = backend.id!
      let previous = backend.urlPrefix
      guard previous != prefix else { return backend }
      if let owner = try otherBackendOwning(prefix, besides: backendID, in: db) {
        throw CatalogConfigurationError.domainOfOtherBackend(prefix: prefix, backend: owner)
      }
      try appendHistory(previous, backendID: backendID, retiredAt: timestamp, db)

      let key = DomainKey.make(prefix)
      let currents = try CatalogDomain
        .filter(
          Column("backend_id") == backendID
            && Column("role") == CatalogDomain.Role.current.rawValue
        )
        .fetchAll(db)
      for var current in currents where current.matchKey != key {
        current.role = .old
        current.retiredAt = timestamp
        if current.oldOrder == nil {
          current.oldOrder = try nextOldOrder(db)
        }
        try current.update(db)
      }
      // `url_prefix` can differ from the current row when an older version
      // changed it; the prefix being replaced is an old domain either way.
      if let previousKey = DomainKey.make(previous), previousKey != key,
        try domain(key: previousKey, db) == nil
      {
        try insertOld(previous, key: previousKey, backendID: backendID, at: timestamp, db)
      }
      if let key {
        if var target = try domain(key: key, db) {
          target.urlPrefix = prefix
          target.role = .current
          target.retiredAt = nil
          try target.update(db)
        } else {
          try insertCurrent(prefix, key: key, backendID: backendID, at: timestamp, db)
        }
      }

      backend.urlPrefix = prefix
      backend.updatedAt = timestamp
      try backend.update(db)
      return backend
    }
  }

  /// The current domain of a backend being registered. A prefix that is
  /// empty or already some backend's gets no row; `doctor` reports the
  /// latter. Registering the backend succeeds either way.
  static func addCurrent(of backend: Backend, in db: GRDB.Database) throws {
    guard let backendID = backend.id, let key = DomainKey.make(backend.urlPrefix),
      try domain(key: key, db) == nil
    else { return }
    try insertCurrent(
      backend.urlPrefix, key: key, backendID: backendID, at: backend.createdAt, db)
  }

  // MARK: - Checking

  /// A backend whose `url_prefix` and current domain disagree.
  struct CurrentMismatch {
    let backend: String
    let urlPrefix: String
    let current: String?
  }

  static func currentMismatches(in db: GRDB.Database) throws -> [CurrentMismatch] {
    let currents = Dictionary(
      uniqueKeysWithValues: try all(in: db).filter { $0.role == .current }
        .map { ($0.backendID, $0.urlPrefix) })
    return try Backend.order(Column("slug")).fetchAll(db).compactMap { backend in
      let current = backend.id.flatMap { currents[$0] }
      if let current, current == backend.urlPrefix { return nil }
      if current == nil, backend.urlPrefix.isEmpty { return nil }
      return CurrentMismatch(
        backend: backend.slug, urlPrefix: backend.urlPrefix, current: current)
    }
  }

  /// Prefixes in `backend_prefix_history` that no backend has as a domain —
  /// what a version of Pinax without the `domain` table added.
  static func historyOnlyPrefixes(in db: GRDB.Database) throws -> [(
    backend: String, prefix: String
  )] {
    var seen = Set(try all(in: db).map(\.matchKey))
    let slugs = Dictionary(
      uniqueKeysWithValues: try Backend.fetchAll(db).compactMap { backend in
        backend.id.map { ($0, backend.slug) }
      })
    return try BackendPrefixHistory.order(Column("id")).fetchAll(db).compactMap { row in
      guard let key = DomainKey.make(row.urlPrefix), seen.insert(key).inserted,
        let slug = slugs[row.backendID]
      else { return nil }
      return (slug, row.urlPrefix)
    }
  }

  // MARK: - Helpers

  private static func fetchBackend(_ slug: String, _ db: GRDB.Database) throws -> Backend {
    guard let backend = try Backend.filter(Column("slug") == slug).fetchOne(db),
      backend.id != nil
    else {
      throw CatalogConfigurationError.backendNotFound(slug)
    }
    return backend
  }

  private static func domain(key: String, _ db: GRDB.Database) throws -> CatalogDomain? {
    try CatalogDomain.filter(Column("match_key") == key).fetchOne(db)
  }

  private static func nextOldOrder(_ db: GRDB.Database) throws -> Int64 {
    try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(old_order), 0) + 1 FROM domain") ?? 1
  }

  private static func insertOld(
    _ prefix: String, key: String, backendID: Int64, at timestamp: String, _ db: GRDB.Database
  ) throws {
    var row = CatalogDomain(
      backendID: backendID, urlPrefix: prefix, matchKey: key, role: .old, addedAt: timestamp,
      retiredAt: timestamp, oldOrder: try nextOldOrder(db))
    try row.insert(db)
  }

  private static func insertCurrent(
    _ prefix: String, key: String, backendID: Int64, at timestamp: String, _ db: GRDB.Database
  ) throws {
    var row = CatalogDomain(
      backendID: backendID, urlPrefix: prefix, matchKey: key, role: .current, addedAt: timestamp)
    try row.insert(db)
  }

  private static func appendHistory(
    _ prefix: String, backendID: Int64, retiredAt: String, _ db: GRDB.Database
  ) throws {
    var row = BackendPrefixHistory(backendID: backendID, urlPrefix: prefix, retiredAt: retiredAt)
    try row.insert(db)
  }

  private static func timestamp(_ date: Date) -> String {
    ThreadLocalFormatters.internetISO8601String(from: date)
  }
}
