import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import CatalogCore

/// Everything happens in a fresh temporary folder: the images, the backups
/// and the stand-in for the Trash.
private struct Sandbox {
  let root: URL
  let images: URL
  let originals: URL
  let trash: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-local-compress-\(UUID().uuidString)", isDirectory: true)
    images = root.appendingPathComponent("images", isDirectory: true)
    originals = root.appendingPathComponent("Originals", isDirectory: true)
    trash = root.appendingPathComponent("Trash", isDirectory: true)
    for folder in [images, originals, trash] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  var store: LocalBackupStore { LocalBackupStore(root: originals) }

  var compressor: LocalCompressor {
    let trash = self.trash
    return LocalCompressor(store: store) { url in
      try FileManager.default.moveItem(
        at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
    }
  }

  func write(_ data: Data, _ name: String, in folder: URL? = nil) throws -> URL {
    let url = (folder ?? images).appendingPathComponent(name)
    try data.write(to: url)
    return url
  }

  func names(in folder: URL? = nil) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: (folder ?? images).path)) ?? []).sorted()
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
}

private enum Images {
  /// A large, barely compressed JPEG that always shrinks.
  static func photoJPEG(seed: UInt64 = 1) throws -> Data {
    try CompressionFixtures.jpeg(
      CompressionFixtures.photo(width: 1200, height: 900, seed: seed), quality: 1.0)
  }

  /// An opaque photo saved as PNG: becomes a much smaller JPEG.
  static func photoPNG() throws -> Data {
    try CompressionFixtures.png(CompressionFixtures.photo(width: 900, height: 700, seed: 3))
  }

  /// A screenshot PNG that stays a PNG and shrinks by quantizing.
  static func screenshotPNG() throws -> Data {
    try CompressionFixtures.png(CompressionFixtures.appScreenshot(width: 1200, height: 800))
  }
}

private func sha(_ url: URL) throws -> String { try Hashing.sha256(ofFileAt: url) }

private func dates(_ url: URL) throws -> (Date?, Date?) {
  let values = try url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
  return (values.creationDate, values.contentModificationDate)
}

private func setDates(_ url: URL, created: Date, modified: Date) throws {
  var values = URLResourceValues()
  values.creationDate = created
  values.contentModificationDate = modified
  var url = url
  try url.setResourceValues(values)
}

private let oldCreated = Date(timeIntervalSince1970: 1_600_000_000)
private let oldModified = Date(timeIntervalSince1970: 1_650_000_000)

private struct InjectedCrash: Error {}

@Suite("Local compress")
struct LocalCompressTests {
  // MARK: Writing in place

  @Test("In place: smaller copy over the original, dates, tags and xattrs kept, marker set")
  func inPlaceKeepsAttributes() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoJPEG()
    let file = try box.write(original, "IMG_2817.jpg")
    try setDates(file, created: oldCreated, modified: oldModified)
    LocalFileWriter.setExtendedAttribute("com.example.note", Data("hello".utf8), on: file)
    try (file as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)

    let run = await box.compressor.compress([file])
    let result = try #require(run.results.first)
    #expect(result.outcome == .compressed)
    #expect(result.output == file)
    #expect(result.replacedOriginal)
    #expect(try Data(contentsOf: file).count < original.count)
    #expect(try dates(file) == (oldCreated, oldModified))
    #expect(LocalFileWriter.extendedAttribute("com.example.note", of: file) == Data("hello".utf8))
    let tags = try file.resourceValues(forKeys: [.tagNamesKey]).tagNames
    #expect(tags == ["Red"])
    #expect(LocalFileWriter.extendedAttribute(LocalFileWriter.markerName, of: file)
      == Data(run.runID.utf8))

    // The backup is the original, and the manifest says so.
    let manifest = try box.store.manifest(of: run.runID)
    let entry = try #require(manifest.entries.first)
    #expect(entry.originalSHA256 == Hashing.sha256(of: original))
    #expect(entry.outputSHA256 == (try sha(file)))
    #expect(entry.originalSize == original.count)
    #expect(entry.originalModified == oldModified)
    let backup = URL(fileURLWithPath: try #require(entry.backupPath))
    #expect(try Data(contentsOf: backup) == original)
    #expect(box.names() == ["IMG_2817.jpg"])
  }

  @Test("A file Pinax wrote is skipped as already compressed; redo ignores the marker")
  func markerSkipsUntilRedo() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let file = try box.write(try Images.photoJPEG(), "pier-dawn.jpg")
    let first = await box.compressor.compress([file])
    let ref = try #require(first.results.first?.backup)
    let afterFirst = try Data(contentsOf: file)

    let again = await box.compressor.compress([file])
    #expect(again.results.first?.skip == .alreadyCompressed)
    #expect(try Data(contentsOf: file) == afterFirst)

    var settings = LocalCompressSettings.default
    settings.options.quality = 50
    let redone = await box.compressor.redo(ref, settings: settings)
    #expect(redone.outcome == .compressed)
    #expect(redone.backup == ref)
    #expect(try Data(contentsOf: file).count < afterFirst.count)
    // One backup only, still the original.
    let files = box.names(in: box.store.folder(of: first.runID).appendingPathComponent("files"))
    #expect(files.count == 1)
  }

  // MARK: Safety

  @Test("A crash after the temporary file is written leaves the original whole")
  func crashMidWriteKeepsOriginal() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoJPEG()
    let file = try box.write(original, "hero-sunset.jpg")
    try setDates(file, created: oldCreated, modified: oldModified)

    let hooks = LocalCompressHooks(beforeReplace: { temporary in
      #expect(FileManager.default.fileExists(atPath: temporary.path))
      throw InjectedCrash()
    })
    let run = await LocalCompressHooks.$current.withValue(hooks) {
      await box.compressor.compress([file])
    }
    guard case .failed = run.results.first?.outcome else {
      Issue.record("expected a failure, got \(String(describing: run.results.first))")
      return
    }
    #expect(try Data(contentsOf: file) == original)
    #expect(try dates(file) == (oldCreated, oldModified))
    #expect(!LocalFileWriter.hasMarker(file))
    #expect(box.names() == ["hero-sunset.jpg"])
  }

  @Test("A crash before a converted copy is moved into place leaves the folder as it was")
  func crashMidCreateKeepsFolder() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoPNG()
    let file = try box.write(original, "trail-map.png")
    var settings = LocalCompressSettings.default
    settings.placement.changedFormat = .replace
    let hooks = LocalCompressHooks(beforeReplace: { _ in throw InjectedCrash() })
    let run = await LocalCompressHooks.$current.withValue(hooks) {
      await box.compressor.compress([file], settings: settings)
    }
    #expect(run.results.first?.isCompressed == false)
    #expect(try Data(contentsOf: file) == original)
    #expect(box.names() == ["trail-map.png"])
  }

  @Test("A backup that does not read back the same stops the write")
  func badBackupBlocksWrite() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoJPEG()
    let file = try box.write(original, "IMG_2817.jpg")
    try setDates(file, created: oldCreated, modified: oldModified)

    let hooks = LocalCompressHooks(afterBackup: { backup in
      try? Data("damaged".utf8).write(to: backup)
    })
    let run = await LocalCompressHooks.$current.withValue(hooks) {
      await box.compressor.compress([file])
    }
    let result = try #require(run.results.first)
    guard case .failed(let message) = result.outcome else {
      Issue.record("expected a failure, got \(result.outcome)")
      return
    }
    #expect(message.contains("backup"))
    #expect(try Data(contentsOf: file) == original)
    #expect(try dates(file) == (oldCreated, oldModified))
    #expect(!LocalFileWriter.hasMarker(file))
    #expect(result.backup == nil)
    // No copy of the damaged backup is left either.
    let files = box.store.folder(of: run.runID).appendingPathComponent("files")
    #expect(box.names(in: files).isEmpty)
  }

  @Test("A converted copy that replaces its original waits for the backup too")
  func badBackupBlocksConvertedReplace() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoPNG()
    let file = try box.write(original, "trail-map.png")
    var settings = LocalCompressSettings.default
    settings.placement.changedFormat = .replace
    let hooks = LocalCompressHooks(afterBackup: { try? Data().write(to: $0) })
    let run = await LocalCompressHooks.$current.withValue(hooks) {
      await box.compressor.compress([file], settings: settings)
    }
    #expect(run.results.first?.isCompressed == false)
    #expect(box.names() == ["trail-map.png"])
    #expect(try Data(contentsOf: file) == original)
  }

  // MARK: Restoring

  @Test("Restoring an in-place file gives back the original byte for byte, with its dates")
  func restoreInPlace() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoJPEG()
    let file = try box.write(original, "IMG_2817.jpg")
    try setDates(file, created: oldCreated, modified: oldModified)
    let run = await box.compressor.compress([file])
    let ref = try #require(run.results.first?.backup)
    #expect(try Data(contentsOf: file) != original)

    let restored = box.compressor.restore(ref)
    #expect(restored.outcome == .restored)
    #expect(try Data(contentsOf: file) == original)
    #expect(try dates(file) == (oldCreated, oldModified))
    #expect(!LocalFileWriter.hasMarker(file))
    #expect(box.compressor.restore(ref).outcome == .alreadyRestored)
    #expect(box.names() == ["IMG_2817.jpg"])
  }

  @Test("A copy edited after compressing is not restored over")
  func restoreRefusesChangedOutput() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let file = try box.write(try Images.photoJPEG(), "IMG_2817.jpg")
    let run = await box.compressor.compress([file])
    let ref = try #require(run.results.first?.backup)
    let edited = Data("edited by someone".utf8)
    try edited.write(to: file)

    let restored = box.compressor.restore(ref)
    #expect(restored.outcome == .outputChanged)
    #expect(restored.outcome.isRefusal)
    #expect(try Data(contentsOf: file) == edited)
    #expect(box.names(in: box.trash).isEmpty)
  }

  @Test("A copy beside the original is restored by moving the copy to the Trash")
  func restoreNextTo() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoPNG()
    let file = try box.write(original, "trail-map.png")
    let run = await box.compressor.compress([file])
    let result = try #require(run.results.first)
    #expect(result.outcome == .compressed)
    #expect(result.output?.lastPathComponent == "trail-map.jpg")
    #expect(result.outputFormat == "image/jpeg")
    #expect(result.changedFormat)
    #expect(!result.replacedOriginal)
    #expect(try Data(contentsOf: file) == original)
    // Nothing was overwritten, so nothing was backed up.
    let entry = try #require(try box.store.manifest(of: run.runID).entries.first)
    #expect(entry.backupPath == nil)

    let restored = box.compressor.restore(try #require(result.backup))
    #expect(restored.outcome == .restored)
    #expect(box.names() == ["trail-map.png"])
    #expect(box.names(in: box.trash).count == 1)
  }

  @Test("A converted copy that replaced its original is undone: the copy to the Trash, the original back")
  func restoreConvertedReplace() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoPNG()
    let file = try box.write(original, "trail-map.png")
    try setDates(file, created: oldCreated, modified: oldModified)
    var settings = LocalCompressSettings.default
    settings.placement.changedFormat = .replace
    let run = await box.compressor.compress([file], settings: settings)
    let result = try #require(run.results.first)
    #expect(result.replacedOriginal)
    #expect(box.names() == ["trail-map.jpg"])

    let restored = box.compressor.restore(try #require(result.backup))
    #expect(restored.outcome == .restored)
    #expect(box.names() == ["trail-map.png"])
    #expect(try Data(contentsOf: file) == original)
    #expect(try dates(file) == (oldCreated, oldModified))
    #expect(box.names(in: box.trash).count == 1)
  }

  @Test("After the backups are deleted, restoring says they expired")
  func restoreAfterPrune() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let file = try box.write(try Images.photoJPEG(), "IMG_2817.jpg")
    let run = await box.compressor.compress([file])
    let ref = try #require(run.results.first?.backup)
    let compressed = try Data(contentsOf: file)
    #expect(box.store.prune(olderThan: 0, now: Date().addingTimeInterval(1)) == [run.runID])
    #expect(box.compressor.restore(ref).outcome == .backupExpired)
    #expect(try Data(contentsOf: file) == compressed)
  }

  @Test("restore(run:) restores every file of a run")
  func restoreWholeRun() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let a = try Images.photoJPEG(seed: 1)
    let b = try Images.photoJPEG(seed: 2)
    let fileA = try box.write(a, "a.jpg")
    let fileB = try box.write(b, "b.jpg")
    let run = await box.compressor.compress([fileA, fileB])
    #expect(run.totals.compressed == 2)
    let results = try box.compressor.restore(run: run.runID)
    #expect(results.map(\.outcome) == [.restored, .restored])
    #expect(try Data(contentsOf: fileA) == a)
    #expect(try Data(contentsOf: fileB) == b)
    #expect(try box.compressor.restore(run: run.runID).isEmpty)
  }

  // MARK: Placement and formats

  @Test("Beside originals: name-min for the same format, a taken name gets a number")
  func placementNames() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let jpeg = try box.write(try Images.photoJPEG(), "pier-dawn.jpeg")
    let png = try box.write(try Images.photoPNG(), "trail-map.png")
    try Data("taken".utf8).write(to: box.images.appendingPathComponent("trail-map.jpg"))
    var settings = LocalCompressSettings.default
    settings.placement = .besideOriginals
    let run = await box.compressor.compress([jpeg, png], settings: settings)
    #expect(run.results.map { $0.output?.lastPathComponent } == ["pier-dawn-min.jpeg", "trail-map 2.jpg"])
    #expect(run.results.allSatisfy { !$0.replacedOriginal })
  }

  @Test("Into a folder, two sources that would share a name both get one")
  func placementFolder() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let out = box.root.appendingPathComponent("out", isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let sub = box.images.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let a = try box.write(try Images.photoJPEG(seed: 1), "photo.jpg")
    let b = try box.write(try Images.photoJPEG(seed: 2), "photo.jpg", in: sub)
    var settings = LocalCompressSettings.default
    settings.placement = .folder(out)
    let run = await box.compressor.compress([a, b], settings: settings)
    #expect(run.totals.compressed == 2)
    #expect(box.names(in: out) == ["photo 2.jpg", "photo.jpg"])
  }

  @Test("Keep format keeps a PNG a PNG; JPEG and PNG force their format")
  func outputFormats() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let photoPNG = try Images.photoPNG()
    var settings = LocalCompressSettings.default
    settings.placement = .besideOriginals

    settings.output = .keepFormat
    let kept = await box.compressor.compress(
      [try box.write(try Images.screenshotPNG(), "screenshot-0412.png")], settings: settings)
    #expect(kept.results.first?.outputFormat == "image/png")

    settings.output = .jpeg
    let jpeg = await box.compressor.compress(
      [try box.write(photoPNG, "a.png")], settings: settings)
    #expect(jpeg.results.first?.outputFormat == "image/jpeg")

    settings.output = .png
    let png = await box.compressor.compress(
      [try box.write(try Images.screenshotPNG(), "b.png")], settings: settings)
    #expect(png.results.first?.outputFormat == "image/png")
  }

  @Test(
    "WebP output converts to .webp, sets marker, records manifest, and restores cleanly",
    .enabled(if: ExternalTool.cwebp.location != nil))
  func webpOutputAndRestore() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoPNG()
    let file = try box.write(original, "trail-map.png")
    try setDates(file, created: oldCreated, modified: oldModified)
    var settings = LocalCompressSettings.default
    settings.output = .webp
    settings.placement = .replacingOriginals

    let run = await box.compressor.compress([file], settings: settings)
    let result = try #require(run.results.first)
    #expect(result.outcome == .compressed)
    #expect(result.outputFormat == "image/webp")
    #expect(result.output?.lastPathComponent == "trail-map.webp")
    #expect(result.changedFormat)
    #expect(result.replacedOriginal)
    let outputURL = try #require(result.output)
    #expect(LocalFileWriter.hasMarker(outputURL))
    #expect(try dates(outputURL) == (oldCreated, oldModified))
    let manifest = try box.store.manifest(of: run.runID)
    #expect(manifest.parameters?.output == "webp")
    #expect(box.names() == ["trail-map.webp"])

    // Already compressed check skips on same settings.
    let again = await box.compressor.compress([outputURL], settings: settings)
    #expect(again.results.first?.skip == .alreadyCompressed)

    // Restoring puts the original PNG back and trashes the .webp copy.
    let restored = box.compressor.restore(try #require(result.backup))
    #expect(restored.outcome == .restored)
    #expect(box.names() == ["trail-map.png"])
    #expect(try Data(contentsOf: file) == original)
    #expect(try dates(file) == (oldCreated, oldModified))
    #expect(box.names(in: box.trash).count == 1)
  }

  @Test("Local compression accepts any saving >= 1 byte without the 10% / 20 KB threshold")
  func acceptsSmallSavingsLocally() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    // A small 90x60 JPEG (< 20 KB total) saved at quality 0.95 shrinks by >= 1 byte,
    // which is under the 20 KB upload/optimize threshold but accepted locally.
    let tiny = try CompressionFixtures.jpeg(
      CompressionFixtures.photo(width: 90, height: 60, seed: 9), quality: 0.95)
    #expect(tiny.count < ImageCompressor.minimumSavedBytes)
    #expect(
      ImageCompressor.compress(tiny, options: LocalCompressSettings.defaultOptions)
        == .skipped(.notSmaller))
    let file = try box.write(tiny, "small.jpg")
    let run = await box.compressor.compress([file])
    let result = try #require(run.results.first)
    #expect(result.outcome == .compressed)
    #expect(try Data(contentsOf: file).count < tiny.count)
  }

  @Test("GIF and SVG are skipped; a GIF found in a folder is not collected")
  func skipsUnsupported() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let frame = try CompressionFixtures.photo(width: 40, height: 30)
    let gif = try box.write(try CompressionFixtures.gif([frame, frame]), "loop.gif")
    let svg = try box.write(Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), "icon.svg")
    let mp4 = try box.write(
      Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d]), "clip.mp4")
    let pdf = try box.write(Data("%PDF-1.7\n".utf8), "doc.pdf")
    let txt = try box.write(Data("notes".utf8), "notes.txt")
    let run = await box.compressor.compress([gif, svg, mp4, pdf, txt])
    #expect(
      run.results.map(\.skip) == [
        .compressor(.animated),
        .compressor(.unsupportedFormat),
        .compressor(.unsupportedFormat),
        .compressor(.unsupportedFormat),
        .compressor(.unsupportedFormat),
      ])
    #expect(LocalCompressor.collect([box.images]).isEmpty)
  }

  @Test("Folders are searched recursively for images, without hidden files or the backups")
  func collectsFolders() throws {
    let box = try Sandbox()
    defer { box.remove() }
    let nested = box.images.appendingPathComponent("2026/12", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let a = try box.write(Data(), "b.JPG")
    let b = try box.write(Data(), "a.png", in: nested)
    _ = try box.write(Data(), ".hidden.jpg")
    _ = try box.write(Data(), "notes.txt")
    let inBackups = box.originals.appendingPathComponent("x.jpg")
    try Data().write(to: inBackups)
    let found = LocalCompressor.collect(
      [box.images, a, box.originals], excluding: box.originals)
    #expect(found.map(\.lastPathComponent) == [b.lastPathComponent, a.lastPathComponent])
  }

  @Test("A dry run changes nothing on disk")
  func dryRun() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let original = try Images.photoJPEG()
    let file = try box.write(original, "IMG_2817.jpg")
    let run = await box.compressor.compress([file], dryRun: true)
    let result = try #require(run.results.first)
    #expect(result.outcome == .compressed)
    #expect(result.output == file)
    #expect(result.backup == nil)
    #expect(try Data(contentsOf: file) == original)
    #expect(!LocalFileWriter.hasMarker(file))
    #expect(box.store.runs().isEmpty)
    #expect(box.names(in: box.originals).isEmpty)
  }

  @Test("Results keep the order files were given in, two at a time")
  func ordering() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let files = try (1...6).map { try box.write(try Images.photoJPEG(seed: UInt64($0)), "\($0).jpg") }
    let seen = Counter()
    let run = await box.compressor.compress(files) { _, _ in seen.add() }
    #expect(run.results.map(\.source) == files.map(\.standardizedFileURL))
    #expect(seen.value == 6)
    let manifest = try box.store.manifest(of: run.runID)
    #expect(Set(manifest.entries.map(\.index)) == Set(0..<6))
  }

  // MARK: Backups

  @Test("PINAX_ORIGINALS_DIR moves the backup root")
  func rootOverride() {
    let home = URL(fileURLWithPath: "/Users/example")
    #expect(
      LocalBackupStore.defaultRoot(environment: ["PINAX_ORIGINALS_DIR": "/tmp/o"], home: home).path
        == "/tmp/o")
    #expect(
      LocalBackupStore.defaultRoot(environment: [:], home: home).path
        == "/Users/example/Library/Application Support/tech.gitkeniwo.pinax/Originals")
  }

  @Test("Run ids look like 20261211-093828-a1b2; listing and pruning touch nothing else")
  func listAndPrune() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let id = LocalBackupStore.newRunID(now: Date())
    #expect(LocalBackupStore.isRunID(id))
    #expect(!LocalBackupStore.isRunID("../etc"))

    let file = try box.write(try Images.photoJPEG(), "IMG_2817.jpg")
    let run = await box.compressor.compress([file])
    let stranger = box.originals.appendingPathComponent("keep-me", isDirectory: true)
    try FileManager.default.createDirectory(at: stranger, withIntermediateDirectories: true)

    let runs = box.store.runs()
    #expect(runs.map(\.runID) == [run.runID])
    #expect(runs.first?.files == 1)
    #expect(runs.first?.backups == 1)
    #expect((runs.first?.bytes ?? 0) > 0)

    #expect(box.store.prune(olderThan: 7 * 86_400).isEmpty)
    #expect(box.store.prune(olderThan: 7 * 86_400, now: Date().addingTimeInterval(8 * 86_400))
      == [run.runID])
    // The originals go; the manifest stays, with when.
    #expect(box.names(in: box.originals) == ["keep-me", run.runID].sorted())
    #expect(box.names(in: box.store.folder(of: run.runID)) == ["manifest.json"])
    #expect(try box.store.manifest(of: run.runID).prunedAt != nil)
    #expect(box.store.prune(olderThan: 7 * 86_400, now: Date().addingTimeInterval(9 * 86_400)).isEmpty)
    // After the record's own lifetime (90 days after prunedAt on day 8), the whole run.
    #expect(box.store.prune(olderThan: 7 * 86_400, now: Date().addingTimeInterval(99 * 86_400))
      == [run.runID])
    #expect(box.names(in: box.originals) == ["keep-me"])
    #expect(throws: LocalBackupError.runNotFound("keep-me")) { try box.store.delete("keep-me") }
  }

  // MARK: Activity

  @Test("A batch records one local_compress run; the drop zone adds to one run a day")
  func activityRuns() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let database = try Database.open(at: box.root.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(database)

    let a = try box.write(try Images.photoJPEG(seed: 1), "a.jpg")
    let b = try box.write(try Images.photoJPEG(seed: 2), "b.jpg")
    let batch = LocalCompressActivity(database: database, mode: .perRun(subject: "images"))
    _ = await box.compressor.compress([a, b], activity: batch)

    let daily = LocalCompressActivity(database: database, mode: .daily)
    let c = try box.write(try Images.photoJPEG(seed: 3), "c.jpg")
    let d = try box.write(try Images.photoJPEG(seed: 4), "d.jpg")
    _ = await box.compressor.compress([c], activity: daily)
    _ = await box.compressor.compress([d, a], activity: daily)

    let runs = try RunLog.runs(query: RunQuery(category: .library), in: database)
    let perRun = try #require(runs.first { $0.kind == .localCompress })
    #expect(perRun.state == .finished)
    let perRunSummary = try JSONDecoder().decode(
      LocalCompressRunSummary.self, from: Data(try #require(perRun.summary).utf8))
    #expect(perRunSummary.compressed == 2)

    let days = runs.filter { $0.kind == .localCompressDaily }
    #expect(days.count == 1)
    let summary = try JSONDecoder().decode(
      LocalCompressRunSummary.self, from: Data(try #require(days.first?.summary).utf8))
    #expect(summary.compressed == 2)
    #expect(summary.skipped == 1)
    #expect(try RunLog.events(of: try #require(days.first).id, in: database).count == 3)
  }

  @Test("A manifest records where its run started and the files it left, with why")
  func manifestRecordsSourceAndUnwritten() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let a = try box.write(try Images.photoJPEG(seed: 5), "a.jpg")
    let first = await box.compressor.compress([a], source: .batchWindow)
    // `a` now carries the marker: skipped as already compressed.
    let b = try box.write(try Images.photoJPEG(seed: 6), "b.jpg")
    let missing = box.images.appendingPathComponent("gone.jpg")
    let run = await box.compressor.compress([a, b, missing], source: .dropZone)
    #expect(run.totals.compressed == 1 && run.totals.skipped == 1 && run.totals.failed == 1)

    #expect(try box.store.manifest(of: first.runID).source == .batchWindow)
    let manifest = try box.store.manifest(of: run.runID)
    #expect(manifest.source == .dropZone)
    let unwritten = manifest.unwritten ?? []
    #expect(unwritten.count == 2)
    #expect(unwritten.contains { !$0.failed && $0.code == "already_compressed" && $0.path == a.path })
    #expect(unwritten.contains { $0.failed && $0.path == missing.path })

    // A run that writes nothing leaves no folder.
    let none = await box.compressor.compress([a], source: .commandLine)
    #expect(!FileManager.default.fileExists(atPath: box.store.folder(of: none.runID).path))
  }

  @Test("An old manifest without the new fields still reads; an unknown source reads as none")
  func oldManifestReads() throws {
    let box = try Sandbox()
    defer { box.remove() }
    let id = "20261201-101500-ab12"
    let folder = box.store.folder(of: id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let json = """
      {"version":1,"runID":"\(id)","createdAt":1764584100,"source":"somewhere_new","entries":[
      {"index":0,"originalPath":"/tmp/x.png","originalSHA256":"aa","originalSize":10,
       "replacedOriginal":false,"outputPath":"/tmp/x.jpg","outputSHA256":"bb","outputSize":4}]}
      """
    try Data(json.utf8).write(to: folder.appendingPathComponent("manifest.json"))
    let manifest = try box.store.manifest(of: id)
    #expect(manifest.source == nil && manifest.prunedAt == nil && manifest.unwritten == nil)
    #expect(manifest.entries.first?.failure == nil)
    let history = LocalCompressHistory.load(store: box.store) { _ in .commandLine }
    #expect(history.first?.source == .commandLine)
    #expect(history.first?.isBesideOnly == true)
  }

  @Test("The history: one row per run, the drop zone's runs one row a day, newest first")
  func historyGroupsDropZoneByDay() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let a = try box.write(try Images.photoJPEG(seed: 7), "a.jpg")
    let b = try box.write(try Images.photoJPEG(seed: 8), "b.jpg")
    let c = try box.write(try Images.photoJPEG(seed: 9), "c.jpg")
    let zone1 = await box.compressor.compress([a], source: .dropZone)
    let zone2 = await box.compressor.compress([b], source: .dropZone)
    let batch = await box.compressor.compress([c, a], source: .batchWindow)

    let history = LocalCompressHistory.load(store: box.store)
    #expect(history.count == 2)
    let day = try #require(history.first { $0.isDay })
    #expect(Set(day.runIDs) == [zone1.runID, zone2.runID])
    #expect(day.images.count == 2 && day.replacedCount == 2)
    #expect(day.originalsBytes > 0 && !day.originalsDeleted)
    let single = try #require(history.first { !$0.isDay })
    #expect(single.runIDs == [batch.runID])
    #expect(single.images.count == 2)
    #expect(single.images.contains { $0.status == .skipped("Already compressed") })

    // Deleting a run's originals keeps it listed, as deleted.
    try box.store.deleteOriginals(batch.runID)
    let after = try #require(LocalCompressHistory.load(store: box.store).first { $0.id == batch.runID })
    #expect(after.originalsDeleted && after.prunedAt != nil)
    #expect(after.restorable.isEmpty)
  }

  @Test("A day's activity record lists every backup run of the day; old records guess the source")
  func dailyRecordListsRuns() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let database = try Database.open(at: box.root.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(database)
    let daily = LocalCompressActivity(database: database, mode: .daily)
    let a = try box.write(try Images.photoJPEG(seed: 10), "a.jpg")
    let b = try box.write(try Images.photoJPEG(seed: 11), "b.jpg")
    let one = await box.compressor.compress([a], activity: daily)
    let two = await box.compressor.compress([b], activity: daily)
    let batch = LocalCompressActivity(database: database, mode: .perRun(subject: nil))
    let c = try box.write(try Images.photoJPEG(seed: 12), "c.jpg")
    let three = await box.compressor.compress([c], activity: batch)

    let runs = try RunLog.runs(query: RunQuery(category: .library), in: database)
    let day = try #require(runs.first { $0.kind == .localCompressDaily })
    let summary = try JSONDecoder().decode(
      LocalCompressRunSummary.self, from: Data(try #require(day.summary).utf8))
    #expect(summary.allBackupRuns == [one.runID, two.runID])
    #expect(summary.backupRun == two.runID)

    let sources = RunLog.localCompressSources(in: database)
    #expect(sources[one.runID] == .dropZone && sources[two.runID] == .dropZone)
    #expect(sources[three.runID] == .batchWindow)
  }

  @Test("Downscale shrinks each image by its factor; a redo reports each file as it goes")
  func downscaleAndRedoProgress() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let file = try box.write(try Images.photoJPEG(), "wide.jpg")
    var settings = LocalCompressSettings.default
    settings.downscale = 0.5
    let run = await box.compressor.compress([file], settings: settings)
    let result = try #require(run.results.first)
    #expect(result.outputSize == LocalPixelSize(width: 600, height: 450))

    let seen = Counter()
    settings.downscale = nil
    let redone = try await box.compressor.redo(run: run.runID, settings: settings) { ref, _ in
      #expect(ref.runID == run.runID)
      seen.add()
    }
    #expect(seen.value == 1)
    #expect(redone.first?.outputSize == LocalPixelSize(width: 1200, height: 900))
  }

  // MARK: History retention, delete and backup import

  @Test("History retention prunes per option and never expires while originals are kept")
  func historyRetentionPruning() async throws {
    let day: TimeInterval = 86_400
    let origin = Date()

    // 1. With originals: record is removed when originals are pruned, never before.
    do {
      let box = try Sandbox()
      defer { box.remove() }
      let file = try box.write(try Images.photoJPEG(seed: 21), "a.jpg")
      let run = await box.compressor.compress([file])
      #expect(
        box.store.prune(
          olderThan: 7 * day, historyRetention: .withOriginals,
          now: origin.addingTimeInterval(6 * day)
        ).isEmpty)
      #expect(box.store.runs().map(\.runID) == [run.runID])
      #expect(
        box.store.prune(
          olderThan: 7 * day, historyRetention: .withOriginals,
          now: origin.addingTimeInterval(8 * day)
        ) == [run.runID])
      #expect(box.store.runs().isEmpty)

      // 1b. With originals when originals were already deleted: kept before age, deleted once older.
      let file2 = try box.write(try Images.photoJPEG(seed: 210), "a2.jpg")
      let prunedRun = await box.compressor.compress([file2])
      try box.store.deleteOriginals(prunedRun.runID, now: origin.addingTimeInterval(1 * day))
      #expect(
        box.store.prune(
          olderThan: 7 * day, historyRetention: .withOriginals,
          now: origin.addingTimeInterval(6 * day)
        ).isEmpty)
      #expect(box.store.runs().map(\.runID) == [prunedRun.runID])
      #expect(
        box.store.prune(
          olderThan: 7 * day, historyRetention: .withOriginals,
          now: origin.addingTimeInterval(8 * day)
        ) == [prunedRun.runID])
      #expect(box.store.runs().isEmpty)
    }

    // 2. 1 week: never expires while originals are kept (even when originals age > 1 week);
    //    expires 7 days after originals are deleted.
    do {
      let box = try Sandbox()
      defer { box.remove() }
      let file = try box.write(try Images.photoJPEG(seed: 22), "b.jpg")
      let run = await box.compressor.compress([file])
      // Originals kept for 30 days, history 1 week: on day 20 originals are still kept,
      // so the record must NOT expire.
      #expect(
        box.store.prune(
          olderThan: 30 * day, historyRetention: .oneWeek,
          now: origin.addingTimeInterval(20 * day)
        ).isEmpty)
      #expect(box.store.runs().map(\.runID) == [run.runID])
      // Day 31: originals pruned, manifest stays.
      #expect(
        box.store.prune(
          olderThan: 30 * day, historyRetention: .oneWeek,
          now: origin.addingTimeInterval(31 * day)
        ) == [run.runID])
      #expect(box.store.runs().map(\.runID) == [run.runID])
      // Day 37 (6 days after prune): record still stays.
      #expect(
        box.store.prune(
          olderThan: 30 * day, historyRetention: .oneWeek,
          now: origin.addingTimeInterval(37 * day)
        ).isEmpty)
      // Day 39 (8 days after prune): record expires.
      #expect(
        box.store.prune(
          olderThan: 30 * day, historyRetention: .oneWeek,
          now: origin.addingTimeInterval(39 * day)
        ) == [run.runID])
      #expect(box.store.runs().isEmpty)
    }

    // 3. 1 year: stays at 360 days after prune, expires after 366 days.
    do {
      let box = try Sandbox()
      defer { box.remove() }
      let file = try box.write(try Images.photoJPEG(seed: 23), "c.jpg")
      let run = await box.compressor.compress([file])
      _ = box.store.prune(
        olderThan: 7 * day, historyRetention: .oneYear, now: origin.addingTimeInterval(8 * day))
      #expect(
        box.store.prune(
          olderThan: 7 * day, historyRetention: .oneYear, now: origin.addingTimeInterval(368 * day)
        ).isEmpty)
      #expect(
        box.store.prune(
          olderThan: 7 * day, historyRetention: .oneYear, now: origin.addingTimeInterval(375 * day)
        ) == [run.runID])
      #expect(box.store.runs().isEmpty)
    }

    // 4. Forever: originals prune, record never expires.
    do {
      let box = try Sandbox()
      defer { box.remove() }
      let file = try box.write(try Images.photoJPEG(seed: 24), "d.jpg")
      let run = await box.compressor.compress([file])
      #expect(
        box.store.prune(
          olderThan: 7 * day, historyRetention: .forever, now: origin.addingTimeInterval(8 * day)
        ) == [run.runID])
      #expect(
        box.store.prune(
          olderThan: 7 * day, historyRetention: .forever,
          now: origin.addingTimeInterval(5000 * day)
        ).isEmpty)
      #expect(box.store.runs().map(\.runID) == [run.runID])
    }
  }

  @Test("deleteBackup removes one image's backup file while keeping the record and other backups")
  func deleteSingleBackup() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let a = try box.write(try Images.photoJPEG(seed: 25), "a.jpg")
    let b = try box.write(try Images.photoJPEG(seed: 26), "b.jpg")
    let run = await box.compressor.compress([a, b])
    let refA = try #require(run.results[0].backup)
    let refB = try #require(run.results[1].backup)
    #expect(box.compressor.restore(refA).outcome == .restored)

    let before = try box.store.manifest(of: run.runID)
    let entryA = try #require(before.entries.first { $0.index == refA.index })
    let entryB = try #require(before.entries.first { $0.index == refB.index })
    let backupPathA = try #require(entryA.backupPath)
    let backupPathB = try #require(entryB.backupPath)
    #expect(FileManager.default.fileExists(atPath: backupPathA))
    #expect(FileManager.default.fileExists(atPath: backupPathB))

    try box.store.deleteBackup(of: refA)
    #expect(!FileManager.default.fileExists(atPath: backupPathA))
    #expect(FileManager.default.fileExists(atPath: backupPathB))
    let after = try box.store.manifest(of: run.runID)
    #expect(after.entries.first { $0.index == refA.index }?.backupPath == nil)
    #expect(after.entries.first { $0.index == refB.index }?.backupPath == backupPathB)

    // Deleting the last remaining backup removes files/ and records prunedAt.
    try box.store.deleteBackup(of: refB)
    #expect(!FileManager.default.fileExists(atPath: backupPathB))
    let finalManifest = try box.store.manifest(of: run.runID)
    #expect(finalManifest.prunedAt != nil)
    #expect(finalManifest.entries.count == 2)
  }

  @Test("deleteRecord hides the run from history while keeping originals until they expire")
  func deleteRecordKeepsOriginalsUntilExpiry() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let file = try box.write(try Images.photoJPEG(seed: 27), "keep.jpg")
    let run = await box.compressor.compress([file])
    let backupPath = try #require(try box.store.manifest(of: run.runID).entries.first?.backupPath)

    try box.store.deleteRecord(run.runID)
    #expect(LocalCompressHistory.load(store: box.store).isEmpty)
    #expect(box.store.allManifests().isEmpty)
    #expect(FileManager.default.fileExists(atPath: backupPath))

    // Once originals expire, prune deletes the entire folder.
    let expired = box.store.prune(
      olderThan: 7 * 86_400, historyRetention: .forever,
      now: Date().addingTimeInterval(8 * 86_400))
    #expect(expired == [run.runID])
    #expect(!FileManager.default.fileExists(atPath: backupPath))
    #expect(box.store.runs().isEmpty)
  }

  @Test("importManifests strips backup paths, marks imported, refuses restore, and keeps local on collision")
  func importManifestsBehavior() async throws {
    let sourceBox = try Sandbox()
    let targetBox = try Sandbox()
    defer {
      sourceBox.remove()
      targetBox.remove()
    }
    let fileA = try sourceBox.write(try Images.photoJPEG(seed: 28), "a.jpg")
    let runA = await sourceBox.compressor.compress([fileA], source: .batchWindow)
    let fileB = try targetBox.write(try Images.photoJPEG(seed: 29), "b.jpg")
    let runB = await targetBox.compressor.compress([fileB], source: .batchWindow)
    let localBackupB = try #require(
      try targetBox.store.manifest(of: runB.runID).entries.first?.backupPath)

    // Import runA + a colliding copy of runB into targetBox.
    let exportedA = try sourceBox.store.manifest(of: runA.runID)
    var collidingB = try targetBox.store.manifest(of: runB.runID)
    collidingB.entries[0].originalPath = "/other-mac/collision.jpg"
    let importedCount = try targetBox.store.importManifests([exportedA, collidingB])
    #expect(importedCount == 1)

    // Imported runA is visible, marked originalsOnAnotherMac, and never restorable.
    let history = LocalCompressHistory.load(store: targetBox.store)
    let importedRow = try #require(history.first { $0.id == runA.runID })
    #expect(importedRow.originalsOnAnotherMac)
    #expect(importedRow.restorable.isEmpty)
    #expect(importedRow.images.first?.canRestore == false)
    let refA = try #require(importedRow.images.first?.ref)
    #expect(targetBox.compressor.restore(refA).outcome == .backupExpired)

    // Colliding runB kept the local manifest and backup file untouched.
    let localB = try targetBox.store.manifest(of: runB.runID)
    #expect(localB.imported != true)
    #expect(localB.entries[0].originalPath == fileB.path)
    #expect(FileManager.default.fileExists(atPath: localBackupB))
  }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func add() { lock.withLock { count += 1 } }
  var value: Int { lock.withLock { count } }
}
