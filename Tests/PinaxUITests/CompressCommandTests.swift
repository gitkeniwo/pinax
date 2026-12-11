import CatalogCore
import CoreGraphics
import Foundation
import ImageIO
import Testing

/// `pinax compress`, run as a process on images in a temporary folder, with
/// its backups in that folder too.
@Suite("Compress command")
struct CompressCommandTests {
  private struct Folder {
    let root: URL
    let images: URL
    let originals: URL

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appendingPathComponent("pinax-compress-cli-\(UUID().uuidString)", isDirectory: true)
      images = root.appendingPathComponent("images", isDirectory: true)
      originals = root.appendingPathComponent("Originals", isDirectory: true)
      try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
    }

    func pinax(_ arguments: String...) throws -> CLIProcess.Result {
      try CLIProcess.run(
        arguments, in: root, environment: ["PINAX_ORIGINALS_DIR": originals.path])
    }

    func names() -> [String] {
      ((try? FileManager.default.contentsOfDirectory(atPath: images.path)) ?? []).sorted()
    }
  }

  /// A noisy gradient saved at full quality, so a copy at 85 is much smaller.
  private static func image(width: Int = 800, height: Int = 600, type: String) throws -> Data {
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
    CGImageDestinationAddImage(
      destination, try #require(context.makeImage()),
      [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private static func lines(_ stdout: String) throws -> [[String: Any]] {
    try stdout.split(separator: "\n").map {
      try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
  }

  @Test("In place, again (skipped), redo, then restore: the original comes back byte for byte")
  func inPlaceRoundTrip() throws {
    let folder = try Folder()
    defer { try? FileManager.default.removeItem(at: folder.root) }
    let original = try Self.image(type: "public.jpeg")
    let file = folder.images.appendingPathComponent("IMG_2817.jpg")
    try original.write(to: file)

    let first = try folder.pinax("compress", folder.images.path, "--in-place", "--format", "json")
    #expect(first.status == 0, "\(first.stderr)")
    let lines = try Self.lines(first.stdout)
    #expect(lines.first?["schema"] as? String == "pinax.compress.file.v1")
    #expect(lines.first?["outcome"] as? String == "compressed")
    #expect(lines.first?["replaced_original"] as? Bool == true)
    #expect(lines.last?["schema"] as? String == "pinax.compress.summary.v1")
    let run = try #require(lines.last?["run"] as? String)
    let compressed = try Data(contentsOf: file)
    #expect(compressed.count < original.count)

    let again = try folder.pinax("compress", file.path, "--in-place", "--format", "json")
    #expect(again.status == 0)
    #expect(try Self.lines(again.stdout).first?["reason"] as? String == "already_compressed")

    let redo = try folder.pinax("compress", "redo", run, "--quality", "50", "--format", "json")
    #expect(redo.status == 0, "\(redo.stderr)")
    #expect(try Data(contentsOf: file).count < compressed.count)

    let restore = try folder.pinax("compress", "restore", run, "--format", "json")
    #expect(restore.status == 0, "\(restore.stderr)")
    #expect(restore.stdout.contains("pinax.compress.restore.v1"))
    #expect(try Data(contentsOf: file) == original)
    #expect(folder.names() == ["IMG_2817.jpg"])
  }

  @Test("--next-to converts a PNG beside it and leaves the PNG; --dry-run writes nothing")
  func nextToAndDryRun() throws {
    let folder = try Folder()
    defer { try? FileManager.default.removeItem(at: folder.root) }
    let png = try Self.image(type: "public.png")
    try png.write(to: folder.images.appendingPathComponent("trail-map.png"))

    let dry = try folder.pinax("compress", folder.images.path, "--dry-run")
    #expect(dry.status == 0)
    #expect(folder.names() == ["trail-map.png"])
    #expect(!FileManager.default.fileExists(atPath: folder.originals.path))

    let result = try folder.pinax("compress", folder.images.path, "--next-to")
    #expect(result.status == 0, "\(result.stderr)")
    #expect(folder.names() == ["trail-map.jpg", "trail-map.png"])
    #expect(try Data(contentsOf: folder.images.appendingPathComponent("trail-map.png")) == png)
  }

  @Test("--out writes copies into a folder")
  func outFolder() throws {
    let folder = try Folder()
    defer { try? FileManager.default.removeItem(at: folder.root) }
    let out = folder.root.appendingPathComponent("out", isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try Self.image(type: "public.jpeg").write(to: folder.images.appendingPathComponent("a.jpg"))
    let result = try folder.pinax("compress", folder.images.path, "--out", out.path)
    #expect(result.status == 0, "\(result.stderr)")
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == ["a.jpg"])
  }

  @Test("No placement is a usage error; an unknown run is not found; a changed copy is refused")
  func exitStatuses() throws {
    let folder = try Folder()
    defer { try? FileManager.default.removeItem(at: folder.root) }
    let file = folder.images.appendingPathComponent("a.jpg")
    try Self.image(type: "public.jpeg").write(to: file)

    #expect(try folder.pinax("compress", file.path).status == 64)
    #expect(try folder.pinax("compress", "restore", "20261211-093828-a1b2").status == 66)
    #expect(try folder.pinax("compress", "backups", "rm").status == 64)

    let first = try folder.pinax("compress", file.path, "--in-place", "--format", "json")
    let run = try #require(try Self.lines(first.stdout).last?["run"] as? String)
    try Data("edited".utf8).write(to: file)
    let restore = try folder.pinax("compress", "restore", run)
    #expect(restore.status == 77)
    #expect(try Data(contentsOf: file) == Data("edited".utf8))
  }

  @Test("backups ls lists runs; rm --older-than deletes the old ones")
  func backups() throws {
    let folder = try Folder()
    defer { try? FileManager.default.removeItem(at: folder.root) }
    try Self.image(type: "public.jpeg").write(to: folder.images.appendingPathComponent("a.jpg"))
    _ = try folder.pinax("compress", folder.images.path, "--in-place")

    let list = try folder.pinax("compress", "backups", "ls", "--format", "json")
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(list.stdout.utf8)) as? [String: Any])
    #expect(document["schema"] as? String == "pinax.compress.backups.v1")
    #expect((document["runs"] as? [Any])?.count == 1)

    let keep = try folder.pinax("compress", "backups", "rm", "--older-than", "7d")
    #expect(keep.stdout.contains("No runs deleted"))
    let remove = try folder.pinax(
      "compress", "backups", "rm", "--older-than", "0m", "--format", "json")
    #expect(remove.stdout.contains("pinax.compress.backups-rm.v1"))
    #expect(try folder.pinax("compress", "backups", "ls").stdout.contains("No compress runs"))
  }
}
