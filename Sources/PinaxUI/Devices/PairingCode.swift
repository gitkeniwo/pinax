import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The modules of a QR code and the shape they are drawn as: neighbours flow
/// into one another with rounded ends, the three finder patterns are rounded
/// rings, and the middle is left clear for the app's symbol. It holds the
/// drawing, never the text.
struct PairingCode: Equatable {
  /// The light border a reader needs around the code, in modules.
  static let quietZone = 4
  /// The part of the code's width the symbol may clear: about 4 % of the area,
  /// of the 15 % the correction level can restore.
  private static let clearedWidth = 0.2
  private static let clearingRadius = 3.0
  private static let finderSize = 7

  /// Modules on a side, without the quiet zone.
  let size: Int
  /// Row by row; true is dark.
  let modules: [[Bool]]
  /// The rounded square in the middle without modules, in modules.
  let clearing: Range<Int>
  /// Everything dark, one module to a point.
  let path: Path

  /// Nil when `text` does not fit a QR code.
  init?(_ text: String) {
    guard let modules = Self.modules(of: text) else { return nil }
    let size = modules.count
    // Odd like the code's own side, so that it sits in the middle.
    var side = Int(Double(size) * Self.clearedWidth)
    if side.isMultiple(of: 2) { side -= 1 }
    self.size = size
    self.modules = modules
    clearing = (size - side) / 2..<(size + side) / 2
    path = Self.path(modules, clearing: clearing)
  }

  /// The part of the modules the symbol covers.
  var clearedShare: Double {
    let cleared = clearing.reduce(0) { sum, y in
      sum + clearing.count { Self.isCleared($0, y, clearing) }
    }
    return Double(cleared) / Double(size * size)
  }

  private static func isCleared(_ x: Int, _ y: Int, _ clearing: Range<Int>) -> Bool {
    guard clearing.contains(x), clearing.contains(y) else { return false }
    /// How far into a corner's square the module's middle is.
    func inset(_ value: Int) -> Double {
      let middle = Double(value) + 0.5
      return max(
        Double(clearing.lowerBound) + clearingRadius - middle,
        middle - Double(clearing.upperBound) + clearingRadius, 0)
    }
    return hypot(inset(x), inset(y)) <= clearingRadius
  }

  private static func modules(of text: String) -> [[Bool]]? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let image = filter.outputImage else { return nil }
    let side = Int(image.extent.width)
    var pixels = [UInt8](repeating: 255, count: side * side * 4)
    CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false]).render(
      image, toBitmap: &pixels, rowBytes: side * 4, bounds: image.extent, format: .RGBA8,
      colorSpace: CGColorSpaceCreateDeviceRGB())
    let dark = (0..<side).map { y in (0..<side).map { x in pixels[(y * side + x) * 4] < 128 } }
    // The generator's own margin goes; the finder patterns reach every edge.
    let rows = dark.indices.filter { dark[$0].contains(true) }
    guard let first = rows.first, let last = rows.last else { return nil }
    return dark[first...last].map { Array($0[first...last]) }
  }

  // MARK: - Shape

  private static func path(_ modules: [[Bool]], clearing: Range<Int>) -> Path {
    let size = modules.count
    func isFinder(_ x: Int, _ y: Int) -> Bool {
      let nearX = x < finderSize
      let nearY = y < finderSize
      return nearX && nearY || nearX && y >= size - finderSize || nearY && x >= size - finderSize
    }
    func isDark(_ x: Int, _ y: Int) -> Bool {
      guard modules.indices.contains(x), modules.indices.contains(y), !isFinder(x, y) else {
        return false
      }
      return modules[y][x] && !isCleared(x, y, clearing)
    }

    return Path { path in
      for y in 0..<size {
        for x in 0..<size {
          if isDark(x, y) {
            addModule(to: &path, x, y, isDark)
          } else {
            addFillets(to: &path, x, y, isDark)
          }
        }
      }
      let far = size - finderSize
      for (x, y) in [(0, 0), (far, 0), (0, far)] {
        addFinder(to: &path, at: CGPoint(x: x, y: y))
      }
    }
  }

  /// A dark module, round at each corner where it has no neighbour.
  private static func addModule(
    to path: inout Path, _ x: Int, _ y: Int, _ isDark: (Int, Int) -> Bool
  ) {
    let left = isDark(x - 1, y)
    let right = isDark(x + 1, y)
    let above = isDark(x, y - 1)
    let below = isDark(x, y + 1)
    func radius(_ one: Bool, _ other: Bool) -> CGFloat { one || other ? 0 : 0.5 }
    path.addRoundedRect(
      in: CGRect(x: x, y: y, width: 1, height: 1),
      cornerRadii: RectangleCornerRadii(
        topLeading: radius(left, above), bottomLeading: radius(left, below),
        bottomTrailing: radius(right, below), topTrailing: radius(right, above)),
      style: .circular)
  }

  /// A light module's inner corners, filled a little where the dark runs
  /// around them.
  private static func addFillets(
    to path: inout Path, _ x: Int, _ y: Int, _ isDark: (Int, Int) -> Bool
  ) {
    let radius: CGFloat = 0.3
    for dx in [-1, 1] {
      for dy in [-1, 1] where isDark(x + dx, y) && isDark(x, y + dy) && isDark(x + dx, y + dy) {
        let corner = CGPoint(x: dx < 0 ? x : x + 1, y: dy < 0 ? y : y + 1)
        path.move(to: corner)
        path.addLine(to: CGPoint(x: corner.x - CGFloat(dx) * radius, y: corner.y))
        path.addQuadCurve(
          to: CGPoint(x: corner.x, y: corner.y - CGFloat(dy) * radius), control: corner)
        path.closeSubpath()
      }
    }
  }

  private static func addFinder(to path: inout Path, at origin: CGPoint) {
    let outer = CGRect(origin: origin, size: CGSize(width: finderSize, height: finderSize))
    path.addPath(
      Path(roundedRect: outer.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 1.9, style: .continuous)
        .strokedPath(StrokeStyle(lineWidth: 1)))
    path.addRoundedRect(
      in: outer.insetBy(dx: 2, dy: 2), cornerSize: CGSize(width: 1.1, height: 1.1),
      style: .continuous)
  }
}

/// The code on its card, the same in both appearances: a reader wants dark on
/// light.
struct PairingCodeView: View {
  private typealias Metrics = DesignMetrics.devices

  let code: PairingCode
  @Environment(\.displayScale) private var displayScale

  /// Whole pixels to a module, or its edges blur.
  static func moduleSize(_ code: PairingCode, displayScale: CGFloat) -> CGFloat {
    let modules = CGFloat(code.size + 2 * PairingCode.quietZone)
    return (Metrics.codeCardSize / modules * displayScale).rounded(.down) / displayScale
  }

  var body: some View {
    let module = Self.moduleSize(code, displayScale: displayScale)
    let side = CGFloat(code.size) * module
    let clearing = CGFloat(code.clearing.count) * module
    code.path
      .applying(CGAffineTransform(scaleX: module, y: module))
      .fill(
        LinearGradient(
          colors: PinaxPalette.Devices.codeInk, startPoint: .topLeading, endPoint: .bottomTrailing))
      .frame(width: side, height: side)
      .overlay {
        PinaxTabletMark(ground: PinaxPalette.Devices.codeCard)
          .foregroundStyle(PinaxPalette.Devices.codeInk[0])
          .frame(width: clearing * Metrics.codeMarkRatio, height: clearing * Metrics.codeMarkRatio)
      }
      .frame(width: Metrics.codeCardSize, height: Metrics.codeCardSize)
      .background(
        PinaxPalette.Devices.codeCard,
        in: RoundedRectangle(cornerRadius: Metrics.codeCardRadius, style: .continuous))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Pairing code")
      .accessibilityAddTraits(.isImage)
  }
}

/// The app's tablet with its sun and four rays that end in hands, in the menu
/// bar glyphs' coordinates. `ground` shows through the engraving.
struct PinaxTabletMark: View {
  let ground: Color

  private static let canvas = CGRect(x: 4.6, y: 4.8, width: 26.6, height: 26.6)
  private static let sun = CGPoint(x: 18, y: 14.5)
  private static let sunRadius: CGFloat = 3.6
  private static let hands = [(10, 24), (15, 26.5), (21, 26.5), (26, 24)]
    .map { CGPoint(x: $0.0, y: $0.1) }
  private static let hand = CGSize(width: 2, height: 2.6)
  private static let outline: [CGPoint] = [
    (7.5, 6.5), (14, 5.2), (21, 5.8), (24.5, 5.2), (26.8, 7.6), (28.6, 8), (29.2, 14), (28.4, 21),
    (29.2, 31), (7, 31), (6.8, 23), (7.6, 17), (6.6, 11),
  ].map { CGPoint(x: $0.0, y: $0.1) }

  var body: some View {
    Canvas { context, size in
      let scale = min(size.width, size.height) / Self.canvas.width
      context.scaleBy(x: scale, y: scale)
      context.translateBy(x: -Self.canvas.minX, y: -Self.canvas.minY)
      let tablet = Path {
        $0.addLines(Self.outline)
        $0.closeSubpath()
      }
      context.fill(tablet, with: .foreground)
      context.stroke(
        tablet, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
      let sun = CGRect(origin: Self.sun, size: .zero)
        .insetBy(dx: -Self.sunRadius, dy: -Self.sunRadius)
      context.fill(Path(ellipseIn: sun), with: .color(ground))
      for hand in Self.hands {
        let length = hypot(hand.x - Self.sun.x, hand.y - Self.sun.y)
        let start = (Self.sunRadius + 1.8) / length
        let ray = Path {
          $0.move(
            to: CGPoint(
              x: Self.sun.x + (hand.x - Self.sun.x) * start,
              y: Self.sun.y + (hand.y - Self.sun.y) * start))
          $0.addLine(to: hand)
        }
        context.stroke(ray, with: .color(ground), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
        let palm = Path(
          ellipseIn: CGRect(
            x: -Self.hand.width / 2, y: -Self.hand.height / 2, width: Self.hand.width,
            height: Self.hand.height))
        let angle = atan2(hand.y - Self.sun.y, hand.x - Self.sun.x) - .pi / 2
        context.fill(
          palm.applying(CGAffineTransform(translationX: hand.x, y: hand.y).rotated(by: angle)),
          with: .color(ground))
      }
    }
    .accessibilityHidden(true)
  }
}
