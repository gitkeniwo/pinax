import Foundation
import GRDB
import Testing

@testable import CatalogCore

@Suite(.serialized) struct MissingObjectsTests {
  // MARK: - Classification (200 / 404 / 403 / 400+XML / 500 / network)

  @Test("Classifies 200 present, 404 missing, and non-404 errors as unverified without leaking secrets")
  func classificationAndErrorSummaries() async throws {
    let f = try MissingFixture()
    defer { f.remove() }

    try f.seedAsset("blog/202610/ok.png", sha: f.sha("ok"), state: .active, byteSize: 100)
    try f.seedAsset("blog/202610/gone-active.png", sha: f.sha("ga"), state: .active, byteSize: 200)
    try f.seedAsset("blog/202610/gone-archived.png", sha: f.sha("gar"), state: .archived, byteSize: 300)
    try f.seedAsset("blog/202610/forbidden.png", sha: f.sha("403"), state: .active, byteSize: 400)
    try f.seedAsset("blog/202610/bad-key.png", sha: f.sha("400xml"), state: .active, byteSize: 500)
    try f.seedAsset("blog/202610/raw-xml.png", sha: f.sha("400raw"), state: .active, byteSize: 510)
    try f.seedAsset("blog/202610/plain-500.png", sha: f.sha("500"), state: .active, byteSize: 600)
    try f.seedAsset("blog/202610/offline.png", sha: f.sha("net"), state: .active, byteSize: 700)

    let checker = StubHeadChecker { key in
      switch key {
      case "blog/202610/ok.png":
        return .present(sha256: f.sha("ok"))
      case "blog/202610/gone-active.png", "blog/202610/gone-archived.png":
        return .absent
      case "blog/202610/forbidden.png":
        throw ObjectDeleteError.permissionDenied(backend: "r2", operation: "HeadObject")
      case "blog/202610/bad-key.png":
        throw ObjectDeleteError.http(
          statusCode: 400,
          body: "InvalidAccessKeyId: The AWS Access Key Id SECRETKEY123 does not exist."
        )
      case "blog/202610/raw-xml.png":
        throw ObjectDeleteError.http(
          statusCode: 400,
          body: "<Error><Code>RequestTimeTooSkewed</Code><AWSAccessKeyId>SECRETKEY123</AWSAccessKeyId></Error>"
        )
      case "blog/202610/plain-500.png":
        throw ObjectDeleteError.http(statusCode: 500, body: "<html>Internal Error https://signed.example/?X-Amz-Signature=deadbeef</html>")
      case "blog/202610/offline.png":
        throw URLError(.notConnectedToInternet)
      default:
        return .present(sha256: nil)
      }
    }

    let report = try await CatalogMissingObjects.check(
      backend: f.backend,
      checker: checker,
      in: f.db
    )

    #expect(report.backendSlug == "r2")
    #expect(report.bucket == "image-hosting")
    #expect(report.checkedCount == 8)
    #expect(!report.cancelled)
    #expect(report.missingCount == 2)
    #expect(report.removableCatalogCount == 2)
    #expect(report.removablePendingCount == 0)
    #expect(report.skippedUsed.isEmpty)
    #expect(report.hasFindings)

    #expect(report.removable.map(\.key) == [
      "blog/202610/gone-active.png",
      "blog/202610/gone-archived.png",
    ])
    if case let .asset(_, state) = report.removable[0].kind {
      #expect(state == .active)
    } else {
      Issue.record("Expected active asset")
    }
    if case let .asset(_, state) = report.removable[1].kind {
      #expect(state == .archived)
    } else {
      Issue.record("Expected archived asset")
    }

    let unverifiedByKey = Dictionary(uniqueKeysWithValues: report.unverified.map { ($0.key, $0.errorSummary) })
    #expect(unverifiedByKey["blog/202610/forbidden.png"] == "403 Forbidden")
    #expect(unverifiedByKey["blog/202610/bad-key.png"] == "HTTP 400 (InvalidAccessKeyId)")
    #expect(unverifiedByKey["blog/202610/raw-xml.png"] == "HTTP 400 (RequestTimeTooSkewed)")
    #expect(unverifiedByKey["blog/202610/plain-500.png"] == "HTTP 500")
    #expect(unverifiedByKey["blog/202610/offline.png"] == "Network error")

    for item in report.unverified {
      #expect(!item.errorSummary.contains("SECRETKEY123"))
      #expect(!item.errorSummary.contains("X-Amz-Signature"))
      #expect(!item.errorSummary.contains("deadbeef"))
    }
  }

  // MARK: - Scope: assets + pending_deletion (keep_remote = 0 only) + other backends

  @Test("Checks active/archived assets and keep_remote=0 pending_deletions; ignores keep_remote=1 and other backends")
  func coversAssetsAndPendingDeletionsOnly() async throws {
    let f = try MissingFixture()
    defer { f.remove() }

    try f.seedAsset("a/active.png", sha: f.sha("a1"), state: .active, byteSize: 10)
    try f.seedAsset("b/archived.png", sha: f.sha("a2"), state: .archived, byteSize: 20)
    try f.seedPendingDeletion("c/stuck.png", sha: f.sha("p1"), byteSize: 30, keepRemote: false)
    try f.seedPendingDeletion("d/kept.png", sha: f.sha("p2"), byteSize: 40, keepRemote: true)

    let otherBackend = try f.addBackend(slug: "b2", bucket: "other-bucket")
    try f.seedAsset("e/other.png", sha: f.sha("o1"), state: .active, byteSize: 50, backendID: otherBackend.id!)
    try f.seedPendingDeletion("f/other-stuck.png", sha: f.sha("o2"), byteSize: 60, keepRemote: false, backendID: otherBackend.id!)

    let checker = StubHeadChecker { _ in .absent }
    let report = try await CatalogMissingObjects.check(
      backend: f.backend,
      checker: checker,
      in: f.db
    )

    let checkedKeys = await checker.checkedKeys
    #expect(Set(checkedKeys) == Set(["a/active.png", "b/archived.png", "c/stuck.png"]))
    #expect(!checkedKeys.contains("d/kept.png"))
    #expect(!checkedKeys.contains("e/other.png"))
    #expect(!checkedKeys.contains("f/other-stuck.png"))

    #expect(report.checkedCount == 3)
    #expect(report.removable.map(\.key) == ["a/active.png", "b/archived.png", "c/stuck.png"])
    #expect(report.removableCatalogCount == 2)
    #expect(report.removablePendingCount == 1)
  }

  // MARK: - Domain-independent S3 check

  @Test("Domain-independent: expired url_prefix does not cause false missing when S3 HEAD returns 200")
  func domainIndependentS3Check() async throws {
    let f = try MissingFixture(urlPrefix: "https://expired-old-domain.invalid")
    defer { f.remove() }

    try f.seedAsset("blog/202610/hero.png", sha: f.sha("hero"), state: .active, byteSize: 1024)

    let checker = StubHeadChecker { key in
      #expect(key == "blog/202610/hero.png")
      return .present(sha256: f.sha("hero"))
    }

    let report = try await CatalogMissingObjects.check(
      backend: f.backend,
      checker: checker,
      in: f.db
    )

    #expect(report.checkedCount == 1)
    #expect(report.missingCount == 0)
    #expect(!report.hasFindings)
    #expect(report.removable.isEmpty)
    #expect(report.skippedUsed.isEmpty)
    #expect(report.unverified.isEmpty)
  }

  // MARK: - Live usage vs stale scan usage + #L42 parsing

  @Test("Partitions live-used missing assets into skippedUsed with parsed references; stale scans do not block removal")
  func liveUsageAndSourceRefParsing() async throws {
    let f = try MissingFixture()
    defer { f.remove() }

    let usedID = try f.seedAsset("blog/202610/used.png", sha: f.sha("used"), state: .active, byteSize: 500)
    let staleID = try f.seedAsset("blog/202610/stale.png", sha: f.sha("stale"), state: .archived, byteSize: 600)

    let blogID = try f.addProject(slug: "blog", name: "Blog")
    let docsID = try f.addProject(slug: "docs", name: "Docs")

    let oldBlogScan = try f.addScan(projectID: blogID)
    let currentBlogScan = try f.addScan(projectID: blogID, setAsLastScan: true)
    let currentDocsScan = try f.addScan(projectID: docsID, setAsLastScan: true)

    // Live references to `usedID` across 2 projects, 3 distinct files (2 lines in same file)
    try f.addUsage(projectID: blogID, assetID: usedID, key: "blog/202610/used.png", sourceRef: "posts/guide.md#L42", scanID: currentBlogScan)
    try f.addUsage(projectID: blogID, assetID: usedID, key: "blog/202610/used.png", sourceRef: "posts/guide.md#L12", scanID: currentBlogScan)
    try f.addUsage(projectID: blogID, assetID: usedID, key: "blog/202610/used.png", sourceRef: "posts/overview.md", scanID: currentBlogScan)
    try f.addUsage(projectID: docsID, assetID: usedID, key: "blog/202610/used.png", sourceRef: "en/intro#L1/setup.md#L99", scanID: currentDocsScan)
    // Stale reference to `usedID` should be ignored
    try f.addUsage(projectID: blogID, assetID: usedID, key: "blog/202610/used.png", sourceRef: "posts/old.md#L7", scanID: oldBlogScan)

    // Only stale + NULL-scan references to `staleID` -> should be removable!
    try f.addUsage(projectID: blogID, assetID: staleID, key: "blog/202610/stale.png", sourceRef: "posts/old.md#L9", scanID: oldBlogScan)
    try f.addUsage(projectID: blogID, assetID: staleID, key: "blog/202610/stale.png", sourceRef: "posts/legacy.md#L3", scanID: nil)

    let checker = StubHeadChecker { _ in .absent }
    let report = try await CatalogMissingObjects.check(
      backend: f.backend,
      checker: checker,
      in: f.db
    )

    #expect(report.removable.map(\.key) == ["blog/202610/stale.png"])
    #expect(report.skippedUsed.count == 1)

    let used = try #require(report.skippedUsed.first)
    #expect(used.assetID == usedID)
    #expect(used.key == "blog/202610/used.png")
    #expect(used.fileCount == 3)
    #expect(report.affectedFileCount == 3)

    #expect(used.references == [
      MissingDocumentReference(projectSlug: "blog", relativePath: "posts/guide.md", line: 12, sourceReference: "posts/guide.md#L12"),
      MissingDocumentReference(projectSlug: "blog", relativePath: "posts/guide.md", line: 42, sourceReference: "posts/guide.md#L42"),
      MissingDocumentReference(projectSlug: "blog", relativePath: "posts/overview.md", line: nil, sourceReference: "posts/overview.md"),
      MissingDocumentReference(projectSlug: "docs", relativePath: "en/intro#L1/setup.md", line: 99, sourceReference: "en/intro#L1/setup.md#L99"),
    ])
    #expect(used.references[0].displayPath == "blog / posts/guide.md")
    #expect(used.references[0].copyPath == "blog/posts/guide.md")
    #expect(report.affectedCopyPaths == [
      "blog/posts/guide.md",
      "blog/posts/overview.md",
      "docs/en/intro#L1/setup.md",
    ])
  }

  @Test("MissingDocumentReference.parse handles edge cases")
  func sourceRefParserEdgeCases() {
    let r1 = MissingDocumentReference.parse(sourceReference: "posts/a.md#L42")
    #expect(r1.relativePath == "posts/a.md")
    #expect(r1.line == 42)

    let r2 = MissingDocumentReference.parse(sourceReference: "posts/a#L1/b.md#L7")
    #expect(r2.relativePath == "posts/a#L1/b.md")
    #expect(r2.line == 7)

    let r3 = MissingDocumentReference.parse(sourceReference: "posts/a.md#Lfoo")
    #expect(r3.relativePath == "posts/a.md#Lfoo")
    #expect(r3.line == nil)

    let r4 = MissingDocumentReference.parse(sourceReference: "posts/a.md#L0")
    #expect(r4.relativePath == "posts/a.md#L0")
    #expect(r4.line == nil)

    let r5 = MissingDocumentReference.parse(sourceReference: "#L42")
    #expect(r5.relativePath == "#L42")
    #expect(r5.line == nil)
  }

  // MARK: - Concurrency bound & Cancellation

  @Test("Respects maxConcurrency limit and emits progress updates")
  func boundedConcurrencyAndProgress() async throws {
    let f = try MissingFixture()
    defer { f.remove() }

    for i in 0..<8 {
      try f.seedAsset("k/\(i).png", sha: f.sha("k\(i)"), state: .active, byteSize: 10)
    }

    let tracker = ConcurrencyTracker()
    let checker = StubHeadChecker { _ in
      await tracker.enter()
      try await Task.sleep(for: .milliseconds(25))
      await tracker.exit()
      return .present(sha256: nil)
    }

    let progressBox = ProgressCollector()
    let report = try await CatalogMissingObjects.check(
      backend: f.backend,
      checker: checker,
      in: f.db,
      maxConcurrency: 2,
      progress: { progress in
        progressBox.append(progress)
      }
    )

    let maxInFlight = await tracker.maxInFlight
    #expect(maxInFlight <= 2)
    #expect(maxInFlight >= 1)
    #expect(report.checkedCount == 8)
    #expect(!report.cancelled)

    let events = progressBox.events
    #expect(events.count == 8)
    #expect(events.first == MissingObjectsProgress(completed: 1, total: 8))
    #expect(events.last == MissingObjectsProgress(completed: 8, total: 8))
  }

  @Test("Task cancellation stops dispatching new HEAD requests and returns cancelled report")
  func taskCancellation() async throws {
    let f = try MissingFixture()
    defer { f.remove() }

    for i in 0..<12 {
      try f.seedAsset(String(format: "k/%02d.png", i), sha: f.sha("c\(i)"), state: .active, byteSize: 10)
    }

    let checker = StubHeadChecker { _ in
      try await Task.sleep(for: .milliseconds(30))
      return .absent
    }

    let task = Task {
      try await CatalogMissingObjects.check(
        backend: f.backend,
        checker: checker,
        in: f.db,
        maxConcurrency: 2
      )
    }

    // Cancel once the first HEAD is in flight, so the catalog reads are over
    // however loaded the machine is; a fixed delay could land inside them.
    var waited = 0
    while await checker.checkedKeys.isEmpty, waited < 2000 {
      try await Task.sleep(for: .milliseconds(5))
      waited += 1
    }
    task.cancel()

    let report = try await task.value
    #expect(report.cancelled)
    #expect(report.checkedCount < 12)
    #expect(report.unverified.isEmpty)
  }

  // MARK: - Local Removal Transaction

  @Test("Removal transaction deletes unused assets (cascading + orphan tags, no tombstones) and pending_deletions, skips newly used, preserves B/C and keep_remote=1")
  func removalTransaction() async throws {
    let f = try MissingFixture()
    defer { f.remove() }

    let removableAssetID = try f.seedAsset("a/removable.png", sha: f.sha("rem"), state: .archived, byteSize: 100)
    let newlyUsedAssetID = try f.seedAsset("b/newly-used.png", sha: f.sha("new"), state: .active, byteSize: 200)
    let skippedUsedAssetID = try f.seedAsset("c/used.png", sha: f.sha("used"), state: .active, byteSize: 300)
    let unverifiedAssetID = try f.seedAsset("d/unverified.png", sha: f.sha("unv"), state: .active, byteSize: 400)

    let pendingRemovableID = try f.seedPendingDeletion("e/stuck.png", sha: f.sha("stuck"), byteSize: 500, keepRemote: false)
    let pendingKeptID = try f.seedPendingDeletion("f/kept.png", sha: f.sha("kept"), byteSize: 600, keepRemote: true)

    let projectID = try f.addProject(slug: "blog", name: "Blog")
    let scanID = try f.addScan(projectID: projectID, setAsLastScan: true)

    // Attach memberships, labels, orphan tag, and shared tag
    try await f.db.write { db in
      try db.execute(sql: "INSERT INTO asset_project VALUES (?, ?, 'x')", arguments: [removableAssetID, projectID])
      try db.execute(sql: "INSERT INTO asset_label VALUES (?, 'red')", arguments: [removableAssetID])
      try db.execute(sql: "INSERT INTO tag (name) VALUES ('orphan-tag')")
      let orphanTagID = db.lastInsertedRowID
      try db.execute(sql: "INSERT INTO tag (name) VALUES ('shared-tag')")
      let sharedTagID = db.lastInsertedRowID
      try db.execute(sql: "INSERT INTO asset_tag VALUES (?, ?)", arguments: [removableAssetID, orphanTagID])
      try db.execute(sql: "INSERT INTO asset_tag VALUES (?, ?)", arguments: [removableAssetID, sharedTagID])
      try db.execute(sql: "INSERT INTO asset_tag VALUES (?, ?)", arguments: [unverifiedAssetID, sharedTagID])
    }

    // `skippedUsedAssetID` is already live-used during check
    try f.addUsage(projectID: projectID, assetID: skippedUsedAssetID, key: "c/used.png", sourceRef: "posts/a.md#L10", scanID: scanID)

    let checker = StubHeadChecker { key in
      if key == "d/unverified.png" {
        throw ObjectDeleteError.permissionDenied(backend: "r2", operation: "HeadObject")
      }
      return .absent
    }

    let report = try await CatalogMissingObjects.check(
      backend: f.backend,
      checker: checker,
      in: f.db
    )

    #expect(report.removable.map(\.key) == ["a/removable.png", "b/newly-used.png", "e/stuck.png"])
    #expect(report.skippedUsed.map(\.key) == ["c/used.png"])
    #expect(report.unverified.map(\.key) == ["d/unverified.png"])

    // Simulate a scan occurring AFTER check() and BEFORE remove(), making `newlyUsedAssetID` live-used!
    try f.addUsage(projectID: projectID, assetID: newlyUsedAssetID, key: "b/newly-used.png", sourceRef: "posts/new.md#L5", scanID: scanID)

    // Removal takes NO checker/network dependency at all (zero network requests).
    let result = try await CatalogMissingObjects.remove(report.removable, in: f.db)

    #expect(result.removedCatalogCount == 1)
    #expect(result.removedPendingCount == 1)
    #expect(result.totalRemoved == 2)
    #expect(result.skippedNewlyUsedCount == 1)
    #expect(result.removedSha256s == Set([f.sha("rem"), f.sha("stuck")]))

    // Verify DB state
    let remainingAssetIDs = try await f.db.read { db in
      try Int64.fetchAll(db, sql: "SELECT id FROM asset ORDER BY id")
    }
    #expect(remainingAssetIDs == [newlyUsedAssetID, skippedUsedAssetID, unverifiedAssetID])

    // No tombstones written; pendingRemovableID removed; pendingKeptID untouched!
    let remainingPendingIDs = try await f.db.read { db in
      try Int64.fetchAll(db, sql: "SELECT id FROM pending_deletion ORDER BY id")
    }
    #expect(remainingPendingIDs == [pendingKeptID])
    #expect(!remainingPendingIDs.contains(pendingRemovableID))

    // Orphan tag deleted, shared tag preserved
    let remainingTags = try await f.db.read { db in
      try String.fetchAll(db, sql: "SELECT name FROM tag ORDER BY name")
    }
    #expect(remainingTags == ["shared-tag"])

    // Cascaded asset_project and asset_label for removed asset are gone
    let remainingProjectLinks = try await f.db.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset_project WHERE asset_id = ?", arguments: [removableAssetID])
    }
    #expect(remainingProjectLinks == 0)

    let remainingLabels = try await f.db.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset_label WHERE asset_id = ?", arguments: [removableAssetID])
    }
    #expect(remainingLabels == 0)

    // Verify post-removal report helper
    let remainingReport = report.removing(result)
    #expect(remainingReport.removable.map(\.key) == ["b/newly-used.png"])
    #expect(remainingReport.skippedUsed == report.skippedUsed)
    #expect(remainingReport.unverified == report.unverified)
  }

  // MARK: - End-to-end with real S3ObjectDeleter conforming to ObjectHeadChecking

  @Test("Works end-to-end with S3ObjectDeleter as ObjectHeadChecking")
  func endToEndWithS3ObjectDeleter() async throws {
    let f = try MissingFixture()
    defer { f.remove() }

    try f.seedAsset("blog/present.png", sha: f.sha("p"), state: .active, byteSize: 10)
    try f.seedAsset("blog/missing.png", sha: f.sha("m"), state: .archived, byteSize: 20)
    try f.seedAsset("blog/denied.png", sha: f.sha("d"), state: .active, byteSize: 30)
    try f.seedAsset("blog/badauth.png", sha: f.sha("b"), state: .active, byteSize: 40)

    MissingStubURLProtocol.reset()
    let deleter: any ObjectHeadChecking = S3ObjectDeleter(
      backend: f.backend,
      credentials: BackendCredentials(accessKeyID: "AKIDTEST", secretAccessKey: "SECRETTEST"),
      session: MissingStubURLProtocol.session
    )

    let report = try await CatalogMissingObjects.check(
      backend: f.backend,
      checker: deleter,
      in: f.db,
      maxConcurrency: 2
    )

    #expect(report.checkedCount == 4)
    #expect(report.removable.map(\.key) == ["blog/missing.png"])
    let unverifiedByKey = Dictionary(uniqueKeysWithValues: report.unverified.map { ($0.key, $0.errorSummary) })
    #expect(unverifiedByKey["blog/denied.png"] == "403 Forbidden")
    #expect(unverifiedByKey["blog/badauth.png"] == "HTTP 400 (InvalidAccessKeyId)")
    #expect(MissingStubURLProtocol.deleteCount == 0)
  }

  // MARK: - Active Listing, Last-Seen Tracking & ID Curation

  @Test("checkActive filters active assets, resolves references and lastSeenAt across runs")
  func checkActiveListingAndLastSeen() async throws {
    let f = try MissingFixture()
    defer { f.remove() }

    let projectID = try f.addProject(slug: "blog", name: "Blog")
    let scanID = try f.addScan(projectID: projectID, setAsLastScan: true)

    let activeMissingID = try await f.db.write { db -> Int64 in
      try Asset(
        sha256: f.sha("am1"),
        backendID: f.backend.id!,
        key: "202601/missing.jpg",
        byteSize: 20_000,
        width: 640,
        height: 480,
        mime: "image/jpeg",
        originalFilename: "missing.jpg",
        state: AssetState.active.rawValue,
        meta: "{}",
        uploadedAt: "2026-01-12T10:00:00Z",
        createdAt: "2026-01-12T10:00:00Z",
        updatedAt: "2026-01-12T10:00:00Z"
      ).insertAndFetch(db).id!
    }
    try f.seedAsset("202601/present.jpg", sha: f.sha("ap1"), state: .active, byteSize: 15_000)
    try f.seedAsset("202601/archived.jpg", sha: f.sha("aa1"), state: .archived, byteSize: 18_000)
    try f.seedPendingDeletion("202601/pending.jpg", sha: f.sha("pd1"), byteSize: 12_000, keepRemote: false)
    try f.addUsage(
      projectID: projectID,
      assetID: activeMissingID,
      key: "202601/missing.jpg",
      sourceRef: "posts/weekly.md#L8",
      scanID: scanID
    )

    let feb2 = ISO8601DateFormatter().date(from: "2026-02-02T21:10:00Z")!
    let feb10 = ISO8601DateFormatter().date(from: "2026-02-10T21:10:00Z")!
    let feb12 = ISO8601DateFormatter().date(from: "2026-02-12T21:10:00Z")!

    // Run 1 (Feb 2): missing.jpg is still present in bucket -> establishes lastSeen = Feb 2.
    let presentChecker = StubHeadChecker { _ in .present(sha256: nil) }
    let firstListing = try await CatalogMissingObjects.checkActive(
      backend: f.backend, checker: presentChecker, in: f.db, now: feb2)
    #expect(firstListing.checkedCount == 2)
    #expect(firstListing.records.isEmpty)

    // Run 2 (Feb 10): missing.jpg is now gone (404).
    let missingChecker = StubHeadChecker { key in
      key == "202601/missing.jpg" ? .absent : .present(sha256: nil)
    }
    let secondListing = try await CatalogMissingObjects.checkActive(
      backend: f.backend, checker: missingChecker, in: f.db, now: feb10)
    #expect(secondListing.checkedCount == 2)
    #expect(secondListing.records.count == 1)
    let rec = try #require(secondListing.records.first)
    #expect(rec.assetID == activeMissingID)
    #expect(rec.width == 640 && rec.height == 480)
    #expect(rec.mime == "image/jpeg")
    #expect(rec.originalFilename == "missing.jpg")
    #expect(rec.uploadedAt == "2026-01-12T10:00:00Z")
    #expect(rec.lastSeenAt == "2026-02-02T21:10:00.000Z")
    #expect(rec.url == "https://cdn.missing.invalid/202601/missing.jpg")
    #expect(rec.references.map(\.line) == [8])

    // Run 3 (Feb 12): still gone -> lastSeenAt stays Feb 2 (not Feb 10).
    let thirdListing = try await CatalogMissingObjects.checkActive(
      backend: f.backend, checker: missingChecker, in: f.db, now: feb12)
    #expect(thirdListing.records.first?.lastSeenAt == "2026-02-02T21:10:00.000Z")
  }

  @Test("CatalogAssets.setState forAssetIDs archives only the targeted backend record")
  func setStateByAssetIDsIsUnambiguousAcrossBackends() async throws {
    let f = try MissingFixture()
    defer { f.remove() }
    let b2 = try f.addBackend(slug: "b2", bucket: "other-bucket")

    let id1 = try f.seedAsset("shared/photo.png", sha: f.sha("b1"), state: .active, byteSize: 100)
    let id2 = try f.seedAsset(
      "shared/photo.png", sha: f.sha("b2"), state: .active, byteSize: 100, backendID: b2.id!)

    let changes = try await CatalogAssets.setState(.archived, forAssetIDs: [id1], in: f.db)
    #expect(changes.count == 1)
    #expect(changes[0].after.state == AssetState.archived.rawValue)

    let states = try await f.db.read { db in
      [
        try String.fetchOne(db, sql: "SELECT state FROM asset WHERE id = ?", arguments: [id1]),
        try String.fetchOne(db, sql: "SELECT state FROM asset WHERE id = ?", arguments: [id2]),
      ]
    }
    #expect(states == ["archived", "active"])
  }
}

// MARK: - Test Helpers

private struct MissingFixture {
  let directory: URL
  let db: DatabasePool
  let backend: Backend

  init(urlPrefix: String = "https://cdn.missing.invalid") throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-missing-\(UUID().uuidString)", isDirectory: true)
    db = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(db)
    backend = try db.write { db in
      try Backend(
        slug: "r2",
        kind: "r2",
        endpoint: "https://s3.missing.invalid",
        bucket: "image-hosting",
        region: "auto",
        urlPrefix: urlPrefix,
        keychainRef: "r2",
        createdAt: "2026-10-09T00:00:00Z",
        updatedAt: "2026-10-09T00:00:00Z"
      ).insertAndFetch(db)
    }
  }

  func sha(_ seed: String) -> String {
    Hashing.sha256(of: Data(seed.utf8))
  }

  func addBackend(slug: String, bucket: String) throws -> Backend {
    try db.write { db in
      try Backend(
        slug: slug,
        kind: "s3",
        endpoint: "https://s3.other.invalid",
        bucket: bucket,
        region: "us-east-1",
        urlPrefix: "https://cdn.other.invalid",
        keychainRef: slug,
        createdAt: "2026-10-09T00:00:00Z",
        updatedAt: "2026-10-09T00:00:00Z"
      ).insertAndFetch(db)
    }
  }

  @discardableResult
  func seedAsset(
    _ key: String,
    sha: String,
    state: AssetState,
    byteSize: Int64,
    backendID: Int64? = nil
  ) throws -> Int64 {
    try db.write { db in
      try Asset(
        sha256: sha,
        backendID: backendID ?? backend.id!,
        key: key,
        byteSize: byteSize,
        mime: "image/png",
        state: state.rawValue,
        meta: "{}",
        uploadedAt: "2026-10-09T00:00:00Z",
        createdAt: "2026-10-09T00:00:00Z",
        updatedAt: "2026-10-09T00:00:00Z"
      ).insertAndFetch(db).id!
    }
  }

  @discardableResult
  func seedPendingDeletion(
    _ key: String,
    sha: String,
    byteSize: Int64,
    keepRemote: Bool,
    backendID: Int64? = nil
  ) throws -> Int64 {
    try db.write { db in
      try db.execute(
        sql: """
          INSERT INTO pending_deletion
            (backend_id, key, sha256, byte_size, keep_remote, phase, snapshot, requested_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, '{}', 'x', 'x')
          """,
        arguments: [
          backendID ?? backend.id!,
          key,
          sha,
          byteSize,
          keepRemote ? 1 : 0,
          keepRemote ? DeletionPhase.kept.rawValue : DeletionPhase.staged.rawValue,
        ]
      )
      return db.lastInsertedRowID
    }
  }

  @discardableResult
  func addProject(slug: String, name: String) throws -> Int64 {
    try db.write { db in
      try db.execute(
        sql: "INSERT INTO project (slug, name, backend_id, created_at, updated_at) VALUES (?, ?, ?, 'x', 'x')",
        arguments: [slug, name, backend.id!]
      )
      return db.lastInsertedRowID
    }
  }

  @discardableResult
  func addScan(projectID: Int64, setAsLastScan: Bool = false) throws -> Int64 {
    try db.write { db in
      try db.execute(
        sql: "INSERT INTO scan (project_id, started_at, finished_at) VALUES (?, 'x', 'x')",
        arguments: [projectID]
      )
      let scanID = db.lastInsertedRowID
      if setAsLastScan {
        try db.execute(
          sql: "UPDATE project SET last_scan_id = ? WHERE id = ?",
          arguments: [scanID, projectID]
        )
      }
      return scanID
    }
  }

  func addUsage(
    projectID: Int64,
    assetID: Int64,
    key: String,
    sourceRef: String,
    scanID: Int64?
  ) throws {
    try db.write { db in
      try db.execute(
        sql: """
          INSERT INTO usage (project_id, asset_id, raw_url, source_ref, first_seen, last_seen, last_scan_id)
          VALUES (?, ?, ?, ?, 'x', 'x', ?)
          """,
        arguments: [projectID, assetID, "https://cdn.missing.invalid/\(key)", sourceRef, scanID]
      )
    }
  }

  func remove() {
    try? FileManager.default.removeItem(at: directory)
  }
}

private actor StubHeadChecker: ObjectHeadChecking {
  private let handler: @Sendable (String) async throws -> ObjectPresence
  private(set) var checkedKeys: [String] = []

  init(_ handler: @escaping @Sendable (String) async throws -> ObjectPresence) {
    self.handler = handler
  }

  func head(key: String) async throws -> ObjectPresence {
    checkedKeys.append(key)
    return try await handler(key)
  }
}

private actor ConcurrencyTracker {
  private var inFlight = 0
  private(set) var maxInFlight = 0

  func enter() {
    inFlight += 1
    if inFlight > maxInFlight {
      maxInFlight = inFlight
    }
  }

  func exit() {
    inFlight -= 1
  }
}

private final class ProgressCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [MissingObjectsProgress] = []

  var events: [MissingObjectsProgress] {
    lock.withLock { storage }
  }

  func append(_ event: MissingObjectsProgress) {
    lock.withLock { storage.append(event) }
  }
}

private final class MissingStubURLProtocol: URLProtocol {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var _deleteCount = 0

  static var deleteCount: Int {
    lock.withLock { _deleteCount }
  }

  static func reset() {
    lock.withLock { _deleteCount = 0 }
  }

  static var session: URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MissingStubURLProtocol.self]
    return URLSession(configuration: config)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let method = request.httpMethod ?? ""
    if method == "DELETE" {
      Self.lock.withLock { Self._deleteCount += 1 }
    }
    let path = request.url?.path ?? ""
    let status: Int
    let body: Data
    if path.hasSuffix("/blog/present.png") {
      status = 200
      body = Data()
    } else if path.hasSuffix("/blog/missing.png") {
      status = 404
      body = Data()
    } else if path.hasSuffix("/blog/denied.png") {
      status = 403
      body = Data()
    } else if path.hasSuffix("/blog/badauth.png") {
      status = 400
      if method == "GET" {
        body = Data("<Error><Code>InvalidAccessKeyId</Code><Message>Bad key</Message></Error>".utf8)
      } else {
        body = Data()
      }
    } else {
      status = 404
      body = Data()
    }

    let response = HTTPURLResponse(
      url: request.url!,
      statusCode: status,
      httpVersion: "HTTP/1.1",
      headerFields: nil
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if !body.isEmpty {
      client?.urlProtocol(self, didLoad: body)
    }
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
