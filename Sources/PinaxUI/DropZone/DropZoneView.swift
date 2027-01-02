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
  @ObservedObject private var reviewSettings: DropZoneReviewSettingsState
  /// Settings ▸ Drop Zone's preview: drawn the same, but no drop target,
  /// and nothing reported back for the app's own panel to read.
  let isPreview: Bool
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  public init(model: DropZoneModel) {
    self.init(model: model, state: DropZoneViewState())
  }

  init(model: DropZoneModel, state: DropZoneViewState, isPreview: Bool = false) {
    self.model = model
    self.state = state
    self.reviewSettings = state.reviewSettings
    self.isPreview = isPreview
  }

  private var glass: DropZoneGlass {
    DropZoneGlass(transparency: state.transparency, reduceTransparency: reduceTransparency)
  }
  private var palette: DropZonePalette { .of(colorScheme).glass(glass) }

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

  /// In compact mode the panel is the dragging/empty size, so even with
  /// existing cards it draws the empty state instead of a clipped list.
  private var showsEmptyState: Bool { model.cards.isEmpty || state.isCompactMode }

  public var body: some View {
    GeometryReader { geometry in
      let size = ZonePanelLayout(size: geometry.size)
      ZStack(alignment: .top) {
        layer(.content, size).zIndex(Layer.content.rawValue)
        layer(.scrim, size).zIndex(Layer.scrim.rawValue)
        layer(.viewfinder, size).zIndex(Layer.viewfinder.rawValue)
        layer(.dragContent, size).zIndex(Layer.dragContent.rawValue)
        layer(.header, size).zIndex(Layer.header.rawValue)
      }
      .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
      .environment(\.zonePanelLayout, size)
    }
    // A drag entering or leaving: blur, saturation, fade and scrim together.
    .animation(motion.drag(reducesMotion: reducesMotion), value: state.isDropTargeted)
    // Outside the drag's, so a drop that fills an empty panel keeps the
    // drag's timing; only the last card leaving takes this one.
    .animation(cardsClear, value: model.cards.isEmpty)
    .foregroundStyle(palette.primary)
    .tint(palette.accent)
    .environment(\.dropZoneGlass, glass)
    // Settings ▸ Size: the panel sets the size; the root fills it.
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .dropZoneLayout(.panel)
    .glassBackground(
      in: RoundedRectangle(cornerRadius: DesignMetrics.dropZone.panelRadius, style: .continuous),
      tint: palette.panelTint, rim: palette.panelRim)
    .overlay(alignment: .topLeading) { preview }
    .overlay(alignment: .topLeading) {
      DropZoneReviewSettingsOverlay(
        popover: reviewSettings, model: model, hover: state.hover,
        isCompact: state.layout == .compact, isShelf: state.layout == .shelf,
        reducesMotion: reducesMotion)
    }
    .onChange(of: state.isDropTargeted) { _, _ in reviewSettings.dismiss() }
    .onChange(of: state.layout) { _, _ in reviewSettings.dismiss() }
    .onChange(of: state.isPanelHidden) { _, _ in reviewSettings.dismiss() }
    .onChange(of: model.reviewBatch) { _, _ in reviewSettings.dismiss() }
    // Help that would reach Review's bar goes above its button.
    .dropZoneHelpLayer(
      bottomReserve: showsEmptyState
        ? DesignMetrics.dropZone.panelBottomInset
        : model.isReviewing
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
          .imageDropTarget(
            acceptsFiles: { !ImageDropReader.uploadableFiles($0).isEmpty }
          ) { drop, modifiers in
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
  private func layer(_ layer: Layer, _ size: ZonePanelLayout) -> some View {
    // On a small panel a drag takes the header's place too.
    let dragTakesPanel = size.isSmall && state.isDropTargeted
    switch layer {
    case .content:
      belowHeader {
        content
          // Whenever a drag hovers the panel,
          // over the empty state and over existing cards alike, what is
          // there blurs and fades under the drag-over state. Blur and
          // saturation snap instead of interpolating per frame over the live
          // ScrollView; opacity, wash, viewfinder and overlay fade smoothly.
          .blur(radius: state.isDropTargeted ? DesignMetrics.dropZone.dragBlur : 0)
          .saturation(state.isDropTargeted ? DesignMetrics.dropZone.dragSaturation : 1)
          .animation(nil, value: state.isDropTargeted)
          .opacity(state.isDropTargeted ? DesignMetrics.dropZone.dragContentOpacity : 1)
      }
    case .scrim:
      if state.isDropTargeted { dragScrim.transition(.opacity) }
    case .viewfinder:
      if showsEmptyState || state.isDropTargeted {
        belowHeader(coversHeader: dragTakesPanel) { viewfinder.dropZoneLayout(.viewfinder) }
          .transition(.opacity)
      }
    case .dragContent:
      if state.isDropTargeted {
        belowHeader(coversHeader: dragTakesPanel) { dragOverlayContent }.transition(.opacity)
      }
    case .header:
      header(size)
        .frame(height: DesignMetrics.dropZone.headerHeight)
        .dropZoneHeaderInsets()
        .opacity(dragTakesPanel ? 0 : 1)
        .allowsHitTesting(!dragTakesPanel)
        .accessibilityHidden(dragTakesPanel)
        // Drawn last, read first.
        .accessibilitySortPriority(1)
    }
  }

  /// The content area: the panel inset all round, below the header's slot,
  /// or over it too.
  private func belowHeader(
    coversHeader: Bool = false, @ViewBuilder _ content: () -> some View
  ) -> some View {
    VStack(spacing: coversHeader ? 0 : DesignMetrics.dropZone.headerGap) {
      Color.clear.frame(height: coversHeader ? 0 : DesignMetrics.dropZone.headerHeight)
      content()
    }
    .dropZoneContentInsets()
  }

  @ViewBuilder
  private var content: some View {
    if showsEmptyState {
      emptyStateContent
    } else {
      // The cards scroll under Review's floating pills, as the compress
      // zone's.
      ZStack(alignment: .bottom) {
        Group {
          switch state.layout {
          case .list, .compact: cardsList
          case .shelf: shelf
          }
        }
        .dropZoneUnderBars(
          bottom: model.isReviewing ? .review : .edge, isSuspended: state.isDropTargeted)
        if model.isReviewing {
          DropZoneReviewBar(model: model, settings: reviewSettings, handlesKeys: !isPreview)
            .dropZoneLayout(.reviewBar)
            .transition(motion.reviewBarTransition)
        }
      }
      .animation(
        motion.reviewBar(showing: model.isReviewing, reducesMotion: reducesMotion),
        value: model.isReviewing)
    }
  }

  func header(_ size: ZonePanelLayout) -> some View {
    HStack(spacing: DesignMetrics.dropZone.headerSpacing) {
      projectPicker(size)
      DropZoneHeaderButtons(
        isCollapsed: size.collapsesHeader,
        isPinned: model.isPinned, togglePin: model.togglePin,
        openGallery: { [model] in model.onOpenGallery?() },
        openSettings: { [model] in model.onOpenDropZoneSettings?() },
        close: model.dismiss)
    }
  }

  /// The app's current project as a framed pill: All Projects uploads into no
  /// project.
  private func projectPicker(_ size: ZonePanelLayout) -> some View {
    Menu {
      Picker("Project", selection: $model.selectedProjectSlug) {
        Text("All Projects").tag(String?.none)
        ForEach(model.projects, id: \.slug) { project in
          Text(project.name).tag(String?.some(project.slug))
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
      if size.collapsesHeader {
        DropZoneCollapsedMenuItems(
          openGallery: { [model] in model.onOpenGallery?() },
          openSettings: { [model] in model.onOpenDropZoneSettings?() })
      }
    } label: {
      DropZonePickerLayout(isTight: size.collapsesHeader) {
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
        if !size.collapsesHeader, let name = model.libraryName {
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
      let compact = state.layout == .compact
      LazyVStack(
        spacing: compact ? DesignMetrics.dropZone.compactGap : DesignMetrics.dropZone.listGap
      ) {
        ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
          ResultCardView(card: card, model: model, state: state, compact: compact)
            .equatable()
            .dropZoneEdgeBlur()
            .dropZoneStatusRings()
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
            .equatable()
            .dropZoneEdgeBlur()
            .dropZoneStatusRings()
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

  /// The Shelf's hovered thumbnail, enlarged, over the panel.
  private var preview: some View {
    DropZoneShelfPreview(hover: state.hover) { [model] id in
      model.cards.first(where: { $0.id == id })?.thumbnail
    }
  }
}

/// What the panel's surface holds that is the view's, not the model's: the
/// drop-target flag and the hover preview. Its own object (the controller
/// makes one per panel) so a hosted test can set it — neither a system drag
/// nor a real pointer can be driven under test.
@MainActor
final class DropZoneViewState: ObservableObject {
  @Published var isDropTargeted = false
  /// Settings ▸ Size, pushed by the controller: the hover previews' bounds.
  @Published var panelSize = DropZonePanel.defaultSize {
    didSet { hover.panelSize = panelSize }
  }
  /// The hovered image, enlarged. Its own object, which the cards do not
  /// observe, so the pointer's moves never redraw the list.
  let hover = DropZoneHoverPreview()
  /// Review's open settings popover. Its own object for the same reason.
  let reviewSettings = DropZoneReviewSettingsState()
  /// Settings ▸ Drop Zone ▸ Layout, pushed by the controller.
  @Published var layout: DropZoneLayout = .list
  /// Settings ▸ Drop Zone ▸ Look ▸ Transparency, pushed by the controller.
  @Published var transparency = DropZoneTransparency.standard
  /// System Settings ▸ Accessibility ▸ Reduce motion, pushed by the
  /// controller: the upload arc stands still and the fresh-upload glow
  /// goes without fading.
  @Published var reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  /// True while a panel host's window is ordered out so periodic status
  /// timelines avoid firing in the background.
  @Published var isPanelHidden = false
  /// True while the panel is at its compact dragging/empty size: both zone
  /// views draw the empty state rather than a results list clipped by the
  /// smaller window.
  @Published var isCompactMode = false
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

/// The header's Gallery and Settings, in the pill's menu on a panel too
/// narrow for their buttons.
struct DropZoneCollapsedMenuItems: View {
  static let settingsTitle = "Drop Zone Settings…"

  let openGallery: () -> Void
  let openSettings: () -> Void

  var body: some View {
    Divider()
    Button(DropZoneHeaderButtons.galleryHelp, action: openGallery)
    Button(Self.settingsTitle, action: openSettings)
  }
}

/// The header's four buttons after the pill: Pin, Gallery, Settings ▸ Drop
/// Zone and Close, 24 pt each, 1 pt apart, their help below them. Collapsed,
/// Pin and Close only.
struct DropZoneHeaderButtons: View {
  var isCollapsed = false
  let isPinned: Bool
  let togglePin: () -> Void
  let openGallery: () -> Void
  let openSettings: () -> Void
  let close: () -> Void

  static let gallerySymbol = "photo.stack"
  static let galleryHelp = "Gallery"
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
      if !isCollapsed {
        Button(action: openGallery) {
          Image(systemName: Self.gallerySymbol)
        }
        .buttonStyle(DropZoneGlyphButtonStyle(symbol: Self.gallerySymbol, place: .header))
        .dropZoneHelp(Self.galleryHelp)
        .accessibilityLabel(Self.galleryHelp)
        .dropZoneLayout(.action("Gallery"))
        Button(action: openSettings) {
          Image(systemName: Self.settingsSymbol)
        }
        .buttonStyle(DropZoneGlyphButtonStyle(symbol: Self.settingsSymbol, place: .header))
        .dropZoneHelp(Self.settingsHelp)
        .accessibilityLabel(Self.settingsHelp)
        .dropZoneLayout(.action("Settings"))
      }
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
