import AppKit
import CatalogCore
import SwiftUI

/// The action chosen in the history window's Delete… alert (or Settings ▸
/// Compress ▸ Clear History…).
public enum CompressHistoryDeleteAction: Equatable, Sendable {
  case cancel
  case deleteRecord
  case moveOriginalsToTrash
  case deleteRecordAndOriginals

  public var buttonTitle: String {
    switch self {
    case .cancel: return "Cancel"
    case .deleteRecord: return "Delete Record"
    case .moveOriginalsToTrash: return "Move Originals to Trash"
    case .deleteRecordAndOriginals: return "Delete Record and Originals"
    }
  }

  public var isDestructive: Bool { self == .deleteRecordAndOriginals }
}

/// The title, message and buttons for a history delete confirmation alert.
public struct CompressHistoryDeletePrompt: Equatable, Sendable {
  public let title: String
  public let message: String
  public let hasOriginals: Bool
  /// Ordered buttons; the first (`Cancel`) is the default.
  public let actions: [CompressHistoryDeleteAction]

  public init(title: String, hasOriginals: Bool) {
    self.title = title
    self.hasOriginals = hasOriginals
    if hasOriginals {
      self.message = "Originals stay until they expire."
      self.actions = [
        .cancel, .deleteRecord, .moveOriginalsToTrash, .deleteRecordAndOriginals,
      ]
    } else {
      self.message = "The images on disk are not changed."
      self.actions = [.cancel, .deleteRecord]
    }
  }
}

/// The compress history: every run still on record, newest first, the
/// drop zone's one row per day. One run opens at a time to its images;
/// the history reads manifests only, so it works without a library and
/// after a restart, and clearing the zone's cards leaves it as it is.
@MainActor
public final class CompressHistoryModel: ObservableObject {
  public typealias Run = LocalCompressHistoryRun
  public typealias Image = LocalCompressHistoryImage

  public static let trashCompressedCopiesTitle = "Trash Compressed Copies"
  public static let trashCompressedCopiesHelp =
    "Moves the compressed copies to the Trash. The originals were not changed."
  public static let deleteBackupTitle = "Delete Backup"
  public static let deleteBackupAlertMessage =
    "The original is already restored. This cannot be undone."

  public static func deleteBackupAlertTitle(count: Int) -> String {
    count == 1 ? "Delete Backup?" : "Delete \(PinaxFormat.count(count, singular: "Backup"))?"
  }

  @Published public private(set) var runs: [Run] = []
  @Published public private(set) var hasLoaded = false
  /// The run whose images show; nil while every run is closed.
  @Published public var openRunID: Run.ID?
  @Published public var selectedRunID: Run.ID?
  /// Images of the open run.
  @Published public var imageSelection: Set<Image.ID> = []
  @Published public private(set) var isWorking = false
  @Published public var restoreReport: BatchCompressModel.RestoreReport?
  /// The run to scroll to once, after a way in asked for it.
  @Published public var scrollTarget: Run.ID?

  public let compressor: LocalCompressor
  public let retentionDays: () -> Int
  public let now: () -> Date
  /// Where a manifest without a source came from, by backup run.
  public var guessSources: @Sendable () -> [String: LocalCompressSource] = { [:] }
  /// After a restore or a delete: Settings ▸ Compress recounts.
  public var onChange: () -> Void = {}
  /// The status bar's Settings…: Settings ▸ Compress.
  public var openSettings: () -> Void = {}
  /// The empty window's Compress Images….
  public var compressImages: () -> Void = {}
  let thumbnails = BatchThumbnails()
  /// Backup runs to open once loaded.
  private var pendingReveal: [String]?

  public init(
    compressor: LocalCompressor, retentionDays: @escaping () -> Int,
    now: @escaping () -> Date = Date.init
  ) {
    self.compressor = compressor
    self.retentionDays = retentionDays
    self.now = now
  }

  public var openRun: Run? { runs.first { $0.id == openRunID } }
  public var selectedRun: Run? { runs.first { $0.id == selectedRunID } }

  /// Grid | Table and the zoom act on an open run's images only.
  public var hasOpenRun: Bool { openRun != nil }

  public func load() async {
    let store = compressor.store
    let guess = guessSources
    runs = await Task.detached(priority: .userInitiated) {
      let sources = guess()
      return LocalCompressHistory.load(store: store) { sources[$0] }
    }.value
    hasLoaded = true
    if let openRunID, !runs.contains(where: { $0.id == openRunID }) { self.openRunID = nil }
    if let selectedRunID, !runs.contains(where: { $0.id == selectedRunID }) { self.selectedRunID = nil }
    let ids = Set(openRun?.images.map(\.id) ?? [])
    imageSelection.formIntersection(ids)
    if let pending = pendingReveal {
      pendingReveal = nil
      reveal(backupRuns: pending)
    }
  }

  /// Opens and selects the row holding any of `backupRuns`, and scrolls to
  /// it: from the batch window or an Activity entry.
  public func reveal(backupRuns: [String]) {
    guard !backupRuns.isEmpty else { return }
    guard hasLoaded else {
      pendingReveal = backupRuns
      return
    }
    guard let run = runs.first(where: { !Set($0.runIDs).isDisjoint(with: backupRuns) }) else {
      return
    }
    open(run.id)
    scrollTarget = run.id
  }

  // MARK: Opening and selecting

  public func toggle(_ id: Run.ID) {
    if openRunID == id {
      openRunID = nil
      imageSelection = []
    } else {
      open(id)
    }
  }

  public func open(_ id: Run.ID) {
    if openRunID != id { imageSelection = [] }
    openRunID = id
    selectedRunID = id
  }

  public func selectRun(_ id: Run.ID) {
    selectedRunID = id
    imageSelection = []
  }

  /// Up and down over the runs.
  public func moveRunSelection(by offset: Int) {
    guard !runs.isEmpty else { return }
    let current = runs.firstIndex { $0.id == selectedRunID } ?? (offset > 0 ? -1 : runs.count)
    let next = min(max(current + offset, 0), runs.count - 1)
    selectRun(runs[next].id)
    scrollTarget = runs[next].id
  }

  public func selectImage(_ id: Image.ID, command: Bool = false) {
    if let openRunID { selectedRunID = openRunID }
    if command {
      if imageSelection.contains(id) { imageSelection.remove(id) } else { imageSelection.insert(id) }
    } else {
      imageSelection = [id]
    }
  }

  /// A menu acts on the selection when the clicked image is in it,
  /// otherwise on that image.
  public func menuTargets(_ id: Image.ID) -> [Image] {
    let images = openRun?.images ?? []
    let ids = imageSelection.contains(id) ? imageSelection : [id]
    return images.filter { ids.contains($0.id) }
  }

  // MARK: Words

  /// `Today 14:20`, `Yesterday 17:02`, `Tue 8 Dec 11:15`; a drop-zone day
  /// without its time: `Today`, `Wed 9 Dec`.
  public func whenTitle(_ run: Run, locale: Locale = .current) -> String {
    let calendar = Calendar.current
    let day: String
    if calendar.isDate(run.date, inSameDayAs: now()) {
      day = "Today"
    } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now()),
      calendar.isDate(run.date, inSameDayAs: yesterday)
    {
      day = "Yesterday"
    } else {
      day = run.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(locale))
    }
    if run.isDay { return day }
    return "\(day) \(run.date.formatted(.dateTime.hour().minute().locale(locale)))"
  }

  /// `Drop zone`, `Batch window`, `Command line`, or a dash when unknown.
  public static func sourceTitle(_ run: Run) -> String { run.source?.title ?? "—" }

  /// Whole days the originals have left; 0 on their last day.
  public func daysLeft(_ run: Run) -> Int {
    let expiry = run.firstDate.addingTimeInterval(TimeInterval(retentionDays()) * 86_400)
    let remaining = expiry.timeIntervalSince(now())
    return remaining < 86_400 ? 0 : Int((remaining / 86_400).rounded(.up))
  }

  /// The day the originals go: `Wed 16 Dec`.
  public func expiryTitle(_ run: Run, locale: Locale = .current) -> String {
    let expiry = run.firstDate.addingTimeInterval(TimeInterval(retentionDays()) * 86_400)
    return expiry.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(locale))
  }

  static func shortDay(_ date: Date, locale: Locale = .current) -> String {
    date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
  }

  /// The Originals column: `7 days left`, `Next to originals`,
  /// `Deleted 10 Dec`, `Originals on another Mac`; narrow, `7 d left`,
  /// `Unchanged`, `Another Mac`.
  public func originalsTitle(_ run: Run, short: Bool = false) -> String {
    if run.isPhotosOnly { return short ? "In Photos" : "Added to Photos" }
    if run.isBesideOnly { return short ? "Unchanged" : "Next to originals" }
    if run.originalsOnAnotherMac { return short ? "Another Mac" : "Originals on another Mac" }
    if run.originalsDeleted, let pruned = run.prunedAt { return "Deleted \(Self.shortDay(pruned))" }
    if run.replacedCount == 0 { return "—" }
    let days = daysLeft(run)
    if days == 0 { return "Expires today" }
    return short ? "\(days) d left" : "\(PinaxFormat.count(days, singular: "day")) left"
  }

  /// Beside, deleted and imported read in grey; days left in the text colour.
  public func originalsAreQuiet(_ run: Run) -> Bool {
    run.isBesideOnly || run.originalsOnAnotherMac || run.originalsDeleted || run.replacedCount == 0
  }

  /// The open run's line: `1 replaced in place · 1 saved next to
  /// originals · originals kept until Wed 16 Dec`, `Copies saved next to the
  /// originals`, `Originals deleted on 10 Dec, after 7 days`,
  /// `Originals on another Mac`.
  public func runLine(_ run: Run) -> String {
    if run.isPhotosOnly { return "Copies added to Photos" }
    let photos = run.photosCount > 0 ? " · \(run.photosCount) added to Photos" : ""
    if run.isBesideOnly { return "Copies saved next to the originals\(photos)" }
    if run.originalsOnAnotherMac { return "Originals on another Mac\(photos)" }
    if run.originalsDeleted, let pruned = run.prunedAt {
      let days = max(1, Int((pruned.timeIntervalSince(run.firstDate) / 86_400).rounded()))
      return "Originals deleted on \(Self.shortDay(pruned)), after \(PinaxFormat.count(days, singular: "day"))\(photos)"
    }
    if run.replacedCount == 0 { return "Nothing was written" }
    var parts = ["\(run.replacedCount) replaced in place"]
    if run.besideCount > 0 { parts.append("\(run.besideCount) saved next to originals") }
    if run.photosCount > 0 { parts.append("\(run.photosCount) added to Photos") }
    parts.append("originals kept until \(expiryTitle(run))")
    return parts.joined(separator: " · ")
  }

  /// The title bar's subtitle: `9 runs · 184 MB of originals`, `No runs`.
  public var subtitle: String {
    guard !runs.isEmpty else { return "No runs" }
    let bytes = runs.reduce(Int64(0)) { $0 + $1.originalsBytes }
    return "\(PinaxFormat.count(runs.count, singular: "run")) · \(PinaxFormat.fileSize(bytes)) of originals"
  }

  public var imageCount: Int { runs.reduce(0) { $0 + $1.images.count } }
  public var bytesBefore: Int64 { runs.reduce(0) { $0 + $1.bytesBefore } }
  public var bytesAfter: Int64 { runs.reduce(0) { $0 + $1.bytesAfter } }

  /// The Saved column of an image: `−82%`, the reason it was left, or
  /// `Restored 10 Dec`.
  public static func savedTitle(_ image: Image) -> String? {
    if let restored = image.restoredAt { return "Restored \(shortDay(restored))" }
    switch image.status {
    case .compressed: return image.percent.map(BatchCompressRowView.percentText)
    case .skipped(let reason), .failed(let reason): return reason
    }
  }

  /// `PNG → JPEG`, or `JPEG`.
  public static func formatTitle(_ image: Image) -> String {
    let before = BatchCompressRow.typeName(forExtension: image.original.pathExtension)
    guard image.status == .compressed,
      let output = image.output?.lastPathComponent ?? image.photosName
    else { return before }
    let after = BatchCompressRow.typeName(forExtension: (output as NSString).pathExtension)
    return after == before ? before : "\(before) → \(after)"
  }

  // MARK: Run actions

  /// Show Originals: the copies of the replaced originals, selected in
  /// their folder.
  public func showOriginals(_ run: Run) {
    let files = run.backups
    guard !files.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting(files)
  }

  /// Show in Finder for a run: the copies it wrote that are still there.
  public func showCopies(_ run: Run) {
    let files = run.compressed.filter { $0.restoredAt == nil }.compactMap(\.output)
      .filter { FileManager.default.fileExists(atPath: $0.path) }
    guard !files.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting(files)
  }

  /// Restore All (or Trash Compressed Copies for a run saved beside): every
  /// image of the run that can still be put back.
  public func restoreAll(_ run: Run) async {
    await restore(run.restorable)
  }

  /// Restore All for replaced-in-place images of a run.
  public func restoreReplaced(_ run: Run) async {
    await restore(run.restorableReplaced)
  }

  /// Trash Compressed Copies for images saved beside their originals in a run.
  public func trashCompressedCopies(_ run: Run) async {
    await restore(run.restorableBeside)
  }

  /// Restore Original (or Trash Compressed Copies): the images given, with the
  /// engine's checks. Refusals open the batch window's result sheet.
  public func restore(_ images: [Image]) async {
    let refs = images.filter(\.canRestore).compactMap { image in
      image.ref.map { ($0, image.output ?? image.original) }
    }
    guard !refs.isEmpty, !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    let compressor = self.compressor
    let outcome = await Task.detached(priority: .userInitiated) {
      () -> (restored: Int, total: Int, refused: [BatchCompressModel.RestoreReport.Refusal]) in
      var restored = 0
      var refused: [BatchCompressModel.RestoreReport.Refusal] = []
      for (ref, url) in refs {
        let result = compressor.restore(ref)
        switch result.outcome {
        case .restored, .alreadyRestored: restored += 1
        default:
          refused.append(.init(name: url.lastPathComponent, url: url, outcome: result.outcome))
        }
      }
      return (restored, refs.count, refused)
    }.value
    if !outcome.refused.isEmpty {
      restoreReport = BatchCompressModel.RestoreReport(
        restored: outcome.restored, total: outcome.total, refused: outcome.refused)
    }
    await load()
    onChange()
  }

  // MARK: Delete & Delete Backup

  public static func deletePrompt(for run: Run) -> CompressHistoryDeletePrompt {
    let title = "Delete Run (\(PinaxFormat.count(run.images.count, singular: "Image")))?"
    return CompressHistoryDeletePrompt(title: title, hasOriginals: run.originalsBytes > 0)
  }

  public static func deletePrompt(for images: [Image]) -> CompressHistoryDeletePrompt {
    let title = "Delete \(PinaxFormat.count(images.count, singular: "Image"))?"
    let hasOriginals = images.contains(where: \.hasBackupFile)
    return CompressHistoryDeletePrompt(title: title, hasOriginals: hasOriginals)
  }

  public static func clearHistoryPrompt(for runs: [Run]) -> CompressHistoryDeletePrompt {
    let imageCount = runs.reduce(0) { $0 + $1.images.count }
    let title =
      "Clear \(PinaxFormat.count(runs.count, singular: "Run")) (\(PinaxFormat.count(imageCount, singular: "Image")))?"
    let hasOriginals = runs.contains { $0.originalsBytes > 0 }
    return CompressHistoryDeletePrompt(title: title, hasOriginals: hasOriginals)
  }

  public static func runDeleteAlert(
    _ prompt: CompressHistoryDeletePrompt, window: NSWindow? = nil,
    completion: @escaping @MainActor (CompressHistoryDeleteAction) -> Void
  ) {
    let alert = NSAlert()
    alert.messageText = prompt.title
    alert.informativeText = prompt.message
    for action in prompt.actions {
      let button = alert.addButton(withTitle: action.buttonTitle)
      if action.isDestructive { button.hasDestructiveAction = true }
    }
    let handle: (NSApplication.ModalResponse) -> Void = { response in
      let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
      let chosen = prompt.actions.indices.contains(index) ? prompt.actions[index] : .cancel
      completion(chosen)
    }
    if let host = window ?? NSApp.keyWindow {
      alert.beginSheetModal(for: host, completionHandler: handle)
    } else {
      handle(alert.runModal())
    }
  }

  public static func runDeleteBackupAlert(
    count: Int, window: NSWindow? = nil,
    completion: @escaping @MainActor (Bool) -> Void
  ) {
    let alert = NSAlert()
    alert.messageText = deleteBackupAlertTitle(count: count)
    alert.informativeText = deleteBackupAlertMessage
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: deleteBackupTitle).hasDestructiveAction = true
    let handle: (NSApplication.ModalResponse) -> Void = { response in
      completion(response == .alertSecondButtonReturn)
    }
    if let host = window ?? NSApp.keyWindow {
      alert.beginSheetModal(for: host, completionHandler: handle)
    } else {
      handle(alert.runModal())
    }
  }

  /// Applies the chosen Delete… action to a run.
  public func delete(_ run: Run, action: CompressHistoryDeleteAction) async {
    guard action != .cancel, !isWorking else { return }
    await deleteRuns([run], action: action)
  }

  /// Applies the chosen Delete… action to all runs (Clear History…).
  public func clearAll(action: CompressHistoryDeleteAction) async {
    guard action != .cancel, !isWorking else { return }
    await deleteRuns(runs, action: action)
  }

  private func deleteRuns(_ targets: [Run], action: CompressHistoryDeleteAction) async {
    let store = compressor.store
    let trash = compressor.trash
    let ids = targets.flatMap(\.runIDs)
    guard !ids.isEmpty else { return }
    isWorking = true
    defer { isWorking = false }
    await Task.detached(priority: .userInitiated) {
      for id in ids {
        switch action {
        case .cancel: break
        case .deleteRecord: try? store.deleteRecord(id)
        case .moveOriginalsToTrash: try? store.trashOriginalsAndDelete(id, trash: trash)
        case .deleteRecordAndOriginals: try? store.delete(id)
        }
      }
    }.value
    await load()
    onChange()
  }

  /// Applies the chosen Delete… action to one or more images.
  public func delete(_ images: [Image], action: CompressHistoryDeleteAction) async {
    guard action != .cancel, !images.isEmpty, !isWorking else { return }
    let store = compressor.store
    let trash = compressor.trash
    // Delete unwritten indices in reverse order per run so earlier indices
    // stay valid as later ones are removed.
    let refs = images.compactMap(\.ref)
    let unwritten = images.compactMap { image in
      image.unwrittenIndex.map { (runID: image.runID, index: $0) }
    }.sorted { $0.index > $1.index }
    isWorking = true
    defer { isWorking = false }
    await Task.detached(priority: .userInitiated) {
      for ref in refs {
        switch action {
        case .cancel: break
        case .deleteRecord: try? store.deleteImageRecord(ref)
        case .moveOriginalsToTrash: try? store.trashImageOriginalAndDelete(ref, trash: trash)
        case .deleteRecordAndOriginals: try? store.deleteImageAndOriginal(ref)
        }
      }
      for item in unwritten {
        try? store.deleteUnwrittenRecord(runID: item.runID, index: item.index)
      }
    }.value
    await load()
    onChange()
  }

  /// Delete Backup: removes the backed-up original for restored images.
  public func deleteBackups(_ images: [Image]) async {
    let refs = images.filter(\.canDeleteBackup).compactMap(\.ref)
    guard !refs.isEmpty, !isWorking else { return }
    let store = compressor.store
    isWorking = true
    defer { isWorking = false }
    await Task.detached(priority: .userInitiated) {
      for ref in refs { try? store.deleteBackup(of: ref) }
    }.value
    await load()
    onChange()
  }

  // MARK: Image actions

  public func showInFinder(_ images: [Image]) {
    let urls = images.map(\.current).filter { FileManager.default.fileExists(atPath: $0.path) }
    guard !urls.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting(urls)
  }

  public func open(_ images: [Image]) {
    for url in images.map(\.current) where FileManager.default.fileExists(atPath: url.path) {
      NSWorkspace.shared.open(url)
    }
  }

  /// Copy: the files themselves, as Finder copies them.
  public func copy(_ images: [Image]) {
    let urls = images.map(\.current).filter { FileManager.default.fileExists(atPath: $0.path) }
    guard !urls.isEmpty else { return }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.writeObjects(urls as [NSURL])
  }
}
