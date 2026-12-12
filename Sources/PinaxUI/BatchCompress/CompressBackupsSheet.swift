import AppKit
import CatalogCore
import SwiftUI

/// The backups list behind Settings ▸ Drop Zone ▸ Show Backups…: every
/// run that still keeps copies of originals, newest first, to restore or
/// delete. A run that only saved beside the originals keeps none and is
/// not listed; its folder still goes with the others when it expires.
@MainActor
public final class CompressBackupsModel: ObservableObject, Identifiable {
  public struct Run: Identifiable, Equatable, Sendable {
    public let id: String
    public let createdAt: Date
    /// Originals the run keeps a copy of.
    public let files: Int
    /// Bytes of those copies.
    public let bytes: Int64
    public let folder: URL
    /// Of those, not restored yet.
    public let restorable: Int
    /// How the run saved its copies: over the originals, beside them, or both.
    public let mode: String
    /// The copies of the originals, in the run's `files` folder.
    public var backups: [URL] = []
  }

  /// The runs the list shows: those keeping a copy of an original.
  nonisolated static func listed(_ runs: [LocalBackupRun]) -> [LocalBackupRun] {
    runs.filter { $0.backups > 0 && $0.backupBytes > 0 }
  }

  @Published public private(set) var runs: [Run] = []
  @Published public var selection: Set<Run.ID> = []
  @Published public private(set) var isWorking = false
  @Published public var restoreReport: BatchCompressModel.RestoreReport?

  public let compressor: LocalCompressor
  public let retentionDays: () -> Int
  public let now: () -> Date
  /// After a restore or a delete: the settings row recounts.
  public var onChange: () -> Void = {}

  public init(
    compressor: LocalCompressor, retentionDays: @escaping () -> Int,
    now: @escaping () -> Date = Date.init
  ) {
    self.compressor = compressor
    self.retentionDays = retentionDays
    self.now = now
  }

  public var totalBytes: Int64 { runs.reduce(0) { $0 + $1.bytes } }

  public var selectedRuns: [Run] { runs.filter { selection.contains($0.id) } }

  public func load() async {
    let store = compressor.store
    runs = await Task.detached(priority: .userInitiated) {
      Self.listed(store.runs()).compactMap { run -> Run? in
        let entries = (try? store.manifest(of: run.runID).entries) ?? []
        let written = entries.filter { $0.outputPath != nil }
        let backedUp = written.filter { entry in
          entry.backupPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        }
        guard !backedUp.isEmpty else { return nil }
        let replaced = written.filter(\.replacedOriginal).count
        let mode = replaced == written.count ? "Replaced in place" : "In place and beside"
        return Run(
          id: run.runID, createdAt: run.createdAt, files: backedUp.count,
          bytes: run.backupBytes, folder: run.folder,
          restorable: backedUp.filter { $0.restoredAt == nil }.count, mode: mode,
          backups: backedUp.compactMap { $0.backupPath.map { URL(fileURLWithPath: $0) } })
      }
    }.value
    selection.formIntersection(runs.map(\.id))
  }

  // MARK: Rows

  /// `Today, 09:38`, `Yesterday, 18:40`, `8 Dec, 21:05`.
  public func title(_ run: Run, locale: Locale = .current) -> String {
    let calendar = Calendar.current
    let time = run.createdAt.formatted(.dateTime.hour().minute().locale(locale))
    if calendar.isDate(run.createdAt, inSameDayAs: now()) { return "Today, \(time)" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now()),
      calendar.isDate(run.createdAt, inSameDayAs: yesterday)
    {
      return "Yesterday, \(time)"
    }
    let day = run.createdAt.formatted(.dateTime.day().month(.abbreviated).locale(locale))
    return "\(day), \(time)"
  }

  /// `7 days left`, `1 day left`, or nil on its last day (Expires today).
  public func daysLeft(_ run: Run) -> Int? {
    let expiry = run.createdAt.addingTimeInterval(TimeInterval(retentionDays()) * 86_400)
    let remaining = expiry.timeIntervalSince(now())
    guard remaining >= 86_400 else { return nil }
    return Int((remaining / 86_400).rounded(.up))
  }

  // MARK: Actions

  /// Restore: every file of the selected runs not restored yet. Refusals
  /// open the same result sheet as the batch window's.
  public func restoreSelected() async {
    let ids = selectedRuns.map(\.id)
    guard !ids.isEmpty, !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    let compressor = self.compressor
    let outcome = await Task.detached(priority: .userInitiated) {
      () -> (restored: Int, total: Int, refused: [BatchCompressModel.RestoreReport.Refusal]) in
      var restored = 0
      var total = 0
      var refused: [BatchCompressModel.RestoreReport.Refusal] = []
      for id in ids {
        let outputs = Dictionary(
          uniqueKeysWithValues: ((try? compressor.store.manifest(of: id).entries) ?? []).map {
            ($0.index, $0.outputPath)
          })
        for result in (try? compressor.restore(run: id)) ?? [] {
          total += 1
          switch result.outcome {
          case .restored, .alreadyRestored: restored += 1
          default:
            let url =
              (outputs[result.ref.index] ?? nil).map { URL(fileURLWithPath: $0) }
              ?? result.original ?? compressor.store.folder(of: id)
            refused.append(
              .init(name: url.lastPathComponent, url: url, outcome: result.outcome))
          }
        }
      }
      return (restored, total, refused)
    }.value
    if !outcome.refused.isEmpty {
      restoreReport = BatchCompressModel.RestoreReport(
        restored: outcome.restored, total: outcome.total, refused: outcome.refused)
    }
    await load()
    onChange()
  }

  /// Deletes the runs' backups (once confirmed).
  public func delete(_ ids: [Run.ID]) async {
    guard !ids.isEmpty else { return }
    let store = compressor.store
    await Task.detached(priority: .userInitiated) {
      for id in ids { try? store.delete(id) }
    }.value
    selection.subtract(ids)
    await load()
    onChange()
  }

  /// The selected runs' copies of the originals, selected in their folder.
  public func showSelectedInFinder() {
    let files = selectedRuns.flatMap(\.backups)
    guard !files.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting(files)
  }

  /// `Delete Backups of 82 Images?`
  static func deleteTitle(images: Int) -> String {
    "Delete Backups of \(PinaxFormat.count(images, singular: "Image"))?"
  }

  static let deleteMessage = "You can’t restore these originals afterwards."
}

extension Notification.Name {
  /// Backups were restored or deleted; the settings row recounts them.
  static let pinaxCompressBackupsChanged = Notification.Name("pinax.compressBackupsChanged")
}

/// The Backups sheet: rows of 46 pt with the run's time over where it came
/// from, its images, size and days left; Restore, Show in Finder, Delete
/// for the selection, Delete All… and Done.
struct CompressBackupsSheet: View {
  @ObservedObject var model: CompressBackupsModel
  let dismiss: () -> Void

  static let width: CGFloat = 640
  static let rowHeight: CGFloat = 46
  static let listHeight: CGFloat = 6 * 46

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.m) {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
        Text("Backups").pinaxTitle()
        Text(
          "Originals are deleted after \(PinaxFormat.count(model.retentionDays(), singular: "day"))."
        )
        .pinaxSecondary()
      }
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
        (Text(PinaxFormat.count(model.runs.count, singular: "run").uppercased())
          .fontWeight(.semibold)
          + Text(" · \(PinaxFormat.fileSize(model.totalBytes))"))
          .pinaxCaption()
          .foregroundStyle(.secondary)
          .padding(.leading, 2)
        list
      }
      HStack(spacing: DesignMetrics.spacing.s) {
        let hasSelection = !model.selection.isEmpty
        Button("Restore") { Task { await model.restoreSelected() } }
          .disabled(!hasSelection || model.isWorking)
        Button("Show in Finder") { model.showSelectedInFinder() }
          .disabled(!hasSelection)
        Button {
          confirmDelete(model.selectedRuns)
        } label: {
          Label("Delete", systemImage: "trash")
        }
        .disabled(!hasSelection || model.isWorking)
        Spacer()
        Button("Delete All…") { confirmDelete(model.runs) }
          .disabled(model.runs.isEmpty || model.isWorking)
        Button("Done", action: dismiss)
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
      }
    }
    .padding(DesignMetrics.spacing.xl)
    .frame(width: Self.width)
    .task { await model.load() }
    .sheet(item: $model.restoreReport) { report in
      BatchRestoreReportSheet(report: report) { model.restoreReport = nil }
    }
  }

  private var list: some View {
    let shape = RoundedRectangle(cornerRadius: BatchCompressMetrics.cardRadius, style: .continuous)
    return ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(model.runs) { run in
          row(run)
            .contentShape(Rectangle())
            .onTapGesture { select(run.id) }
          if run.id != model.runs.last?.id {
            Rectangle().fill(PinaxPalette.Settings.rowDivider).frame(height: 1)
          }
        }
      }
    }
    .frame(height: Self.listHeight)
    .overlay {
      if model.runs.isEmpty {
        Text("No backups").foregroundStyle(.secondary)
      }
    }
    .background(PinaxPalette.Settings.group, in: shape)
    .clipShape(shape)
    .overlay(shape.strokeBorder(PinaxPalette.Settings.groupRing, lineWidth: 1))
  }

  private func row(_ run: CompressBackupsModel.Run) -> some View {
    HStack(spacing: DesignMetrics.spacing.l) {
      VStack(alignment: .leading, spacing: 1) {
        Text(model.title(run)).fontWeight(.medium)
        Text(run.mode).pinaxCaption().foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Text(PinaxFormat.count(run.files, singular: "image"))
        .frame(width: 110, alignment: .leading)
      Text(PinaxFormat.fileSize(run.bytes))
        .monospacedDigit()
        .frame(width: 90, alignment: .trailing)
      Group {
        if let days = model.daysLeft(run) {
          Text("\(PinaxFormat.count(days, singular: "day")) left").foregroundStyle(.secondary)
        } else {
          Text("Expires today").foregroundStyle(PinaxPalette.red)
        }
      }
      .frame(width: 110, alignment: .trailing)
    }
    .padding(.horizontal, BatchCompressMetrics.rowInset)
    .frame(height: Self.rowHeight)
    .background(model.selection.contains(run.id) ? BatchCompressPalette.selection : Color.clear)
  }

  private func select(_ id: String) {
    let flags = NSEvent.modifierFlags
    if flags.contains(.command) || flags.contains(.shift) {
      if model.selection.contains(id) { model.selection.remove(id) } else { model.selection.insert(id) }
    } else {
      model.selection = [id]
    }
  }

  private func confirmDelete(_ runs: [CompressBackupsModel.Run]) {
    guard !runs.isEmpty else { return }
    let alert = NSAlert()
    alert.messageText = CompressBackupsModel.deleteTitle(images: runs.reduce(0) { $0 + $1.files })
    alert.informativeText = CompressBackupsModel.deleteMessage
    alert.addButton(withTitle: "Delete").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    let ids = runs.map(\.id)
    let handle: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .alertFirstButtonReturn else { return }
      Task { await model.delete(ids) }
    }
    if let window = NSApp.keyWindow {
      alert.beginSheetModal(for: window, completionHandler: handle)
    } else {
      handle(alert.runModal())
    }
  }
}
