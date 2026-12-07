import Foundation
import GRDB

/// Finder's seven colour labels, in Finder's order.
/// The raw value is what `asset_label.label` stores.
public enum AssetLabel: String, CaseIterable, Codable, Hashable, Sendable {
  case red
  case orange
  case yellow
  case green
  case blue
  case purple
  case gray

  public var title: String { rawValue.capitalized }
}

public struct LabelSummary: Sendable, Equatable {
  public let label: AssetLabel
  public let assetCount: Int

  public init(label: AssetLabel, assetCount: Int) {
    self.label = label
    self.assetCount = assetCount
  }
}

/// What the curation writes can change about one asset.
public struct CurationState: Equatable, Sendable {
  public let state: String
  public let favorite: Bool
  /// Finder's order.
  public let labels: [AssetLabel]
  /// The slugs of the projects the asset belongs to, sorted.
  public let projects: [String]
}

/// One asset a curation write resolved, as it was and as the write leaves it.
/// The two are equal when the asset was already there.
public struct CurationChange: Equatable, Sendable {
  public let sha256: String
  public let key: String
  public let before: CurationState
  public let after: CurationState
}

/// Curation writes: archive and put back, favourite, colour labels. Every one
/// of them is a catalog row change and nothing else — no function here takes
/// a backend, and archiving never deletes a remote object. Each takes any
/// number of identifiers and is one transaction: unless every identifier
/// resolves, nothing is written. With `dryRun` the transaction is rolled
/// back, so what is returned is what the write would have done.
extension CatalogAssets {
  /// Archive (`.archived`) or Put Back (`.active`). Stamps `updated_at`, so
  /// `changeStamp` moves and the Catalog tree refetches its counts.
  @discardableResult
  public static func setState(
    _ state: AssetState, for identifiers: [String], in database: DatabasePool,
    dryRun: Bool = false, now: Date = Date()
  ) async throws -> [CurationChange] {
    let date = timestamp(now)
    return try await curate(identifiers, in: database, dryRun: dryRun) { db, assets in
      try applyState(state, date: date, to: assets, db: db)
    }
  }

  /// Archive (`.archived`) or Put Back (`.active`) by primary key `asset.id`.
  /// Resolves directly by row ID so identical keys across backends stay unambiguous.
  @discardableResult
  public static func setState(
    _ state: AssetState, forAssetIDs assetIDs: [Int64], in database: DatabasePool,
    dryRun: Bool = false, now: Date = Date()
  ) async throws -> [CurationChange] {
    var seen = Set<Int64>()
    let uniqueIDs = assetIDs.filter { seen.insert($0).inserted }
    guard !uniqueIDs.isEmpty else { return [] }
    let date = timestamp(now)
    return try await database.writeWithoutTransaction { db in
      try curate(
        dryRun: dryRun,
        db: db,
        resolve: { db in
          try Asset.filter(uniqueIDs.contains(Column("id"))).order(Column("id")).fetchAll(db)
        },
        apply: { db, assets in
          try applyState(state, date: date, to: assets, db: db)
        }
      )
    }
  }

  private static func applyState(
    _ state: AssetState, date: String, to assets: [Asset], db: GRDB.Database
  ) throws {
    for asset in assets {
      try db.execute(
        sql: "UPDATE asset SET state = ?, updated_at = ? WHERE id = ?",
        arguments: [state.rawValue, date, asset.id])
    }
  }

  @discardableResult
  public static func setFavorite(
    _ favorite: Bool, for identifiers: [String], in database: DatabasePool, dryRun: Bool = false
  ) async throws -> [CurationChange] {
    try await curate(identifiers, in: database, dryRun: dryRun) { db, assets in
      for asset in assets {
        try db.execute(
          sql: "UPDATE asset SET favorite = ? WHERE id = ?", arguments: [favorite, asset.id])
      }
    }
  }

  @discardableResult
  public static func setLabel(
    _ label: AssetLabel, _ applied: Bool, for identifiers: [String], in database: DatabasePool,
    dryRun: Bool = false
  ) async throws -> [CurationChange] {
    try await curate(identifiers, in: database, dryRun: dryRun) { db, assets in
      for asset in assets {
        if applied {
          try db.execute(
            sql: "INSERT INTO asset_label (asset_id, label) VALUES (?, ?) ON CONFLICT DO NOTHING",
            arguments: [asset.id, label.rawValue])
        } else {
          try db.execute(
            sql: "DELETE FROM asset_label WHERE asset_id = ? AND label = ?",
            arguments: [asset.id, label.rawValue])
        }
      }
    }
  }

  /// The labels in use on active assets, Finder's order, with counts — the
  /// Collections navigator lists only these.
  public static func labelSummaries(in database: DatabasePool) async throws -> [LabelSummary] {
    try await database.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT al.label AS label, COUNT(*) AS asset_count
          FROM asset_label al JOIN asset a ON a.id = al.asset_id
          WHERE a.state = 'active'
          GROUP BY al.label
          """)
      let counts = Dictionary(
        uniqueKeysWithValues: rows.compactMap { row -> (AssetLabel, Int)? in
          AssetLabel(rawValue: row["label"]).map { ($0, row["asset_count"]) }
        })
      return AssetLabel.allCases.compactMap { label in
        counts[label].map { LabelSummary(label: label, assetCount: $0) }
      }
    }
  }

  /// How many of `identifiers` have live usage — the archive confirmation's
  /// "N still referenced".
  public static func liveUsageAssetCount(
    identifiers: [String], in database: DatabasePool
  ) async throws -> Int {
    try await database.read { db in
      let ids = try resolveAll(identifiers, db: db).compactMap(\.id)
      guard !ids.isEmpty else { return 0 }
      var count = 0
      try forEachIDChunk(ids) { chunk, placeholders in
        count += try Int.fetchOne(
          db,
          sql: """
            SELECT COUNT(DISTINCT u.asset_id)
            FROM usage u
            JOIN project p ON p.id = u.project_id
            WHERE u.asset_id IN (\(placeholders))
              AND u.last_scan_id IS NOT NULL
              AND u.last_scan_id = p.last_scan_id
            """,
          arguments: StatementArguments(chunk)
        ) ?? 0
      }
      return count
    }
  }

  static func favoriteIDs(among assets: [Asset], in db: GRDB.Database) throws -> Set<Int64> {
    let ids = assets.compactMap(\.id)
    guard !ids.isEmpty else { return [] }
    var favorites: Set<Int64> = []
    try forEachIDChunk(ids) { chunk, placeholders in
      let found = try Int64.fetchAll(
        db,
        sql: """
          SELECT id FROM asset
          WHERE favorite = 1 AND id IN (\(placeholders))
          """,
        arguments: StatementArguments(chunk)
      )
      favorites.formUnion(found)
    }
    return favorites
  }

  static func labelsByAssetID(
    for assets: [Asset], in db: GRDB.Database
  ) throws -> [Int64: [AssetLabel]] {
    let ids = assets.compactMap(\.id)
    guard !ids.isEmpty else { return [:] }
    var labelsByID: [Int64: Set<AssetLabel>] = [:]
    try forEachIDChunk(ids) { chunk, placeholders in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT asset_id, label FROM asset_label
          WHERE asset_id IN (\(placeholders))
          """,
        arguments: StatementArguments(chunk)
      )
      for row in rows {
        guard let label = AssetLabel(rawValue: row["label"]) else { continue }
        labelsByID[row["asset_id"] as Int64, default: []].insert(label)
      }
    }
    return labelsByID.mapValues { labels in
      AssetLabel.allCases.filter(labels.contains)
    }
  }

  /// The assets the identifiers name, in order, each once. Every identifier
  /// is tried, so the error lists all that did not resolve.
  static func resolveAll(_ identifiers: [String], db: GRDB.Database) throws -> [Asset] {
    try resolveNamed(identifiers, db: db).map(\.asset)
  }

  /// `resolveAll`, keeping with each asset the first identifier that named
  /// it: a key or prefix that still names that one asset alone.
  public static func resolveNamed(_ identifiers: [String], in database: DatabasePool) throws
    -> [(identifier: String, asset: Asset)]
  {
    try database.read { try resolveNamed(identifiers, db: $0) }
  }

  private static func resolveNamed(_ identifiers: [String], db: GRDB.Database) throws
    -> [(identifier: String, asset: Asset)]
  {
    var named: [(identifier: String, asset: Asset)] = []
    var seenIDs = Set<Int64>()
    var tried = Set<String>()
    var unresolved: [AssetCatalogError] = []
    for identifier in identifiers where tried.insert(identifier).inserted {
      do {
        guard let asset = try resolveInWrite(identifier, db: db), let id = asset.id else {
          throw AssetCatalogError.assetNotFound(identifier)
        }
        if seenIDs.insert(id).inserted { named.append((identifier, asset)) }
      } catch let error as AssetCatalogError {
        unresolved.append(error)
      }
    }
    guard unresolved.isEmpty else {
      throw AssetCatalogError.unresolvedIdentifiers(unresolved)
    }
    return named
  }

  static func curate(
    _ identifiers: [String], in database: DatabasePool, dryRun: Bool,
    _ apply: @escaping @Sendable (GRDB.Database, [Asset]) throws -> Void
  ) async throws -> [CurationChange] {
    try await database.writeWithoutTransaction { db in
      try curate(identifiers, db: db, dryRun: dryRun, apply)
    }
  }

  static func curate(
    _ identifiers: [String], in database: DatabasePool, dryRun: Bool,
    _ apply: (GRDB.Database, [Asset]) throws -> Void
  ) throws -> [CurationChange] {
    try database.writeWithoutTransaction { db in
      try curate(identifiers, db: db, dryRun: dryRun, apply)
    }
  }

  private static func curate(
    _ identifiers: [String], db: GRDB.Database, dryRun: Bool,
    _ apply: (GRDB.Database, [Asset]) throws -> Void
  ) throws -> [CurationChange] {
    try curate(
      dryRun: dryRun,
      db: db,
      resolve: { try resolveAll(identifiers, db: $0) },
      apply: apply
    )
  }

  private static func curate(
    dryRun: Bool,
    db: GRDB.Database,
    resolve: (GRDB.Database) throws -> [Asset],
    apply: (GRDB.Database, [Asset]) throws -> Void
  ) throws -> [CurationChange] {
    var changes: [CurationChange] = []
    try db.inTransaction {
      let assets = try resolve(db)
      let before = try curationStates(of: assets, db: db)
      try apply(db, assets)
      let after = try curationStates(of: assets, db: db)
      changes = zip(assets, zip(before, after)).map { asset, states in
        CurationChange(
          sha256: asset.sha256, key: asset.key, before: states.0, after: states.1)
      }
      return dryRun ? .rollback : .commit
    }
    return changes
  }

  /// In the order of `assets`, whose rows are read again.
  private static func curationStates(
    of assets: [Asset], db: GRDB.Database
  ) throws -> [CurationState] {
    let ids = assets.compactMap(\.id)
    guard !ids.isEmpty else { return [] }
    var states: [Int64: String] = [:]
    var projects: [Int64: [String]] = [:]
    try forEachIDChunk(ids) { chunk, placeholders in
      for asset in try Asset.fetchAll(db, keys: chunk) {
        if let id = asset.id { states[id] = asset.state }
      }
      let memberships = try Row.fetchAll(
        db,
        sql: """
          SELECT ap.asset_id AS asset_id, p.slug AS slug
          FROM asset_project ap JOIN project p ON p.id = ap.project_id
          WHERE ap.asset_id IN (\(placeholders))
          ORDER BY p.slug
          """,
        arguments: StatementArguments(chunk)
      )
      for row in memberships {
        projects[row["asset_id"] as Int64, default: []].append(row["slug"] as String)
      }
    }
    for key in projects.keys {
      projects[key]?.sort()
    }
    let favorites = try favoriteIDs(among: assets, in: db)
    let labels = try labelsByAssetID(for: assets, in: db)
    return ids.map { id in
      CurationState(
        state: states[id] ?? "", favorite: favorites.contains(id), labels: labels[id] ?? [],
        projects: projects[id] ?? [])
    }
  }
}
