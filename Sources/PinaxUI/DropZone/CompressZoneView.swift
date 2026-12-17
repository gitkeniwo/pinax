import AppKit
import CatalogCore
import SwiftUI

/// The compress zone's surface, built from the upload zone's parts: the
/// same glass, viewfinder, scrim and photo stack, the same cards and the
/// same header shape, with its own words, model and footer.
struct CompressZoneView: View {
  @ObservedObject var model: CompressZoneModel
  @ObservedObject var state: DropZoneViewState
  @ObservedObject var preferences: LocalCompressPreferences
  /// Settings ▸ Drop Zone's preview: drawn the same, no drop target.
  let isPreview: Bool
  @Environment(\.colorScheme) private var colorScheme

  init(model: CompressZoneModel, state: DropZoneViewState, isPreview: Bool = false) {
    self.model = model
    self.state = state
    self.preferences = model.preferences
    self.isPreview = isPreview
  }

  private var palette: DropZonePalette { .of(colorScheme) }
  private var reducesMotion: Bool { state.reducesMotion }
  private var motion: DropZonePanelMotion.Type { DropZonePanelMotion.self }
  private typealias M = DesignMetrics.dropZone

  static let emptyTitle = "Drop images to compress"
  static let dragTitle = "Drop to compress"
  static let headerTitle = "Compress"
  static let stopAll = "Stop All"
  static let clearAll = "Clear All"

  private var isEmpty: Bool { model.cards.isEmpty && model.batch == nil }

  var body: some View {
    ZStack(alignment: .top) {
      belowHeader { content }
        .blur(radius: state.isDropTargeted ? M.dragBlur : 0)
        .saturation(state.isDropTargeted ? M.dragSaturation : 1)
        .opacity(state.isDropTargeted ? M.dragContentOpacity : 1)
        .zIndex(0)
      if state.isDropTargeted {
        palette.dropWash
          .clipShape(RoundedRectangle(cornerRadius: M.panelRadius, style: .continuous))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .allowsHitTesting(false)
          .transition(.opacity)
          .zIndex(1)
      }
      if isEmpty || state.isDropTargeted {
        belowHeader { DropZoneViewfinder(ink: palette.ink) }
          .transition(.opacity)
          .zIndex(2)
      }
      if state.isDropTargeted {
        belowHeader { dragOverlay }
          .transition(.opacity)
          .zIndex(3)
      }
      header
        .frame(height: M.headerHeight)
        .dropZoneHeaderInsets()
        .accessibilitySortPriority(1)
        .zIndex(4)
    }
    .animation(motion.drag(reducesMotion: reducesMotion), value: state.isDropTargeted)
    .animation(motion.cardRemoval(reducesMotion: reducesMotion), value: isEmpty)
    .foregroundStyle(palette.primary)
    .tint(palette.accent)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .glassBackground(
      in: RoundedRectangle(cornerRadius: M.panelRadius, style: .continuous),
      tint: palette.panelTint, rim: palette.panelRim)
    .overlay(alignment: .topLeading) { preview }
    .coordinateSpace(name: DropZoneView.space)
    .modifier(DropTarget(model: model, state: state, isOn: !isPreview))
  }

  private struct DropTarget: ViewModifier {
    let model: CompressZoneModel
    let state: DropZoneViewState
    let isOn: Bool

    func body(content: Content) -> some View {
      if isOn {
        content.imageDropTarget { drop, _ in
          switch drop {
          case .files(let urls): model.drop(fileURLs: urls)
          case .images(let images): model.drop(images: images)
          }
        } isTargeted: { targeted in
          state.isDropTargeted = targeted
        }
      } else {
        content
      }
    }
  }

  private func belowHeader(@ViewBuilder _ content: () -> some View) -> some View {
    VStack(spacing: M.headerGap) {
      Color.clear.frame(height: M.headerHeight)
      content()
    }
    .dropZoneContentInsets()
  }

  @ViewBuilder
  private var content: some View {
    if isEmpty {
      emptyState
    } else {
      // No gap above the footer: the list scrolls up to its rule.
      VStack(spacing: DesignMetrics.spacing.none) {
        switch state.layout {
        case .list: list
        case .shelf: shelf
        }
        CompressZoneFooter(model: model)
          .padding(.horizontal, -M.panelInset)
          .padding(.bottom, -M.panelBottomInset)
      }
    }
  }

  private var emptyState: some View {
    VStack(spacing: M.illustrationGap) {
      ZoneTablet(kind: .compress)
      VStack(spacing: M.textSpacing) {
        Text(Self.emptyTitle)
          .pinaxTitle()
          .foregroundStyle(palette.primary)
        Text(model.destinationSummary)
          .foregroundStyle(palette.secondary)
          .pinaxSecondary()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var dragOverlay: some View {
    ZoneDragLayout(
      kind: .compress, drag: model.draggedImages, reducesMotion: reducesMotion
    ) {
      VStack(spacing: M.textSpacing) {
        Text(Self.dragTitle)
          .pinaxTitle()
          .fontWeight(.bold)
          .foregroundStyle(palette.primary)
        Text(model.dragDestinationSummary)
          .foregroundStyle(palette.secondary)
          .pinaxSecondary()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(Self.dragTitle), \(model.dragDestinationSummary)")
  }

  private var list: some View {
    ScrollView {
      LazyVStack(spacing: M.listGap) {
        if let batch = model.batch {
          CompressBatchCardView(batch: batch, model: model, state: state)
        }
        ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
          CompressCardView(card: card, model: model, state: state)
            .transition(motion.cardTransition(index: index, reducesMotion: reducesMotion))
        }
      }
      .animation(motion.cardShift(reducesMotion: reducesMotion), value: model.cards.map(\.id))
      // Room for a hovered card's shadow; the cards keep their width.
      .padding(.horizontal, M.cardHoverShadowRadius)
    }
    .scrollIndicators(.hidden)
    .padding(.horizontal, -M.cardHoverShadowRadius)
    .frame(maxHeight: .infinity)
  }

  private var shelf: some View {
    ScrollView {
      VStack(spacing: M.shelfRowGap) {
        if let batch = model.batch {
          CompressBatchCardView(batch: batch, model: model, state: state)
        }
        LazyVGrid(
          columns: Array(
            repeating: GridItem(.flexible(), spacing: M.shelfColumnGap), count: 2),
          spacing: M.shelfRowGap
        ) {
          ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
            CompressShelfCell(card: card, model: model, state: state)
              .transition(motion.cardTransition(index: index, reducesMotion: reducesMotion))
          }
        }
      }
      .animation(motion.cardShift(reducesMotion: reducesMotion), value: model.cards.map(\.id))
      .padding(M.statusOutset)
    }
    .scrollIndicators(.hidden)
    .padding(-M.statusOutset)
    .frame(maxHeight: .infinity)
  }

  private var header: some View {
    HStack(spacing: M.headerSpacing) {
      quickMenu
      Button {
        model.togglePin()
      } label: {
        Image(systemName: model.isPinned ? "pin.fill" : "pin")
      }
      .buttonStyle(DropZoneIconButtonStyle.header)
      .dropZoneHelp(model.isPinned ? "Unpin" : "Pin", below: true)
      .accessibilityLabel(model.isPinned ? "Unpin" : "Pin")
      Button {
        model.dismiss()
      } label: {
        Image(systemName: "xmark.circle.fill")
      }
      .buttonStyle(DropZoneIconButtonStyle.header)
      .dropZoneHelp("Close", alignment: .trailing, below: true)
      .accessibilityLabel("Close")
    }
  }

  /// The header pill: Compress, and behind it the quick settings.
  private var quickMenu: some View {
    Menu {
      Picker("Quality", selection: $preferences.quality) {
        ForEach(Self.qualityChoices(current: preferences.quality), id: \.self) { quality in
          Text("\(quality.percent)%").tag(quality)
        }
      }
      Picker(CompressSettingsPane.sameFormatTitle, selection: $preferences.sameFormat) {
        Text(CompressSameFormatChoice.replace.label).tag(CompressSameFormatChoice.replace)
        Text(CompressSameFormatChoice.beside.label).tag(CompressSameFormatChoice.beside)
        if preferences.sameFormatFolder != nil {
          Text(preferences.sameFormatFolder.map { "Save to \($0.lastPathComponent)" } ?? "")
            .tag(CompressSameFormatChoice.folder)
        }
      }
      Divider()
      Button("Compress Settings…") { model.onOpenSettings?() }
    } label: {
      DropZonePickerLayout {
        Image(systemName: CompressingRing.symbol)
          .foregroundStyle(palette.secondary)
        Text(Self.headerTitle)
          .fontWeight(.semibold)
          .pinaxBody()
          .lineLimit(1)
        Image(systemName: "chevron.down")
          .imageScale(.small)
          .foregroundStyle(palette.secondary)
      }
      .fontWeight(.medium)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(DropZonePillButtonStyle())
    .help(Self.headerTitle)
    .accessibilityLabel(Self.headerTitle)
  }

  /// The quality presets, and the current value where it is not one.
  static func qualityChoices(current: CompressionQuality) -> [CompressionQuality] {
    var choices = (CompressionQuality.ticks + [95]).map { CompressionQuality($0) }
    if !choices.contains(current) { choices.append(current) }
    return choices.sorted()
  }

  @ViewBuilder
  private var preview: some View {
    if let preview = state.preview,
      let image = model.cards.first(where: { $0.id == preview.cardID })?.thumbnail
    {
      Image(decorative: image, scale: 1)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: preview.frame.width, height: preview.frame.height)
        .clipShape(RoundedRectangle(cornerRadius: M.previewRadius, style: .continuous))
        .opacity(M.previewOpacity)
        .shadow(
          color: Color(nsColor: .shadowColor).opacity(M.previewShadowOpacity),
          radius: M.previewShadowRadius, y: M.previewShadowOffset)
        .padding(.leading, preview.frame.minX)
        .padding(.top, preview.frame.minY)
        .allowsHitTesting(false)
    }
  }
}

/// The zone's bottom line: while images compress, `Done 3/9 · Failed 1` and
/// Stop All; after, `4 images · 9,6 MB → 1,6 MB · −83%` and Clear All.
struct CompressZoneFooter: View {
  @ObservedObject var model: CompressZoneModel
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  /// The words, apart from the view: the bold lead and the rest.
  struct Words: Equatable {
    var lead: String
    var rest: String
    var failed: String?
    var percent: String?
    var isSaving = false
  }

  static func words(processing: Bool, progress: (done: Int, total: Int, failed: Int), totals: LocalCompressTotals)
    -> Words
  {
    if processing {
      return Words(
        lead: "Done \(progress.done)/\(progress.total)", rest: "",
        failed: progress.failed > 0 ? "Failed \(progress.failed)" : nil)
    }
    var words = Words(lead: totals.files == 1 ? "1 image" : "\(totals.files) images", rest: "")
    if totals.compressed > 0 {
      words.rest = "\(PinaxFormat.fileSize(totals.bytesBefore)) → \(PinaxFormat.fileSize(totals.bytesAfter))"
      words.percent = CompressCardStatus.percent(
        before: Int(totals.bytesBefore), after: Int(totals.bytesAfter))
      words.isSaving = totals.bytesAfter < totals.bytesBefore
    }
    return words
  }

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    let processing = model.isProcessing
    let words = Self.words(processing: processing, progress: model.progress, totals: model.totals)
    HStack(spacing: M.reviewButtonGap) {
      summary(words, palette)
      Spacer(minLength: 0)
      if processing {
        Button(CompressZoneView.stopAll) { model.stopAll() }
          .buttonStyle(ReviewButtonStyle(isPrimary: false))
      } else if !model.cards.isEmpty || model.batch != nil {
        Button(CompressZoneView.clearAll) { model.clearAll() }
          .buttonStyle(ReviewButtonStyle(isPrimary: false))
      }
    }
    .dropZoneBarInsets()
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      Rectangle().fill(palette.rule).frame(height: M.reviewBarRule)
    }
  }

  private func summary(_ words: Words, _ palette: DropZonePalette) -> some View {
    var text = Text(words.lead).fontWeight(.semibold).foregroundStyle(palette.primary)
    if !words.rest.isEmpty {
      text = Text("\(text) · \(words.rest)")
    }
    if let percent = words.percent {
      let mark = Text(percent).fontWeight(.semibold)
        .foregroundStyle(words.isSaving ? palette.done : palette.secondary)
      text = Text("\(text) · \(mark)")
    }
    if let failed = words.failed {
      text = Text("\(text) · \(Text(failed).foregroundStyle(palette.failed))")
    }
    return text
      .foregroundStyle(palette.secondary)
      .pinaxSecondary()
      .monospacedDigit()
      .lineLimit(1)
  }
}
