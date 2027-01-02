import CatalogCore
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import PinaxUI

/// A fresh temporary folder for the images, the backups and the Trash.
struct BatchSandbox {
  let root: URL
  let images: URL
  let originals: URL
  let trash: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-batch-\(UUID().uuidString)", isDirectory: true)
    images = root.appendingPathComponent("images", isDirectory: true)
    originals = root.appendingPathComponent("Originals", isDirectory: true)
    trash = root.appendingPathComponent("Trash", isDirectory: true)
    for folder in [images, originals, trash] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  var compressor: LocalCompressor {
    let trash = self.trash
    return LocalCompressor(store: LocalBackupStore(root: originals)) { url in
      try FileManager.default.moveItem(
        at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
    }
  }

  @MainActor func model() -> BatchCompressModel {
    BatchCompressModel(compressor: compressor)
  }

  func write(_ data: Data, _ name: String, in folder: URL? = nil) throws -> URL {
    let url = (folder ?? images).appendingPathComponent(name)
    try data.write(to: url)
    return url
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
}

/// A noisy photo saved at full quality: it always shrinks at 30.
func noisyJPEG(width: Int = 640, height: Int = 480, seed: UInt32 = 1) throws -> Data {
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  let pixels = try #require(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
  var state = seed &* 2_654_435_761 &+ 1
  for y in 0..<height {
    for x in 0..<width {
      state = state &* 1_664_525 &+ 1_013_904_223
      let noise = Int(state >> 26)
      let offset = (y * context.bytesPerRow) + x * 4
      pixels[offset] = UInt8(clamping: x * 255 / width + noise)
      pixels[offset + 1] = UInt8(clamping: y * 255 / height + noise)
      pixels[offset + 2] = UInt8(clamping: 128 + noise)
      pixels[offset + 3] = 255
    }
  }
  let image = try #require(context.makeImage())
  let data = NSMutableData()
  let destination = try #require(
    CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
  CGImageDestinationAddImage(
    destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
  #expect(CGImageDestinationFinalize(destination))
  return data as Data
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async {
  for _ in 0..<2000 where !condition() {
    try? await Task.sleep(for: .milliseconds(10))
  }
}

@Suite("Batch compress window")
@MainActor
struct BatchCompressModelTests {
  @Test("Adding lists files once, searches folders, leaves other files out")
  func addCollects() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let jpeg = try noisyJPEG(width: 64, height: 48)
    let a = try box.write(jpeg, "b.jpg")
    let folder = box.images.appendingPathComponent("folder/inner", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = try box.write(jpeg, "a.jpg", in: folder)
    _ = try box.write(Data("x".utf8), "notes.txt", in: folder)
    let text = try box.write(Data("x".utf8), "readme.txt")

    let model = box.model()
    await model.add([a, box.images.appendingPathComponent("folder"), text])
    await model.add([a])
    #expect(model.rows.map(\.name) == ["a.jpg", "b.jpg"])
    #expect(model.rows.first?.pixelSize == LocalPixelSize(width: 64, height: 48))
    #expect(model.rows.first?.sourceType == "JPEG")
  }

  @Test("Selecting: a click, ⌘ toggles, ⇧ takes the range; ⌫ removes")
  func selectAndRemove() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let jpeg = try noisyJPEG(width: 32, height: 32)
    let urls = try (1...5).map { try box.write(jpeg, "\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    let ids = model.rows.map(\.id)
    model.select(ids[1])
    model.select(ids[3], shift: true)
    #expect(model.selection == Set(ids[1...3]))
    model.select(ids[2], command: true)
    #expect(model.selection == [ids[1], ids[3]])
    model.removeSelected()
    #expect(model.rows.map(\.name) == ["1.jpg", "3.jpg", "5.jpg"])
    #expect(model.selection.isEmpty)
  }

  @Test("Sorting by size, then the other way")
  func sorting() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let small = try box.write(try noisyJPEG(width: 16, height: 16), "z.jpg")
    let large = try box.write(try noisyJPEG(width: 128, height: 128), "a.jpg")
    let model = box.model()
    await model.add([small, large])
    model.sort(by: .size)
    #expect(model.rows.map(\.name) == ["z.jpg", "a.jpg"])
    model.sort(by: .size)
    #expect(model.rows.map(\.name) == ["a.jpg", "z.jpg"])
  }

  @Test("The form maps to the engine's settings and back")
  func parametersRoundTrip() {
    let defaults = BatchCompressParameters()
    #expect(defaults.convertTo == .keepFormat)
    #expect(defaults.adaptive)
    #expect(!defaults.keepsMetadata)
    #expect(defaults.settings == LocalCompressSettings.default)
    var changed = defaults
    changed.convertTo = .jpeg
    changed.downscale = 0.5
    changed.sameFormat = .besideOriginal
    #expect(changed.settings.output == .jpeg)
    #expect(changed.settings.downscale == 0.5)
    #expect(changed.settings.placement.sameFormat == .suffix("-min"))
    #expect(BatchCompressParameters(changed.settings) == changed)
    var webp = defaults
    webp.convertTo = .webp
    #expect(webp.settings.output == .webp)
    #expect(BatchCompressParameters(webp.settings) == webp)
    #expect(BatchCompressParameters.ConvertTo.webp.title == "WebP")
    var noAdaptive = defaults
    noAdaptive.adaptive = false
    #expect(!noAdaptive.settings.options.convertsToJPEG.contains(.png))
    #expect(noAdaptive.settings.options.convertsToJPEG.contains(.heic))
  }

  @Test("A run compresses every row in place, then restores them byte for byte")
  func runAndRestore() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let originals = try (1...3).map { try noisyJPEG(seed: UInt32($0)) }
    let urls = try originals.enumerated().map { try box.write($1, "photo-\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    model.start()
    #expect(model.phase == .running)
    await waitUntil { model.phase == .finished }
    #expect(model.rows.allSatisfy { $0.status == .compressed })
    #expect(model.totals.compressed == 3)
    #expect((model.totals.percent ?? 0) < 0)
    #expect(model.runIDs.count == 1)
    #expect(!model.backupFolders.isEmpty)

    await model.restoreOriginals()
    #expect(model.restoreReport == nil)
    #expect(model.rows.allSatisfy { $0.status == .restored })
    for (url, data) in zip(urls, originals) {
      #expect(try Data(contentsOf: url) == data)
    }
  }

  @Test("The context menu acts on the selection, or on the clicked row alone; Restore Original restores just those")
  func menuTargets() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let urls = try (1...3).map { try box.write(try noisyJPEG(seed: UInt32($0)), "menu-\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    let ids = model.rows.map(\.id)
    #expect(model.subtitle.hasPrefix("3 images · "))
    model.select(ids[0])
    model.select(ids[1], command: true)
    #expect(model.menuTargets(ids[1]) == [ids[0], ids[1]])
    #expect(model.menuTargets(ids[2]) == [ids[2]])
    #expect(!model.canRestore([ids[0]]), "nothing to restore before the run")
    model.start()
    await waitUntil { model.phase == .finished }
    #expect(model.canRestore([ids[2]]))
    await model.restoreOriginals(of: [ids[2]])
    #expect(model.rows.first { $0.id == ids[2] }?.status == .restored)
    #expect(model.rows.filter { $0.status == .compressed }.count == 2)
  }

  @Test("Grid cells share the width; badges shorten below 88 pt")
  func gridLayoutAndBadges() {
    let wide = BatchCompressMetrics.gridColumns(width: 600, cell: 104)
    #expect(wide.count == 5)
    #expect(abs(wide.width * 5 + 8 * 4 - 600) < 0.001)
    #expect(BatchCompressMetrics.gridColumns(width: 50, cell: 72).count == 1)
    #expect(BatchCompressMetrics.clampedCell(10) == 72 && BatchCompressMetrics.clampedCell(500) == 160)

    var row = BatchCompressRow(
      source: URL(fileURLWithPath: "/tmp/a.png"), sourceBytes: 1_400_000, pixelSize: nil)
    #expect(BatchGridCell.badge(row, compact: false).hasSuffix(" · PNG"))
    #expect(!BatchGridCell.badge(row, compact: true).contains("·"))
    row.status = .compressed
    row.outputBytes = 252_000
    #expect(BatchGridCell.badge(row, compact: true) == "−82%")
    #expect(BatchGridCell.badge(row, compact: false).hasSuffix(" · −82%"))
    row.status = .skipped("Already compressed")
    #expect(BatchGridCell.badge(row, compact: true) == "Already compressed")
    #expect(BatchCompressRowView.reason(row.status) == "Already compressed")
    #expect(BatchCompressRowView.reason(.compressed) == nil)
  }

  @Test("Restoring a copy that changed afterwards is refused and reported")
  func restoreRefusal() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let urls = try (1...2).map { try box.write(try noisyJPEG(seed: UInt32($0)), "p\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    model.start()
    await waitUntil { model.phase == .finished }
    try Data("edited".utf8).write(to: urls[0])

    await model.restoreOriginals()
    let report = try #require(model.restoreReport)
    #expect(report.restored == 1)
    #expect(report.total == 2)
    #expect(report.refused.map(\.name) == ["p1.jpg"])
    #expect(report.title == "Restored 1 of 2 Originals")
    #expect(report.sentence == "This one changed after compressing and was left as it is.")
    #expect(try Data(contentsOf: urls[0]) == Data("edited".utf8))
  }

  @Test("Adjusting: nothing to apply until a setting changes, then the selection is redone")
  func adjustAndApply() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let urls = try (1...3).map { try box.write(try noisyJPEG(seed: UInt32($0)), "q\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    model.start()
    await waitUntil { model.phase == .finished }
    model.isAdjusting = true
    #expect(model.changeSummary == "No changes to apply")
    #expect(!model.canApplyToAll)

    let before = model.rows.map(\.outputBytes)
    model.parameters.quality = CompressionQuality(64)
    model.select(model.rows[0].id)
    #expect(model.changeSummary == "Compression 30 → 64 · 1 selected")
    #expect(model.canApplyToSelection)
    model.apply(toSelection: true)
    #expect(model.isRedoing)
    await waitUntil { !model.isRedoing }
    #expect(model.rows[0].status == .compressed)
    #expect((model.rows[0].outputBytes ?? .max) < (before[0] ?? 0))
    #expect(model.rows[1].outputBytes == before[1])
    #expect(model.rows[0].parameters?.quality == CompressionQuality(64))

    // The rest still differ, so Apply to All has work; afterwards nothing does.
    #expect(model.canApplyToAll)
    model.apply(toSelection: false)
    await waitUntil { !model.isRedoing }
    #expect(!model.canApplyToAll)
    #expect(model.rows.allSatisfy { $0.status == .compressed })
  }

  @Test("Cancel keeps finished files and leaves the rest not started")
  func cancelRun() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let jpeg = try noisyJPEG()
    let urls = try (1...12).map { try box.write(jpeg, "c\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    model.start()
    model.cancel()
    await waitUntil { model.phase == .finished }
    let notStarted = model.rows.filter { $0.status == .notStarted }.count
    let compressed = model.rows.filter { $0.status == .compressed }.count
    #expect(notStarted > 0)
    #expect(notStarted + compressed == 12)
    for row in model.rows where row.status == .notStarted {
      #expect(try Data(contentsOf: row.source) == jpeg)
    }
  }

  @Test("The bar follows the run and the form, also after Apply to Selection")
  func barStates() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let urls = try (1...2).map { try box.write(try noisyJPEG(seed: UInt32($0)), "s\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    #expect(model.barState == .preparing)
    model.start()
    #expect(model.barState == .running)
    await waitUntil { model.phase == .finished }
    #expect(model.barState == .finished)

    let applied = model.parameters
    model.parameters.quality = CompressionQuality(64)
    #expect(model.barState == .changed)
    model.parameters = applied
    #expect(model.barState == .finished)

    model.parameters.quality = CompressionQuality(64)
    model.select(model.rows[0].id)
    model.apply(toSelection: true)
    #expect(model.barState == .running)
    await waitUntil { !model.isRedoing }
    #expect(model.barState == .finished, "the form is what was applied last")
    #expect(model.canApplyToAll, "the other row still has the old settings")
    model.apply(toSelection: false)
    await waitUntil { !model.isRedoing }
    #expect(!model.canApplyToAll)
    #expect(model.barState == .finished)
  }

  @Test("Compress Remaining runs only the rows not started")
  func compressRemaining() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let jpeg = try noisyJPEG()
    let urls = try (1...12).map { try box.write(jpeg, "r\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    model.start()
    model.cancel()
    await waitUntil { model.phase == .finished }
    let done = model.rows.filter { $0.status == .compressed }
    let left = model.rows.filter { $0.status == .notStarted }.count
    #expect(left > 0)
    #expect(model.totals.notStarted == left)
    #expect(model.barState == .notStarted)

    model.parameters.quality = CompressionQuality(64)
    #expect(model.barState == .changed, "changed settings win over rows not started")
    model.compressRemaining()
    #expect(model.phase == .running)
    #expect(model.progress.total == left)
    await waitUntil { model.phase == .finished }
    #expect(model.totals.notStarted == 0)
    #expect(model.totals.compressed == 12)
    #expect(model.applied == model.parameters)
    #expect(model.barState == .finished)
    for row in done {
      #expect(model.rows.first { $0.id == row.id } == row)
    }
  }

  @Test("close() clears cached thumbnails while keeping rows and runIDs intact for restore")
  func closeClearsThumbnailsKeepsRestoreState() async throws {
    let box = try BatchSandbox()
    defer { box.remove() }
    let originals = try (1...2).map { try noisyJPEG(seed: UInt32($0)) }
    let urls = try originals.enumerated().map { try box.write($1, "thumb-\($0).jpg") }
    let model = box.model()
    await model.add(urls)
    model.start()
    await waitUntil { model.phase == .finished }

    for url in urls {
      _ = await model.thumbnails.load(url, size: .row)
      _ = await model.thumbnails.load(url, size: .cell)
      #expect(model.thumbnails.cached(url, size: .row) != nil)
      #expect(model.thumbnails.cached(url, size: .cell) != nil)
    }

    let expectedRows = model.rows.count
    let expectedRuns = model.runIDs
    #expect(expectedRows == 2)
    #expect(!expectedRuns.isEmpty)

    model.close()

    for url in urls {
      #expect(model.thumbnails.cached(url, size: .row) == nil)
      #expect(model.thumbnails.cached(url, size: .cell) == nil)
    }
    #expect(model.rows.count == expectedRows)
    #expect(model.runIDs == expectedRuns)

    await model.restoreOriginals()
    #expect(model.rows.allSatisfy { $0.status == .restored })
    for (url, data) in zip(urls, originals) {
      #expect(try Data(contentsOf: url) == data)
    }
  }
}
