import ArgumentParser
import CatalogCore
import Foundation
import GRDB
import Testing
@testable import pinax

/// `--format json` on the read commands, run as the built binary: standard
/// output is parsed and compared with values written out by hand. A missing
/// value must be present as `null`.
@Suite(.timeLimit(.minutes(2))) struct CLIJSONOutputTests {
  private let first = String(format: "%064x", 1)
  private let second = String(format: "%064x", 2)

  private func withFixture(_ body: (DatabasePool, URL) throws -> Void) throws {
    let (database, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(database, directory)
  }

  private func object(_ text: String) throws -> NSDictionary {
    try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
  }

  /// Runs `arguments --format json`, expecting success and a quiet stderr.
  private func json(_ arguments: [String], in directory: URL) throws -> NSDictionary {
    let result = try CLIProcess.run(arguments + ["--format", "json"], in: directory)
    #expect(result.status == 0, "\(result.stderr)")
    #expect(result.stderr.isEmpty)
    return try object(result.stdout)
  }

  private func expect(_ document: NSDictionary, _ expected: [String: Any]) {
    #expect(document == expected as NSDictionary)
  }

  @Test("show")
  func show() throws {
    try withFixture { _, directory in
      let full = try json(["show", first], in: directory)
      expect(
        full,
        [
          "schema": "pinax.asset.v1",
          "asset": [
            "id": 1, "sha256": first, "backend": "r2", "key": "blog/asset-0.png",
            "url": "https://img.example.com/blog/asset-0.png", "bytes": 1000,
            "width": 800, "height": 600, "mime": "image/png",
            "original_filename": "asset-0.png", "state": "active", "pinned": false,
            "favorite": false, "labels": [String](), "source": "pinax",
            "note": "hello", "meta": "{}", "uploaded_at": "2026-08-01T00:00:00Z",
            "created_at": "2026-08-01T00:00:00Z", "updated_at": "2026-08-01T00:00:00Z",
            "tags": ["cats"],
            "projects": [["slug": "blog", "name": "Blog", "live_usage": 1]],
          ] as [String: Any],
        ])
      let sparse = try #require(try json(["show", second], in: directory)["asset"] as? [String: Any])
      for key in ["width", "height", "original_filename", "note"] {
        #expect(sparse[key] is NSNull, "\(key)")
      }
    }
  }

  @Test("note show")
  func note() throws {
    try withFixture { _, directory in
      expect(
        try json(["note", "show", first], in: directory),
        [
          "schema": "pinax.note.v1", "sha256": first, "key": "blog/asset-0.png", "note": "hello",
        ])
      expect(
        try json(["note", "show", second], in: directory),
        [
          "schema": "pinax.note.v1", "sha256": second, "key": "blog/asset-1.png",
          "note": NSNull(),
        ])
    }
  }

  @Test("project ls")
  func projects() throws {
    try withFixture { database, directory in
      // A second backend: with only one, opening the catalog would give it to
      // the project that has none.
      try database.write { db in
        try db.execute(
          sql: """
            INSERT INTO backend (slug, kind, endpoint, bucket, url_prefix, keychain_ref,
              created_at, updated_at)
            VALUES ('spare', 's3', 'https://s3.example.invalid', 'spare',
              'https://spare.invalid', '', 't', 't');
            UPDATE project SET backend_id = NULL, key_template = '{sha256}.{ext}'
            WHERE slug = 'notes'
            """)
      }
      let listed = try json(["project", "ls"], in: directory)
      #expect(listed["schema"] as? String == "pinax.projects.v1")
      var projects = try #require(listed["projects"] as? [[String: Any]])
      #expect(projects.count == 2)
      #expect(projects[0]["last_scan_at"] is String)
      projects[0]["last_scan_at"] = nil
      let off: [String: Any] = ["watch": false, "schedule": "off"]
      let site = directory.appendingPathComponent("site").path
      #expect(
        projects as NSArray == [
          [
            "slug": "blog", "name": "Blog", "key_prefix": "blog", "key_template": NSNull(),
            "backend": "r2", "usage_tracking": "tracked", "auto_scan": off,
            "convert_to_jpeg": ["heic", "jxl", "bmp", "tiff", "png"],
            "sources": [
              ["label": "site", "path": site, "include": [String](), "exclude": [String]()]
                as [String: Any]
            ],
            "live_references": 4, "assets": 2,
          ] as [String: Any],
          [
            "slug": "notes", "name": "Notes", "key_prefix": "notes",
            "key_template": "{sha256}.{ext}", "backend": NSNull(),
            "usage_tracking": "not-tracked", "auto_scan": off, "sources": [[String: Any]](),
            "convert_to_jpeg": ["heic", "jxl", "bmp", "tiff", "png"],
            "last_scan_at": NSNull(), "live_references": 0, "assets": 1,
          ] as [String: Any],
        ] as NSArray)
    }
  }

  @Test("backend ls and show say nothing about credentials")
  func backends() throws {
    try withFixture { database, directory in
      try database.write { db in
        try db.execute(sql: "UPDATE backend SET keychain_ref = 'backend.r2'")
      }
      let record = [
        "slug": "r2", "kind": "s3", "endpoint": "http://127.0.0.1:9", "bucket": "images",
        "region": "auto", "url_prefix": "https://img.example.com",
      ]
      expect(
        try json(["backend", "ls"], in: directory),
        ["schema": "pinax.backends.v1", "backends": [record]])
      expect(
        try json(["backend", "show", "r2"], in: directory),
        ["schema": "pinax.backend.v1", "backend": record, "url_prefix_links": 2])
    }
  }

  @Test("orphans keeps its notes on standard error")
  func orphans() throws {
    try withFixture { _, directory in
      let table = try CLIProcess.run(["orphans"], in: directory)
      let result = try CLIProcess.run(["orphans", "--format", "json"], in: directory)
      #expect(result.status == 0)
      #expect(result.stderr == table.stderr)
      #expect(table.stdout.hasPrefix("SHA256\tKEY\tURL\n"))
      expect(
        try object(result.stdout),
        [
          "schema": "pinax.orphans.v1", "project": NSNull(), "minimum_scans": 2,
          "assets": [
            [
              "sha256": second, "key": "blog/asset-1.png",
              "url": "https://img.example.com/blog/asset-1.png", "width": NSNull(),
              "height": NSNull(), "bytes": 1001, "mime": "image/png",
              "filename": "blog/asset-1.png", "uploaded_at": "2026-08-02T00:00:00Z",
              "projects": ["blog"],
            ] as [String: Any]
          ],
          "untracked": [
            [
              "sha256": String(format: "%064x", 3), "key": "notes/asset-2.png",
              "url": "https://img.example.com/notes/asset-2.png", "width": 800, "height": 600,
              "bytes": 1002, "mime": "image/png", "filename": "asset-2.png",
              "uploaded_at": "2026-08-03T00:00:00Z", "projects": ["notes"],
            ] as [String: Any]
          ],
          "untracked_projects": ["notes"], "unscanned_projects": [String](),
        ])
    }
  }

  @Test("externals, in the table's order")
  func externals() throws {
    try withFixture { _, directory in
      func item(_ line: Int, _ url: String, _ domain: String, _ match: Any) -> [String: Any] {
        [
          "project": "blog", "kind": "markdown", "source_ref": "site/a.md#L\(line)",
          "raw_url": url, "domain": domain, "match": match,
        ]
      }
      let items = [
        item(
          2, "https://img.example.com/blog/gone.png", "yours",
          ["backend": "r2", "prefix": "https://img.example.com", "current": true]),
        item(
          3, "https://old.example.com/blog/missing.png", "yours",
          ["backend": "r2", "prefix": "https://old.example.com", "current": false]),
        item(4, "https://elsewhere.example.org/x.png", "other", NSNull()),
      ]
      expect(
        try json(["externals"], in: directory),
        ["schema": "pinax.externals.v1", "project": NSNull(), "items": items])
      expect(
        try json(["externals", "list", "--project", "notes"], in: directory),
        ["schema": "pinax.externals.v1", "project": "notes", "items": [Any]()])
      let table = try CLIProcess.run(["externals"], in: directory)
      #expect(
        table.stdout.split(separator: "\n").dropFirst().map {
          String($0.split(separator: "\t").last!)
        } == items.map { $0["raw_url"] as! String })
    }
  }

  @Test("doctor is its checks, warnings included")
  func doctor() throws {
    try withFixture { database, directory in
      // Two asset rows for one object is a warning.
      try database.write { db in
        try db.execute(
          sql: """
            INSERT INTO backend
              (id, slug, kind, endpoint, bucket, region, url_prefix, keychain_ref, meta,
               created_at, updated_at)
            SELECT 2, 'again', kind, endpoint, bucket, region, url_prefix, '', meta,
              created_at, updated_at FROM backend WHERE id = 1;
            INSERT INTO asset
              (sha256, backend_id, key, byte_size, mime, uploaded_at, created_at, updated_at)
            SELECT sha256, 2, key, byte_size, mime, uploaded_at, created_at, updated_at
              FROM asset WHERE id = 1;
            """)
      }
      let table = try CLIProcess.run(["doctor"], in: directory)
      let document = try json(["doctor"], in: directory)
      #expect(document["schema"] as? String == "pinax.doctor.v1")
      #expect(Set(document.allKeys as? [String] ?? []) == ["schema", "checks"])
      let checks = try #require(document["checks"] as? [[String: String]])
      for check in checks {
        #expect(Set(check.keys) == ["name", "status", "detail"])
      }
      #expect(checks.contains { $0["status"] == "warning" })
      #expect(!table.stderr.isEmpty)
      let lines = (table.stdout + table.stderr).split(separator: "\n")
      #expect(checks.count == lines.count)
    }
  }

  @Test("restore reports the tables and the follow-ups")
  func restore() throws {
    try withFixture { _, directory in
      let file = directory.appendingPathComponent("backup.json").path
      #expect(try CLIProcess.run(["backup", "-o", file], in: directory).status == 0)
      let target = directory.appendingPathComponent("target/catalog.sqlite")
      try FileManager.default.removeItem(at: directory.appendingPathComponent("site"))
      let result = try CLIProcess.run(
        ["restore", file, "--format", "json"], in: directory,
        environment: ["PINAX_DB": target.path])
      #expect(result.status == 0, "\(result.stderr)")
      #expect(result.stderr.isEmpty)
      expect(
        try object(result.stdout),
        [
          "schema": "pinax.restore.v1",
          "tables": [
            "backend": 1, "backend_prefix_history": 1, "domain": 1, "asset": 3, "project": 2,
            "asset_project": 3, "tag": 1, "asset_tag": 1, "scan": 2, "usage": 4,
            "asset_label": 0,
          ],
          "favorites": 0,
          "backends_without_credentials": ["r2"],
          "projects_with_missing_sources": [
            [
              "project": "blog", "name": "Blog",
              "paths": [directory.appendingPathComponent("site").path],
            ] as [String: Any]
          ],
          "compress_history_imported": 0,
        ])
    }
  }

  @Test("usage scan and usage sync")
  func usageScanAndSync() throws {
    try withFixture { _, directory in
      // --dry-run --format table is refused with 64.
      let refused = try CLIProcess.run(
        ["usage", "scan", "--project", "blog", "--dry-run", "--format", "table"], in: directory)
      #expect(refused.status == 64)
      #expect(refused.stdout.isEmpty)

      // --dry-run --format json outputs integer schema 1 UsageDocument.
      let dryJSON = try json(["usage", "scan", "--project", "blog", "--dry-run"], in: directory)
      #expect((dryJSON["schema"] as? NSNumber) == 1)

      // Non-dry-run --format json outputs pinax.usage.scan.v1.
      let scanDoc = try json(["usage", "scan", "--project", "blog"], in: directory)
      #expect(scanDoc["schema"] as? String == "pinax.usage.scan.v1")
      #expect(scanDoc["project"] as? String == "blog")
      #expect((scanDoc["scan_id"] as? Int ?? 0) > 0)
      #expect(scanDoc["found"] as? Int == 4)
      #expect(scanDoc["files"] as? Int == 1)
      #expect(scanDoc["skipped"] as? Int == 0)

      // usage sync --format json outputs pinax.usage.sync.v1.
      let dryText = try CLIProcess.run(
        ["usage", "scan", "--project", "blog", "--dry-run"], in: directory).stdout
      let docFile = directory.appendingPathComponent("usage.json")
      try Data(dryText.utf8).write(to: docFile)
      let syncDoc = try json(
        ["usage", "sync", "--project", "blog", "-f", docFile.path], in: directory)
      #expect(syncDoc["schema"] as? String == "pinax.usage.sync.v1")
      #expect(syncDoc["project"] as? String == "blog")
      #expect((syncDoc["scan_id"] as? Int ?? 0) > (scanDoc["scan_id"] as? Int ?? 0))
      #expect(syncDoc["found"] as? Int == 4)
    }
  }

  @Test("init and migrate")
  func databaseCommands() throws {
    try withFixture { _, directory in
      let fresh = directory.appendingPathComponent("fresh/catalog.sqlite").path
      let initRes = try CLIProcess.run(
        ["init", "--format", "json"], in: directory, environment: ["PINAX_DB": fresh])
      #expect(initRes.status == 0, "\(initRes.stderr)")
      #expect(initRes.stderr.isEmpty)
      expect(
        try object(initRes.stdout),
        ["schema": "pinax.database.v1", "action": "init", "path": fresh])

      let migrateRes = try CLIProcess.run(
        ["migrate", "--format", "json"], in: directory, environment: ["PINAX_DB": fresh])
      #expect(migrateRes.status == 0, "\(migrateRes.stderr)")
      #expect(migrateRes.stderr.isEmpty)
      expect(
        try object(migrateRes.stdout),
        ["schema": "pinax.database.v1", "action": "migrate", "path": fresh])
    }
  }

  @Test("backend add, import-picgo, set-prefix, set-credentials, and old-domain add/rm")
  func backendMutations() throws {
    try withFixture { database, directory in
      // backend add --no-credentials --format json
      let added = try json(
        [
          "backend", "add", "--slug", "s3b", "--endpoint", "https://s3.example.com",
          "--bucket", "mybucket", "--url-prefix", "https://cdn.example.com", "--no-credentials",
        ], in: directory)
      expect(
        added,
        [
          "schema": "pinax.backend.v1",
          "backend": [
            "slug": "s3b", "kind": "s3", "endpoint": "https://s3.example.com",
            "bucket": "mybucket", "region": "auto", "url_prefix": "https://cdn.example.com",
          ],
          "url_prefix_links": 0,
        ])

      // backend import-picgo --no-credentials --format json (into a fresh DB so slug doesn't collide)
      let picgo = directory.appendingPathComponent("picgo.json")
      let picgoConfig = """
        {
          "picBed": {
            "aws-s3": {
              "bucketName": "picgo-b",
              "region": "us-east-1",
              "endpoint": "https://picgo.example.com",
              "urlPrefix": "https://picgo-cdn.example.com"
            }
          }
        }
        """
      try Data(picgoConfig.utf8).write(to: picgo)
      let picgoDB = directory.appendingPathComponent("picgo-db/catalog.sqlite").path
      #expect(
        try CLIProcess.run(["init"], in: directory, environment: ["PINAX_DB": picgoDB]).status == 0)
      let importResult = try CLIProcess.run(
        ["backend", "import-picgo", "--path", picgo.path, "--no-credentials", "--format", "json"],
        in: directory, environment: ["PINAX_DB": picgoDB])
      #expect(importResult.status == 0, "\(importResult.stderr)")
      #expect(importResult.stderr.isEmpty)
      let imported = try object(importResult.stdout)
      #expect(imported["schema"] as? String == "pinax.backend.v1")
      let importedBackend = try #require(imported["backend"] as? [String: Any])
      #expect(importedBackend["bucket"] as? String == "picgo-b")
      #expect(importedBackend["url_prefix"] as? String == "https://picgo-cdn.example.com")
      #expect(imported["url_prefix_links"] as? Int == 0)

      // backend set-prefix --format json
      let updated = try json(
        ["backend", "set-prefix", "s3b", "https://cdn2.example.com"], in: directory)
      expect(
        updated,
        [
          "schema": "pinax.backend.v1",
          "backend": [
            "slug": "s3b", "kind": "s3", "endpoint": "https://s3.example.com",
            "bucket": "mybucket", "region": "auto", "url_prefix": "https://cdn2.example.com",
          ],
          "url_prefix_links": 0,
        ])

      // backend set-credentials --format json (stubbed store, never touches Keychain)
      let credCmd = try #require(
        try Pinax.parseAsRoot(["backend", "set-credentials", "--slug", "s3b", "--format", "json"])
          as? BackendSetCredentials)
      let keychain = StoreOnlyCredentials()
      let credOut = try credCmd.perform(
        in: database,
        keychain: keychain,
        readCredentials: { BackendCredentials(accessKeyID: "AK", secretAccessKey: "SK") })
      #expect(keychain.storedReference?.hasPrefix("backend.s3b.") == true)
      expect(
        try object(credOut),
        ["schema": "pinax.backend.credentials.v1", "backend": "s3b", "stored": true])
      #expect(!credOut.contains("AK") && !credOut.contains("SK"))

      // backend old-domain add/rm --format json
      expect(
        try json(["backend", "old-domain", "add", "r2", "https://legacy2.example.com/"], in: directory),
        [
          "schema": "pinax.old-domain.v1", "action": "add", "backend": "r2",
          "prefix": "https://legacy2.example.com",
        ])
      expect(
        try json(["backend", "old-domain", "rm", "r2", "https://legacy2.example.com"], in: directory),
        [
          "schema": "pinax.old-domain.v1", "action": "rm", "backend": "r2",
          "prefix": "https://legacy2.example.com",
        ])
    }
  }

  @Test("project add, project set, and project source add/set/rm")
  func projectMutations() throws {
    try withFixture { _, directory in
      // project add --format json (with key-template warning on stderr)
      let addResult = try CLIProcess.run(
        [
          "project", "add", "--slug", "docs", "--name", "Docs", "--key-prefix", "docs",
          "--backend", "r2", "--key-template", "fixed.{ext}", "--format", "json",
        ], in: directory)
      #expect(addResult.status == 0, "\(addResult.stderr)")
      #expect(addResult.stderr.contains("warning:"))
      let added = try object(addResult.stdout)
      #expect(added["schema"] as? String == "pinax.project.v1")
      let addedProj = try #require(added["project"] as? [String: Any])
      #expect(addedProj["slug"] as? String == "docs")
      #expect(addedProj["name"] as? String == "Docs")
      #expect(addedProj["key_template"] as? String == "fixed.{ext}")
      #expect(addedProj["last_scan_at"] is NSNull)

      // project set --format json
      let setDoc = try json(
        ["project", "set", "--slug", "docs", "--name", "Documentation", "--reset-key-template"],
        in: directory)
      #expect(setDoc["schema"] as? String == "pinax.project.v1")
      let setProj = try #require(setDoc["project"] as? [String: Any])
      #expect(setProj["name"] as? String == "Documentation")
      #expect(setProj["key_template"] is NSNull)

      // project source add/set/rm --format json
      let srcDir = directory.appendingPathComponent("docs-src").path
      let srcAdded = try json(
        ["project", "source", "add", "docs", srcDir, "--label", "main"], in: directory)
      expect(
        srcAdded,
        [
          "schema": "pinax.project.source.v1",
          "action": "add",
          "project": "docs",
          "label": "main",
          "source": [
            "label": "main", "path": srcDir, "include": [String](), "exclude": [String](),
          ] as [String: Any],
        ])

      let srcSet = try json(
        ["project", "source", "set", "docs", "main", "--exclude", "drafts/**"], in: directory)
      expect(
        srcSet,
        [
          "schema": "pinax.project.source.v1",
          "action": "set",
          "project": "docs",
          "label": "main",
          "source": [
            "label": "main", "path": srcDir, "include": [String](), "exclude": ["drafts/**"],
          ] as [String: Any],
        ])

      let srcRemoved = try json(["project", "source", "rm", "docs", "main"], in: directory)
      expect(
        srcRemoved,
        [
          "schema": "pinax.project.source.v1",
          "action": "rm",
          "project": "docs",
          "label": "main",
          "source": NSNull(),
        ])
    }
  }

  @Test("note set/clear and tag add/rm")
  func noteAndTagMutations() throws {
    try withFixture { _, directory in
      expect(
        try json(["note", "set", second, "new note"], in: directory),
        [
          "schema": "pinax.note.v1", "sha256": second, "key": "blog/asset-1.png",
          "note": "new note",
        ])
      expect(
        try json(["note", "clear", second], in: directory),
        [
          "schema": "pinax.note.v1", "sha256": second, "key": "blog/asset-1.png",
          "note": NSNull(),
        ])

      expect(
        try json(["tag", "add", first, "hero"], in: directory),
        [
          "schema": "pinax.tag.v1", "action": "add", "sha256": first, "key": "blog/asset-0.png",
          "tag": "hero", "tags": ["cats", "hero"],
        ])
      expect(
        try json(["tag", "rm", first, "hero"], in: directory),
        [
          "schema": "pinax.tag.v1", "action": "rm", "sha256": first, "key": "blog/asset-0.png",
          "tag": "hero", "tags": ["cats"],
        ])
    }
  }
}

private final class StoreOnlyCredentials: CredentialStorage, @unchecked Sendable {
  private(set) var storedReference: String?
  func contains(_ reference: String) throws -> Bool { false }
  func load(for reference: String) throws -> BackendCredentials? { nil }
  func store(_ credentials: BackendCredentials, for reference: String) throws {
    storedReference = reference
  }
  func delete(for reference: String) throws {}
}
