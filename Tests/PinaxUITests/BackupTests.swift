import CatalogCore
import Foundation
import GRDB
import PinaxUI
import Testing

@MainActor
@Suite struct BackupTests {
  @Test("Production backup decodes with exact core table counts and leaves the catalog unchanged")
  func decodedCountsAndReadOnlyCatalog() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try seedAsset(database, index: 20, uploadedAt: "2026-08-24T10:00:00Z")
    try seedAsset(database, index: 21, uploadedAt: "2026-08-24T11:00:00Z")
    let before = try catalogTableDump(database)
    let output = directory.appendingPathComponent("catalog-backup.json")
    let writer = CatalogBackupWriter(
      database: database, generatedAt: Date(timeIntervalSince1970: 1_777_000_000))
    let today = Date(timeIntervalSince1970: 1_791_331_200)  // 2026-10-07T00:00Z
    let model = BackupModel(creator: writer, today: { today }) { defaultFilename in
      #expect(defaultFilename == BackupModel.defaultFilename(for: today))
      return output
    }

    await model.create()

    let data = try Data(contentsOf: output)
    #expect(data.last == 0x0A)
    let backup = try JSONDecoder().decode(CatalogBackup.self, from: data)
    let storedCounts = try await database.read { db in
      (
        assets: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset") ?? 0,
        projects: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM project") ?? 0,
        backends: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM backend") ?? 0
      )
    }
    #expect(backup.tables.assets.count == storedCounts.assets)
    #expect(backup.tables.projects.count == storedCounts.projects)
    #expect(backup.tables.backends.count == storedCounts.backends)
    #expect(model.notice?.contains("\(storedCounts.assets) assets") == true)
    #expect(model.notice?.contains("\(storedCounts.projects) projects") == true)
    #expect(model.notice?.contains("\(storedCounts.backends) backends") == true)
    #expect(try catalogTableDump(database) == before)
  }

  @Test("Save Backup…'s default name carries the local date")
  func datedDefaultFilename() {
    // 2026-10-07 23:30 in Berlin is 21:30 UTC; in Tokyo it is already the 8th.
    var components = DateComponents()
    (components.year, components.month, components.day) = (2026, 10, 7)
    (components.hour, components.minute) = (21, 30)
    components.timeZone = TimeZone(identifier: "UTC")
    let date = Calendar(identifier: .gregorian).date(from: components)!
    #expect(
      BackupModel.defaultFilename(for: date, timeZone: TimeZone(identifier: "Europe/Berlin")!)
        == "pinax-backup-2026-10-07.json")
    #expect(
      BackupModel.defaultFilename(for: date, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        == "pinax-backup-2026-10-08.json")
    #expect(
      BackupModel.defaultFilename(for: date, timeZone: TimeZone(identifier: "UTC")!)
        == "pinax-backup-2026-10-07.json")
  }

  @Test("Backup round-trip with and without compress history; imported runs show Originals on another Mac")
  func compressHistoryBackupRoundTrip() async throws {
    let (sourceDB, sourceDir) = try makeUITestDatabase()
    let (targetDB, targetDir) = try makeUITestDatabase()
    let sourceBox = try BatchSandbox()
    let targetBox = try BatchSandbox()
    defer {
      try? FileManager.default.removeItem(at: sourceDir)
      try? FileManager.default.removeItem(at: targetDir)
      sourceBox.remove()
      targetBox.remove()
    }

    try seedAsset(sourceDB, index: 1, uploadedAt: "2026-08-24T10:00:00Z")
    let file = try sourceBox.write(try noisyJPEG(seed: 31), "shot.jpg")
    let run = await sourceBox.compressor.compress([file], source: .batchWindow)

    // 1. Export WITH compress history.
    let withHistoryURL = sourceDir.appendingPathComponent("with-history.json")
    let writer = CatalogBackupWriter(database: sourceDB, backupStore: sourceBox.compressor.store)
    let exportModel = BackupModel(
      creator: writer,
      chooseSave: { _ in BackupSaveChoice(url: withHistoryURL, includeCompressHistory: true) })
    await exportModel.create()

    let decodedWith = try CatalogBackups.decode(try Data(contentsOf: withHistoryURL))
    #expect(decodedWith.compressHistory?.map(\.runID) == [run.runID])

    // 2. Import into empty target catalog and target history store.
    let restorer = CatalogRestorer(
      database: targetDB, credentialExists: { _ in true }, backupStore: targetBox.compressor.store)
    let prepared = try await restorer.prepare(withHistoryURL)
    _ = try await restorer.restore(prepared)

    let historyModel = CompressHistoryModel(compressor: targetBox.compressor, retentionDays: { 7 })
    await historyModel.load()
    let importedRow = try #require(historyModel.runs.first)
    #expect(importedRow.id == run.runID)
    #expect(importedRow.originalsOnAnotherMac)
    #expect(historyModel.originalsTitle(importedRow) == "Originals on another Mac")
    #expect(historyModel.runLine(importedRow) == "Originals on another Mac")
    #expect(importedRow.restorable.isEmpty)
    // Delete alert for an imported run offers only Cancel and Delete Record.
    #expect(CompressHistoryModel.deletePrompt(for: importedRow).actions == [.cancel, .deleteRecord])

    // 3. Export WITHOUT compress history.
    let withoutHistoryURL = sourceDir.appendingPathComponent("without-history.json")
    let exportWithout = BackupModel(
      creator: writer,
      chooseSave: { _ in BackupSaveChoice(url: withoutHistoryURL, includeCompressHistory: false) })
    await exportWithout.create()

    let decodedWithout = try CatalogBackups.decode(try Data(contentsOf: withoutHistoryURL))
    #expect(decodedWithout.compressHistory == nil)
  }

  @Test("Save panel accessory defaults Include compress history on and remembers the choice")
  func savePanelAccessoryRemembersChoice() throws {
    let suite = "pinax.tests.backup.accessory.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(BackupSavePanel.includeCompressHistory(defaults: defaults) == true)
    let (_, defaultCheckbox) = BackupSavePanel.makeAccessoryView(
      includeCompressHistory: BackupSavePanel.includeCompressHistory(defaults: defaults))
    #expect(defaultCheckbox.title == "Include compress history")
    #expect(defaultCheckbox.state == .on)

    BackupSavePanel.setIncludeCompressHistory(false, defaults: defaults)
    #expect(BackupSavePanel.includeCompressHistory(defaults: defaults) == false)
    let (_, offCheckbox) = BackupSavePanel.makeAccessoryView(
      includeCompressHistory: BackupSavePanel.includeCompressHistory(defaults: defaults))
    #expect(offCheckbox.state == .off)
  }

  private func catalogTableDump(_ database: DatabasePool) throws -> String {
    try database.read { db in
      let tables = [
        "backend", "backend_prefix_history", "project", "asset", "asset_project",
        "tag", "asset_tag", "scan", "usage",
      ]
      return try tables.map { table in
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY rowid")
          .map(\.description)
        return "\(table):\n" + rows.joined(separator: "\n")
      }.joined(separator: "\n")
    }
  }
}
