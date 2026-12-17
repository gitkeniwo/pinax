import AppKit
import SwiftUI

/// The hovered image, enlarged: on the Shelf over the panel, following the
/// pointer; in List and Compact beside the panel, level with the card.
///
/// Its own object, apart from `DropZoneViewState`, which every card
/// observes: only the views that draw the preview observe this one, so
/// the pointer's moves never redraw the list. The side preview publishes
/// only when the hovered card changes.
@MainActor
final class DropZoneHoverPreview: ObservableObject {
  /// The Shelf's preview: where over the panel it stands.
  struct Preview: Equatable {
    let cardID: UUID
    let frame: CGRect
  }

  /// The side preview: the card's image and the card's frame in the
  /// panel's space, which it stands level with.
  struct Beside: Equatable {
    let cardID: UUID
    let image: CGImage
    let card: CGRect

    static func == (lhs: Beside, rhs: Beside) -> Bool {
      lhs.cardID == rhs.cardID && lhs.card == rhs.card && lhs.image === rhs.image
    }
  }

  @Published private(set) var preview: Preview?
  @Published private(set) var beside: Beside?
  /// The panel's size: the bounds both previews are sized by.
  var panelSize = DropZonePanel.defaultSize
  /// Each List or Compact card's frame in the panel's space, as last laid
  /// out. Not published: it is read only when a preview shows.
  var cardFrames: [UUID: CGRect] = [:]
  /// How long the first side preview waits, and how long after the
  /// pointer leaves the cards the next one waits again. A test makes
  /// them nothing.
  var delay: Duration = .milliseconds(Int(DesignMetrics.dropZone.besideDelay * 1000))
  var cooling: Duration = .milliseconds(Int(DesignMetrics.dropZone.besideCooling * 1000))

  private var hovered: UUID?
  private var images: [UUID: CGImage] = [:]
  private var onControl: Set<UUID> = []
  /// A preview showed a moment ago: the next card's shows at once.
  private(set) var isWarm = false
  private var pending: (id: UUID, task: Task<Void, Never>)?
  private var cool: Task<Void, Never>?

  // MARK: Beside the panel

  /// The pointer entered or left a card (Compact) or its thumbnail
  /// (List). A card without a cached thumbnail shows nothing — the
  /// preview never fetches.
  func cardHover(_ inside: Bool, cardID: UUID, image: CGImage?) {
    if inside {
      hovered = cardID
      images[cardID] = image
    } else if hovered == cardID {
      hovered = nil
      images[cardID] = nil
    }
    update()
  }

  /// The pointer is on one of the card's own controls — its icons or
  /// its format pill: no preview there.
  func controlHover(_ inside: Bool, cardID: UUID) {
    if inside { onControl.insert(cardID) } else { onControl.remove(cardID) }
    update()
  }

  /// The card is gone: whatever it showed goes with it.
  func forget(_ cardID: UUID) {
    cardFrames[cardID] = nil
    onControl.remove(cardID)
    if hovered == cardID { cardHover(false, cardID: cardID, image: nil) }
  }

  private var target: UUID? {
    guard let hovered, !onControl.contains(hovered), images[hovered] != nil,
      cardFrames[hovered] != nil
    else { return nil }
    return hovered
  }

  private func update() {
    guard let id = target else {
      pending?.task.cancel()
      pending = nil
      if beside != nil { beside = nil }
      if isWarm, cool == nil {
        let cooling = self.cooling
        cool = Task { @MainActor [weak self] in
          try? await Task.sleep(for: cooling)
          guard let self, !Task.isCancelled else { return }
          self.isWarm = false
          self.cool = nil
        }
      }
      return
    }
    cool?.cancel()
    cool = nil
    if beside?.cardID == id { return }
    if isWarm {
      pending?.task.cancel()
      pending = nil
      show(id)
      return
    }
    if pending?.id == id { return }
    pending?.task.cancel()
    let delay = self.delay
    pending = (
      id,
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: delay)
        guard let self, !Task.isCancelled else { return }
        self.pending = nil
        if self.target == id { self.show(id) }
      }
    )
  }

  private func show(_ id: UUID) {
    guard let image = images[id], let card = cardFrames[id] else { return }
    isWarm = true
    beside = Beside(cardID: id, image: image, card: card)
  }

  /// A share of the panel's width at the image's aspect, never taller
  /// than 300 pt.
  static func besideSize(image: CGSize, panel: CGSize) -> CGSize {
    let width = (panel.width * DesignMetrics.dropZone.previewWidthFraction).rounded()
    let ratio = image.width > 0 ? image.height / image.width : 1
    return CGSize(
      width: width, height: min((width * ratio).rounded(), DesignMetrics.dropZone.besideMaxHeight))
  }

  /// Level with the card's middle, kept within the panel's height.
  static func besideTop(card: CGRect, height: CGFloat, panel: CGSize) -> CGFloat {
    min(max(card.midY - height / 2, 0), max(panel.height - height, 0))
  }

  // MARK: Over the panel (Shelf)

  /// A Shelf thumbnail's hover: shown at once on entry, following the
  /// pointer at a fixed size, gone at once on exit. `location` is in the
  /// panel's space.
  func thumbnailHover(
    _ phase: HoverPhase, cardID: UUID, imageSize: CGSize?, panelSize: CGSize? = nil
  ) {
    let panelSize = panelSize ?? self.panelSize
    switch phase {
    case .active(let location):
      guard let imageSize, imageSize.width > 0, imageSize.height > 0 else {
        preview = nil
        return
      }
      let size = Self.previewSize(image: imageSize, panel: panelSize)
      preview = Preview(
        cardID: cardID, frame: Self.previewFrame(pointer: location, size: size, panel: panelSize))
    case .ended:
      if preview?.cardID == cardID { preview = nil }
    }
  }

  /// Fixed width (a share of the panel's), the image's aspect, never taller
  /// than the panel allows.
  static func previewSize(image: CGSize, panel: CGSize) -> CGSize {
    let inset = DesignMetrics.dropZone.previewEdgeInset
    let width = panel.width * DesignMetrics.dropZone.previewWidthFraction
    let height = min(width * image.height / image.width, panel.height - 2 * inset)
    return CGSize(width: width, height: height)
  }

  /// Below-right of the pointer; flipped to the other side where it would
  /// leave the panel; then clamped so it stays wholly inside, the inset
  /// leaving room for the shadow.
  static func previewFrame(pointer: CGPoint, size: CGSize, panel: CGSize) -> CGRect {
    let gap = DesignMetrics.dropZone.previewPointerGap
    let inset = DesignMetrics.dropZone.previewEdgeInset
    func place(_ pointer: CGFloat, _ length: CGFloat, _ panel: CGFloat) -> CGFloat {
      var origin = pointer + gap
      if origin + length > panel - inset { origin = pointer - gap - length }
      return min(max(origin, inset), panel - inset - length)
    }
    return CGRect(
      x: place(pointer.x, size.width, panel.width),
      y: place(pointer.y, size.height, panel.height),
      width: size.width, height: size.height)
  }
}

/// The Shelf's preview over the panel. It lives at the panel's top, not in
/// the card, so the list's scroll clip cannot cut it.
struct DropZoneShelfPreview: View {
  @ObservedObject var hover: DropZoneHoverPreview
  let image: (UUID) -> CGImage?

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    if let preview = hover.preview, let image = image(preview.cardID) {
      Image(decorative: image, scale: 1)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: preview.frame.width, height: preview.frame.height)
        .clipShape(RoundedRectangle(cornerRadius: M.previewRadius, style: .continuous))
        .opacity(M.previewOpacity)
        .shadow(
          color: Color(nsColor: .shadowColor).opacity(M.previewShadowOpacity),
          radius: M.previewShadowRadius, y: M.previewShadowOffset)
        .dropZoneLayout(.preview)
        .padding(.leading, preview.frame.minX)
        .padding(.top, preview.frame.minY)
        .allowsHitTesting(false)
    }
  }
}

/// The side preview, drawn in its own window (or beside the Settings
/// preview's panel): the image at its size, level with the card, against
/// the panel's `side` edge with the gap between. It fades in and grows a
/// little from that edge the first time, moves at once from card to card,
/// and fades out when the pointer leaves. It never takes a click.
struct DropZoneBesideView: View {
  @ObservedObject var hover: DropZoneHoverPreview
  /// Which side of the panel the preview stands on.
  let side: HorizontalEdge
  let panelSize: CGSize
  @Environment(\.accessibilityReduceMotion) private var reducesMotion
  @State private var last: DropZoneHoverPreview.Beside?

  private typealias M = DesignMetrics.dropZone

  /// The view's size: the widest preview the panel can have and the
  /// panel's height, with room for the shadow all round.
  static func size(panel: CGSize) -> CGSize {
    CGSize(
      width: (panel.width * M.previewWidthFraction).rounded() + M.besideGap + M.besideMargin,
      height: panel.height + 2 * M.besideMargin)
  }

  var body: some View {
    let shown = hover.beside
    let item = shown ?? last
    let visible = shown != nil
    let frame = Self.size(panel: panelSize)
    ZStack(alignment: side == .leading ? .topTrailing : .topLeading) {
      Color.clear
      if let item {
        let size = DropZoneHoverPreview.besideSize(
          image: CGSize(width: item.image.width, height: item.image.height), panel: panelSize)
        Image(decorative: item.image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: size.width, height: size.height)
          .clipShape(RoundedRectangle(cornerRadius: M.previewRadius, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: M.previewRadius, style: .continuous)
              .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
          .shadow(color: .black.opacity(0.38), radius: 12, y: 6)
          .scaleEffect(
            visible || reducesMotion ? 1 : M.besideStartScale,
            anchor: side == .leading ? .trailing : .leading)
          .opacity(visible ? 1 : 0)
          .animation(
            visible
              ? (reducesMotion
                ? .easeOut(duration: DropZoneChromeMotion.stepBack)
                : DropZoneChromeMotion.spring(reducesMotion: false))
              : .easeOut(duration: DropZoneChromeMotion.groundFade),
            value: visible
          )
          .padding(side == .leading ? .trailing : .leading, M.besideGap)
          .padding(
            .top,
            M.besideMargin
              + DropZoneHoverPreview.besideTop(card: item.card, height: size.height, panel: panelSize))
      }
    }
    .frame(width: frame.width, height: frame.height)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onChange(of: shown) { _, new in
      if let new { last = new }
    }
  }
}
