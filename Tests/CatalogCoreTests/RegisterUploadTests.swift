import CatalogCore
import Foundation
import GRDB
import Testing

private struct RegisterFixture {
  let database: DatabasePool
  let directory: URL

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-register-\(UUID().uuidString)", isDirectory: true)
    database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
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
            (1, 'blog', 'Blog', 'blog', 1, NULL, '2026-08-01T00:00:00Z', '2026-08-01T00:00:00Z');
          """)
    }
  }

  func register(
    _ upload: UploadedObject, backend: String = "r2", project: String? = "blog"
  ) async throws -> RegisteredUpload {
    try await CatalogAssets.registerUploaded(
      upload, backend: backend, project: project, in: database,
      now: Date(timeIntervalSince1970: 1_800_000_000))
  }

  func count(_ table: String) throws -> Int {
    try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
  }

  func assets() throws -> [Asset] {
    try database.read { try Asset.order(Column("id")).fetchAll($0) }
  }

  func remove() { try? FileManager.default.removeItem(at: directory) }
}

private let hashA = String(repeating: "a", count: 64)
private let hashB = String(repeating: "b", count: 64)

private func object(
  sha256: String = hashA, key: String = "blog/a.jpg", byteSize: Int64 = 100,
  mime: String = "image/jpeg", meta: String = "{}"
) -> UploadedObject {
  UploadedObject(
    sha256: sha256, key: key, byteSize: byteSize, width: 40, height: 30, mime: mime,
    originalFilename: "a.jpg", uploadedAt: "2026-09-01T10:00:00Z", meta: meta)
}

@Test("Registering records the object, its compression facts and its project, once")
func registerInsertsAndRepeats() async throws {
  let fixture = try RegisterFixture()
  defer { fixture.remove() }
  var upload = object(meta: #"{"compression":{"source_bytes":200}}"#)
  upload.sourceSHA256 = hashB

  let first = try await fixture.register(upload)
  let asset = try #require(try fixture.assets().first)
  let id = try #require(asset.id)
  #expect(first == .inserted(assetID: id))
  #expect(UploadedObject(asset: asset) == upload)
  #expect(asset.state == "active")
  #expect(asset.createdAt == asset.updatedAt)
  #expect(try fixture.count("asset_project") == 1)

  #expect(try await fixture.register(upload) == .existing(assetID: id))
  #expect(try fixture.count("asset") == 1)
  #expect(try fixture.count("asset_project") == 1)
  #expect(try fixture.count("run") == 0)
}

@Test("Known content is only linked to the project")
func registerExistingContent() async throws {
  let fixture = try RegisterFixture()
  defer { fixture.remove() }
  _ = try await fixture.register(object(), project: nil)
  #expect(try fixture.count("asset_project") == 0)

  let result = try await fixture.register(object(key: "other.jpg", byteSize: 999))
  let asset = try #require(try fixture.assets().first)
  #expect(result == .existing(assetID: asset.id!))
  #expect(asset.key == "blog/a.jpg")
  #expect(asset.byteSize == 100)
  #expect(try fixture.count("asset_project") == 1)
}

@Test("A key with other content, or waiting to be deleted, is refused")
func registerTakenKeys() async throws {
  let fixture = try RegisterFixture()
  defer { fixture.remove() }
  _ = try await fixture.register(object())
  await #expect(throws: ReindexError.keyConflict("blog/a.jpg")) {
    _ = try await fixture.register(object(sha256: hashB))
  }

  try await fixture.database.write { db in
    try db.execute(
      sql: """
        INSERT INTO pending_deletion (backend_id, key, sha256, byte_size, snapshot, requested_at, updated_at)
        VALUES (1, 'blog/gone.jpg', ?, 1, '{}', '2026-09-01T00:00:00Z', '2026-09-01T00:00:00Z')
        """, arguments: [hashB])
  }
  await #expect(throws: UploadPipelineError.keyTaken("blog/gone.jpg")) {
    _ = try await fixture.register(object(sha256: hashB, key: "blog/gone.jpg"))
  }
  #expect(try fixture.count("asset") == 1)
  #expect(try fixture.count("asset_project") == 1)
}

@Test("Unknown slugs and invalid input leave nothing behind")
func registerRefusals() async throws {
  let fixture = try RegisterFixture()
  defer { fixture.remove() }
  await #expect(throws: CatalogConfigurationError.backendNotFound("nope")) {
    _ = try await fixture.register(object(), backend: "nope")
  }
  await #expect(throws: CatalogConfigurationError.projectNotFound("nope")) {
    _ = try await fixture.register(object(), project: "nope")
  }
  let invalid: [(UploadedObject, RegisterUploadError)] = [
    (object(sha256: "abc"), .invalidSHA256("abc")),
    (object(sha256: hashA.uppercased()), .invalidSHA256(hashA.uppercased())),
    (object(key: ""), .emptyKey),
    (object(byteSize: 0), .invalidByteSize(0)),
    (object(mime: "text/plain"), .notAnImage(mime: "text/plain")),
    (object(meta: "[]"), .metaNotObject),
    (object(meta: "nope"), .metaNotObject),
  ]
  for (upload, error) in invalid {
    await #expect(throws: error) { _ = try await fixture.register(upload) }
  }
  #expect(try fixture.count("asset") == 0)
  #expect(try fixture.count("asset_project") == 0)
}
