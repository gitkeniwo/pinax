import AppKit
import ImageIO
import SwiftUI

/// The empty panel: the upload tablet and where the images will go. The
/// viewfinder around it is the panel's own layer (`DropZoneViewfinder`), kept
/// under a drag.
struct DropZoneEmptyState: View {
  /// The selected project's name; nil is no project.
  let projectName: String?
  /// Set while there is no backend: the words change and the button shows.
  var setUpBackend: (() -> Void)?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.zonePanelLayout) private var layout

  private var palette: DropZonePalette { .of(colorScheme) }
  private typealias M = DesignMetrics.dropZone

  static let title = "Drop images here"

  static let noBucketTitle = "No Bucket Connected"
  static let noBucketSubtitle = "Connect one to upload."

  var title: String { setUpBackend == nil ? Self.title : Self.noBucketTitle }

  var destination: String {
    guard setUpBackend == nil else { return Self.noBucketSubtitle }
    return projectName.map { "They go to \($0)" } ?? "No project"
  }

  var body: some View {
    VStack(spacing: layout.illustrationGap) {
      // A small panel has no room for both the tablet and the button.
      if !layout.isSmall || setUpBackend == nil {
        ZoneEmptyTablet(kind: .upload)
      }
      VStack(spacing: M.textSpacing) {
        Text(title)
          .zoneTitle()
          .foregroundStyle(palette.primary)
        Text(destination)
          .foregroundStyle(palette.secondary)
          .zoneSubtitle()
        if let setUpBackend {
          Button("Set Up Backend…", action: setUpBackend)
            .buttonStyle(ReviewButtonStyle(isPrimary: true))
            .padding(.top, DesignMetrics.spacing.s)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .dropZoneLayout(.emptyState)
  }
}

/// While a drag hovers the panel, with or without
/// history: the dragged images fanned as a photo stack with their count
/// in front of the tall upload tablet, and where they will go. The viewfinder stays as it was; what is already
/// there blurs behind the panel's scrim (`DropZoneView`).
struct DropZoneDragOverlay: View {
  /// The drag's files, as `DragMonitor` already read them.
  let fileURLs: [URL]
  /// How many images the drag holds, where that is not the files: other
  /// apps promise images without one.
  var promisedImages = 0
  let projectName: String?
  /// A drop now is held for review (⇧ is down, or Always review is on).
  var reviews = false
  /// Reduce Motion: the stack is simply there, no drop.
  var reducesMotion = false
  @Environment(\.colorScheme) private var colorScheme

  private var palette: DropZonePalette { .of(colorScheme) }
  private typealias M = DesignMetrics.dropZone

  static let title = "Drop to upload"
  static let reviewTitle = "Drop to review"

  var title: String { reviews ? Self.reviewTitle : Self.title }

  /// "3 images into Blog"; no project says so. A drag the monitor did not
  /// see (none read yet) has no count to give.
  var subtitle: String {
    let count = DraggedImages(fileURLs: fileURLs, promisedImages: promisedImages).count
    let target = projectName.map { "into \($0)" } ?? "· No project"
    switch count {
    case 0: return projectName.map { "Into \($0)" } ?? "No project"
    case 1: return "1 image \(target)"
    default: return "\(count) images \(target)"
    }
  }

  var body: some View {
    ZoneDragLayout(
      kind: .upload, drag: DraggedImages(fileURLs: fileURLs, promisedImages: promisedImages),
      reducesMotion: reducesMotion
    ) {
      VStack(spacing: M.textSpacing) {
        Text(title)
          .zoneTitle(isBold: true)
          .foregroundStyle(palette.primary)
        Text(subtitle)
          .foregroundStyle(palette.secondary)
          .zoneSubtitle()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(title), \(subtitle)")
  }
}

/// The viewfinder: four rounded corner brackets just
/// inside the content area, in the illustration's ink — one layer for the
/// empty state and a drag alike. Smaller on a small panel.
struct DropZoneViewfinder: View {
  let ink: Color

  @Environment(\.zonePanelLayout) private var layout

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    ViewfinderBrackets(
      length: layout.bracketLength, radius: layout.bracketRadius, inset: layout.bracketInset)
      .stroke(ink, style: StrokeStyle(lineWidth: M.bracketWidth, lineCap: .round))
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// Four rounded corner brackets, `inset` inside the rect.
struct ViewfinderBrackets: Shape {
  let length: CGFloat
  let radius: CGFloat
  let inset: CGFloat

  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: inset, dy: inset)
    var path = Path()
    // Each corner: from the end of one arm, round the corner, to the other.
    let corners: [(corner: CGPoint, dx: CGFloat, dy: CGFloat)] = [
      (CGPoint(x: r.minX, y: r.minY), 1, 1),
      (CGPoint(x: r.maxX, y: r.minY), -1, 1),
      (CGPoint(x: r.maxX, y: r.maxY), -1, -1),
      (CGPoint(x: r.minX, y: r.maxY), 1, -1),
    ]
    for (corner, dx, dy) in corners {
      path.move(to: CGPoint(x: corner.x, y: corner.y + dy * length))
      path.addArc(
        tangent1End: corner, tangent2End: CGPoint(x: corner.x + dx * length, y: corner.y),
        radius: radius)
      path.addLine(to: CGPoint(x: corner.x + dx * length, y: corner.y))
    }
    return path
  }
}

/// Up to three of the drag's images, fanned, the first in front, with the
/// count on an accent badge. Thumbnails are made off the main thread from
/// the first three files only; until (or unless) one is ready its card is
/// a plain placeholder. The badge is the zone's colour.
struct DragPhotoStack: View {
  let drag: DraggedImages
  let accent: Color
  let placeholder: Color
  @State private var images: [URL: CGImage] = [:]

  private typealias M = DesignMetrics.dropZone
  /// The canvas's fan, back to front: top-left offsets in the 150 × 130 box
  /// and tilts in degrees.
  private static let fan: [(x: CGFloat, y: CGFloat, tilt: Double)] = [
    (18, 18, -9), (36, 12, 7), (27, 22, 0),
  ]
  nonisolated static let maxShown = 3

  private var shown: [URL] { Array(drag.fileURLs.prefix(Self.maxShown)) }

  var body: some View {
    let shown = self.shown
    // Back to front; with nothing read yet, one blank card in front.
    let count = max(min(drag.count, Self.maxShown), 1)
    ZStack(alignment: .topLeading) {
      ForEach(0..<count, id: \.self) { slot in
        let fan = Self.fan[Self.fan.count - count + slot]
        let url = shown.indices.contains(count - 1 - slot) ? shown[count - 1 - slot] : nil
        card(url.flatMap { images[$0] })
          .rotationEffect(.degrees(fan.tilt))
          .offset(x: fan.x, y: fan.y)
      }
    }
    .frame(width: M.stackWidth, height: M.stackHeight, alignment: .topLeading)
    .overlay(alignment: .bottomTrailing) {
      if !drag.isEmpty { badge }
    }
    .task(id: shown) { images = await Self.thumbnails(for: shown) }
  }

  private func card(_ image: CGImage?) -> some View {
    let shape = RoundedRectangle(cornerRadius: M.stackCardRadius, style: .continuous)
    return shape.fill(placeholder)
      .overlay {
        if let image {
          Image(decorative: image, scale: 1)
            .resizable()
            .aspectRatio(contentMode: .fill)
        }
      }
      .frame(width: M.stackCardWidth, height: M.stackCardHeight)
      .clipShape(shape)
      .overlay(shape.strokeBorder(Color.white, lineWidth: M.stackCardBorder))
      .shadow(
        color: Color.black.opacity(M.stackShadowOpacity), radius: M.stackShadowRadius,
        y: M.stackShadowOffset)
  }

  private var badge: some View {
    Text("\(drag.count)")
      .pinaxTitle()
      .fontWeight(.heavy)
      .monospacedDigit()
      .foregroundStyle(Color.white)
      .frame(width: M.badgeSize, height: M.badgeSize)
      .background(accent, in: Circle())
      .overlay(Circle().strokeBorder(Color.white, lineWidth: M.badgeBorder))
      .padding(.trailing, M.badgeTrailing)
      .padding(.bottom, M.badgeBottom)
  }

  /// Off the main thread: ImageIO reads only what the downscale needs.
  nonisolated static func thumbnails(for urls: [URL]) async -> [URL: CGImage] {
    await Task.detached(priority: .userInitiated) {
      var images: [URL: CGImage] = [:]
      for url in urls.prefix(maxShown) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
        let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: Int(2 * M.stackCardWidth),
          kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        images[url] = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      }
      return images
    }.value
  }
}
