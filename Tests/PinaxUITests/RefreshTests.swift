import CatalogCore
import Foundation
import GRDB
import Testing

@testable import PinaxUI

@MainActor
@Suite struct RefreshTests {
  private func makeModel(_ database: DatabasePool, _ directory: URL) -> GalleryModel {
    GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbs"),
        fetcher: { _ in throw URLError(.unsupportedURL) }))
  }

  @Test("A manual refresh reads without an outside change and keeps the selection")
  func readsWithoutOutsideChange() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    for index in 0..<3 {
      try seedAsset(database, index: index, uploadedAt: "2026-08-0\(index + 1)T00:00:00Z")
    }
    let model = makeModel(database, directory)
    await model.loadInitialData()
    let oldest = try #require(model.rows.last)
    model.selectedIDs = [oldest.id]
    #expect(model.lastRefreshed == nil)

    // The app's own connection, which the watcher does not report.
    try await database.write { try $0.execute(sql: "UPDATE asset SET favorite = 1") }
    let clock = ContinuousClock()
    let started = clock.now
    await model.refresh()

    #expect(clock.now - started >= GalleryModel.minimumRefreshShown)
    #expect(model.rows.last?.isFavorite == true)
    #expect(model.selectedIDs == [oldest.id])
    #expect(!model.isRefreshing)
    #expect(model.lastRefreshed != nil)
  }

  @Test("A second refresh while one runs does nothing")
  func ignoresSecondRefresh() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(database, directory)
    await model.loadInitialData()
    var reads = 0
    model.onRefresh = { reads += 1 }

    async let first: Void = model.refresh()
    async let second: Void = model.refresh()
    _ = await (first, second)
    #expect(reads == 1)

    await model.refresh()
    #expect(reads == 2)
  }

  @Test("A refresh syncs before it reads, and reads when that failed too")
  func syncsFirst() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(database, directory)
    await model.loadInitialData()
    var steps: [String] = []
    var succeeds = false
    model.onSync = {
      steps.append("sync")
      return succeeds
    }
    model.onRefresh = { steps.append("read") }
    await model.refresh()
    #expect(steps == ["sync", "read"])
    #expect(model.syncFailedAt != nil && model.lastRefreshed != nil)
    succeeds = true
    await model.refresh()
    #expect(model.syncFailedAt == nil)
  }

  @Test("View ▸ Refresh is enabled once a library is open, and reads it")
  func menuItem() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let defaults = try #require(UserDefaults(suiteName: "pinaxui-refresh-\(UUID().uuidString)"))
    let app = PinaxAppModel(dockIcon: inertDockIcon, defaults: defaults, databaseOpener: { database })
    #expect(!PinaxCommands(app: app).refreshItem.isEnabled)
    await app.start()

    // `start` returns before the gallery's first read does.
    await app.gallery?.loadInitialData()
    let item = PinaxCommands(app: app).refreshItem
    #expect(item.isEnabled)
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z")
    await item.refresh()
    #expect(app.gallery?.rows.count == 1)
    #expect(app.recentUploads.count == 1)
  }

  @Test("The tooltip names the key, and the time once there is one")
  func tooltip() {
    #expect(RefreshToolbarButton.help(lastRefreshed: nil) == "Refresh (⌘R)")
    #expect(
      RefreshToolbarButton.help(lastRefreshed: Date()).hasPrefix("Refresh (⌘R)\nLast refreshed "))
    #expect(
      RefreshToolbarButton.help(lastRefreshed: Date(), syncFailedAt: Date())
        .hasPrefix("Refresh (⌘R)\nCouldn’t sync "))
  }
}
