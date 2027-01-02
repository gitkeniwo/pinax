import CoreGraphics
import Foundation
import ImageIO

/// Encoding with `cjpeg`, `jpegoptim`, `pngquant`, `oxipng`, and `cwebp`.
/// ImageIO still decodes, scales, orients and color-manages; only the final
/// encode or optimization runs outside.
enum ExternalEncoding {
  // MARK: - JPEG

  /// From this source size and quality `jpegoptim` writes progressive only:
  /// trying baseline too (`--auto-mode`) encodes twice for next to no gain.
  /// When the source is small or the quality low, the copy is small and
  /// baseline can win.
  static let progressiveOnlyMinimumBytes = 256 * 1024
  static let progressiveOnlyMinimumQuality = 50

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
      cjpeg, arguments: ["-quality", String(quality.jpegMaxQuality)]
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

  /// Optimizes an existing JPEG in place via `jpegoptim`, capping quality at
  /// `maxQuality` and either stripping EXIF/COM/IPTC/XMP (while preserving the
  /// ICC color profile) or keeping all markers.
  static func optimizeJPEG(
    _ data: Data, maxQuality: Int, removesMetadata: Bool, jpegoptim: URL
  ) -> Result<Data, ExternalProcess.Failure> {
    let progressiveOnly =
      data.count >= progressiveOnlyMinimumBytes && maxQuality >= progressiveOnlyMinimumQuality
    var arguments = [
      "--stdin",
      "--stdout",
      "--force",
      "--max", String(maxQuality),
      progressiveOnly ? "--all-progressive" : "--auto-mode",
    ]
    if removesMetadata {
      arguments.append(contentsOf: ["--strip-com", "--strip-exif", "--strip-iptc", "--strip-xmp"])
    } else {
      arguments.append("--keep-all")
    }
    let result = ExternalProcess.run(jpegoptim, arguments: arguments, lane: .jpegoptim) { write in
      _ = data.withUnsafeBytes { write($0) }
    }
    switch result {
    case .failure(let failure):
      return .failure(failure)
    case .success(let optimized):
      guard optimized.starts(with: [0xFF, 0xD8]),
        let original = pixelSize(of: data),
        pixelSize(of: optimized) == original
      else {
        return .failure(.init(description: "unexpected output"))
      }
      return .success(optimized)
    }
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

  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  /// Quantizes `pngData` to an indexed PNG using `pngquant`, preserving the
  /// source's `iCCP` color profile (and metadata chunks when `removesMetadata`
  /// is false) because `pngquant` strips optional chunks by default on macOS.
  static func quantizePNG(
    _ pngData: Data, quality: CompressionQuality, removesMetadata: Bool = false, pngquant: URL
  ) -> Result<Data, ExternalProcess.Failure> {
    var arguments = [
      "--force",
      "--speed", String(quality.pngQuantSpeed),
      "--quality", quality.pngQuantQuality,
    ]
    if let colors = quality.pngQuantColors {
      arguments.append(String(colors))
    }
    arguments.append("-")
    let result = ExternalProcess.run(pngquant, arguments: arguments) { write in
      _ = pngData.withUnsafeBytes { write($0) }
    }
    switch result {
    case .failure(let failure):
      return .failure(failure)
    case .success(let quantized):
      guard quantized.starts(with: pngSignature),
        let original = pixelSize(of: pngData),
        pixelSize(of: quantized) == original
      else {
        return .failure(.init(description: "unexpected output"))
      }
      let restored = splicePNGChunks(
        into: quantized, from: pngData, preservesMetadata: !removesMetadata)
      return .success(restored ?? quantized)
    }
  }

  /// Copies `iCCP` (and optionally `eXIf`/`iTXt`/`tEXt`/`zTXt`) chunks from
  /// `source` into `target` if missing, inserting `iCCP` right after `IHDR`
  /// (dropping conflicting `sRGB`/`gAMA`/`cHRM`) and metadata chunks before
  /// `IEND`.
  static func splicePNGChunks(into target: Data, from source: Data, preservesMetadata: Bool) -> Data?
  {
    struct RawChunk {
      let type: String
      let raw: Data
    }
    func parseChunks(_ data: Data) -> [RawChunk]? {
      guard data.starts(with: pngSignature) else { return nil }
      var chunks: [RawChunk] = []
      var offset = 8
      while offset + 12 <= data.count {
        let length =
          Int(data[offset]) << 24 | Int(data[offset + 1]) << 16
          | Int(data[offset + 2]) << 8 | Int(data[offset + 3])
        let total = 12 + length
        guard length >= 0, offset + total <= data.count else { return nil }
        let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
        chunks.append(RawChunk(type: type, raw: data.subdata(in: offset..<(offset + total))))
        offset += total
      }
      return offset == data.count ? chunks : nil
    }

    guard let sourceChunks = parseChunks(source), let targetChunks = parseChunks(target),
      let first = targetChunks.first, first.type == "IHDR",
      let last = targetChunks.last, last.type == "IEND"
    else { return nil }

    let targetTypes = Set(targetChunks.map(\.type))
    let iccpChunk = targetTypes.contains("iCCP") ? nil : sourceChunks.first { $0.type == "iCCP" }
    let metadataTypes: Set<String> = ["eXIf", "iTXt", "tEXt", "zTXt"]
    let metadataChunks: [RawChunk] =
      preservesMetadata
      ? sourceChunks.filter { metadataTypes.contains($0.type) && !targetTypes.contains($0.type) }
      : []

    guard iccpChunk != nil || !metadataChunks.isEmpty else { return target }

    let replacedByICC: Set<String> = iccpChunk != nil ? ["sRGB", "gAMA", "cHRM"] : []
    var output = Data(pngSignature)
    output.append(first.raw)
    if let iccpChunk {
      output.append(iccpChunk.raw)
    }
    for chunk in targetChunks.dropFirst().dropLast() where !replacedByICC.contains(chunk.type) {
      output.append(chunk.raw)
    }
    for chunk in metadataChunks {
      output.append(chunk.raw)
    }
    output.append(last.raw)
    return output
  }

  /// `png` after `oxipng -o 2`, or nil when oxipng failed or did not make it
  /// smaller. When `removesMetadata` is true, passes `--strip safe` to strip
  /// EXIF/text chunks while preserving ICC/sRGB/tRNS/gAMA/cHRM.
  static func optimizePNG(
    _ png: Data, removesMetadata: Bool = false, oxipng: URL
  ) -> Result<Data?, ExternalProcess.Failure> {
    var arguments = ["-o", "2"]
    if removesMetadata {
      arguments.append(contentsOf: ["--strip", "safe"])
    }
    arguments.append(contentsOf: ["--stdout", "-"])
    let result = ExternalProcess.run(oxipng, arguments: arguments) { write in
      _ = png.withUnsafeBytes { write($0) }
    }
    switch result {
    case .failure(let failure):
      return .failure(failure)
    case .success(let optimized):
      guard optimized.starts(with: pngSignature),
        let original = pixelSize(of: png), pixelSize(of: optimized) == original
      else {
        return .failure(.init(description: "unexpected output"))
      }
      return .success(optimized.count < png.count ? optimized : nil)
    }
  }

  // MARK: - WebP

  /// Encodes `image` as WebP via `cwebp`, streaming PAM (P7) RGB or straight
  /// RGBA pixels on stdin so no libpng dependency is required. Non-sRGB RGB
  /// color profiles (such as Display P3) are preserved in an `ICCP` chunk.
  static func encodeWebP(
    _ image: CGImage,
    quality: CompressionQuality,
    removesMetadata: Bool,
    isOpaque: Bool = false,
    cwebp: URL
  ) -> Result<Data, ExternalProcess.Failure> {
    _ = removesMetadata
    guard let pixels = WebPPixelRows(image, isOpaque: isOpaque) else {
      return .failure(.init(description: "unsupported pixel layout"))
    }
    let result = ExternalProcess.run(
      cwebp,
      arguments: [
        "-quiet",
        "-q", String(quality.webpQuality),
        "-m", String(quality.webpMethod),
        "-o", "-", "--", "-",
      ]
    ) { write in
      pixels.writePAM(to: write)
    }
    let encoded: Data
    switch result {
    case .failure(let failure):
      return .failure(failure)
    case .success(let data):
      encoded = data
    }
    guard isWebP(encoded),
      pixelSize(of: encoded) == PixelSize(width: image.width, height: image.height)
    else {
      return .failure(.init(description: "unexpected output"))
    }
    if let iccProfile = pixels.iccProfile,
      let withProfile = spliceWebPICC(
        into: encoded, icc: iccProfile, width: image.width, height: image.height),
      pixelSize(of: withProfile) == PixelSize(width: image.width, height: image.height)
    {
      return .success(withProfile)
    }
    return .success(encoded)
  }

  private static func isWebP(_ data: Data) -> Bool {
    guard data.count >= 12 else { return false }
    let riff = [UInt8]("RIFF".utf8)
    let webp = [UInt8]("WEBP".utf8)
    return [UInt8](data[0..<4]) == riff && [UInt8](data[8..<12]) == webp
  }

  /// Inserts an `ICCP` chunk into a WebP RIFF container, adding or updating
  /// `VP8X` so decoders apply the ICC profile.
  static func spliceWebPICC(into webp: Data, icc: Data, width: Int, height: Int) -> Data? {
    guard isWebP(webp), webp.count >= 20, width > 0, height > 0 else { return nil }
    func u32le(_ value: Int) -> [UInt8] {
      [
        UInt8(value & 0xFF),
        UInt8((value >> 8) & 0xFF),
        UInt8((value >> 16) & 0xFF),
        UInt8((value >> 24) & 0xFF),
      ]
    }
    func u24le(_ value: Int) -> [UInt8] {
      [
        UInt8(value & 0xFF),
        UInt8((value >> 8) & 0xFF),
        UInt8((value >> 16) & 0xFF),
      ]
    }

    var body = Data()
    let firstFourCC = String(decoding: webp[12..<16], as: UTF8.self)
    let remainderStart: Int
    if firstFourCC == "VP8X", webp.count >= 30 {
      var vp8x = [UInt8](webp[12..<30])
      // Set the ICCP flag bit (0x20) in VP8X flags byte 0 (chunk byte 8).
      vp8x[8] |= 0x20
      body.append(contentsOf: vp8x)
      remainderStart = 30
    } else {
      body.append(contentsOf: "VP8X".utf8)
      body.append(contentsOf: u32le(10))
      body.append(contentsOf: [0x20, 0x00, 0x00, 0x00])
      body.append(contentsOf: u24le(width - 1))
      body.append(contentsOf: u24le(height - 1))
      remainderStart = 12
    }

    body.append(contentsOf: "ICCP".utf8)
    body.append(contentsOf: u32le(icc.count))
    body.append(icc)
    if icc.count % 2 == 1 {
      body.append(0)
    }
    body.append(webp.subdata(in: remainderStart..<webp.count))

    var output = Data("RIFF".utf8)
    output.append(contentsOf: u32le(4 + body.count))
    output.append(contentsOf: "WEBP".utf8)
    output.append(body)
    return output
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

  /// An 8-bit RGB or unpremultiplied RGBA image's rows for PAM (P7) output.
  struct WebPPixelRows {
    let width: Int
    let height: Int
    let hasAlpha: Bool
    let pixels: CFData
    let bytesPerRow: Int
    let iccProfile: Data?

    init?(_ source: CGImage, isOpaque: Bool) {
      let width = source.width
      let height = source.height
      guard width > 0, height > 0 else { return nil }
      let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
      var space = sRGB
      var icc: Data?
      if let sourceSpace = source.colorSpace,
        sourceSpace.model == .rgb,
        !CGColorSpaceUsesExtendedRange(sourceSpace),
        sourceSpace.name != CGColorSpace.sRGB,
        let profile = sourceSpace.copyICCData() as Data?
      {
        space = sourceSpace
        icc = profile
      }

      let alphaPresent: Bool
      switch source.alphaInfo {
      case .none, .noneSkipFirst, .noneSkipLast:
        alphaPresent = false
      default:
        alphaPresent = !isOpaque
      }

      let bitmapInfo =
        alphaPresent
        ? CGImageAlphaInfo.premultipliedLast.rawValue
        : CGImageAlphaInfo.noneSkipLast.rawValue
      func makeContext(_ targetSpace: CGColorSpace) -> CGContext? {
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
          space: targetSpace, bitmapInfo: bitmapInfo)
      }
      let context: CGContext
      if let chosen = makeContext(space) {
        context = chosen
      } else if let fallback = makeContext(sRGB) {
        context = fallback
        icc = nil
      } else {
        return nil
      }
      context.setBlendMode(.copy)
      context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
      guard let redrawn = context.makeImage(), let data = redrawn.dataProvider?.data else {
        return nil
      }
      self.width = width
      self.height = height
      self.hasAlpha = alphaPresent
      self.pixels = data
      self.bytesPerRow = redrawn.bytesPerRow
      self.iccProfile = icc
    }

    func writePAM(to write: (UnsafeRawBufferPointer) -> Bool) {
      let depth = hasAlpha ? 4 : 3
      let tupleType = hasAlpha ? "RGB_ALPHA" : "RGB"
      let header =
        "P7\nWIDTH \(width)\nHEIGHT \(height)\nDEPTH \(depth)\nMAXVAL 255\nTUPLTYPE \(tupleType)\nENDHDR\n"
      guard Array(header.utf8).withUnsafeBytes(write) else { return }
      guard let base = CFDataGetBytePtr(pixels) else { return }
      guard CFDataGetLength(pixels) >= (height - 1) * bytesPerRow + width * 4 else { return }
      var row = [UInt8](repeating: 0, count: width * depth)
      for y in 0..<height {
        let line = base + y * bytesPerRow
        row.withUnsafeMutableBufferPointer { out in
          if hasAlpha {
            for x in 0..<width {
              let pixel = line + x * 4
              let a = pixel[3]
              let outIndex = x * 4
              if a == 0 {
                out[outIndex] = 0
                out[outIndex + 1] = 0
                out[outIndex + 2] = 0
                out[outIndex + 3] = 0
              } else if a == 255 {
                out[outIndex] = pixel[0]
                out[outIndex + 1] = pixel[1]
                out[outIndex + 2] = pixel[2]
                out[outIndex + 3] = 255
              } else {
                let alpha = Int(a)
                out[outIndex] = UInt8(min(255, (Int(pixel[0]) * 255 + alpha / 2) / alpha))
                out[outIndex + 1] = UInt8(min(255, (Int(pixel[1]) * 255 + alpha / 2) / alpha))
                out[outIndex + 2] = UInt8(min(255, (Int(pixel[2]) * 255 + alpha / 2) / alpha))
                out[outIndex + 3] = a
              }
            }
          } else {
            for x in 0..<width {
              let pixel = line + x * 4
              let outIndex = x * 3
              out[outIndex] = pixel[0]
              out[outIndex + 1] = pixel[1]
              out[outIndex + 2] = pixel[2]
            }
          }
        }
        guard row.withUnsafeBytes(write) else { return }
      }
    }
  }
}
