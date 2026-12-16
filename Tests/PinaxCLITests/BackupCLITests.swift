import ArgumentParser
import CatalogCore
import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Testing
@testable import pinax

// The slice of PinaxUITests' batch compress fixtures these tests use; a test
// target cannot import another test target's files.
private struct BatchSandbox {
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

  func write(_ data: Data, _ name: String) throws -> URL {
    let url = images.appendingPathComponent(name)
    try data.write(to: url)
    return url
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
}

/// A noisy photo saved at full quality: it always shrinks at 85.
private func noisyJPEG(width: Int = 640, height: Int = 480, seed: UInt32 = 1) throws -> Data {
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

@Suite struct BackupCLITests {
  @Test("BackupCommand parses default, --include-compress-history, and --no-compress-history")
  func backupFlagParsing() throws {
    let defaultCommand = try BackupCommand.parse([])
    #expect(defaultCommand.compressHistory == nil)
    #expect(defaultCommand.includeCompressHistory == true)

    let includeCommand = try BackupCommand.parse(["--include-compress-history"])
    #expect(includeCommand.compressHistory == .includeCompressHistory)
    #expect(includeCommand.includeCompressHistory == true)

    let excludeCommand = try BackupCommand.parse(["--no-compress-history"])
    #expect(excludeCommand.compressHistory == .noCompressHistory)
    #expect(excludeCommand.includeCompressHistory == false)

    #expect(throws: (any Error).self) {
      try BackupCommand.parse(["--include-compress-history", "--no-compress-history"])
    }

    let help = BackupCommand.helpMessage()
    #expect(help.contains("--include-compress-history"))
    #expect(help.contains("--no-compress-history"))
  }

  @Test("BackupCommandOperations includes compress history when enabled and omits it when disabled")
  func backupIncludesOrOmitsCompressHistory() async throws {
    let (database, directory) = try makeUITestDatabase()
    let box = try BatchSandbox()
    defer {
      try? FileManager.default.removeItem(at: directory)
      box.remove()
    }

    try seedAsset(database, index: 1, uploadedAt: "2026-08-24T10:00:00Z")

    let emptyBackup = try BackupCommandOperations.create(
      from: database, originalsStore: box.compressor.store, includeCompressHistory: true)
    #expect(emptyBackup.compressHistory == nil)

    let file = try box.write(try noisyJPEG(seed: 41), "photo.jpg")
    let run = await box.compressor.compress([file], source: .commandLine)

    let withHistory = try BackupCommandOperations.create(
      from: database, originalsStore: box.compressor.store, includeCompressHistory: true)
    #expect(withHistory.compressHistory?.map(\.runID) == [run.runID])
    let withJSON = try encodedJSON(withHistory)
    let decodedWith = try CatalogBackups.decode(Data(withJSON.utf8))
    #expect(decodedWith.compressHistory?.map(\.runID) == [run.runID])

    let withoutHistory = try BackupCommandOperations.create(
      from: database, originalsStore: box.compressor.store, includeCompressHistory: false)
    #expect(withoutHistory.compressHistory == nil)
    let withoutJSON = try encodedJSON(withoutHistory)
    #expect(!withoutJSON.contains("\"compress_history\""))
  }

  @Test("RestoreCommandOperations imports compress history, handles collisions, and reports counts")
  func restoreImportsCompressHistory() async throws {
    let (sourceDB, sourceDirectory) = try makeUITestDatabase()
    let sourceBox = try BatchSandbox()
    defer {
      try? FileManager.default.removeItem(at: sourceDirectory)
      sourceBox.remove()
    }

    try seedAsset(sourceDB, index: 1, uploadedAt: "2026-08-24T10:00:00Z")
    let fileA = try sourceBox.write(try noisyJPEG(seed: 51), "a.jpg")
    let runA = await sourceBox.compressor.compress([fileA], source: .commandLine)
    let fileB = try sourceBox.write(try noisyJPEG(seed: 52), "b.jpg")
    let runB = await sourceBox.compressor.compress([fileB], source: .commandLine)

    let sourceManifestA = try sourceBox.compressor.store.manifest(of: runA.runID)
    let sourceManifestB = try sourceBox.compressor.store.manifest(of: runB.runID)
    #expect(sourceManifestA.entries.first?.backupPath != nil)
    #expect(sourceManifestB.entries.first?.backupPath != nil)

    let backup = try BackupCommandOperations.create(
      from: sourceDB, originalsStore: sourceBox.compressor.store, includeCompressHistory: true)
    let backupFile = sourceDirectory.appendingPathComponent("backup.json")
    try Data((try encodedJSON(backup) + "\n").utf8).write(to: backupFile)

    // 1. JSON restore with one colliding local run ID: keeps local run intact and imports the other.
    let (jsonTargetDB, jsonTargetDir) = try makeEmptyRestoreTarget()
    let jsonTargetBox = try BatchSandbox()
    defer {
      try? FileManager.default.removeItem(at: jsonTargetDir)
      jsonTargetBox.remove()
    }

    try FileManager.default.copyItem(
      at: sourceBox.compressor.store.folder(of: runB.runID),
      to: jsonTargetBox.compressor.store.folder(of: runB.runID))

    let jsonOutput = try RestoreCommandOperations.restore(
      file: backupFile,
      into: jsonTargetDB,
      format: .json,
      credentialExists: { _ in true },
      originalsStore: jsonTargetBox.compressor.store)

    let jsonObject = try #require(
      JSONSerialization.jsonObject(with: Data(jsonOutput.utf8)) as? [String: Any])
    #expect(jsonObject["schema"] as? String == "pinax.restore.v1")
    #expect(jsonObject["compress_history_imported"] as? Int == 1)

    let importedA = try jsonTargetBox.compressor.store.manifest(of: runA.runID)
    #expect(importedA.imported == true)
    #expect(importedA.entries.allSatisfy { $0.backupPath == nil })

    let untouchedB = try jsonTargetBox.compressor.store.manifest(of: runB.runID)
    #expect(untouchedB.imported != true)
    #expect(untouchedB.entries.first?.backupPath == sourceManifestB.entries.first?.backupPath)

    // 2. Table restore into a fresh store imports both runs and reports the count.
    let (tableTargetDB, tableTargetDir) = try makeEmptyRestoreTarget()
    let tableTargetBox = try BatchSandbox()
    defer {
      try? FileManager.default.removeItem(at: tableTargetDir)
      tableTargetBox.remove()
    }

    let tableOutput = try RestoreCommandOperations.restore(
      file: backupFile,
      into: tableTargetDB,
      format: .table,
      credentialExists: { _ in true },
      originalsStore: tableTargetBox.compressor.store)

    #expect(tableOutput.contains("Compress history runs imported: 2\n"))
    for runID in [runA.runID, runB.runID] {
      let manifest = try tableTargetBox.compressor.store.manifest(of: runID)
      #expect(manifest.imported == true)
      #expect(manifest.entries.allSatisfy { $0.backupPath == nil })
    }
  }
}
