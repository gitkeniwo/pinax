import ArgumentParser
import CatalogCore
import Foundation
import GRDB
import Testing
@testable import pinax

/// `pinax optimize --dry-run`. The store is a fake, and the runs of the built
/// binary all stop before a request.
@Suite(.timeLimit(.minutes(2)), .serialized, .migrationGate) struct OptimizeCommandTests {
  private struct FakeStore: ObjectReading {
    var objects: [String: Data] = [:]

    func getObject(key: String) async throws -> S3StoredObject {
      guard let body = objects[key] else { throw ObjectReadError.notFound(key) }
      return S3StoredObject(
        key: key, data: body, etag: "\"e\"", contentType: "image/jpeg", cacheControl: nil,
        contentLength: Int64(body.count), lastModified: nil, metadata: [:])
    }
  }

  private func parse(_ arguments: [String]) throws -> OptimizeCommand {
    try #require(try Pinax.parseAsRoot(["optimize"] + arguments) as? OptimizeCommand)
  }

  /// Two JPEG rows whose hashes match `FakeStore`'s bytes, and one PNG.
  private func catalog() throws -> (
    database: DatabasePool, directory: URL, backend: Backend, store: FakeStore
  ) {
    let (database, directory) = try makeUITestDatabase()
    var store = FakeStore()
    try database.write { db in
      for (key, mime) in [("p/full.jpg", "image/jpeg"), ("p/sq.jpg", "image/jpeg"),
        ("p/mask.png", "image/png")]
      {
        let data = Data("bytes of \(key)".utf8)
        store.objects[key] = data
        _ = try Asset(
          sha256: Hashing.sha256(of: data), backendID: 1, key: key, byteSize: Int64(data.count),
          mime: mime, uploadedAt: "2026-08-01T00:00:00Z", createdAt: "2026-08-01T00:00:00Z",
          updatedAt: "2026-08-01T00:00:00Z"
        ).insertAndFetch(db)
      }
    }
    return (database, directory, try CatalogConfiguration.backend(slug: "r2", in: database), store)
  }

  @Test("Defaults: fifty samples, 2048 pixels, normal compression (30), no metadata")
  func defaults() throws {
    let command = try parse(["--backend", "r2", "--dry-run"])
    #expect(
      command.backend == "r2" && command.prefix == "" && command.name == []
        && command.match == [] && command.asset == [])
    #expect(command.sample.count == 50 && command.seed == nil && command.format == .table)
    #expect(command.options == .default)
    #expect(command.options.quality == 30)
    #expect(command.only == nil && command.formats == [.jpeg, .png])
  }

  @Test("Every option parses, and --name repeats")
  func options() throws {
    let command = try parse([
      "--backend", "r2", "--prefix", "p/", "--name", "full.jpg", "--name", "sq.jpg", "--dry-run",
      "--sample", "all", "--longest-edge", "none", "--compression", "aggressive", "--keep-metadata",
      "--seed", "42", "--format", "json",
    ])
    #expect(command.prefix == "p/" && command.name == ["full.jpg", "sq.jpg"])
    #expect(command.sample.count == nil && command.seed == 42 && command.format == .json)
    #expect(
      command.options
        == CompressionOptions(longestEdge: nil, quality: 64, removesMetadata: false))
    let numeric = try parse(["--backend", "r2", "--dry-run", "--compression", "18"])
    #expect(numeric.options.quality == 18)
    #expect(throws: (any Error).self) {
      try parse(["--backend", "r2", "--dry-run", "--compression", "4"])
    }
    let legacy = try parse(["--backend", "r2", "--dry-run", "--quality", "small"])
    #expect(legacy.options.quality == 62)
    let legacyPercent = try parse(["--backend", "r2", "--dry-run", "--quality", "72"])
    #expect(legacyPercent.options.quality == CompressionQuality.fromLegacyQuality(72))
    #expect(throws: (any Error).self) { try parse(["--backend", "r2", "--dry-run", "--quality", "30"]) }
    #expect(throws: (any Error).self) {
      try parse(["--backend", "r2", "--dry-run", "--compression", "30", "--quality", "85"])
    }
    let sized = try parse(["--backend", "r2", "--dry-run", "--sample", "7", "--longest-edge", "900"])
    #expect(sized.sample.count == 7 && sized.options.longestEdge == 900)
  }

  @Test("--match repeats and is kept as written")
  func match() throws {
    #expect(try parse(["--backend", "r2", "--dry-run"]).match == [])
    let command = try parse([
      "--backend", "r2", "--dry-run", "--match", "status/originals/**/*.jpg", "--match",
      "p/[!a-c]?\\*.jpg",
    ])
    #expect(command.match == ["status/originals/**/*.jpg", "p/[!a-c]?\\*.jpg"])
  }

  @Test("--asset repeats and rejects non-positive or non-numeric IDs")
  func assetOption() throws {
    #expect(try parse(["--backend", "r2", "--dry-run"]).asset == [])
    let command = try parse([
      "--backend", "r2", "--dry-run", "--asset", "4", "--asset", "9",
    ])
    #expect(command.asset == [4, 9])

    for bad in ["--asset=0", "--asset=-1", "--asset=abc"] {
      do {
        _ = try Pinax.parseAsRoot(["optimize", "--backend", "r2", "--dry-run", bad])
        Issue.record("parsed \(bad)")
      } catch {
        #expect(Pinax.exitCode(for: error) == .validationFailure, "\(bad)")
      }
    }
  }

  @Test("--asset narrows the run and shows in help, table, and JSON")
  func assetOutput() async throws {
    let help = OptimizeCommand.helpMessage(for: OptimizeCommand.self)
    #expect(help.contains("--asset <id>"))

    let (database, directory, backend, store) = try catalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fullID = try #require(
      try await database.read { db in
        try Asset.filter(Column("key") == "p/full.jpg").fetchOne(db)?.id
      })
    let sqID = try #require(
      try await database.read { db in
        try Asset.filter(Column("key") == "p/sq.jpg").fetchOne(db)?.id
      })

    func output(_ arguments: [String]) async throws -> String {
      try await parse(["--backend", "r2", "--dry-run"] + arguments)
        .perform(backend: backend, reader: store, database: database).stdout
    }
    func json(_ arguments: [String]) async throws -> [String: Any] {
      let text = try await output(arguments + ["--format", "json"])
      return try #require(
        try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    let table = try await output(["--asset", "\(sqID)", "--asset", "999"])
    #expect(table.contains("assets: \(sqID), 999\n"))
    #expect(table.contains("selected: 1 image, "))
    #expect(table.contains("\nsq.jpg\t1\t"))
    #expect(!table.contains("\nfull.jpg\t"))
    #expect(try await !output([]).contains("assets:"))

    let narrowed = try await json(["--asset", "\(fullID)"])
    #expect(narrowed["asset_ids"] as? [Int64] == [fullID])
    #expect((narrowed["selection"] as? [String: Int])?["images"] == 1)
    #expect(try await json([])["asset_ids"] as? [Int64] == [])
  }

  @Test("--match narrows the run and shows in the table and the JSON")
  func matchOutput() async throws {
    let (database, directory, backend, store) = try catalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    func output(_ arguments: [String]) async throws -> String {
      try await parse(["--backend", "r2", "--dry-run"] + arguments)
        .perform(backend: backend, reader: store, database: database).stdout
    }
    func json(_ arguments: [String]) async throws -> [String: Any] {
      let text = try await output(arguments + ["--format", "json"])
      return try #require(
        try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    let table = try await output(["--match", "p/f*", "--match", "q/**"])
    #expect(table.contains("match: p/f*, q/**\n"))
    #expect(table.contains("selected: 1 image, "))
    #expect(try await !output([]).contains("match:"))

    let narrowed = try await json(["--match", "**/sq.jpg"])
    #expect(narrowed["matches"] as? [String] == ["**/sq.jpg"])
    #expect((narrowed["selection"] as? [String: Int])?["images"] == 1)
    #expect(try await json([])["matches"] as? [String] == [])
  }

  @Test("A bad pattern is rejected while the command line is parsed")
  func badPattern() {
    for pattern in ["", "p/[a", "p/\\", "[]", "[^a]", "[z-a]"] {
      do {
        _ = try Pinax.parseAsRoot(
          ["optimize", "--backend", "r2", "--dry-run", "--match", "p/**", "--match", pattern])
        Issue.record("parsed \(pattern)")
      } catch {
        #expect(Pinax.exitCode(for: error) == .validationFailure, "\(pattern)")
        #expect(Pinax.message(for: error).hasPrefix("--match: Bad pattern"), "\(pattern)")
      }
    }
  }

  @Test("Without --dry-run, and with a bad value, the command line is rejected")
  func badArguments() {
    for arguments in [
      ["--backend", "r2"], ["--backend", "r2", "--apply"], ["--dry-run"],
      ["--backend", "r2", "--dry-run", "--sample", "0"],
      ["--backend", "r2", "--dry-run", "--sample", "some"],
      ["--backend", "r2", "--dry-run", "--longest-edge", "0"],
      ["--backend", "r2", "--dry-run", "--quality", "best"],
      ["--backend", "r2", "--dry-run", "--seed", "-1"],
      ["--backend", "r2", "--dry-run", "--name", "a/full.jpg"],
      ["--backend", "r2", "--dry-run", "--name", ""],
      ["--backend", "r2", "--dry-run", "--only", "gif"],
      ["--backend", "r2", "--dry-run", "--only"],
    ] {
      do {
        _ = try Pinax.parseAsRoot(["optimize"] + arguments)
        Issue.record("parsed \(arguments)")
      } catch {
        #expect(Pinax.exitCode(for: error) == .validationFailure, "\(arguments)")
      }
    }
  }

  @Test("JSON has every key, with null for a missing value")
  func json() async throws {
    let (database, directory, backend, store) = try catalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    let command = try parse([
      "--backend", "r2", "--dry-run", "--sample", "all", "--longest-edge", "none", "--format",
      "json",
    ])
    let output = try await command.perform(backend: backend, reader: store, database: database)
    #expect(output.warnings.isEmpty)
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
    #expect(
      Set(document.keys) == [
        "schema", "mode", "run_id", "backend", "prefix", "names", "matches", "asset_ids",
        "options", "seed", "selection", "sample", "skipped", "hash_mismatch", "read_failures",
        "estimate", "untouched", "by_name", "selected_formats", "formats",
      ])
    #expect(document["schema"] as? String == "pinax.optimize.v1")
    #expect(document["mode"] as? String == "dry_run")
    let options = try #require(document["options"] as? [String: Any])
    #expect(options["longest_edge"] is NSNull)
    #expect(options["fingerprint"] as? String == "v2-enone-s30-m1")
    #expect(options["quality"] as? Int == 30)
    let sample = try #require(document["sample"] as? [String: Any])
    #expect(
      Set(sample.keys) == [
        "requested", "images", "measured", "bytes_before", "bytes_after", "saved_ratio",
      ])
    #expect(sample["requested"] is NSNull)
    #expect(sample["images"] as? Int == 3)
    #expect(
      Set(try #require(document["skipped"] as? [String: Int]).keys) == [
        "not_smaller", "too_many_colors", "transparent", "animated", "unsupported_format", "unreadable",
        "format_would_change", "duplicate_hash", "unsupported_headers",
      ])
    #expect(document["read_failures"] as? [String: Int] == ["not_found": 0, "read_failed": 0])
    let estimate = try #require(document["estimate"] as? [String: Any])
    #expect(estimate["estimate"] as? Bool == true)
    #expect(Set(estimate.keys) == ["estimate", "bytes_after", "saved_bytes"])
    let untouched = try #require(document["untouched"] as? [String: Any])
    #expect(Set(untouched.keys) == ["png", "other", "by_format"])
    #expect((untouched["png"] as? [String: Int])?["images"] == 0)
    #expect((untouched["other"] as? [String: Int])?["images"] == 0)
    #expect((untouched["by_format"] as? [String: Any])?.isEmpty == true)
    #expect(document["selected_formats"] as? [String] == ["jpeg", "png"])
    let formats = try #require(document["formats"] as? [String: [String: Any]])
    #expect(Set(formats.keys) == ["jpeg", "png"])
    let png = try #require(formats["png"])
    #expect(Set(png.keys) == ["selection", "sample", "will_shrink", "skipped", "estimate"])
    #expect((png["selection"] as? [String: Int])?["images"] == 1)
    #expect((formats["jpeg"]?["selection"] as? [String: Int])?["images"] == 2)
    #expect(png["will_shrink"] as? Int == 0)
    let pngSkipped = try #require(png["skipped"] as? [String: Int])
    #expect(pngSkipped["unreadable"] == 1 && pngSkipped["too_many_colors"] == 0)
    let names = try #require(document["by_name"] as? [[String: Any]])
    #expect(Set(names.compactMap { $0["name"] as? String }) == ["full.jpg", "sq.jpg", "mask.png"])
    for row in names {
      #expect(
        Set(row.keys) == [
          "name", "merged_names", "images", "bytes", "sampled", "measured", "sample_bytes_before",
          "sample_bytes_after", "saved_ratio",
        ])
      #expect(row["merged_names"] is NSNull)
    }
  }

  @Test("--only picks one format and counts the other as not included")
  func only() async throws {
    let (database, directory, backend, store) = try catalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    let help = OptimizeCommand.helpMessage(for: OptimizeCommand.self)
    #expect(help.contains("--only <format>"))
    #expect(try parse(["--backend", "r2", "--dry-run", "--only", "JPG"]).formats == [.jpeg])

    let pngOnly = try await parse(["--backend", "r2", "--dry-run", "--only", "png", "--format", "json"])
      .perform(backend: backend, reader: store, database: database).stdout
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(pngOnly.utf8)) as? [String: Any])
    #expect(document["selected_formats"] as? [String] == ["png"])
    #expect((document["selection"] as? [String: Int])?["images"] == 1)
    #expect(Set(try #require(document["formats"] as? [String: Any]).keys) == ["png"])
    let untouched = try #require(document["untouched"] as? [String: Any])
    #expect((untouched["other"] as? [String: Int])?["images"] == 2)
    #expect(
      ((untouched["by_format"] as? [String: Any])?["jpeg"] as? [String: Int])?["images"] == 2)

    let jpegTable = try await parse(["--backend", "r2", "--dry-run", "--only", "jpeg"])
      .perform(backend: backend, reader: store, database: database).stdout
    #expect(jpegTable.contains("selected: 2 images, "))
    #expect(jpegTable.contains("  JPEG: 2, "))
    #expect(!jpegTable.contains("  PNG: "))
    #expect(jpegTable.contains("not included: png 1, "))
  }

  @Test("The table says it is a dry run and lists each name; unread and changed objects warn")
  func table() async throws {
    let (database, directory, backend, full) = try catalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    var store = full
    store.objects["p/full.jpg"] = Data("something else".utf8)
    store.objects["p/sq.jpg"] = nil
    let command = try parse(["--backend", "r2", "--dry-run", "--name", "full.jpg", "--name", "sq.jpg"])
    let output = try await command.perform(backend: backend, reader: store, database: database)
    #expect(output.stdout.hasPrefix("Run 1 · dry run · nothing was changed\n"))
    #expect(output.stdout.contains("prefix: (every key)\n"))
    #expect(output.stdout.contains("names: full.jpg, sq.jpg\n"))
    #expect(output.stdout.contains("hash mismatches: 1\n"))
    #expect(output.stdout.contains("NAME\tSELECTED\tSIZE\tSAMPLE\tBEFORE\tAFTER\tSAVED\n"))
    #expect(output.stdout.contains("\nsq.jpg\t1\t17 B\t1\t-\t-\t-\n"))
    #expect(output.warnings.count == 2)
    #expect(output.warnings.first?.contains("1 of 2 sampled objects differ") == true)
    #expect(output.warnings.last?.contains("pinax runs show 1") == true)
  }

  @Test("Sizes use decimal units")
  func sizes() {
    #expect(OptimizeTable.size(999) == "999 B")
    #expect(OptimizeTable.size(41_200_000) == "41.2 MB")
    #expect(OptimizeTable.size(999_999) == "1.0 MB")
    #expect(OptimizeTable.size(1_920_000_000) == "1.9 GB")
  }

  @Test("An empty selection is not found and an unreadable sample is a remote failure")
  func exitCodes() {
    #expect(
      CLIExit.code(for: OptimizeError.noImages(backend: "r2", prefix: "", names: [])) == 66)
    #expect(
      CLIExit.code(for: OptimizeError.nothingRead(runID: 1, sampled: 2, firstFailure: "x")) == 69)
  }

  @Test("The binary: a bad pattern is 64 before any catalog is opened")
  func binaryBadPattern() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-optimize-glob-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let result = try CLIProcess.run(
      ["optimize", "--backend", "r2", "--dry-run", "--match", "p/[a"], in: directory)
    #expect(result.status == 64)
    #expect(result.stderr.contains("--match: Bad pattern \"p/[a\""))
    #expect(
      !FileManager.default.fileExists(atPath: directory.appendingPathComponent("catalog.sqlite").path))

    let badAsset = try CLIProcess.run(
      ["optimize", "--backend", "r2", "--dry-run", "--asset", "0"], in: directory)
    #expect(badAsset.status == 64)
    #expect(badAsset.stderr.contains("--asset takes a positive asset ID."))
    #expect(
      !FileManager.default.fileExists(atPath: directory.appendingPathComponent("catalog.sqlite").path))
  }

  @Test("The binary: 64 without --dry-run, 66 for an unknown backend or no rows, 78 without credentials")
  func binary() throws {
    let (_, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try CLIProcess.run(["optimize", "--backend", "r2"], in: directory).status == 64)
    #expect(
      try CLIProcess.run(["optimize", "--backend", "nope", "--dry-run"], in: directory).status == 66)
    #expect(
      try CLIProcess.run(["optimize", "--backend", "r2", "--dry-run"], in: directory).status == 78)
    // The shared catalog holds only PNG rows.
    let empty = try CLIProcess.run(
      ["optimize", "--backend", "r2", "--dry-run", "--only", "jpeg"], in: directory,
      environment: ["PINAX_ACCESS_KEY_ID": "test", "PINAX_SECRET_ACCESS_KEY": "test"])
    #expect(empty.status == 66)
    #expect(empty.stderr == "Error: No active JPEG assets on backend r2.\n")
    #expect(empty.stdout.isEmpty)

    let unknownAsset = try CLIProcess.run(
      ["optimize", "--backend", "r2", "--dry-run", "--asset", "999"], in: directory,
      environment: ["PINAX_ACCESS_KEY_ID": "test", "PINAX_SECRET_ACCESS_KEY": "test"])
    #expect(unknownAsset.status == 66)
    #expect(
      unknownAsset.stderr
        == "Error: No active JPEG or PNG assets on backend r2 with asset ID 999.\n")
    #expect(unknownAsset.stdout.isEmpty)
  }

  @Test("--apply rejects limit over cap, missing required flags, and mixed filter or compression options")
  func applyValidation() {
    for arguments in [
      ["--apply"],
      ["--apply", "--from-run", "1"],
      ["--apply", "--originals-dir", "/tmp/orig"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--limit", "0"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--limit", "101"],
      ["--dry-run", "--apply", "--backend", "r2", "--from-run", "1", "--originals-dir", "/tmp/orig"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--backend", "r2"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--prefix", "p/"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--name", "full.jpg"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--match", "p/**"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--asset", "1"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--longest-edge", "1024"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--compression", "64"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--quality", "medium"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--keep-metadata"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--sample", "10"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--seed", "7"],
      ["--apply", "--from-run", "1", "--originals-dir", "/tmp/orig", "--only", "png"],
    ] {
      do {
        _ = try Pinax.parseAsRoot(["optimize"] + arguments)
        Issue.record("parsed \(arguments)")
      } catch {
        #expect(Pinax.exitCode(for: error) == .validationFailure, "\(arguments)")
      }
    }
  }

  @Test("The binary: --apply without --confirm prints plan and exits 77 without writing anything; bad --from-run exits 66 or 77")
  func binaryApplyUnconfirmedAndFromRunErrors() throws {
    let (database, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let originalsDir = directory.appendingPathComponent("originals", isDirectory: true)

    // Unknown run -> 66.
    let missing = try CLIProcess.run(
      ["optimize", "--apply", "--from-run", "999", "--originals-dir", originalsDir.path],
      in: directory)
    #expect(missing.status == 66)

    // Non-optimize run -> 77.
    let otherRunID = try RunLog.start(
      kind: .rewrite, backendID: 1, dryRun: true, params: ["test": true], in: database)
    try RunLog.finish(otherRunID, state: .finished, summary: RewriteRunSummary(), in: database)
    let wrongKind = try CLIProcess.run(
      ["optimize", "--apply", "--from-run", "\(otherRunID)", "--originals-dir", originalsDir.path],
      in: directory)
    #expect(wrongKind.status == 77)

    // Real dry-run optimize run with selection -> unconfirmed --apply exits 77, prints plan, writes nothing.
    let params = OptimizeRunParams(
      backend: "r2", prefix: "p/", names: ["full.jpg"], matches: ["p/**/*.jpg"], assetIDs: [1],
      options: CompressionOptions(longestEdge: 1600, quality: 75, removesMetadata: true),
      sample: 10, seed: 1)
    let dryRunID = try RunLog.start(
      kind: .optimize, backendID: 1, dryRun: true, params: params, in: database)
    try RunLog.append(
      .optimizeSelected(
        OptimizeSelectedEvent(
          seed: 1, sample: 1,
          images: [
            OptimizeSelectedImage(
              assetID: 1, key: "p/sub/full.jpg", sha256: String(repeating: "a", count: 64),
              bytes: 250_000)
          ])),
      to: dryRunID, in: database)
    try RunLog.finish(dryRunID, state: .finished, summary: RewriteRunSummary(), in: database)

    let unconfirmed = try CLIProcess.run(
      [
        "optimize", "--apply", "--from-run", "\(dryRunID)", "--originals-dir", originalsDir.path,
        "--limit", "10",
      ],
      in: directory)
    #expect(unconfirmed.status == 77)
    #expect(unconfirmed.stdout.contains("p/sub/full.jpg"))
    #expect(unconfirmed.stdout.contains("250.0 kB"))
    #expect(unconfirmed.stdout.contains("limit: 10"))
    #expect(unconfirmed.stdout.contains("match: p/**/*.jpg"))
    #expect(unconfirmed.stdout.contains("assets: 1"))
    #expect(!FileManager.default.fileExists(atPath: originalsDir.path))

    let unconfirmedJSON = try CLIProcess.run(
      [
        "optimize", "--apply", "--from-run", "\(dryRunID)", "--originals-dir", originalsDir.path,
        "--limit", "10", "--format", "json",
      ],
      in: directory)
    #expect(unconfirmedJSON.status == 77)
    let planDoc = try #require(
      try JSONSerialization.jsonObject(with: Data(unconfirmedJSON.stdout.utf8)) as? [String: Any])
    #expect(planDoc["mode"] as? String == "apply_plan")
    #expect(planDoc["asset_ids"] as? [Int] == [1])
  }

  @Test("--apply --confirm inherits dry-run filters and options, formats table and JSON, and emits Cloudflare cache note")
  func applyInheritsAndFormats() async throws {
    let (database, directory, backend, store) = try catalog()
    defer { try? FileManager.default.removeItem(at: directory) }
    let originalsDir = directory.appendingPathComponent("originals", isDirectory: true)

    let dryRun = try await OptimizeDryRun.run(
      backend: backend,
      prefix: "p/",
      names: ["full.jpg"],
      matches: ["p/*.jpg"],
      assetIDs: [1],
      options: CompressionOptions(longestEdge: 1200, quality: 75, removesMetadata: true),
      sample: nil,
      reader: store,
      database: database
    )

    let uploader = StubApplyUploader()
    let header = StubApplyHeader()

    let tableCmd = try parse([
      "--apply", "--from-run", "\(dryRun.runID)", "--originals-dir", originalsDir.path, "--confirm",
    ])
    let tableOut = try await tableCmd.performApply(
      originalsDir: originalsDir, reader: store, uploader: uploader, header: header,
      database: database)
    #expect(tableOut.stdout.contains("prefix: p/\n"))
    #expect(tableOut.stdout.contains("names: full.jpg\n"))
    #expect(tableOut.stdout.contains("match: p/*.jpg\n"))
    #expect(tableOut.stdout.contains("assets: 1\n"))
    #expect(tableOut.stdout.contains("p/full.jpg"))
    #expect(
      tableOut.stderrNotes.contains(
        "Cloudflare keeps serving the old copies until you purge its cache."))

    let jsonCmd = try parse([
      "--apply", "--from-run", "\(dryRun.runID)", "--originals-dir", originalsDir.path, "--confirm",
      "--format", "json",
    ])
    let jsonOut = try await jsonCmd.performApply(
      originalsDir: originalsDir, reader: store, uploader: uploader, header: header,
      database: database)
    let doc = try #require(
      try JSONSerialization.jsonObject(with: Data(jsonOut.stdout.utf8)) as? [String: Any])
    #expect(doc["schema"] as? String == "pinax.optimize.v1")
    #expect(doc["mode"] as? String == "apply")
    #expect(doc["prefix"] as? String == "p/")
    #expect(doc["names"] as? [String] == ["full.jpg"])
    #expect(doc["matches"] as? [String] == ["p/*.jpg"])
    #expect(doc["asset_ids"] as? [Int] == [1])
  }

  @Test("OptimizeError apply cases map to the expected exit codes")
  func applyExitCodes() {
    #expect(CLIExit.code(for: OptimizeError.runNotFound(1)) == 66)
    #expect(CLIExit.code(for: OptimizeError.notAnOptimizeDryRun(1)) == 77)
    #expect(CLIExit.code(for: OptimizeError.missingSelection(1)) == 77)
    #expect(CLIExit.code(for: OptimizeError.limitExceeded(requested: 101, maximum: 100)) == 64)
    #expect(CLIExit.code(for: OptimizeError.busy("busy")) == 77)
    #expect(CLIExit.code(for: OptimizeError.consecutiveRemoteFailures(runID: 1, count: 3, lastFailure: "500")) == 69)
    #expect(CLIExit.code(for: OptimizeError.originalsVerificationFailed(key: "a.jpg", path: "/x")) == 1)
  }
}

private struct StubApplyUploader: Uploader {
  func upload(_ request: UploadRequest) async throws -> UploadResult {
    UploadResult(key: request.key, etag: "\"new\"")
  }
  func exists(key: String) async throws -> Bool { true }
}

private struct StubApplyHeader: ObjectHeading {
  func headObject(key: String) async throws -> S3ObjectHead {
    S3ObjectHead(key: key, byteSize: 0, mime: nil, lastModified: nil, metadata: [:])
  }
}
