import AppKit
import CatalogCore
import Combine
import Foundation
import ImageIO

/// The compress drop zone: images dropped on it are compressed where they
/// are, each original backed up first when it is overwritten or removed,
/// and every card can put its original back. A drop of more images than
/// the batch threshold goes to the batch window instead, and the zone keeps
/// one card for it.
///
/// A card holds the file's URL, its sizes and pixel sizes, and a small
/// thumbnail; never the file's bytes or a decoded image at full size.
@MainActor
public final class CompressZoneModel: ObservableObject {
  /// One dropped image.
  public struct Card: Identifiable, Equatable {
    public enum Phase: Equatable {
      /// Another app is still handing the image over.
      case receiving
      /// It never did.
      case notReceived
      case waiting
      case compressing
      /// Compressed, skipped or failed.
      case done(LocalCompressResult)
      /// The original is back where it was.
      case restored
      /// Restoring was refused or failed; the files are as they were.
      case notRestored(LocalRestoreOutcome)
      /// The run's backups were deleted or have expired.
      case backupExpired
      /// The copy saved beside the original went to the Trash.
      case movedToTrash

      public var isPending: Bool {
        self == .receiving || self == .waiting || self == .compressing
      }
    }

    public let id: UUID
    /// The file as it was dropped (and is again after a restore).
    public var original: URL
    public let origin: ImageOrigin
    /// Its copy goes to Photos; `original` is a temporary file until then.
    public internal(set) var addsToPhotos = false
    public var phase: Phase
    public var thumbnail: CGImage?
    public var originalBytes: Int
    /// Detected MIME type populated off-main so SwiftUI never reads bytes from disk.
    public var sourceMime: String?
    /// The last compress result, kept through a restore for the backup
    /// reference and the sizes.
    public var result: LocalCompressResult?
    /// The format last chosen on the pill, for a card whose new copy was
    /// then skipped.
    public var requestedOutput: LocalOutputFormat?
    /// Per-card compression strength override chosen via the card controls.
    public var requestedCompression: CompressionQuality?
    /// Per-card downscale factor override chosen via the card controls.
    public var requestedDownscale: Double?

    public init(
      id: UUID = UUID(), original: URL, phase: Phase = .waiting, thumbnail: CGImage? = nil,
      originalBytes: Int = 0, result: LocalCompressResult? = nil, sourceMime: String? = nil,
      origin: ImageOrigin = .file
    ) {
      self.id = id
      self.original = original
      self.origin = origin
      self.phase = phase
      self.thumbnail = thumbnail
      self.originalBytes = originalBytes
      self.result = result
      self.sourceMime = sourceMime
    }

    public var filename: String { (file.lastPathComponent) }

    /// The file the card stands for now: the copy once one is written,
    /// otherwise the original.
    public var file: URL {
      if case .done(let result) = phase, result.isCompressed, let output = result.output {
        return output
      }
      return original
    }

    /// The copy is in Photos, or nothing was added there: either way the
    /// temporary file is gone and the photo itself is still in Photos.
    public var hasNoFile: Bool {
      guard addsToPhotos, case .done(let result) = phase else { return false }
      return result.isCompressed || result.skip != nil
    }

    /// The file's path for help, or its name when it is only temporary.
    public var fileHelp: String { addsToPhotos ? filename : file.path }

    /// Where its backup is, for restoring or making the copy again.
    public var backup: LocalBackupRef? { result?.isCompressed == true ? result?.backup : nil }

    public var isCompressed: Bool {
      if case .done(let result) = phase { return result.isCompressed }
      return false
    }

    public var isFailed: Bool {
      if phase == .notReceived { return true }
      if case .done(let result) = phase, case .failed = result.outcome { return true }
      return false
    }

    public func effectiveCompression(default fallback: CompressionQuality) -> CompressionQuality {
      requestedCompression ?? fallback
    }

    public func effectiveDownscale(default fallback: Double) -> Double {
      requestedDownscale ?? fallback
    }

    public static func == (lhs: Card, rhs: Card) -> Bool {
      lhs.id == rhs.id && lhs.original == rhs.original && lhs.phase == rhs.phase
        && lhs.thumbnail === rhs.thumbnail && lhs.originalBytes == rhs.originalBytes
        && lhs.sourceMime == rhs.sourceMime && lhs.result == rhs.result
        && lhs.addsToPhotos == rhs.addsToPhotos
        && lhs.requestedOutput == rhs.requestedOutput
        && lhs.requestedCompression == rhs.requestedCompression
        && lhs.requestedDownscale == rhs.requestedDownscale
    }
  }

  /// The card a drop of more than the threshold leaves in the zone.
  public struct BatchCard: Equatable {
    public enum State: Equatable {
      case notStarted
      case running(done: Int, total: Int)
      case finished(LocalCompressTotals)
    }

    public let count: Int
    public let bytes: Int64
    public var thumbnails: [CGImage]
    public var state: State
    /// `12 JPEG, 8 PNG`.
    public var formats: String = ""
    /// The batch's first folder, for Show in Finder.
    public var folder: URL? = nil
    /// Whether any of its originals are Pinax's to restore; not so when all
    /// its photos are added to Photos.
    public var canRestore: Bool = true

    /// `12 JPEG, 8 PNG`: the files' types, most first.
    public static func formats(of files: [URL]) -> String {
      var counts: [String: Int] = [:]
      for file in files { counts[BatchCompressRow.typeName(forExtension: file.pathExtension), default: 0] += 1 }
      return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        .map { "\($0.value) \($0.key)" }
        .joined(separator: ", ")
    }

    public static func == (lhs: BatchCard, rhs: BatchCard) -> Bool {
      lhs.count == rhs.count && lhs.bytes == rhs.bytes && lhs.state == rhs.state
        && lhs.formats == rhs.formats && lhs.folder == rhs.folder
        && lhs.canRestore == rhs.canRestore
        && lhs.thumbnails.count == rhs.thumbnails.count
        && zip(lhs.thumbnails, rhs.thumbnails).allSatisfy { $0 === $1 }
    }
  }

  /// The longest side of a card's thumbnail, in pixels: enough for the
  /// hover preview beside the panel at 2x, which is up to 0.45 of the
  /// widest panel across and 300 pt tall.
  nonisolated public static let thumbnailPixels = 640

  public let preferences: LocalCompressPreferences
  public let compressor: LocalCompressor
  /// Where drops are recorded (one run per day), if anywhere.
  public var activity: LocalCompressActivity?
  /// Where photos from Photos are added when the setting says so.
  public var photoLibrary: any PhotoAdding = NoPhotoLibrary()

  @Published public private(set) var cards: [Card] = []
  @Published public private(set) var batch: BatchCard?

  @Published public private(set) var isDragActive = false
  @Published public private(set) var draggedImages = DraggedImages()
  /// The photos being dragged will be added to Photos.
  private var dragGoesToPhotos = false
  public var draggedFileURLs: [URL] { draggedImages.fileURLs }
  @Published public private(set) var isWindowVisible = false
  @Published public private(set) var isPresenting = false
  @Published public private(set) var isPinned = false
  @Published public private(set) var isShownOnDemand = false
  public private(set) var isPointerInside = false

  // MARK: Behaviour inputs (pushed by the shell)

  /// Shared with the upload zone: a drag shows the zone only while this
  /// key is held. nil = ungated.
  public var dragVisibilityModifier: DropZoneModifier?
  /// Shared with the upload zone: seconds from the last card settling to
  /// the panel hiding. 0 = never.
  public var autoHidesResultsAfter: TimeInterval = 0

  /// Opens the batch window with these images, received ones already in
  /// their folder. Until one is wired the zone
  /// still shows the batch card.
  public var openBatchWindow: (([DroppedImage]) -> Void)?
  /// Brings the batch window forward (the batch card and Show Window).
  public var showBatchWindow: (() -> Void)?
  /// The batch card's Restore Originals.
  public var restoreBatchOriginals: (() -> Void)?
  /// Called when the batch card is removed or cleared from the zone.
  public var onBatchCleared: (() -> Void)?
  /// Settings ▸ Compress, from the header menu's Compress Settings….
  public var onOpenSettings: (() -> Void)?
  /// The header's Gallery button: the main window.
  public var onOpenGallery: (() -> Void)?
  /// The header's Settings button: Settings ▸ Drop Zone, on this zone.
  public var onOpenDropZoneSettings: (() -> Void)?

  // MARK: Seams

  public var fileRevealer: ([URL]) -> Void = DropZoneModel.revealInFinder
  public var fileOpener: (URL) -> Void = { NSWorkspace.shared.open($0) }
  /// Copy puts the file itself on the pasteboard, to paste into the Finder
  /// or a chat.
  public var fileCopier: (URL) -> Void = { url in
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.writeObjects([url as NSURL])
  }
  public var thumbnailer: @Sendable (URL) -> CGImage? = { url in
    CompressZoneModel.thumbnail(of: url, maxPixels: CompressZoneModel.thumbnailPixels)
  }
  public var autoHideScheduler:
    @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void =
      DropZoneModel.sleepingScheduler
  /// How long a "Moved to Trash" card stays before it goes.
  var trashedCardDelay: TimeInterval = 2

  /// Settings ▸ Drop Zone's preview: nothing is compressed, restored,
  /// revealed or copied.
  let isPreview: Bool

  /// The runs under way and the cards each has yet to start, in order.
  private var runs: [UUID: Task<Void, Never>] = [:]
  private var queued: [UUID: [UUID]] = [:]
  /// Convert All's copies still being made.
  private var conversions: [UUID: Task<Void, Never>] = [:]
  /// The cards the progress line counts: those added since the zone was
  /// last idle.
  private var progressIDs: Set<UUID> = []
  private var cancelCountdown: (@MainActor () -> Void)?
  /// The images other apps are still handing over, by card.
  private var receiving: [UUID: PendingImage] = [:]
  /// Received cards waiting to be compressed, and the run that has the ones
  /// before them: images arrive one by one, and one run at a time takes
  /// what is there.
  private var received: [UUID] = []
  private var receivedRun: UUID?

  public init(
    preferences: LocalCompressPreferences,
    compressor: LocalCompressor = LocalCompressor(),
    activity: LocalCompressActivity? = nil
  ) {
    self.preferences = preferences
    self.compressor = compressor
    self.activity = activity
    self.isPreview = false
  }

  init(preferences: LocalCompressPreferences, preview: Bool) {
    self.preferences = preferences
    self.compressor = LocalCompressor(
      store: LocalBackupStore(
        root: FileManager.default.temporaryDirectory.appendingPathComponent(
          "PinaxCompressZonePreview", isDirectory: true)))
    self.isPreview = preview
  }

  // MARK: - Drag lifecycle

  public func dragDidChange(fileURLs: [URL], modifiers: NSEvent.ModifierFlags) {
    dragDidChange(DraggedImages(fileURLs: fileURLs), modifiers: modifiers)
  }

  public func dragDidChange(_ drag: DraggedImages, modifiers: NSEvent.ModifierFlags) {
    let filtered = drag.promisedImages > 0
      ? drag
      : DraggedImages(
        fileURLs: ImageDropReader.compressibleURLs(drag.fileURLs),
        promisedImages: drag.promisedImages,
        isFromPhotos: drag.isFromPhotos)
    let gateSatisfied = dragVisibilityModifier?.isSatisfied(by: modifiers) ?? true
    let active = !filtered.isEmpty && gateSatisfied
    let wasActive = isDragActive
    isDragActive = active
    if filtered != draggedImages {
      dragGoesToPhotos =
        filtered.isFromPhotos && preferences.photos == .addToPhotos && photoLibrary.isAllowed
      draggedImages = filtered
    }
    if active != wasActive { restartCountdown() }
    refreshVisibility()
  }

  public func dragDidEnd() {
    isDragActive = false
    draggedImages = DraggedImages()
    restartCountdown()
    refreshVisibility()
  }

  /// The switch went off: the panel goes, whatever kept it up.
  public func disable() {
    isDragActive = false
    draggedImages = DraggedImages()
    isShownOnDemand = false
    endPresentation()
  }

  public func dismiss() {
    guard !isPreview else { return }
    isDragActive = false
    draggedImages = DraggedImages()
    isShownOnDemand = false
    endPresentation()
  }

  public func togglePin() {
    guard !isPreview else { return }
    isPinned.toggle()
    restartCountdown()
  }

  public func pointerDidEnter() {
    isPointerInside = true
    restartCountdown()
  }

  public func pointerDidExit() {
    isPointerInside = false
    restartCountdown()
  }

  /// Any interaction with the panel (moving, clicking, scrolling, dragging
  /// in) starts the idle countdown over: the zone hides the configured time
  /// after the last one.
  public func pointerDidInteract() {
    restartCountdown()
  }

  /// Shows the panel as a standing drop target, without a drag.
  public func revealOnDemand() {
    isShownOnDemand = true
    // Hides after the configured delay like any shown panel.
    restartCountdown()
    refreshVisibility()
  }

  /// Shows the panel as a presentation: it hides after the configured
  /// delay like one a drag brought, unless pinned or the pointer is over
  /// it or work is under way. Menu bar ▸ Show Compress Zone.
  public func presentFromMenuBar() {
    isShownOnDemand = false
    isPresenting = true
    restartCountdown()
    refreshVisibility()
  }

  private func refreshVisibility() {
    let visible = isDragActive || isPresenting || isShownOnDemand
    if visible != isWindowVisible { isWindowVisible = visible }
  }

  private func endPresentation() {
    isPresenting = false
    isPinned = false
    isPointerInside = false
    cancelAutoHide()
    refreshVisibility()
  }

  private func restartCountdown() {
    cancelAutoHide()
    let delay = autoHidesResultsAfter
    guard delay > 0, isPresenting || isShownOnDemand, !isPinned, !isDragActive, !isProcessing
    else { return }
    cancelCountdown = autoHideScheduler(delay) { [weak self] in
      self?.cancelCountdown = nil
      self?.isShownOnDemand = false
      self?.endPresentation()
    }
  }

  private func cancelAutoHide() {
    cancelCountdown?()
    cancelCountdown = nil
  }

  // MARK: - Dropping

  /// What the drag-over and empty states say: where copies go and how
  /// long originals are kept.
  public var destinationSummary: String {
    let place: String =
      switch preferences.sameFormat {
      case .replace: "In place"
      case .beside: "Next to original"
      case .folder: preferences.sameFormatFolder.map { "To \($0.lastPathComponent)" } ?? "In place"
      }
    return summary(place)
  }

  /// What the drag-over state says: images from other apps go to their own
  /// folder, or photos back to Photos.
  public var dragDestinationSummary: String {
    if draggedImages.isFromPhotos, dragGoesToPhotos { return "To Photos library · originals not changed" }
    return draggedImages.promisedImages > 0
      ? summary("To \(preferences.receivedFolder.lastPathComponent)") : destinationSummary
  }

  private func summary(_ place: String) -> String {
    "\(place) · originals kept \(LocalCompressPreferences.retentionLabel(preferences.retentionDays))"
  }

  /// The settings an image is compressed with: one from another app always
  /// takes the place of the original saved for it, whatever the placement
  /// settings say.
  func settings(for origin: ImageOrigin) -> LocalCompressSettings {
    origin.isReceived ? preferences.settings.replacingOriginals : preferences.settings
  }

  /// Images arrive. Folders are searched for images; more than the batch
  /// threshold go to the batch window, fewer become cards and are
  /// compressed two at a time.
  public func drop(fileURLs: [URL]) {
    guard !isPreview else { return }
    isDragActive = false
    draggedImages = DraggedImages()
    let accepted = ImageDropReader.compressibleURLs(fileURLs)
    guard !accepted.isEmpty else {
      refreshVisibility()
      return
    }
    isPresenting = true
    refreshVisibility()
    let excluding = compressor.store.root
    let threshold = preferences.batchThreshold
    Task { [weak self] in
      let files = await Task.detached(priority: .userInitiated) {
        LocalCompressor.collect(accepted, excluding: excluding)
      }.value
      guard let self, !files.isEmpty else { return }
      if files.count > threshold {
        await self.handOff(files.map { DroppedImage(url: $0) })
      } else {
        self.compress(files)
      }
    }
  }

  /// Takes the image on `pasteboard` in, as a drop.
  func compress(
    from pasteboard: NSPasteboard,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory
  ) async {
    switch await PasteboardUploads.collectForCompression(
      from: pasteboard, temporaryDirectory: temporaryDirectory)
    {
    case .files(let urls): drop(fileURLs: urls)
    case .images(let images): drop(images: images)
    case nil: break
    }
  }

  /// Images another app is handing over arrive. Each gets its card now; as
  /// its file comes it is saved to the folder for such images and then
  /// compressed there, the original backed up like any other. More than the
  /// batch threshold go to the batch window once all are here.
  public func drop(images: [PendingImage]) {
    guard !isPreview else { return }
    isDragActive = false
    draggedImages = DraggedImages()
    guard !images.isEmpty else {
      refreshVisibility()
      return
    }
    isPresenting = true
    if !isProcessing { progressIDs = [] }
    let addsToPhotos = preferences.photos == .addToPhotos
    let newCards = images.map {
      var card = Card(
        original: URL(fileURLWithPath: "/\($0.name)"), phase: .receiving, origin: $0.origin)
      card.addsToPhotos = addsToPhotos && $0.origin == .photos
      return card
    }
    progressIDs.formUnion(newCards.map(\.id))
    cards.insert(contentsOf: newCards, at: 0)
    restartCountdown()
    refreshVisibility()
    let goesToBatch = images.count > preferences.batchThreshold
    let folder = preferences.receivedFolder
    let items = Array(zip(newCards.map(\.id), images))
    for (id, image) in items { receiving[id] = image }
    Task { [weak self] in
      await withTaskGroup(of: Void.self) { group in
        for (id, image) in items {
          group.addTask { [weak self] in
            await self?.receive(image, for: id, in: folder, compresses: !goesToBatch)
          }
        }
      }
      if goesToBatch { await self?.handOffReceived(newCards.map(\.id)) }
    }
  }

  private func receive(
    _ image: PendingImage, for id: UUID, in folder: URL, compresses: Bool
  ) async {
    let file: URL
    do {
      file = try await image.file()
    } catch {
      receiving[id] = nil
      setPhase(.notReceived, for: id)
      restartCountdown()
      return
    }
    receiving[id] = nil
    // Stopped meanwhile: nothing is saved.
    guard let waiting = cards.first(where: { $0.id == id }) else {
      return ReceivedImages.discard(file)
    }
    if waiting.addsToPhotos {
      return await takeInForPhotos(file, for: id, compresses: compresses)
    }
    let saved = await Task.detached(priority: .userInitiated) {
      Result { try ReceivedImages.save(file, to: folder) }
    }.value
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    var card = cards[index]
    switch saved {
    case .success(let url):
      card.original = url
      card.originalBytes = Self.fileSize(url)
      card.phase = .waiting
    case .failure(let error):
      let result = LocalCompressResult(
        source: file, outcome: .failed(error.localizedDescription),
        sourceBytes: Self.fileSize(file))
      card.original = file
      card.phase = .done(result)
      card.result = result
    }
    cards[index] = card
    loadThumbnails(for: [card])
    guard card.phase == .waiting else { return restartCountdown() }
    if compresses {
      received.append(id)
      compressReceived()
    }
  }

  /// A photo whose copy goes to Photos stays in its temporary folder. Its
  /// thumbnail is made first, since the file goes once the copy is added.
  private func takeInForPhotos(_ file: URL, for id: UUID, compresses: Bool) async {
    let thumbnailer = self.thumbnailer
    let (image, mime, bytes) = await Task.detached(priority: .userInitiated) {
      (
        thumbnailer(file), (try? MimeDetector.mimeType(ofFileAt: file)).flatMap { $0 },
        Self.fileSize(file)
      )
    }.value
    guard let index = cards.firstIndex(where: { $0.id == id }) else {
      return ReceivedImages.discard(file)
    }
    cards[index].original = file
    cards[index].originalBytes = bytes
    cards[index].thumbnail = image
    cards[index].sourceMime = mime
    cards[index].phase = .waiting
    guard compresses else { return }
    received.append(id)
    compressReceived()
  }

  /// Deletes the temporary files of cards that leave the zone.
  private func discardTemporaryFiles(of gone: [Card]) {
    for card in gone where card.addsToPhotos && card.phase != .receiving {
      ReceivedImages.discard(card.original)
    }
  }

  /// Starts on the received cards, unless a run is already busy with
  /// earlier ones: its end calls this again.
  private func compressReceived() {
    guard receivedRun == nil else { return }
    let ready = received.compactMap { id in cards.first { $0.id == id && $0.phase == .waiting } }
    received = []
    guard let first = ready.first else { return }
    receivedRun = startRun(ready, settings: settings(for: first.origin))
  }

  /// The images of one large drop, all here: they leave their cards for the
  /// batch window. The ones that failed stay.
  private func handOffReceived(_ ids: [UUID]) async {
    let waiting = Set(ids)
    let ready = cards.filter { waiting.contains($0.id) && $0.phase == .waiting }
    guard !ready.isEmpty else { return }
    let gone = Set(ready.map(\.id))
    let images = ready.map {
      DroppedImage(url: $0.original, origin: $0.origin, addsToPhotos: $0.addsToPhotos)
    }
    await handOff(images) { [weak self] in
      self?.cards.removeAll { gone.contains($0.id) }
      self?.progressIDs.subtract(gone)
      self?.restartCountdown()
    }
  }

  /// Compresses `files` as new cards, newest first.
  func compress(_ files: [URL]) {
    let newCards = files.map { Card(original: $0, originalBytes: Self.fileSize($0)) }
    if !isProcessing { progressIDs = [] }
    progressIDs.formUnion(newCards.map(\.id))
    cards.insert(contentsOf: newCards, at: 0)
    loadThumbnails(for: newCards)
    startRun(newCards, settings: preferences.settings)
  }

  /// One run of the engine over cards already in the list.
  @discardableResult
  private func startRun(_ targets: [Card], settings: LocalCompressSettings) -> UUID {
    let ids = targets.map(\.id)
    let files = targets.map(\.original)
    let runID = UUID()
    let starting = min(compressor.concurrency, ids.count)
    for id in ids.prefix(starting) { setPhase(.compressing, for: id) }
    queued[runID] = Array(ids.dropFirst(starting))
    restartCountdown()
    let compressor = self.compressor
    let activity = self.activity
    let photos = targets.filter(\.addsToPhotos).map(\.original)
    let additions =
      photos.isEmpty
      ? nil
      : LocalCompressAdditions(
        files: Set(photos), library: photoLibrary, folder: preferences.receivedFolder)
    runs[runID] = Task { [weak self] in
      _ = await compressor.compress(
        files, settings: settings, additions: additions, activity: activity, source: .dropZone
      ) { index, result in
        Task { @MainActor in self?.finish(ids[index], result, run: runID) }
      }
      await MainActor.run { [weak self] in self?.endRun(runID) }
    }
    return runID
  }

  private func finish(_ id: UUID, _ result: LocalCompressResult, run: UUID) {
    if var queue = queued[run], !queue.isEmpty, !(runs[run]?.isCancelled ?? false) {
      let next = queue.removeFirst()
      queued[run] = queue
      setPhase(.compressing, for: next)
    }
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    cards[index].phase = .done(result)
    cards[index].result = result
    if result.photos == .savedToFolder {
      // An ordinary received image from here on, with a file to restore.
      cards[index].original = result.source
      cards[index].addsToPhotos = false
    }
    restartCountdown()
  }

  private func endRun(_ run: UUID) {
    runs[run] = nil
    // A stopped run's cards that never started go.
    if let left = queued.removeValue(forKey: run), !left.isEmpty {
      let gone = Set(left)
      let unstarted = cards.filter { gone.contains($0.id) && $0.phase.isPending }
      discardTemporaryFiles(of: unstarted)
      cards.removeAll { card in unstarted.contains { $0.id == card.id } }
      progressIDs.subtract(gone)
    }
    if receivedRun == run {
      receivedRun = nil
      compressReceived()
    }
    restartCountdown()
  }

  /// Stop All: images not yet started, or not yet here, are dropped; the
  /// ones under way finish.
  public func stopAll() {
    let pending = Set(receiving.keys)
      .union(cards.filter { $0.origin.isReceived && $0.phase == .waiting }.map(\.id))
      // Here, but not yet listed as waiting: nothing of it is saved.
      .union(cards.filter { $0.addsToPhotos && $0.phase == .receiving }.map(\.id))
      .subtracting(queued.values.joined())
    discardTemporaryFiles(of: cards.filter { pending.contains($0.id) })
    cards.removeAll { pending.contains($0.id) }
    progressIDs.subtract(pending)
    received = []
    for image in receiving.values { image.cancel() }
    receiving = [:]
    for task in runs.values { task.cancel() }
    for task in conversions.values { task.cancel() }
  }

  private func handOff(
    _ images: [DroppedImage], then finish: @MainActor () -> Void = {}
  ) async {
    let files = images.map(\.url)
    let thumbnailer = self.thumbnailer
    let (bytes, thumbnails) = await Task.detached(priority: .userInitiated) {
      let bytes = files.reduce(Int64(0)) { $0 + Int64(Self.fileSize($1)) }
      let thumbnails = files.prefix(3).compactMap { thumbnailer($0) }
      return (bytes, thumbnails)
    }.value
    batch = BatchCard(
      count: files.count, bytes: bytes, thumbnails: thumbnails, state: .notStarted,
      formats: BatchCard.formats(of: files),
      folder: images.first { !$0.addsToPhotos }?.url.deletingLastPathComponent(),
      canRestore: images.contains { !$0.addsToPhotos })
    finish()
    openBatchWindow?(images)
  }

  /// The batch window's progress, for its card here.
  public func updateBatch(_ state: BatchCard.State) {
    batch?.state = state
  }

  /// Photos the batch could not add to Photos are in `folder`, and can be
  /// restored there.
  func noteBatchSaved(to folder: URL) {
    guard batch?.canRestore == false else { return }
    batch?.canRestore = true
    batch?.folder = folder
  }

  /// The batch card and its Show Window.
  public func showBatch() {
    guard !isPreview else { return }
    showBatchWindow?()
  }

  /// The batch card's Restore Originals: every copy the batch window made
  /// goes back to its original.
  public func restoreBatch() {
    guard !isPreview, case .finished = batch?.state else { return }
    restoreBatchOriginals?()
  }

  /// The batch card's Show in Finder: the batch's first folder.
  public func revealBatchFolder() {
    guard !isPreview, let folder = batch?.folder else { return }
    NSWorkspace.shared.open(folder)
  }

  /// The batch card's Remove: the card leaves the zone; the files, their
  /// backups and the batch window stay as they are.
  public func removeBatch() {
    guard !isPreview else { return }
    if case .running = batch?.state { return }
    let hadBatch = batch != nil
    batch = nil
    refreshVisibility()
    if hadBatch { onBatchCleared?() }
  }

  /// A finished card's ×: the card leaves the zone. Its file, its backup
  /// and its history entry stay as they are; the totals are counted again.
  /// A card still waiting or compressing stays (Stop All is for those).
  public func remove(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }), !card.phase.isPending
    else { return }
    discardTemporaryFiles(of: [card])
    cards.removeAll { $0.id == id }
    progressIDs.remove(id)
  }

  /// Clear All: the cards go (their backups stay, for the backups list);
  /// the batch window is left as it is.
  public func clearAll() {
    guard !isProcessing else { return }
    let hadBatch = batch != nil
    discardTemporaryFiles(of: cards)
    cards = []
    batch = nil
    progressIDs = []
    if hadBatch { onBatchCleared?() }
  }

  // MARK: - Progress and totals

  public var isProcessing: Bool { cards.contains { $0.phase.isPending } }

  /// `Done 3/9`, and how many of those failed.
  public var progress: (done: Int, total: Int, failed: Int) {
    let counted = cards.filter { progressIDs.contains($0.id) }
    let done = counted.filter { !$0.phase.isPending }
    return (done.count, counted.count, done.filter(\.isFailed).count)
  }

  /// Totals over the zone's own cards; the batch card is not counted.
  public var totals: LocalCompressTotals {
    var totals = LocalCompressTotals()
    for card in cards {
      if case .done(let result) = card.phase {
        totals.add(result)
      } else {
        totals.files += 1
        if card.phase == .notReceived { totals.failed += 1 }
      }
    }
    return totals
  }

  // MARK: - Card actions

  /// Builds effective compression settings for a card by starting from its
  /// origin defaults and layering any per-card overrides.
  private func cardSettings(for card: Card) -> LocalCompressSettings {
    var settings = self.settings(for: card.origin)
    if let output = card.requestedOutput {
      settings.output = output
    }
    if let compression = card.requestedCompression {
      settings.options.quality = compression
    }
    if let downscale = card.requestedDownscale {
      settings.downscale = downscale < 1 ? downscale : nil
    }
    return settings
  }

  private func isRecompressible(_ card: Card) -> Bool {
    guard !card.hasNoFile, !card.phase.isPending, !card.isFailed else { return false }
    switch card.phase {
    case .done(let result):
      return card.result?.backup != nil || result.skip != nil
    case .restored:
      return card.result?.backup != nil
    case .receiving, .notReceived, .waiting, .compressing,
      .notRestored, .backupExpired, .movedToTrash:
      return false
    }
  }

  private func recompressCard(_ id: UUID, apply: (inout Card) -> Void) {
    guard !isPreview, let index = cards.firstIndex(where: { $0.id == id }),
      isRecompressible(cards[index])
    else { return }
    apply(&cards[index])
    let settings = cardSettings(for: cards[index])
    if let ref = cards[index].result?.backup {
      redo(id, ref: ref, settings: settings)
    } else if case .done(let result) = cards[index].phase,
      result.outcome == .skipped(.alreadyCompressed)
    {
      recompressMarked(id, file: result.source, settings: settings)
    } else if case .done(let result) = cards[index].phase, result.skip != nil {
      recompressSkipped(id, file: result.source, settings: settings)
    }
  }

  /// The format pill: the same image again in `output`, from its backup or
  /// the original.
  public func setOutput(_ id: UUID, _ output: LocalOutputFormat) {
    guard !isPreview, let index = cards.firstIndex(where: { $0.id == id }),
      case .done = cards[index].phase, let ref = cards[index].result?.backup,
      CompressFormatChoice(cards[index])?.current != output
    else { return }
    cards[index].requestedOutput = output
    redo(id, ref: ref, settings: cardSettings(for: cards[index]))
  }

  /// The cards the header menu converts together: those with a format pill.
  var convertibleCards: [(card: Card, choice: CompressFormatChoice)] {
    cards.compactMap { card in
      guard card.result?.backup != nil, let choice = CompressFormatChoice(card) else { return nil }
      return (card, choice)
    }
  }

  /// The output every convertible card already has, for the menu's
  /// checkmark; nil when they differ or there is none.
  var sharedOutput: LocalOutputFormat? {
    let choices = convertibleCards.map(\.choice)
    guard !choices.isEmpty else { return nil }
    // Keep format first: a PNG kept as it is is also "PNG".
    return [LocalOutputFormat.keepFormat, .jpeg, .png, .webp].first { output in
      choices.allSatisfy { $0.output(matching: output) == $0.current }
    }
  }

  /// The header menu's Convert All to: each card's format pill, set at once.
  /// No setting changes. The copies are made one at a time, since two of one
  /// run would write over each other's record.
  public func convertAll(to output: LocalOutputFormat) {
    guard !isPreview else { return }
    var waiting: [(id: UUID, ref: LocalBackupRef, settings: LocalCompressSettings, before: Card)] = []
    for (card, choice) in convertibleCards {
      guard let wanted = choice.output(matching: output), wanted != choice.current,
        let ref = card.result?.backup, let index = cards.firstIndex(where: { $0.id == card.id })
      else { continue }
      cards[index].requestedOutput = wanted
      waiting.append((card.id, ref, cardSettings(for: cards[index]), card))
    }
    guard !waiting.isEmpty else { return }
    if !isProcessing { progressIDs = [] }
    for item in waiting {
      setPhase(.compressing, for: item.id)
      progressIDs.insert(item.id)
    }
    restartCountdown()
    let compressor = self.compressor
    let id = UUID()
    conversions[id] = Task { [weak self, waiting] in
      for item in waiting {
        guard let self, self.cards.contains(where: { $0.id == item.id }) else { continue }
        // Stop All: a card not yet started stays as it was.
        if Task.isCancelled {
          self.putBack(item.before)
          continue
        }
        let result = await compressor.redo(item.ref, settings: item.settings)
        self.applyRedo(result, to: item.id)
      }
      self?.conversions[id] = nil
    }
  }

  private func putBack(_ card: Card) {
    guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
    cards[index] = card
    progressIDs.remove(card.id)
    restartCountdown()
  }

  private func applyRedo(_ result: LocalCompressResult, to id: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    cards[index].phase = .done(result)
    if result.backup != nil { cards[index].result = result }
    restartCountdown()
  }

  /// Recompresses a card with a per-card compression strength override.
  public func setCompression(_ id: UUID, _ quality: CompressionQuality) {
    recompressCard(id) { $0.requestedCompression = quality }
  }

  /// Recompresses a card with a per-card downscale factor override.
  public func setDownscale(_ id: UUID, _ downscale: Double) {
    guard downscale > 0 else { return }
    let normalized = downscale >= 1.0 ? 1.0 : downscale
    recompressCard(id) { $0.requestedDownscale = normalized }
  }

  /// Compress Again, with the settings as they are now: on a restored
  /// card from its backup; on an Already compressed card from the
  /// original Pinax kept, or the file itself when there is none.
  public func compressAgain(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }) else { return }
    let settings = cardSettings(for: card)
    if card.phase == .restored, let ref = card.result?.backup {
      redo(id, ref: ref, settings: settings)
    } else if case .done(let result) = card.phase,
      result.outcome == .skipped(.alreadyCompressed)
    {
      recompressMarked(id, file: result.source, settings: settings)
    }
  }

  private func recompressMarked(_ id: UUID, file: URL, settings: LocalCompressSettings) {
    recompress(id, file: file, settings: settings, skipsMarked: true)
  }

  private func recompressSkipped(_ id: UUID, file: URL, settings: LocalCompressSettings) {
    recompress(id, file: file, settings: settings, skipsMarked: false)
  }

  private func recompress(
    _ id: UUID, file: URL, settings: LocalCompressSettings, skipsMarked: Bool
  ) {
    if !isProcessing { progressIDs = [] }
    setPhase(.compressing, for: id)
    progressIDs.insert(id)
    let compressor = self.compressor
    let activity = self.activity
    Task { [weak self] in
      let run = await compressor.compress(
        [file], settings: settings, skipsMarked: skipsMarked, recompressesSame: true,
        activity: activity, source: .dropZone)
      await MainActor.run { [weak self] in
        guard let self, let index = self.cards.firstIndex(where: { $0.id == id }),
          let result = run.results.first
        else { return }
        self.cards[index].phase = .done(result)
        if result.backup != nil { self.cards[index].result = result }
        self.restartCountdown()
      }
    }
  }

  private func redo(_ id: UUID, ref: LocalBackupRef, settings: LocalCompressSettings) {
    if !isProcessing { progressIDs = [] }
    setPhase(.compressing, for: id)
    progressIDs.insert(id)
    let compressor = self.compressor
    Task { [weak self] in
      let result = await compressor.redo(ref, settings: settings)
      await MainActor.run { [weak self] in self?.applyRedo(result, to: id) }
    }
  }

  /// Restore Original: the original back, byte for byte; a copy saved
  /// beside it goes to the Trash.
  public func restore(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }), let ref = card.backup,
      let result = card.result
    else { return }
    let compressor = self.compressor
    Task { [weak self] in
      let restored = await Task.detached(priority: .userInitiated) { compressor.restore(ref) }.value
      self?.applyRestore(restored.outcome, to: id, result: result)
    }
  }

  private func applyRestore(_ outcome: LocalRestoreOutcome, to id: UUID, result: LocalCompressResult) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    switch outcome {
    case .restored, .alreadyRestored:
      cards[index].original = result.source
      if result.replacedOriginal {
        cards[index].phase = .restored
      } else {
        cards[index].phase = .movedToTrash
        _ = autoHideScheduler(trashedCardDelay) { [weak self] in
          self?.cards.removeAll { $0.id == id && $0.phase == .movedToTrash }
        }
      }
    case .backupExpired:
      cards[index].phase = .backupExpired
    default:
      cards[index].phase = .notRestored(outcome)
    }
  }

  /// Show in Finder: the copy, or the original when there is none.
  public func reveal(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }), !card.hasNoFile
    else { return }
    fileRevealer([card.file])
  }

  /// Show Original on a refused restore: the backup, so the person can
  /// decide; the original itself when nothing was backed up.
  public func revealOriginal(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }) else { return }
    var target = card.original
    if let ref = card.result?.backup,
      let entry = try? compressor.store.manifest(of: ref.runID).entries.first(where: {
        $0.index == ref.index
      }), let path = entry.backupPath, FileManager.default.fileExists(atPath: path)
    {
      target = URL(fileURLWithPath: path)
    }
    fileRevealer([target])
  }

  public func copy(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }), !card.hasNoFile
    else { return }
    fileCopier(card.file)
  }

  public func open(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }), !card.hasNoFile
    else { return }
    fileOpener(card.file)
  }

  public func openPhotos() {
    guard !isPreview,
      let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos")
    else { return }
    fileOpener(app)
  }

  // MARK: - Helpers

  private func applyCardMetadata(image: CGImage?, sourceMime: String?, for id: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    if let image { cards[index].thumbnail = image }
    if let sourceMime { cards[index].sourceMime = sourceMime }
  }

  private func setPhase(_ phase: Card.Phase, for id: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    cards[index].phase = phase
  }

  private func loadThumbnails(for targets: [Card]) {
    let thumbnailer = self.thumbnailer
    let items = targets.map { (id: $0.id, url: $0.original) }
    Task { [weak self] in
      await boundedForEach(items, maxConcurrent: 2) { item in
        // The card shows a blank tile until this lands: read it at once.
        let (image, mime) = await Task.detached(priority: .userInitiated) {
          (thumbnailer(item.url), (try? MimeDetector.mimeType(ofFileAt: item.url)).flatMap { $0 })
        }.value
        guard image != nil || mime != nil else { return }
        await MainActor.run {
          self?.applyCardMetadata(image: image, sourceMime: mime, for: item.id)
        }
      }
    }
  }

  /// The format a card's copy is in, as the pill's choices name it.
  nonisolated static func output(of card: Card) -> LocalOutputFormat? {
    guard case .done(let result) = card.phase, result.isCompressed else { return nil }
    return result.changedFormat ? Self.format(ofMime: result.outputFormat) : .keepFormat
  }

  nonisolated static func format(ofMime mime: String?) -> LocalOutputFormat? {
    switch mime {
    case "image/jpeg": .jpeg
    case "image/png": .png
    case "image/webp": .webp
    default: nil
    }
  }

  nonisolated static func fileSize(_ url: URL) -> Int {
    (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
  }

  /// A small thumbnail read straight from the file, never the whole image.
  nonisolated public static func thumbnail(of url: URL, maxPixels: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixels,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceShouldCache: false,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  // MARK: - Preview

  /// Settings ▸ Drop Zone's preview: these cards and this drag, nothing
  /// more.
  func seedPreview(cards: [Card], batch: BatchCard? = nil, draggedFileURLs: [URL]) {
    self.cards = cards
    self.batch = batch
    self.draggedImages = DraggedImages(fileURLs: draggedFileURLs)
    self.progressIDs = Set(cards.map(\.id))
  }
}
