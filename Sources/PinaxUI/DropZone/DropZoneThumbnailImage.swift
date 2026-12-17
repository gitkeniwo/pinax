import SwiftUI

/// A card's picture, filling the box it is offered and clipped to it: the
/// thumbnail read from the original, or, only while there is none (it is
/// still being read, or cannot be), a flat neutral tile. The tile has no
/// symbol and no colour, so a card never flashes anything louder than the
/// picture that replaces it.
struct DropZoneThumbnailImage: View {
  let thumbnail: CGImage?
  @Environment(\.colorScheme) private var colorScheme

  /// What the box shows.
  enum Face: Equatable {
    case picture(CGImage)
    case blank
  }

  static func face(_ thumbnail: CGImage?) -> Face {
    thumbnail.map(Face.picture) ?? .blank
  }

  /// The blank tile: light grey in light, dark grey in dark.
  static func blank(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(white: 0.24) : Color(white: 0.90)
  }

  var body: some View {
    Color.clear
      .overlay {
        switch Self.face(thumbnail) {
        case .picture(let image):
          Image(decorative: image, scale: 1)
            .resizable()
            .aspectRatio(contentMode: .fill)
        case .blank:
          Self.blank(colorScheme)
        }
      }
      .clipped()
  }
}
