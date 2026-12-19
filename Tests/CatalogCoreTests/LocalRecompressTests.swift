import Foundation
import Testing

@testable import CatalogCore

/// A fresh temporary folder for images, backups and the stand-in Trash.
private struct Box {
  let root: URL
  let images: URL
  let store: LocalBackupStore

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-recompress-\(UUID().uuidString)", isDirectory: true)
    images = root.appendingPathComponent("images", isDirectory: true)
    let originals = root.appendingPathComponent("Originals", isDirectory: true)
    for folder in [images, originals] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    store = LocalBackupStore(root: originals)
  }

  var compressor: LocalCompressor {
    let trash = root.appendingPathComponent("Trash", isDirectory: true)
    try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    return LocalCompressor(store: store) { url in
      try FileManager.default.moveItem(
        at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
    }
  }

  func photo(_ name: String) throws -> URL {
    let data = try CompressionFixtures.jpeg(
      CompressionFixtures.photo(width: 1200, height: 900, seed: 1), quality: 1.0)
    let url = images.appendingPathComponent(name)
    try data.write(to: url)
    return url
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
}

private func settings(quality: Int, placement: LocalPlacement = .default) -> LocalCompressSettings
{
  var settings = LocalCompressSettings.default
  settings.options.quality = CompressionQuality(quality)
  settings.placement = placement
  return settings
}

@Suite("Recompress when settings change")
struct LocalRecompressTests {
  @Test("The same settings skip a marked file")
  func sameSettingsSkip() async throws {
    let box = try Box()
    defer { box.remove() }
    let file = try box.photo("a.jpg")
    let first = await box.compressor.compress([file], settings: settings(quality: 15))
    #expect(first.results.first?.outcome == .compressed)
    let before = try Data(contentsOf: file)
    let again = await box.compressor.compress([file], settings: settings(quality: 15))
    #expect(again.results.first?.skip == .alreadyCompressed)
    #expect(try Data(contentsOf: file) == before)
  }

  @Test("New settings recompress an in-place file from the backed-up original")
  func changedQualityInPlace() async throws {
    let box = try Box()
    defer { box.remove() }
    let file = try box.photo("a.jpg")
    let originalSHA = try Hashing.sha256(ofFileAt: file)
    let first = await box.compressor.compress([file], settings: settings(quality: 15))
    let afterFirst = try Data(contentsOf: file)

    let again = await box.compressor.compress([file], settings: settings(quality: 60))
    let result = try #require(again.results.first)
    #expect(result.outcome == .compressed)
    #expect(result.output == file)
    #expect(try Data(contentsOf: file).count < afterFirst.count)
    // The backup is still the original, and only one exists.
    let ref = try #require(result.backup)
    #expect(ref.runID == first.runID)
    let manifest = try box.store.manifest(of: first.runID)
    #expect(manifest.entries.count == 1)
    #expect(manifest.entries[0].originalSHA256 == originalSHA)
    #expect(manifest.entries[0].parameters?.quality == 60)
    // Now at 60, a drop at 60 skips.
    let third = await box.compressor.compress([file], settings: settings(quality: 60))
    #expect(third.results.first?.skip == .alreadyCompressed)
  }

  @Test("New settings recompress a copy saved beside from the untouched original")
  func changedQualityBeside() async throws {
    let box = try Box()
    defer { box.remove() }
    let file = try box.photo("a.jpg")
    let originalData = try Data(contentsOf: file)
    let beside = LocalPlacement.besideOriginals
    let first = await box.compressor.compress(
      [file], settings: settings(quality: 15, placement: beside))
    let copy = try #require(first.results.first?.output)
    let firstSize = try Data(contentsOf: copy).count

    let again = await box.compressor.compress(
      [copy], settings: settings(quality: 60, placement: beside))
    let result = try #require(again.results.first)
    #expect(result.outcome == .compressed)
    #expect(result.output == copy)
    #expect(try Data(contentsOf: copy).count < firstSize)
    #expect(try Data(contentsOf: file) == originalData)
  }

  @Test("A missing record compresses the dropped file itself")
  func missingHistory() async throws {
    let box = try Box()
    defer { box.remove() }
    let file = try box.photo("a.jpg")
    let first = await box.compressor.compress([file], settings: settings(quality: 15))
    let afterFirst = try Data(contentsOf: file)
    try FileManager.default.removeItem(at: box.store.folder(of: first.runID))

    let again = await box.compressor.compress([file], settings: settings(quality: 60))
    let result = try #require(again.results.first)
    #expect(result.outcome == .compressed)
    #expect(try Data(contentsOf: file).count < afterFirst.count)
    #expect(result.backup?.runID == again.runID)
  }

  @Test("A copy with the marker at another path is compressed itself; the output stays")
  func duplicateIsCompressedItself() async throws {
    let box = try Box()
    defer { box.remove() }
    let file = try box.photo("a.jpg")
    _ = await box.compressor.compress([file], settings: settings(quality: 15))
    let output = try Data(contentsOf: file)
    let outputAttributes = LocalFileAttributes.read(file)
    let duplicate = box.images.appendingPathComponent("a copy.jpg")
    try FileManager.default.copyItem(at: file, to: duplicate)
    outputAttributes.apply(to: duplicate)
    #expect(LocalFileWriter.hasMarker(duplicate))

    let again = await box.compressor.compress([duplicate], settings: settings(quality: 60))
    let result = try #require(again.results.first)
    #expect(result.outcome == .compressed)
    #expect(result.output == duplicate)
    #expect(result.backup?.runID == again.runID)
    #expect(try Data(contentsOf: file) == output)
    #expect(try Data(contentsOf: duplicate).count < output.count)
  }

  @Test("A manifest without parameters still decodes, and its file is recompressed")
  func oldManifest() async throws {
    let box = try Box()
    defer { box.remove() }
    let file = try box.photo("a.jpg")
    let first = await box.compressor.compress([file], settings: settings(quality: 15))
    var manifest = try box.store.manifest(of: first.runID)
    manifest.parameters = nil
    manifest.entries[0].parameters = nil
    try box.store.write(manifest)
    #expect(try box.store.manifest(of: first.runID).entries[0].parameters == nil)

    let json = """
      {"version":1,"runID":"20261201-101500-ab12","createdAt":1764584100,"entries":[]}
      """
    let decoded = try JSONDecoder().decode(LocalCompressManifest.self, from: Data(json.utf8))
    #expect(decoded.parameters == nil)

    let again = await box.compressor.compress([file], settings: settings(quality: 15))
    #expect(again.results.first?.outcome == .compressed)
    #expect(again.results.first?.backup?.runID == first.runID)
  }

  @Test("Compress Again forces a recompress even with the same settings")
  func forced() async throws {
    let box = try Box()
    defer { box.remove() }
    let file = try box.photo("a.jpg")
    let first = await box.compressor.compress([file], settings: settings(quality: 15))
    let again = await box.compressor.compress(
      [file], settings: settings(quality: 15), recompressesSame: true)
    let result = try #require(again.results.first)
    #expect(result.outcome == .compressed)
    #expect(result.backup?.runID == first.runID)
    // Still from the original: one backup in the run.
    let manifest = try box.store.manifest(of: first.runID)
    #expect(manifest.entries.count == 1)
  }

  @Test("pinax compress files lists --force")
  func forceFlagInHelp() throws {
    let source = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/pinax/Commands/CompressRunCommands.swift"),
      encoding: .utf8)
    #expect(source.contains("var force = false"))
    #expect(source.contains("recompressesSame: force"))
  }
}
