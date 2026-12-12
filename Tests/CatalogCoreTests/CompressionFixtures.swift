import CoreGraphics
import CoreText
import Foundation
import ImageIO

@testable import CatalogCore

/// Images drawn in code for the compressor tests, so no image files live in
/// the repository. Everything here is deterministic.
enum CompressionFixtures {
  struct FixtureError: Error, CustomStringConvertible {
    let description: String
  }

  static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

  /// A small, fast random source so the noise is the same on every run.
  struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E9B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  // MARK: - Drawing

  /// Fills an 8-bit RGBA buffer pixel by pixel and returns the image.
  static func image(
    width: Int,
    height: Int,
    space: CGColorSpace = sRGB,
    alphaInfo: CGImageAlphaInfo = .noneSkipLast,
    pixel: (_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int)
  ) throws -> CGImage {
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: space, bitmapInfo: alphaInfo.rawValue),
      let data = context.data
    else {
      throw FixtureError(description: "could not create a drawing context")
    }
    let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let value = pixel(x, y)
        let offset = (y * width + x) * 4
        // Premultiplied alpha: color channels never exceed alpha.
        let a: UInt8 = clamp(value.a)
        bytes[offset] = min(clamp(value.r), a)
        bytes[offset + 1] = min(clamp(value.g), a)
        bytes[offset + 2] = min(clamp(value.b), a)
        bytes[offset + 3] = a
      }
    }
    guard let image = context.makeImage() else {
      throw FixtureError(description: "could not make an image")
    }
    return image
  }

  private static func clamp(_ value: Int) -> UInt8 {
    UInt8(max(0, min(255, value)))
  }

  /// Something like a landscape photo: smooth gradients and soft shapes
  /// with a little sensor noise, which is what JPEG is good at.
  static func photo(
    width: Int,
    height: Int,
    seed: UInt64 = 1,
    noise: Int = 6,
    space: CGColorSpace = sRGB,
    alphaInfo: CGImageAlphaInfo = .noneSkipLast,
    alpha: (_ x: Int, _ y: Int) -> Int = { _, _ in 255 }
  ) throws -> CGImage {
    var random = SplitMix64(seed: seed)
    let span = UInt64(noise * 2 + 1)
    return try image(width: width, height: height, space: space, alphaInfo: alphaInfo) { x, y in
      let fx = Double(x) / Double(width)
      let fy = Double(y) / Double(height)
      let hill = 0.55 + 0.12 * sin(fx * 7.0) + 0.05 * sin(fx * 23.0)
      let ground = fy > hill
      var r: Double
      var g: Double
      var b: Double
      if ground {
        r = 70 + 60 * fy + 20 * sin(fx * 31 + fy * 17)
        g = 90 + 50 * fy + 25 * sin(fx * 13 - fy * 29)
        b = 40 + 20 * fy
      } else {
        r = 120 + 110 * fy
        g = 160 + 70 * fy
        b = 235 - 30 * fy
        let dx = fx - 0.72
        let dy = fy - 0.22
        let sun = max(0, 1 - (dx * dx + dy * dy) * 40)
        r += 90 * sun
        g += 70 * sun
        b += 20 * sun
      }
      func jitter() -> Int { noise == 0 ? 0 : Int(random.next() % span) - noise }
      return (Int(r) + jitter(), Int(g) + jitter(), Int(b) + jitter(), alpha(x, y))
    }
  }

  /// Something like a screenshot: flat panels, a title bar and rows of
  /// dark bars standing in for text. PNG stores this far better than JPEG.
  static func screenshot(width: Int, height: Int) throws -> CGImage {
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else {
      throw FixtureError(description: "could not create a drawing context")
    }
    func fill(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ rect: CGRect) {
      context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
      context.fill(rect)
    }
    let w = CGFloat(width)
    let h = CGFloat(height)
    fill(0.93, 0.94, 0.95, CGRect(x: 0, y: 0, width: w, height: h))
    fill(0.20, 0.22, 0.25, CGRect(x: 0, y: h - 28, width: w, height: 28))
    fill(0.85, 0.87, 0.90, CGRect(x: 0, y: 0, width: w * 0.22, height: h - 28))
    fill(0.18, 0.55, 0.35, CGRect(x: w * 0.26, y: h - 90, width: 120, height: 32))
    var y = h - 140
    var line = 0
    while y > 40 {
      let length = w * (0.35 + 0.3 * CGFloat((line * 37) % 10) / 10)
      fill(0.25, 0.25, 0.28, CGRect(x: w * 0.26, y: y, width: length, height: 9))
      y -= 22
      line += 1
    }
    guard let image = context.makeImage() else {
      throw FixtureError(description: "could not make an image")
    }
    return image
  }

  /// Something closer to a real app screenshot than `screenshot`: a
  /// sidebar, a toolbar, rounded buttons and antialiased text, so it has
  /// thousands of colors but few that matter.
  static func appScreenshot(width: Int, height: Int) throws -> CGImage {
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else {
      throw FixtureError(description: "could not create a drawing context")
    }
    let w = CGFloat(width)
    let h = CGFloat(height)
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
      CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }
    func fill(_ c: CGColor, _ rect: CGRect, radius: CGFloat = 0) {
      context.setFillColor(c)
      context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.fillPath()
    }
    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, _ c: CGColor) {
      let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
      let attributed = NSAttributedString(
        string: string,
        attributes: [
          NSAttributedString.Key(kCTFontAttributeName as String): font,
          NSAttributedString.Key(kCTForegroundColorAttributeName as String): c,
        ])
      context.textPosition = CGPoint(x: x, y: y)
      CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
    }
    context.setShouldAntialias(true)
    fill(color(0.98, 0.98, 0.98), CGRect(x: 0, y: 0, width: w, height: h))
    fill(color(0.93, 0.93, 0.94), CGRect(x: 0, y: 0, width: 260, height: h - 52))
    fill(color(0.90, 0.90, 0.91), CGRect(x: 0, y: h - 52, width: w, height: 52))
    for (index, light) in [(0.99, 0.37, 0.34), (0.99, 0.74, 0.18), (0.16, 0.78, 0.25)].enumerated() {
      context.setFillColor(color(light.0, light.1, light.2))
      context.fillEllipse(in: CGRect(x: 20 + CGFloat(index) * 22, y: h - 33, width: 13, height: 13))
    }
    text("Library", 320, h - 34, size: 15, color(0.15, 0.15, 0.17))
    let words = [
      "Uploads", "Projects", "Recent", "Favorites", "Optimize", "Reports", "Settings",
      "Buckets", "Activity", "Trash",
    ]
    var y = h - 90
    for (index, word) in words.enumerated() {
      if index == 2 {
        fill(color(0.20, 0.47, 0.96), CGRect(x: 10, y: y - 7, width: 240, height: 26), radius: 6)
        text(word, 40, y, size: 13, color(1, 1, 1))
      } else {
        text(word, 40, y, size: 13, color(0.2, 0.2, 0.22))
      }
      y -= 30
    }
    let sentence = "The quick brown fox jumps over the lazy dog 0123456789 — uploads, keys and links"
    var line = 0
    y = h - 110
    while y > 60 {
      let size: CGFloat = line % 7 == 0 ? 17 : 13
      let shade: CGFloat = line % 7 == 0 ? 0.1 : 0.32
      let length = 20 + (line * 37) % sentence.count / 1
      text(String(sentence.prefix(min(length, sentence.count))), 300, y, size: size, color(shade, shade, shade + 0.02))
      if line % 9 == 4 {
        fill(color(0.20, 0.47, 0.96), CGRect(x: w - 220, y: y - 8, width: 150, height: 28), radius: 7)
        text("Upload", w - 172, y, size: 13, color(1, 1, 1))
      }
      y -= line % 7 == 0 ? 34 : 22
      line += 1
    }
    context.setStrokeColor(color(0.82, 0.82, 0.84))
    context.setLineWidth(1)
    context.stroke(CGRect(x: 290.5, y: 40.5, width: w - 330, height: h - 160))
    guard let image = context.makeImage() else {
      throw FixtureError(description: "could not make an image")
    }
    return image
  }

  /// An app icon: a rounded square with a soft drop shadow and a glyph,
  /// on a transparent background, so its edges and shadow are translucent.
  static func icon(size: Int) throws -> CGImage {
    guard
      let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: size * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else {
      throw FixtureError(description: "could not create a drawing context")
    }
    let s = CGFloat(size)
    let body = CGRect(x: s * 0.1, y: s * 0.12, width: s * 0.8, height: s * 0.8)
    let path = CGPath(
      roundedRect: body, cornerWidth: s * 0.18, cornerHeight: s * 0.18, transform: nil)
    context.saveGState()
    context.setShadow(
      offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.04,
      color: CGColor(gray: 0, alpha: 0.45))
    context.setFillColor(CGColor(srgbRed: 0.13, green: 0.55, blue: 0.38, alpha: 1))
    context.addPath(path)
    context.fillPath()
    context.restoreGState()
    context.setFillColor(CGColor(srgbRed: 0.96, green: 0.95, blue: 0.90, alpha: 1))
    context.fillEllipse(in: body.insetBy(dx: s * 0.2, dy: s * 0.2))
    context.setFillColor(CGColor(srgbRed: 0.13, green: 0.55, blue: 0.38, alpha: 0.6))
    context.fillEllipse(in: body.insetBy(dx: s * 0.3, dy: s * 0.3))
    guard let image = context.makeImage() else {
      throw FixtureError(description: "could not make an image")
    }
    return image
  }

  /// Redraws `image` into a 16-bit RGB or 8-bit CMYK context.
  static func redrawn(_ image: CGImage, bitsPerComponent: Int, space: CGColorSpace) throws
    -> CGImage
  {
    let alphaInfo: CGImageAlphaInfo = space.model == .cmyk ? .none : .noneSkipLast
    var info = alphaInfo.rawValue
    if bitsPerComponent == 16 {
      info |= CGBitmapInfo.byteOrder16Little.rawValue
    }
    guard
      let context = CGContext(
        data: nil, width: image.width, height: image.height,
        bitsPerComponent: bitsPerComponent, bytesPerRow: 0, space: space, bitmapInfo: info)
    else {
      throw FixtureError(description: "could not create a \(bitsPerComponent)-bit context")
    }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let result = context.makeImage() else {
      throw FixtureError(description: "could not make an image")
    }
    return result
  }

  // MARK: - Encoding

  static func encode(
    _ images: [CGImage],
    type: String,
    properties: [CFString: Any] = [:],
    containerProperties: [CFString: Any]? = nil
  ) throws -> Data {
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, type as CFString, images.count, nil)
    else {
      throw FixtureError(description: "ImageIO cannot write \(type)")
    }
    if let containerProperties {
      CGImageDestinationSetProperties(destination, containerProperties as CFDictionary)
    }
    for image in images {
      CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    }
    guard CGImageDestinationFinalize(destination) else {
      throw FixtureError(description: "could not finish writing \(type)")
    }
    return output as Data
  }

  static func jpeg(
    _ image: CGImage, quality: Double = 1.0, properties: [CFString: Any] = [:]
  ) throws -> Data {
    var all = properties
    all[kCGImageDestinationLossyCompressionQuality] = quality
    return try encode([image], type: "public.jpeg", properties: all)
  }

  static func png(_ image: CGImage) throws -> Data {
    try encode([image], type: "public.png")
  }

  static func heic(_ image: CGImage, quality: Double = 0.9) throws -> Data {
    try encode(
      [image], type: "public.heic",
      properties: [kCGImageDestinationLossyCompressionQuality: quality])
  }

  static func gif(_ frames: [CGImage]) throws -> Data {
    try encode(
      frames, type: "com.compuserve.gif",
      properties: [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]
      ],
      containerProperties: [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
      ])
  }

  /// Whether this machine's ImageIO can write HEIC at all.
  static var canEncodeHEIC: Bool {
    guard let image = try? photo(width: 64, height: 64, noise: 0) else { return false }
    return (try? heic(image)) != nil
  }

  // MARK: - Compressing

  /// `ImageCompressor.compress` with the built-in ImageIO encoder only, so
  /// the copies are the same on every machine, with or without mozjpeg and
  /// oxipng installed.
  static func compressBuiltIn(_ data: Data, options: CompressionOptions) -> CompressionResult {
    var builtIn = options
    builtIn.encoders = .builtIn
    return ImageCompressor.compress(data, options: builtIn)
  }

  static func compressBuiltIn(
    _ data: Data, options: CompressionOptions, rules: ImageCompressor.FormatRules,
    notSmallerSize: ((Int) -> Void)?
  ) -> CompressionResult {
    var builtIn = options
    builtIn.encoders = .builtIn
    return ImageCompressor.compress(
      data, options: builtIn, rules: rules, notSmallerSize: notSmallerSize)
  }

  // MARK: - Reading back

  static func properties(of data: Data) -> [CFString: Any] {
    guard
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    else {
      return [:]
    }
    return properties
  }

  static func decoded(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }

  /// The sRGB color of one pixel, with (0, 0) at the top left.
  static func pixel(of image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int)? {
    guard
      let context = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
      let data = context.data
    else {
      return nil
    }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = data.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
    let offset = (y * image.width + x) * 4
    return (Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]))
  }
}
