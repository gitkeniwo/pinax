import CatalogCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import PinaxUI

@Suite("Compress backups sheet")
@MainActor
struct CompressBackupsTests {
  private func compressedRun(_ box: BatchSandbox, names: [String]) async throws -> LocalCompressRun {
    let urls = try names.enumerated().map {
      try box.write(try noisyJPEG(seed: UInt32($0.offset + 1)), $0.element)
    }
    return await box.compressor.compress(urls)
  }

  @Test("Lists each run with its images, size and how it saved, newest first")
  func listsRuns() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let run = try await compressedRun(box, names: ["a.jpg", "b.jpg"])
    let model = CompressBackupsModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    let row = try #require(model.runs.first)
    #expect(model.runs.count == 1)
    #expect(row.id == run.runID)
    #expect(row.files == 2)
    #expect(row.mode == "Replaced in place")
    #expect(row.bytes > 0)
    #expect(model.totalBytes == row.bytes)
    #expect(model.title(row).hasPrefix("Today, "))
    #expect(model.daysLeft(row) == 7)
  }

  @Test("A run that only saved beside the originals keeps none and is not listed; expiry still clears it")
  func besideRunNotListed() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let url = try box.write(try noisyJPEG(seed: 4), "beside.jpg")
    var settings = LocalCompressSettings.default
    settings.placement = LocalPlacement(sameFormat: .suffix("-min"), changedFormat: .nextTo)
    let run = await box.compressor.compress([url], settings: settings)
    #expect(box.compressor.store.runs().map(\.runID) == [run.runID])
    let model = CompressBackupsModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    #expect(model.runs.isEmpty)
    #expect(CompressBackupsModel.listed(box.compressor.store.runs()).isEmpty)
    let pruned = box.compressor.store.prune(olderThan: 0, now: Date().addingTimeInterval(60))
    #expect(pruned == [run.runID])
    #expect(!FileManager.default.fileExists(atPath: box.compressor.store.folder(of: run.runID).path))
  }

  @Test("A run in place and beside counts only its originals; Show in Finder points at their copies")
  func mixedRunCountsInPlace() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let jpeg = try box.write(try noisyJPEG(seed: 5), "in-place.jpg")
    let png = try box.write(try pngData(try noisyJPEG(seed: 6)), "beside.png")
    let run = await box.compressor.compress([jpeg, png])
    let manifest = try box.compressor.store.manifest(of: run.runID)
    try #require(manifest.entries.filter { $0.outputPath != nil }.count == 2)
    try #require(manifest.entries.filter(\.replacedOriginal).count == 1)
    let model = CompressBackupsModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    let row = try #require(model.runs.first)
    #expect(row.files == 1)
    #expect(row.mode == "In place and beside")
    let stored = try #require(box.compressor.store.runs().first)
    #expect(row.bytes == stored.backupBytes)
    #expect(row.bytes < stored.bytes)
    let copy = try #require(row.backups.first)
    #expect(row.backups.count == 1)
    #expect(copy.deletingLastPathComponent().standardizedFileURL == stored.filesFolder.standardizedFileURL)
    #expect(copy.lastPathComponent.hasSuffix("in-place.jpg"))
  }

  private func pngData(_ jpeg: Data) throws -> Data {
    let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
  }

  @Test("Days left count down; the last day says Expires today")
  func daysLeft() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let model = CompressBackupsModel(
      compressor: LocalCompressor(), retentionDays: { 7 }, now: { now })
    func run(ageDays: Double) -> CompressBackupsModel.Run {
      .init(
        id: "x", createdAt: now.addingTimeInterval(-ageDays * 86_400), files: 1, bytes: 1,
        folder: URL(fileURLWithPath: "/"), restorable: 1, mode: "")
    }
    #expect(model.daysLeft(run(ageDays: 0.1)) == 7)
    #expect(model.daysLeft(run(ageDays: 5.5)) == 2)
    #expect(model.daysLeft(run(ageDays: 6.5)) == nil)
    #expect(model.title(run(ageDays: 1)).hasPrefix("Yesterday, "))
  }

  @Test("Restore puts originals back; a changed copy is reported, not overwritten")
  func restoreRun() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let original = try noisyJPEG(seed: 2)
    _ = try await compressedRun(box, names: ["edited.jpg", "kept.jpg"])
    let kept = box.images.appendingPathComponent("kept.jpg")
    let edited = box.images.appendingPathComponent("edited.jpg")
    try Data("edited".utf8).write(to: edited)
    var changes = 0
    let model = CompressBackupsModel(compressor: box.compressor, retentionDays: { 7 })
    model.onChange = { changes += 1 }
    await model.load()
    model.selection = Set(model.runs.map(\.id))
    await model.restoreSelected()

    #expect(try Data(contentsOf: kept) == original)
    #expect(try Data(contentsOf: edited) == Data("edited".utf8))
    let report = try #require(model.restoreReport)
    #expect(report.title == "Restored 1 of 2 Originals")
    #expect(report.refused.map(\.name) == ["edited.jpg"])
    #expect(changes == 1)
    #expect(model.runs.first?.restorable == 1)
  }

  @Test("Delete removes the run's backups and its row")
  func deleteRun() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let run = try await compressedRun(box, names: ["d.jpg"])
    let model = CompressBackupsModel(compressor: box.compressor, retentionDays: { 7 })
    await model.load()
    model.selection = [run.runID]
    await model.delete([run.runID])
    #expect(model.runs.isEmpty)
    #expect(model.selection.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.compressor.store.folder(of: run.runID).path))
    #expect(CompressBackupsModel.deleteTitle(images: 82) == "Delete Backups of 82 Images?")
  }

  @Test("The zone's batch card follows the window: not started, running, finished")
  func batchCardFollowsWindow() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let urls = try (1...2).map { try box.write(try noisyJPEG(seed: UInt32($0)), "w\($0).jpg") }
    let batch = box.model()
    await batch.add(urls)
    #expect(PinaxAppModel.batchCardState(batch) == .notStarted)
    batch.start()
    if case .running(_, let total) = PinaxAppModel.batchCardState(batch) {
      #expect(total == 2)
    } else {
      Issue.record("expected running")
    }
    for _ in 0..<2000 where batch.phase != .finished {
      try? await Task.sleep(for: .milliseconds(10))
    }
    guard case .finished(let totals) = PinaxAppModel.batchCardState(batch) else {
      Issue.record("expected finished")
      return
    }
    #expect(totals.files == 2)
    #expect(totals.compressed == 2)
    #expect(totals.bytesAfter < totals.bytesBefore)
  }
}
