import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import CatalogCore

@Suite("Library RunLog")
struct LibraryRunLogTests {
  // MARK: - Helpers

  private func makeDatabase() throws -> (CatalogDatabasePool, URL) {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-lib-runlog-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dbURL = dir.appendingPathComponent("catalog.sqlite")
    let database = try Database.open(at: dbURL)
    try Database.migrate(database)
    return (database, dir)
  }

  private func seedBackendAndProject(
    slug: String = "r2",
    projectSlug: String = "astro",
    in db: CatalogDatabasePool
  ) throws -> (backend: Backend, project: Project) {
    let backend = try CatalogConfiguration.addBackend(
      slug: slug,
      endpoint: "https://storage.example.com",
      bucket: "image-hosting",
      region: "auto",
      urlPrefix: "https://img.example.com",
      keychainReference: "",
      to: db
    )
    let project = try CatalogConfiguration.addProject(
      slug: projectSlug,
      name: projectSlug.capitalized,
      keyPrefix: "",
      backendSlug: slug,
      to: db
    )
    return (backend, project)
  }

  private func makePNGData(width: Int = 20, height: Int = 20) -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let cgImage = ctx.makeImage()!
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cgImage, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
  }

  private func writeTempImage(in dir: URL, name: String, data: Data) throws -> URL {
    let url = dir.appendingPathComponent(name)
    try data.write(to: url)
    return url
  }

  // MARK: - Single-file & Multi-file Upload

  @Test("Single-file upload coalesces into .uploadDaily per (local day, backend) and tracks uploaded, reused, and failed")
  func singleFileDailyUploadCoalescing() async throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let (backend, project) = try seedBackendAndProject(in: db)
    let png = makePNGData()
    let file1 = try writeTempImage(in: dir, name: "shot-1.png", data: png)
    let uploader = StubUploader()
    let pipeline = UploadPipeline(database: db, uploader: uploader, backend: backend, project: project)

    // Verify UploadPipeline.upload alone does NOT record a daily upload (external migration safety).
    let rawOutcome = try await pipeline.upload(fileURL: file1)
    #expect(try RunLog.runs(in: db).isEmpty)

    let morning = Date(timeIntervalSince1970: 1_764_403_200) // same UTC/local day
    let noon = morning.addingTimeInterval(3600)
    let afternoon = morning.addingTimeInterval(7200)
    let nextDay = morning.addingTimeInterval(86400)

    // 1. First uploaded asset (with compression facts simulated in outcome)
    let compressedOutcome = UploadOutcome(
      sha256: rawOutcome.sha256,
      key: "202611/shot-1.jpg",
      url: "https://img.example.com/202611/shot-1.jpg",
      mime: "image/jpeg",
      originalFilename: "shot-1.png",
      byteSize: 312_000,
      width: 20,
      height: 20,
      uploadedAt: "2026-11-29T09:00:00Z",
      deduplicated: false,
      dryRun: false,
      compression: UploadCompressionFacts(
        options: .default,
        sourceSHA256: String(repeating: "a", count: 64),
        sourceByteSize: 1_400_000,
        sourceWidth: 20,
        sourceHeight: 20,
        sourceMime: "image/png",
        formatChanged: true)
    )
    UploadRunLog.recordSingle(
      backend: backend, fileURL: file1, result: .success(compressedOutcome), in: db, now: morning)

    // 2. Reused asset on the same day coalesces into the same run
    let reusedOutcome = UploadOutcome(
      sha256: rawOutcome.sha256,
      key: "202611/shot-1.jpg",
      url: "https://img.example.com/202611/shot-1.jpg",
      mime: "image/jpeg",
      originalFilename: "shot-2.png",
      byteSize: 312_000,
      width: 20,
      height: 20,
      uploadedAt: "2026-11-29T10:00:00Z",
      deduplicated: true,
      dryRun: false
    )
    let file2 = dir.appendingPathComponent("shot-2.png")
    UploadRunLog.recordSingle(
      backend: backend, fileURL: file2, result: .success(reusedOutcome), in: db, now: noon)

    // 3. Failed asset on the same day coalesces and flags hasWarnings
    let file3 = dir.appendingPathComponent("shot-3.png")
    UploadRunLog.recordSingle(
      backend: backend,
      fileURL: file3,
      result: .failure(S3UploaderError.http(statusCode: 403, body: "Forbidden")),
      in: db,
      now: afternoon)

    // 4. Next day starts a new .uploadDaily run
    UploadRunLog.recordSingle(
      backend: backend, fileURL: file1, result: .success(rawOutcome), in: db, now: nextDay)

    let runs = try RunLog.runs(query: RunQuery(category: .library), in: db)
    #expect(runs.count == 2)

    let todayRun = runs[1]
    #expect(todayRun.kind == .uploadDaily)
    #expect(todayRun.kind.category == .library)
    #expect(todayRun.state == .finished)
    #expect(todayRun.hasWarnings)

    let summary = try JSONDecoder().decode(
      DailyUploadRunSummary.self, from: Data(try #require(todayRun.summary).utf8))
    #expect(summary.uploaded == 1)
    #expect(summary.reused == 1)
    #expect(summary.failed == 1)
    #expect(summary.total == 3)

    let events = try RunLog.events(of: todayRun.id, in: db).map(\.event)
    #expect(events.count == 3)
    #expect(
      events[0]
        == .assetUploaded(
          AssetUploadedEvent(
            filename: "shot-1.png", key: "202611/shot-1.jpg", bytes: 312_000,
            originalBytes: 1_400_000)))
    #expect(events[0].summaryLine == "Uploaded shot-1.png 1.4 MB → 312 KB")
    #expect(
      events[1]
        == .assetUploadReused(
          AssetUploadReusedEvent(filename: "shot-2.png", existingKey: "202611/shot-1.jpg")))
    #expect(events[1].summaryLine == "Reused shot-2.png same as 202611/shot-1.jpg")
    #expect(
      events[2]
        == .assetUploadFailed(
          AssetUploadFailedEvent(filename: "shot-3.png", reason: "not uploaded (HTTP 403)")))
    #expect(events[2].summaryLine == "Failed shot-3.png not uploaded (HTTP 403)")

    let tomorrowRun = runs[0]
    #expect(tomorrowRun.kind == .uploadDaily)
    #expect(!tomorrowRun.hasWarnings)
  }

  @Test("Multi-file upload records one .upload run with UploadBatchSummary")
  func multiFileBatchUpload() async throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let (backend, project) = try seedBackendAndProject(in: db)
    let fileA = try writeTempImage(in: dir, name: "a.png", data: makePNGData(width: 10, height: 10))
    let fileB = try writeTempImage(in: dir, name: "b.png", data: makePNGData(width: 10, height: 10))
    let fileC = dir.appendingPathComponent("missing.png")

    let uploader = StubUploader()
    let pipeline = UploadPipeline(database: db, uploader: uploader, backend: backend, project: project)

    let runID = try #require(
      UploadRunLog.beginBatch(backend: backend, project: project, fileCount: 3, in: db))
    let outA = try await pipeline.upload(fileURL: fileA)
    let outB = try await pipeline.upload(fileURL: fileB)
    UploadRunLog.recordBatchItem(runID: runID, fileURL: fileA, result: .success(outA), in: db)
    UploadRunLog.recordBatchItem(runID: runID, fileURL: fileB, result: .success(outB), in: db)
    UploadRunLog.recordBatchItem(
      runID: runID,
      fileURL: fileC,
      result: .failure(UploadPipelineError.unsupportedFileType("missing.png")),
      in: db)
    UploadRunLog.finishBatch(runID: runID, uploaded: 1, reused: 1, failed: 1, in: db)

    let runs = try RunLog.runs(query: RunQuery(category: .library), in: db)
    #expect(runs.count == 1)
    let run = runs[0]
    #expect(run.kind == .upload)
    #expect(run.kind.category == .library)
    #expect(run.state == .finished)
    #expect(run.hasWarnings)

    let params = try JSONDecoder().decode(ActivityRunParams.self, from: Data(run.params.utf8))
    #expect(params.subject == "astro")
    #expect(params.subtitle == "r2")

    let summary = try JSONDecoder().decode(
      UploadBatchSummary.self, from: Data(try #require(run.summary).utf8))
    #expect(summary == UploadBatchSummary(uploaded: 1, reused: 1, failed: 1))

    let events = try RunLog.events(of: run.id, in: db).map(\.event)
    #expect(events.first == .activityStarted(ActivityStartedEvent(subject: "astro", detail: "3 files")))
    #expect(
      events.last
        == .activityFinished(
          ActivityFinishedEvent(detail: "1 uploaded, 1 reused, 1 failed", hasIssues: true, failed: false)))
  }

  // MARK: - Import (PicGo, Bucket, Externals)

  @Test("PicGoGalleryImporter, BucketClaim, and ExternalsClaim record .import runs in RunCategory.library")
  func importsRecordRuns() async throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let (backend, _) = try seedBackendAndProject(in: db)
    let fetcher = StubPublicFetcher(objects: [
      "https://img.example.com/picgo/one.png": makePNGData(width: 20, height: 20),
      "https://img.example.com/bucket/two.png": makePNGData(width: 22, height: 22),
      "https://img.example.com/ext/three.png": makePNGData(width: 24, height: 24),
    ])

    // 1. PicGoImport (one valid, one prefix mismatch -> warning)
    let picgoResult = try await PicGoGalleryImporter.importGallery(
      records: [
        PicGoGalleryRecord(
          fileName: "one.png", url: "https://img.example.com/picgo/one.png",
          width: 20, height: 20, createdAtMilliseconds: 1_760_000_000_000),
        PicGoGalleryRecord(
          fileName: "skip.png", url: "https://other.example.com/skip.png",
          width: 10, height: 10, createdAtMilliseconds: 1_760_000_000_000),
      ],
      backend: backend,
      in: db,
      fetcher: fetcher)
    #expect(picgoResult.imported == 1)
    #expect(picgoResult.skipped.count == 1)

    // 2. BucketClaim (dryRun preview, 1 candidate)
    let inventory = LibraryRunLogStubInventory(keys: ["bucket/two.png"])
    let bucketResult = try await BucketClaim.run(
      backend: backend, inventory: inventory, in: db, fetcher: fetcher, dryRun: true)
    #expect(bucketResult.claimed.count == 1)
    #expect(bucketResult.dryRun)

    // 3. ExternalsClaim (from unmatched usage ref)
    let siteDir = dir.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
    try "![ext](https://img.example.com/ext/three.png)\n".write(
      to: siteDir.appendingPathComponent("post.md"), atomically: true, encoding: .utf8)
    try CatalogConfiguration.setProjectSources(
      slug: "astro", [ProjectSource(label: "site", path: siteDir.path)], in: db)
    _ = try UsageScanner.scanAndSync(project: "astro", in: db, trigger: .manual)

    let extResult = try await ExternalsClaim.run(project: "astro", in: db, fetcher: fetcher)
    #expect(extResult.claimed.count == 1)

    let importRuns = try RunLog.runs(
      query: RunQuery(category: .library, kinds: [.import]), in: db)
    #expect(importRuns.count == 3) // Exactly 1 per importer (no double run from BucketClaim -> ExternalsClaim.execute)

    // Newest is ExternalsClaim, middle is BucketClaim (dryRun), oldest is PicGoImport
    let extRun = importRuns[0]
    let bucketRun = importRuns[1]
    let picgoRun = importRuns[2]

    #expect(extRun.kind == .import)
    #expect(extRun.kind.category == .library)
    #expect(!extRun.dryRun)
    let extSummary = try JSONDecoder().decode(
      MaintenanceRunSummary.self, from: Data(try #require(extRun.summary).utf8))
    #expect(extSummary.ok == 1)
    #expect(extSummary.errors == 0)

    #expect(bucketRun.kind == .import)
    #expect(bucketRun.dryRun)
    let bucketParams = try JSONDecoder().decode(
      ActivityRunParams.self, from: Data(bucketRun.params.utf8))
    #expect(bucketParams.subject == "r2")
    #expect(bucketParams.subtitle == "Bucket")

    #expect(picgoRun.kind == .import)
    #expect(picgoRun.hasWarnings)
    let picgoSummary = try JSONDecoder().decode(
      MaintenanceRunSummary.self, from: Data(try #require(picgoRun.summary).utf8))
    #expect(picgoSummary.ok == 1)
    #expect(picgoSummary.warnings == 1)
  }

  // MARK: - Deletion & Curation

  @Test("CatalogDeletion records .delete runs for single, multi-with-failure, resume, and removeFromCatalogOnly")
  func deletionRecordsRuns() async throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let (backend, _) = try seedBackendAndProject(in: db)
    let backendID = try #require(backend.id)
    let sha1 = String(repeating: "1", count: 64)
    let sha2 = String(repeating: "2", count: 64)
    let sha3 = String(repeating: "3", count: 64)
    let sha4 = String(repeating: "4", count: 64)

    try await db.write { d in
      for (idx, (key, sha, meta)) in [
        ("202611/one.png", sha1, "{}"),
        ("202611/two.png", sha2, "{}"),
        ("202611/fail.png", sha3, "{}"),
        ("202611/kept.png", sha4, "{\"imported_from\":\"picgo\"}"),
      ].enumerated() {
        try d.execute(
          sql: """
            INSERT INTO asset (backend_id, key, sha256, byte_size, mime, state, meta, uploaded_at, created_at, updated_at)
            VALUES (?, ?, ?, ?, 'image/png', 'archived', ?, '2026-11-29T00:00:00Z', '2026-11-29T00:00:00Z', '2026-11-29T00:00:00Z')
            """,
          arguments: [backendID, key, sha, Int64((idx + 1) * 1000), meta])
      }
    }

    let remote = StubDeleter(
      shas: ["202611/one.png": sha1, "202611/two.png": sha2, "202611/fail.png": sha3],
      failingDeleteKeys: ["202611/fail.png": ObjectDeleteError.http(statusCode: 403, body: "Denied")])

    // 1. Single-asset deletion also records a .delete run
    _ = try CatalogDeletion.stage(["202611/one.png"], in: db)
    let singlePurge = try await CatalogDeletion.purge(in: db, remote: { _ in remote })
    #expect(singlePurge.map(\.outcome) == [.deleted(versioned: false)])

    // 2. Multi-asset deletion with 1 success and 1 403 failure
    _ = try CatalogDeletion.stage(["202611/two.png", "202611/fail.png"], in: db)
    let multiPurge = try await CatalogDeletion.purge(in: db, remote: { _ in remote })
    #expect(multiPurge.count == 2)

    // 3. Resume the failed deletion once permissions succeed
    let fixedRemote = StubDeleter(shas: ["202611/fail.png": sha3], failingDeleteKeys: [:])
    let resumed = try await CatalogDeletion.resume(in: db, remote: { _ in fixedRemote })
    #expect(resumed.map(\.outcome) == [.deleted(versioned: false)])

    // 4. removeFromCatalogOnly records a .delete run with recordRemoved
    _ = try CatalogDeletion.removeFromCatalogOnly(["202611/kept.png"], in: db)

    let deleteRuns = try RunLog.runs(
      query: RunQuery(category: .library, kinds: [.delete]), in: db)
    #expect(deleteRuns.count == 4)

    // Order is newest first: [0]=removeFromCatalogOnly, [1]=resume, [2]=multi, [3]=single
    let singleRun = deleteRuns[3]
    #expect(singleRun.kind == .delete)
    #expect(singleRun.state == .finished)
    #expect(!singleRun.hasWarnings)
    let singleEvents = try RunLog.events(of: singleRun.id, in: db).map(\.event)
    #expect(singleEvents.contains(.objectDeleted(ObjectDeletedEvent(key: "202611/one.png", bytes: 1000))))
    #expect(singleEvents.contains(.recordRemoved(RecordRemovedEvent(key: "202611/one.png"))))

    let multiRun = deleteRuns[2]
    #expect(multiRun.state == .finished)
    #expect(multiRun.hasWarnings)
    let multiSummary = try JSONDecoder().decode(
      DeleteRunSummary.self, from: Data(try #require(multiRun.summary).utf8))
    #expect(multiSummary == DeleteRunSummary(deleted: 1, removed: 1, failed: 1))
    let multiEvents = try RunLog.events(of: multiRun.id, in: db).map(\.event)
    #expect(multiEvents.contains(.objectDeleted(ObjectDeletedEvent(key: "202611/two.png", bytes: 2000))))
    #expect(
      multiEvents.contains(
        .objectDeleteFailed(
          ObjectDeleteFailedEvent(key: "202611/fail.png", reason: "kept in library (HTTP 403)"))))
    #expect(multiEvents.contains(.recordRemoved(RecordRemovedEvent(key: "202611/two.png"))))
    #expect(!multiEvents.contains(.recordRemoved(RecordRemovedEvent(key: "202611/fail.png"))))

    let resumeRun = deleteRuns[1]
    #expect(!resumeRun.hasWarnings)
    let resumeSummary = try JSONDecoder().decode(
      DeleteRunSummary.self, from: Data(try #require(resumeRun.summary).utf8))
    #expect(resumeSummary == DeleteRunSummary(deleted: 1, removed: 1, failed: 0))

    let keptRun = deleteRuns[0]
    let keptEvents = try RunLog.events(of: keptRun.id, in: db).map(\.event)
    #expect(keptEvents.contains(.recordRemoved(RecordRemovedEvent(key: "202611/kept.png"))))
  }

  @Test("Archive and Put Back (Curation) do NOT write to the run table")
  func curationDoesNotRecordRuns() async throws {
    let (db, dir) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: dir) }

    let (backend, _) = try seedBackendAndProject(in: db)
    let backendID = try #require(backend.id)
    let sha = String(repeating: "a", count: 64)
    try await db.write { d in
      try d.execute(
        sql: """
          INSERT INTO asset (backend_id, key, sha256, byte_size, mime, state, meta, uploaded_at, created_at, updated_at)
          VALUES (?, '202611/curation.png', ?, 512, 'image/png', 'active', '{}', '2026-11-29T00:00:00Z', '2026-11-29T00:00:00Z', '2026-11-29T00:00:00Z')
          """,
        arguments: [backendID, sha])
    }

    _ = try await CatalogAssets.setState(.archived, for: [sha], in: db)
    _ = try await CatalogAssets.setState(.active, for: [sha], in: db)

    #expect(try RunLog.runs(in: db).isEmpty)
  }
}

// MARK: - Test Doubles

private final class StubUploader: Uploader, @unchecked Sendable {
  func upload(_ request: UploadRequest) async throws -> UploadResult {
    UploadResult(key: request.key, etag: "\"etag\"")
  }

  func exists(key: String) async throws -> Bool { false }
  func head(key: String) async throws -> ObjectPresence { .absent }
}

private struct StubPublicFetcher: PublicObjectFetching {
  let objects: [String: Data]

  func fetch(_ url: URL) async throws -> (data: Data, mime: String?, contentLength: Int64?) {
    let object = try await fetchObject(url)
    return (object.data, object.mime, object.contentLength)
  }

  func fetchObject(_ url: URL) async throws -> PublicObject {
    guard let data = objects[url.absoluteString] else {
      throw PublicObjectFetchError.notFound(url)
    }
    return PublicObject(
      data: data, mime: "image/png", contentLength: Int64(data.count), lastModified: nil)
  }
}

private struct LibraryRunLogStubInventory: ObjectInventory {
  let keys: [String]

  func listObjects() async throws -> [S3ObjectSummary] {
    keys.map { S3ObjectSummary(key: $0, byteSize: 100) }
  }

  func headObject(key: String) async throws -> S3ObjectHead {
    S3ObjectHead(key: key, byteSize: 100, mime: "image/png", lastModified: nil, metadata: [:])
  }
}

private final class StubDeleter: ObjectDeleting, @unchecked Sendable {
  private let lock = NSLock()
  private var shas: [String: String]
  private let failingDeleteKeys: [String: Error]

  init(shas: [String: String], failingDeleteKeys: [String: Error]) {
    self.shas = shas
    self.failingDeleteKeys = failingDeleteKeys
  }

  func head(key: String) async throws -> ObjectPresence {
    lock.withLock {
      if let sha = shas[key] { return .present(sha256: sha) }
      return .absent
    }
  }

  func delete(key: String) async throws -> ObjectDeleteReceipt {
    if let error = failingDeleteKeys[key] {
      throw error
    }
    lock.withLock { shas[key] = nil }
    return ObjectDeleteReceipt(versioned: false)
  }
}
