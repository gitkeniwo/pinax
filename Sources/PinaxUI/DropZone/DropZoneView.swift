import AppKit
import CatalogCore
import SwiftUI

/// The panel's single surface: while no results exist it is the drop hint;
/// once cards exist it is the results list. The project picker ("project" is
/// the user's term — never "album") defaults to the last used project.
public struct DropZoneView: View {
  /// The panel's coordinate space: hover locations, the preview's frame and
  /// the layout report are all in it.
  static let space = "dropZonePanel"

  @ObservedObject var model: DropZoneModel
  @ObservedObject var state: DropZoneViewState
  /// Settings ▸ Drop Zone's preview: drawn the same, but no drop target,
  /// and nothing reported back for the app's own panel to read.
  let isPreview: Bool
  @Environment(\.colorScheme) private var colorScheme

  public init(model: DropZoneModel) {
    self.init(model: model, state: DropZoneViewState())
  }

  init(model: DropZoneModel, state: DropZoneViewState, isPreview: Bool = false) {
    self.model = model
    self.state = state
    self.isPreview = isPreview
  }

  private var palette: DropZonePalette { .of(colorScheme) }

  /// The panel's layers and their stacking order, back to front: what is
  /// there; under a drag the scrim over the whole
  /// panel; the one viewfinder; the drag's photo stack and words; the
  /// header, never under the scrim.
  enum Layer: Double {
    case content = 0, scrim, viewfinder, dragContent, header
  }

  private var motion: DropZonePanelMotion.Type { DropZonePanelMotion.self }
  private var reducesMotion: Bool { state.reducesMotion }

  /// The surface's motion as this body wires it, for a hosted test.
  private var motionReport: DropZonePanelMotion.Report {
    DropZonePanelMotion.Report(
      dragFades: motion.drag(reducesMotion: reducesMotion) != nil,
      cardsSlideIn: motion.cardInsertion(index: 0, reducesMotion: reducesMotion) != nil,
      cardsFadeOut: cardsClear != nil,
      statusFades: motion.status(reducesMotion: reducesMotion) != nil,
      reviewBarSlides: motion.reviewBar(showing: true, reducesMotion: reducesMotion) != nil)
  }

  /// The list going and the empty state coming back when the last card
  /// leaves (Cancel in review), which no other change animates.
  private var cardsClear: Animation? { motion.cardRemoval(reducesMotion: reducesMotion) }

  public var body: some View {
    ZStack(alignment: .top) {
      layer(.content).zIndex(Layer.content.rawValue)
      layer(.scrim).zIndex(Layer.scrim.rawValue)
      layer(.viewfinder).zIndex(Layer.viewfinder.rawValue)
      layer(.dragContent).zIndex(Layer.dragContent.rawValue)
      layer(.header).zIndex(Layer.header.rawValue)
    }
    // A drag entering or leaving: blur, saturation, fade and scrim together.
    .animation(motion.drag(reducesMotion: reducesMotion), value: state.isDropTargeted)
    // Outside the drag's, so a drop that fills an empty panel keeps the
    // drag's timing; only the last card leaving takes this one.
    .animation(cardsClear, value: model.cards.isEmpty)
    .foregroundStyle(palette.primary)
    .tint(palette.accent)
    // Settings ▸ Size: the panel sets the size; the root fills it.
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .dropZoneLayout(.panel)
    .glassBackground(
      in: RoundedRectangle(cornerRadius: DesignMetrics.dropZone.panelRadius, style: .continuous),
      tint: palette.panelTint, rim: palette.panelRim)
    .overlay(alignment: .topLeading) { preview }
    // Help that would reach Review's bar goes above its button.
    .dropZoneHelpLayer(
      bottomReserve: model.isReviewing
        ? DesignMetrics.dropZone.reviewBarHeight : DesignMetrics.dropZone.panelBottomInset)
    .coordinateSpace(name: Self.space)
    .modifier(PanelMotionReporter(report: motionReport))
    .modifier(PanelHookup(
        model: model, state: state, isActive: !isPreview, takesDrops: model.hasBackend))
  }

  private struct PanelMotionReporter: ViewModifier {
    let report: DropZonePanelMotion.Report

    func body(content: Content) -> some View {
      if DropZoneLayoutCapture.isEnabled {
        content.preference(key: DropZonePanelMotionKey.self, value: report)
      } else {
        content
      }
    }
  }

  /// The app's own panel only: the layout and motion reports its tests
  /// read, and the drop target. A preview has neither.
  private struct PanelHookup: ViewModifier {
    let model: DropZoneModel
    let state: DropZoneViewState
    let isActive: Bool
    let takesDrops: Bool

    func body(content: Content) -> some View {
      if isActive {
        reporting(content)
          .modifier(DropTarget(model: model, state: state, isOn: takesDrops))
      } else {
        content
      }
    }

    @ViewBuilder
    private func reporting(_ content: Content) -> some View {
      if DropZoneLayoutCapture.isEnabled {
        content
          .onPreferenceChange(DropZoneLayoutKey.self) { [state] frames in
            MainActor.assumeIsolated { state.layoutFrames = frames }
          }
          .onPreferenceChange(DropZoneMotionKey.self) { [state] motions in
            MainActor.assumeIsolated { state.motions = motions }
          }
          .onPreferenceChange(DropZonePanelMotionKey.self) { [state] report in
            MainActor.assumeIsolated { state.panelMotion = report }
          }
      } else {
        content
      }
    }
  }

  /// No target at all without a backend, so the pointer shows that a drop is
  /// refused.
  private struct DropTarget: ViewModifier {
    let model: DropZoneModel
    let state: DropZoneViewState
    let isOn: Bool

    func body(content: Content) -> some View {
      if isOn {
        content
          .imageDropTarget { drop, modifiers in
            // The keys down as the drop lands: ⇧ holds it for review.
            switch drop {
            case .files(let urls): model.drop(fileURLs: urls, modifiers: modifiers)
            case .images(let images): model.drop(images: images, modifiers: modifiers)
            }
          } isTargeted: { targeted in
            state.isDropTargeted = targeted
          }
      } else {
        content
      }
    }
  }

  @ViewBuilder
  private func layer(_ layer: Layer) -> some View {
    switch layer {
    case .content:
      belowHeader {
        content
          // Whenever a drag hovers the panel,
          // over the empty state and over existing cards alike, what is
          // there blurs and fades under the drag-over state.
          .blur(radius: state.isDropTargeted ? DesignMetrics.dropZone.dragBlur : 0)
          .saturation(state.isDropTargeted ? DesignMetrics.dropZone.dragSaturation : 1)
          .opacity(state.isDropTargeted ? DesignMetrics.dropZone.dragContentOpacity : 1)
      }
    case .scrim:
      if state.isDropTargeted { dragScrim.transition(.opacity) }
    case .viewfinder:
      if model.cards.isEmpty || state.isDropTargeted {
        belowHeader { viewfinder.dropZoneLayout(.viewfinder) }
          .transition(.opacity)
      }
    case .dragContent:
      if state.isDropTargeted { belowHeader { dragOverlayContent }.transition(.opacity) }
    case .header:
      header
        .frame(height: DesignMetrics.dropZone.headerHeight)
        .dropZoneHeaderInsets()
        // Drawn last, read first.
        .accessibilitySortPriority(1)
    }
  }

  /// The content area: the panel inset all round, below the header's slot.
  private func belowHeader(@ViewBuilder _ content: () -> some View) -> some View {
    VStack(spacing: DesignMetrics.dropZone.headerGap) {
      Color.clear.frame(height: DesignMetrics.dropZone.headerHeight)
      content()
    }
    .dropZoneContentInsets()
  }

  @ViewBuilder
  private var content: some View {
    if model.cards.isEmpty {
      emptyStateContent
    } else {
      // No gap above the review bar: the list scrolls up to its rule.
      VStack(spacing: DesignMetrics.spacing.none) {
        switch state.layout {
        case .list: cardsList
        case .shelf: shelf
        }
        if model.isReviewing {
          DropZoneReviewBar(model: model, handlesKeys: !isPreview)
            // Edge to edge, down to the panel's bottom.
            .padding(.horizontal, -DesignMetrics.dropZone.panelInset)
            .padding(.bottom, -DesignMetrics.dropZone.panelBottomInset)
            .dropZoneLayout(.reviewBar)
            .transition(motion.reviewBarTransition)
        }
      }
      .animation(
        motion.reviewBar(showing: model.isReviewing, reducesMotion: reducesMotion),
        value: model.isReviewing)
    }
  }

  private var header: some View {
    HStack(spacing: DesignMetrics.dropZone.headerSpacing) {
      projectPicker
      DropZoneHeaderButtons(
        isPinned: model.isPinned, togglePin: model.togglePin,
        openSettings: { [model] in model.onOpenDropZoneSettings?() },
        close: model.dismiss)
    }
  }

  /// The app's current project as a framed pill: All Projects uploads into no
  /// project.
  private var projectPicker: some View {
    Menu {
      Picker("Project", selection: $model.selectedProjectSlug) {
        Text("All Projects").tag(String?.none)
        ForEach(model.projects, id: \.slug) { project in
          Text(project.name).tag(String?.some(project.slug))
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } label: {
      DropZonePickerLayout {
        Image(systemName: "folder")
          .foregroundStyle(palette.secondary)
        Text(selectedProjectTitle)
          .fontWeight(.semibold)
          .pinaxBody()
          .lineLimit(1)
          .truncationMode(.middle)
        Image(systemName: "chevron.down")
          .imageScale(.small)
          .foregroundStyle(palette.secondary)
        if let name = model.libraryName {
          Text(name)
            .fontWeight(.regular)
            .foregroundStyle(palette.secondary)
            .pinaxSecondary()
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
      .fontWeight(.medium)
      .dropZoneLayout(.projectPicker)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(DropZonePillButtonStyle())
    .help(projectPickerHelp)
    .accessibilityLabel(projectPickerLabel)
  }

  var projectPickerHelp: String {
    model.libraryName.map { "Upload into \($0)" } ?? "Upload into"
  }

  var projectPickerLabel: String {
    "Project: \(selectedProjectTitle)" + (model.libraryName.map { ", Library: \($0)" } ?? "")
  }

  private var selectedProjectTitle: String {
    guard let slug = model.selectedProjectSlug else { return "All Projects" }
    return model.projects.first { $0.slug == slug }?.name ?? "All Projects"
  }

  /// The selected project's name for the empty and drag-over words; nil
  /// (or a project that is gone) is no project.
  private var selectedProjectName: String? {
    guard let slug = model.selectedProjectSlug else { return nil }
    return model.projects.first { $0.slug == slug }?.name
  }

  /// What the empty and drag-over states say, from the model.
  var emptyStateContent: DropZoneEmptyState {
    DropZoneEmptyState(
      projectName: selectedProjectName,
      setUpBackend: model.hasBackend ? nil : { [model] in model.onSetUpBackend?() })
  }

  var dragOverlayContent: DropZoneDragOverlay {
    DropZoneDragOverlay(
      fileURLs: model.draggedFileURLs, promisedImages: model.draggedImages.promisedImages,
      projectName: selectedProjectName,
      reviews: model.dropReviews, reducesMotion: reducesMotion)
  }

  /// The empty state's viewfinder, which a drag keeps as it is — same
  /// place, same ink.
  var viewfinder: DropZoneViewfinder {
    DropZoneViewfinder(ink: palette.ink)
  }

  /// Under a drag, a thin wash over the whole panel, edge to edge and top to
  /// bottom; the header floats above it.
  private var dragScrim: some View {
    palette.dropWash
      .clipShape(
        RoundedRectangle(cornerRadius: DesignMetrics.dropZone.panelRadius, style: .continuous))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .dropZoneLayout(.dropOverlay)
      .allowsHitTesting(false)
  }

  private var cardsList: some View {
    ScrollView {
      LazyVStack(spacing: DesignMetrics.dropZone.listGap) {
        ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
          ResultCardView(card: card, model: model, state: state)
            .transition(motion.cardTransition(index: index, reducesMotion: reducesMotion))
        }
      }
      .animation(motion.cardShift(reducesMotion: reducesMotion), value: model.cards.map(\.id))
      // Room for a hovered card's shadow; the cards keep their width.
      .padding(.horizontal, DesignMetrics.dropZone.cardHoverShadowRadius)
    }
    .scrollIndicators(.hidden)
    .padding(.horizontal, -DesignMetrics.dropZone.cardHoverShadowRadius)
    .frame(maxHeight: .infinity)
  }

  /// Shelf: two columns of large thumbnails, newest first, read
  /// left to right.
  private var shelf: some View {
    ScrollView {
      LazyVGrid(
        columns: Array(
          repeating: GridItem(
            .flexible(), spacing: DesignMetrics.dropZone.shelfColumnGap, alignment: .top),
          count: 2),
        spacing: DesignMetrics.dropZone.shelfRowGap
      ) {
        ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
          ShelfCellView(card: card, model: model, state: state)
            .transition(motion.cardTransition(index: index, reducesMotion: reducesMotion))
        }
      }
      .animation(motion.cardShift(reducesMotion: reducesMotion), value: model.cards.map(\.id))
      // Room inside the scroll clip for the status drawn outside each
      // image (the ring, the in-library copy); the scroll area grows by
      // the same so the cells stay where they were.
      .padding(DesignMetrics.dropZone.statusOutset)
    }
    .scrollIndicators(.hidden)
    .dropZoneLayout(.scroll)
    .padding(-DesignMetrics.dropZone.statusOutset)
    .frame(maxHeight: .infinity)
  }

  /// The hovered thumbnail, enlarged, over the panel. It lives here
  /// rather than in the card so the list's scroll clip cannot cut it.
  @ViewBuilder
  private var preview: some View {
    if let preview = state.preview,
      let image = model.cards.first(where: { $0.id == preview.cardID })?.thumbnail
    {
      Image(decorative: image, scale: 1)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: preview.frame.width, height: preview.frame.height)
        .clipShape(
          RoundedRectangle(cornerRadius: DesignMetrics.dropZone.previewRadius, style: .continuous))
        .opacity(DesignMetrics.dropZone.previewOpacity)
        .shadow(
          color: Color(nsColor: .shadowColor).opacity(DesignMetrics.dropZone.previewShadowOpacity),
          radius: DesignMetrics.dropZone.previewShadowRadius,
          y: DesignMetrics.dropZone.previewShadowOffset)
        .dropZoneLayout(.preview)
        .padding(.leading, preview.frame.minX)
        .padding(.top, preview.frame.minY)
        .allowsHitTesting(false)
    }
  }
}

/// What the panel's surface holds that is the view's, not the model's: the
/// drop-target flag and the hover preview. Its own object (the controller
/// makes one per panel) so a hosted test can set it — neither a system drag
/// nor a real pointer can be driven under test.
@MainActor
final class DropZoneViewState: ObservableObject {
  struct Preview: Equatable {
    let cardID: UUID
    let frame: CGRect
  }

  @Published var isDropTargeted = false
  /// Settings ▸ Size, pushed by the controller: the hover preview's bounds.
  @Published var panelSize = DropZonePanel.defaultSize
  @Published private(set) var preview: Preview?
  /// Settings ▸ Drop Zone ▸ Layout, pushed by the controller.
  @Published var layout: DropZoneLayout = .list
  /// System Settings ▸ Accessibility ▸ Reduce motion, pushed by the
  /// controller: the upload arc stands still and the fresh-upload glow
  /// goes without fading.
  @Published var reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  /// True while a panel host's window is ordered out so periodic status
  /// timelines avoid firing in the background.
  @Published var isPanelHidden = false
  /// Each card's status motion as drawn (`DropZoneMotionKey`); like
  /// `layoutFrames`, for a test only.
  var motions: [UUID: DropZoneMotion] = [:]
  /// The surface's own motion as drawn (`DropZonePanelMotionKey`); for a
  /// test only.
  var panelMotion: DropZonePanelMotion.Report?
  /// Where each part of the panel last landed (`DropZoneLayoutKey`). Not
  /// published — nothing redraws from it; a test reads it from the panel
  /// the app itself hosts.
  var layoutFrames: [DropZoneLayoutKey.Part: CGRect] = [:]

  /// A thumbnail's hover: shown at once on entry, following the
  /// pointer at a fixed size, gone at once on exit. `location` is in the
  /// panel's space. A card without a cached thumbnail shows nothing — the
  /// preview never fetches.
  func thumbnailHover(
    _ phase: HoverPhase, cardID: UUID, imageSize: CGSize?,
    panelSize: CGSize? = nil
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

/// Where each part of the panel landed, in the panel's space. The panel
/// itself never reads it; a hosted test does, to measure alignment, equal
/// heights and the preview without a screenshot.
struct DropZoneLayoutKey: PreferenceKey {
  enum Role: Hashable {
    case card, thumbnail, text, buttons, filename, statusLayer, statusText, meta, error, retry
    case moveError, emptyState, dropOverlay, panel, preview, projectPicker, projectToken, shelfBar
    case viewfinder, scroll, reviewBar, reviewSwitch, convertPill, remove
    case action(String)
  }

  struct Part: Hashable {
    let card: UUID?
    let role: Role
  }

  static var defaultValue: [Part: CGRect] = [:]
  static func reduce(value: inout [Part: CGRect], nextValue: () -> [Part: CGRect]) {
    value.merge(nextValue()) { _, new in new }
  }
}

/// Controls test-only `GeometryReader` layout frame and motion preference capture
/// for the Drop Zone. Defaults to off in production so the panel incurs zero
/// layout instrumentation overhead, while test runners enable it automatically.
enum DropZoneLayoutCapture {
  static var isEnabled: Bool = {
    NSClassFromString("XCTestCase") != nil
      || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      || ProcessInfo.processInfo.processName.contains("xctest")
      || ProcessInfo.processInfo.processName.contains("swiftpm-testing")
  }()
}

extension View {
  @ViewBuilder
  func dropZoneLayout(_ role: DropZoneLayoutKey.Role, card: UUID? = nil) -> some View {
    if DropZoneLayoutCapture.isEnabled {
      background(
        GeometryReader { proxy in
          Color.clear.preference(
            key: DropZoneLayoutKey.self,
            value: [
              DropZoneLayoutKey.Part(card: card, role: role):
                proxy.frame(in: .named(DropZoneView.space))
            ])
        })
    } else {
      self
    }
  }
}

enum PasteboardWriter {
  static func copy(_ string: String, to pasteboard: NSPasteboard = .general) {
    pasteboard.clearContents()
    pasteboard.setString(string, forType: .string)
  }
}

/// The header's three buttons after the pill: Pin, Settings ▸ Drop Zone
/// and Close, 24 pt each, 1 pt apart, their help below them.
struct DropZoneHeaderButtons: View {
  let isPinned: Bool
  let togglePin: () -> Void
  let openSettings: () -> Void
  let close: () -> Void

  static let settingsSymbol = "gearshape"
  static let settingsHelp = "Settings"

  var body: some View {
    HStack(spacing: DesignMetrics.dropZone.headerGlyphGap) {
      // Pinned, the panel never hides on its own (this run only).
      let pin = isPinned ? "pin.fill" : "pin"
      Button(action: togglePin) {
        Image(systemName: pin)
      }
      .buttonStyle(DropZoneGlyphButtonStyle(symbol: pin, place: .header))
      .dropZoneHelp(isPinned ? "Unpin" : "Pin")
      .accessibilityLabel(isPinned ? "Unpin" : "Pin")
      .dropZoneLayout(.action("Pin"))
      Button(action: openSettings) {
        Image(systemName: Self.settingsSymbol)
      }
      .buttonStyle(DropZoneGlyphButtonStyle(symbol: Self.settingsSymbol, place: .header))
      .dropZoneHelp(Self.settingsHelp)
      .accessibilityLabel(Self.settingsHelp)
      .dropZoneLayout(.action("Settings"))
      Button(action: close) {
        Image(systemName: "xmark.circle.fill")
      }
      .buttonStyle(DropZoneGlyphButtonStyle(symbol: "xmark.circle.fill", place: .header))
      .dropZoneHelp("Close", alignment: .trailing)
      .accessibilityLabel("Close")
      .dropZoneLayout(.action("Close"))
    }
  }
}
