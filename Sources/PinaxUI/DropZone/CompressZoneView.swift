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
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  init(model: CompressZoneModel, state: DropZoneViewState, isPreview: Bool = false) {
    self.model = model
    self.state = state
    self.preferences = model.preferences
    self.isPreview = isPreview
  }

  private var glass: DropZoneGlass {
    DropZoneGlass(transparency: state.transparency, reduceTransparency: reduceTransparency)
  }
  private var palette: DropZonePalette { .of(colorScheme).glass(glass) }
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
    .environment(\.dropZoneGlass, glass)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .glassBackground(
      in: RoundedRectangle(cornerRadius: M.panelRadius, style: .continuous),
      tint: palette.panelTint, rim: palette.panelRim)
    .overlay(alignment: .topLeading) { preview }
    // Help that would reach the bottom pills goes above its button.
    .dropZoneHelpLayer(
      bottomReserve: isEmpty ? M.panelBottomInset : M.panelBottomInset + M.barHeight)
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
      // The cards scroll under the two bottom pills.
      ZStack(alignment: .bottom) {
        Group {
          switch state.layout {
          case .list, .compact: list
          case .shelf: shelf
          }
        }
        .dropZoneUnderBars(bottom: .bar)
        CompressZoneFooter(model: model)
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
      let compact = state.layout == .compact
      LazyVStack(spacing: compact ? M.compactGap : M.listGap) {
        if let batch = model.batch {
          CompressBatchCardView(batch: batch, model: model, state: state, compact: compact)
            .dropZoneEdgeBlur()
        }
        ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
          CompressCardView(card: card, model: model, state: state, compact: compact)
            .dropZoneEdgeBlur(liveUntil: compact ? nil : card.statusRingEnds)
            .dropZoneStatusRings()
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
            .dropZoneEdgeBlur()
        }
        LazyVGrid(
          columns: Array(
            repeating: GridItem(.flexible(), spacing: M.shelfColumnGap), count: 2),
          spacing: M.shelfRowGap
        ) {
          ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
            CompressShelfCell(card: card, model: model, state: state)
              .dropZoneEdgeBlur(liveUntil: card.statusRingEnds)
              .dropZoneStatusRings()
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
      DropZoneHeaderButtons(
        isPinned: model.isPinned, togglePin: model.togglePin,
        openSettings: { [model] in model.onOpenDropZoneSettings?() },
        close: model.dismiss)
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

  /// The Shelf's hovered thumbnail, enlarged, over the panel.
  private var preview: some View {
    DropZoneShelfPreview(hover: state.hover) { [model] id in
      model.cards.first(where: { $0.id == id })?.thumbnail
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
    let processing = model.isProcessing
    let words = Self.words(processing: processing, progress: model.progress, totals: model.totals)
    HStack(spacing: M.barGap) {
      // Where the whole total does not fit, the size before goes first;
      // the saving always stays.
      ViewThatFits(in: .horizontal) {
        summary(words, before: true)
        summary(words, before: false)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, M.barSummaryPadding)
      .modifier(DropZoneBarPill())
      if processing {
        Button(CompressZoneView.stopAll) { model.stopAll() }
          .buttonStyle(DropZoneBarButtonStyle())
      } else if !model.cards.isEmpty || model.batch != nil {
        Button(CompressZoneView.clearAll) { model.clearAll() }
          .buttonStyle(DropZoneBarButtonStyle())
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func summary(_ words: Words, before: Bool) -> some View {
    let palette = DropZonePalette.of(colorScheme)
    let rest = before ? words.rest : (words.rest.components(separatedBy: " → ").last ?? "")
    return HStack(spacing: M.barSummaryGap) {
      Text(words.lead).fontWeight(.semibold).foregroundStyle(palette.primary)
      if !rest.isEmpty {
        Text(rest)
      }
      if let percent = words.percent {
        DropZoneSavingMark(percent: percent, isSaving: words.isSaving)
      }
      if let failed = words.failed {
        Text(failed).foregroundStyle(palette.failed)
      }
    }
    .foregroundStyle(palette.secondary)
    .pinaxBarLabel()
    .monospacedDigit()
    .lineLimit(1)
    .fixedSize()
  }
}
