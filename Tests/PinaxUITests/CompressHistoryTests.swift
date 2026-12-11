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

  @Test("A run saved beside its originals reads Beside originals, and Restore moves the copies to the Trash")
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
    #expect(model.originalsTitle(row) == "Beside originals")
    #expect(model.runLine(row) == "Copies saved beside the originals")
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

  @Test("Delete Originals keeps the run as deleted, with Restore All greyed")
  func deleteOriginals() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    _ = try await compress(box, ["a.jpg"], seed: 9)
    let model = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    await model.deleteOriginals(try #require(model.runs.first))
    let row = try #require(model.runs.first)
    #expect(row.originalsDeleted && row.restorable.isEmpty)
    #expect(model.originalsTitle(row).hasPrefix("Deleted "))
    #expect(model.runLine(row).hasPrefix("Originals deleted on "))
    #expect(model.originalsAreQuiet(row))
    #expect(CompressHistoryModel.deleteTitle(images: 82) == "Delete Originals of 82 Images?")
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
  }
}
