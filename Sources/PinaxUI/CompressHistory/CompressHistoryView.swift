import AppKit
import CatalogCore
import SwiftUI

/// The history window's numbers: 1000 × 620 (at least 520 × 420), runs in
/// rows of 28 (36 when narrow, Source under When), an open run's images
/// as the batch window draws them.
enum CompressHistoryMetrics {
  static let width: CGFloat = 1000
  static let height: CGFloat = 620
  static let minWidth: CGFloat = 520
  static let minHeight: CGFloat = 420
  /// Narrower than this, Source moves under When and Before → After goes.
  static let narrowWidth: CGFloat = 740
  static let rowHeight: CGFloat = 28
  static let narrowRowHeight: CGFloat = 36
  static let chevronWidth: CGFloat = 12
  static let whenWidth: CGFloat = 130
  static let sourceWidth: CGFloat = 110
  static let imagesWidth: CGFloat = 56
  static let bytesWidth: CGFloat = 150
  static let savedWidth: CGFloat = 52
  static let narrowOriginalsWidth: CGFloat = 104
  /// The open run's images start under When.
  static let imageIndent: CGFloat = BatchCompressMetrics.rowInset + chevronWidth
    + BatchCompressMetrics.columnGap
  static let imageFormatWidth: CGFloat = 110
  static let imageSavedWidth: CGFloat = 130
  static let imageActionWidth: CGFloat = 24
}

/// Where the window keeps its choices, apart from the batch window's.
enum CompressHistoryDefaults {
  static let viewMode = "CompressHistoryViewMode"
  static let cellSize = "CompressHistoryGridCellSize"
}

private typealias Metrics = CompressHistoryMetrics
private typealias Batch = BatchCompressMetrics

/// The history: a column header, the runs, and a status bar. A run opens
/// in place to a line about it with its buttons, then its images as a
/// table or a grid.
struct CompressHistoryView: View {
  @ObservedObject var model: CompressHistoryModel
  @State private var width: CGFloat = Metrics.width
  @AppStorage(CompressHistoryDefaults.viewMode) private var viewMode = BatchCompressViewMode.table
  @AppStorage(CompressHistoryDefaults.cellSize) private var cellSize = Double(Batch.cellDefault)
  @FocusState private var isFocused: Bool

  private var isNarrow: Bool { width < Metrics.narrowWidth }

  var body: some View {
    VStack(spacing: 0) {
      if model.hasLoaded && model.runs.isEmpty {
        empty
      } else {
        header
        Divider()
        list
      }
      Divider()
      statusBar
    }
    .frame(minWidth: Metrics.minWidth, minHeight: Metrics.minHeight)
    .background(PinaxPalette.Settings.group)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .task { await model.load() }
    .sheet(item: $model.restoreReport) { report in
      BatchRestoreReportSheet(report: report) { model.restoreReport = nil }
    }
    .navigationTitle("Compress History")
    .navigationSubtitle(model.subtitle)
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        // The switch is the right-most of the two, so it never moves when
        // the zoom appears to its left.
        if viewMode == .grid {
          BatchZoomControls(cellSize: $cellSize)
            .disabled(!model.hasOpenRun)
        }
        Picker("View mode", selection: $viewMode) {
          Label("Grid", systemImage: "square.grid.2x2").tag(BatchCompressViewMode.grid)
          Label("Table", systemImage: "list.bullet.rectangle").tag(BatchCompressViewMode.table)
        }
        .pickerStyle(.segmented)
        .labelStyle(.titleOnly)
        .disabled(!model.hasOpenRun)
      }
    }
  }

  // MARK: Empty

  private var empty: some View {
    VStack(spacing: DesignMetrics.spacing.s) {
      Text("No compressed images").font(.system(size: 15, weight: .semibold))
      Text("Drop images on the compress zone, or choose Compress Images… (⇧⌘K).")
        .foregroundStyle(.secondary)
      Button("Compress Images…") { model.compressImages() }
        .padding(.top, DesignMetrics.spacing.xs)
    }
    .multilineTextAlignment(.center)
    .padding(Batch.padding * 2)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: Runs

  private var header: some View {
    HStack(spacing: Batch.columnGap) {
      Color.clear.frame(width: Metrics.chevronWidth)
      if isNarrow {
        headerTitle("When ↓").frame(maxWidth: .infinity, alignment: .leading)
        headerTitle("Images").frame(width: Metrics.imagesWidth, alignment: .trailing)
        headerTitle("Saved").frame(width: Metrics.savedWidth, alignment: .trailing)
        headerTitle("Originals").frame(width: Metrics.narrowOriginalsWidth, alignment: .trailing)
      } else {
        headerTitle("When ↓").frame(width: Metrics.whenWidth, alignment: .leading)
        headerTitle("Source").frame(width: Metrics.sourceWidth, alignment: .leading)
        headerTitle("Images").frame(width: Metrics.imagesWidth, alignment: .trailing)
        headerTitle("Before → After").frame(width: Metrics.bytesWidth, alignment: .trailing)
        headerTitle("Saved").frame(width: Metrics.savedWidth, alignment: .trailing)
        headerTitle("Originals").frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.horizontal, Batch.rowInset)
    .frame(height: Batch.headerHeight)
  }

  private func headerTitle(_ title: String) -> some View {
    Text(title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
  }

  private var list: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(model.runs) { run in
            runRow(run)
              .id(run.id)
            divider
            if run.id == model.openRunID {
              CompressHistoryOpenRun(
                model: model, run: run, viewMode: viewMode,
                cellSize: Batch.clampedCell(cellSize), width: width)
              divider
            }
          }
        }
      }
      .onChange(of: model.scrollTarget) { _, target in
        guard let target else { return }
        withAnimation { proxy.scrollTo(target, anchor: .top) }
        model.scrollTarget = nil
      }
    }
    .focusable()
    .focusEffectDisabled()
    .focused($isFocused)
    .onMoveCommand { direction in
      switch direction {
      case .up: model.moveRunSelection(by: -1)
      case .down: model.moveRunSelection(by: 1)
      case .right: if let id = model.selectedRunID { model.open(id) }
      case .left: if model.openRunID == model.selectedRunID { model.openRunID = nil }
      default: break
      }
    }
    .onKeyPress(.return) {
      guard let id = model.selectedRunID else { return .ignored }
      model.toggle(id)
      return .handled
    }
    .onDeleteCommand {
      if !model.imageSelection.isEmpty, let openRun = model.openRun {
        let targets = openRun.images.filter { model.imageSelection.contains($0.id) }
        if !targets.isEmpty { confirmDelete(targets) }
      } else if let run = model.selectedRun {
        confirmDelete(run)
      }
    }
  }

  private var divider: some View {
    Rectangle().fill(PinaxPalette.Settings.rowDivider).frame(height: 1)
  }

  private func runRow(_ run: CompressHistoryModel.Run) -> some View {
    let isOpen = run.id == model.openRunID
    return HStack(spacing: Batch.columnGap) {
      Button { model.toggle(run.id) } label: {
        Image(systemName: "chevron.right")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(isOpen ? 90 : 0))
          .frame(width: Metrics.chevronWidth, height: Metrics.chevronWidth)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(isOpen ? "Close" : "Open")
      if isNarrow {
        VStack(alignment: .leading, spacing: 1) {
          Text(model.whenTitle(run)).lineLimit(1)
          Text(CompressHistoryModel.sourceTitle(run))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Text("\(run.images.count)").monospacedDigit()
          .frame(width: Metrics.imagesWidth, alignment: .trailing)
        saved(run).frame(width: Metrics.savedWidth, alignment: .trailing)
        originals(run, short: true)
          .frame(width: Metrics.narrowOriginalsWidth, alignment: .trailing)
      } else {
        Text(model.whenTitle(run)).lineLimit(1)
          .frame(width: Metrics.whenWidth, alignment: .leading)
        Text(CompressHistoryModel.sourceTitle(run)).foregroundStyle(.secondary).lineLimit(1)
          .frame(width: Metrics.sourceWidth, alignment: .leading)
        Text("\(run.images.count)").monospacedDigit()
          .frame(width: Metrics.imagesWidth, alignment: .trailing)
        Text(bytes(run)).monospacedDigit().lineLimit(1)
          .frame(width: Metrics.bytesWidth, alignment: .trailing)
        saved(run).frame(width: Metrics.savedWidth, alignment: .trailing)
        originals(run, short: false).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .font(.system(size: 13))
    .padding(.horizontal, Batch.rowInset)
    .frame(height: isNarrow ? Metrics.narrowRowHeight : Metrics.rowHeight)
    .background(
      run.id == model.selectedRunID && model.imageSelection.isEmpty
        ? BatchCompressPalette.selection : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture(count: 2) { model.toggle(run.id) }
    .simultaneousGesture(
      TapGesture().onEnded {
        model.selectRun(run.id)
        isFocused = true
      })
    .contextMenu { runMenu(run) }
  }

  private func bytes(_ run: CompressHistoryModel.Run) -> String {
    guard run.bytesBefore > 0 else { return "" }
    return "\(PinaxFormat.fileSize(run.bytesBefore)) → \(PinaxFormat.fileSize(run.bytesAfter))"
  }

  @ViewBuilder private func saved(_ run: CompressHistoryModel.Run) -> some View {
    if let percent = run.percent {
      Text(BatchCompressRowView.percentText(percent))
        .fontWeight(.semibold)
        .monospacedDigit()
        .foregroundStyle(percent < 0 ? BatchCompressPalette.saved : .secondary)
    } else {
      Text("")
    }
  }

  private func originals(_ run: CompressHistoryModel.Run, short: Bool) -> some View {
    Text(model.originalsTitle(run, short: short))
      .lineLimit(1)
      .foregroundStyle(model.originalsAreQuiet(run) ? .secondary : .primary)
  }

  @ViewBuilder private func runMenu(_ run: CompressHistoryModel.Run) -> some View {
    if run.isPhotosOnly {
      EmptyView()
    } else if run.isBesideOnly {
      Button("Show in Finder") { model.showCopies(run) }
      Button(CompressHistoryModel.trashCompressedCopiesTitle) {
        Task { await model.trashCompressedCopies(run) }
      }
      .disabled(run.restorableBeside.isEmpty || model.isWorking)
    } else {
      if run.originalsDeleted || run.originalsOnAnotherMac {
        Button("Show in Finder") { model.showCopies(run) }
      } else {
        Button("Show Originals") { model.showOriginals(run) }
          .disabled(run.backups.isEmpty)
      }
      if run.replacedCount > 0 {
        Button("Restore All") { Task { await model.restoreReplaced(run) } }
          .disabled(run.restorableReplaced.isEmpty || model.isWorking)
      }
      if run.besideCount > 0 {
        Button(CompressHistoryModel.trashCompressedCopiesTitle) {
          Task { await model.trashCompressedCopies(run) }
        }
        .disabled(run.restorableBeside.isEmpty || model.isWorking)
      }
    }
    if !run.isPhotosOnly { Divider() }
    Button("Delete…") { confirmDelete(run) }
      .disabled(model.isWorking)
  }

  private func confirmDelete(_ run: CompressHistoryModel.Run) {
    let prompt = CompressHistoryModel.deletePrompt(for: run)
    CompressHistoryModel.runDeleteAlert(prompt) { action in
      Task { await model.delete(run, action: action) }
    }
  }

  private func confirmDelete(_ images: [CompressHistoryModel.Image]) {
    guard !images.isEmpty else { return }
    let prompt = CompressHistoryModel.deletePrompt(for: images)
    CompressHistoryModel.runDeleteAlert(prompt) { action in
      Task { await model.delete(images, action: action) }
    }
  }

  // MARK: Status bar

  /// `9 runs · 446 images · 686 MB → 143 MB`; narrow, without the sizes.
  private var summary: Text {
    guard !model.runs.isEmpty else { return Text("No runs").foregroundStyle(.secondary) }
    var text = Text(PinaxFormat.count(model.runs.count, singular: "run")).fontWeight(.semibold)
      + Text(" · \(PinaxFormat.count(model.imageCount, singular: "image"))")
      .foregroundStyle(.secondary)
    if !isNarrow && model.bytesBefore > 0 {
      text =
        text
        + Text(" · \(PinaxFormat.fileSize(model.bytesBefore)) → \(PinaxFormat.fileSize(model.bytesAfter))")
        .foregroundStyle(.secondary)
    }
    return text.monospacedDigit()
  }

  private var statusBar: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      summary
      .lineLimit(1)
      .layoutPriority(-1)
      Spacer(minLength: DesignMetrics.spacing.s)
      if !isNarrow {
        Text(
          "Originals kept \(PinaxFormat.count(model.retentionDays(), singular: "day"))"
        )
        .foregroundStyle(.secondary)
        .lineLimit(1)
      }
      Button("Settings…") { model.openSettings() }
        .buttonStyle(.borderless)
    }
    .font(.system(size: 11))
    .controlSize(.small)
    .padding(.horizontal, Batch.padding)
    .frame(height: Batch.statusBarHeight)
  }
}

// MARK: An open run

/// An open run: its line and buttons, then its images as a table or a
/// grid. Image menus act as the batch window's do.
struct CompressHistoryOpenRun: View {
  @ObservedObject var model: CompressHistoryModel
  let run: CompressHistoryModel.Run
  let viewMode: BatchCompressViewMode
  let cellSize: CGFloat
  let width: CGFloat

  var body: some View {
    VStack(spacing: 0) {
      bar
      Rectangle().fill(PinaxPalette.Settings.rowDivider).frame(height: 1)
      switch viewMode {
      case .table: table
      case .grid: grid
      }
    }
    .background(PinaxPalette.Settings.window.opacity(0.6))
  }

  private var bar: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text(model.runLine(run))
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .layoutPriority(-1)
      Spacer(minLength: DesignMetrics.spacing.s)
      if run.isPhotosOnly {
        EmptyView()
      } else if run.isBesideOnly {
        Button("Show in Finder") { model.showCopies(run) }
        Button(CompressHistoryModel.trashCompressedCopiesTitle) {
          Task { await model.trashCompressedCopies(run) }
        }
        .help(CompressHistoryModel.trashCompressedCopiesHelp)
        .disabled(run.restorableBeside.isEmpty || model.isWorking)
      } else {
        if run.originalsDeleted || run.originalsOnAnotherMac {
          Button("Show in Finder") { model.showCopies(run) }
        } else {
          Button("Show Originals") { model.showOriginals(run) }
            .disabled(run.backups.isEmpty)
        }
        if run.besideCount > 0 {
          Button(CompressHistoryModel.trashCompressedCopiesTitle) {
            Task { await model.trashCompressedCopies(run) }
          }
          .help(CompressHistoryModel.trashCompressedCopiesHelp)
          .disabled(run.restorableBeside.isEmpty || model.isWorking)
        }
        if run.replacedCount > 0 {
          Button("Restore All") { Task { await model.restoreReplaced(run) } }
            .disabled(run.restorableReplaced.isEmpty || model.isWorking)
        }
      }
    }
    .controlSize(.small)
    .padding(.leading, Metrics.imageIndent)
    .padding(.trailing, Batch.rowInset)
    .frame(height: Metrics.rowHeight + 4)
  }

  // MARK: Table

  private var hasExceptions: Bool { run.images.contains { $0.status != .compressed } }

  private var table: some View {
    VStack(spacing: 0) {
      HStack(spacing: Batch.columnGap) {
        if hasExceptions { Color.clear.frame(width: Batch.statusWidth) }
        title("Name")
          .padding(.leading, Batch.thumbnail + DesignMetrics.spacing.s)
          .frame(maxWidth: .infinity, alignment: .leading)
        if width >= Metrics.narrowWidth {
          title("Format").frame(width: Metrics.imageFormatWidth, alignment: .leading)
        }
        title("Before").frame(width: Batch.sizeWidth, alignment: .trailing)
        title("After").frame(width: Batch.afterWidth, alignment: .trailing)
        title("Saved").frame(width: Metrics.imageSavedWidth, alignment: .trailing)
        Color.clear.frame(width: Metrics.imageActionWidth)
      }
      .padding(.leading, Metrics.imageIndent)
      .padding(.trailing, Batch.rowInset)
      .frame(height: Batch.headerHeight)
      ForEach(run.images) { image in
        CompressHistoryImageRow(
          image: image, showsStatus: hasExceptions, showsFormat: width >= Metrics.narrowWidth,
          isSelected: model.imageSelection.contains(image.id), isWorking: model.isWorking,
          thumbnails: model.thumbnails,
          onRestore: { Task { await model.restore([image]) } },
          onDeleteBackup: { confirmDeleteBackup([image]) }
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
          model.selectImage(image.id)
          model.open([image])
        }
        .simultaneousGesture(
          TapGesture().onEnded {
            model.selectImage(image.id, command: NSEvent.modifierFlags.contains(.command))
          })
        .contextMenu {
          CompressHistoryImageMenu(
            model: model, id: image.id,
            onDelete: { confirmDelete($0) },
            onDeleteBackup: { confirmDeleteBackup($0) })
        }
      }
    }
  }

  private func title(_ text: String) -> some View {
    Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
  }

  // MARK: Grid

  private var grid: some View {
    let available = width - Metrics.imageIndent - Batch.rowInset
    let layout = Batch.gridColumns(width: available, cell: cellSize)
    return LazyVGrid(
      columns: Array(
        repeating: GridItem(.fixed(layout.width), spacing: Batch.cellColumnGap, alignment: .top),
        count: layout.count),
      alignment: .leading, spacing: Batch.cellRowGap
    ) {
      ForEach(run.images) { image in
        CompressHistoryCell(
          image: image, side: layout.width, isSelected: model.imageSelection.contains(image.id),
          thumbnails: model.thumbnails
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
          model.selectImage(image.id)
          model.open([image])
        }
        .simultaneousGesture(
          TapGesture().onEnded {
            model.selectImage(image.id, command: NSEvent.modifierFlags.contains(.command))
          })
        .contextMenu {
          CompressHistoryImageMenu(
            model: model, id: image.id,
            onDelete: { confirmDelete($0) },
            onDeleteBackup: { confirmDeleteBackup($0) })
        }
      }
    }
    .padding(.leading, Metrics.imageIndent)
    .padding(.trailing, Batch.rowInset)
    .padding(.vertical, Batch.padding)
  }

  private func confirmDelete(_ images: [CompressHistoryModel.Image]) {
    guard !images.isEmpty else { return }
    let prompt = CompressHistoryModel.deletePrompt(for: images)
    CompressHistoryModel.runDeleteAlert(prompt) { action in
      Task { await model.delete(images, action: action) }
    }
  }

  private func confirmDeleteBackup(_ images: [CompressHistoryModel.Image]) {
    let targets = images.filter(\.canDeleteBackup)
    guard !targets.isEmpty else { return }
    CompressHistoryModel.runDeleteBackupAlert(count: targets.count) { confirmed in
      guard confirmed else { return }
      Task { await model.deleteBackups(targets) }
    }
  }
}

/// Show in Finder, Open, Copy, then Restore Original / Trash Compressed
/// Copies / Delete Backup, and Delete….
struct CompressHistoryImageMenu: View {
  @ObservedObject var model: CompressHistoryModel
  let id: CompressHistoryModel.Image.ID
  let onDelete: ([CompressHistoryModel.Image]) -> Void
  let onDeleteBackup: ([CompressHistoryModel.Image]) -> Void

  var body: some View {
    let targets = model.menuTargets(id)
    // Copies in Photos have no file to show and nothing to restore.
    let images = targets.filter { !$0.isInPhotos }
    if !images.isEmpty {
      fileActions(images)
      Divider()
    }
    Button("Delete…") { onDelete(targets) }
      .disabled(model.isWorking)
  }

  @ViewBuilder private func fileActions(_ images: [CompressHistoryModel.Image]) -> some View {
    Button("Show in Finder") { model.showInFinder(images) }
    Button("Open") { model.open(images) }
    Button("Copy") { model.copy(images) }
    Divider()
    if !images.isEmpty && images.allSatisfy(\.canDeleteBackup) {
      Button("\(CompressHistoryModel.deleteBackupTitle)…") { onDeleteBackup(images) }
        .disabled(model.isWorking)
    } else if !images.isEmpty && images.allSatisfy(\.isBeside) {
      Button(CompressHistoryModel.trashCompressedCopiesTitle) {
        Task { await model.restore(images) }
      }
      .disabled(!images.contains(where: \.canRestore) || model.isWorking)
    } else if images.contains(where: \.isBeside) && images.contains(where: \.replacedOriginal) {
      Button("Restore Original") {
        Task { await model.restore(images.filter(\.replacedOriginal)) }
      }
      .disabled(!images.contains(where: { $0.replacedOriginal && $0.canRestore }) || model.isWorking)
      Button(CompressHistoryModel.trashCompressedCopiesTitle) {
        Task { await model.restore(images.filter(\.isBeside)) }
      }
      .disabled(!images.contains(where: { $0.isBeside && $0.canRestore }) || model.isWorking)
    } else {
      Button("Restore Original") { Task { await model.restore(images) } }
        .disabled(!images.contains(where: \.canRestore) || model.isWorking)
    }
  }
}

/// An image of an open run in the table: the status mark for the
/// exceptions, thumbnail and name, Format, Before, After, Saved, and its
/// trailing action (Restore / Trash Compressed Copies / Delete Backup).
struct CompressHistoryImageRow: View {
  let image: CompressHistoryModel.Image
  let showsStatus: Bool
  let showsFormat: Bool
  let isSelected: Bool
  let isWorking: Bool
  let thumbnails: BatchThumbnails
  let onRestore: () -> Void
  let onDeleteBackup: () -> Void
  @State private var thumbnail: NSImage?

  var body: some View {
    HStack(spacing: Batch.columnGap) {
      if showsStatus {
        Group {
          switch image.status {
          case .compressed: Color.clear
          case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
          case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(PinaxPalette.red)
          }
        }
        .frame(width: Batch.statusWidth)
      }
      HStack(spacing: DesignMetrics.spacing.s) {
        Group {
          if let thumbnail {
            Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
          } else {
            Color.secondary.opacity(0.15)
          }
        }
        .frame(width: Batch.thumbnail, height: Batch.thumbnail)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        Text(image.name).lineLimit(1).truncationMode(.middle).help(image.isInPhotos ? CompressCardStatus.addedToPhotos : image.current.path)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if showsFormat {
        Text(CompressHistoryModel.formatTitle(image)).lineLimit(1)
          .frame(width: Metrics.imageFormatWidth, alignment: .leading)
      }
      Text(PinaxFormat.fileSize(Int64(image.bytesBefore))).foregroundStyle(.secondary)
        .monospacedDigit().lineLimit(1)
        .frame(width: Batch.sizeWidth, alignment: .trailing)
      Text(image.status == .compressed ? PinaxFormat.fileSize(Int64(image.bytesAfter ?? 0)) : "")
        .fontWeight(.semibold).monospacedDigit().lineLimit(1)
        .frame(width: Batch.afterWidth, alignment: .trailing)
      saved.lineLimit(1).frame(width: Metrics.imageSavedWidth, alignment: .trailing)
      trailingAction.frame(width: Metrics.imageActionWidth, alignment: .trailing)
    }
    .font(.system(size: 13))
    .padding(.leading, Metrics.imageIndent)
    .padding(.trailing, Batch.rowInset)
    .frame(height: Batch.rowHeight)
    .background(isSelected ? BatchCompressPalette.selection : Color.clear)
    .task(id: image.id) {
      let source = await Task.detached { image.thumbnailSource }.value
      guard !Task.isCancelled else { return }
      thumbnail = thumbnails.cached(source)
      if thumbnail == nil {
        let loaded = await thumbnails.load(source)
        guard !Task.isCancelled else { return }
        thumbnail = loaded
      }
    }
  }

  @ViewBuilder private var trailingAction: some View {
    if image.canRestore {
      Button(action: onRestore) {
        Image(systemName: image.isBeside ? "trash" : "arrow.uturn.backward")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .disabled(isWorking)
      .help(
        image.isBeside
          ? CompressHistoryModel.trashCompressedCopiesHelp : "Restore Original")
      .accessibilityLabel(
        image.isBeside ? CompressHistoryModel.trashCompressedCopiesTitle : "Restore Original")
    } else if image.canDeleteBackup {
      Button(action: onDeleteBackup) {
        Image(systemName: "trash")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .disabled(isWorking)
      .help(CompressHistoryModel.deleteBackupTitle)
      .accessibilityLabel(CompressHistoryModel.deleteBackupTitle)
    } else if image.isInPhotos {
      InPhotosMark()
    } else {
      Color.clear
    }
  }

  @ViewBuilder private var saved: some View {
    let title = CompressHistoryModel.savedTitle(image) ?? ""
    if image.restoredAt == nil, let percent = image.percent {
      Text(title).fontWeight(.semibold).monospacedDigit()
        .foregroundStyle(percent < 0 ? BatchCompressPalette.saved : .secondary)
    } else {
      Text(title).font(.system(size: 12))
        .foregroundStyle(image.status.isFailed ? PinaxPalette.red : .secondary)
        .help(title)
    }
  }
}

/// An image of an open run in the grid, as the batch window's cell: the
/// thumbnail with its badge, the name under it; skipped and failed cells
/// dimmed.
struct CompressHistoryCell: View {
  let image: CompressHistoryModel.Image
  let side: CGFloat
  let isSelected: Bool
  let thumbnails: BatchThumbnails
  @State private var thumbnail: NSImage?

  /// `250 kB · −82%`, the reason, or `Restored`; below 88 pt one value.
  static func badge(_ image: CompressHistoryModel.Image, compact: Bool) -> String {
    if image.restoredAt != nil { return "Restored" }
    switch image.status {
    case .compressed:
      let after = PinaxFormat.fileSize(Int64(image.bytesAfter ?? image.bytesBefore))
      guard let percent = image.percent else { return after }
      let saved = BatchCompressRowView.percentText(percent)
      return compact ? saved : "\(after) · \(saved)"
    case .skipped(let reason), .failed(let reason): return reason
    }
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Batch.cellRadius, style: .continuous)
    VStack(alignment: .leading, spacing: Batch.cellNameGap) {
      Color.secondary.opacity(0.12)
        .overlay {
          if let thumbnail { Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .opacity(image.status == .compressed ? 1 : Batch.dimmedOpacity)
        .overlay(alignment: .bottomLeading) { badge.padding(DesignMetrics.spacing.xs) }
        .overlay { if isSelected { shape.strokeBorder(PinaxPalette.accentFill, lineWidth: 2.5) } }
      Text(image.name)
        .font(.system(size: side < Batch.cellCompact ? 10 : 11))
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(width: side, alignment: .leading)
        .help(image.isInPhotos ? CompressCardStatus.addedToPhotos : image.current.path)
    }
    .task(id: image.id) {
      let source = await Task.detached { image.thumbnailSource }.value
      guard !Task.isCancelled else { return }
      thumbnail = thumbnails.cached(source, size: .cell)
      if thumbnail == nil {
        let loaded = await thumbnails.load(source, size: .cell)
        guard !Task.isCancelled else { return }
        thumbnail = loaded
      }
    }
  }

  @ViewBuilder private var badge: some View {
    let text = Self.badge(image, compact: side < Batch.cellCompact)
    if image.status.isFailed {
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

extension LocalCompressHistoryImage.Status {
  var isFailed: Bool {
    if case .failed = self { return true }
    return false
  }
}
