import CatalogCore
import Foundation
import GRDB
import Testing

@testable import PinaxUI

@MainActor
@Suite struct CatalogChangeTests {
  @Test("Only a commit from another connection is reported, once")
  func reportsOutsideCommits() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z")
    let watcher = try CatalogChangeWatcher(database: database)
    #expect(await !watcher.consumeChange())
    try await database.write { try $0.execute(sql: "UPDATE asset SET favorite = 1") }
    #expect(await !watcher.consumeChange())

    let other = try DatabaseQueue(path: database.path)
    try await other.write { try $0.execute(sql: "UPDATE asset SET favorite = 0") }
    #expect(await watcher.consumeChange())
    #expect(await !watcher.consumeChange())
  }

  @Test("The refresh keeps the loaded pages and the selection")
  func refreshesInPlace() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    for index in 0..<130 {
      try seedAsset(
        database, index: index,
        uploadedAt: String(format: "2026-08-01T00:%02d:%02dZ", index / 60, index % 60))
    }
    let model = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbs"),
        fetcher: { _ in throw URLError(.unsupportedURL) }))
    await model.loadInitialData()
    await model.loadNextPage()
    #expect(model.rows.count == 130)
    let oldest = try #require(model.rows.last)
    model.selectedIDs = [oldest.id]

    let other = try DatabaseQueue(path: database.path)
    try await other.write {
      try $0.execute(sql: "UPDATE asset SET favorite = 1 WHERE id = ?", arguments: [oldest.id])
    }
    try seedAsset(database, index: 200, uploadedAt: "2026-08-02T00:00:00Z")
    await model.refreshAfterOutsideChange()

    #expect(model.rows.count == 131)
    #expect(model.totalCount == 131)
    #expect(model.selectedIDs == [oldest.id])
    #expect(model.rows.last?.isFavorite == true)
    #expect(!model.isLoadingPage)
  }
}
