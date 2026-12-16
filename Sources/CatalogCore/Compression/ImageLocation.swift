import Foundation
import ImageIO

public enum ImageLocationError: LocalizedError, Equatable {
  /// The place the image was taken could not be taken out, or its absence
  /// could not be confirmed.
  case notRemoved

  public var errorDescription: String? { "Couldn’t remove the location from this image." }
}

/// Takes the GPS position out of an image without encoding it again.
///
/// The EXIF and XMP fields are blanked where they are, so the file keeps its
/// length and everything else in it: pixels, dates, orientation, colour
/// profile, and the gain map or depth data other parts of the file point to.
/// ImageIO's own option for this drops all of a JPEG's metadata, its
/// orientation included, and leaves other formats as they were.
public enum ImageLocation {
  /// `data` without its GPS position; `data` itself when it has none.
  /// Throws when one is left, or when the image cannot be read to tell.
  public static func removed(from data: Data) throws -> Data {
    guard try hasLocation(data) else { return data }
    var bytes = [UInt8](data)
    for start in exifStarts(in: bytes) { blankGPS(in: &bytes, tiff: start) }
    blankXMP(in: &bytes)
    if bytes.starts(with: pngSignature) { refreshPNGChecksums(&bytes) }
    let result = Data(bytes)
    guard try !hasLocation(result) else { throw ImageLocationError.notRemoved }
    return result
  }

  /// Whether ImageIO finds a GPS position in any of the file's images.
  public static func hasLocation(_ data: Data) throws -> Bool {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options),
      CGImageSourceGetCount(source) > 0
    else { throw ImageLocationError.notRemoved }
    for index in 0..<CGImageSourceGetCount(source) {
      guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options)
        as? [CFString: Any]
      else { throw ImageLocationError.notRemoved }
      if let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any], !gps.isEmpty {
        return true
      }
      if let metadata = CGImageSourceCopyMetadataAtIndex(source, index, options),
        let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag],
        tags.contains(where: {
          (CGImageMetadataTagCopyName($0) as String?)?.hasPrefix("GPS") == true
        })
      {
        return true
      }
    }
    return false
  }

  // MARK: EXIF

  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
  private static let gpsTag = 0x8825
  /// Bytes per value of each TIFF field type, by its number.
  private static let typeSizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8]

  /// Where each TIFF structure begins: the file itself, a PNG's `eXIf`
  /// chunk, or after the `Exif` mark JPEG, HEIC and WebP files use.
  private static func exifStarts(in bytes: [UInt8]) -> [Int] {
    if isTIFF(bytes, at: 0) { return [0] }
    if bytes.starts(with: pngSignature) {
      return pngChunks(bytes).filter { $0.type == Array("eXIf".utf8) && isTIFF(bytes, at: $0.start) }
        .map(\.start)
    }
    return ranges(of: Array("Exif\0\0".utf8), in: bytes).map(\.upperBound)
      .filter { isTIFF(bytes, at: $0) }
  }

  private static func isTIFF(_ bytes: [UInt8], at start: Int) -> Bool {
    guard start >= 0, start + 8 <= bytes.count else { return false }
    let mark = Array(bytes[start..<start + 4])
    return mark == [0x49, 0x49, 0x2a, 0] || mark == [0x4d, 0x4d, 0, 0x2a]
  }

  /// Zeroes the GPS directory and its values, and drops the entry that
  /// points to it, in the TIFF structure at `tiff`.
  private static func blankGPS(in bytes: inout [UInt8], tiff: Int) {
    let little = bytes[tiff] == 0x49
    func number(_ offset: Int, _ length: Int) -> Int? {
      guard offset >= tiff, offset + length <= bytes.count else { return nil }
      let field = bytes[offset..<offset + length]
      return (little ? Array(field.reversed()) : Array(field)).reduce(0) { $0 << 8 | Int($1) }
    }
    func zero(_ offset: Int, _ length: Int) {
      guard offset >= tiff, length >= 0, offset + length <= bytes.count else { return }
      for index in offset..<offset + length { bytes[index] = 0 }
    }
    var next = number(tiff + 4, 4)
    var seen = Set<Int>()
    while let directory = next, directory > 0, seen.insert(directory).inserted,
      let count = number(tiff + directory, 2)
    {
      let first = tiff + directory + 2
      guard let after = number(first + count * 12, 4) else { return }
      next = after
      guard let entry = (0..<count).map({ first + $0 * 12 }).first(where: { number($0, 2) == gpsTag }),
        let gps = number(entry + 8, 4)
      else { continue }
      if let fields = number(tiff + gps, 2), tiff + gps + 2 + fields * 12 <= bytes.count {
        for field in (0..<fields).map({ tiff + gps + 2 + $0 * 12 }) {
          let type = number(field + 2, 2) ?? 0
          let size = (typeSizes.indices.contains(type) ? typeSizes[type] : 0) * (number(field + 4, 4) ?? 0)
          if size > 4, let value = number(field + 8, 4) { zero(tiff + value, size) }
        }
        zero(tiff + gps, 2 + fields * 12)
      }
      // The later entries and the next directory's offset move up one.
      let end = first + count * 12 + 4
      bytes.replaceSubrange(entry..<end - 12, with: Array(bytes[entry + 12..<end]))
      zero(end - 12, 12)
      let left = count - 1
      let (low, high) = (UInt8(left & 0xff), UInt8(left >> 8))
      bytes[first - 2] = little ? low : high
      bytes[first - 1] = little ? high : low
    }
  }

  // MARK: XMP

  /// Puts spaces over `exif:GPS…="…"` attributes and `<exif:GPS…>…</…>`
  /// elements, so each packet keeps its length.
  private static func blankXMP(in bytes: inout [UInt8]) {
    let name = Array("exif:GPS".utf8)
    let space = UInt8(ascii: " ")
    for range in ranges(of: name, in: bytes) where bytes[range.lowerBound] != space {
      let start = range.lowerBound
      var end = range.upperBound
      let isName: (UInt8) -> Bool = {
        ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5a) || ($0 >= 0x61 && $0 <= 0x7a)
      }
      while end < bytes.count, isName(bytes[end]) { end += 1 }
      if start > 0, bytes[start - 1] == UInt8(ascii: "<") {
        let close = Array("</".utf8) + bytes[start..<end] + Array(">".utf8)
        guard let last = firstRange(of: close, in: bytes, from: end) else { continue }
        for index in start - 1..<last.upperBound { bytes[index] = space }
      } else {
        while end < bytes.count, [0x20, 0x09, 0x0a, 0x0d, 0x3d].contains(bytes[end]) { end += 1 }
        guard end < bytes.count, bytes[end] == 0x22 || bytes[end] == 0x27,
          let last = bytes[(end + 1)...].firstIndex(of: bytes[end])
        else { continue }
        for index in start...last { bytes[index] = space }
      }
    }
  }

  // MARK: Bytes

  private static func firstRange(of pattern: [UInt8], in bytes: [UInt8], from: Int) -> Range<Int>? {
    bytes.withUnsafeBytes { buffer -> Range<Int>? in
      guard from < buffer.count,
        let found = pattern.withUnsafeBytes({
          memmem(buffer.baseAddress! + from, buffer.count - from, $0.baseAddress!, $0.count)
        })
      else { return nil }
      let start = UnsafeRawPointer(found) - buffer.baseAddress!
      return start..<start + pattern.count
    }
  }

  private static func ranges(of pattern: [UInt8], in bytes: [UInt8]) -> [Range<Int>] {
    var found: [Range<Int>] = []
    var from = 0
    while let range = firstRange(of: pattern, in: bytes, from: from) {
      found.append(range)
      from = range.upperBound
    }
    return found
  }

  // MARK: PNG

  private static func pngChunks(_ bytes: [UInt8]) -> [(type: [UInt8], start: Int, length: Int)] {
    var chunks: [(type: [UInt8], start: Int, length: Int)] = []
    var offset = pngSignature.count
    while offset + 12 <= bytes.count {
      let length = bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
      guard offset + 12 + length <= bytes.count else { break }
      chunks.append((Array(bytes[offset + 4..<offset + 8]), offset + 8, length))
      offset += 12 + length
    }
    return chunks
  }

  /// The metadata chunks' checksums, for the bytes they hold now.
  private static func refreshPNGChecksums(_ bytes: inout [UInt8]) {
    let metadata = [Array("eXIf".utf8), Array("iTXt".utf8)]
    for chunk in pngChunks(bytes) where metadata.contains(chunk.type) {
      var crc: UInt32 = 0xffff_ffff
      for byte in bytes[chunk.start - 4..<chunk.start + chunk.length] {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
      }
      crc ^= 0xffff_ffff
      for index in 0..<4 {
        bytes[chunk.start + chunk.length + index] = UInt8(truncatingIfNeeded: crc >> (24 - 8 * index))
      }
    }
  }
}
