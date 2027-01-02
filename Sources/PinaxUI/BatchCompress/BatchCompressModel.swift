import AppKit
import CatalogCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The batch window: prepare a list of images, compress them as one run,
/// then work with the results — restore, show the backups, or apply other
/// settings to some or all of them again.
///
/// Rows hold only URLs, sizes and pixel sizes; nothing here keeps an
/// image's bytes, so the window's memory stays flat however many files run.
@MainActor
public final class BatchCompressModel: ObservableObject {
  public enum Phase: Equatable, Sendable {
    case preparing
    case running
    case finished
  }

  /// Which buttons the status bar offers.
  public enum BarState: Equatable, Sendable {
    case preparing
    /// A run or an Apply is under way.
    case running
    /// The form differs from what was applied, and some row can be redone.
    case changed
    /// Some rows were cancelled before they started.
    case notStarted
    case finished
  }

  public enum SortColumn: Equatable, Sendable {
    case name, type, size
  }

  /// Progress through a run or an Apply.
  public struct Progress: Equatable, Sendable {
    public var done: Int
    public var total: Int
  }

  /// What Restore Originals did, shown when some were refused.
  public struct RestoreReport: Identifiable, Equatable {
    public struct Refusal: Identifiable, Equatable {
      public let id = UUID()
      public let name: String
      /// The file left as it is.
      public let url: URL
      public let outcome: LocalRestoreOutcome
    }

    public let id = UUID()
    public let restored: Int
    public let total: Int
    public let refused: [Refusal]

    public var title: String {
      "Restored \(restored) of \(PinaxFormat.count(total, singular: "Original"))"
    }

    public var sentence: String {
      let these = refused.count == 1 ? "This one" : "These \(refused.count)"
      if refused.allSatisfy({ $0.outcome == .outputChanged }) {
        return "\(these) changed after compressing and \(refused.count == 1 ? "was" : "were") left as \(refused.count == 1 ? "it is" : "they are")."
      }
      return "\(these) could not be restored and \(refused.count == 1 ? "was" : "were") left as \(refused.count == 1 ? "it is" : "they are")."
    }
  }

  @Published public private(set) var phase: Phase = .preparing
  @Published public private(set) var rows: [BatchCompressRow] = []
  @Published public var selection: Set<BatchCompressRow.ID> = []
  /// The settings form.
  @Published public var parameters: BatchCompressParameters
  /// The settings the last run or Apply used.
  @Published public private(set) var applied: BatchCompressParameters?
  /// Results: the settings form is open again (Adjust Settings…).
  @Published public var isAdjusting = false
  @Published public private(set) var progress = Progress(done: 0, total: 0)
  /// An Apply is redoing rows.
  @Published public private(set) var isRedoing = false
  @Published public private(set) var isAdding = false
  /// Images of the last drops that other apps did not hand over.
  @Published public private(set) var notReceived = 0
  @Published public private(set) var sort: (column: SortColumn, ascending: Bool) = (.name, true)
  @Published public var restoreReport: RestoreReport?
  @Published public private(set) var isRestoring = false

  public let compressor: LocalCompressor
  /// The settings Reset goes back to: Settings ▸ Drop Zone's, once wired.
  public var defaults: () -> LocalCompressSettings
  /// Where images from other apps are saved, to be compressed there.
  public var receivedFolder: () -> URL = { OriginalDownloader.defaultFolder }
  /// Whether photos from Photos are added there instead of saved.
  public var addsToPhotos: () -> Bool = { false }
  public var photoLibrary: any PhotoAdding = NoPhotoLibrary()
  /// The temporary files of rows that are added to Photos.
  private let temporaryImages = TemporaryImages()
  /// Where runs are recorded; nil records nothing.
  public var activity: () -> LocalCompressActivity?
  /// After a run or Apply ends: the activity panel rereads its runs.
  public var onActivity: () -> Void = {}
  /// The toolbar's history button: the history, this window's runs open.
  public var showHistory: (([String]) -> Void)?
  /// Done: closes the window showing this batch.
  public var closeWindow: (() -> Void)?
  /// The Longest edge field has focus, where Return only commits it.
  @Published public var isEditingLongestEdge = false

  private var task: Task<Void, Never>?
  private var anchor: BatchCompressRow.ID?
  /// The backup runs this window made.
  public private(set) var runIDs: [String] = []
  public let thumbnails = BatchThumbnails()

  public init(
    compressor: LocalCompressor = LocalCompressor(),
    defaults: @escaping () -> LocalCompressSettings = { .default },
    activity: @escaping () -> LocalCompressActivity? = { nil }
  ) {
    self.compressor = compressor
    self.defaults = defaults
    self.activity = activity
    self.parameters = BatchCompressParameters(defaults())
  }

  // MARK: Preparing

  public var isBusy: Bool { phase == .running || isRedoing || isRestoring }

  /// How many additions are under way.
  private var additions = 0 {
    didSet { if isAdding != (additions > 0) { isAdding = additions > 0 } }
  }
  /// The images other apps are still handing over.
  private var receiving: [PendingImage] = []

  /// Images another app is handing over: each is saved to the folder for
  /// such images as it arrives, and then listed. A photo that is added to
  /// Photos stays in its temporary folder instead.
  public func add(receiving images: [PendingImage]) async {
    guard phase == .preparing, !images.isEmpty else { return }
    additions += 1
    defer { additions -= 1 }
    notReceived = 0
    receiving += images
    let folder = receivedFolder()
    let addsToPhotos = self.addsToPhotos()
    await withTaskGroup(of: DroppedImage?.self) { group in
      for image in images {
        group.addTask {
          guard let file = try? await image.file() else { return nil }
          if addsToPhotos, image.origin == .photos {
            return DroppedImage(url: file, origin: image.origin, addsToPhotos: true)
          }
          return (try? ReceivedImages.save(file, to: folder))
            .map { DroppedImage(url: $0, origin: image.origin) }
        }
      }
      for await image in group {
        if let image { await add([image]) } else { notReceived += 1 }
      }
    }
    receiving.removeAll { image in images.contains { $0 === image } }
  }

  /// Adds files and the images inside folders, recursively, once each.
  public func add(_ urls: [URL]) async {
    await add(urls.map { DroppedImage(url: $0) })
  }

  public func add(_ images: [DroppedImage]) async {
    for image in images where image.addsToPhotos { temporaryImages.hold(image.url) }
    guard phase == .preparing, !images.isEmpty else { return }
    additions += 1
    defer { additions -= 1 }
    let urls = images.map(\.url)
    let sources = Dictionary(
      images.map { ($0.url.standardizedFileURL.path, $0) }, uniquingKeysWith: { $1 })
    let known = Set(rows.map { $0.source.standardizedFileURL.path })
    let excluded = compressor.store.root
    let fresh = await Task.detached(priority: .userInitiated) {
      LocalCompressor.collect(urls, excluding: excluded)
        .filter {
          LocalCompressor.imageExtensions.contains($0.pathExtension.lowercased())
            && !known.contains($0.path)
            // Stopped in the zone on its way here.
            && (sources[$0.path]?.addsToPhotos != true
              || FileManager.default.fileExists(atPath: $0.path))
        }
        .map {
          let source = sources[$0.path]
          return BatchCompressRow.read(
            $0, origin: source?.origin ?? .file, addsToPhotos: source?.addsToPhotos ?? false)
        }
    }.value
    guard phase == .preparing else { return }
    rows.append(contentsOf: fresh)
    applySort()
  }

  /// ⌫: removes the selected rows before the run.
  public func removeSelected() {
    guard phase == .preparing, !selection.isEmpty else { return }
    for row in selectedRows where row.addsToPhotos { temporaryImages.discard(row.source) }
    rows.removeAll { selection.contains($0.id) }
    selection = []
    anchor = nil
  }

  /// A column header: sort by it, or flip the order.
  public func sort(by column: SortColumn) {
    guard !isBusy else { return }
    sort = sort.column == column ? (column, !sort.ascending) : (column, true)
    applySort()
  }

  private func applySort() {
    let (column, ascending) = sort
    rows.sort { a, b in
      let ordered: Bool
      switch column {
      case .name:
        let result = a.name.localizedStandardCompare(b.name)
        if result == .orderedSame { return false }
        ordered = result == .orderedAscending
      case .type:
        if a.sourceType == b.sourceType {
          return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        ordered = a.sourceType < b.sourceType
      case .size:
        if a.sourceBytes == b.sourceBytes { return false }
        ordered = a.sourceBytes < b.sourceBytes
      }
      return ascending ? ordered : !ordered
    }
  }

  /// Reset: the settings form goes back to the saved settings.
  public func reset() {
    parameters = BatchCompressParameters(defaults())
  }

  // MARK: Selecting

  /// A click on a row: ⌘ toggles it, ⇧ selects the range from the last
  /// click, otherwise it alone is selected.
  public func select(_ id: BatchCompressRow.ID, command: Bool = false, shift: Bool = false) {
    if shift, let anchor, let from = rows.firstIndex(where: { $0.id == anchor }),
      let to = rows.firstIndex(where: { $0.id == id })
    {
      let range = from <= to ? from...to : to...from
      let ids = rows[range].map(\.id)
      selection = command ? selection.union(ids) : Set(ids)
      return
    }
    if command {
      if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    } else {
      selection = [id]
    }
    anchor = id
  }

  public func selectAll() { selection = Set(rows.map(\.id)) }

  /// ↑ / ↓: moves a single selection.
  public func moveSelection(by offset: Int) {
    guard !rows.isEmpty else { return }
    let current = rows.lastIndex { selection.contains($0.id) }
    let next = current.map { min(max($0 + offset, 0), rows.count - 1) } ?? (offset > 0 ? 0 : rows.count - 1)
    select(rows[next].id)
  }

  public var selectedRows: [BatchCompressRow] { rows.filter { selection.contains($0.id) } }

  // MARK: Running

  /// Compress N Images: one run of every row, as listed.
  public func start() {
    guard phase == .preparing, !rows.isEmpty else { return }
    notReceived = 0
    let parameters = self.parameters
    applied = parameters
    phase = .running
    isAdjusting = false
    selection = []
    for index in rows.indices { rows[index].status = .waiting }
    let ids = rows.map(\.id)
    let files = rows.map(\.source)
    run(ids: ids, files: files, parameters: parameters, skipsMarked: true) { [weak self] in
      self?.finishRun()
    }
  }

  /// Compress Remaining: one run of the rows a cancel left not started,
  /// with the form's settings. Other rows stay as they are.
  public func compressRemaining() {
    guard phase == .finished, !isBusy else { return }
    let targets = rows.filter { $0.status == .notStarted }
    guard !targets.isEmpty else { return }
    let parameters = self.parameters
    applied = parameters
    phase = .running
    for index in rows.indices where rows[index].status == .notStarted {
      rows[index].status = .waiting
    }
    run(
      ids: targets.map(\.id), files: targets.map(\.source), parameters: parameters,
      skipsMarked: true
    ) { [weak self] in
      self?.finishRun()
    }
  }

  private func finishRun() {
    for index in rows.indices where !rows[index].isFinished {
      rows[index].status = .notStarted
    }
    phase = .finished
  }

  /// Cancel: finished files stay as they are; the rest are left alone.
  public func cancel() {
    work?.cancel()
  }

  /// The window closed: anything running stops after the files in hand, and
  /// cached thumbnails are freed while rows and backup runs stay for restore.
  public func close() {
    work?.cancel()
    for image in receiving { image.cancel() }
    thumbnails.clear()
  }

  /// The engine's work, apart from the task that shows its results, so a
  /// cancel stops new files without losing the ones in hand.
  private var work: Task<Void, Never>?

  private func run(
    ids: [BatchCompressRow.ID], files: [URL], parameters: BatchCompressParameters,
    skipsMarked: Bool, recompressesSame: Bool = false,
    then finish: @escaping @MainActor () -> Void
  ) {
    progress = Progress(done: 0, total: files.count)
    let concurrency = compressor.concurrency
    markWorking(ids.prefix(concurrency))
    let compressor = self.compressor
    let settings = parameters.settings
    let replacing = receivedFiles(among: files)
    let additions = additions(among: files)
    let activity = self.activity()
    let (stream, continuation) = AsyncStream.makeStream(of: BatchEvent.self)
    let work = Task.detached {
      let run = await compressor.compress(
        files, settings: settings, skipsMarked: skipsMarked,
        recompressesSame: recompressesSame, replacing: replacing, additions: additions,
        activity: activity, source: .batchWindow
      ) { index, result in
        continuation.yield(.result(index, result))
      }
      continuation.yield(.run(run.runID))
      continuation.finish()
    }
    self.work = work
    task = Task { [weak self] in
      var started = min(concurrency, files.count)
      for await event in stream {
        guard let self else { continue }
        switch event {
        case .result(let index, let result):
          self.update(ids[index], with: result, parameters: parameters)
          self.progress.done += 1
          if started < ids.count, !work.isCancelled {
            self.markWorking([ids[started]])
            started += 1
          }
        case .run(let runID):
          self.noteRun(runID)
        default: break
        }
      }
      guard let self else { return }
      finish()
      self.task = nil
      self.work = nil
      self.onActivity()
    }
  }

  /// The files that came from other apps: their copies always take their
  /// place, whatever Save to says.
  private func receivedFiles(among files: [URL]) -> Set<URL> {
    Set(files).intersection(rows.filter(\.origin.isReceived).map(\.source))
  }

  /// How the copies of photos among `files` are added to Photos. The run
  /// holds on to the temporary files, also when the window closes.
  private func additions(among files: [URL]) -> LocalCompressAdditions? {
    let photos = Set(files).intersection(rows.filter(\.addsToPhotos).map(\.source))
    guard !photos.isEmpty else { return nil }
    let temporaryImages = self.temporaryImages
    let kept = thumbnails.kept
    return LocalCompressAdditions(
      files: photos, library: photoLibrary, folder: receivedFolder()
    ) { file in
      kept.keep(file)
      temporaryImages.discard(file)
    }
  }

  private func noteRun(_ runID: String) {
    if !runID.isEmpty, !runIDs.contains(runID) { runIDs.append(runID) }
  }

  private func markWorking<S: Sequence>(_ ids: S) where S.Element == BatchCompressRow.ID {
    for id in ids {
      if let index = rows.firstIndex(where: { $0.id == id }), !rows[index].isFinished {
        rows[index].status = .working
      }
    }
  }

  private func update(
    _ id: BatchCompressRow.ID, with result: LocalCompressResult,
    parameters: BatchCompressParameters
  ) {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
    rows[index].apply(result, parameters: parameters)
  }

  // MARK: Results

  public struct Totals: Equatable {
    public var compressed = 0
    public var skipped = 0
    public var failed = 0
    public var restored = 0
    public var notStarted = 0
    /// Of the compressed: added to Photos, or saved because that failed.
    public var addedToPhotos = 0
    public var savedInstead = 0
    public var bytesBefore: Int64 = 0
    public var bytesAfter: Int64 = 0

    public var percent: Int? {
      guard bytesBefore > 0 else { return nil }
      return Int((Double(bytesAfter - bytesBefore) / Double(bytesBefore) * 100).rounded())
    }
  }

  public var totals: Totals {
    var totals = Totals()
    for row in rows {
      switch row.status {
      case .compressed:
        totals.compressed += 1
        if row.isInPhotos { totals.addedToPhotos += 1 }
        if row.isSavedInstead { totals.savedInstead += 1 }
        totals.bytesBefore += Int64(row.sourceBytes)
        totals.bytesAfter += Int64(row.outputBytes ?? row.sourceBytes)
      case .skipped: totals.skipped += 1
      case .failed: totals.failed += 1
      case .restored: totals.restored += 1
      case .notStarted: totals.notStarted += 1
      case .waiting, .working: break
      }
    }
    return totals
  }

  /// Rows whose copy can be restored.
  public var restorableRows: [BatchCompressRow] {
    rows.filter { $0.status == .compressed && $0.backup != nil }
  }

  public var hasBackups: Bool {
    runIDs.contains { FileManager.default.fileExists(atPath: compressor.store.folder(of: $0).path) }
  }

  public var restorableReplacedRows: [BatchCompressRow] {
    restorableRows.filter(\.replacedOriginal)
  }

  public var restorableBesideRows: [BatchCompressRow] {
    restorableRows.filter(\.isBeside)
  }

  public var hasBesideRows: Bool {
    rows.contains { $0.status == .compressed && $0.isBeside }
  }

  /// Restore Originals: every copy goes back to its original. All
  /// restored, the rows say so; any refused, the result sheet lists them.
  public func restoreOriginals() async {
    await restore(restorableRows)
  }

  /// Restore Originals for rows that replaced their originals in place.
  public func restoreReplacedOriginals() async {
    await restore(restorableReplacedRows)
  }

  /// Trash Compressed Copies for rows saved beside their originals.
  public func trashCompressedCopies() async {
    await restore(restorableBesideRows)
  }

  /// Restore Original on the context menu: the rows it acts on.
  public func restoreOriginals(of ids: [BatchCompressRow.ID]) async {
    let wanted = Set(ids)
    await restore(restorableRows.filter { wanted.contains($0.id) })
  }

  public func restoreReplacedOriginals(of ids: [BatchCompressRow.ID]) async {
    let wanted = Set(ids)
    await restore(restorableReplacedRows.filter { wanted.contains($0.id) })
  }

  public func trashCompressedCopies(of ids: [BatchCompressRow.ID]) async {
    let wanted = Set(ids)
    await restore(restorableBesideRows.filter { wanted.contains($0.id) })
  }

  public func targetRows(_ ids: [BatchCompressRow.ID]) -> [BatchCompressRow] {
    let wanted = Set(ids)
    return rows.filter { wanted.contains($0.id) }
  }

  private func restore(_ targets: [BatchCompressRow]) async {
    guard !targets.isEmpty, !isBusy else { return }
    isRestoring = true
    defer { isRestoring = false }
    let compressor = self.compressor
    let refs = targets.compactMap(\.backup)
    let results = await Task.detached(priority: .userInitiated) {
      refs.map { compressor.restore($0) }
    }.value
    var restored = 0
    var refused: [RestoreReport.Refusal] = []
    for (row, result) in zip(targets, results) {
      guard let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
      switch result.outcome {
      case .restored, .alreadyRestored:
        restored += 1
        rows[index].status = .restored
        if let original = result.original { rows[index].source = original }
        rows[index].output = nil
        rows[index].outputBytes = nil
        rows[index].outputType = nil
      default:
        refused.append(
          RestoreReport.Refusal(
            name: (row.output ?? row.source).lastPathComponent, url: row.output ?? row.source,
            outcome: result.outcome))
      }
    }
    if !refused.isEmpty {
      restoreReport = RestoreReport(restored: restored, total: targets.count, refused: refused)
    }
  }

  /// The run folders of this window's backups that still exist.
  public var backupFolders: [URL] {
    runIDs.map { compressor.store.folder(of: $0) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// Delete Backups… once confirmed: the copies stay; restoring them and
  /// applying other settings to them are no longer possible. The runs stay
  /// in the history.
  public func deleteBackups() {
    for runID in runIDs { try? compressor.store.deleteOriginals(runID) }
    for index in rows.indices { rows[index].backup = nil }
    objectWillChange.send()
  }

  // MARK: Adjusting

  /// Rows an Apply would redo: those with a backup to start from, and
  /// those that were not written (skipped, failed, not started).
  private func targets(selectionOnly: Bool) -> [BatchCompressRow] {
    rows.filter { row in
      if selectionOnly && !selection.contains(row.id) { return false }
      // Added to Photos, or skipped and left there: nothing to start from.
      if row.addsToPhotos, row.isInPhotos || row.isSkipped { return false }
      switch row.status {
      case .compressed, .restored: return row.backup != nil && row.parameters != parameters
      case .skipped, .failed, .notStarted: return row.parameters != parameters
      case .waiting, .working: return false
      }
    }
  }

  public var canApplyToSelection: Bool {
    !isBusy && !selection.isEmpty && !targets(selectionOnly: true).isEmpty
  }

  public var canApplyToAll: Bool { !isBusy && !targets(selectionOnly: false).isEmpty }

  public var barState: BarState {
    if phase == .running || isRedoing { return .running }
    if phase == .preparing { return .preparing }
    if parameters != applied && !targets(selectionOnly: false).isEmpty { return .changed }
    return rows.contains { $0.status == .notStarted } ? .notStarted : .finished
  }

  /// `Compression 30 → 64 · 3 selected`, or `No changes to apply`.
  public var changeSummary: String {
    guard canApplyToAll || canApplyToSelection else { return "No changes to apply" }
    var parts = [changes]
    if !selection.isEmpty { parts.append("\(selection.count) selected") }
    return parts.joined(separator: " · ")
  }

  /// What the form changes: `Compression 30 → 64`.
  public var changes: String {
    let baseline =
      selectedRows.lazy.compactMap(\.parameters).first ?? applied ?? BatchCompressParameters(defaults())
    let parts = parameters.changes(from: baseline)
    return parts.isEmpty ? "Settings differ" : parts.joined(separator: " · ")
  }

  /// Apply to Selection / Apply to All: each row starts again from its
  /// backup (or its original, where none was written) with the form's
  /// settings, Pinax's marker ignored. A changed Save to moves the copy.
  public func apply(toSelection: Bool) {
    let targets = targets(selectionOnly: toSelection)
    guard !targets.isEmpty, !isBusy else { return }
    let parameters = self.parameters
    let settings = parameters.settings
    isRedoing = true
    progress = Progress(done: 0, total: targets.count)
    for row in targets {
      if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index].status = .working }
    }
    let withBackup = targets.filter { $0.backup != nil }
    let fresh = targets.filter { $0.backup == nil }
    let byRun = Dictionary(grouping: withBackup) { $0.backup!.runID }
    let rowByRef = Dictionary(uniqueKeysWithValues: withBackup.map { ($0.backup!, $0.id) })
    let compressor = self.compressor
    let activity = self.activity()
    let freshFiles = fresh.map(\.source)
    let freshIDs = fresh.map(\.id)
    let replacing = receivedFiles(among: freshFiles)
    let additions = additions(among: freshFiles)
    // A run can hold both kinds of image, each with its own placement.
    let runs = byRun.flatMap { runID, rows in
      Dictionary(grouping: rows, by: \.origin.isReceived).map { isReceived, rows in
        (
          runID, Set(rows.compactMap { $0.backup?.index }),
          isReceived ? settings.replacingOriginals : settings
        )
      }
    }
    .sorted { $0.0 < $1.0 }
    let (stream, continuation) = AsyncStream.makeStream(of: BatchEvent.self)
    let work = Task.detached {
      for (runID, indices, settings) in runs {
        if Task.isCancelled { break }
        do {
          _ = try await compressor.redo(
            run: runID, settings: settings, indices: indices, activity: activity
          ) { ref, result in
            continuation.yield(.redone(ref, result))
          }
        } catch {
          continuation.yield(.expired(runID))
        }
      }
      if !freshFiles.isEmpty, !Task.isCancelled {
        let run = await compressor.compress(
          freshFiles, settings: settings, skipsMarked: true, recompressesSame: true,
          replacing: replacing, additions: additions,
          activity: activity, source: .batchWindow
        ) { index, result in
          continuation.yield(.result(index, result))
        }
        continuation.yield(.run(run.runID))
      }
      continuation.finish()
    }
    self.work = work

    task = Task { [weak self] in
      for await event in stream {
        guard let self else { continue }
        switch event {
        case .redone(let ref, let result):
          guard let id = rowByRef[ref] else { continue }
          self.update(id, with: result, parameters: parameters)
          self.progress.done += 1
        case .result(let index, let result):
          self.update(freshIDs[index], with: result, parameters: parameters)
          self.progress.done += 1
        case .expired(let runID):
          for row in byRun[runID] ?? [] {
            guard let index = self.rows.firstIndex(where: { $0.id == row.id }),
              self.rows[index].status == .working
            else { continue }
            self.rows[index].status = .failed(LocalRestoreOutcome.backupExpired.message)
            self.rows[index].backup = nil
            self.progress.done += 1
          }
        case .run(let runID):
          self.noteRun(runID)
        }
      }
      guard let self else { return }
      // Rows a cancel left untouched keep what they had.
      for row in targets {
        guard let index = self.rows.firstIndex(where: { $0.id == row.id }),
          self.rows[index].status == .working
        else { continue }
        self.rows[index].status = row.status
      }
      self.applied = parameters
      self.isRedoing = false
      self.task = nil
      self.work = nil
      self.onActivity()
    }
  }

  /// Compress Again on skipped rows: each starts again from its original
  /// with the form's settings, or is compressed as it is when Pinax has no
  /// original of it.
  public func compressAgain(_ ids: [BatchCompressRow.ID]) {
    guard !isBusy else { return }
    let wanted = Set(ids)
    let targets = rows.filter { wanted.contains($0.id) && $0.status.isSkipped }
    guard !targets.isEmpty else { return }
    isRedoing = true
    let parameters = self.parameters
    for row in targets {
      if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index].status = .working }
    }
    run(
      ids: targets.map(\.id), files: targets.map(\.source), parameters: parameters,
      skipsMarked: true, recompressesSame: true
    ) { [weak self] in
      self?.applied = parameters
      self?.isRedoing = false
    }
  }

  /// Whether Compress Again is offered for these rows.
  public func canCompressAgain(_ ids: [BatchCompressRow.ID]) -> Bool {
    guard !isBusy else { return false }
    let wanted = Set(ids)
    return rows.contains { wanted.contains($0.id) && $0.status.isSkipped }
  }

  // MARK: Selected rows

  /// The rows a context menu on `id` acts on: the selection when the
  /// clicked row is part of it, otherwise that row alone.
  public func menuTargets(_ id: BatchCompressRow.ID) -> [BatchCompressRow.ID] {
    selection.contains(id) ? rows.filter { selection.contains($0.id) }.map(\.id) : [id]
  }

  /// Restore Original on the context menu is offered for these rows.
  public func canRestore(_ ids: [BatchCompressRow.ID]) -> Bool {
    guard !isBusy else { return false }
    let wanted = Set(ids)
    return restorableRows.contains { wanted.contains($0.id) }
  }

  private func urls(_ ids: [BatchCompressRow.ID]) -> [URL] {
    let wanted = Set(ids)
    return rows.filter { wanted.contains($0.id) && !$0.addsToPhotos }.map(\.current)
  }

  /// Whether any of the rows is a file of the person's own, to show, open or
  /// copy. Photos that are added to Photos never are.
  public func hasFiles(_ ids: [BatchCompressRow.ID]) -> Bool { !urls(ids).isEmpty }

  /// Show in Finder for the selection.
  public func showSelectedInFinder() { showInFinder(selectedRows.map(\.id)) }

  public func showInFinder(_ ids: [BatchCompressRow.ID]) {
    let urls = urls(ids)
    guard !urls.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting(urls)
  }

  public func openSelected() { open(selectedRows.map(\.id)) }

  public func open(_ ids: [BatchCompressRow.ID]) {
    for url in urls(ids) { NSWorkspace.shared.open(url) }
  }

  /// Copy: the files themselves, as Finder copies them.
  public func copySelected() { copy(selectedRows.map(\.id)) }

  public func copy(_ ids: [BatchCompressRow.ID]) {
    let urls = urls(ids)
    guard !urls.isEmpty else { return }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.writeObjects(urls as [NSURL])
  }

  // MARK: Showing

  /// The batch's total size before compressing.
  public var sourceBytes: Int64 { rows.reduce(0) { $0 + Int64($1.sourceBytes) } }

  /// The window's subtitle: `84 images · 96,2 MB`.
  public var subtitle: String {
    guard !rows.isEmpty else { return "No images" }
    return "\(PinaxFormat.count(rows.count, singular: "image")) · \(PinaxFormat.fileSize(sourceBytes))"
  }

  public func showBackupsInFinder() {
    let folders = backupFolders
    guard !folders.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting(folders)
  }
}

/// What the engine reports to the window while it works.
private enum BatchEvent: Sendable {
  /// A file of a compress run, by its place in the run's list.
  case result(Int, LocalCompressResult)
  /// A file an Apply redid from its backup.
  case redone(LocalBackupRef, LocalCompressResult)
  /// A run whose backups are gone.
  case expired(String)
  /// A compress run's backup folder name.
  case run(String)
}

/// Small JPEG thumbnails of photos whose temporary files were deleted, so
/// their rows keep their picture.
final class KeptThumbnails: @unchecked Sendable {
  private let lock = NSLock()
  private var images: [URL: Data] = [:]

  func keep(_ url: URL) {
    guard let image = BatchThumbnails.thumbnail(url, pixels: BatchThumbnails.Size.cell.pixels)
    else { return }
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return }
    lock.withLock { images[url] = data as Data }
  }

  func image(_ url: URL) -> CGImage? {
    guard let data = lock.withLock({ images[url] }),
      let source = CGImageSourceCreateWithData(data as CFData, nil)
    else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }
}

/// Thumbnails read from each file's own preview and kept in bounded
/// caches: small ones for the table's rows, larger ones for the grid.
@MainActor
public final class BatchThumbnails {
  /// The two sizes kept: the table row's and the grid's largest cell, at 2×.
  public enum Size: Hashable, Sendable {
    case row, cell

    var pixels: Int { self == .row ? 48 : 320 }
  }

  private struct RequestKey: Hashable {
    let url: URL
    let size: Size
  }

  private struct Waiter {
    let id: UInt64
    let continuation: CheckedContinuation<NSImage?, Never>
  }

  private final class InFlightLoad {
    var task: Task<Void, Never>?
    var waiters: [Waiter] = []
  }

  public nonisolated static let defaultDecodeConcurrency = 4

  private let rowCache: NSCache<NSURL, NSImage> = {
    let cache = NSCache<NSURL, NSImage>()
    cache.countLimit = 400
    return cache
  }()

  private let cellCache: NSCache<NSURL, NSImage> = {
    let cache = NSCache<NSURL, NSImage>()
    cache.totalCostLimit = 96 * 1024 * 1024
    return cache
  }()

  nonisolated let decodePool: ThumbnailDecodePool
  /// Thumbnails of images whose files are gone.
  nonisolated let kept = KeptThumbnails()
  private let decode: @Sendable (URL, Int) -> CGImage?
  private var inFlight: [RequestKey: InFlightLoad] = [:]
  private var nextWaiterID: UInt64 = 0

  nonisolated static let pixelSize = 48

  var inFlightRequestCount: Int { inFlight.count }

  public convenience init() {
    self.init(decodeConcurrency: Self.defaultDecodeConcurrency, beforeDecode: nil)
  }

  init(
    decodeConcurrency: Int = BatchThumbnails.defaultDecodeConcurrency,
    beforeDecode: (@Sendable () -> Void)? = nil,
    decode: (@Sendable (URL, Int) -> CGImage?)? = nil
  ) {
    self.decodePool = ThumbnailDecodePool(limit: decodeConcurrency, beforeWork: beforeDecode)
    self.decode = decode ?? { url, pixels in Self.thumbnail(url, pixels: pixels) }
  }

  private func cache(_ size: Size) -> NSCache<NSURL, NSImage> { size == .row ? rowCache : cellCache }

  public func cached(_ url: URL, size: Size = .row) -> NSImage? {
    cache(size).object(forKey: url as NSURL)
  }

  public func clear() {
    rowCache.removeAllObjects()
    cellCache.removeAllObjects()
  }

  public func load(_ url: URL, size: Size = .row) async -> NSImage? {
    if Task.isCancelled { return nil }
    if let image = cached(url, size: size) { return image }

    let key = RequestKey(url: url, size: size)
    let entry: InFlightLoad
    if let existing = inFlight[key] {
      entry = existing
    } else {
      let created = InFlightLoad()
      inFlight[key] = created
      entry = created
      created.task = Task { [weak self] in
        await self?.runLoad(url: url, size: size, key: key, entry: created)
      }
    }

    nextWaiterID &+= 1
    let waiterID = nextWaiterID
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        enqueueWaiter(key: key, entry: entry, id: waiterID, continuation: continuation)
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.cancelWaiter(key: key, entry: entry, id: waiterID)
      }
    }
  }

  private func enqueueWaiter(
    key: RequestKey,
    entry: InFlightLoad,
    id: UInt64,
    continuation: CheckedContinuation<NSImage?, Never>
  ) {
    if Task.isCancelled {
      continuation.resume(returning: nil)
      if entry.waiters.isEmpty, inFlight[key] === entry {
        inFlight[key] = nil
        entry.task?.cancel()
      }
      return
    }
    entry.waiters.append(Waiter(id: id, continuation: continuation))
  }

  private func cancelWaiter(key: RequestKey, entry: InFlightLoad, id: UInt64) {
    guard let index = entry.waiters.firstIndex(where: { $0.id == id }) else { return }
    let waiter = entry.waiters.remove(at: index)
    waiter.continuation.resume(returning: nil)
    if entry.waiters.isEmpty, inFlight[key] === entry {
      inFlight[key] = nil
      entry.task?.cancel()
    }
  }

  private func runLoad(url: URL, size: Size, key: RequestKey, entry: InFlightLoad) async {
    let pixels = size.pixels
    let decode = self.decode
    let kept = self.kept
    let cgImage = try? await decodePool.run { kept.image(url) ?? decode(url, pixels) }
    let image: NSImage?
    if let cgImage, !Task.isCancelled {
      let made = NSImage(
        cgImage: cgImage,
        size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
      cache(size).setObject(made, forKey: url as NSURL, cost: cgImage.width * cgImage.height * 4)
      image = made
    } else {
      image = nil
    }
    finish(key: key, entry: entry, image: image)
  }

  private func finish(key: RequestKey, entry: InFlightLoad, image: NSImage?) {
    if inFlight[key] === entry {
      inFlight[key] = nil
    }
    let waiters = entry.waiters
    entry.waiters.removeAll()
    for waiter in waiters {
      waiter.continuation.resume(returning: image)
    }
  }

  nonisolated static func thumbnail(_ url: URL, pixels: Int = pixelSize) -> CGImage? {
    autoreleasepool {
      guard
        let source = CGImageSourceCreateWithURL(
          url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
      else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
          kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }
  }
}
