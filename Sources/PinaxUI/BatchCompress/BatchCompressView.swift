import AppKit
import CatalogCore
import SwiftUI

/// The batch window's numbers: 960 × 620 (at least 520 × 420), the
/// inspector 272 wide and docked from 760 up, table rows of 28 with an
/// 18 pt thumbnail, grid cells 72–160 (104 by default) 8 apart in a row
/// and 10 between rows.
enum BatchCompressMetrics {
  static let width: CGFloat = 960
  static let height: CGFloat = 620
  static let minWidth: CGFloat = 520
  static let minHeight: CGFloat = 420
  /// Narrower than this, the inspector undocks and the Type column hides.
  static let dockedWidth: CGFloat = 760
  static let inspectorWidth: CGFloat = 272
  static let inspectorPadding: CGFloat = 12
  static let sectionGap: CGFloat = 14
  static let padding: CGFloat = 12
  static let rowHeight: CGFloat = 28
  static let headerHeight: CGFloat = 26
  static let thumbnail: CGFloat = 18
  static let statusWidth: CGFloat = 16
  static let typeWidth: CGFloat = 64
  static let sizeWidth: CGFloat = 68
  static let formatWidth: CGFloat = 96
  static let afterWidth: CGFloat = 68
  static let savedWidth: CGFloat = 116
  static let dimensionsWidth: CGFloat = 92
  static let columnGap: CGFloat = 12
  static let rowInset: CGFloat = 12
  static let statusBarHeight: CGFloat = 30
  /// The batch window's status bar, tall enough for regular-size buttons.
  static let buttonBarHeight: CGFloat = 40
  static let progressWidth: CGFloat = 120
  static let edgeFieldWidth: CGFloat = 72
  static let cardRadius: CGFloat = 10
  static let overlayShadowRadius: CGFloat = 12

  // Grid
  static let cellMin: CGFloat = 72
  static let cellMax: CGFloat = 160
  static let cellDefault: CGFloat = 104
  static let cellStep: CGFloat = 8
  /// Below this the badge shows one value.
  static let cellCompact: CGFloat = 88
  static let cellColumnGap: CGFloat = 8
  static let cellRowGap: CGFloat = 10
  static let cellRadius: CGFloat = 6
  static let cellNameGap: CGFloat = 3
  static let dimmedOpacity: Double = 0.45
  static let zoomSliderWidth: CGFloat = 96

  /// The cell size the slider sets, kept in range.
  static func clampedCell(_ size: Double) -> CGFloat {
    min(max(CGFloat(size), cellMin), cellMax)
  }

  /// Grid columns for a width: as many cells of `cell` as fit with their
  /// gaps; the columns then share the width, as in the gallery.
  static func gridColumns(width: CGFloat, cell: CGFloat) -> (count: Int, width: CGFloat) {
    let available = max(width, cell)
    let count = max(1, Int(((available + cellColumnGap) / (cell + cellColumnGap)).rounded(.down)))
    let cellWidth = (available - cellColumnGap * CGFloat(count - 1)) / CGFloat(count)
    return (count, cellWidth)
  }
}

/// Where the window keeps its choices, apart from the gallery's.
enum BatchCompressDefaults {
  static let viewMode = "BatchCompressViewMode"
  static let cellSize = "BatchCompressGridCellSize"
}

/// Grid or Table, as the main window's switch.
enum BatchCompressViewMode: String {
  case grid, table
}

/// Colors the board names: the selected row's pale teal and the saving's
/// green.
enum BatchCompressPalette {
  static let selection = Color(
    nsColor: dynamic("pinax.batch.selection") { $0 ? NSColor(srgbRed: 0.24, green: 0.36, blue: 0.37, alpha: 1) : NSColor(srgbRed: 0xd5 / 255, green: 0xe6 / 255, blue: 0xe7 / 255, alpha: 1) })
  static let saved = Color(
    nsColor: dynamic("pinax.batch.saved") { $0 ? NSColor(srgbRed: 0.40, green: 0.74, blue: 0.47, alpha: 1) : NSColor(srgbRed: 0x2f / 255, green: 0x7d / 255, blue: 0x43 / 255, alpha: 1) })

  private static func dynamic(_ name: String, _ value: @escaping @Sendable (Bool) -> NSColor) -> NSColor {
    NSColor(name: NSColor.Name(name)) { appearance in
      value(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }
  }
}

private typealias Metrics = BatchCompressMetrics

/// The batch window's content: the files (table or grid) on the left, the
/// settings inspector on the right, a status bar along the bottom.
/// Narrower than 760 the inspector undocks: its toolbar toggle shows it
/// over the files, and Compress moves to the status bar.
struct BatchCompressView: View {
  @ObservedObject var model: BatchCompressModel
  @State private var isTargeted = false
  @State private var showsDockedInspector = true
  @State private var showsOverlayInspector = false
  @State private var width: CGFloat = Metrics.width
  @AppStorage(BatchCompressDefaults.viewMode) private var viewMode = BatchCompressViewMode.table
  @AppStorage(BatchCompressDefaults.cellSize) private var cellSize = Double(Metrics.cellDefault)

  private var isNarrow: Bool { width < Metrics.dockedWidth }
  private var isDocked: Bool { !isNarrow && showsDockedInspector }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        files
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay(alignment: .trailing) {
            if !isDocked && showsOverlayInspector {
              BatchInspector(model: model)
                .frame(width: Metrics.inspectorWidth)
                .background(PinaxPalette.Settings.window)
                .overlay(alignment: .leading) { Divider() }
                .shadow(color: .black.opacity(0.18), radius: Metrics.overlayShadowRadius, x: -2)
                .transition(.move(edge: .trailing))
            }
          }
        if isDocked {
          Divider()
          BatchInspector(model: model)
            .frame(width: Metrics.inspectorWidth)
        }
      }
      Divider()
      BatchStatusBar(model: model)
    }
    .frame(minWidth: Metrics.minWidth, minHeight: Metrics.minHeight)
    .background(PinaxPalette.Settings.window)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .onChange(of: isNarrow) { _, narrow in if !narrow { showsOverlayInspector = false } }
    .imageDropTarget {
      model.phase == .preparing
    } onDrop: { drop, _ in
      Task {
        switch drop {
        case .files(let urls): await model.add(urls)
        case .images(let images): await model.add(receiving: images)
        }
      }
    } isTargeted: {
      isTargeted = $0
    }
    .sheet(item: $model.restoreReport) { report in
      BatchRestoreReportSheet(report: report) { model.restoreReport = nil }
    }
    .navigationTitle("Compress Images")
    .navigationSubtitle(model.subtitle)
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        // From the right: the inspector toggle, History, Grid | Table, then
        // the zoom (Grid only), so the switch keeps its place in both modes.
        if viewMode == .grid {
          BatchZoomControls(cellSize: $cellSize)
        }
        Picker("View mode", selection: $viewMode) {
          Label("Grid", systemImage: "square.grid.2x2").tag(BatchCompressViewMode.grid)
          Label("Table", systemImage: "list.bullet.rectangle").tag(BatchCompressViewMode.table)
        }
        .pickerStyle(.segmented)
        .labelStyle(.titleOnly)
        if let showHistory = model.showHistory {
          Button { showHistory(model.runIDs) } label: {
            if isNarrow {
              historyLabel.labelStyle(.iconOnly)
            } else {
              historyLabel.labelStyle(.titleAndIcon)
            }
          }
          .help("Compress History")
          .accessibilityLabel("Compress History")
        }
        Button {
          if isNarrow {
            withAnimation(.easeOut(duration: 0.18)) { showsOverlayInspector.toggle() }
          } else {
            showsDockedInspector.toggle()
          }
        } label: {
          Image(systemName: "sidebar.right")
        }
        .help(inspectorShown ? "Hide Inspector" : "Show Inspector")
        .accessibilityLabel(inspectorShown ? "Hide Inspector" : "Show Inspector")
      }
    }
  }

  private var historyLabel: some View {
    Label("History", systemImage: "clock.arrow.circlepath")
  }

  private var inspectorShown: Bool { isNarrow ? showsOverlayInspector : showsDockedInspector }

  @ViewBuilder private var files: some View {
    if model.rows.isEmpty && model.phase == .preparing {
      emptyDropArea
    } else {
      Group {
        switch viewMode {
        case .table: BatchCompressTable(model: model, isNarrow: isNarrow)
        case .grid: BatchCompressGrid(model: model, cellSize: Metrics.clampedCell(cellSize))
        }
      }
      .overlay {
        if isTargeted {
          Rectangle().strokeBorder(PinaxPalette.accentFill, lineWidth: 2)
        }
      }
    }
  }

  private var emptyDropArea: some View {
    VStack(spacing: DesignMetrics.spacing.s) {
      Image(systemName: "square.on.square")
        .font(.system(size: 28, weight: .light))
        .foregroundStyle(.secondary)
      Text("Drop images or folders")
        .font(.system(size: 15, weight: .semibold))
      if model.isAdding { ProgressView().controlSize(.small) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
        .strokeBorder(
          isTargeted ? PinaxPalette.accentFill : Color.secondary.opacity(0.4),
          style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [5, 4]))
    }
    .padding(Metrics.padding * 2)
  }
}

// MARK: Toolbar

/// The main window's − slider + group, here setting the grid's cell size
/// (72–160 pt), kept in its own user default.
struct BatchZoomControls: View {
  @Binding var cellSize: Double

  var body: some View {
    ControlGroupCapsule {
      Button { step(-1) } label: { Image(systemName: "minus") }
        .buttonStyle(.borderless)
        .disabled(cellSize <= Double(Metrics.cellMin))
        .help("Smaller thumbnails")
      Slider(value: $cellSize, in: Double(Metrics.cellMin)...Double(Metrics.cellMax))
        .tint(PinaxPalette.accent)
        .frame(width: Metrics.zoomSliderWidth)
        .accessibilityLabel("Thumbnail size")
      Button { step(1) } label: { Image(systemName: "plus") }
        .buttonStyle(.borderless)
        .disabled(cellSize >= Double(Metrics.cellMax))
        .help("Larger thumbnails")
    }
  }

  private func step(_ direction: Double) {
    cellSize = Double(Metrics.clampedCell(cellSize + direction * Double(Metrics.cellStep)))
  }
}

// MARK: Inspector

/// The settings, grouped like Settings. The phase's buttons live in the
/// status bar.
struct BatchInspector: View {
  @ObservedObject var model: BatchCompressModel

  var body: some View {
    ScrollView {
      BatchCompressForm(model: model)
        .disabled(model.isBusy)
        .padding(Metrics.inspectorPadding)
    }
  }
}

/// Compress N, at the status bar's end.
struct BatchCompressButton: View {
  @ObservedObject var model: BatchCompressModel

  static func title(_ count: Int) -> String { "Compress \(count)" }

  var body: some View {
    Button { model.start() } label: {
      Text(Self.title(model.rows.count)).lineLimit(1)
    }
    .keyboardShortcut(model.isEditingLongestEdge ? nil : .defaultAction)
    .buttonStyle(.borderedProminent)
    .tint(PinaxPalette.accentFill)
    .disabled(model.phase != .preparing || model.rows.isEmpty || model.isAdding)
  }
}

// MARK: Status bar

/// Along the bottom: `84 images · drop to add more, ⌫ to remove` while
/// preparing, progress while running, then the summary, or what the form
/// changes once it differs. The buttons sit at its right end: Reset and
/// Compress N, or Cancel; afterwards the ⋯ menu and Done, with Apply to
/// Selection / Apply to All, Compress Remaining N or Show in Finder (and
/// Apply to All while some rows were compressed with other settings).
struct BatchStatusBar: View {
  @ObservedObject var model: BatchCompressModel

  static let prepareHint = " · drop to add more, ⌫ to remove"

  /// `Couldn’t get the image`, or how many when there are more.
  static func notReceived(_ count: Int) -> String {
    count == 1 ? DropZoneCardStatus.notReceived : "Couldn’t get \(count) images"
  }

  var body: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      leading
        .lineLimit(1)
        .truncationMode(.tail)
        .font(.system(size: 11))
        .layoutPriority(-1)
      Spacer(minLength: DesignMetrics.spacing.s)
      trailing
        .lineLimit(1)
        .fixedSize()
    }
    .padding(.horizontal, Metrics.padding)
    .frame(height: Metrics.buttonBarHeight)
  }

  @ViewBuilder private var leading: some View {
    if model.phase == .running || model.isRedoing {
      HStack(spacing: DesignMetrics.spacing.s) {
        ProgressView(value: model.progress.total == 0 ? 0 : Double(model.progress.done) / Double(model.progress.total))
          .progressViewStyle(.linear)
          .tint(PinaxPalette.accentFill)
          .frame(width: Metrics.progressWidth)
        Text(model.isRedoing ? "Redoing \(model.progress.done) of \(model.progress.total)" : "\(model.progress.done) of \(model.progress.total)")
          .fontWeight(.semibold)
          .monospacedDigit()
      }
    } else if model.phase == .preparing {
      HStack(spacing: DesignMetrics.spacing.s) {
        Text(PinaxFormat.count(model.rows.count, singular: "image")).fontWeight(.semibold)
          + Text(Self.prepareHint).foregroundStyle(.secondary)
          + Text(model.notReceived > 0 ? " · \(Self.notReceived(model.notReceived))" : "")
          .foregroundStyle(PinaxPalette.red)
        if model.isAdding { ProgressView().controlSize(.mini) }
      }
    } else if model.barState == .changed {
      changesSummary
    } else {
      Self.summary(model.totals, bytesBefore: model.sourceBytes)
    }
  }

  /// `Compression 16 → 40 · 3 selected`.
  private var changesSummary: some View {
    let changes = model.changes
    let selected = model.selection.isEmpty ? "" : " · \(model.selection.count) selected"
    return (Text(changes).fontWeight(.semibold) + Text(selected).foregroundStyle(.secondary))
      .monospacedDigit()
      .help(changes + selected)
  }

  @ViewBuilder private var trailing: some View {
    switch model.barState {
    case .running:
      Button("Cancel", action: model.cancel)
        .keyboardShortcut(.cancelAction)
    case .preparing:
      Button("Reset") { model.reset() }
        .disabled(model.isBusy)
      BatchCompressButton(model: model)
    case .changed:
      moreMenu
      doneButton
      if !model.selection.isEmpty {
        Button("Apply to Selection") { model.apply(toSelection: true) }
          .disabled(!model.canApplyToSelection)
      }
      Button("Apply to All") { model.apply(toSelection: false) }
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(!model.canApplyToAll)
    case .notStarted:
      moreMenu
      doneButton
      Button("Compress Remaining \(model.totals.notStarted)") { model.compressRemaining() }
        .keyboardShortcut(returnShortcut)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(model.isBusy)
    case .finished:
      moreMenu
      showInFinderButton
      if model.canApplyToAll {
        Button("Apply to All") { model.apply(toSelection: false) }
      }
      doneButton
        .keyboardShortcut(returnShortcut)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
    }
  }

  /// Return runs the primary button, except while it commits Longest edge.
  private var returnShortcut: KeyboardShortcut? {
    model.isEditingLongestEdge ? nil : .defaultAction
  }

  private var doneButton: some View {
    Button("Done") { model.closeWindow?() }
  }

  private var showInFinderButton: some View {
    let compressed = model.rows.filter { $0.status == .compressed }.map(\.id)
    return Button("Show in Finder") { model.showInFinder(compressed) }
      .disabled(!model.hasFiles(compressed))
  }

  private var moreMenu: some View {
    Menu {
      Button(CompressHistoryModel.trashCompressedCopiesTitle) {
        Task { await model.trashCompressedCopies() }
      }
      .help(CompressHistoryModel.trashCompressedCopiesHelp)
      .disabled(model.restorableBesideRows.isEmpty || model.isBusy)
      Button("Restore Originals") { Task { await model.restoreReplacedOriginals() } }
        .disabled(model.restorableReplacedRows.isEmpty || model.isBusy)
    } label: {
      Image(systemName: "ellipsis")
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("More")
  }

  /// `82 done · 1 failed · 1 skipped · 96,2 MB → 14,7 MB · −85%`.
  static func summary(_ totals: BatchCompressModel.Totals, bytesBefore: Int64? = nil) -> Text {
    var text = Text("\(totals.compressed) done").fontWeight(.semibold)
    func part(_ string: String) {
      text = text + Text(" · \(string)").foregroundStyle(.secondary)
    }
    if totals.addedToPhotos > 0 { part("\(totals.addedToPhotos) added to Photos") }
    if totals.savedInstead > 0 { part("\(totals.savedInstead) not added to Photos, saved to folder") }
    if totals.failed > 0 { part("\(totals.failed) failed") }
    if totals.skipped > 0 { part("\(totals.skipped) skipped") }
    if totals.restored > 0 { part("\(totals.restored) restored") }
    if totals.notStarted > 0 { part("\(totals.notStarted) not started") }
    if totals.compressed > 0 {
      part(
        "\(PinaxFormat.fileSize(totals.bytesBefore)) → \(PinaxFormat.fileSize(totals.bytesAfter))")
      if let percent = totals.percent {
        text =
          text + Text(" · ").foregroundStyle(.secondary)
          + Text(BatchCompressRowView.percentText(percent))
          .fontWeight(.semibold)
          .foregroundStyle(percent < 0 ? BatchCompressPalette.saved : .secondary)
      }
    }
    return text.monospacedDigit()
  }
}

// MARK: Context menu

/// Show in Finder, Open, Copy, Restore Original: for the selection when
/// the clicked row or cell is in it, otherwise for that one.
struct BatchRowMenu: View {
  @ObservedObject var model: BatchCompressModel
  let id: BatchCompressRow.ID

  var body: some View {
    let ids = model.menuTargets(id)
    let targets = model.targetRows(ids)
    // Photos that are added to Photos have no file here and no actions.
    if model.hasFiles(ids) {
      Button("Show in Finder") { model.showInFinder(ids) }
      Button("Open") { model.open(ids) }
      Button("Copy") { model.copy(ids) }
      Divider()
      redoActions(targets, compressed: targets.filter { $0.status == .compressed && !$0.isInPhotos }, ids)
    }
  }

  @ViewBuilder private func redoActions(
    _ targets: [BatchCompressRow], compressed: [BatchCompressRow], _ ids: [BatchCompressRow.ID]
  ) -> some View {
    if targets.contains(where: { $0.status.isSkipped }) {
      Button("Compress Again") { model.compressAgain(ids) }
        .disabled(!model.canCompressAgain(ids))
    }
    if !compressed.isEmpty && compressed.allSatisfy(\.isBeside) {
      Button(CompressHistoryModel.trashCompressedCopiesTitle) {
        Task { await model.trashCompressedCopies(of: ids) }
      }
      .disabled(!model.canRestore(ids))
    } else if compressed.contains(where: \.isBeside)
      && compressed.contains(where: \.replacedOriginal)
    {
      Button("Restore Original") { Task { await model.restoreReplacedOriginals(of: ids) } }
        .disabled(model.isBusy || !compressed.contains { $0.replacedOriginal && $0.backup != nil })
      Button(CompressHistoryModel.trashCompressedCopiesTitle) {
        Task { await model.trashCompressedCopies(of: ids) }
      }
      .disabled(model.isBusy || !compressed.contains { $0.isBeside && $0.backup != nil })
    } else {
      Button("Restore Original") { Task { await model.restoreOriginals(of: ids) } }
        .disabled(!model.canRestore(ids))
    }
  }
}

// MARK: Table

/// The table: rows of 28 with an 18 pt thumbnail; Name takes the width
/// that is left and truncates in the middle. With results, the status
/// column marks only the exceptions.
struct BatchCompressTable: View {
  @ObservedObject var model: BatchCompressModel
  /// Below 760: the Type (Format) column hides.
  let isNarrow: Bool
  @FocusState private var isFocused: Bool

  private var showsResults: Bool { model.phase != .preparing }

  var body: some View {
    let columns = BatchTableColumns(
      results: showsResults, status: showsResults, type: !isNarrow)
    VStack(spacing: 0) {
      header(columns)
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(model.rows) { row in
              BatchCompressRowView(
                row: row, columns: columns,
                isSelected: model.selection.contains(row.id), thumbnails: model.thumbnails
              )
              .id(row.id)
              .contentShape(Rectangle())
              .onTapGesture(count: 2) {
                model.select(row.id)
                model.openSelected()
              }
              .simultaneousGesture(
                TapGesture().onEnded {
                  let flags = NSEvent.modifierFlags
                  model.select(
                    row.id, command: flags.contains(.command), shift: flags.contains(.shift))
                  isFocused = true
                })
              .contextMenu { BatchRowMenu(model: model, id: row.id) }
              Rectangle()
                .fill(PinaxPalette.Settings.rowDivider)
                .frame(height: 1)
            }
          }
        }
        .onChange(of: model.selection) { _, selection in
          if selection.count == 1, let id = selection.first {
            proxy.scrollTo(id)
          }
        }
      }
    }
    .background(PinaxPalette.Settings.group)
    .batchSelectionKeys(model: model, focus: $isFocused, columns: 1)
  }

  private func header(_ columns: BatchTableColumns) -> some View {
    HStack(spacing: Metrics.columnGap) {
      if columns.status {
        Color.clear.frame(width: Metrics.statusWidth)
      }
      headerTitle("Name", column: .name)
        .padding(.leading, Metrics.thumbnail + DesignMetrics.spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
      if columns.results {
        if columns.type {
          headerTitle("Format", column: nil)
            .frame(width: Metrics.formatWidth, alignment: .leading)
        }
        headerTitle("Size", column: nil)
          .frame(width: Metrics.sizeWidth, alignment: .trailing)
        headerTitle("After", column: nil)
          .frame(width: Metrics.afterWidth, alignment: .trailing)
        headerTitle("Saved", column: nil)
          .frame(width: Metrics.savedWidth, alignment: .trailing)
        headerTitle("Dimensions", column: nil)
          .frame(width: Metrics.dimensionsWidth, alignment: .trailing)
      } else {
        if columns.type {
          headerTitle("Type", column: .type)
            .frame(width: Metrics.typeWidth, alignment: .leading)
        }
        headerTitle("Size", column: .size)
          .frame(width: Metrics.sizeWidth, alignment: .trailing)
      }
    }
    .padding(.horizontal, Metrics.rowInset)
    .frame(height: Metrics.headerHeight)
  }

  @ViewBuilder
  private func headerTitle(_ title: String, column: BatchCompressModel.SortColumn?) -> some View {
    let isSorted = column != nil && model.sort.column == column && !showsResults
    let label = HStack(spacing: 2) {
      Text(title)
      if isSorted {
        Image(systemName: model.sort.ascending ? "arrow.up" : "arrow.down")
          .font(.system(size: 9, weight: .semibold))
      }
    }
    .font(.system(size: 11))
    .foregroundStyle(.secondary)
    .lineLimit(1)
    if let column, !showsResults {
      Button { model.sort(by: column) } label: { label.contentShape(Rectangle()) }
        .buttonStyle(.plain)
    } else {
      label
    }
  }
}

/// Which of the table's columns show.
struct BatchTableColumns: Equatable {
  /// Format, After, Saved, Dimensions in place of Type.
  var results: Bool
  /// The status column: shown with the results.
  var status: Bool
  /// Type (preparing) or Format (results); hidden below 760.
  var type: Bool
}

/// One row: the status mark (exceptions only), thumbnail and name, then
/// the columns. Skip and failure reasons go in Saved.
struct BatchCompressRowView: View {
  let row: BatchCompressRow
  let columns: BatchTableColumns
  let isSelected: Bool
  let thumbnails: BatchThumbnails
  @State private var image: NSImage?

  /// `−82%`, `+4%`.
  static func percentText(_ percent: Int) -> String {
    percent < 0 ? "−\(-percent)%" : "+\(percent)%"
  }

  /// The Saved column's words for a row that was not compressed; nil for
  /// one that was (it shows the percentage) or is waiting.
  static func reason(_ status: BatchCompressRow.Status) -> String? {
    switch status {
    case .skipped(let reason): return reason
    case .failed(let message): return message
    case .restored: return "Original restored"
    case .notStarted: return "Not started"
    case .working: return "Compressing…"
    case .waiting, .compressed: return nil
    }
  }

  var body: some View {
    HStack(spacing: Metrics.columnGap) {
      if columns.status {
        BatchStatusIcon(status: row.status)
          .frame(width: Metrics.statusWidth)
      }
      HStack(spacing: DesignMetrics.spacing.s) {
        thumbnail
        Text(row.name)
          .lineLimit(1)
          .truncationMode(.middle)
          .help(row.fileHelp)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if columns.results {
        resultColumns
      } else {
        if columns.type {
          Text(row.sourceType)
            .foregroundStyle(.secondary)
            .frame(width: Metrics.typeWidth, alignment: .leading)
        }
        Text(PinaxFormat.fileSize(Int64(row.sourceBytes)))
          .monospacedDigit()
          .frame(width: Metrics.sizeWidth, alignment: .trailing)
      }
    }
    .font(.system(size: 13))
    .padding(.horizontal, Metrics.rowInset)
    .frame(height: Metrics.rowHeight)
    .background(isSelected ? BatchCompressPalette.selection : Color.clear)
    .task(id: row.source) {
      image = thumbnails.cached(row.source)
      if image == nil {
        let loaded = await thumbnails.load(row.source)
        guard !Task.isCancelled else { return }
        image = loaded
      }
    }
  }

  private var thumbnail: some View {
    Group {
      if let image {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fill)
      } else {
        Color.secondary.opacity(0.15)
      }
    }
    .frame(width: Metrics.thumbnail, height: Metrics.thumbnail)
    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
  }

  @ViewBuilder private var resultColumns: some View {
    if columns.type {
      Text(row.formatText)
        .lineLimit(1)
        .frame(width: Metrics.formatWidth, alignment: .leading)
    }
    Text(PinaxFormat.fileSize(Int64(row.sourceBytes)))
      .foregroundStyle(.secondary)
      .monospacedDigit()
      .lineLimit(1)
      .frame(width: Metrics.sizeWidth, alignment: .trailing)
    Group {
      if row.status == .compressed {
        Text(PinaxFormat.fileSize(Int64(row.outputBytes ?? row.sourceBytes)))
          .fontWeight(.semibold)
      } else {
        Text("")
      }
    }
    .monospacedDigit()
    .lineLimit(1)
    .frame(width: Metrics.afterWidth, alignment: .trailing)
    savedText
      .lineLimit(1)
      .truncationMode(.tail)
      .frame(width: Metrics.savedWidth, alignment: .trailing)
    Text(PinaxFormat.dimensions(width: row.pixelSize?.width, height: row.pixelSize?.height) ?? "")
      .foregroundStyle(.secondary)
      .monospacedDigit()
      .lineLimit(1)
      .frame(width: Metrics.dimensionsWidth, alignment: .trailing)
  }

  @ViewBuilder private var savedText: some View {
    if let percent = row.percent {
      HStack(spacing: DesignMetrics.spacing.xs) {
        if row.isInPhotos { InPhotosMark() }
        Text(Self.percentText(percent))
          .fontWeight(.semibold)
          .monospacedDigit()
          .foregroundStyle(percent < 0 ? BatchCompressPalette.saved : .secondary)
      }
    } else if let reason = Self.reason(row.status) {
      Text(reason)
        .font(.system(size: 12))
        .foregroundStyle(row.isFailed ? PinaxPalette.red : .secondary)
        .help(reason)
    } else {
      // An empty view takes no frame, which would shift the columns.
      Text("")
    }
  }
}

/// Beside the saving of an image whose copy was added to Photos.
struct InPhotosMark: View {
  var body: some View {
    Image(systemName: "photo.on.rectangle")
      .font(.system(size: 11))
      .foregroundStyle(.secondary)
      .help(CompressCardStatus.addedToPhotos)
      .accessibilityLabel(CompressCardStatus.addedToPhotos)
  }
}

/// The status column's marks, for the exceptions only: grey for skipped
/// and not started, the failed colour for failed, a spinner while working.
struct BatchStatusIcon: View {
  let status: BatchCompressRow.Status

  var body: some View {
    switch status {
    case .working:
      ProgressView().controlSize(.mini).tint(PinaxPalette.accentFill)
    case .skipped, .notStarted:
      Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
    case .failed:
      Image(systemName: "xmark.circle.fill").foregroundStyle(PinaxPalette.red)
    case .waiting, .compressed, .restored:
      Color.clear
    }
  }
}

// MARK: Grid

/// The grid: cells 72–160 pt as the zoom sets, 8 apart in a row and 10
/// between rows, the columns sharing the width as in the gallery. Zooming
/// keeps the top-left visible cell in place.
struct BatchCompressGrid: View {
  @ObservedObject var model: BatchCompressModel
  let cellSize: CGFloat
  @State private var topID: BatchCompressRow.ID?
  @State private var columnCount = 1
  @FocusState private var isFocused: Bool

  var body: some View {
    GeometryReader { proxy in
      let layout = Metrics.gridColumns(width: proxy.size.width - Metrics.padding * 2, cell: cellSize)
      ScrollViewReader { scroller in
        ScrollView {
          LazyVGrid(
            columns: Array(
              repeating: GridItem(.fixed(layout.width), spacing: Metrics.cellColumnGap, alignment: .top),
              count: layout.count),
            alignment: .leading, spacing: Metrics.cellRowGap
          ) {
            ForEach(model.rows) { row in
              BatchGridCell(
                row: row, side: layout.width, isSelected: model.selection.contains(row.id),
                phase: model.phase, thumbnails: model.thumbnails
              )
              .id(row.id)
              .contentShape(Rectangle())
              .onTapGesture(count: 2) {
                model.select(row.id)
                model.openSelected()
              }
              .simultaneousGesture(
                TapGesture().onEnded {
                  let flags = NSEvent.modifierFlags
                  model.select(
                    row.id, command: flags.contains(.command), shift: flags.contains(.shift))
                  isFocused = true
                })
              .contextMenu { BatchRowMenu(model: model, id: row.id) }
            }
          }
          .scrollTargetLayout()
          .padding(Metrics.padding)
        }
        .scrollPosition(id: $topID, anchor: .topLeading)
        .onChange(of: cellSize) { _, _ in
          guard let id = topID else { return }
          var transaction = Transaction()
          transaction.disablesAnimations = true
          withTransaction(transaction) { scroller.scrollTo(id, anchor: .topLeading) }
        }
        .onChange(of: model.selection) { _, selection in
          if selection.count == 1, let id = selection.first { scroller.scrollTo(id) }
        }
      }
      .onAppear { columnCount = layout.count }
      .onChange(of: layout.count) { _, count in columnCount = count }
    }
    .background(PinaxPalette.Settings.group)
    .batchSelectionKeys(model: model, focus: $isFocused, columns: columnCount)
  }
}

/// One cell: the square thumbnail with its badge at the lower left, the
/// name on one line under it. Skipped and failed cells are dimmed and say
/// why; the failed badge takes the failed colour.
struct BatchGridCell: View {
  let row: BatchCompressRow
  let side: CGFloat
  let isSelected: Bool
  let phase: BatchCompressModel.Phase
  let thumbnails: BatchThumbnails
  @State private var image: NSImage?

  /// The badge: `1,4 MB · PNG` before, `250 kB · −82%` after, or the
  /// reason. Below 88 pt one value: the size before, the percentage after.
  static func badge(_ row: BatchCompressRow, compact: Bool) -> String {
    let size = PinaxFormat.fileSize(Int64(row.sourceBytes))
    switch row.status {
    case .compressed:
      let after = PinaxFormat.fileSize(Int64(row.outputBytes ?? row.sourceBytes))
      guard let percent = row.percent else { return after }
      let saved = BatchCompressRowView.percentText(percent)
      return compact ? saved : "\(after) · \(saved)"
    case .skipped(let reason), .failed(let reason):
      return reason
    case .working:
      return compact ? size : "Compressing…"
    case .notStarted:
      return compact ? size : "Not started"
    case .waiting, .restored:
      return compact ? size : "\(size) · \(row.sourceType)"
    }
  }

  private var isDimmed: Bool {
    switch row.status {
    case .skipped, .failed, .notStarted: return true
    default: return false
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.cellNameGap) {
      thumbnail
      Text(row.name)
        .font(.system(size: side < Metrics.cellCompact ? 10 : 11))
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(width: side, alignment: .leading)
        .help(row.fileHelp)
    }
    .task(id: row.source) {
      image = thumbnails.cached(row.source, size: .cell)
      if image == nil {
        let loaded = await thumbnails.load(row.source, size: .cell)
        guard !Task.isCancelled else { return }
        image = loaded
      }
    }
  }

  private var thumbnail: some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.cellRadius, style: .continuous)
    return Color.secondary.opacity(0.12)
      .overlay {
        if let image {
          Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
        }
      }
      .frame(width: side, height: side)
      .clipShape(shape)
      .opacity(isDimmed ? Metrics.dimmedOpacity : 1)
      .overlay(alignment: .bottomLeading) { badge.padding(DesignMetrics.spacing.xs) }
      .overlay {
        if row.status == .working {
          ProgressView().controlSize(.small)
        }
      }
      .overlay {
        if isSelected {
          shape.strokeBorder(PinaxPalette.accentFill, lineWidth: 2.5)
        }
      }
  }

  @ViewBuilder private var badge: some View {
    let text = Self.badge(row, compact: side < Metrics.cellCompact)
    if row.isFailed {
      Text(text)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(PinaxPalette.red, in: RoundedRectangle(cornerRadius: DesignMetrics.radius.chip))
        .frame(maxWidth: side - DesignMetrics.spacing.xs * 2, alignment: .leading)
        .help(text)
    } else {
      Text(text)
        .monospacedDigit()
        .gridCornerLabel(weight: .semibold)
        .frame(maxWidth: side - DesignMetrics.spacing.xs * 2, alignment: .leading)
        .help(text)
    }
  }
}

// MARK: Keys

extension View {
  /// The table's and grid's keys: arrows move the selection (by a row of
  /// cells up and down in the grid), ⌘A selects all, ⌫ removes.
  func batchSelectionKeys(
    model: BatchCompressModel, focus: FocusState<Bool>.Binding, columns: Int
  ) -> some View {
    self
      .focusable()
      .focusEffectDisabled()
      .focused(focus)
      .onDeleteCommand { model.removeSelected() }
      .onMoveCommand { direction in
        switch direction {
        case .up: model.moveSelection(by: -max(columns, 1))
        case .down: model.moveSelection(by: max(columns, 1))
        case .left where columns > 1: model.moveSelection(by: -1)
        case .right where columns > 1: model.moveSelection(by: 1)
        default: break
        }
      }
      .onKeyPress(characters: ["a"], phases: .down) { press in
        guard press.modifiers.contains(.command) else { return .ignored }
        model.selectAll()
        return .handled
      }
  }
}

// MARK: Restore report

/// Restore Originals with refusals: `Restored 80 of 82 Originals`, one
/// sentence, the files left as they are, Show in Finder and OK.
struct BatchRestoreReportSheet: View {
  let report: BatchCompressModel.RestoreReport
  let dismiss: () -> Void

  static let width: CGFloat = 520
  static let listMaxHeight: CGFloat = 186

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.m) {
      Text(report.title).pinaxTitle()
      Text(report.sentence).pinaxSecondary()
        .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(report.refused) { refusal in
            HStack {
              Text(refusal.name)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
              Spacer()
              if refusal.outcome != .outputChanged {
                Text(refusal.outcome.message).pinaxCaption().foregroundStyle(.secondary)
              }
            }
            .padding(.horizontal, Metrics.rowInset)
            .frame(height: Metrics.rowHeight)
            if refusal.id != report.refused.last?.id { Divider() }
          }
        }
      }
      .frame(maxHeight: min(Self.listMaxHeight, CGFloat(report.refused.count) * (Metrics.rowHeight + 1)))
      .background(PinaxPalette.band, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
      HStack {
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting(report.refused.map(\.url))
        }
        Spacer()
        Button("OK", action: dismiss)
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
      }
    }
    .padding(DesignMetrics.spacing.xl)
    .frame(width: Self.width)
  }
}
