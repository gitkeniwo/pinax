import SwiftUI

/// A zone's tablet: a flat faceted slab cut to the app icon's outline,
/// glazed in the zone's colour, with the zone's sign cut into it. Upload
/// is ● ^^ (a disc over two chevrons), compress is ˅—˄. `height` runs from
/// the empty state's square slab (0) to the tall one that stands behind
/// the photo stack under a drag (1); the outline and the sign follow it,
/// so the compress tablet can grow while a drag enters.
struct ZoneTablet: View {
  let kind: DropZoneKind
  /// 0 square (92 × 92), 1 tall (92 × 180).
  var height: CGFloat = 0
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    let tone = palette.tone(kind)
    let outline = ZoneTabletOutline(height: height)
    ZStack {
      outline
        .stroke(Color.white, style: StrokeStyle(lineWidth: 2 * M.tabletRim, lineJoin: .round))
      outline.fill(Color.white)
      outline.fill(
        LinearGradient(colors: [tone.glazeTop, tone.glazeBottom], startPoint: .top, endPoint: .bottom))
      ZoneTabletSide(height: height).fill(tone.zoneDeep)
      ZoneSign(kind: kind, height: height).fill(palette.tabletSign)
    }
    .frame(width: M.tabletWidth, height: Self.height(at: height))
    .compositingGroup()
    .shadow(
      color: Color.black.opacity(
        colorScheme == .dark ? M.tabletShadowOpacityDark : M.tabletShadowOpacity),
      radius: M.tabletShadowRadius, y: M.tabletShadowOffset)
    .accessibilityHidden(true)
  }

  /// The tablet's height in points at `height`.
  static func height(at height: CGFloat) -> CGFloat {
    M.tabletHeight + (M.tabletTallHeight - M.tabletHeight) * height
  }
}

/// The tablet's outline points in its 100-unit box: square (100 tall) and
/// tall (196 tall). The right-hand four make the side facet.
enum ZoneTabletGeometry {
  static let square: [CGPoint] = [
    (12, 12), (58, 7), (70, 15), (82, 12), (91, 19), (92, 90), (82, 94), (12, 96), (9, 52),
  ].map { CGPoint(x: $0.0, y: $0.1) }
  static let tall: [CGPoint] = [
    (12, 12), (58, 7), (70, 15), (82, 12), (91, 19), (92, 184), (82, 188), (12, 190), (9, 100),
  ].map { CGPoint(x: $0.0, y: $0.1) }
  /// The side facet: the outline's points 3, 4, 5 and 6.
  static let side = 3...6

  static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

  static func points(at height: CGFloat) -> [CGPoint] {
    zip(square, tall).map { a, b in CGPoint(x: lerp(a.x, b.x, height), y: lerp(a.y, b.y, height)) }
  }

  /// Units to points in `rect`: 100 units across, and as many down as the
  /// box is tall at `height`.
  static func transform(in rect: CGRect, height: CGFloat) -> CGAffineTransform {
    let units = DesignMetrics.dropZone.tabletUnits
    let tallUnits = DesignMetrics.dropZone.tabletTallUnits
    let down = lerp(units, tallUnits, height)
    return CGAffineTransform(translationX: rect.minX, y: rect.minY)
      .scaledBy(x: rect.width / units, y: rect.height / down)
  }

  static func polygon(_ points: [CGPoint], in rect: CGRect, height: CGFloat) -> Path {
    var path = Path()
    path.addLines(points)
    path.closeSubpath()
    return path.applying(transform(in: rect, height: height))
  }
}

struct ZoneTabletOutline: Shape {
  var height: CGFloat

  var animatableData: CGFloat {
    get { height }
    set { height = newValue }
  }

  func path(in rect: CGRect) -> Path {
    ZoneTabletGeometry.polygon(ZoneTabletGeometry.points(at: height), in: rect, height: height)
  }
}

struct ZoneTabletSide: Shape {
  var height: CGFloat

  var animatableData: CGFloat {
    get { height }
    set { height = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let points = Array(ZoneTabletGeometry.points(at: height)[ZoneTabletGeometry.side])
    return ZoneTabletGeometry.polygon(points, in: rect, height: height)
  }
}

/// A zone's sign as one filled path: the strokes outlined with round joins
/// and caps, plus upload's disc. Placed in tablet units (× `signScale`),
/// centred on x 46.
///
/// Square tablet: both signs centred on the face's middle (y 52). Tall
/// tablet: ● ^^ starts at y 18; compress keeps ˅ at the top (tip at 30) and
/// ˄ at the bottom (tip at 168), its bar hidden behind the photos.
struct ZoneSign: Shape {
  let kind: DropZoneKind
  var height: CGFloat

  var animatableData: CGFloat {
    get { height }
    set { height = newValue }
  }

  private typealias M = DesignMetrics.dropZone
  static let centreX: CGFloat = 46
  /// ● ^^'s top: square, tall.
  static let uploadTop: (square: CGFloat, tall: CGFloat) = (28.2, 18)
  /// ˅—˄'s middle when square, and its chevrons' tips when tall.
  static let compressMiddle: CGFloat = 52
  static let compressTips: (top: CGFloat, bottom: CGFloat) = (30, 168)

  func path(in rect: CGRect) -> Path {
    let s = M.signScale
    let half = M.signChevronHalfWidth * s
    let rise = M.signChevronRise * s
    let x = Self.centreX
    var strokes = Path()
    var disc = Path()
    /// A chevron whose tip is at `tip`, opening down (^) or up (˅).
    func chevron(tip: CGFloat, pointsUp: Bool) {
      let arms = pointsUp ? tip + rise : tip - rise
      strokes.move(to: CGPoint(x: x - half, y: arms))
      strokes.addLine(to: CGPoint(x: x, y: tip))
      strokes.addLine(to: CGPoint(x: x + half, y: arms))
    }
    let lerp = ZoneTabletGeometry.lerp
    switch kind {
    case .upload:
      let top = lerp(Self.uploadTop.square, Self.uploadTop.tall, height)
      let r = M.signDiscRadius * s
      disc.addEllipse(in: CGRect(x: x - r, y: top + 6 * s - r, width: 2 * r, height: 2 * r))
      chevron(tip: top + 20 * s, pointsUp: true)
      chevron(tip: top + 32 * s, pointsUp: true)
    case .compress:
      let gap = 10 * s
      let topTip = lerp(Self.compressMiddle - gap, Self.compressTips.top, height)
      let bottomTip = lerp(Self.compressMiddle + gap, Self.compressTips.bottom, height)
      chevron(tip: topTip, pointsUp: false)
      chevron(tip: bottomTip, pointsUp: true)
      // The bar shrinks away as the tablet grows; the photos cover it.
      let bar = M.signBarHalfLength * s * (1 - height)
      if bar > 0.5 {
        let y = lerp(Self.compressMiddle, (Self.compressTips.top + Self.compressTips.bottom) / 2, height)
        strokes.move(to: CGPoint(x: x - bar, y: y))
        strokes.addLine(to: CGPoint(x: x + bar, y: y))
      }
    }
    let lineWidth = M.signStroke * s
    let outlined = strokes.strokedPath(
      StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
    var path = outlined
    path.addPath(disc)
    return path.applying(ZoneTabletGeometry.transform(in: rect, height: height))
  }
}

/// Under a drag: the zone's tall tablet with the photo stack in front.
/// As a drag enters the stack drops onto the tablet and the compress
/// tablet grows tall, once, in 0.2 s; under Reduce Motion both are simply
/// there. No idle motion.
struct ZoneDragArt: View {
  let kind: DropZoneKind
  let drag: DraggedImages
  let reducesMotion: Bool
  @State private var settled: Bool
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  init(kind: DropZoneKind, drag: DraggedImages, reducesMotion: Bool) {
    self.kind = kind
    self.drag = drag
    self.reducesMotion = reducesMotion
    _settled = State(initialValue: reducesMotion)
  }

  static func stackTop(_ kind: DropZoneKind) -> CGFloat {
    kind == .upload ? M.dragUploadStackTop : M.dragCompressStackTop
  }

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    ZStack(alignment: .topLeading) {
      ZoneTablet(kind: kind, height: kind == .compress && !settled ? 0 : 1)
        .offset(x: M.dragTabletLeading)
      DragPhotoStack(
        drag: drag, accent: palette.tone(kind).zone, placeholder: palette.paper)
        .offset(y: Self.stackTop(kind) - (settled ? 0 : M.dragDropDistance))
    }
    .frame(width: M.dragArtWidth, height: M.tabletTallHeight, alignment: .topLeading)
    .onAppear {
      guard !settled else { return }
      withAnimation(DropZonePanelMotion.tabletDrop(reducesMotion: reducesMotion)) { settled = true }
    }
  }

  /// The art's scale in a content area `height` tall.
  static func scale(forContentHeight height: CGFloat) -> CGFloat {
    guard height < M.dragCompactHeight else { return 1 }
    // Keep the art and the words below it inside the viewfinder on compact panels.
    let available = max(0, height - M.dragArtGap - 52)
    let fit = available / M.tabletTallHeight
    return min(M.dragCompactScale, max(0.35, fit))
  }
}

/// The drag's art over its words, centred in the content area; the art,
/// not the words, shrinks in a short one or on a small panel.
struct ZoneDragLayout<Words: View>: View {
  let kind: DropZoneKind
  let drag: DraggedImages
  let reducesMotion: Bool
  @ViewBuilder let words: () -> Words
  @Environment(\.zonePanelLayout) private var layout

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    GeometryReader { geometry in
      let scale =
        layout.isSmall
        ? layout.smallDragScale(forContentHeight: geometry.size.height)
        : ZoneDragArt.scale(forContentHeight: geometry.size.height)
      VStack(spacing: layout.isSmall ? M.smallDragArtGap : M.dragArtGap) {
        ZoneDragArt(kind: kind, drag: drag, reducesMotion: reducesMotion)
          .scaleEffect(scale)
          .frame(width: M.dragArtWidth * scale, height: M.tabletTallHeight * scale)
        words()
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
  }
}
