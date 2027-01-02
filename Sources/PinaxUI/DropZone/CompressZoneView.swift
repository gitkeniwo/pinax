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
  @StateObject private var cardPopover = CompressCardPopoverState()
  @State private var panelSize: CGSize = DropZonePanel.defaultSize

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
  /// In compact mode the window is the dragging/empty size: draw the empty
  /// state rather than clipping the recorded list to the smaller panel.
  var showsEmptyState: Bool { isEmpty || state.isCompactMode }

  var body: some View {
    GeometryReader { geometry in
      let size = ZonePanelLayout(size: geometry.size)
      // On a small panel a drag takes the header's place too.
      let dragTakesPanel = size.isSmall && state.isDropTargeted
      ZStack(alignment: .top) {
        belowHeader { content(size) }
          // Snap blur/saturation so RenderBox does not re-execute a full-panel
          // offscreen blur pass on every frame of the drag transition; opacity,
          // wash, viewfinder and overlay still cross-fade smoothly.
          .blur(radius: state.isDropTargeted ? M.dragBlur : 0)
          .saturation(state.isDropTargeted ? M.dragSaturation : 1)
          .animation(nil, value: state.isDropTargeted)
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
        if showsEmptyState || state.isDropTargeted {
          belowHeader(coversHeader: dragTakesPanel) { DropZoneViewfinder(ink: palette.ink) }
            .transition(.opacity)
            .zIndex(2)
        }
        if state.isDropTargeted {
          belowHeader(coversHeader: dragTakesPanel) { dragOverlay }
            .transition(.opacity)
            .zIndex(3)
        }
        header(size)
          .frame(height: M.headerHeight)
          .dropZoneHeaderInsets()
          .opacity(dragTakesPanel ? 0 : 1)
          .allowsHitTesting(!dragTakesPanel)
          .accessibilityHidden(dragTakesPanel)
          .accessibilitySortPriority(1)
          .zIndex(4)
      }
      .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
      .environment(\.zonePanelLayout, size)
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
      bottomReserve: showsEmptyState ? M.panelBottomInset : M.panelBottomInset + M.barHeight)
    .overlay(alignment: .topLeading) {
      CompressCardPopoverOverlay(
        popover: cardPopover, model: model, panelSize: panelSize, reducesMotion: reducesMotion)
    }
    .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
    .coordinateSpace(name: DropZoneView.space)
    .onChange(of: state.isDropTargeted) { _, targeted in
      if targeted { cardPopover.dismiss() }
    }
    .onChange(of: state.layout) { _, _ in cardPopover.dismiss() }
    .onChange(of: showsEmptyState) { _, empty in
      if empty { cardPopover.dismiss() }
    }
    .onChange(of: cardPopover.activeCardID) { oldID, newID in
      if let oldID { state.hover.controlHover(false, cardID: oldID) }
      if let newID {
        state.hover.controlHover(true, cardID: newID)
        state.hover.thumbnailHover(.ended, cardID: newID, imageSize: nil)
      }
    }
    .modifier(DropTarget(model: model, state: state, isOn: !isPreview))
  }

  private struct DropTarget: ViewModifier {
    let model: CompressZoneModel
    let state: DropZoneViewState
    let isOn: Bool

    func body(content: Content) -> some View {
      if isOn {
        content.imageDropTarget(
          acceptsFiles: { !ImageDropReader.compressibleURLs($0).isEmpty }
        ) { drop, _ in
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

  private func belowHeader(
    coversHeader: Bool = false, @ViewBuilder _ content: () -> some View
  ) -> some View {
    VStack(spacing: coversHeader ? 0 : M.headerGap) {
      Color.clear.frame(height: coversHeader ? 0 : M.headerHeight)
      content()
    }
    .dropZoneContentInsets()
  }

  @ViewBuilder
  private func content(_ size: ZonePanelLayout) -> some View {
    if showsEmptyState {
      emptyState(size)
    } else {
      // The cards scroll under the two bottom pills.
      ZStack(alignment: .bottom) {
        Group {
          switch state.layout {
          case .list, .compact: list
          case .shelf: shelf
          }
        }
        .dropZoneUnderBars(bottom: .bar, isSuspended: state.isDropTargeted)
        CompressZoneFooter(model: model)
      }
    }
  }

  private func emptyState(_ size: ZonePanelLayout) -> some View {
    VStack(spacing: size.illustrationGap) {
      ZoneEmptyTablet(kind: .compress)
      VStack(spacing: M.textSpacing) {
        Text(Self.emptyTitle)
          .zoneTitle()
          .foregroundStyle(palette.primary)
        Text(model.destinationSummary)
          .foregroundStyle(palette.secondary)
          .zoneSubtitle()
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
          .zoneTitle(isBold: true)
          .foregroundStyle(palette.primary)
        Text(model.dragDestinationSummary)
          .foregroundStyle(palette.secondary)
          .zoneSubtitle()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(Self.dragTitle), \(model.dragDestinationSummary)")
  }

  private var list: some View {
    ScrollView {
      let compact = state.layout == .compact
      let cards = model.cards
      let cardWidth = max(panelSize.width - 2 * M.panelInset, 0)
      let retentionDays = preferences.retentionDays
      let convertTo = preferences.convertTo
      let convertsToJPEG = preferences.convertsToJPEG
      let defaultQuality = preferences.quality
      let activePopoverID = cardPopover.activeCardID
      let filePlacement = model.settings(for: .file).placement
      let otherAppPlacement = model.settings(for: .otherApp).placement
      let photosPlacement = model.settings(for: .photos).placement
      LazyVStack(spacing: compact ? M.compactGap : M.listGap) {
        if let batch = model.batch {
          CompressBatchCardView(
            batch: batch, model: model, hover: state.hover, reducesMotion: reducesMotion,
            compact: compact
          )
          .equatable()
          .dropZoneEdgeBlur()
        }
        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
          let placement: LocalPlacement =
            switch card.origin {
            case .file: filePlacement
            case .otherApp: otherAppPlacement
            case .photos: photosPlacement
            }
          CompressCardView(
            card: card, model: model, hover: state.hover, popover: cardPopover,
            compact: compact, cardWidth: cardWidth,
            retentionDays: retentionDays, convertTo: convertTo,
            convertsToJPEG: convertsToJPEG, defaultQuality: defaultQuality,
            placement: placement, reducesMotion: reducesMotion,
            isPopoverActive: activePopoverID == card.id
          )
          .equatable()
          .dropZoneEdgeBlur()
          .dropZoneStatusRings()
          .transition(motion.cardTransition(index: index, reducesMotion: reducesMotion))
        }
      }
      .animation(motion.cardShift(reducesMotion: reducesMotion), value: cards.map(\.id))
      // Room for a hovered card's shadow; the cards keep their width.
      .padding(.horizontal, M.cardHoverShadowRadius)
    }
    .scrollIndicators(.hidden)
    .modifier(DismissPopoverOnScroll {
      if cardPopover.mode != nil { cardPopover.dismiss() }
    })
    .padding(.horizontal, -M.cardHoverShadowRadius)
    .frame(maxHeight: .infinity)
  }

  private var shelf: some View {
    ScrollView {
      let cards = model.cards
      let retentionDays = preferences.retentionDays
      let convertTo = preferences.convertTo
      let convertsToJPEG = preferences.convertsToJPEG
      let defaultQuality = preferences.quality
      let activePopoverID = cardPopover.activeCardID
      let filePlacement = model.settings(for: .file).placement
      let otherAppPlacement = model.settings(for: .otherApp).placement
      let photosPlacement = model.settings(for: .photos).placement
      VStack(spacing: M.shelfRowGap) {
        if let batch = model.batch {
          CompressBatchCardView(
            batch: batch, model: model, hover: state.hover, reducesMotion: reducesMotion
          )
          .equatable()
          .dropZoneEdgeBlur()
        }
        LazyVGrid(
          columns: Array(
            repeating: GridItem(.flexible(), spacing: M.shelfColumnGap), count: 2),
          spacing: M.shelfRowGap
        ) {
          ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
            let placement: LocalPlacement =
              switch card.origin {
              case .file: filePlacement
              case .otherApp: otherAppPlacement
              case .photos: photosPlacement
              }
            CompressShelfCell(
              card: card, model: model, hover: state.hover, popover: cardPopover,
              retentionDays: retentionDays, convertTo: convertTo,
              convertsToJPEG: convertsToJPEG, defaultQuality: defaultQuality,
              placement: placement, reducesMotion: reducesMotion,
              isPopoverActive: activePopoverID == card.id
            )
            .equatable()
            .dropZoneEdgeBlur()
            .dropZoneStatusRings()
            .transition(motion.cardTransition(index: index, reducesMotion: reducesMotion))
          }
        }
      }
      .animation(motion.cardShift(reducesMotion: reducesMotion), value: cards.map(\.id))
      .padding(M.statusOutset)
    }
    .scrollIndicators(.hidden)
    .modifier(DismissPopoverOnScroll {
      if cardPopover.mode != nil { cardPopover.dismiss() }
    })
    .padding(-M.statusOutset)
    .frame(maxHeight: .infinity)
  }

  private func header(_ size: ZonePanelLayout) -> some View {
    HStack(spacing: M.headerSpacing) {
      quickMenu(size)
      DropZoneHeaderButtons(
        isCollapsed: size.collapsesHeader,
        isPinned: model.isPinned, togglePin: model.togglePin,
        openGallery: { [model] in model.onOpenGallery?() },
        openSettings: { [model] in model.onOpenDropZoneSettings?() },
        close: model.dismiss)
    }
  }

  /// The header pill: Compress, and behind it the quick settings.
  private func quickMenu(_ size: ZonePanelLayout) -> some View {
    Menu {
      Picker(Self.qualityMenuTitle(preferences.scaleMode), selection: $preferences.quality) {
        ForEach(Self.qualityChoices(current: preferences.quality), id: \.self) { quality in
          Text(preferences.scaleMode.formattedPercent(for: quality.percent)).tag(quality)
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
      Toggle(CompressSettingsPane.metadataTitle, isOn: $preferences.keepsMetadata)
      Divider()
      convertAllMenu
      Button("Compress Settings…") { model.onOpenSettings?() }
      if size.collapsesHeader {
        DropZoneCollapsedMenuItems(
          openGallery: { [model] in model.onOpenGallery?() },
          openSettings: { [model] in model.onOpenDropZoneSettings?() })
      }
    } label: {
      DropZonePickerLayout(isTight: size.collapsesHeader) {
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

  static let convertAllTitle = "Convert All to"

  /// Every image in the zone to one format, this once.
  private var convertAllMenu: some View {
    let shared = model.sharedOutput
    return Menu(Self.convertAllTitle) {
      ForEach(BatchCompressParameters.ConvertTo.allCases, id: \.self) { value in
        let output = Self.output(value)
        Toggle(
          value.title,
          isOn: Binding(
            get: { shared == output },
            set: { _ in model.convertAll(to: output) }))
      }
    }
    .disabled(model.convertibleCards.isEmpty)
  }

  private static func output(_ value: BatchCompressParameters.ConvertTo) -> LocalOutputFormat {
    switch value {
    case .keepFormat: .keepFormat
    case .jpeg: .jpeg
    case .png: .png
    case .webp: .webp
    }
  }

  static func qualityMenuTitle(_ mode: CompressionScaleMode) -> String {
    mode == .quality ? "Compression Quality" : mode.rowTitle
  }

  /// Every 5 % of strength up to 85, and the current value where it is not one.
  static func qualityChoices(current: CompressionQuality) -> [CompressionQuality] {
    var choices = stride(from: 5, through: 85, by: 5).map { CompressionQuality($0) }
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

private struct DismissPopoverOnScroll: ViewModifier {
  let action: () -> Void

  func body(content: Content) -> some View {
    if #available(macOS 15.0, *) {
      content.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: {
        old, new in
        if abs(old - new) > 0.5 { action() }
      }
    } else {
      content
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
    let showsClear = !processing && (!model.cards.isEmpty || model.batch != nil)
    CompressZoneFooterBody(
      words: words, processing: processing, showsClear: showsClear,
      onStopAll: { model.stopAll() }, onClearAll: { model.clearAll() }
    )
    .equatable()
  }
}

private struct CompressZoneFooterBody: View, Equatable {
  let words: CompressZoneFooter.Words
  let processing: Bool
  let showsClear: Bool
  let onStopAll: () -> Void
  let onClearAll: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.words == rhs.words && lhs.processing == rhs.processing && lhs.showsClear == rhs.showsClear
  }

  var body: some View {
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
        Button(CompressZoneView.stopAll, action: onStopAll)
          .buttonStyle(DropZoneBarButtonStyle())
      } else if showsClear {
        Button(CompressZoneView.clearAll, action: onClearAll)
          .buttonStyle(DropZoneBarButtonStyle())
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func summary(_ words: CompressZoneFooter.Words, before: Bool) -> some View {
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
