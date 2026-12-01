import Foundation
import GRDB
import Testing

@testable import CatalogCore

/// Tests crash recovery and lost-PUT-response resolution for optimize apply runs.
@Suite(.serialized) struct OptimizeRecoveryTests {
  private static let big = jpeg(seed: 21, quality: 1.0)
  private static let otherBig = jpeg(seed: 22, quality: 1.0)

  private static func jpeg(seed: UInt64, quality: Double) -> Data {
    try! CompressionFixtures.jpeg(
      CompressionFixtures.photo(width: 900, height: 600, seed: seed), quality: quality)
  }

  private struct SimulatedCrash: Error {}

  // MARK: - (a) HEAD returns new sha -> row updated, recovered_committed

  @Test("Recovery (a): HEAD shows new sha -> commits asset row, records recovered_committed, finalizes run")
  func recoveryCommitsWhenHeadShowsNewSHA() async throws {
    let fixture = try RecoveryFixture()
    defer { fixture.remove() }

    let (assetID, applyRunID, planned) = try await fixture.simulateCrashAfterPut(
      key: "p/a.jpg", data: Self.big)

    // Before recovery: row still has old sha, run is dead.
    #expect(try fixture.sha(of: assetID) == planned.sha256Before)

    let head = StubHeader { key in
      #expect(key == "p/a.jpg")
      return S3ObjectHead(
        key: key, byteSize: planned.bytesAfter, mime: "image/jpeg", lastModified: nil,
        metadata: ["sha256": planned.sha256After])
    }

    let report = try await OptimizeRecovery.resumePending(
      in: fixture.database,
      headClient: { _ in head },
      processExists: { _ in false }
    )

    #expect(report.runsChecked == 1)
    #expect(report.committed == 1)
    #expect(report.alreadyUpdated == 0)
    #expect(report.notApplied == 0)
    #expect(report.objectChanged.isEmpty)
    #expect(report.deferred.isEmpty)

    let updated = try #require(
      try await fixture.database.read { db in try Asset.fetchOne(db, key: assetID) })
    #expect(updated.sha256 == planned.sha256After)
    #expect(updated.sourceSHA256 == planned.sha256Before)
    #expect(updated.byteSize == planned.bytesAfter)
    #expect(updated.width == planned.widthAfter)
    #expect(updated.height == planned.heightAfter)
    #expect(UploadCompressionFacts.fingerprint(inMeta: updated.meta) != nil)

    let events = try RunLog.events(of: applyRunID, in: fixture.database)
    let recovered = events.compactMap { record -> ObjectRecoveredEvent? in
      if case let .recoveredCommitted(e) = record.event { return e }
      return nil
    }.first
    #expect(recovered?.alreadyUpdated == false)
    #expect(recovered?.sha256After == planned.sha256After)

    let run = try #require(try RunLog.run(applyRunID, in: fixture.database))
    #expect(run.state == .finished)
  }

  // MARK: - (b) HEAD returns old sha or no sha -> row untouched, recovered_not_applied

  @Test("Recovery (b): HEAD shows old sha or missing header -> row untouched, records recovered_not_applied")
  func recoveryNotAppliedWhenHeadShowsOldOrMissingSHA() async throws {
    let fixture = try RecoveryFixture()
    defer { fixture.remove() }

    let (assetID, applyRunID, planned) = try await fixture.simulateCrashAfterPut(
      key: "p/b.jpg", data: Self.big)

    let head = StubHeader { key in
      S3ObjectHead(
        key: key, byteSize: planned.bytesBefore, mime: "image/jpeg", lastModified: nil,
        metadata: ["sha256": planned.sha256Before])
    }

    let report = try await OptimizeRecovery.resumePending(
      in: fixture.database,
      headClient: { _ in head },
      processExists: { _ in false }
    )

    #expect(report.notApplied == 1)
    #expect(report.committed == 0)
    #expect(try fixture.sha(of: assetID) == planned.sha256Before)

    let events = try RunLog.events(of: applyRunID, in: fixture.database)
    #expect(events.contains { if case .recoveredNotApplied = $0.event { return true }; return false })
    let run = try #require(try RunLog.run(applyRunID, in: fixture.database))
    #expect(run.state == .finished)
  }

  // MARK: - (c) HEAD returns a third sha -> row untouched, recovered_object_changed

  @Test("Recovery (c): HEAD shows a third sha -> row untouched, records recovered_object_changed and lists key")
  func recoveryObjectChangedWhenHeadShowsThirdSHA() async throws {
    let fixture = try RecoveryFixture()
    defer { fixture.remove() }

    let (assetID, applyRunID, planned) = try await fixture.simulateCrashAfterPut(
      key: "p/c.jpg", data: Self.big)
    let thirdSHA = String(repeating: "9", count: 64)

    let head = StubHeader { key in
      S3ObjectHead(
        key: key, byteSize: 12345, mime: "image/jpeg", lastModified: nil,
        metadata: ["sha256": thirdSHA])
    }

    let report = try await OptimizeRecovery.resumePending(
      in: fixture.database,
      headClient: { _ in head },
      processExists: { _ in false }
    )

    #expect(report.objectChanged == ["p/c.jpg"])
    #expect(try fixture.sha(of: assetID) == planned.sha256Before)

    let events = try RunLog.events(of: applyRunID, in: fixture.database)
    #expect(events.contains { if case .recoveredObjectChanged = $0.event { return true }; return false })
    let run = try #require(try RunLog.run(applyRunID, in: fixture.database))
    #expect(run.state == .finished)
  }

  // MARK: - (d) Row already holds new sha -> idempotent

  @Test("Recovery (d): row already holds new sha -> idempotent recovered_committed(alreadyUpdated: true)")
  func recoveryIsIdempotentWhenRowAlreadyUpdated() async throws {
    let fixture = try RecoveryFixture()
    defer { fixture.remove() }

    let (assetID, applyRunID, planned) = try await fixture.simulateCrashAfterPut(
      key: "p/d.jpg", data: Self.big)

    // Simulate row already updated before recovery runs.
    try await fixture.database.write { db in
      try db.execute(
        sql: "UPDATE asset SET sha256 = ?, byte_size = ? WHERE id = ?",
        arguments: [planned.sha256After, planned.bytesAfter, assetID])
    }

    let head = StubHeader { key in
      S3ObjectHead(
        key: key, byteSize: planned.bytesAfter, mime: "image/jpeg", lastModified: nil,
        metadata: ["sha256": planned.sha256After])
    }

    let report = try await OptimizeRecovery.resumePending(
      in: fixture.database,
      headClient: { _ in head },
      processExists: { _ in false }
    )

    #expect(report.alreadyUpdated == 1)
    #expect(report.committed == 0)
    #expect(try fixture.sha(of: assetID) == planned.sha256After)

    let events = try RunLog.events(of: applyRunID, in: fixture.database)
    let recovered = events.compactMap { record -> ObjectRecoveredEvent? in
      if case let .recoveredCommitted(e) = record.event { return e }
      return nil
    }.first
    #expect(recovered?.alreadyUpdated == true)
    let run = try #require(try RunLog.run(applyRunID, in: fixture.database))
    #expect(run.state == .finished)
  }

  // MARK: - (e) HEAD throws error -> deferred to next resumePending

  @Test("Recovery (e): HEAD failure defers key and leaves run interrupted for the next attempt")
  func recoveryDefersOnHeadError() async throws {
    let fixture = try RecoveryFixture()
    defer { fixture.remove() }

    let (assetID, applyRunID, planned) = try await fixture.simulateCrashAfterPut(
      key: "p/e.jpg", data: Self.big)

    let failingHead = StubHeader { _ in
      throw S3UploaderError.http(statusCode: 503, body: "unavailable")
    }
    let first = try await OptimizeRecovery.resumePending(
      in: fixture.database,
      headClient: { _ in failingHead },
      processExists: { _ in false }
    )
    #expect(first.deferred == ["p/e.jpg"])
    #expect(first.resolvedCount == 0)
    #expect(try fixture.sha(of: assetID) == planned.sha256Before)
    let runMid = try #require(try RunLog.run(applyRunID, in: fixture.database))
    #expect(runMid.state == .interrupted)

    // Second attempt succeeds.
    let succeedingHead = StubHeader { key in
      S3ObjectHead(
        key: key, byteSize: planned.bytesAfter, mime: "image/jpeg", lastModified: nil,
        metadata: ["sha256": planned.sha256After])
    }
    let second = try await OptimizeRecovery.resumePending(
      in: fixture.database,
      headClient: { _ in succeedingHead },
      processExists: { _ in false }
    )
    #expect(second.committed == 1)
    #expect(second.deferred.isEmpty)
    #expect(try fixture.sha(of: assetID) == planned.sha256After)
    let runDone = try #require(try RunLog.run(applyRunID, in: fixture.database))
    #expect(runDone.state == .finished)
  }

  // MARK: - (f) Live process run is untouched

  @Test("Recovery (f): a running apply run whose process is still alive is not touched")
  func recoverySkipsLiveRun() async throws {
    let fixture = try RecoveryFixture()
    defer { fixture.remove() }

    let (assetID, applyRunID, planned) = try await fixture.simulateCrashAfterPut(
      key: "p/f.jpg", data: Self.big)

    let report = try await OptimizeRecovery.resumePending(
      in: fixture.database,
      headClient: { _ in
        Issue.record("headClient must not be called for a live run")
        return StubHeader { _ in throw SimulatedCrash() }
      },
      processExists: { _ in true }
    )

    #expect(report.runsChecked == 0)
    #expect(report.resolvedCount == 0)
    #expect(try fixture.sha(of: assetID) == planned.sha256Before)
    let rawState: String? = try await fixture.database.read { db in
      try String.fetchOne(db, sql: "SELECT state FROM run WHERE id = ?", arguments: [applyRunID])
    }
    #expect(rawState == "running")
  }

  // MARK: - (g) Lost PUT response (URLError) resolved immediately via HEAD

  @Test("Recovery (g): lost PUT response (URLError) immediately HEADs and resolves by the same rules")
  func lostPutResponseResolvedImmediately() async throws {
    let fixture = try RecoveryFixture()
    defer { fixture.remove() }

    let idCommitted = try fixture.add("p/g-landed.jpg", data: Self.big, byteSizeOverride: 300_000)
    let idNotApplied = try fixture.add("p/g-not-landed.jpg", data: Self.otherBig, byteSizeOverride: 200_000)
    let dryRunID = try await fixture.dryRun()

    let landedNewSHA = Hashing.sha256(
      of: ImageCompressor.compress(Self.big, options: .default).compressedImage!.data)
    let oldSHA2 = Hashing.sha256(of: Self.otherBig)

    let reader = StubReader(objects: fixture.objects)
    let uploader = FailingURLErrorUploader()
    let header = StubHeader { key in
      if key == "p/g-landed.jpg" {
        return S3ObjectHead(
          key: key, byteSize: 1000, mime: "image/jpeg", lastModified: nil,
          metadata: ["sha256": landedNewSHA])
      }
      return S3ObjectHead(
        key: key, byteSize: 200_000, mime: "image/jpeg", lastModified: nil,
        metadata: ["sha256": oldSHA2])
    }

    let result = try await CatalogOptimize.apply(
      fromRunID: dryRunID,
      originalsDir: fixture.originalsDir,
      reader: reader,
      uploader: uploader,
      header: header,
      database: fixture.database,
      gate: ExternalMigration.MigrationGate(),
      afterUpload: nil
    )

    #expect(result.report.optimized == 1)
    #expect(result.report.failed == 1)
    #expect(try fixture.sha(of: idCommitted) == landedNewSHA)
    #expect(try fixture.sha(of: idNotApplied) == oldSHA2)

    let events = try RunLog.events(of: result.runID, in: fixture.database)
    #expect(events.contains { if case .recoveredCommitted = $0.event { return true }; return false })
    #expect(events.contains { if case .recoveredNotApplied = $0.event { return true }; return false })
  }
}

// MARK: - Support

private struct StubHeader: ObjectHeading, Sendable {
  let handler: @Sendable (String) async throws -> S3ObjectHead
  func headObject(key: String) async throws -> S3ObjectHead { try await handler(key) }
}

private struct StubReader: ObjectReading, ObjectHeading, Sendable {
  let objects: [String: S3StoredObject]
  func getObject(key: String) async throws -> S3StoredObject {
    guard let obj = objects[key] else { throw ObjectReadError.notFound(key) }
    return obj
  }
  func headObject(key: String) async throws -> S3ObjectHead {
    guard let obj = objects[key] else { throw S3UploaderError.http(statusCode: 404, body: "") }
    return S3ObjectHead(
      key: key, byteSize: obj.contentLength, mime: obj.contentType, lastModified: nil,
      metadata: obj.metadata, cacheControl: obj.cacheControl, etag: obj.etag)
  }
}

private struct PassThroughUploader: Uploader, Sendable {
  func upload(_ request: UploadRequest) async throws -> UploadResult {
    UploadResult(key: request.key, etag: "\"etag-new\"")
  }
  func exists(key: String) async throws -> Bool { true }
}

private struct FailingURLErrorUploader: Uploader, Sendable {
  func upload(_ request: UploadRequest) async throws -> UploadResult {
    throw URLError(.networkConnectionLost)
  }
  func exists(key: String) async throws -> Bool { true }
}

private final class RecoveryFixture {
  let directory: URL
  let originalsDir: URL
  let database: DatabasePool
  let backend: Backend
  var objects: [String: S3StoredObject] = [:]

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-optimize-recovery-\(UUID().uuidString)", isDirectory: true)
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
  func add(_ key: String, data: Data, byteSizeOverride: Int64? = nil) throws -> Int64 {
    let sha = Hashing.sha256(of: data)
    objects[key] = S3StoredObject(
      key: key, data: data, etag: "\"etag-1\"", contentType: "image/jpeg",
      cacheControl: S3Uploader.immutableCacheControl, contentLength: Int64(data.count),
      lastModified: nil, metadata: ["sha256": sha])
    let ts = "2026-08-01T00:00:00Z"
    let asset = try database.write { db in
      try Asset(
        sha256: sha, backendID: backend.id!, key: key,
        byteSize: byteSizeOverride ?? Int64(data.count), width: 900, height: 600,
        mime: "image/jpeg", uploadedAt: ts, createdAt: ts, updatedAt: ts
      ).insertAndFetch(db)
    }
    return asset.id!
  }

  func sha(of assetID: Int64) throws -> String? {
    try database.read { db in try Asset.fetchOne(db, key: assetID)?.sha256 }
  }

  func dryRun() async throws -> Int64 {
    let reader = StubReader(objects: objects)
    let res = try await OptimizeDryRun.run(
      backend: backend, sample: nil, reader: reader, database: database)
    return res.runID
  }

  /// Runs `CatalogOptimize.apply` with an `afterUpload` hook that throws right
  /// after PUT (before the DB commit), then sets the run back to `running` with
  /// a dead pid (999999) to simulate a hard process kill.
  func simulateCrashAfterPut(key: String, data: Data) async throws -> (
    assetID: Int64, applyRunID: Int64, planned: ObjectPlannedEvent
  ) {
    let assetID = try add(key, data: data)
    let dryRunID = try await dryRun()
    let reader = StubReader(objects: objects)
    let captured = PlannedBox()

    do {
      _ = try await CatalogOptimize.apply(
        fromRunID: dryRunID,
        originalsDir: originalsDir,
        reader: reader,
        uploader: PassThroughUploader(),
        header: reader,
        database: database,
        gate: ExternalMigration.MigrationGate(),
        afterUpload: { planned in
          captured.set(planned)
          throw SimulatedCrashError()
        }
      )
      Issue.record("Expected simulated crash")
    } catch is SimulatedCrashError {
      // expected
    }

    let applyRunID: Int64 = try await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT id FROM run WHERE kind = 'optimize' AND dry_run = 0 ORDER BY id DESC LIMIT 1")!
    }
    // Simulate hard crash: state was still 'running' with a dead pid.
    try await database.write { db in
      try db.execute(
        sql: "UPDATE run SET state = 'running', pid = 999999, finished_at = NULL WHERE id = ?",
        arguments: [applyRunID])
    }
    return (assetID, applyRunID, try #require(captured.value))
  }
}

private struct SimulatedCrashError: Error {}

private final class PlannedBox: @unchecked Sendable {
  private let lock = NSLock()
  private var _value: ObjectPlannedEvent?
  var value: ObjectPlannedEvent? { lock.withLock { _value } }
  func set(_ v: ObjectPlannedEvent) { lock.withLock { _value = v } }
}
