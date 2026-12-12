import AppKit
import CatalogCore
import SwiftUI
import UniformTypeIdentifiers

/// The batch window's numbers: 900 wide (at least 760 × 560), 20 in,
/// rows of 30 pt with a 20 pt thumbnail, the form's columns 16 apart.
enum BatchCompressMetrics {
  static let width: CGFloat = 900
  static let height: CGFloat = 760
  static let minWidth: CGFloat = 760
  static let minHeight: CGFloat = 560
  static let padding: CGFloat = 20
  static let rowHeight: CGFloat = 30
  static let headerHeight: CGFloat = 28
  static let thumbnail: CGFloat = 20
  static let statusWidth: CGFloat = 20
  static let typeWidth: CGFloat = 90
  static let sizeWidth: CGFloat = 90
  static let formatWidth: CGFloat = 110
  static let resultSizeWidth: CGFloat = 150
  static let savedWidth: CGFloat = 130
  static let dimensionsWidth: CGFloat = 96
  static let columnGap: CGFloat = 16
  static let rowInset: CGFloat = 12
  static let progressWidth: CGFloat = 180
  static let edgeFieldWidth: CGFloat = 72
  static let cardRadius: CGFloat = 10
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

/// The batch window's content: the file table, the settings form while
/// preparing or adjusting, and the bars along the bottom.
struct BatchCompressView: View {
  @ObservedObject var model: BatchCompressModel
  @State private var isTargeted = false

  var body: some View {
    Group {
      if model.rows.isEmpty && model.phase == .preparing {
        emptyDropArea
      } else {
        content
      }
    }
    .frame(minWidth: Metrics.minWidth, minHeight: Metrics.minHeight)
    .background(PinaxPalette.Settings.window)
    .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
      guard model.phase == .preparing else { return false }
      Task { await model.add(await BatchCompressDrop.urls(from: providers)) }
      return true
    }
    .sheet(item: $model.restoreReport) { report in
      BatchRestoreReportSheet(report: report) { model.restoreReport = nil }
    }
  }

  private var content: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: Metrics.columnGap) {
        BatchCompressTable(model: model)
          .overlay {
            if isTargeted {
              RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(PinaxPalette.accentFill, lineWidth: 2)
            }
          }
        if model.phase == .preparing || (model.phase == .finished && model.isAdjusting) {
          BatchCompressForm(model: model)
            .disabled(model.isBusy)
        }
      }
      .padding([.horizontal, .top], Metrics.padding)
      .padding(.bottom, Metrics.columnGap)
      footer
    }
  }

  @ViewBuilder private var footer: some View {
    switch model.phase {
    case .preparing:
      Divider()
      BatchPrepareBar(model: model)
    case .running:
      Divider()
      BatchProgressBar(
        label: "\(model.progress.done) of \(model.progress.total)",
        fraction: model.progress.total == 0
          ? 0 : Double(model.progress.done) / Double(model.progress.total),
        detail: runningDetail, cancel: model.cancel)
    case .finished:
      if model.isAdjusting {
        Divider()
        if model.isRedoing {
          BatchProgressBar(
            label: "Redoing \(min(model.progress.done + 1, model.progress.total)) of \(model.progress.total)",
            fraction: model.progress.total == 0
              ? 0 : Double(model.progress.done) / Double(model.progress.total),
            detail: nil, cancel: model.cancel)
        } else {
          BatchApplyBar(model: model)
        }
      }
      Divider()
      BatchSummaryBar(model: model)
      Divider()
      BatchResultActions(model: model)
    }
  }

  /// `38,1 MB → 9,2 MB so far`.
  private var runningDetail: String? {
    let totals = model.totals
    guard totals.compressed > 0 else { return nil }
    return "\(PinaxFormat.fileSize(totals.bytesBefore)) → \(PinaxFormat.fileSize(totals.bytesAfter)) so far"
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
    .padding(Metrics.padding)
  }
}

// MARK: Table

/// The file list as the migration sheet draws its lists: one white
/// rounded group, hairlines between rows, rows of 30 pt.
struct BatchCompressTable: View {
  @ObservedObject var model: BatchCompressModel
  @FocusState private var isFocused: Bool

  private var showsResults: Bool { model.phase != .preparing }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
    VStack(spacing: 0) {
      header
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(model.rows) { row in
              BatchCompressRowView(
                row: row, showsResults: showsResults,
                isSelected: model.selection.contains(row.id), thumbnails: model.thumbnails
              )
              .id(row.id)
              .contentShape(Rectangle())
              .onTapGesture {
                let flags = NSEvent.modifierFlags
                model.select(
                  row.id, command: flags.contains(.command), shift: flags.contains(.shift))
                isFocused = true
              }
              .onTapGesture(count: 2) {
                model.select(row.id)
                model.openSelected()
              }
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
    .background(PinaxPalette.Settings.group, in: shape)
    .clipShape(shape)
    .overlay(shape.strokeBorder(PinaxPalette.Settings.groupRing, lineWidth: 1))
    .focusable()
    .focusEffectDisabled()
    .focused($isFocused)
    .onDeleteCommand { model.removeSelected() }
    .onMoveCommand { direction in
      switch direction {
      case .up: model.moveSelection(by: -1)
      case .down: model.moveSelection(by: 1)
      default: break
      }
    }
    .onKeyPress(characters: ["a"], phases: .down) { press in
      guard press.modifiers.contains(.command) else { return .ignored }
      model.selectAll()
      return .handled
    }
  }

  private var header: some View {
    HStack(spacing: Metrics.columnGap) {
      if showsResults {
        Color.clear.frame(width: Metrics.statusWidth)
      }
      headerTitle("Name", column: .name)
        .padding(.leading, Metrics.thumbnail + DesignMetrics.spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
      if showsResults {
        headerTitle("Format", column: nil)
          .frame(width: Metrics.formatWidth, alignment: .leading)
        headerTitle("Size", column: .size)
          .frame(width: Metrics.resultSizeWidth, alignment: .leading)
        headerTitle("Saved", column: nil)
          .frame(width: Metrics.savedWidth, alignment: .trailing)
        headerTitle("Dimensions", column: nil)
          .frame(width: Metrics.dimensionsWidth, alignment: .trailing)
      } else {
        headerTitle("Type", column: .type)
          .frame(width: Metrics.typeWidth, alignment: .leading)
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
    if let column, !showsResults {
      Button { model.sort(by: column) } label: { label.contentShape(Rectangle()) }
        .buttonStyle(.plain)
    } else {
      label
    }
  }
}

/// One row: status (once running), thumbnail and name, then the columns.
struct BatchCompressRowView: View {
  let row: BatchCompressRow
  let showsResults: Bool
  let isSelected: Bool
  let thumbnails: BatchThumbnails
  @State private var image: NSImage?

  var body: some View {
    HStack(spacing: Metrics.columnGap) {
      if showsResults {
        BatchStatusIcon(status: row.status)
          .frame(width: Metrics.statusWidth)
      }
      HStack(spacing: DesignMetrics.spacing.s) {
        thumbnail
        Text(row.name)
          .font(.system(size: 12, design: .monospaced))
          .lineLimit(1)
          .truncationMode(.middle)
          .help(row.current.path)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if showsResults {
        resultColumns
      } else {
        Text(row.sourceType)
          .foregroundStyle(.secondary)
          .frame(width: Metrics.typeWidth, alignment: .leading)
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
      if image == nil { image = await thumbnails.load(row.source) }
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
    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
  }

  private var isPending: Bool {
    switch row.status {
    case .waiting, .working, .notStarted: return true
    default: return false
    }
  }

  @ViewBuilder private var resultColumns: some View {
    Text(row.formatText)
      .foregroundStyle(isPending ? .secondary : .primary)
      .lineLimit(1)
      .frame(width: Metrics.formatWidth, alignment: .leading)
    sizeText
      .lineLimit(1)
      .truncationMode(.tail)
      .frame(width: Metrics.resultSizeWidth, alignment: .leading)
    savedText
      .lineLimit(1)
      .frame(width: Metrics.savedWidth, alignment: .trailing)
    Text(PinaxFormat.dimensions(width: row.pixelSize?.width, height: row.pixelSize?.height) ?? "")
      .foregroundStyle(.secondary)
      .monospacedDigit()
      .frame(width: Metrics.dimensionsWidth, alignment: .trailing)
  }

  @ViewBuilder private var sizeText: some View {
    let before = PinaxFormat.fileSize(Int64(row.sourceBytes))
    switch row.status {
    case .working:
      Text("Compressing…").foregroundStyle(.secondary)
    case .compressed:
      let after = PinaxFormat.fileSize(Int64(row.outputBytes ?? row.sourceBytes))
      (Text("\(before) → ") + Text(after).fontWeight(.semibold)).monospacedDigit()
    case .failed(let message):
      Text(message).foregroundStyle(PinaxPalette.red).help(message)
    case .waiting, .notStarted:
      Text(before).foregroundStyle(.secondary).monospacedDigit()
    case .skipped, .restored:
      Text(before).monospacedDigit()
    }
  }

  @ViewBuilder private var savedText: some View {
    switch row.status {
    case .compressed:
      if let percent = row.percent {
        Text(percent < 0 ? "−\(-percent)%" : "+\(percent)%")
          .fontWeight(.semibold)
          .monospacedDigit()
          .foregroundStyle(percent < 0 ? BatchCompressPalette.saved : .secondary)
      }
    case .skipped(let reason):
      Text(reason).font(.system(size: 12)).foregroundStyle(.secondary)
    case .restored:
      Text("Original restored").font(.system(size: 12)).foregroundStyle(.secondary)
    case .notStarted:
      Text("Not started").font(.system(size: 12)).foregroundStyle(.secondary)
    default:
      EmptyView()
    }
  }
}

/// Waiting ring, spinner, done check, skipped dash, failed cross, restored.
struct BatchStatusIcon: View {
  let status: BatchCompressRow.Status

  var body: some View {
    switch status {
    case .waiting, .notStarted:
      Image(systemName: "circle").foregroundStyle(.tertiary)
    case .working:
      ProgressView().controlSize(.mini).tint(PinaxPalette.accentFill)
    case .compressed:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(BatchCompressPalette.saved)
    case .skipped:
      Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
    case .failed:
      Image(systemName: "xmark.circle.fill").foregroundStyle(PinaxPalette.red)
    case .restored:
      Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(PinaxPalette.accentFill)
    }
  }
}

// MARK: Bars

/// Preparing: `84 files · drop to add more, select and ⌫ to remove`,
/// Reset, Cancel, Compress 84 Images.
struct BatchPrepareBar: View {
  @ObservedObject var model: BatchCompressModel

  var body: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text(PinaxFormat.count(model.rows.count, singular: "file")).fontWeight(.semibold)
        + Text(" · drop to add more, select and ⌫ to remove").foregroundStyle(.secondary)
      if model.isAdding { ProgressView().controlSize(.small) }
      Spacer()
      Button("Reset") { model.reset() }
      Button("Cancel") { NSApp.keyWindow?.performClose(nil) }
        .keyboardShortcut(.cancelAction)
      Button("Compress \(PinaxFormat.count(model.rows.count, singular: "Image"))") { model.start() }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(model.rows.isEmpty || model.isAdding)
    }
    .padding(.horizontal, Metrics.padding)
    .padding(.vertical, DesignMetrics.spacing.m)
  }
}

/// A run or an Apply in progress: `31 of 84`, a bar, a detail, Cancel.
struct BatchProgressBar: View {
  let label: String
  let fraction: Double
  let detail: String?
  let cancel: () -> Void

  var body: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      ProgressView().controlSize(.small)
      Text(label).fontWeight(.semibold).monospacedDigit()
      ProgressView(value: fraction)
        .progressViewStyle(.linear)
        .tint(PinaxPalette.accentFill)
        .frame(width: Metrics.progressWidth)
      if let detail {
        Text(detail).foregroundStyle(.secondary).monospacedDigit()
      }
      Spacer()
      Button("Cancel", action: cancel)
        .keyboardShortcut(.cancelAction)
    }
    .padding(.horizontal, Metrics.padding)
    .padding(.vertical, DesignMetrics.spacing.m)
  }
}

/// Adjusting: what changed and for which rows, Apply to Selection, Apply
/// to All.
struct BatchApplyBar: View {
  @ObservedObject var model: BatchCompressModel

  var body: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text(model.changeSummary)
        .foregroundStyle(model.canApplyToAll || model.canApplyToSelection ? .primary : .secondary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer()
      Button("Apply to Selection") { model.apply(toSelection: true) }
        .disabled(!model.canApplyToSelection)
      Button("Apply to All") { model.apply(toSelection: false) }
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(!model.canApplyToAll)
    }
    .padding(.horizontal, Metrics.padding)
    .padding(.vertical, DesignMetrics.spacing.m)
  }
}

/// Results: `82 done · 2 skipped · 96,2 MB → 14,7 MB · −85%`, as the
/// Optimize report's status line, and Adjust Settings….
struct BatchSummaryBar: View {
  @ObservedObject var model: BatchCompressModel

  var body: some View {
    let totals = model.totals
    HStack(spacing: DesignMetrics.spacing.s) {
      Image(systemName: totals.failed > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
        .foregroundStyle(totals.failed > 0 ? PinaxPalette.red : BatchCompressPalette.saved)
      Self.summary(totals)
        .lineLimit(1)
      Spacer()
      Button {
        model.isAdjusting.toggle()
      } label: {
        Label(model.isAdjusting ? "Hide Settings" : "Adjust Settings…", systemImage: "slider.horizontal.3")
      }
      .disabled(model.isRedoing)
    }
    .padding(.horizontal, Metrics.padding)
    .padding(.vertical, DesignMetrics.spacing.m)
  }

  static func summary(_ totals: BatchCompressModel.Totals) -> Text {
    var text = Text("\(totals.compressed) done").fontWeight(.semibold)
    func part(_ string: String) {
      text = text + Text(" · \(string)").foregroundStyle(.secondary)
    }
    if totals.skipped > 0 { part("\(totals.skipped) skipped") }
    if totals.failed > 0 { part("\(totals.failed) failed") }
    if totals.restored > 0 { part("\(totals.restored) restored") }
    if totals.compressed > 0 {
      part(
        "\(PinaxFormat.fileSize(totals.bytesBefore)) → \(PinaxFormat.fileSize(totals.bytesAfter))")
      if let percent = totals.percent {
        text =
          text + Text(" · ").foregroundStyle(.secondary)
          + Text(percent < 0 ? "−\(-percent)%" : "+\(percent)%")
          .fontWeight(.semibold)
          .foregroundStyle(percent < 0 ? BatchCompressPalette.saved : .secondary)
      }
    }
    return text.monospacedDigit()
  }
}

/// The selected rows' Show in Finder, Open, Copy on the left; the whole
/// batch's Restore Originals, Show Backups in Finder, Delete Backups… on
/// the right.
struct BatchResultActions: View {
  @ObservedObject var model: BatchCompressModel

  var body: some View {
    let hasSelection = !model.selection.isEmpty
    HStack(spacing: DesignMetrics.spacing.s) {
      Button("Show in Finder") { model.showSelectedInFinder() }
        .disabled(!hasSelection)
      Button("Open") { model.openSelected() }
        .disabled(!hasSelection)
      Button("Copy") { model.copySelected() }
        .disabled(!hasSelection)
      Spacer()
      Button("Restore Originals") { Task { await model.restoreOriginals() } }
        .disabled(model.restorableRows.isEmpty || model.isBusy)
      Button("Show Backups in Finder") { model.showBackupsInFinder() }
        .disabled(model.backupFolders.isEmpty)
      Button("Delete Backups…") { confirmDelete() }
        .disabled(model.backupFolders.isEmpty || model.isBusy)
    }
    .padding(.horizontal, Metrics.padding)
    .padding(.vertical, DesignMetrics.spacing.m)
  }

  private func confirmDelete() {
    let alert = NSAlert()
    alert.messageText = "Delete This Batch's Backups?"
    alert.informativeText = "The compressed files stay. Their originals can no longer be restored."
    alert.addButton(withTitle: "Delete Backups")
    alert.addButton(withTitle: "Cancel")
    alert.buttons.first?.hasDestructiveAction = true
    let handle: (NSApplication.ModalResponse) -> Void = { response in
      if response == .alertFirstButtonReturn { model.deleteBackups() }
    }
    if let window = NSApp.keyWindow {
      alert.beginSheetModal(for: window, completionHandler: handle)
    } else {
      handle(alert.runModal())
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

// MARK: Dropping

enum BatchCompressDrop {
  /// The file URLs on a drop.
  static func urls(from providers: [NSItemProvider]) async -> [URL] {
    var urls: [URL] = []
    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      let url: URL? = await withCheckedContinuation { continuation in
        _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
      }
      if let url, url.isFileURL { urls.append(url) }
    }
    return urls
  }
}
