import AppKit
import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import SwiftUI
import Testing

@MainActor
@Suite struct UsageSyncTests {
  @Test("Empty usage scans require confirmation, write once, and report core counts")
  func emptyScanConfirmation() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let previous = UsageDocument(
      project: "blog",
      refs: [
        UsageReference(
          rawURL: "https://img.example.com/blog/known.png",
          sourceReference: "posts/known.md")
      ])
    _ = try CatalogUsage.sync(previous, project: "blog", in: database)
    let source = directory.appendingPathComponent("empty-usage.json")
    try JSONEncoder().encode(UsageDocument(project: "blog", refs: [])).write(to: source)
    let synchronizer = CatalogUsageSynchronizer(database: database)
    let model = UsageSyncModel(synchronizer: synchronizer) { source }
    await model.loadProjects()
    model.selectedProject = "blog"
    let before = try scanCount(database)

    await model.chooseAndSync()

    #expect(model.requiresEmptyScanConfirmation)
    #expect(try scanCount(database) == before)
    #expect(model.result == nil)
    model.cancelEmptyScan()
    #expect(try scanCount(database) == before)

    await model.chooseAndSync()
    await model.confirmEmptyScan()

    let result = try #require(model.result)
    #expect(result.foundCount == 0)
    #expect(result.scanID > 0)
    #expect(try scanCount(database) == before + 1)
    let stored: Row? = try database.read { db in
      try Row.fetchOne(db, sql: "SELECT id, found_count FROM scan ORDER BY id DESC")
    }
    #expect(stored?["id"] as Int64? == result.scanID)
    #expect(stored?["found_count"] as Int? == result.foundCount)
  }

  @Test("Usage document validation errors remain specific")
  func validationErrorsRemainSpecific() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }

    let mismatch = directory.appendingPathComponent("mismatch.json")
    try JSONEncoder().encode(UsageDocument(project: "notes", refs: [])).write(to: mismatch)
    let mismatchModel = UsageSyncModel(
      synchronizer: CatalogUsageSynchronizer(database: database), chooseSource: { mismatch })
    await mismatchModel.loadProjects()
    mismatchModel.selectedProject = "blog"
    await mismatchModel.chooseAndSync()
    #expect(
      mismatchModel.errorMessage
        == UsageCatalogError.projectMismatch(expected: "blog", actual: "notes").description)

    let schema = directory.appendingPathComponent("schema.json")
    try Data(#"{"schema":2,"project":"blog","refs":[]}"#.utf8).write(to: schema)
    let schemaModel = UsageSyncModel(
      synchronizer: CatalogUsageSynchronizer(database: database), chooseSource: { schema })
    await schemaModel.loadProjects()
    schemaModel.selectedProject = "blog"
    await schemaModel.chooseAndSync()
    #expect(schemaModel.errorMessage == UsageCatalogError.unsupportedSchema(2).description)

    let invalid = directory.appendingPathComponent("invalid.json")
    try Data(#"{"schema":1,"refs":[]}"#.utf8).write(to: invalid)
    let invalidModel = UsageSyncModel(
      synchronizer: CatalogUsageSynchronizer(database: database), chooseSource: { invalid })
    await invalidModel.loadProjects()
    invalidModel.selectedProject = "blog"
    await invalidModel.chooseAndSync()
    #expect(
      invalidModel.errorMessage == UsageCatalogError.invalidDocumentField("project").description)
  }

  @Test("Usage document results and errors stay scoped per project")
  func perProjectDocumentResultsAndErrors() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let blogDoc = directory.appendingPathComponent("blog.json")
    try JSONEncoder().encode(
      UsageDocument(
        project: "blog",
        refs: [
          UsageReference(
            rawURL: "https://img.example.com/blog/known.png",
            sourceReference: "posts/known.md")
        ])
    ).write(to: blogDoc)
    let mismatchDoc = directory.appendingPathComponent("mismatch.json")
    try JSONEncoder().encode(UsageDocument(project: "blog", refs: [])).write(to: mismatchDoc)

    var chosenURL: URL? = blogDoc
    let model = UsageSyncModel(
      synchronizer: CatalogUsageSynchronizer(database: database),
      chooseSource: { chosenURL })
    await model.loadProjects()

    await model.chooseAndSync(project: "blog")
    #expect(model.documentResult(for: "blog")?.foundCount == 1)
    #expect(model.documentError(for: "blog") == nil)
    #expect(model.documentResult(for: "notes") == nil)
    #expect(model.documentError(for: "notes") == nil)

    chosenURL = mismatchDoc
    await model.chooseAndSync(project: "notes")
    #expect(
      model.documentError(for: "notes")
        == UsageCatalogError.projectMismatch(expected: "notes", actual: "blog").description)
    #expect(model.documentResult(for: "blog")?.foundCount == 1)
    #expect(model.documentError(for: "blog") == nil)
  }

  @Test("Projects settings hosts Usage document sync scoped to the selected project")
  func usageDocumentLivesInProjectsSettings() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let doc = directory.appendingPathComponent("blog.json")
    try JSONEncoder().encode(
      UsageDocument(
        project: "blog",
        refs: [
          UsageReference(
            rawURL: "https://img.example.com/blog/known.png",
            sourceReference: "posts/known.md")
        ])
    ).write(to: doc)

    let settings = ProjectSettingsModel(store: CatalogProjectSettingsStore(database: database))
    settings.load()
    let rows = try #require(settings.snapshot?.rows)
    let blog = try #require(rows.first { $0.slug == "blog" })
    let notes = try #require(rows.first { $0.slug == "notes" })

    let usageSync = UsageSyncModel(
      synchronizer: CatalogUsageSynchronizer(database: database),
      chooseSource: { doc })
    await usageSync.loadProjects()

    #expect(ProjectUsageTrackingSection.note == "Untracked images never count as unused.")
    #expect(ProjectUsageTrackingSection.usageDocumentTitle == "Usage document")
    #expect(ProjectUsageTrackingSection.usageDocumentNote == "Import usage recorded outside Pinax.")

    let blogEditor = ProjectEditorView(
      row: blog, backendSlugs: ["r2"], model: settings, usageSync: usageSync)
    let blogUsageSection = try #require(
      collectViews(blogEditor.body, as: ProjectUsageTrackingSection.self).first)
    let blogRowsBefore = collectViews(blogUsageSection.body, as: SettingsRowLabel.self)
    #expect(
      blogRowsBefore.contains {
        $0.title == "Track where images are used"
          && $0.subtitle == "Untracked images never count as unused."
      })
    #expect(
      blogRowsBefore.contains {
        $0.title == "Usage document" && $0.subtitle == "Import usage recorded outside Pinax."
      })

    let docRows = try #require(
      collectViews(blogUsageSection.body, as: ProjectUsageDocumentRows.self).first)
    let chooseButton = try #require(
      buttonAction(in: docRows.body) { String(describing: $0).contains("Choose…") })
    chooseButton()
    await waitUntil { usageSync.documentResult(for: "blog") != nil && !usageSync.isSyncing }

    let blogRowsAfter = collectViews(blogUsageSection.body, as: SettingsRowLabel.self)
    #expect(
      blogRowsAfter.contains {
        $0.title.hasPrefix("Scan ID:") && $0.subtitle == "Found references: 1"
      })

    let notesEditor = ProjectEditorView(
      row: notes, backendSlugs: ["r2"], model: settings, usageSync: usageSync)
    let notesUsageSection = try #require(
      collectViews(notesEditor.body, as: ProjectUsageTrackingSection.self).first)
    let notesRows = collectViews(notesUsageSection.body, as: SettingsRowLabel.self)
    #expect(
      notesRows.contains {
        $0.title == "Usage document" && $0.subtitle == "Import usage recorded outside Pinax."
      })
    #expect(!notesRows.contains { $0.title.hasPrefix("Scan ID:") })
    #expect(!notesRows.contains { $0.subtitle == "Found references: 1" })
  }

  private func waitUntil(_ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(5)
    while !condition(), Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  private func scanCount(_ database: DatabasePool) throws -> Int {
    try database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM scan") ?? 0
    }
  }
}
