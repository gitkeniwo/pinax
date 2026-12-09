import Foundation
import GRDB
import Testing

@testable import CatalogCore

/// Tests in-place JPEG and PNG optimization apply behavior against an in-memory stub
/// bucket and temporary catalog / originals directories.
@Suite(.serialized) struct OptimizeApplyTests {
  private static let big = jpeg(seed: 11, quality: 1.0)
  private static let otherBig = jpeg(seed: 12, quality: 1.0)
  private static let thirdBig = jpeg(seed: 13, quality: 1.0)
  private static let fourthBig = jpeg(seed: 14, quality: 1.0)
  private static let fifthBig = jpeg(seed: 16, quality: 1.0)
  private static let small = jpeg(seed: 15, quality: 0.4)

  private static func jpeg(seed: UInt64, quality: Double) -> Data {
    try! CompressionFixtures.jpeg(
      CompressionFixtures.photo(width: 900, height: 600, seed: seed), quality: quality)
  }

  private static func copy(of data: Data, options: CompressionOptions = .default) -> CompressedImage {
    ImageCompressor.compress(data, options: options).compressedImage!
  }

  // MARK: - Strict execution order & originals safety

  @Test("Order: GET -> save & verify original -> object_planned -> PUT -> commit transaction")
  func executionOrder() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    let id = try fixture.add("p/photo.jpg", data: Self.big, metadata: [
      "orig-filename": MetadataValueCodec.encode("假期 照片.jpg"),
      "source-url": "https://origin.invalid/a.jpg",
    ])
    let dryRunID = try await fixture.dryRun()

    let trace = Trace()
    let expectedOriginalPath = fixture.originalsDir
      .appendingPathComponent("r2/p/photo.jpg")
    let reader = StubStore(objects: fixture.objects) { key in
      trace.record("GET:\(key)")
    }
    let uploader = ApplyRecordingUploader { request in
      // Original must already exist on disk and match hash before PUT.
      let saved = try? Data(contentsOf: expectedOriginalPath)
      #expect(saved == Self.big)
      // object_planned must already be recorded before PUT.
      let events = (try? RunLog.events(of: dryRunID + 1, in: fixture.database)) ?? []
      #expect(events.contains { if case .objectPlanned = $0.event { return true }; return false })
      // Asset row must NOT be updated yet before PUT finishes.
      let row = try? fixture.database.read { db in try Asset.fetchOne(db, key: id) }
      #expect(row?.sha256 == Hashing.sha256(of: Self.big))
      trace.record("PUT:\(request.key)")
      return UploadResult(key: request.key, etag: "\"etag-new\"")
    }

    let result = try await CatalogOptimize.apply(
      fromRunID: dryRunID,
      originalsDir: fixture.originalsDir,
      reader: reader,
      uploader: uploader,
      header: reader,
      database: fixture.database,
      gate: ExternalMigration.MigrationGate(),
      afterUpload: nil
    )

    #expect(result.report.optimized == 1)
    #expect(trace.steps == ["GET:p/photo.jpg", "PUT:p/photo.jpg"])

    let expectedCopy = Self.copy(of: Self.big)
    let expectedNewSHA = Hashing.sha256(of: expectedCopy.data)
    let updated = try #require(
      try await fixture.database.read { db in try Asset.fetchOne(db, key: id) })
    #expect(updated.sha256 == expectedNewSHA)
    #expect(updated.sourceSHA256 == Hashing.sha256(of: Self.big))
    #expect(updated.byteSize == Int64(expectedCopy.byteSize))
    #expect(updated.width == expectedCopy.width)
    #expect(updated.height == expectedCopy.height)
    #expect(UploadCompressionFacts.fingerprint(inMeta: updated.meta) == CompressionOptions.default.fingerprint)

    let events = try RunLog.events(of: result.runID, in: fixture.database)
    let types = events.map { $0.event.type }
    #expect(types == ["object_planned", "object_committed", "run_finished"])
  }

  @Test("When saving the original fails, zero PUTs are sent and the run stops immediately")
  func originalSaveFailurePreventsPut() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    _ = try fixture.add("p/photo.jpg", data: Self.big)
    let dryRunID = try await fixture.dryRun()

    // Point originalsDir at a regular file so creating subdirectories fails.
    let blockingFile = fixture.directory.appendingPathComponent("not-a-directory")
    try Data("x".utf8).write(to: blockingFile)

    let reader = StubStore(objects: fixture.objects)
    let uploader = ApplyRecordingUploader { _ in
      Issue.record("PUT must not be called when saving the original fails")
      return UploadResult(key: "", etag: nil)
    }

    do {
      _ = try await CatalogOptimize.apply(
        fromRunID: dryRunID,
        originalsDir: blockingFile,
        reader: reader,
        uploader: uploader,
        header: reader,
        database: fixture.database,
        gate: ExternalMigration.MigrationGate(),
        afterUpload: nil
      )
      Issue.record("Expected originalsVerificationFailed")
    } catch let OptimizeError.originalsVerificationFailed(key, _) {
      #expect(key == "p/photo.jpg")
    }
    #expect(uploader.requests.isEmpty)
  }

  // MARK: - PUT headers, Cache-Control, non-ASCII metadata, earliest source_sha256

  @Test("PUT carries GET ETag, exact Content-Type and Cache-Control (or omits it), decoded metadata, and preserves earliest source_sha256")
  func putHeadersAndMetadata() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    let earliestSHA = String(repeating: "f", count: 64)
    let id1 = try fixture.add(
      "p/with-cc.jpg",
      data: Self.big,
      etag: "\"etag-cc\"",
      contentType: "image/jpeg; charset=binary",
      cacheControl: "public, max-age=3600",
      metadata: [
        "orig-filename": MetadataValueCodec.encode("风景 2026.jpg"),
        "source-url": "https://cdn.invalid/pic.jpg",
      ],
      sourceSHA256: earliestSHA,
      meta: #"{"custom":"keep"}"#
    )
    _ = try fixture.add(
      "p/no-cc.jpg",
      data: Self.otherBig,
      etag: "\"etag-nocc\"",
      contentType: "image/jpeg",
      cacheControl: nil,
      metadata: [:]
    )

    let dryRunID = try await fixture.dryRun()
    let reader = StubStore(objects: fixture.objects)
    let uploader = ApplyRecordingUploader()

    let result = try await CatalogOptimize.apply(
      fromRunID: dryRunID,
      originalsDir: fixture.originalsDir,
      reader: reader,
      uploader: uploader,
      header: reader,
      database: fixture.database,
      gate: ExternalMigration.MigrationGate(),
      afterUpload: nil
    )
    #expect(result.report.optimized == 2)
    #expect(uploader.requests.count == 2)

    let reqCC = try #require(uploader.requests.first { $0.key == "p/with-cc.jpg" })
    #expect(reqCC.ifMatch == "\"etag-cc\"")
    #expect(reqCC.createOnly == false)
    #expect(reqCC.mime == "image/jpeg; charset=binary")
    #expect(reqCC.cacheControl == "public, max-age=3600")
    #expect(reqCC.omitCacheControl == false)
    #expect(reqCC.metadata["source-sha256"] == earliestSHA)
    // Decoded back to raw UTF-8 so S3Uploader encodes it once instead of double-encoding.
    #expect(reqCC.metadata["orig-filename"] == "风景 2026.jpg")
    #expect(reqCC.metadata["source-url"] == "https://cdn.invalid/pic.jpg")
    // Verify via S3Uploader encoding that it is NOT double-encoded.
    #expect(
      MetadataValueCodec.encode(reqCC.metadata["orig-filename"]!)
        == MetadataValueCodec.encode("风景 2026.jpg"))
    #expect(
      Set(reqCC.metadata.keys).isSubset(of: [
        "sha256", "source-sha256", "width", "height", "orig-filename", "source-url",
      ]))

    let reqNoCC = try #require(uploader.requests.first { $0.key == "p/no-cc.jpg" })
    #expect(reqNoCC.ifMatch == "\"etag-nocc\"")
    #expect(reqNoCC.cacheControl == nil)
    #expect(reqNoCC.omitCacheControl == true)

    // Existing source_sha256 and custom meta keys are preserved in DB.
    let updated1 = try #require(
      try await fixture.database.read { db in try Asset.fetchOne(db, key: id1) })
    #expect(updated1.sourceSHA256 == earliestSHA)
    let metaObj = try #require(
      try JSONSerialization.jsonObject(with: Data(updated1.meta.utf8)) as? [String: Any])
    #expect(metaObj["custom"] as? String == "keep")
    #expect(metaObj["compression"] != nil)
  }

  // MARK: - 412, 500, consecutive 3 failures, gzip lengthMismatch

  @Test("412 skips without touching row; 500 continues; 3 consecutive remote failures stop the run; gzip does not count")
  func remoteErrorsAndGzip() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    let id412 = try fixture.add("p/1-conflict.jpg", data: Self.big)
    let id500 = try fixture.add("p/2-error.jpg", data: Self.otherBig)
    let idOK = try fixture.add("p/3-ok.jpg", data: Self.thirdBig)
    let dryRunID = try await fixture.dryRun()

    let reader = StubStore(objects: fixture.objects)
    let uploader = ApplyRecordingUploader { req in
      if req.key == "p/1-conflict.jpg" { throw UploaderError.preconditionFailed(key: req.key) }
      if req.key == "p/2-error.jpg" { throw S3UploaderError.http(statusCode: 500, body: "boom") }
      return UploadResult(key: req.key, etag: "\"new\"")
    }

    let result = try await CatalogOptimize.apply(
      fromRunID: dryRunID,
      originalsDir: fixture.originalsDir,
      reader: reader,
      uploader: uploader,
      header: reader,
      database: fixture.database,
      gate: ExternalMigration.MigrationGate(),
      afterUpload: nil
    )
    #expect(result.report.optimized == 1)
    #expect(result.report.skipped[OptimizeApplySkipReason.changedInBucket.rawValue] == 1)
    #expect(result.report.failed == 1)
    #expect(try fixture.sha(of: id412) == Hashing.sha256(of: Self.big))
    #expect(try fixture.sha(of: id500) == Hashing.sha256(of: Self.otherBig))
    #expect(try fixture.sha(of: idOK) != Hashing.sha256(of: Self.thirdBig))

    // Now test 3 consecutive remote failures, with a gzip lengthMismatch in between
    // that must be recorded as unsupported_headers and NOT count toward the 3.
    let fixture2 = try Fixture()
    defer { fixture2.remove() }

    // Sizes descending so order is deterministic: a (largest) -> b -> c -> d -> e
    _ = try fixture2.add("p/a.jpg", data: Self.big, byteSizeOverride: 500_000)
    _ = try fixture2.add("p/b-gzip.jpg", data: Self.otherBig, byteSizeOverride: 400_000)
    _ = try fixture2.add("p/c.jpg", data: Self.thirdBig, byteSizeOverride: 300_000)
    _ = try fixture2.add("p/d.jpg", data: Self.fourthBig, byteSizeOverride: 200_000)
    _ = try fixture2.add("p/e-unreached.jpg", data: Self.fifthBig, byteSizeOverride: 100_000)
    let dryRun2 = try await fixture2.dryRun()

    let readErrors: [String: Error] = [
      "p/a.jpg": S3UploaderError.http(statusCode: 500, body: "err1"),
      "p/b-gzip.jpg": ObjectReadError.lengthMismatch(
        key: "p/b-gzip.jpg", expected: 40, received: 4000, contentEncoding: "gzip"),
      "p/c.jpg": S3UploaderError.http(statusCode: 502, body: "err2"),
      "p/d.jpg": S3UploaderError.http(statusCode: 503, body: "err3"),
    ]
    let reader2 = StubStore(objects: fixture2.objects, readErrors: readErrors)
    let uploader2 = ApplyRecordingUploader()

    do {
      _ = try await CatalogOptimize.apply(
        fromRunID: dryRun2,
        originalsDir: fixture2.originalsDir,
        reader: reader2,
        uploader: uploader2,
        header: reader2,
        database: fixture2.database,
        gate: ExternalMigration.MigrationGate(),
        afterUpload: nil
      )
      Issue.record("Expected consecutiveRemoteFailures")
    } catch let OptimizeError.consecutiveRemoteFailures(runID, count, _) {
      #expect(count == 3)
      let events = try RunLog.events(of: runID, in: fixture2.database)
      // p/b-gzip.jpg must be skipped with unsupported_headers, NOT failed.
      let gzipSkip = events.compactMap { record -> ObjectSkippedEvent? in
        if case let .objectSkipped(e) = record.event, e.key == "p/b-gzip.jpg" { return e }
        return nil
      }.first
      #expect(gzipSkip?.reason == .unsupportedHeaders)
      // p/e-unreached.jpg must never be reached.
      #expect(!events.contains { $0.event.summaryLine.contains("p/e-unreached.jpg") })
      let run = try #require(try RunLog.run(runID, in: fixture2.database))
      #expect(run.state == .failed)
    }
    _ = readErrors
  }

  // MARK: - Skip reasons: changed_since_dry_run, hash_mismatch, originals_conflict, duplicate_hash

  @Test("Skips changed_since_dry_run, hash_mismatch, originals_conflict, and duplicate_hash safely")
  func skipReasons() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    let idChanged = try fixture.add("p/changed.jpg", data: Self.big)
    _ = try fixture.add("p/mismatch.jpg", data: Self.otherBig)
    _ = try fixture.add("p/conflict.jpg", data: Self.thirdBig)
    _ = try fixture.add("p/dup.jpg", data: Self.fourthBig)

    let dryRunID = try await fixture.dryRun()

    // 1. Mutate row sha after dry run -> changed_since_dry_run
    try await fixture.database.write { db in
      try db.execute(
        sql: "UPDATE asset SET sha256 = ? WHERE id = ?",
        arguments: [String(repeating: "1", count: 64), idChanged])
    }

    // 2. Replace bucket bytes for p/mismatch.jpg -> hash_mismatch
    var objects = fixture.objects
    let mismatchObj = objects["p/mismatch.jpg"]!
    objects["p/mismatch.jpg"] = S3StoredObject(
      key: mismatchObj.key, data: Data("corrupted".utf8), etag: mismatchObj.etag,
      contentType: mismatchObj.contentType, cacheControl: mismatchObj.cacheControl,
      contentLength: 9, lastModified: nil, metadata: [:])

    // 3. Pre-populate conflicting original file -> originals_conflict (must NOT overwrite)
    let conflictPath = fixture.originalsDir.appendingPathComponent("r2/p/conflict.jpg")
    try FileManager.default.createDirectory(
      at: conflictPath.deletingLastPathComponent(), withIntermediateDirectories: true)
    let userBytes = Data("user-file-do-not-overwrite".utf8)
    try userBytes.write(to: conflictPath)

    // 4. Seed another asset with p/dup.jpg's post-compression hash -> duplicate_hash
    let dupNewSHA = Hashing.sha256(of: Self.copy(of: Self.fourthBig).data)
    _ = try fixture.add("p/existing-copy.jpg", data: Self.small, shaOverride: dupNewSHA)

    let reader = StubStore(objects: objects)
    let uploader = ApplyRecordingUploader()

    let result = try await CatalogOptimize.apply(
      fromRunID: dryRunID,
      originalsDir: fixture.originalsDir,
      reader: reader,
      uploader: uploader,
      header: reader,
      database: fixture.database,
      gate: ExternalMigration.MigrationGate(),
      afterUpload: nil
    )

    #expect(result.report.optimized == 0)
    #expect(result.report.skipped[OptimizeApplySkipReason.changedSinceDryRun.rawValue] == 1)
    #expect(result.report.skipped[OptimizeApplySkipReason.hashMismatch.rawValue] == 1)
    #expect(result.report.skipped[OptimizeApplySkipReason.originalsConflict.rawValue] == 1)
    #expect(result.report.skipped[OptimizeApplySkipReason.duplicateHash.rawValue] == 1)
    #expect(uploader.requests.isEmpty)
    // User's conflicting file was NOT overwritten.
    #expect(try Data(contentsOf: conflictPath) == userBytes)
  }

  // MARK: - Largest-first batching, permanent skip exclusion, cross-process lock

  @Test("Largest-first ordering, limit cap, and skipping already-committed or permanently skipped assets on next run")
  func batchingAndReapplication() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    _ = try fixture.add("p/small.jpg", data: Self.big, byteSizeOverride: 100_000)
    _ = try fixture.add("p/large.jpg", data: Self.otherBig, byteSizeOverride: 300_000)
    _ = try fixture.add(
      "p/foreign.jpg", data: Self.thirdBig,
      otherHeaders: ["Content-Disposition": "attachment"], byteSizeOverride: 200_000)
    let dryRunID = try await fixture.dryRun()

    let reader = StubStore(objects: fixture.objects)
    let uploader = ApplyRecordingUploader()

    // First batch of limit 2 picks p/large.jpg (committed) and p/foreign.jpg (permanently skipped).
    let first = try await CatalogOptimize.apply(
      fromRunID: dryRunID,
      originalsDir: fixture.originalsDir,
      limit: 2,
      reader: reader,
      uploader: uploader,
      header: reader,
      database: fixture.database,
      gate: ExternalMigration.MigrationGate(),
      afterUpload: nil
    )
    #expect(first.report.items.map(\.key) == ["p/large.jpg", "p/foreign.jpg"])
    #expect(first.report.optimized == 1)
    #expect(first.report.skipped[OptimizeApplySkipReason.unsupportedHeaders.rawValue] == 1)

    // Second batch only has p/small.jpg left.
    let plan2 = try CatalogOptimize.plan(fromRunID: dryRunID, in: fixture.database)
    #expect(plan2.candidates.map(\.key) == ["p/small.jpg"])
  }

  @Test("plan excludes assets measured as not_smaller while keeping smaller and unmeasured assets")
  func planExcludesNotSmaller() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    for index in 0..<21 {
      _ = try fixture.add("p/not-smaller-\(index).jpg", data: Self.small + Data([UInt8(index)]))
    }
    _ = try fixture.add("p/smaller-1.jpg", data: Self.big)
    _ = try fixture.add("p/smaller-2.jpg", data: Self.otherBig)
    _ = try fixture.add("p/smaller-3.jpg", data: Self.thirdBig)

    let dryRunID = try await fixture.dryRun()
    let plan = try CatalogOptimize.plan(fromRunID: dryRunID, in: fixture.database)
    #expect(plan.totalRemaining == 3)
    #expect(
      Set(plan.candidates.map(\.key)) == ["p/smaller-1.jpg", "p/smaller-2.jpg", "p/smaller-3.jpg"])

    // When every measured asset is not_smaller, plan returns zero candidates.
    let allSmallFixture = try Fixture()
    defer { allSmallFixture.remove() }
    for index in 0..<3 {
      _ = try allSmallFixture.add("p/small-\(index).jpg", data: Self.small + Data([UInt8(index)]))
    }
    let allSmallDryRunID = try await allSmallFixture.dryRun()
    let emptyPlan = try CatalogOptimize.plan(fromRunID: allSmallDryRunID, in: allSmallFixture.database)
    #expect(emptyPlan.totalRemaining == 0)
    #expect(emptyPlan.candidates.isEmpty)

    // Partial sample: measured not_smaller is excluded, while smaller and unmeasured remain eligible.
    let partialFixture = try Fixture()
    defer { partialFixture.remove() }
    let smallerID = try partialFixture.add("p/a-smaller.jpg", data: Self.big)
    let notSmallerID = try partialFixture.add("p/b-not-smaller.jpg", data: Self.small)
    let unmeasuredID = try partialFixture.add("p/c-unmeasured.jpg", data: Self.otherBig)
    let partialDryRunID = try RunLog.start(
      kind: .optimize, backendID: partialFixture.backend.id, dryRun: true,
      params: OptimizeRunParams(
        backend: "r2", prefix: "", names: [], options: .default, sample: 2, seed: 1),
      in: partialFixture.database)
    try RunLog.append(
      .optimizeSelected(
        OptimizeSelectedEvent(
          seed: 1, sample: 2,
          images: [
            OptimizeSelectedImage(
              assetID: smallerID, key: "p/a-smaller.jpg",
              sha256: Hashing.sha256(of: Self.big), bytes: Int64(Self.big.count)),
            OptimizeSelectedImage(
              assetID: notSmallerID, key: "p/b-not-smaller.jpg",
              sha256: Hashing.sha256(of: Self.small), bytes: Int64(Self.small.count)),
            OptimizeSelectedImage(
              assetID: unmeasuredID, key: "p/c-unmeasured.jpg",
              sha256: Hashing.sha256(of: Self.otherBig), bytes: Int64(Self.otherBig.count)),
          ])),
      to: partialDryRunID, in: partialFixture.database)
    try RunLog.append(
      .objectMeasured(
        ObjectMeasuredEvent(
          assetID: smallerID, key: "p/a-smaller.jpg", outcome: .smaller,
          bytesBefore: Int64(Self.big.count), bytesAfter: 10_000)),
      to: partialDryRunID, in: partialFixture.database)
    try RunLog.append(
      .objectMeasured(
        ObjectMeasuredEvent(
          assetID: notSmallerID, key: "p/b-not-smaller.jpg", outcome: .notSmaller,
          bytesBefore: Int64(Self.small.count))),
      to: partialDryRunID, in: partialFixture.database)
    try RunLog.finish(
      partialDryRunID, state: .finished, summary: RewriteRunSummary(), in: partialFixture.database)

    let partialPlan = try CatalogOptimize.plan(
      fromRunID: partialDryRunID, in: partialFixture.database)
    #expect(partialPlan.totalRemaining == 2)
    #expect(
      Set(partialPlan.candidates.map(\.key)) == ["p/a-smaller.jpg", "p/c-unmeasured.jpg"])
  }

  @Test("A PNG is replaced by a PNG at the same key; one with too many colors is left alone")
  func pngApply() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let screenshot = try CompressionFixtures.png(
      CompressionFixtures.appScreenshot(width: 1440, height: 900))
    let photo = try CompressionFixtures.png(
      CompressionFixtures.photo(width: 800, height: 600, noise: 10))
    let shotID = try fixture.add(
      "p/shot.png", data: screenshot, contentType: "image/png", mime: "image/png")
    let photoID = try fixture.add(
      "p/photo.png", data: photo, contentType: "image/png", mime: "image/png")

    // A measured PNG that a palette can't hold is not planned again.
    let measuredRunID = try await fixture.dryRun()
    let measuredPlan = try CatalogOptimize.plan(fromRunID: measuredRunID, in: fixture.database)
    #expect(measuredPlan.candidates.map(\.key) == ["p/shot.png"])
    #expect(measuredPlan.totalRemaining == 1)

    // A sample that missed both: the apply checks each one itself.
    let dryRunID = try RunLog.start(
      kind: .optimize, backendID: fixture.backend.id, dryRun: true,
      params: OptimizeRunParams(
        backend: "r2", prefix: "", names: [], options: .default, sample: 0, seed: 1),
      in: fixture.database)
    try RunLog.append(
      .optimizeSelected(
        OptimizeSelectedEvent(
          seed: 1, sample: 0,
          images: [
            OptimizeSelectedImage(
              assetID: shotID, key: "p/shot.png", sha256: Hashing.sha256(of: screenshot),
              bytes: Int64(screenshot.count)),
            OptimizeSelectedImage(
              assetID: photoID, key: "p/photo.png", sha256: Hashing.sha256(of: photo),
              bytes: Int64(photo.count)),
          ])),
      to: dryRunID, in: fixture.database)
    try RunLog.finish(dryRunID, state: .finished, summary: RewriteRunSummary(), in: fixture.database)

    let reader = StubStore(objects: fixture.objects)
    let uploader = ApplyRecordingUploader()
    let result = try await CatalogOptimize.apply(
      fromRunID: dryRunID, originalsDir: fixture.originalsDir, reader: reader,
      uploader: uploader, header: reader, database: fixture.database,
      gate: ExternalMigration.MigrationGate(), afterUpload: nil)

    #expect(result.report.optimized == 1)
    #expect(result.report.skipped[OptimizeApplySkipReason.tooManyColors.rawValue] == 1)
    let request = try #require(uploader.requests.first)
    #expect(uploader.requests.count == 1)
    #expect(request.key == "p/shot.png" && request.mime == "image/png")
    #expect(request.ifMatch == "\"etag-1\"" && !request.createOnly)
    #expect(ImageCompressor.sourceMime(of: request.data) == "image/png")
    #expect(request.data.count < screenshot.count)
    let saved = try Data(
      contentsOf: fixture.originalsDir.appendingPathComponent("r2/p/shot.png"))
    #expect(saved == screenshot)
    #expect(
      !FileManager.default.fileExists(
        atPath: fixture.originalsDir.appendingPathComponent("r2/p/photo.png").path))

    let shot = try #require(
      try await fixture.database.read { db in try Asset.fetchOne(db, key: shotID) })
    #expect(shot.mime == "image/png" && shot.key == "p/shot.png")
    #expect(shot.sha256 == Hashing.sha256(of: request.data))
    #expect(shot.sourceSHA256 == Hashing.sha256(of: screenshot))
    #expect(try fixture.sha(of: photoID) == Hashing.sha256(of: photo))
    let skipped = try RunLog.events(of: result.runID, in: fixture.database).compactMap {
      record -> ObjectSkippedEvent? in
      if case let .objectSkipped(event) = record.event { return event }
      return nil
    }
    #expect(skipped.map(\.key) == ["p/photo.png"] && skipped.first?.reason == .tooManyColors)
  }

  @Test("Blocks when another live optimize or migration run is active")
  func crossProcessLock() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    _ = try fixture.add("p/a.jpg", data: Self.big)
    let dryRunID = try await fixture.dryRun()

    _ = try RunLog.start(
      kind: .externalMigrate, backendID: fixture.backend.id, dryRun: false,
      params: ["test": true], in: fixture.database)

    let reader = StubStore(objects: fixture.objects)
    let uploader = ApplyRecordingUploader()
    do {
      _ = try await CatalogOptimize.apply(
        fromRunID: dryRunID,
        originalsDir: fixture.originalsDir,
        reader: reader,
        uploader: uploader,
        header: reader,
        database: fixture.database,
        processExists: { _ in true },
        gate: ExternalMigration.MigrationGate(),
        afterUpload: nil
      )
      Issue.record("Expected OptimizeError.busy")
    } catch OptimizeError.busy {
      // expected
    }
    #expect(uploader.requests.isEmpty)

    // The same check, as the app asks it: the run's own process is left out.
    let run = try #require(
      try CatalogOptimize.activeRun(in: fixture.database, processExists: { _ in true }))
    #expect(run.kind == "external_migrate")
    #expect(
      try CatalogOptimize.activeRun(
        in: fixture.database, excludingPID: run.pid, processExists: { _ in true }) == nil)
    #expect(try CatalogOptimize.activeRun(in: fixture.database, processExists: { _ in false }) == nil)
  }

  // MARK: - Whole-repo guards & README safety rule

  @Test("Only CatalogOptimize passes ifMatch and only S3Uploader sets the If-Match HTTP header")
  func ifMatchLivesInOneModule() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let sources = root.appendingPathComponent("Sources")
    let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
    var ifMatchCalls: [String] = []
    var ifMatchHeaderLiterals: [String] = []

    while let url = enumerator?.nextObject() as? URL {
      guard url.pathExtension == "swift" else { continue }
      let relative = url.path.replacingOccurrences(of: sources.path + "/", with: "")
      let text = try String(contentsOf: url, encoding: .utf8)
      for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
      {
        let code = line.trimmingCharacters(in: .whitespaces)
        guard !code.hasPrefix("//") else { continue }
        if code.contains("ifMatch:") && !relative.hasSuffix("Uploader.swift") {
          ifMatchCalls.append("\(relative):\(index + 1)")
        }
        if code.contains("\"If-Match\"") {
          ifMatchHeaderLiterals.append("\(relative):\(index + 1)")
        }
      }
    }

    #expect(ifMatchCalls.count == 1)
    #expect(ifMatchCalls.first?.hasPrefix("CatalogCore/Optimize/CatalogOptimize.swift:") == true)
    #expect(ifMatchHeaderLiterals.count == 1)
    #expect(ifMatchHeaderLiterals.first?.hasPrefix("CatalogCore/Upload/S3Uploader.swift:") == true)
  }

  @Test("CONTRIBUTING Safety rules include the overwrite rule")
  func contributingContainsOverwriteSafetyRule() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let rules = try String(contentsOf: root.appendingPathComponent("CONTRIBUTING.md"), encoding: .utf8)
    #expect(rules.contains("Pinax overwrites an existing object only in `CatalogOptimize`"))
    #expect(rules.contains("pinax optimize --apply --confirm"))
    #expect(rules.contains("at most 100 per confirmation"))
    #expect(rules.contains("`If-Match`"))
    #expect(rules.contains("A 412 is skipped and reported."))
    #expect(rules.contains("Never overwrite on a timer"))
  }

  @Test("Cooperative cancellation stops after the current transaction and reports progress + committed callbacks")
  func cooperativeCancellationAndCallbacks() async throws {
    let fx = try Fixture()
    defer { fx.remove() }
    let img1 = Self.jpeg(seed: 101, quality: 1.0)
    let img2 = Self.jpeg(seed: 102, quality: 1.0)
    let id1 = try fx.add("a/first.jpg", data: img1)
    let id2 = try fx.add("a/second.jpg", data: img2)
    let dryRunID = try await fx.dryRun()

    final class CallbackState: @unchecked Sendable {
      let lock = NSLock()
      var cancelRequested = false
      var progressEvents: [(Int, Int)] = []
      var committedSHAs: [String] = []
    }
    let state = CallbackState()
    let store = StubStore(objects: fx.objects)
    let uploader = ApplyRecordingUploader()

    let result = try await CatalogOptimize.apply(
      fromRunID: dryRunID,
      originalsDir: fx.originalsDir,
      limit: 10,
      reader: store,
      uploader: uploader,
      header: store,
      database: fx.database,
      isCancelled: { state.lock.withLock { state.cancelRequested } },
      progress: { completed, total in
        state.lock.withLock { state.progressEvents.append((completed, total)) }
      },
      onCommitted: { event in
        state.lock.withLock {
          state.committedSHAs.append(event.sha256Before)
          state.cancelRequested = true
        }
      },
      gate: ExternalMigration.MigrationGate(),
      afterUpload: nil
    )

    #expect(result.report.optimized == 1)
    #expect(result.report.stoppedEarly == true)
    #expect(state.committedSHAs.count == 1)
    #expect(state.progressEvents.first?.0 == 0 && state.progressEvents.first?.1 == 2)
    #expect(state.progressEvents.last?.0 == 1 && state.progressEvents.last?.1 == 2)

    // Largest image committed atomically; the other was never touched.
    let changed = [try fx.sha(of: id1) != Hashing.sha256(of: img1), try fx.sha(of: id2) != Hashing.sha256(of: img2)]
    #expect(changed.filter { $0 }.count == 1)
    let run = try #require(try RunLog.run(result.runID, in: fx.database))
    #expect(run.state == .cancelled)
  }
}

// MARK: - Test Support

private final class Trace: @unchecked Sendable {
  private let lock = NSLock()
  private var _steps: [String] = []
  var steps: [String] { lock.withLock { _steps } }
  func record(_ step: String) { lock.withLock { _steps.append(step) } }
}

private final class ApplyRecordingUploader: Uploader, @unchecked Sendable {
  private let lock = NSLock()
  private var _requests: [UploadRequest] = []
  private let handler: @Sendable (UploadRequest) async throws -> UploadResult

  var requests: [UploadRequest] { lock.withLock { _requests } }

  init(
    handler: @escaping @Sendable (UploadRequest) async throws -> UploadResult = {
      UploadResult(key: $0.key, etag: "\"etag-new\"")
    }
  ) {
    self.handler = handler
  }

  func upload(_ request: UploadRequest) async throws -> UploadResult {
    lock.withLock { _requests.append(request) }
    return try await handler(request)
  }

  func exists(key: String) async throws -> Bool { true }
}

private final class StubStore: ObjectReading, ObjectHeading, @unchecked Sendable {
  let objects: [String: S3StoredObject]
  let readErrors: [String: Error]
  let onGet: (@Sendable (String) -> Void)?

  init(
    objects: [String: S3StoredObject],
    readErrors: [String: Error] = [:],
    onGet: (@Sendable (String) -> Void)? = nil
  ) {
    self.objects = objects
    self.readErrors = readErrors
    self.onGet = onGet
  }

  func getObject(key: String) async throws -> S3StoredObject {
    onGet?(key)
    if let err = readErrors[key] { throw err }
    guard let obj = objects[key] else { throw ObjectReadError.notFound(key) }
    return obj
  }

  func headObject(key: String) async throws -> S3ObjectHead {
    guard let obj = objects[key] else {
      throw S3UploaderError.http(statusCode: 404, body: "")
    }
    return S3ObjectHead(
      key: key, byteSize: obj.contentLength, mime: obj.contentType, lastModified: obj.lastModified,
      metadata: obj.metadata, cacheControl: obj.cacheControl, etag: obj.etag)
  }
}

private final class Fixture {
  let directory: URL
  let originalsDir: URL
  let database: DatabasePool
  let backend: Backend
  var objects: [String: S3StoredObject] = [:]

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-optimize-apply-\(UUID().uuidString)", isDirectory: true)
    originalsDir = directory.appendingPathComponent("originals", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(database)
    let ts = "2026-08-01T00:00:00Z"
    backend = try database.write { db in
      try Backend(
        slug: "r2", kind: "s3", endpoint: "https://storage.invalid", bucket: "images",
        region: "auto", urlPrefix: "https://cdn.invalid", keychainRef: "r2",
        createdAt: ts, updatedAt: ts
      ).insertAndFetch(db)
    }
  }

  func remove() {
    try? FileManager.default.removeItem(at: directory)
  }

  @discardableResult
  func add(
    _ key: String,
    data: Data,
    etag: String = "\"etag-1\"",
    contentType: String? = "image/jpeg",
    cacheControl: String? = S3Uploader.immutableCacheControl,
    metadata: [String: String] = [:],
    otherHeaders: [String: String] = [:],
    byteSizeOverride: Int64? = nil,
    shaOverride: String? = nil,
    sourceSHA256: String? = nil,
    meta: String = "{}",
    mime: String = "image/jpeg"
  ) throws -> Int64 {
    let sha = shaOverride ?? Hashing.sha256(of: data)
    var metaHeaders = metadata
    metaHeaders["sha256"] = sha
    objects[key] = S3StoredObject(
      key: key, data: data, etag: etag, contentType: contentType, cacheControl: cacheControl,
      contentLength: Int64(data.count), lastModified: nil, metadata: metaHeaders,
      otherHeaders: otherHeaders)
    let ts = "2026-08-01T00:00:00Z"
    let asset = try database.write { db in
      try Asset(
        sha256: sha, backendID: backend.id!, key: key,
        byteSize: byteSizeOverride ?? Int64(data.count), width: 900, height: 600,
        mime: mime, meta: meta, uploadedAt: ts, createdAt: ts, updatedAt: ts,
        sourceSHA256: sourceSHA256
      ).insertAndFetch(db)
    }
    return asset.id!
  }

  func sha(of assetID: Int64) throws -> String? {
    try database.read { db in try Asset.fetchOne(db, key: assetID)?.sha256 }
  }

  func dryRun(
    prefix: String = "", names: [String] = [], matches: [String] = [],
    options: CompressionOptions = .default
  ) async throws -> Int64 {
    let reader = StubStore(objects: objects)
    let result = try await OptimizeDryRun.run(
      backend: backend, prefix: prefix, names: names, matches: matches, options: options,
      sample: nil, reader: reader, database: database)
    return result.runID
  }
}
