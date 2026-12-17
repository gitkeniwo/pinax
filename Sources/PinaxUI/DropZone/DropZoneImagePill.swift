import SwiftUI

// The pills that float on a Shelf thumbnail: the hover action bar, the
// format pill, the Review switch's capsule and the ×. They are the List's
// pills on the picture: the same buttons, the same format chip, white on
// dark glass, lifted by a soft shadow.
//
// The glass is the picture itself, blurred: the cards are drawn inside the
// edge blur's layer effect, where a backdrop material has nothing behind it
// to blur and reads as a flat dark slab.

/// The picture a Shelf thumbnail's pills are glass over, and its size.
struct DropZoneImageBackdrop: Equatable {
  var image: CGImage?
  var size: CGSize
}

extension EnvironmentValues {
  @Entry var dropZoneImageBackdrop: DropZoneImageBackdrop?
}

enum DropZoneImageGlass {
  static let space = "dropZoneImageBackdrop"
}

extension View {
  /// A Shelf thumbnail, with its pills as overlays: they are glass over
  /// `image`. Apply it after the overlays.
  func dropZoneImageBackdrop(_ image: CGImage?) -> some View {
    modifier(DropZoneImageBackdropProvider(image: image))
  }

  /// A pill on a Shelf thumbnail: dark glass in `shape` behind it, a
  /// hairline and a soft shadow, its contents white.
  func dropZoneImageGlass<S: InsettableShape>(_ shape: S) -> some View {
    background { DropZoneImageGlassGround(shape: shape) }
      .environment(\.colorScheme, .dark)
  }
}

private struct DropZoneImageBackdropProvider: ViewModifier {
  let image: CGImage?
  @State private var size: CGSize = .zero

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
      .environment(\.dropZoneImageBackdrop, DropZoneImageBackdrop(image: image, size: size))
      .coordinateSpace(.named(DropZoneImageGlass.space))
  }
}

private struct DropZoneImageGlassGround<S: InsettableShape>: View {
  let shape: S
  @Environment(\.dropZoneImageBackdrop) private var backdrop
  /// Where the pill is on the picture.
  @State private var origin: CGPoint = .zero

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    Color.clear
      .overlay(alignment: .topLeading) {
        if let backdrop, backdrop.image != nil {
          DropZoneThumbnailImage(thumbnail: backdrop.image)
            .frame(width: backdrop.size.width, height: backdrop.size.height)
            .blur(radius: M.imageGlassBlur, opaque: true)
            .offset(x: -origin.x, y: -origin.y)
        } else {
          Rectangle().fill(.ultraThinMaterial)
        }
      }
      .overlay(Color.black.opacity(M.imageGlassScrim))
      .clipShape(shape)
      .overlay(shape.strokeBorder(Color.white.opacity(M.imageGlassRim), lineWidth: M.cardRimWidth))
      .shadow(
        color: .black.opacity(M.imageGlassShadowOpacity), radius: M.imageGlassShadowRadius,
        y: M.imageGlassShadowOffset)
      .onGeometryChange(for: CGPoint.self) {
        $0.frame(in: .named(DropZoneImageGlass.space)).origin
      } action: {
        origin = $0
      }
      .allowsHitTesting(false)
  }
}

/// A format pill's words and chevron, on the List's chip and on a Shelf
/// thumbnail: "PNG → JPEG ⌄".
struct DropZoneFormatPillLabel: View {
  let text: String

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    HStack(spacing: M.formatPillGap) {
      Text(text)
        .pinaxChipLabel()
        .lineLimit(1)
      Image(systemName: "chevron.down")
        .pinaxGlyph(M.formatChevron, weight: .bold)
    }
  }
}

/// A format pill's face on a Shelf thumbnail: the List chip's size,
/// white on the picture's glass.
struct DropZoneImageFormatFace: View {
  let text: String

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    DropZoneFormatPillLabel(text: text)
      .foregroundStyle(.white)
      .padding(.horizontal, M.formatPillPadding)
      .frame(height: M.formatPillHeight)
      .dropZoneImageGlass(Capsule())
      .contentShape(Capsule())
  }
}

/// A Shelf thumbnail's format pill with its full words, or "→ JPEG" where
/// they do not fit beside what is across the picture.
struct DropZoneImageFormatFit<Pill: View>: View {
  let full: String
  let short: String
  @ViewBuilder let pill: (String) -> Pill

  var body: some View {
    ViewThatFits(in: .horizontal) {
      pill(full)
      pill(short)
    }
    .padding(.trailing, DesignMetrics.dropZone.imagePillReserve)
    .padding(DesignMetrics.dropZone.imagePillInset)
  }
}
