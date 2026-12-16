import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import CatalogCore

/// Taking the GPS position out of an image without encoding it again.
@Suite struct ImageLocationTests {
  private static let types: [UTType] = [.jpeg, .png, .tiff, .heic]

  @Test("GPS goes; pixels, length, dates, orientation and profile stay", arguments: types)
  func removesOnlyLocation(type: UTType) throws {
    let source = try Self.image(type, located: true)
    #expect(try ImageLocation.hasLocation(source))
    let result = try ImageLocation.removed(from: source)
    #expect(try !ImageLocation.hasLocation(result))
    #expect(result.count == source.count)
    let pixels = try #require(CompressionFixtures.decoded(source)?.dataProvider?.data as Data?)
    #expect(CompressionFixtures.decoded(result)?.dataProvider?.data as Data? == pixels)

    let before = CompressionFixtures.properties(of: source)
    let after = CompressionFixtures.properties(of: result)
    #expect(after[kCGImagePropertyOrientation] as? Int == 6)
    #expect(after[kCGImagePropertyProfileName] as? String == "Display P3")
    for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary] {
      #expect(after[key] as? NSDictionary == before[key] as? NSDictionary)
    }
    // Not only unlinked: the coordinates' bytes are gone too.
    #expect(try ImageLocation.removed(from: result) == result)
  }

  @Test("GPS in XMP goes as well, as attributes and as elements")
  func removesXMP() throws {
    let packet = """
      <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF \
      xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" \
      xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" \
      xmp:CreatorTool="Cam" exif:GPSLatitude="51,30.0N"><exif:GPSLongitude>0,7.2W</exif:GPSLongitude>\
      </rdf:Description></rdf:RDF></x:xmpmeta>
      """
    let body = Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data(packet.utf8)
    var source = try Self.image(.jpeg, located: false)
    let segment =
      Data([0xff, 0xe1, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 0xff)]) + body
    source.insert(contentsOf: segment, at: 2)
    #expect(try ImageLocation.hasLocation(source))
    let result = try ImageLocation.removed(from: source)
    #expect(try !ImageLocation.hasLocation(result))
    #expect(result.range(of: Data("51,30.0N".utf8)) == nil)
    #expect(result.range(of: Data("0,7.2W".utf8)) == nil)
    #expect(result.range(of: Data("xmp:CreatorTool=\"Cam\"".utf8)) != nil)
  }

  @Test("An image without GPS is returned as it is; one that cannot be read throws")
  func edges() throws {
    let plain = try Self.image(.jpeg, located: false)
    #expect(try ImageLocation.removed(from: plain) == plain)
    #expect(throws: ImageLocationError.notRemoved) {
      _ = try ImageLocation.removed(from: Data("not an image".utf8))
    }
  }

  @Test("An original goes up without its GPS only when asked; a failure sends nothing")
  func uploads() async throws {
    let fixture = try CompressionFixture()
    defer { fixture.remove() }
    let source = try Self.image(.jpeg, located: true)
    let url = try fixture.write(source, as: "photo.jpg")
    let pipeline = fixture.pipeline()

    let prepared = try await pipeline.prepare(fileURL: url)
    let outcome = try await pipeline.upload(prepared, useOriginal: false, removesLocation: true)
    let sent = try #require(fixture.uploader.requests.first)
    #expect(try !ImageLocation.hasLocation(sent.data))
    #expect(outcome.sha256 == Hashing.sha256(of: sent.data))
    #expect(outcome.sha256 != Hashing.sha256(of: source))
    // The file on disk is not touched, and the same photo is found again.
    #expect(try Data(contentsOf: url) == source)
    let again = try await pipeline.upload(
      try await pipeline.prepare(fileURL: url), useOriginal: false, removesLocation: true)
    #expect(again.deduplicated)
    #expect(fixture.uploader.requests.count == 1)

    let unreadable = try fixture.write(Data([0xff, 0xd8, 0xff, 0xe0, 0, 1, 2]), as: "broken.jpg")
    let broken = try await pipeline.prepare(fileURL: unreadable)
    await #expect(throws: ImageLocationError.notRemoved) {
      _ = try await pipeline.upload(broken, useOriginal: false, removesLocation: true)
    }
    #expect(fixture.uploader.requests.count == 1)

    _ = try await pipeline.upload(prepared, useOriginal: false)
    #expect(fixture.uploader.requests.last?.data == source)
  }

  private static func image(_ type: UTType, located: Bool) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.displayP3)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    for row in 0..<48 {
      context.setFillColor(red: CGFloat(row) / 48, green: 0.3, blue: 0.6, alpha: 1)
      context.fill(CGRect(x: 0, y: row, width: 64, height: 1))
    }
    var properties: [CFString: Any] = [
      kCGImagePropertyOrientation: 6,
      kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifDateTimeOriginal: "2024:01:02 03:04:05",
        kCGImagePropertyExifSubsecTimeOriginal: "123",
      ],
      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Cam"],
    ]
    if located {
      properties[kCGImagePropertyGPSDictionary] = [
        kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 0.12, kCGImagePropertyGPSLongitudeRef: "W",
      ]
    }
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      destination, try #require(context.makeImage()), properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
  }
}
