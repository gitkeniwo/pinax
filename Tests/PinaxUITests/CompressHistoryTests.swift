import CatalogCore
import Foundation
import Testing

@testable import PinaxUI

@Suite("Compress history")
@MainActor
struct CompressHistoryTests {
  private func compress(
    _ box: BatchSandbox, _ names: [String], seed: UInt32 = 1,
    source: LocalCompressSource = .batchWindow, settings: LocalCompressSettings = .default
  ) async throws -> LocalCompressRun {
    let urls = try names.enumerated().map {
      try box.write(try noisyJPEG(seed: seed + UInt32($0.offset)), $0.element)
    }
    return await box.compressor.compress(urls, settings: settings, source: source)
  }

  @Test("Lists each run with its source, images, sizes and days left; the subtitle sums the originals")
  func listsRuns() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let run = try await compress(box, ["a.jpg", "b.jpg"])
    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    let row = try #require(model.runs.first)
    #expect(row.id == run.runID && row.images.count == 2)
    #expect(CompressHistoryModel.sourceTitle(row) == "Batch window")
    #expect(model.whenTitle(row).hasPrefix("Today "))
    #expect(model.originalsTitle(row) == "7 days left")
    #expect(model.originalsTitle(row, short: true) == "7 d left")
    #expect(!model.originalsAreQuiet(row))
    #expect(model.runLine(row).hasPrefix("2 replaced in place · originals kept until "))
    #expect(model.subtitle.hasPrefix("1 run · ") && model.subtitle.hasSuffix(" of originals"))
    #expect(!model.hasOpenRun)
  }

  @Test("A run saved beside its originals reads Next to originals, and Restore moves the copies to the Trash")
  func besideRun() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    var settings = LocalCompressSettings.default
    settings.placement = .besideOriginals
    let run = try await compress(box, ["beside.jpg"], seed: 4, settings: settings)
    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    let row = try #require(model.runs.first)
    #expect(row.isBesideOnly)
    #expect(model.originalsTitle(row) == "Next to originals")
    #expect(model.runLine(row) == "Copies saved next to the originals")
    let copy = try #require(run.results.first?.output)
    #expect(FileManager.default.fileExists(atPath: copy.path))
    await model.restoreAll(row)
    #expect(!FileManager.default.fileExists(atPath: copy.path))
    let after = try #require(model.runs.first)
    #expect(after.restorable.isEmpty)
    #expect(CompressHistoryModel.savedTitle(try #require(after.images.first))?.hasPrefix("Restored ") == true)
  }

  @Test("Restore Original puts one image back; the run stays listed")
  func restoreOne() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let run = try await compress(box, ["a.jpg", "b.jpg"], seed: 7)
    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    let row = try #require(model.runs.first)
    model.open(row.id)
    #expect(model.hasOpenRun)
    let image = try #require(row.images.first)
    model.selectImage(image.id)
    await model.restore(model.menuTargets(image.id))
    #expect(model.restoreReport == nil)
    let after = try #require(model.runs.first)
    #expect(after.restorable.count == 1)
    #expect(after.id == run.runID)
    #expect(model.openRunID == run.runID)
  }

  @Test("Delete alert offers 4 options with originals and 2 without; each action works")
  func deleteAlertOptionsAndActions() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let replacedRun = try await compress(box, ["a.jpg", "b.jpg"], seed: 9)
    var besideSettings = LocalCompressSettings.default
    besideSettings.placement = .besideOriginals
    let besideRun = try await compress(box, ["c.jpg"], seed: 10, settings: besideSettings)

    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    let replacedRow = try #require(model.runs.first { $0.id == replacedRun.runID })
    let besideRow = try #require(model.runs.first { $0.id == besideRun.runID })

    // Run with originals: Cancel (default), Delete Record, Move Originals to Trash, Delete Record and Originals.
    let withOriginals = CompressHistoryModel.deletePrompt(for: replacedRow)
    #expect(withOriginals.hasOriginals)
    #expect(withOriginals.title == "Delete Run (2 Images)?")
    #expect(withOriginals.message == "Originals stay until they expire.")
    #expect(
      withOriginals.actions == [
        .cancel, .deleteRecord, .moveOriginalsToTrash, .deleteRecordAndOriginals,
      ])
    #expect(CompressHistoryDeleteAction.deleteRecordAndOriginals.isDestructive)

    // Run without originals (beside-only): Cancel and Delete Record only.
    let withoutOriginals = CompressHistoryModel.deletePrompt(for: besideRow)
    #expect(!withoutOriginals.hasOriginals)
    #expect(withoutOriginals.title == "Delete Run (1 Image)?")
    #expect(withoutOriginals.actions == [.cancel, .deleteRecord])

    // Clear History… prompt names run and image counts.
    let clearPrompt = CompressHistoryModel.clearHistoryPrompt(for: model.runs)
    #expect(clearPrompt.hasOriginals)
    #expect(clearPrompt.title == "Clear 2 Runs (3 Images)?")

    // Move Originals to Trash on one image moves its backup to Trash and removes it from the run.
    let imageA = try #require(replacedRow.images.first)
    let backupA = try #require(imageA.backup)
    let imagePrompt = CompressHistoryModel.deletePrompt(for: [imageA])
    #expect(imagePrompt.hasOriginals && imagePrompt.title == "Delete 1 Image?")
    await model.delete([imageA], action: .moveOriginalsToTrash)
    #expect(!FileManager.default.fileExists(atPath: backupA.path))
    let updatedRow = try #require(model.runs.first { $0.id == replacedRun.runID })
    #expect(updatedRow.images.count == 1)

    // Delete Record on the remaining run hides it from history while keeping its backup file.
    let remainingBackup = try #require(updatedRow.images.first?.backup)
    await model.delete(updatedRow, action: .deleteRecord)
    #expect(!model.runs.contains { $0.id == replacedRun.runID })
    #expect(FileManager.default.fileExists(atPath: remainingBackup.path))

    // Delete Record on beside-only run removes it completely.
    await model.delete(besideRow, action: .deleteRecord)
    #expect(model.runs.isEmpty)
  }

  @Test("After a restore, the row offers Delete Backup and removes only that backup")
  func deleteBackupAfterRestore() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    _ = try await compress(box, ["a.jpg", "b.jpg"], seed: 14)
    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    let row = try #require(model.runs.first)
    let first = try #require(row.images.first)
    #expect(first.canRestore && !first.canDeleteBackup)

    await model.restore([first])
    let afterRestore = try #require(model.runs.first)
    let restoredImage = try #require(afterRestore.images.first)
    let secondImage = afterRestore.images[1]
    #expect(!restoredImage.canRestore && restoredImage.canDeleteBackup)
    #expect(secondImage.canRestore && !secondImage.canDeleteBackup)

    let backupA = try #require(restoredImage.backup)
    let backupB = try #require(secondImage.backup)
    #expect(FileManager.default.fileExists(atPath: backupA.path))
    #expect(FileManager.default.fileExists(atPath: backupB.path))

    await model.deleteBackups([restoredImage])
    #expect(!FileManager.default.fileExists(atPath: backupA.path))
    #expect(FileManager.default.fileExists(atPath: backupB.path))
    let afterDelete = try #require(model.runs.first)
    #expect(afterDelete.images.first?.canDeleteBackup == false)
    #expect(afterDelete.images[1].canRestore == true)
  }

  @Test("Trash Compressed Copies wording and mixed run separation")
  func trashCompressedCopiesAndMixedRun() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    #expect(CompressHistoryModel.trashCompressedCopiesTitle == "Trash Compressed Copies")
    #expect(
      CompressHistoryModel.trashCompressedCopiesHelp
        == "Moves the compressed copies to the Trash. The originals were not changed.")

    // Same-format replace + changed-format beside produces a mixed run when given a JPEG and a PNG.
    let jpg = try box.write(try noisyJPEG(seed: 15), "photo.jpg")
    var settings = LocalCompressSettings.default
    settings.placement = .besideOriginals
    let run1 = await box.compressor.compress([jpg], settings: settings, source: .dropZone)
    let jpg2 = try box.write(try noisyJPEG(seed: 16), "inplace.jpg")
    let run2 = await box.compressor.compress([jpg2], settings: .default, source: .dropZone)
    #expect(!run1.results.isEmpty && !run2.results.isEmpty)

    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    let mixed = try #require(model.runs.first)
    #expect(mixed.replacedCount == 1 && mixed.besideCount == 1 && !mixed.isBesideOnly)
    #expect(mixed.restorableReplaced.count == 1 && mixed.restorableBeside.count == 1)

    await model.trashCompressedCopies(mixed)
    let afterTrash = try #require(model.runs.first)
    #expect(afterTrash.restorableBeside.isEmpty && afterTrash.restorableReplaced.count == 1)
  }

  @Test("The drop zone's runs make one row a day; a way in opens the row holding its run")
  func dropZoneDayAndReveal() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let first = try await compress(box, ["a.jpg"], seed: 11, source: .dropZone)
    _ = try await compress(box, ["b.jpg"], seed: 12, source: .dropZone)
    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    model.reveal(backupRuns: [first.runID])
    await model.load()
    #expect(model.runs.count == 1)
    let day = try #require(model.runs.first)
    #expect(day.isDay && model.whenTitle(day) == "Today")
    #expect(model.openRunID == day.id && model.selectedRunID == day.id)
    #expect(CompressHistoryModel.sourceTitle(day) == "Drop zone")
  }

  @Test("A manifest without a source takes the activity record's guess")
  func guessesSource() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let url = try box.write(try noisyJPEG(seed: 13), "old.jpg")
    let run = await box.compressor.compress([url])
    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    #expect(CompressHistoryModel.sourceTitle(try #require(model.runs.first)) == "—")
    let id = run.runID
    model.guessSources = { [id: .dropZone] }
    await model.load()
    #expect(model.runs.first?.isDay == true)
  }

  @Test("Settings ▸ Compress starts every batch: Keep format still turns HEIC and the like into JPEG")
  func preferencesMakeSettings() throws {
    let suite = "pinax.tests.compress.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = LocalCompressPreferences(defaults: defaults)
    #expect(preferences.convertTo == .keepFormat && preferences.adaptive)
    #expect(preferences.settings.output == .automatic)
    #expect(preferences.settings.options.convertsToJPEG == ConvertibleFormat.defaults)
    preferences.adaptive = false
    preferences.keepsLarger = true
    preferences.downscale = 0.5
    preferences.longestEdge = 0
    #expect(preferences.longestEdge == nil)
    let settings = preferences.settings
    #expect(settings.options.convertsToJPEG == LocalCompressPreferences.keepFormatConversions)
    #expect(settings.keepsLarger && settings.downscale == 0.5)
    let batch = BatchCompressParameters(settings)
    #expect(batch.convertTo == .keepFormat && !batch.adaptive && batch.keepsLarger)
    let reread = LocalCompressPreferences(defaults: defaults)
    #expect(!reread.adaptive && reread.keepsLarger && reread.downscale == 0.5)
    #expect(reread.historyRetention == .ninetyDays)
    reread.historyRetention = .oneYear
    #expect(LocalCompressPreferences(defaults: defaults).historyRetention == .oneYear)
  }
}
