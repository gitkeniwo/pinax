import CoreGraphics
import Foundation
import ImageIO

/// Encoding with `cjpeg` and `oxipng`. ImageIO still decodes, scales,
/// orients and color-manages; only the final encode runs outside.
enum ExternalEncoding {
  // MARK: - JPEG

  /// `image` (8-bit RGB or gray, opaque) as a mozjpeg JPEG whose header
  /// segments are the ones ImageIO writes for the same color space and
  /// properties, so the color profile and metadata match the ImageIO path.
  static func encodeJPEG(
    _ image: CGImage, quality: CompressionQuality, properties: [CFString: Any], cjpeg: URL
  ) -> Result<Data, ExternalProcess.Failure> {
    guard let pixels = PixelRows(image) else {
      return .failure(.init(description: "unsupported pixel layout"))
    }
    guard
      let reference = referenceJPEG(
        colorSpace: pixels.colorSpace, isGray: pixels.isGray, properties: properties)
    else {
      return .failure(.init(description: "could not write the header segments"))
    }
    let result = ExternalProcess.run(
      cjpeg, arguments: ["-quality", String(quality.percent)]
    ) { write in
      pixels.writeNetpbm(to: write)
    }
    let encoded: Data
    switch result {
    case .failure(let failure): return .failure(failure)
    case .success(let data): encoded = data
    }
    guard
      let spliced = spliceHeader(
        into: encoded, from: reference, width: image.width, height: image.height),
      pixelSize(of: spliced) == PixelSize(width: image.width, height: image.height)
    else {
      return .failure(.init(description: "unexpected output"))
    }
    return .success(spliced)
  }

  /// A 1×1 ImageIO JPEG in `colorSpace` with `properties`: its APPn
  /// segments are what ImageIO would write around the real image.
  static func referenceJPEG(
    colorSpace: CGColorSpace, isGray: Bool, properties: [CFString: Any]
  ) -> Data? {
    guard
      let context = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: isGray
          ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue),
      let blank = context.makeImage()
    else { return nil }
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, "public.jpeg" as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, blank, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
  }

  /// A JPEG segment: its marker (the byte after 0xFF) and the whole
  /// segment's bytes, marker and length included.
  struct Segment {
    let marker: UInt8
    let range: Range<Int>
  }

  /// The segments between SOI and the first one that is not APPn or COM,
  /// and the offset where that one starts.
  static func leadingSegments(of jpeg: Data) -> (segments: [Segment], end: Int)? {
    let bytes = [UInt8](jpeg.prefix(min(jpeg.count, 1 << 20)))
    guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
    var segments: [Segment] = []
    var offset = 2
    while offset + 4 <= bytes.count, bytes[offset] == 0xFF {
      let marker = bytes[offset + 1]
      guard (0xE0...0xEF).contains(marker) || marker == 0xFE else {
        return (segments, offset)
      }
      let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
      guard length >= 2, offset + 2 + length <= bytes.count else { return nil }
      segments.append(Segment(marker: marker, range: offset..<(offset + 2 + length)))
      offset += 2 + length
    }
    return nil
  }

  /// `encoded` with its own APPn and COM segments replaced by the APPn
  /// segments of `reference`, whose EXIF pixel size is set to `width` ×
  /// `height`.
  static func spliceHeader(into encoded: Data, from reference: Data, width: Int, height: Int)
    -> Data?
  {
    guard let (_, bodyStart) = leadingSegments(of: encoded),
      let (referenceSegments, _) = leadingSegments(of: reference)
    else { return nil }
    var output = Data([0xFF, 0xD8])
    for segment in referenceSegments where segment.marker != 0xFE {
      var bytes = reference.subdata(in: segment.range)
      if segment.marker == 0xE1 {
        setExifPixelSize(in: &bytes, width: width, height: height)
      }
      output.append(bytes)
    }
    output.append(encoded.subdata(in: bodyStart..<encoded.count))
    return output
  }

  /// Sets PixelXDimension and PixelYDimension in an APP1 EXIF segment, which
  /// ImageIO filled in from the 1×1 reference. Anything else is left alone.
  static func setExifPixelSize(in segment: inout Data, width: Int, height: Int) {
    // FF E1, length, "Exif\0\0", then the TIFF structure.
    let tiff = 10
    let header = [UInt8]("Exif\0\0".utf8)
    guard segment.count > tiff + 8, [UInt8](segment[4..<tiff]) == header else { return }
    setExifPixelSize(in: &segment, tiffOffset: tiff, width: width, height: height)
  }

  /// Sets PixelXDimension and PixelYDimension in raw TIFF-formatted EXIF bytes
  /// starting at `tiffOffset` (10 for JPEG APP1, 0 for PNG `eXIf`). Anything
  /// else is left alone.
  static func setExifPixelSize(
    in data: inout Data, tiffOffset: Int, width: Int, height: Int
  ) {
    guard data.count > tiffOffset + 8 else { return }
    var bytes = [UInt8](data)
    let bigEndian: Bool
    switch (bytes[tiffOffset], bytes[tiffOffset + 1]) {
    case (0x4D, 0x4D): bigEndian = true
    case (0x49, 0x49): bigEndian = false
    default: return
    }
    func read(_ at: Int, _ size: Int) -> Int? {
      guard at >= 0, at + size <= bytes.count else { return nil }
      var value = 0
      for index in 0..<size {
        let byte = Int(bytes[at + (bigEndian ? index : size - 1 - index)])
        value = value << 8 | byte
      }
      return value
    }
    func write(_ at: Int, _ size: Int, _ value: Int) {
      guard at >= 0, at + size <= bytes.count else { return }
      for index in 0..<size {
        let shift = 8 * (bigEndian ? size - 1 - index : index)
        bytes[at + index] = UInt8((value >> shift) & 0xFF)
      }
    }
    /// The entries of the IFD at `offset` (from the TIFF header).
    func entries(at offset: Int) -> [Int] {
      guard let count = read(tiffOffset + offset, 2), count < 1000 else { return [] }
      return (0..<count).map { tiffOffset + offset + 2 + $0 * 12 }
    }
    guard let firstIFD = read(tiffOffset + 4, 4) else { return }
    guard
      let exifPointer = entries(at: firstIFD).first(where: { read($0, 2) == 0x8769 }),
      let exifIFD = read(exifPointer + 8, 4)
    else { return }
    for entry in entries(at: exifIFD) {
      guard let tag = read(entry, 2), tag == 0xA002 || tag == 0xA003,
        let type = read(entry + 2, 2), read(entry + 4, 4) == 1
      else { continue }
      let value = tag == 0xA002 ? width : height
      switch type {
      case 3 where value <= 0xFFFF:
        write(entry + 8, 2, value)
      case 4:
        write(entry + 8, 4, value)
      default:
        continue
      }
    }
    data = Data(bytes)
  }

  // MARK: - PNG

  /// `png` after `oxipng -o 2`, or nil when oxipng failed or did not make it
  /// smaller. Lossless: the pixels and the chunks that remain valid,
  /// metadata included, are kept.
  static func optimizePNG(_ png: Data, oxipng: URL) -> Result<Data?, ExternalProcess.Failure> {
    let result = ExternalProcess.run(oxipng, arguments: ["-o", "2", "--stdout", "-"]) { write in
      _ = png.withUnsafeBytes { write($0) }
    }
    switch result {
    case .failure(let failure):
      return .failure(failure)
    case .success(let optimized):
      let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
      guard optimized.starts(with: signature),
        let original = pixelSize(of: png), pixelSize(of: optimized) == original
      else {
        return .failure(.init(description: "unexpected output"))
      }
      return .success(optimized.count < png.count ? optimized : nil)
    }
  }

  // MARK: - Pixels

  struct PixelSize: Equatable {
    let width: Int
    let height: Int
  }

  /// Width and height from the header, without decoding.
  static func pixelSize(of data: Data) -> PixelSize? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
      let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
    else { return nil }
    return PixelSize(width: width, height: height)
  }

  /// An opaque 8-bit RGB or gray image's rows, written out as a binary
  /// PPM (P6) or PGM (P5) without making a second copy of the image.
  struct PixelRows {
    let image: CGImage
    let pixels: CFData
    let colorSpace: CGColorSpace
    let isGray: Bool
    /// Bytes per pixel in `pixels`, and where red, green and blue are.
    let stride: Int
    let channels: (Int, Int, Int)

    init?(_ source: CGImage) {
      guard source.bitsPerComponent == 8, let space = source.colorSpace else { return nil }
      if let layout = Self.layout(of: source, space: space), let data = source.dataProvider?.data
      {
        image = source
        pixels = data
        colorSpace = space
        isGray = space.model == .monochrome
        (stride, channels) = layout
        return
      }
      // An unusual byte order: draw it into RGBX in the same color space.
      guard space.model == .rgb,
        let context = CGContext(
          data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
          bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return nil }
      context.setBlendMode(.copy)
      context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
      guard let redrawn = context.makeImage(), let data = redrawn.dataProvider?.data else {
        return nil
      }
      image = redrawn
      pixels = data
      colorSpace = space
      isGray = false
      stride = 4
      channels = (0, 1, 2)
    }

    private static func layout(of image: CGImage, space: CGColorSpace)
      -> (Int, (Int, Int, Int))?
    {
      let byteOrder = image.bitmapInfo.intersection(.byteOrderMask)
      let isBigOrDefault = byteOrder == .byteOrderDefault || byteOrder == .byteOrder32Big
      switch (space.model, image.bitsPerPixel) {
      case (.monochrome, 8):
        return (1, (0, 0, 0))
      case (.rgb, 24) where byteOrder == .byteOrderDefault:
        return (3, (0, 1, 2))
      case (.rgb, 32):
        switch image.alphaInfo {
        case .noneSkipLast, .last, .premultipliedLast:
          if isBigOrDefault { return (4, (0, 1, 2)) }
          if byteOrder == .byteOrder32Little { return (4, (3, 2, 1)) }
        case .noneSkipFirst, .first, .premultipliedFirst:
          if isBigOrDefault { return (4, (1, 2, 3)) }
          if byteOrder == .byteOrder32Little { return (4, (2, 1, 0)) }
        default:
          break
        }
        return nil
      default:
        return nil
      }
    }

    /// Hands the PPM or PGM bytes to `write` a row at a time; stops when it
    /// returns false.
    func writeNetpbm(to write: (UnsafeRawBufferPointer) -> Bool) {
      let width = image.width
      let height = image.height
      let header = "\(isGray ? "P5" : "P6")\n\(width) \(height)\n255\n"
      let headerBytes = Array(header.utf8)
      guard headerBytes.withUnsafeBytes(write) else { return }
      guard let base = CFDataGetBytePtr(pixels) else { return }
      let bytesPerRow = image.bytesPerRow
      guard CFDataGetLength(pixels) >= (height - 1) * bytesPerRow + width * stride else { return }
      let outputChannels = isGray ? 1 : 3
      var row = [UInt8](repeating: 0, count: width * outputChannels)
      let (red, green, blue) = channels
      for y in 0..<height {
        let line = base + y * bytesPerRow
        row.withUnsafeMutableBufferPointer { out in
          if isGray {
            for x in 0..<width { out[x] = line[x] }
          } else {
            for x in 0..<width {
              let pixel = line + x * stride
              out[x * 3] = pixel[red]
              out[x * 3 + 1] = pixel[green]
              out[x * 3 + 2] = pixel[blue]
            }
          }
        }
        guard row.withUnsafeBytes(write) else { return }
      }
    }
  }
}
