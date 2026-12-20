import CatalogCore
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import pinax

/// `pinax compress`, run in temporary folders with isolated originals and
/// defaults suites so real user state is never read or modified.
@Suite("Compress command", .timeLimit(.minutes(4)), .serialized)
struct CompressCommandTests {
  private struct Folder {
    let root: URL
    let images: URL
    let originals: URL
    let trash: URL
    let defaultsSuite: String
    let defaults: UserDefaults

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appendingPathComponent("pinax-compress-cli-\(UUID().uuidString)", isDirectory: true)
      images = root.appendingPathComponent("images", isDirectory: true)
      originals = root.appendingPathComponent("Originals", isDirectory: true)
      trash = root.appendingPathComponent("Trash", isDirectory: true)
      defaultsSuite = "pinax.tests.compress-cli.\(UUID().uuidString)"
      defaults = try #require(UserDefaults(suiteName: defaultsSuite))
      defaults.removePersistentDomain(forName: defaultsSuite)
      try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    func remove() {
      defaults.removePersistentDomain(forName: defaultsSuite)
      try? FileManager.default.removeItem(at: root)
    }

    func pinax(_ arguments: String...) throws -> CLIProcess.Result {
      try pinax(arguments)
    }

    func pinax(_ arguments: [String]) throws -> CLIProcess.Result {
      try CLIProcess.run(
        arguments,
        in: root,
        environment: [
          "PINAX_ORIGINALS_DIR": originals.path,
          LocalCompressDefaults.suiteEnvKey: defaultsSuite,
        ])
    }

    func names() -> [String] {
      ((try? FileManager.default.contentsOfDirectory(atPath: images.path)) ?? []).sorted()
    }
  }

  /// A noisy gradient saved at full quality, optionally with EXIF metadata.
  private static func image(
    width: Int = 800,
    height: Int = 600,
    type: String,
    withEXIF: Bool = false,
    quality: Double = 1.0
  ) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let bytes = try #require(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
    var seed: UInt32 = 7
    for y in 0..<height {
      for x in 0..<width {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        let noise = Int(seed >> 28)
        let offset = (y * width + x) * 4
        bytes[offset] = UInt8(min(255, x * 255 / width + noise))
        bytes[offset + 1] = UInt8(min(255, y * 255 / height + noise))
        bytes[offset + 2] = UInt8(min(255, 128 + noise))
        bytes[offset + 3] = 255
      }
    }
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, type as CFString, 1, nil))
    var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    if withEXIF {
      properties[kCGImagePropertyExifDictionary] = [
        kCGImagePropertyExifUserComment: "pinax-test-exif",
      ]
    }
    CGImageDestinationAddImage(
      destination, try #require(context.makeImage()), properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  /// A few flat colored bands saved as PNG, so PNG quantization succeeds
  /// without turning into JPEG.
  private static func flatPNG(width: Int = 800, height: Int = 600) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let bytes = try #require(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
    let palette: [(UInt8, UInt8, UInt8)] = [
      (240, 240, 245), (30, 80, 160), (200, 70, 50), (50, 150, 90),
    ]
    for y in 0..<height {
      for x in 0..<width {
        let stripe = ((y / 40) + (x / 100)) % palette.count
        let (r, g, b) = palette[stripe]
        let offset = (y * width + x) * 4
        bytes[offset] = r
        bytes[offset + 1] = g
        bytes[offset + 2] = b
        bytes[offset + 3] = 255
      }
    }
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private static func dimensions(of url: URL) throws -> (width: Int, height: Int) {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    let width = try #require(props[kCGImagePropertyPixelWidth] as? Int)
    let height = try #require(props[kCGImagePropertyPixelHeight] as? Int)
    return (width, height)
  }

  private static func hasEXIFUserComment(at url: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
    else { return false }
    return (exif[kCGImagePropertyExifUserComment] as? String) == "pinax-test-exif"
  }

  /// A noisy gradient saved at maximum compression strength so normal
  /// recompression cannot make it smaller.
  private static func unshrinkableJPEG() throws -> Data {
    let raw = try image(width: 800, height: 600, type: "public.jpeg", quality: 1.0)
    let result = ImageCompressor.compress(
      raw,
      options: CompressionOptions(longestEdge: nil, quality: 100, removesMetadata: true))
    return try #require(result.compressedImage).data
  }

  private static let hasCwebp: Bool = {
    if let env = ProcessInfo.processInfo.environment["PINAX_CWEBP"], !env.isEmpty {
      return FileManager.default.isExecutableFile(atPath: env)
    }
    return ["/opt/homebrew/bin/cwebp", "/usr/local/bin/cwebp"].contains {
      FileManager.default.isExecutableFile(atPath: $0)
    }
  }()

  private static func lines(_ stdout: String) throws -> [[String: Any]] {
    try stdout.split(separator: "\n").map {
      try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
  }

  private static func jsonObject(_ stdout: String) throws -> [String: Any] {
    try #require(
      JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any], "\(stdout)")
  }

  @Test("In place with jsonl/json, again (skipped), redo (--index/--file), and restore (--index)")
  func inPlaceRoundTripAndFormats() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let originalA = try Self.image(type: "public.jpeg")
    let originalB = try Self.image(width: 640, height: 480, type: "public.jpeg")
    let fileA = folder.images.appendingPathComponent("IMG_2817.jpg")
    let fileB = folder.images.appendingPathComponent("IMG_2818.jpg")
    try originalA.write(to: fileA)
    try originalB.write(to: fileB)

    // --format jsonl streams per-file lines then a summary line.
    let first = try folder.pinax(
      "compress", folder.images.path, "--in-place", "--format", "jsonl")
    #expect(first.status == 0, "\(first.stderr)")
    let streamLines = try Self.lines(first.stdout)
    #expect(streamLines.count == 3)
    let lineA = try #require(streamLines.first { ($0["source"] as? String) == fileA.path })
    let lineB = try #require(streamLines.first { ($0["source"] as? String) == fileB.path })
    #expect(lineA["schema"] as? String == "pinax.compress.file.v1")
    #expect(lineA["outcome"] as? String == "compressed")
    #expect(lineA["replaced_original"] as? Bool == true)
    #expect(lineB["schema"] as? String == "pinax.compress.file.v1")
    #expect(streamLines[2]["schema"] as? String == "pinax.compress.summary.v1")
    let indexA = try #require(lineA["index"] as? Int)
    let indexB = try #require(lineB["index"] as? Int)
    let run = try #require(streamLines.last?["run"] as? String)
    let compressedA = try Data(contentsOf: fileA)
    let compressedB = try Data(contentsOf: fileB)
    #expect(compressedA.count < originalA.count)

    // --format json prints ONE pretty-printed pinax.compress.v1 document.
    let again = try folder.pinax("compress", fileA.path, "--in-place", "--format", "json")
    #expect(again.status == 0, "\(again.stderr)")
    let againDoc = try Self.jsonObject(again.stdout)
    #expect(againDoc["schema"] as? String == "pinax.compress.v1")
    #expect(againDoc["run"] is NSNull)
    let againFiles = try #require(againDoc["files"] as? [[String: Any]])
    #expect(againFiles.count == 1)
    #expect(againFiles[0]["schema"] == nil)
    #expect(againFiles[0]["outcome"] as? String == "skipped")
    #expect(againFiles[0]["reason"] as? String == "already_compressed")
    let againSummary = try #require(againDoc["summary"] as? [String: Any])
    #expect(againSummary["files"] as? Int == 1)
    #expect(againSummary["skipped"] as? Int == 1)
    #expect(againSummary["compressed"] as? Int == 0)
    #expect(againSummary["bytes_before"] as? Int == 0)
    #expect(againSummary["bytes_after"] as? Int == 0)
    #expect(againSummary["bytesBefore"] == nil)
    #expect(againSummary["bytesAfter"] == nil)

    // Redo only fileA via --index, checking --format json document and that fileB stays untouched.
    let redo = try folder.pinax(
      "compress", "redo", run, "--index", String(indexA), "--compression", "aggressive", "--format",
      "json")
    #expect(redo.status == 0, "\(redo.stderr)")
    let redoDoc = try Self.jsonObject(redo.stdout)
    #expect(redoDoc["schema"] as? String == "pinax.compress.v1")
    #expect(redoDoc["run"] as? String == run)
    let redoFiles = try #require(redoDoc["files"] as? [[String: Any]])
    #expect(redoFiles.count == 1)
    let redoSummary = try #require(redoDoc["summary"] as? [String: Any])
    #expect((redoSummary["bytes_before"] as? Int ?? 0) > 0)
    #expect((redoSummary["bytes_after"] as? Int ?? 0) > 0)
    #expect(redoSummary["bytesBefore"] == nil)
    #expect(redoSummary["bytesAfter"] == nil)
    #expect(try Data(contentsOf: fileA).count < compressedA.count)
    #expect(try Data(contentsOf: fileB) == compressedB)

    // Redo fileB via hidden --file alias and legacy --quality with --format jsonl.
    let redoFile = try folder.pinax(
      "compress", "redo", run, "--file", String(indexB), "--quality", "50", "--format", "jsonl")
    #expect(redoFile.status == 0, "\(redoFile.stderr)")
    let redoStream = try Self.lines(redoFile.stdout)
    #expect(redoStream.count == 2)
    #expect(redoStream[0]["schema"] as? String == "pinax.compress.file.v1")
    #expect(redoStream[1]["schema"] as? String == "pinax.compress.summary.v1")
    #expect(try Data(contentsOf: fileB).count < compressedB.count)

    // Restore only fileA via --index, then restore the rest.
    let restoreZero = try folder.pinax(
      "compress", "restore", run, "--index", String(indexA), "--format", "json")
    #expect(restoreZero.status == 0, "\(restoreZero.stderr)")
    #expect(restoreZero.stdout.contains("pinax.compress.restore.v1"))
    #expect(try Data(contentsOf: fileA) == originalA)
    #expect(try Data(contentsOf: fileB) != originalB)

    let restoreAll = try folder.pinax("compress", "restore", run, "--format", "json")
    #expect(restoreAll.status == 0, "\(restoreAll.stderr)")
    #expect(try Data(contentsOf: fileB) == originalB)
    #expect(folder.names() == ["IMG_2817.jpg", "IMG_2818.jpg"])
  }

  @Test("--beside / --next-to, --out, and --builtin-defaults dry-run behavior")
  func placementShortcutsAndDryRun() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let png = try Self.image(type: "public.png")
    let pngURL = folder.images.appendingPathComponent("trail-map.png")
    try png.write(to: pngURL)

    // --builtin-defaults requires explicit placement unless --dry-run is given.
    #expect(try folder.pinax("compress", folder.images.path, "--builtin-defaults").status == 64)

    let dry = try folder.pinax(
      "compress", folder.images.path, "--builtin-defaults", "--dry-run")
    #expect(dry.status == 0, "\(dry.stderr)")
    #expect(folder.names() == ["trail-map.png"])
    #expect(!FileManager.default.fileExists(atPath: folder.originals.path))

    let beside = try folder.pinax("compress", folder.images.path, "--beside")
    #expect(beside.status == 0, "\(beside.stderr)")
    #expect(folder.names() == ["trail-map.jpg", "trail-map.png"])
    #expect(try Data(contentsOf: pngURL) == png)

    // --next-to hidden alias works identically.
    try? FileManager.default.removeItem(at: folder.images.appendingPathComponent("trail-map.jpg"))
    let nextTo = try folder.pinax("compress", folder.images.path, "--next-to")
    #expect(nextTo.status == 0, "\(nextTo.stderr)")
    #expect(folder.names() == ["trail-map.jpg", "trail-map.png"])

    // --out writes copies into destination folder and rejects missing folders with 66.
    let out = folder.root.appendingPathComponent("out", isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let jpgURL = folder.images.appendingPathComponent("a.jpg")
    try Self.image(type: "public.jpeg").write(to: jpgURL)
    let outResult = try folder.pinax("compress", jpgURL.path, "--out", out.path)
    #expect(outResult.status == 0, "\(outResult.stderr)")
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == ["a.jpg"])

    let missingOut = folder.root.appendingPathComponent("missing-out", isDirectory: true)
    #expect(try folder.pinax("compress", jpgURL.path, "--out", missingOut.path).status == 66)
  }

  @Test("Follows Settings ▸ Compress via PINAX_COMPRESS_DEFAULTS_SUITE and applies CLI overrides")
  func settingsFollowingAndOverrides() throws {
    let folder = try Folder()
    defer { folder.remove() }

    let outSame = folder.root.appendingPathComponent("out-same", isDirectory: true)
    let outChanged = folder.root.appendingPathComponent("out-changed", isDirectory: true)
    try FileManager.default.createDirectory(at: outSame, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outChanged, withIntermediateDirectories: true)

    folder.defaults.set(
      LocalCompressSameFormatChoice.folder.rawValue, forKey: LocalCompressDefaults.Keys.sameFormat)
    folder.defaults.set(outSame.path, forKey: LocalCompressDefaults.Keys.sameFormatFolder)
    folder.defaults.set(
      LocalCompressChangedFormatChoice.folder.rawValue,
      forKey: LocalCompressDefaults.Keys.changedFormat)
    folder.defaults.set(outChanged.path, forKey: LocalCompressDefaults.Keys.changedFormatFolder)
    folder.defaults.set(55, forKey: LocalCompressDefaults.Keys.quality)
    folder.defaults.set(300, forKey: LocalCompressDefaults.Keys.longestEdge)
    folder.defaults.set(
      LocalCompressConvertTo.keepFormat.rawValue, forKey: LocalCompressDefaults.Keys.convertTo)
    folder.defaults.set(false, forKey: LocalCompressDefaults.Keys.adaptive)
    folder.defaults.set(false, forKey: LocalCompressDefaults.Keys.keepsMetadata)
    folder.defaults.set(true, forKey: LocalCompressDefaults.Keys.keepsLarger)
    folder.defaults.set(0.5, forKey: LocalCompressDefaults.Keys.downscale)

    let photoJPG = folder.images.appendingPathComponent("photo.jpg")
    let diagramPNG = folder.images.appendingPathComponent("diagram.png")
    let noisyPNG = folder.images.appendingPathComponent("map.png")
    let tinyJPG = folder.images.appendingPathComponent("tiny.jpg")
    try Self.image(width: 800, height: 600, type: "public.jpeg", withEXIF: true).write(to: photoJPG)
    try Self.flatPNG(width: 800, height: 600).write(to: diagramPNG)
    try Self.image(width: 800, height: 600, type: "public.png").write(to: noisyPNG)
    try Self.unshrinkableJPEG().write(to: tinyJPG)

    // With no CLI flags, Settings placement, downscale/edge, adaptive=false, strip metadata,
    // and keepsLarger=true are all applied.
    let followed = try folder.pinax("compress", folder.images.path, "--format", "json")
    #expect(followed.status == 0, "\(followed.stderr)")
    let followedDoc = try Self.jsonObject(followed.stdout)
    let followedFiles = try #require(followedDoc["files"] as? [[String: Any]])
    #expect(followedFiles.count == 4)

    let sameOutputs = try FileManager.default.contentsOfDirectory(atPath: outSame.path).sorted()
    #expect(try FileManager.default.contentsOfDirectory(atPath: outChanged.path).isEmpty)

    let noisyEntry = try #require(
      followedFiles.first { ($0["source"] as? String) == noisyPNG.path })
    if noisyEntry["outcome"] as? String == "compressed" {
      // With pngquant available, adaptive=false keeps map.png as PNG in outSame.
      #expect(sameOutputs == ["diagram.png", "map.png", "photo.jpg", "tiny.jpg"])
      #expect(noisyEntry["output"] as? String == outSame.appendingPathComponent("map.png").path)
    } else {
      #expect(sameOutputs == ["diagram.png", "photo.jpg", "tiny.jpg"])
      #expect(noisyEntry["outcome"] as? String == "skipped")
      #expect(noisyEntry["reason"] as? String == "too_many_colors")
    }

    let outPhoto = outSame.appendingPathComponent("photo.jpg")
    let outPhotoDims = try Self.dimensions(of: outPhoto)
    #expect(max(outPhotoDims.width, outPhotoDims.height) == 300)
    #expect(!Self.hasEXIFUserComment(at: outPhoto))

    let tinyEntry = try #require(
      followedFiles.first { ($0["source"] as? String) == tinyJPG.path })
    #expect(tinyEntry["outcome"] as? String == "compressed")

    // CLI overrides invert metadata, keepLarger, adaptive, scale/longest-edge, and placement.
    let overridden = try folder.pinax(
      "compress", folder.images.path,
      "--beside",
      "--quality", "90",
      "--scale", "none",
      "--longest-edge", "none",
      "--adaptive",
      "--keep-metadata",
      "--no-keep-larger",
      "--format", "json")
    #expect(overridden.status == 0, "\(overridden.stderr)")
    let overriddenDoc = try Self.jsonObject(overridden.stdout)
    let overriddenFiles = try #require(overriddenDoc["files"] as? [[String: Any]])

    let besidePhoto = folder.images.appendingPathComponent("photo-min.jpg")
    let besideMapJPG = folder.images.appendingPathComponent("map.jpg")
    #expect(FileManager.default.fileExists(atPath: besidePhoto.path))
    #expect(FileManager.default.fileExists(atPath: besideMapJPG.path))
    let besideDims = try Self.dimensions(of: besidePhoto)
    #expect(besideDims == (800, 600))
    #expect(Self.hasEXIFUserComment(at: besidePhoto))

    let overriddenTiny = try #require(
      overriddenFiles.first { ($0["source"] as? String) == tinyJPG.path })
    #expect(overriddenTiny["outcome"] as? String == "skipped")
    #expect(overriddenTiny["reason"] as? String == "not_smaller")
  }

  @Test("Granular --same-format / --new-format, --convert, and validation rules")
  func granularPlacementAndValidation() throws {
    let folder = try Folder()
    defer { folder.remove() }

    let jpg = folder.images.appendingPathComponent("photo.jpg")
    let png = folder.images.appendingPathComponent("diagram.png")
    try Self.image(type: "public.jpeg").write(to: jpg)
    try Self.image(type: "public.png").write(to: png)

    // Granular validation errors (exit 64) and missing folder (exit 66).
    #expect(try folder.pinax("compress", jpg.path, "--in-place", "--beside").status == 64)
    #expect(try folder.pinax("compress", jpg.path, "--in-place", "--same-format", "beside").status == 64)
    #expect(try folder.pinax("compress", jpg.path, "--replace-converted").status == 64)
    #expect(try folder.pinax("compress", jpg.path, "--convert", "auto", "--no-adaptive").status == 64)
    #expect(try folder.pinax("compress", jpg.path, "--output", "auto", "--no-adaptive").status == 64)
    #expect(try folder.pinax("compress", jpg.path, "--convert", "jpeg", "--output", "png").status == 64)
    #expect(try folder.pinax("compress", jpg.path, "--compression", "30", "--quality", "85").status == 64)
    #expect(try folder.pinax("compress", jpg.path, "--strip-metadata", "--remove-metadata").status == 64)
    #expect(
      try folder.pinax(
        "compress", jpg.path, "--same-format", folder.root.appendingPathComponent("nope").path
      ).status == 66)

    // --builtin-defaults with only --new-format replace defaults same-format to beside.
    let onlyNew = try folder.pinax(
      "compress", folder.images.path, "--builtin-defaults", "--new-format", "replace", "--format",
      "json")
    #expect(onlyNew.status == 0, "\(onlyNew.stderr)")
    let onlyNewDoc = try Self.jsonObject(onlyNew.stdout)
    let files = try #require(onlyNewDoc["files"] as? [[String: Any]])
    let jpgResult = try #require(files.first { ($0["source"] as? String) == jpg.path })
    let pngResult = try #require(files.first { ($0["source"] as? String) == png.path })
    #expect(jpgResult["replaced_original"] as? Bool == false)
    #expect(pngResult["replaced_original"] as? Bool == true)
    #expect(folder.names() == ["diagram.jpg", "photo-min.jpg", "photo.jpg"])

    // Redo accepts granular placement override (--out) and --convert jpeg.
    let runID = try #require(onlyNewDoc["run"] as? String)
    let redoOut = folder.root.appendingPathComponent("redo-out", isDirectory: true)
    try FileManager.default.createDirectory(at: redoOut, withIntermediateDirectories: true)
    let redo = try folder.pinax(
      "compress", "redo", runID, "--out", redoOut.path, "--convert", "jpeg", "--quality", "50",
      "--format", "json")
    #expect(redo.status == 0, "\(redo.stderr)")
    let redoOutputs = try FileManager.default.contentsOfDirectory(atPath: redoOut.path).sorted()
    #expect(redoOutputs == ["diagram.jpg", "photo.jpg"])

    // --convert png and --convert keep --no-adaptive work as expected.
    let flat = folder.root.appendingPathComponent("flat.png")
    let pngOut = folder.root.appendingPathComponent("png-out", isDirectory: true)
    try FileManager.default.createDirectory(at: pngOut, withIntermediateDirectories: true)
    try Self.flatPNG().write(to: flat)
    let convertPNG = try folder.pinax(
      "compress", flat.path, "--builtin-defaults", "--out", pngOut.path, "--convert", "png",
      "--keep-larger")
    #expect(convertPNG.status == 0, "\(convertPNG.stderr)")
    #expect(try FileManager.default.contentsOfDirectory(atPath: pngOut.path) == ["flat.png"])

    let keepNoAdaptive = try folder.pinax(
      "compress", flat.path, "--builtin-defaults", "--out", pngOut.path, "--convert", "keep",
      "--no-adaptive", "--keep-larger", "--format", "json")
    #expect(keepNoAdaptive.status == 0, "\(keepNoAdaptive.stderr)")
    let keepFiles = try #require(try Self.jsonObject(keepNoAdaptive.stdout)["files"] as? [[String: Any]])
    #expect(keepFiles.first?["output_format"] as? String == "image/png")
  }

  @Test("history ls, history show (with skipped and imported runs), and restore refusal on imported")
  func historyInspectAndImportedRuns() throws {
    let folder = try Folder()
    defer { folder.remove() }

    let fileA = folder.images.appendingPathComponent("a.jpg")
    let fileB = folder.images.appendingPathComponent("b.jpg")
    try Self.image(type: "public.jpeg").write(to: fileA)
    try Self.unshrinkableJPEG().write(to: fileB)

    let compress = try folder.pinax(
      "compress", folder.images.path, "--builtin-defaults", "--in-place", "--format", "json")
    #expect(compress.status == 0, "\(compress.stderr)")
    let runID = try #require(try Self.jsonObject(compress.stdout)["run"] as? String)

    // history ls (JSON and table)
    let lsJSON = try folder.pinax("compress", "history", "ls", "--format", "json")
    #expect(lsJSON.status == 0, "\(lsJSON.stderr)")
    let lsDoc = try Self.jsonObject(lsJSON.stdout)
    #expect(lsDoc["schema"] as? String == "pinax.compress.history.v1")
    let runs = try #require(lsDoc["runs"] as? [[String: Any]])
    #expect(runs.count == 1)
    #expect(runs[0]["run"] as? String == runID)
    #expect(runs[0]["source"] as? String == "command_line")
    #expect(runs[0]["files"] as? Int == 1)
    #expect(runs[0]["backups"] as? Int == 1)
    #expect(runs[0]["restorable"] as? Int == 1)
    #expect((runs[0]["originals_bytes"] as? Int64 ?? 0) > 0)
    #expect(runs[0]["imported"] as? Bool == false)

    let lsTable = try folder.pinax("compress", "history", "ls")
    #expect(lsTable.status == 0, "\(lsTable.stderr)")
    #expect(lsTable.stdout.contains("\(runID)\t"))
    #expect(lsTable.stdout.contains("\tcommand_line\t1 files\t1 restorable\t"))
    #expect(lsTable.stdout.contains("\tok"))

    // history show includes compressed entry and skipped unwritten entry.
    let show = try folder.pinax("compress", "history", "show", runID, "--format", "json")
    #expect(show.status == 0, "\(show.stderr)")
    let showDoc = try Self.jsonObject(show.stdout)
    #expect(showDoc["schema"] as? String == "pinax.compress.history-show.v1")
    #expect(showDoc["run"] as? String == runID)
    #expect(showDoc["imported"] as? Bool == false)
    #expect(showDoc["originals_on_another_mac"] as? Bool == false)
    let images = try #require(showDoc["images"] as? [[String: Any]])
    #expect(images.count == 2)
    #expect(images[0]["index"] as? Int == 0)
    #expect(images[0]["status"] as? String == "compressed")
    #expect(images[0]["reason"] is NSNull)
    #expect(images[0]["has_backup"] as? Bool == true)
    #expect(images[0]["can_restore"] as? Bool == true)
    #expect(images[0]["can_delete_backup"] as? Bool == false)
    #expect(images[1]["index"] is NSNull)
    #expect(images[1]["status"] as? String == "skipped")
    #expect(images[1]["reason"] as? String == "Not smaller")
    #expect(images[1]["can_restore"] as? Bool == false)

    // Imported run from another Mac.
    let store = LocalBackupStore(root: folder.originals)
    let sourceManifest = try store.manifest(of: runID)
    let importedRunID = "20250101-120000-beef"
    let importedManifest = LocalCompressManifest(
      runID: importedRunID,
      createdAt: Date(timeIntervalSince1970: 1_735_732_800),
      entries: sourceManifest.entries,
      source: .batchWindow)
    try store.importManifests([importedManifest])

    let lsAfterImport = try folder.pinax("compress", "history", "ls")
    #expect(lsAfterImport.stdout.contains("\(importedRunID)\t"))
    #expect(lsAfterImport.stdout.contains("\tanother_mac"))

    let showImported = try folder.pinax(
      "compress", "history", "show", importedRunID, "--format", "json")
    #expect(showImported.status == 0, "\(showImported.stderr)")
    let importedDoc = try Self.jsonObject(showImported.stdout)
    #expect(importedDoc["imported"] as? Bool == true)
    #expect(importedDoc["originals_on_another_mac"] as? Bool == true)
    let importedImages = try #require(importedDoc["images"] as? [[String: Any]])
    #expect(importedImages.first?["can_restore"] as? Bool == false)
    #expect(importedImages.first?["has_backup"] as? Bool == false)

    // Restoring or redoing an imported run is refused (exit 77).
    let refusedRestore = try folder.pinax("compress", "restore", importedRunID)
    #expect(refusedRestore.status == 77)
    let refusedRedo = try folder.pinax("compress", "redo", importedRunID)
    #expect(refusedRedo.status == 77)

    // Missing run exits 66.
    #expect(try folder.pinax("compress", "history", "show", "20261211-093828-a1b2").status == 66)
  }

  @Test("history rm safety (--confirm/--dry-run), modes, --index, --all, --older-than, and backups alias")
  func historyRemoveAndBackupsAlias() throws {
    let folder = try Folder()
    defer { folder.remove() }

    let fileA = folder.images.appendingPathComponent("a.jpg")
    let fileB = folder.images.appendingPathComponent("b.jpg")
    try Self.image(type: "public.jpeg").write(to: fileA)
    try Self.image(width: 640, height: 480, type: "public.jpeg").write(to: fileB)

    let first = try folder.pinax(
      "compress", folder.images.path, "--builtin-defaults", "--in-place", "--format", "json")
    #expect(first.status == 0, "\(first.stderr)")
    let run1 = try #require(try Self.jsonObject(first.stdout)["run"] as? String)

    // Without --confirm: prints plan and exits 77 without modifying disk.
    let refused = try folder.pinax("compress", "history", "rm", run1, "--format", "json")
    #expect(refused.status == 77)
    let refusedDoc = try Self.jsonObject(refused.stdout)
    #expect(refusedDoc["schema"] as? String == "pinax.compress.history-rm.v1")
    #expect(refusedDoc["dry_run"] as? Bool == true)
    #expect(refusedDoc["mode"] as? String == "delete")
    #expect(refusedDoc["removed"] as? [String] == [run1])

    // With --dry-run: prints same plan and exits 0 without modifying disk.
    let dry = try folder.pinax("compress", "history", "rm", run1, "--dry-run", "--format", "json")
    #expect(dry.status == 0, "\(dry.stderr)")
    let dryDoc = try Self.jsonObject(dry.stdout)
    #expect(dryDoc["dry_run"] as? Bool == true)
    #expect(dryDoc["removed"] as? [String] == [run1])

    // --index 0 --keep-record --confirm deletes backup 0 while keeping record.
    let store = LocalBackupStore(root: folder.originals)
    let backup0 = try #require(try store.manifest(of: run1).entries[0].backupPath)
    let backup1 = try #require(try store.manifest(of: run1).entries[1].backupPath)
    let keepRecordIdx = try folder.pinax(
      "compress", "history", "rm", run1, "--index", "0", "--keep-record", "--confirm", "--format",
      "json")
    #expect(keepRecordIdx.status == 0, "\(keepRecordIdx.stderr)")
    let keepRecordDoc = try Self.jsonObject(keepRecordIdx.stdout)
    #expect(keepRecordDoc["mode"] as? String == "keep_record")
    #expect(keepRecordDoc["dry_run"] as? Bool == false)
    #expect(keepRecordDoc["indices"] as? [Int] == [0])
    #expect(!FileManager.default.fileExists(atPath: backup0))
    #expect(FileManager.default.fileExists(atPath: backup1))

    // --index 1 --record-only --confirm hides entry 1 from history while keeping backup 1.
    let recordOnlyIdx = try folder.pinax(
      "compress", "history", "rm", run1, "--index", "1", "--record-only", "--confirm")
    #expect(recordOnlyIdx.status == 0, "\(recordOnlyIdx.stderr)")
    #expect(FileManager.default.fileExists(atPath: backup1))
    let showAfterRecordOnly = try folder.pinax(
      "compress", "history", "show", run1, "--format", "json")
    let remainingImages = try #require(
      try Self.jsonObject(showAfterRecordOnly.stdout)["images"] as? [[String: Any]])
    #expect(remainingImages.count == 1)
    #expect(remainingImages[0]["index"] as? Int == 0)

    // --trash --confirm moves remaining backup to isolated trash and deletes the run.
    let trashOptions = try CompressHistoryRemoveOptions.parse([
      run1, "--trash", "--confirm", "--format", "json",
    ])
    let trashReport = try CompressHistoryRemoveOperations.perform(
      options: trashOptions,
      store: store,
      trash: { url in
        try FileManager.default.moveItem(
          at: url,
          to: folder.trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
      })
    #expect(trashReport.failure == nil)
    #expect(!FileManager.default.fileExists(atPath: backup1))
    #expect((try FileManager.default.contentsOfDirectory(atPath: folder.trash.path)).count == 1)
    #expect(try folder.pinax("compress", "history", "ls").stdout.contains("No compress runs"))

    // --older-than without --keep-record deletes entire runs (including manifest).
    let fileC = folder.images.appendingPathComponent("c.jpg")
    try Self.image(type: "public.jpeg").write(to: fileC)
    let second = try folder.pinax(
      "compress", fileC.path, "--builtin-defaults", "--in-place", "--format", "json")
    let run2 = try #require(try Self.jsonObject(second.stdout)["run"] as? String)

    // Keep-record with --older-than 0m removes originals but keeps manifest in history ls.
    let keepOld = try folder.pinax(
      "compress", "history", "rm", "--older-than", "0m", "--keep-record", "--confirm", "--format",
      "json")
    #expect(keepOld.status == 0, "\(keepOld.stderr)")
    #expect(try Self.jsonObject(keepOld.stdout)["removed"] as? [String] == [run2])
    let lsAfterKeep = try folder.pinax("compress", "history", "ls")
    #expect(lsAfterKeep.stdout.contains("originals_deleted"))

    // Without --keep-record, --older-than 0m deletes the entire run including manifest.
    let removeOld = try folder.pinax(
      "compress", "history", "rm", "--older-than", "0m", "--confirm", "--format", "json")
    #expect(removeOld.status == 0, "\(removeOld.stderr)")
    #expect(try Self.jsonObject(removeOld.stdout)["removed"] as? [String] == [run2])
    #expect(try folder.pinax("compress", "history", "ls").stdout.contains("No compress runs"))

    // backups alias compatibility and --all --confirm.
    let fileD = folder.images.appendingPathComponent("d.jpg")
    try Self.image(type: "public.jpeg").write(to: fileD)
    _ = try folder.pinax("compress", fileD.path, "--builtin-defaults", "--in-place")
    let backupsLS = try folder.pinax("compress", "backups", "ls", "--format", "json")
    #expect(backupsLS.status == 0, "\(backupsLS.stderr)")
    let backupsDoc = try Self.jsonObject(backupsLS.stdout)
    #expect(backupsDoc["schema"] as? String == "pinax.compress.history.v1")
    #expect((backupsDoc["runs"] as? [Any])?.count == 1)

    #expect(try folder.pinax("compress", "backups", "rm", "--all").status == 77)
    let backupsRM = try folder.pinax(
      "compress", "backups", "rm", "--all", "--confirm", "--format", "json")
    #expect(backupsRM.status == 0, "\(backupsRM.stderr)")
    #expect(backupsRM.stdout.contains("pinax.compress.history-rm.v1"))
    #expect(try folder.pinax("compress", "backups", "ls").stdout.contains("No compress runs"))

    // Validation errors on history rm.
    #expect(try folder.pinax("compress", "history", "rm").status == 64)
    #expect(try folder.pinax("compress", "history", "rm", "--all", "--older-than", "7d").status == 64)
    #expect(try folder.pinax("compress", "history", "rm", "--all", "--index", "0").status == 64)
    #expect(
      try folder.pinax("compress", "history", "rm", "20261211-093828-a1b2", "--record-only", "--trash")
        .status == 64)
  }

  @Test("history prune follows Settings and supports --dry-run and CLI overrides")
  func historyPrune() throws {
    let folder = try Folder()
    defer { folder.remove() }

    let fileA = folder.images.appendingPathComponent("a.jpg")
    try Self.image(type: "public.jpeg").write(to: fileA)
    let first = try folder.pinax(
      "compress", fileA.path, "--builtin-defaults", "--in-place", "--format", "json")
    let runID = try #require(try Self.jsonObject(first.stdout)["run"] as? String)

    // With default 7d retention in Settings, dry-run and apply find nothing to prune.
    let dryRecent = try folder.pinax("compress", "history", "prune", "--dry-run", "--format", "json")
    #expect(dryRecent.status == 0, "\(dryRecent.stderr)")
    let dryDoc = try Self.jsonObject(dryRecent.stdout)
    #expect(dryDoc["schema"] as? String == "pinax.compress.history-prune.v1")
    #expect(dryDoc["dry_run"] as? Bool == true)
    #expect(dryDoc["older_than_seconds"] as? Int == 7 * 86_400)
    #expect(dryDoc["keep_history"] as? String == "90d")
    #expect(dryDoc["pruned"] as? [String] == [])

    // Configure Settings retentionDays = 1 and historyRetention = with_originals,
    // and override --older-than 0m on CLI with --dry-run first.
    folder.defaults.set(1, forKey: LocalCompressDefaults.Keys.retentionDays)
    folder.defaults.set(
      LocalHistoryRetention.withOriginals.rawValue,
      forKey: LocalCompressDefaults.Keys.historyRetention)

    let dryNow = try folder.pinax(
      "compress", "history", "prune", "--older-than", "0m", "--dry-run", "--format", "json")
    #expect(dryNow.status == 0, "\(dryNow.stderr)")
    let dryNowDoc = try Self.jsonObject(dryNow.stdout)
    #expect(dryNowDoc["keep_history"] as? String == "with-originals")
    #expect(dryNowDoc["pruned"] as? [String] == [runID])
    // Dry-run left disk untouched.
    let lsAfterDry = try folder.pinax("compress", "history", "ls", "--format", "json")
    #expect((try Self.jsonObject(lsAfterDry.stdout)["runs"] as? [Any])?.count == 1)

    // Without --dry-run, prune deletes the run according to Settings' with_originals retention.
    let applied = try folder.pinax(
      "compress", "history", "prune", "--older-than", "0m", "--format", "json")
    #expect(applied.status == 0, "\(applied.stderr)")
    let appliedDoc = try Self.jsonObject(applied.stdout)
    #expect(appliedDoc["dry_run"] as? Bool == false)
    #expect(appliedDoc["pruned"] as? [String] == [runID])
    #expect(try folder.pinax("compress", "history", "ls").stdout.contains("No compress runs"))
  }

  @Test("Default removesMetadata strips EXIF unless --keep-metadata is given, and --compression normal/aggressive")
  func defaultMetadataAndCompressionStrength() throws {
    let folder = try Folder()
    defer { folder.remove() }

    let source = folder.images.appendingPathComponent("exif.jpg")
    try Self.image(type: "public.jpeg", withEXIF: true).write(to: source)

    let defaultOut = folder.root.appendingPathComponent("default-out", isDirectory: true)
    let keptOut = folder.root.appendingPathComponent("kept-out", isDirectory: true)
    let aggressiveOut = folder.root.appendingPathComponent("aggressive-out", isDirectory: true)
    for dir in [defaultOut, keptOut, aggressiveOut] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    let stripped = try folder.pinax(
      "compress", source.path, "--builtin-defaults", "--out", defaultOut.path,
      "--compression", "normal")
    #expect(stripped.status == 0, "\(stripped.stderr)")
    #expect(!Self.hasEXIFUserComment(at: defaultOut.appendingPathComponent("exif.jpg")))

    let kept = try folder.pinax(
      "compress", source.path, "--builtin-defaults", "--out", keptOut.path, "--keep-metadata")
    #expect(kept.status == 0, "\(kept.stderr)")
    #expect(Self.hasEXIFUserComment(at: keptOut.appendingPathComponent("exif.jpg")))

    let aggressive = try folder.pinax(
      "compress", source.path, "--builtin-defaults", "--out", aggressiveOut.path,
      "--compression", "aggressive")
    #expect(aggressive.status == 0, "\(aggressive.stderr)")
    let normalSize = try Data(contentsOf: defaultOut.appendingPathComponent("exif.jpg")).count
    let aggressiveSize = try Data(contentsOf: aggressiveOut.appendingPathComponent("exif.jpg")).count
    #expect(aggressiveSize < normalSize)
  }

  @Test("WebP output via --convert webp and --output webp", .enabled(if: hasCwebp))
  func webpOutput() throws {
    let folder = try Folder()
    defer { folder.remove() }

    let photo = folder.images.appendingPathComponent("photo.jpg")
    try Self.image(type: "public.jpeg").write(to: photo)

    let convertOut = folder.root.appendingPathComponent("convert-webp", isDirectory: true)
    let outputOut = folder.root.appendingPathComponent("output-webp", isDirectory: true)
    try FileManager.default.createDirectory(at: convertOut, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outputOut, withIntermediateDirectories: true)

    let viaConvert = try folder.pinax(
      "compress", photo.path, "--builtin-defaults", "--out", convertOut.path,
      "--convert", "webp", "--format", "json")
    #expect(viaConvert.status == 0, "\(viaConvert.stderr)")
    let convertFiles = try #require(try Self.jsonObject(viaConvert.stdout)["files"] as? [[String: Any]])
    #expect(convertFiles.first?["outcome"] as? String == "compressed")
    #expect(convertFiles.first?["output_format"] as? String == "image/webp")
    #expect(try FileManager.default.contentsOfDirectory(atPath: convertOut.path) == ["photo.webp"])

    let viaOutput = try folder.pinax(
      "compress", photo.path, "--builtin-defaults", "--out", outputOut.path,
      "--output", "webp", "--format", "json")
    #expect(viaOutput.status == 0, "\(viaOutput.stderr)")
    let outputFiles = try #require(try Self.jsonObject(viaOutput.stdout)["files"] as? [[String: Any]])
    #expect(outputFiles.first?["outcome"] as? String == "compressed")
    #expect(outputFiles.first?["output_format"] as? String == "image/webp")
    #expect(try FileManager.default.contentsOfDirectory(atPath: outputOut.path) == ["photo.webp"])
  }
}
