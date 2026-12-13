import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import Testing

@MainActor
@Suite(.timeLimit(.minutes(3))) struct MissingObjectsTests {
  // MARK: - Helpers

  private func makeRemovable(
    id: Int64,
    key: String,
    sha256: String,
    byteSize: Int64 = 1024,
    kind: MissingRemovableRecord.Kind? = nil
  ) -> MissingRemovableRecord {
    MissingRemovableRecord(
      kind: kind ?? .asset(id: id, state: .archived),
      key: key,
      sha256: sha256,
      byteSize: byteSize
    )
  }

  private func makeUsed(
    assetID: Int64,
    key: String,
    references: [MissingDocumentReference]
  ) -> MissingUsedRecord {
    MissingUsedRecord(
      assetID: assetID,
      key: key,
      sha256: "sha-used-\(assetID)",
      byteSize: 2048,
      references: references
    )
  }

  private func makeSampleReport() -> MissingObjectsReport {
    MissingObjectsReport(
      backendSlug: "r2",
      bucket: "image-hosting",
      checkedCount: 80,
      removable: [
        makeRemovable(
          id: 1, key: "202511/2025-11-04-desk-setup-3fa1c09b2e77.jpeg", sha256: "sha1",
          byteSize: 214_000, kind: .asset(id: 1, state: .archived)),
        makeRemovable(
          id: 2, key: "202512/screenshot-2025-12-18-a91e04d7c352.png", sha256: "sha2",
          byteSize: 88_000, kind: .asset(id: 2, state: .active)),
        makeRemovable(
          id: 3, key: "202601/kyoto-night-0c7be2f41d90.webp", sha256: "sha3",
          byteSize: 132_000, kind: .pendingDeletion(id: 3)),
      ],
      skippedUsed: [
        makeUsed(
          assetID: 10,
          key: "202512/router-topology-5e2d81a0c4f3.png",
          references: [
            MissingDocumentReference(projectSlug: "astro-blog", sourceReference: "blog/posts/2026-09-setup.md#L42"),
            MissingDocumentReference(projectSlug: "astro-blog", sourceReference: "notes/infra.md#L17"),
            MissingDocumentReference(projectSlug: "astro-blog", sourceReference: "blog/posts/2026-10-homelab.md#L8"),
          ]),
        makeUsed(
          assetID: 11,
          key: "202601/cover-amsterdam-7b19ce04a2d6.jpeg",
          references: [
            MissingDocumentReference(projectSlug: "astro-blog", sourceReference: "blog/posts/2025-05-14-amsterdam.md#L46"),
          ]),
      ],
      unverified: [
        MissingUnverifiedRecord(
          kind: .asset(id: 20, state: .active),
          key: "202511/banner-wide-d40f1b7e9a35.jpeg",
          errorSummary: "403 Forbidden")
      ]
    )
  }

  private func row(
    _ state: MissingObjectsState,
    bucket: String = "image-hosting",
    credentials: Bool = true,
    canCheck: Bool = true
  ) -> MissingObjectsRowContent {
    MissingObjectsRowContent.make(
      state: state,
      bucket: bucket,
      credentialsConfigured: credentials,
      canCheck: canCheck
    )
  }

  // MARK: - Tools Row Content (States A–E)

  @Test("State A (notChecked): Check enabled when configured; disabled with note without credentials")
  func rowStateA() {
    let ready = row(.notChecked)
    #expect(ready.checkTitle == "Check")
    #expect(ready.checkEnabled)
    #expect(ready.statusLines.isEmpty)
    #expect(ready.progress == nil)
    #expect(!ready.showsCancel && !ready.showsReview)

    let locked = row(.notChecked, credentials: false)
    #expect(locked.checkTitle == "Check")
    #expect(!locked.checkEnabled)
    #expect(locked.statusLines == [.init(tone: .note, text: MissingObjectsRowContent.missingCredentialsText)])
  }

  @Test("State B (checking): spinner, Checking <bucket>… X of Y, 4pt progress fraction, Cancel")
  func rowStateB() {
    let checking = row(.checking(completed: 34, total: 80))
    #expect(checking.statusLines == [.init(tone: .spinner, text: "Checking image-hosting… 34 of 80")])
    #expect(checking.progress == 34.0 / 80.0)
    #expect(checking.showsCancel)
    #expect(checking.checkTitle == nil && !checking.showsReview)

    let starting = row(.checking(completed: 0, total: 0))
    #expect(starting.statusLines == [.init(tone: .spinner, text: "Checking image-hosting…")])
    #expect(starting.progress == 0)
  }

  @Test("State C (checked, nothing missing): green check + All N records are in <bucket>., Check Again")
  func rowStateC() {
    let report = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 80,
      removable: [], skippedUsed: [], unverified: [])
    let content = row(.checked(report))
    #expect(content.statusLines == [.init(tone: .success, text: "All 80 records are in image-hosting.")])
    #expect(content.checkTitle == "Check Again" && content.checkEnabled)
    #expect(!content.showsReview && !content.showsCancel && content.progress == nil)

    let one = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 1,
      removable: [], skippedUsed: [], unverified: [])
    #expect(row(.checked(one)).statusLines == [.init(tone: .success, text: "1 record is in image-hosting.")])

    let zero = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 0,
      removable: [], skippedUsed: [], unverified: [])
    #expect(row(.checked(zero)).statusLines == [.init(tone: .success, text: "No library records for image-hosting.")])
  }

  @Test("State D (checked, findings): warning summary, Review… + Check Again")
  func rowStateD() {
    let mixed = row(.checked(makeSampleReport()))
    #expect(
      mixed.statusLines == [
        .init(tone: .warning, text: "5 missing in image-hosting · 2 still used in docs")
      ])
    #expect(mixed.showsReview)
    #expect(mixed.checkTitle == "Check Again" && mixed.checkEnabled)

    let removableOnly = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 10,
      removable: [makeRemovable(id: 1, key: "a.png", sha256: "s1")],
      skippedUsed: [], unverified: [])
    #expect(
      row(.checked(removableOnly)).statusLines == [
        .init(tone: .warning, text: "1 missing in image-hosting")
      ])

    let unverifiedOnly = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 10,
      removable: [], skippedUsed: [],
      unverified: [.init(kind: .asset(id: 1, state: .active), key: "a.png", errorSummary: "403 Forbidden")])
    #expect(
      row(.checked(unverifiedOnly)).statusLines == [
        .init(tone: .warning, text: "1 could not be verified in image-hosting")
      ])
    #expect(row(.checked(unverifiedOnly)).showsReview)
  }

  @Test("State E (removed): green Removed line + optional yellow Kept line + Review… when remaining")
  func rowStateE() {
    let report = makeSampleReport()
    let result = MissingRemovalResult(
      removedCatalogCount: 2,
      removedPendingCount: 1,
      removedSha256s: ["sha1", "sha2", "sha3"],
      skippedNewlyUsedCount: 0,
      removedRecordIDs: Set(report.removable.map(\.id))
    )
    let remainingOnlyUsed = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 77,
      removable: [], skippedUsed: report.skippedUsed, unverified: [])
    let withKept = row(.removed(result: result, remaining: remainingOnlyUsed))
    #expect(
      withKept.statusLines == [
        .init(tone: .success, text: "Removed 3 records."),
        .init(tone: .warning, text: "Kept 2 still used in docs."),
      ])
    #expect(withKept.showsReview)
    #expect(withKept.checkTitle == "Check Again")

    let cleanRemaining = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 77,
      removable: [], skippedUsed: [], unverified: [])
    let allClean = row(.removed(result: result, remaining: cleanRemaining))
    #expect(allClean.statusLines == [.init(tone: .success, text: "Removed 3 records.")])
    #expect(!allClean.showsReview)
    #expect(allClean.checkTitle == "Check Again")
  }

  @Test("Failed state shows error line and Check button")
  func rowFailed() {
    let failed = row(.failed("No credentials configured"))
    #expect(failed.statusLines == [.init(tone: .error, text: "No credentials configured")])
    #expect(failed.checkTitle == "Check" && !failed.showsReview && !failed.showsCancel)
  }

  // MARK: - Review Sheet Content

  @Test("Review sheet normal state (02-Review) matches copy, counts, badges, Copy Paths, and collapse")
  func reviewContentNormal() {
    let report = makeSampleReport()
    let content = MissingObjectsReviewContent.make(report: report)
    #expect(content.title == "5 Records Missing from image-hosting")
    #expect(
      content.subtitle
        == "The bucket says these files are gone (HEAD 404). Removing only cleans up the library; the bucket isn’t touched.")
    #expect(!content.isNothingToRemove)
    #expect(content.willRemoveDetail == "2 records, 1 unfinished deletion")
    #expect(content.removeButtonTitle == "Remove 3 Records")
    #expect(
      content.copyPathsText
        == [
          "astro-blog/blog/posts/2026-09-setup.md",
          "astro-blog/notes/infra.md",
          "astro-blog/blog/posts/2026-10-homelab.md",
          "astro-blog/blog/posts/2025-05-14-amsterdam.md",
        ].joined(separator: "\n"))

    #expect(MissingObjectsReviewContent.statusBadge(for: .asset(id: 1, state: .archived)) == "Archived")
    #expect(MissingObjectsReviewContent.statusBadge(for: .asset(id: 2, state: .active)) == "Active")
    #expect(MissingObjectsReviewContent.statusBadge(for: .pendingDeletion(id: 3)) == "Unfinished deletion")

    let refs = report.skippedUsed[0].references
    let collapsed = MissingObjectsReviewContent.visibleReferences(refs, expanded: false)
    #expect(collapsed.visible.count == 2)
    #expect(collapsed.hiddenCount == 1)

    let expanded = MissingObjectsReviewContent.visibleReferences(refs, expanded: true)
    #expect(expanded.visible.count == 3)
    #expect(expanded.hiddenCount == 0)
  }

  @Test("Review sheet edge state (03-Review-NothingToRemove): None, no Cancel/Remove, Done only")
  func reviewContentEdgeState() {
    let sample = makeSampleReport()
    let edgeReport = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 77,
      removable: [], skippedUsed: sample.skippedUsed, unverified: [])
    let content = MissingObjectsReviewContent.make(report: edgeReport)
    #expect(content.title == "2 Records Missing from image-hosting")
    #expect(
      content.subtitle
        == "Nothing to remove yet. Both are still used in documents; fix those links, then check again.")
    #expect(content.isNothingToRemove)
    #expect(content.willRemoveDetail == nil)
    #expect(content.removeButtonTitle == nil)

    let singleUsed = MissingObjectsReport(
      backendSlug: "r2", bucket: "image-hosting", checkedCount: 1,
      removable: [], skippedUsed: [sample.skippedUsed[1]], unverified: [])
    let singleContent = MissingObjectsReviewContent.make(report: singleUsed)
    #expect(singleContent.title == "1 Record Missing from image-hosting")
    #expect(
      singleContent.subtitle
        == "Nothing to remove yet. It is still used in documents; fix those links, then check again.")
  }

  // MARK: - Model State Machine

  @Test("Model transitions: check -> review -> remove -> sheet closes + E -> reopen review in edge state")
  func modelFullFlow() async {
    let report = makeSampleReport()
    let checker = StubMissingObjectsChecker(report: report)
    let model = MissingObjectsModel(checker: checker)
    var removedCallbackShas: Set<String>?
    model.onRemoved = { removedCallbackShas = $0 }

    await model.check(backendSlug: "r2")
    #expect(model.state == .checked(report))
    #expect(!model.isReviewPresented)

    model.openReview()
    #expect(model.isReviewPresented)
    #expect(model.reviewReport == report)

    await model.removeMissing()
    #expect(!model.isReviewPresented)
    #expect(removedCallbackShas == ["sha1", "sha2", "sha3"])

    guard case let .removed(result, remaining) = model.state else {
      Issue.record("Expected .removed state, got \(model.state)")
      return
    }
    #expect(result.totalRemoved == 3)
    #expect(remaining.removable.isEmpty)
    #expect(remaining.skippedUsed.count == 2)
    #expect(remaining.unverified.count == 1)

    // Reopening review from state E enters edge state (nothing left to remove).
    model.openReview()
    #expect(model.isReviewPresented)
    #expect(model.reviewReport?.removable.isEmpty == true)
    #expect(MissingObjectsReviewContent.make(report: model.reviewReport!).isNothingToRemove)
  }

  @Test("Model cancelCheck restores prior state")
  func modelCancelCheck() async {
    let checker = BlockingMissingObjectsChecker()
    let model = MissingObjectsModel(checker: checker)

    let task = Task { await model.check(backendSlug: "r2") }
    await checker.waitUntilStarted()
    if case .checking = model.state {
      // expected
    } else {
      Issue.record("Expected .checking state while check is in flight")
    }

    model.cancelCheck()
    await task.value
    #expect(model.state == .notChecked)
    #expect(!model.isBusy)
  }

  @Test("Switching backends in BackendsModel resets missingObjects state")
  func backendSwitchResetsMissingObjects() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO backend
            (id, slug, kind, endpoint, bucket, region, url_prefix, keychain_ref, meta,
             created_at, updated_at)
          VALUES
            (2, 'archive', 's3', 'https://archive.example.com', 'old-images', 'eu',
             'https://old.example.com', 'backend.archive', '{}',
             '2026-08-01T00:00:00Z', '2026-08-01T00:00:00Z')
          """)
    }

    let checker = StubMissingObjectsChecker(report: makeSampleReport())
    let backends = BackendsModel(
      reader: CatalogBackendsReader(database: database),
      missingObjectsChecker: checker
    )
    await backends.load()
    await backends.missingObjects.check(backendSlug: "r2")
    #expect(backends.missingObjects.state != .notChecked)

    await backends.select("archive")
    #expect(backends.missingObjects.state == .notChecked)
    #expect(!backends.missingObjects.isReviewPresented)
  }

  @Test("CatalogMissingObjectsChecker checks via ObjectHeadChecking and removes confirmed-404 records")
  func catalogCheckerEndToEnd() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }

    // Seed one absent asset in the test DB.
    let absentKey = "202601/missing-e2e-deadbeef1234.png"
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO asset
            (backend_id, key, sha256, mime, byte_size, state, uploaded_at, created_at, updated_at)
          VALUES
            (1, ?, 'sha-missing-e2e', 'image/png', 4096, 'archived',
             '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')
          """,
        arguments: [absentKey]
      )
    }

    let checker = CatalogMissingObjectsChecker(
      database: database,
      loadCredentials: { _ in BackendCredentials(accessKeyID: "ak", secretAccessKey: "sk") },
      headCheckerFactory: { _, _ in
        StubHeadChecker(absentKeys: [absentKey])
      }
    )

    let model = MissingObjectsModel(checker: checker)
    await model.check(backendSlug: "r2")

    guard case let .checked(report) = model.state else {
      Issue.record("Expected .checked, got \(model.state)")
      return
    }
    #expect(report.removable.map(\.key) == [absentKey])

    model.openReview()
    await model.removeMissing()

    let remainingCount = try await database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE key = ?", arguments: [absentKey])
    }
    #expect(remainingCount == 0)
  }
}

// MARK: - Test Doubles

private struct StubMissingObjectsChecker: MissingObjectsChecking {
  let report: MissingObjectsReport

  func check(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsReport {
    progress(MissingObjectsProgress(completed: report.checkedCount, total: report.checkedCount))
    return report
  }

  func remove(_ records: [MissingRemovableRecord]) async throws -> MissingRemovalResult {
    var catalog = 0
    var pending = 0
    for record in records {
      switch record.kind {
      case .asset: catalog += 1
      case .pendingDeletion: pending += 1
      }
    }
    return MissingRemovalResult(
      removedCatalogCount: catalog,
      removedPendingCount: pending,
      removedSha256s: Set(records.map(\.sha256)),
      skippedNewlyUsedCount: 0,
      removedRecordIDs: Set(records.map(\.id))
    )
  }
}

private actor BlockingMissingObjectsChecker: MissingObjectsChecking {
  private var startedContinuation: CheckedContinuation<Void, Never>?
  private var started = false

  func waitUntilStarted() async {
    if started { return }
    await withCheckedContinuation { continuation in
      startedContinuation = continuation
    }
  }

  func check(
    backendSlug: String,
    progress: @escaping @Sendable (MissingObjectsProgress) -> Void
  ) async throws -> MissingObjectsReport {
    started = true
    startedContinuation?.resume()
    startedContinuation = nil
    progress(MissingObjectsProgress(completed: 1, total: 10))
    try await Task.sleep(nanoseconds: 10_000_000_000)
    return MissingObjectsReport(
      backendSlug: backendSlug, bucket: "image-hosting", checkedCount: 10,
      removable: [], skippedUsed: [], unverified: [])
  }

  func remove(_ records: [MissingRemovableRecord]) async throws -> MissingRemovalResult {
    MissingRemovalResult(
      removedCatalogCount: 0, removedPendingCount: 0,
      removedSha256s: [], skippedNewlyUsedCount: 0)
  }
}

private struct StubHeadChecker: ObjectHeadChecking {
  let absentKeys: Set<String>

  func head(key: String) async throws -> ObjectPresence {
    absentKeys.contains(key) ? .absent : .present(sha256: nil)
  }
}
