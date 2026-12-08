import Foundation
import zlib

/// Writes an `IndexedImage` as a PNG with color type 3 (palette).
///
/// The chunks are IHDR, a color profile (`sRGB` for sRGB, otherwise `iCCP`
/// with the source's profile), any metadata chunks given (`eXIf`, `iTXt`), PLTE, `tRNS` when any
/// entry is translucent, IDAT and IEND. The bit depth is the smallest of 1,
/// 2, 4 and 8 that holds the palette. Pixel data is deflated with the
/// system zlib at its highest level, once with no row filters and once
/// with a filter chosen per row; the smaller wins.
enum IndexedPNGWriter {
  enum ColorProfile: Equatable {
    case sRGB
    case icc(Data)
  }

  static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  /// A chunk copied as it is, such as `eXIf`.
  struct Chunk: Equatable {
    let type: String
    let data: Data
  }

  static func encode(
    _ image: IndexedImage, profile: ColorProfile?, metadata: [Chunk] = []
  ) -> Data? {
    guard image.width > 0, image.height > 0, !image.palette.isEmpty,
      image.palette.count <= 256, image.indices.count == image.width * image.height
    else { return nil }

    let bitDepth: Int
    switch image.palette.count {
    case ...2: bitDepth = 1
    case ...4: bitDepth = 2
    case ...16: bitDepth = 4
    default: bitDepth = 8
    }

    var output = Data(signature)

    var header = Data()
    header.appendBigEndian(UInt32(image.width))
    header.appendBigEndian(UInt32(image.height))
    header.append(contentsOf: [UInt8(bitDepth), 3, 0, 0, 0])
    appendChunk("IHDR", header, to: &output)

    switch profile {
    case .sRGB:
      // Rendering intent 0, perceptual, as ImageIO writes it.
      appendChunk("sRGB", Data([0]), to: &output)
    case .icc(let profileData):
      if let compressed = deflate(profileData) {
        var chunk = Data("ICC Profile".utf8)
        chunk.append(contentsOf: [0, 0])
        chunk.append(compressed)
        appendChunk("iCCP", chunk, to: &output)
      }
    case nil:
      break
    }

    for chunk in metadata {
      appendChunk(chunk.type, chunk.data, to: &output)
    }

    var plte = Data(capacity: image.palette.count * 3)
    for color in image.palette {
      plte.append(contentsOf: [color.r, color.g, color.b])
    }
    appendChunk("PLTE", plte, to: &output)

    let translucent = image.palette.prefix { $0.a < 255 }
    if !translucent.isEmpty {
      appendChunk("tRNS", Data(translucent.map(\.a)), to: &output)
    }

    let rows = packedRows(image, bitDepth: bitDepth)
    let rowBytes = (image.width * bitDepth + 7) / 8
    let candidates = [
      filtered(rows, rowBytes: rowBytes, height: image.height, bytesPerPixel: 1, adaptive: false),
      filtered(rows, rowBytes: rowBytes, height: image.height, bytesPerPixel: 1, adaptive: true),
    ].compactMap { deflate($0) }
    guard let idat = candidates.min(by: { $0.count < $1.count }) else { return nil }
    appendChunk("IDAT", idat, to: &output)
    appendChunk("IEND", Data(), to: &output)
    return output
  }

  // MARK: - Rows

  /// The indices packed to `bitDepth`, `rowBytes` per row, without filter bytes.
  static func packedRows(_ image: IndexedImage, bitDepth: Int) -> [UInt8] {
    let width = image.width
    let rowBytes = (width * bitDepth + 7) / 8
    if bitDepth == 8 { return image.indices }
    var packed = [UInt8](repeating: 0, count: rowBytes * image.height)
    let perByte = 8 / bitDepth
    for y in 0..<image.height {
      for x in 0..<width {
        let value = image.indices[y * width + x]
        let shift = 8 - bitDepth * (x % perByte + 1)
        packed[y * rowBytes + x / perByte] |= value << UInt8(shift)
      }
    }
    return packed
  }

  /// Rows with a filter byte in front of each: all filter 0, or per row the
  /// filter with the smallest sum of absolute (signed) differences.
  static func filtered(
    _ rows: [UInt8], rowBytes: Int, height: Int, bytesPerPixel: Int, adaptive: Bool
  ) -> [UInt8] {
    var output = [UInt8]()
    output.reserveCapacity((rowBytes + 1) * height)
    if !adaptive {
      for y in 0..<height {
        output.append(0)
        output.append(contentsOf: rows[(y * rowBytes)..<((y + 1) * rowBytes)])
      }
      return output
    }
    var candidate = [UInt8](repeating: 0, count: rowBytes)
    var best = [UInt8](repeating: 0, count: rowBytes)
    rows.withUnsafeBufferPointer { data in
      for y in 0..<height {
        let row = y * rowBytes
        let above = row - rowBytes
        var bestFilter: UInt8 = 0
        var bestScore = Int.max
        for filter in UInt8(0)...4 {
          var score = 0
          for i in 0..<rowBytes {
            let x = Int(data[row + i])
            let a = i >= bytesPerPixel ? Int(data[row + i - bytesPerPixel]) : 0
            let b = y > 0 ? Int(data[above + i]) : 0
            let c = (y > 0 && i >= bytesPerPixel) ? Int(data[above + i - bytesPerPixel]) : 0
            let predicted: Int
            switch filter {
            case 0: predicted = 0
            case 1: predicted = a
            case 2: predicted = b
            case 3: predicted = (a + b) / 2
            default: predicted = paeth(a, b, c)
            }
            let value = UInt8(truncatingIfNeeded: x - predicted)
            candidate[i] = value
            score += value < 128 ? Int(value) : 256 - Int(value)
          }
          if score < bestScore {
            bestScore = score
            bestFilter = filter
            swap(&best, &candidate)
          }
        }
        output.append(bestFilter)
        output.append(contentsOf: best)
      }
    }
    return output
  }

  static func paeth(_ a: Int, _ b: Int, _ c: Int) -> Int {
    let p = a + b - c
    let pa = abs(p - a)
    let pb = abs(p - b)
    let pc = abs(p - c)
    if pa <= pb && pa <= pc { return a }
    return pb <= pc ? b : c
  }

  // MARK: - Chunks and zlib

  /// The chunks of a PNG, in order, with their types; empty for anything
  /// that is not a well-formed PNG.
  static func chunks(of png: Data) -> [Chunk] {
    let bytes = [UInt8](png)
    guard bytes.starts(with: signature) else { return [] }
    var chunks: [Chunk] = []
    var offset = signature.count
    while offset + 12 <= bytes.count {
      let length =
        Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8
        | Int(bytes[offset + 3])
      guard offset + 12 + length <= bytes.count else { return [] }
      let type = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
      chunks.append(Chunk(type: type, data: Data(bytes[(offset + 8)..<(offset + 8 + length)])))
      offset += 12 + length
    }
    return chunks
  }

  static func appendChunk(_ type: String, _ data: Data, to output: inout Data) {
    output.appendBigEndian(UInt32(data.count))
    var body = Data(type.utf8)
    body.append(data)
    output.append(body)
    let crc = body.withUnsafeBytes { buffer -> UInt32 in
      UInt32(crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
    }
    output.appendBigEndian(crc)
  }

  /// A zlib stream (header, deflate data and Adler-32) at the highest level.
  static func deflate<Bytes: ContiguousBytes>(_ input: Bytes) -> Data? {
    input.withUnsafeBytes { source -> Data? in
      var capacity = compressBound(uLong(source.count))
      var output = [UInt8](repeating: 0, count: Int(capacity))
      let status = output.withUnsafeMutableBufferPointer { destination in
        compress2(
          destination.baseAddress, &capacity,
          source.bindMemory(to: Bytef.self).baseAddress, uLong(source.count), Z_BEST_COMPRESSION)
      }
      guard status == Z_OK else { return nil }
      return Data(output[0..<Int(capacity)])
    }
  }
}

extension Data {
  fileprivate mutating func appendBigEndian(_ value: UInt32) {
    append(contentsOf: [
      UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF),
      UInt8(value & 0xFF),
    ])
  }
}
