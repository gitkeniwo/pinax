import AppKit
import CatalogCore
import SwiftUI

/// The Library inspector's title for a selection: the stacked square,
/// "15 Images" over "3 folders · 8,2 MB" — the Externals selection's look.
struct LibrarySelectionTitle: View {
  let summary: LibrarySelectionSummary

  var body: some View {
    ColorSquare(
      size: .sidebar, color: PinaxPalette.accent,
      content: .symbol(ExternalsView.selectionSymbol))
    VStack(alignment: .leading, spacing: DesignMetrics.inspectorHeader.titleSpacing) {
      Text(summary.title)
        .pinaxInspectorTitle()
        .lineLimit(1)
      Text(summary.facts)
        .pinaxSecondary()
        .lineLimit(1)
    }
  }
}

/// The top of the inspector for a selection: a 3-column grid of the first
/// thumbnails and a "+N" tile, the size and format pills, then the three
/// batch buttons.
struct LibrarySelectionHero: View {
  @ObservedObject var model: GalleryModel
  let summary: LibrarySelectionSummary

  private typealias Metrics = DesignMetrics.librarySelection

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
      thumbnails
      HStack(spacing: Metrics.rowSpacing) {
        InspectorStatBadge(
          PinaxFormat.fileSize(summary.totalBytes), systemImage: "internaldrive", style: .neutral)
          .help("Total size")
        InspectorStatBadge(summary.formatsText, systemImage: nil, style: .muted)
          .help("Formats")
      }
      batchButtons
        .padding(.top, DesignMetrics.spacing.xs / 2)
    }
  }

  private var thumbnails: some View {
    let layout = LibrarySelectionSummary.thumbnailLayout(count: summary.count)
    let rows = Array(model.selectedRowsInOrder.prefix(layout.shown))
    return LazyVGrid(
      columns: Array(
        repeating: GridItem(.flexible(), spacing: Metrics.gridSpacing),
        count: Metrics.gridColumns),
      spacing: Metrics.gridSpacing
    ) {
      ForEach(rows) { row in
        tile {
          ThumbnailView(
            item: row.item, cache: model.thumbnails, contentMode: .fill, confined: true,
            tier: .compact)
        }
      }
      if layout.more > 0 {
        tile {
          Text("+\(layout.more.formatted())")
            .font(.system(size: Metrics.moreFontSize, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private func tile<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    let shape = RoundedRectangle(
      cornerRadius: DesignMetrics.externalsInspector.previewRadius, style: .continuous)
    return Color.clear
      .frame(maxWidth: .infinity)
      .frame(height: Metrics.tileHeight)
      .overlay { content() }
      .background(PinaxPalette.band, in: shape)
      .clipShape(shape)
      .overlay {
        shape.strokeBorder(
          PinaxPalette.inspectorPreviewRing, lineWidth: DesignMetrics.inspector.previewRingWidth)
      }
  }

  /// Add Tag…, Add to Project…, Archive: the context menu's own actions on
  /// the selection. None is primary.
  private var batchButtons: some View {
    let target = model.selectionTargetIfAny
    let putBack = target.map(model.isArchived) ?? false
    return WeightedRow(spacing: Metrics.rowSpacing) {
      Button {
        if let target {
          model.beginContextTagEditing(for: target, anchor: GalleryModel.inspectorEditorAnchor)
        }
      } label: {
        batchLabel("Add Tag…")
      }
      .modifier(
        AssetContextEditorPopover(
          model: model, rowID: GalleryModel.inspectorEditorAnchor, arrowEdge: .bottom))

      Menu {
        ForEach(model.projects, id: \.slug) { project in
          Button(project.name) {
            guard let target else { return }
            Task { await model.setProjectMembership(true, slug: project.slug, for: target) }
          }
          .disabled(model.selectionMembership(ofProject: project.slug) == true)
        }
      } label: {
        batchLabel("Add to Project…")
      }
      .menuStyle(.button)
      .menuIndicator(.hidden)
      .disabled(model.projects.isEmpty)
      .rowWeight(Metrics.projectButtonWeight)

      Button {
        guard let target else { return }
        Task {
          if putBack { await model.putBack(target) } else { await model.archive(target) }
        }
      } label: {
        batchLabel(putBack ? "Put Back" : "Archive")
      }
    }
    .buttonStyle(InspectorActionPillButtonStyle(height: Metrics.buttonHeight))
    .disabled(model.editor == nil || target == nil || model.isSavingEdit)
  }

  private func batchLabel(_ title: String) -> some View {
    Text(title)
      .lineLimit(1)
      .frame(maxWidth: .infinity)
  }
}

/// The selection's own cards below the hero: Folders, Used In, and an
/// Optimize row when the selection holds images Optimize can measure.
struct LibrarySelectionBands: View {
  @ObservedObject var model: GalleryModel
  let summary: LibrarySelectionSummary
  @State private var showsOptimize = false

  private typealias Metrics = DesignMetrics.librarySelection

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.inspector.bandSpacing) {
      InspectorCardSection(
        "Folders", storageKey: "pinax.inspector.selection.folders",
        count: summary.folders.count.formatted()
      ) {
        VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
          ForEach(Array(summary.folders.enumerated()), id: \.element.id) { index, folder in
            if index > 0 { InspectorCardDivider() }
            folderRow(folder)
          }
        }
      }
      usedInBand
      if let scope = summary.optimize, let optimize = model.optimize {
        InspectorCardSection("Optimize", storageKey: "pinax.inspector.selection.optimize") {
          optimizeRow(scope)
            .popover(isPresented: $showsOptimize, arrowEdge: .leading) {
              OptimizeSelectionPopover(gallery: model, optimize: optimize, scope: scope) {
                showsOptimize = false
              }
            }
        }
      }
    }
  }

  private func folderRow(_ folder: LibrarySelectionSummary.Folder) -> some View {
    HStack(spacing: Metrics.compactRowSpacing) {
      ColorSquare(
        size: .folder,
        color: (folder.path.isEmpty ? SidebarIconTint.backendRoot : .catalog).color,
        content: .symbol(folder.path.isEmpty ? "cloud.fill" : "folder.fill"))
      Text(folder.title)
        .font(.callout)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 0)
      Text(folder.count.formatted())
        .pinaxSecondary()
        .monospacedDigit()
    }
    .compactCardRow()
  }

  private var usedInBand: some View {
    let state = model.selectionUsedIn
    return InspectorCardSection(
      "Used In", storageKey: "pinax.inspector.selection.usedIn",
      count: state.map { $0.files.count.formatted() }
    ) {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
        if let state {
          if state.isUnknown {
            quietLine("Unknown")
          } else if state.files.isEmpty {
            quietLine("Not used")
          } else {
            ForEach(Array(state.files.prefix(SelectionUsedIn.rowLimit).enumerated()), id: \.element.id) {
              index, file in
              if index > 0 { InspectorCardDivider() }
              fileRow(file)
            }
            if let more = state.moreText {
              InspectorCardDivider()
              quietLine(more)
            }
            if let unused = state.unusedText {
              InspectorCardDivider()
              quietLine(unused)
            }
          }
        } else {
          quietLine("—")
        }
      }
    }
  }

  private func fileRow(_ file: SelectionUsedIn.File) -> some View {
    Button {
      if let url = file.url { NSWorkspace.shared.open(url) }
    } label: {
      HStack(spacing: Metrics.compactRowSpacing) {
        Text(file.fileName)
          .pinaxLinkName()
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 0)
        if let line = file.line {
          LineCapsule(line)
        }
      }
      .compactCardRow()
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(file.url == nil)
    .help("\(file.project) · \(file.path)")
  }

  private func quietLine(_ text: String) -> some View {
    Text(text)
      .pinaxSecondary()
      .foregroundStyle(.tertiary)
      .lineLimit(1)
      .compactCardRow()
  }

  private func optimizeRow(_ scope: OptimizeScope) -> some View {
    OptimizeInspectorRow(title: "Measure \(PinaxFormat.count(scope.count, singular: "image"))…") {
      showsOptimize = true
    }
  }
}

/// The inspector's Optimize row: a grey sparkle square, the title, an
/// optional result and a chevron. The popover hangs off it.
struct OptimizeInspectorRow: View {
  let title: String
  var trailing: String? = nil
  let action: () -> Void

  private typealias Metrics = DesignMetrics.librarySelection

  var body: some View {
    Button(action: action) {
      HStack(spacing: Metrics.compactRowSpacing) {
        ColorSquare(size: .folder, color: PinaxPalette.gray, content: .symbol("sparkles"))
        Text(title)
          .font(.callout)
          .lineLimit(1)
        Spacer(minLength: 0)
        if let trailing {
          Text(trailing)
            .pinaxSecondary()
            .monospacedDigit()
            .lineLimit(1)
        }
        Image(systemName: "chevron.right")
          .pinaxGlyph(Metrics.chevronGlyph, weight: .semibold)
          .foregroundStyle(.tertiary)
      }
      .frame(minHeight: Metrics.optimizeRowMinHeight)
      .padding(.horizontal, DesignMetrics.inspectorCard.rowHorizontalPadding)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

extension View {
  /// A row of the selection's compact cards (Folders, Used In).
  fileprivate func compactCardRow() -> some View {
    padding(.horizontal, DesignMetrics.inspectorCard.rowHorizontalPadding)
      .padding(.vertical, DesignMetrics.librarySelection.compactRowVerticalPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Optimize for a selection's images, or for one image: the backend and
/// settings, the quality, the measurement and Replace. Everything it shows
/// lives in the Optimize model, so closing it loses nothing.
struct OptimizeSelectionPopover: View {
  @ObservedObject var gallery: GalleryModel
  @ObservedObject var optimize: OptimizeModel
  let scope: OptimizeScope
  /// Set for the single-image inspector: the popover names the file and
  /// speaks of it alone.
  var image: OptimizeImageSubject? = nil
  let dismiss: () -> Void
  @AppStorage(CompressionScaleMode.storageKey) private var scaleMode: CompressionScaleMode = .quality

  private typealias Metrics = DesignMetrics.librarySelection

  private var key: OptimizeSelectionKey {
    OptimizeSelectionKey(
      backendSlug: scope.backendSlug, assetIDs: scope.assetIDs, quality: optimize.quality)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.popoverSpacing) {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs / 2) {
        Text(
          image.map { "Optimize \($0.fileName)" }
            ?? "Optimize \(PinaxFormat.count(scope.count, singular: "image"))"
        )
        .font(.headline)
        .lineLimit(1)
        .truncationMode(.middle)
        Text("\(scope.backendSlug) · \(optimize.compressionSummaryText)")
          .pinaxSecondary()
          .lineLimit(1)
      }
      if let image {
        imageContent(image)
      } else {
        selectionContent
      }
    }
    .padding(Metrics.popoverPadding)
    .frame(width: Metrics.popoverWidth, alignment: .leading)
    .task { await optimize.refreshOtherRun() }
  }

  private func qualityRow(locked: Bool) -> some View {
    HStack(spacing: Metrics.popoverSpacing) {
      Text(scaleMode.rowTitle)
      SettingsQualitySlider(scaleMode.rowTitle, quality: $optimize.quality, mode: scaleMode)
        .disabled(locked)
    }
  }

  @ViewBuilder
  private var selectionContent: some View {
    let run = optimize.selectionRun(for: key)
    let busy = Self.busyReason(run: run, optimize: optimize)
    qualityRow(locked: Self.isWorking(run) || busy != nil)
    if let box = Self.resultBox(run: run, busy: busy) {
      resultBox(box, working: Self.isWorking(run))
    }
    HStack(spacing: DesignMetrics.spacing.s) {
      Spacer(minLength: 0)
      Button("Open in Reports") {
        dismiss()
        gallery.openInOptimize(scope)
      }
      .disabled(Self.isWorking(run))
      if let primary = Self.primaryTitle(run) {
        Button(primary) {
          Task {
            if Self.isReplace(run) {
              await optimize.replaceSelection(key)
            } else {
              await optimize.measureSelection(key)
            }
          }
        }
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(Self.isWorking(run) || busy != nil)
      }
    }
  }

  @ViewBuilder
  private func imageContent(_ image: OptimizeImageSubject) -> some View {
    let state = Self.imageState(
      run: optimize.selectionRun(for: key),
      measurement: optimize.imageMeasurement(for: key),
      replacement: scope.assetIDs.first.flatMap { optimize.imageReplacements[$0] },
      busy: optimize.imageBusy(for: key))
    qualityRow(locked: state.locksQuality)
    if let box = Self.imageBox(
      state, quality: optimize.quality, pages: image.pages, isPNG: image.isPNG, now: Date()) {
      resultBox(box, working: state == .measuring)
    }
    let buttons = Self.imageButtons(state)
    if !buttons.isEmpty {
      HStack(spacing: DesignMetrics.spacing.s) {
        Spacer(minLength: 0)
        ForEach(buttons, id: \.action) { button in
          imageButton(button)
        }
      }
    }
  }

  /// Each button takes only its action's shortcut, and Replace has none:
  /// it rewrites the file, so only a click triggers it.
  @ViewBuilder
  private func imageButton(_ button: ImageButton) -> some View {
    let run = {
      Task {
        switch button.action {
        case .measure, .measureAgain: await optimize.measureSelection(key)
        case .replace: await optimize.replaceSelection(key)
        }
      }
    }
    if button.isPrimary {
      Button(button.action.title) { _ = run() }
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .keyboardShortcut(button.action.keyboardShortcut)
        .disabled(!button.isEnabled)
    } else {
      Button(button.action.title) { _ = run() }
        .keyboardShortcut(button.action.keyboardShortcut)
        .disabled(!button.isEnabled)
    }
  }

  // MARK: - Wording

  /// What the result box says: a title, an optional saved-bytes pill, and
  /// a quiet line.
  struct ResultBox: Equatable {
    var title: String
    var saved: String?
    var detail: String?
    var isError = false
    /// Quiet words at the end of the title's line.
    var trailing: String?
    /// A spinner line under the title: "Replacing…".
    var progress: String?
  }

  static func isWorking(_ run: OptimizeSelectionRun?) -> Bool {
    switch run {
    case .measuring?, .replacing?: return true
    default: return false
    }
  }

  static func isReplace(_ run: OptimizeSelectionRun?) -> Bool {
    switch run {
    case let .measured(outcome)?: return outcome.willShrink > 0
    case let .replaced(_, _, remaining, _)?: return remaining > 0
    default: return false
    }
  }

  /// A batch or another measurement holds the optimizer; this one's own
  /// work never counts against itself.
  @MainActor
  static func busyReason(run: OptimizeSelectionRun?, optimize: OptimizeModel) -> String? {
    if isWorking(run) { return nil }
    if let reason = optimize.selectionBusyReason { return reason }
    if optimize.isMeasuringSelection { return "Measuring another selection. Available when it finishes." }
    return nil
  }

  /// The trailing button: Measure, Replace N, Replace next N, Measure Again.
  static func primaryTitle(_ run: OptimizeSelectionRun?) -> String? {
    switch run {
    case nil, .measuring?: return "Measure"
    case let .measured(outcome)?:
      return outcome.willShrink > 0 ? "Replace \(outcome.replaceCount.formatted())" : "Measure Again"
    case let .replacing(count)?: return "Replace \(count.formatted())"
    case let .replaced(_, _, remaining, _)?:
      return remaining > 0
        ? "Replace next \(min(remaining, CatalogOptimize.maxPerConfirmation).formatted())" : nil
    case .failed?: return "Measure Again"
    }
  }

  static func resultBox(run: OptimizeSelectionRun?, busy: String?) -> ResultBox? {
    if let busy { return ResultBox(title: busy) }
    switch run {
    case nil:
      return nil
    case let .measuring(completed, total)?:
      return ResultBox(
        title: total > 0 ? "Measuring \(completed) of \(total)…" : "Measuring…",
        detail: "Keeps going if closed")
    case let .measured(outcome)?:
      guard outcome.willShrink > 0 else {
        return ResultBox(title: "Already small enough.", detail: skippedLine(outcome))
      }
      var detail = "\(outcome.alreadySmall.formatted()) \(outcome.alreadySmall == 1 ? "is" : "are") already small enough."
      if let skipped = skippedLine(outcome) { detail += " " + skipped }
      return ResultBox(
        title: "\(outcome.willShrink.formatted()) will shrink",
        saved: "−\(PinaxFormat.fileSize(outcome.savedBytes))",
        detail: outcome.alreadySmall > 0 || outcome.skipped > 0 ? detail : nil)
    case let .replacing(count)?:
      return ResultBox(title: "Replacing \(count.formatted())…")
    case let .replaced(optimized, saved, _, _)?:
      return ResultBox(
        title: "Replaced \(optimized.formatted())",
        saved: saved > 0 ? "−\(PinaxFormat.fileSize(saved))" : nil,
        detail: "Same URLs.")
    case let .failed(message)?:
      return ResultBox(title: message, isError: true)
    }
  }

  private static func skippedLine(_ outcome: OptimizeSelectionOutcome) -> String? {
    outcome.skipped > 0 ? "\(outcome.skipped.formatted()) skipped." : nil
  }

  private func resultBox(_ box: ResultBox, working: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.resultRadius, style: .continuous)
    return VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs / 2) {
      HStack(spacing: DesignMetrics.spacing.s) {
        if working {
          ProgressView().controlSize(.small)
        }
        Text(box.title)
          .font(
            box.isError || box.saved == nil
              ? .callout.weight(.medium) : .system(size: Metrics.resultTitleSize, weight: .semibold))
          .foregroundStyle(box.isError ? AnyShapeStyle(PinaxPalette.red) : AnyShapeStyle(.primary))
          .monospacedDigit()
          .fixedSize(horizontal: false, vertical: true)
        if let saved = box.saved {
          Text(saved)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(PinaxPalette.green)
            .padding(.horizontal, Metrics.pillHorizontalPadding)
            .padding(.vertical, Metrics.pillVerticalPadding)
            .background(Capsule().fill(PinaxPalette.green.opacity(Metrics.pillFillOpacity)))
        }
        if let trailing = box.trailing {
          Spacer(minLength: 0)
          Text(trailing)
            .pinaxSecondary()
            .lineLimit(1)
        }
      }
      if let progress = box.progress {
        HStack(spacing: DesignMetrics.spacing.s) {
          ProgressView().controlSize(.small)
          Text(progress)
            .pinaxSecondary()
        }
        .padding(.top, DesignMetrics.spacing.xs / 2)
      }
      if let detail = box.detail {
        Text(detail)
          .pinaxSecondary()
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.vertical, Metrics.resultVerticalPadding)
    .padding(.horizontal, Metrics.resultHorizontalPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(PinaxPalette.inspectorCard, in: shape)
    .overlay {
      shape.strokeBorder(
        PinaxPalette.inspectorCardRing, lineWidth: DesignMetrics.inspectorStats.ringWidth)
    }
  }
}
