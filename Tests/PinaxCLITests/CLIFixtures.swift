import CatalogCore
import Foundation
import GRDB
import PinaxUI

// The slice of the shared UI-test fixtures the CLI suites use. These are
// copies: a test target cannot import another test target's files.

func makeUITestDatabase() throws -> (database: DatabasePool, directory: URL) {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("pinaxui-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
  try Database.migrate(database)
  try database.write { db in
    try db.execute(
      sql: """
        INSERT INTO backend
          (id, slug, kind, endpoint, bucket, region, url_prefix, keychain_ref, meta,
           created_at, updated_at)
        VALUES
          (1, 'r2', 's3', 'https://storage.example.com', 'images', 'auto',
           'https://img.example.com', 'backend.r2', '{}',
           '2026-08-01T00:00:00Z', '2026-08-01T00:00:00Z');
        INSERT INTO project
          (id, slug, name, key_prefix, backend_id, last_scan_id, created_at, updated_at)
        VALUES
          (1, 'blog', 'Blog', 'blog', 1, NULL, '2026-08-01T00:00:00Z', '2026-08-01T00:00:00Z'),
          (2, 'notes', 'Notes', 'notes', 1, NULL, '2026-08-01T00:00:00Z', '2026-08-01T00:00:00Z');
        """
    )
  }
  return (database, directory)
}

func seedAsset(
  _ database: DatabasePool,
  index: Int,
  uploadedAt: String,
  origFilename: String? = nil,
  projectSlug: String? = "blog",
  tag: String? = nil,
  key: String? = nil,
  width: Int = 800,
  height: Int = 600,
  meta: String = "{}"
) throws {
  try database.write { db in
    var asset = Asset(
      sha256: String(format: "%064x", index + 1),
      backendID: 1,
      key: key ?? "\(projectSlug ?? "x")/asset-\(index).png",
      byteSize: Int64(1000 + index),
      width: width,
      height: height,
      mime: "image/png",
      originalFilename: origFilename ?? "asset-\(index).png",
      meta: meta,
      uploadedAt: uploadedAt,
      createdAt: uploadedAt,
      updatedAt: uploadedAt
    )
    try asset.insert(db)
    if let projectSlug {
      try db.execute(
        sql: """
          INSERT INTO asset_project (asset_id, project_id, added_at)
          SELECT a.id, p.id, ? FROM asset a, project p
          WHERE a.sha256 = ? AND p.slug = ?
          """,
        arguments: [uploadedAt, asset.sha256, projectSlug]
      )
    }
    if let tag {
      try db.execute(sql: "INSERT INTO tag (name) VALUES (?) ON CONFLICT(name) DO NOTHING", arguments: [tag])
      try db.execute(
        sql: """
          INSERT INTO asset_tag (asset_id, tag_id)
          SELECT a.id, t.id FROM asset a, tag t WHERE a.sha256 = ? AND t.name = ?
          """,
        arguments: [asset.sha256, tag]
      )
    }
  }
}

/// Records `count` live references to one asset inside a project's latest scan.
/// Each call starts a new scan and re-points the project's `last_scan_id`, so
/// references seeded by an earlier call stop counting as live — the same
/// supersession rule the scanner itself applies.
func seedLiveUsage(
  _ database: DatabasePool,
  projectSlug: String,
  sha256: String,
  count: Int
) throws {
  try database.write { db in
    try db.execute(
      sql: """
        INSERT INTO scan (project_id, started_at, finished_at, coverage, found_count)
        SELECT id, '2026-08-20T13:00:00Z', '2026-08-20T13:00:00Z', '[]', 0
        FROM project WHERE slug = ?
        """,
      arguments: [projectSlug]
    )
    try db.execute(
      sql: "UPDATE project SET last_scan_id = (SELECT MAX(id) FROM scan) WHERE slug = ?",
      arguments: [projectSlug]
    )
    for occurrence in 0..<count {
      try db.execute(
        sql: """
          INSERT INTO usage
            (project_id, asset_id, raw_url, source_ref, first_seen, last_seen, last_scan_id)
          SELECT p.id, a.id, ?, ?, '2026-08-20T13:00:00Z', '2026-08-20T13:00:00Z', p.last_scan_id
          FROM project p, asset a WHERE p.slug = ? AND a.sha256 = ?
          """,
        arguments: [
          "https://img.example.com/\(sha256.prefix(12)).png",
          "posts/hello.md#\(occurrence)",
          projectSlug,
          sha256,
        ]
      )
    }
  }
}

/// A Dock icon applier that never touches the real tile:
/// every `PinaxAppModel` a test builds passes it.
@MainActor
func inertDockIcon(_ preferences: PreferencesStore) -> DockIconApplier {
  DockIconApplier(preferences: preferences, image: { _ in nil }, systemIsDark: { false }, setIcon: { _ in })
}
