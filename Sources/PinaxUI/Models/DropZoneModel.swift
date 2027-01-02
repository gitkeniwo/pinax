import AppKit
import CatalogCore
import Combine
import CoreGraphics
import Foundation

/// Runs `operation` on every item with at most `maxConcurrent` in flight,
/// submitting the next as each finishes — the same shape the CLI's upload
/// command uses. A 200-file drop therefore never opens 200 tasks at once.
public func boundedForEach<Item: Sendable>(
  _ items: [Item],
  maxConcurrent: Int = 4,
  operation: @escaping @Sendable (Item) async -> Void
) async {
  guard !items.isEmpty else { return }
  var iterator = items.makeIterator()
  await withTaskGroup(of: Void.self) { group in
    func submitNext() {
      guard let item = iterator.next() else { return }
      group.addTask { await operation(item) }
    }
    for _ in 0..<maxConcurrent { submitNext() }
    while await group.next() != nil {
      submitNext()
    }
  }
}

@MainActor
public final class DropZoneModel: ObservableObject {
  /// A reviewed card's copy being made again.
  struct Reconversion {
    /// Tells a later choice's result from an earlier one's.
    let token = UUID()
    let converts: Bool
    /// Upload waits for it: the user changed its settings.
    var holdsUpload = false
    /// The formats it converts; nil keeps the prepared file's.
    var formats: Set<ConvertibleFormat>?
    /// The card's switch was off when Upload sent it on.
    var keepsOriginal = false
  }

  public struct UploadCard: Identifiable {
    public enum Phase: Equatable {
      /// Another app is still handing the image over.
      case receiving
      case waiting
      /// The upload is being prepared: the file is read, looked up and, when
      /// its project asks, recompressed.
      case compressing
      case uploading
      /// Prepared and held for the user's say: sent with Upload, as the
      /// copy unless `useOriginal`.
      case review(useOriginal: Bool)
      case done(UploadOutcome)
      case failed(String)

      /// Under way: the progress counts it and the countdown waits. A card
      /// in review is not; it waits for the user instead.
      public var isPending: Bool {
        switch self {
        case .receiving, .waiting, .compressing, .uploading: return true
        case .review, .done, .failed: return false
        }
      }

      public var isReview: Bool {
        if case .review = self { return true }
        return false
      }
    }

    public let id: UUID
    /// Set again when an image from another app arrives.
    public fileprivate(set) var fileURL: URL
    public fileprivate(set) var filename: String
    public let origin: ImageOrigin
    /// The image another app is handing over, until it is here.
    fileprivate(set) var pending: PendingImage?
    public var phase: Phase
    public var thumbnail: CGImage?
    /// The project this card uploads into — snapshotted at drop time so a
    /// later picker change never rewrites an in-flight upload's destination.
    public var projectSlug: String?
    /// Set when an inline project change was refused; cleared on the next try.
    public var moveError: String?
    /// When this run's upload landed as new bytes (not deduplicated): the
    /// card's brief glow and its "Just now" count from here. nil for every other card.
    public var landedAt: Date?
    /// Set once a recompressed copy exists, and kept with what was stored.
    public var compression: CardCompression?
    /// A reviewed card's prepared file, held until Upload sends it.
    public var prepared: PreparedDrop?
    /// Set while a reviewed card's copy is made again for another choice of
    /// format; `prepared` is the old one until then.
    var reconversion: Reconversion?
    /// What the user changed for this card during its review.
    var overrides = ReviewOverrides()
    /// Its settings changed and the copy is being made again.
    var isRecompressing: Bool { reconversion?.holdsUpload == true }
    /// The settings as chosen, made or being made; nil before it is prepared.
    var reviewSettings: ReviewSettings? {
      prepared.map { overrides.applied(to: $0.settings) }
    }
    /// The catalog row behind a card that Show Drop Zone brought up from the
    /// catalog; nil for a card dropped in this run.
    public let catalogItem: CatalogAssetItem?
    /// The backend this card landed on, used to look up public link health.
    public var backendSlug: String?

    init(image: PendingImage, projectSlug: String?) {
      self.init(
        fileURL: URL(fileURLWithPath: "/\(image.name)"), projectSlug: projectSlug,
        origin: image.origin)
      self.pending = image
      self.phase = .receiving
    }

    init(fileURL: URL, projectSlug: String?, origin: ImageOrigin = .file) {
      self.id = UUID()
      self.origin = origin
      self.fileURL = fileURL
      self.filename = fileURL.lastPathComponent
      self.phase = .waiting
      self.projectSlug = projectSlug
      self.catalogItem = nil
      self.backendSlug = nil
    }

    /// A card made up whole, phase and all: the settings preview's samples.
    init(
      filename: String, fileURL: URL, phase: Phase, thumbnail: CGImage?,
      landedAt: Date? = nil, projectSlug: String?, compression: CardCompression? = nil,
      prepared: PreparedDrop? = nil, backendSlug: String? = nil
    ) {
      self.id = UUID()
      self.origin = .file
      self.fileURL = fileURL
      self.filename = filename
      self.phase = phase
      self.thumbnail = thumbnail
      self.landedAt = landedAt
      self.projectSlug = projectSlug
      self.compression = compression
      self.prepared = prepared
      self.catalogItem = nil
      self.backendSlug = backendSlug
    }

    /// A reviewed card's switch can be turned: it has a copy to choose.
    public var canCompress: Bool { prepared?.compression != nil }

    /// The other app never handed the image over, so there is nothing to
    /// try again with.
    public var isNotReceived: Bool {
      if case .failed = phase { return pending != nil }
      return false
    }

    init(catalogItem item: CatalogAssetItem, projectSlug: String?) {
      let asset = item.asset
      let filename = asset.originalFilename ?? (asset.key as NSString).lastPathComponent
      self.id = UUID()
      self.origin = .file
      self.fileURL = URL(string: item.url) ?? URL(fileURLWithPath: filename)
      self.filename = filename
      self.phase = .done(
        UploadOutcome(
          sha256: asset.sha256, key: asset.key, url: item.url, mime: asset.mime,
          originalFilename: filename, byteSize: asset.byteSize, width: asset.width,
          height: asset.height, uploadedAt: asset.uploadedAt, deduplicated: false,
          dryRun: false))
      self.projectSlug = projectSlug
      self.catalogItem = item
      self.backendSlug = item.backend.slug
    }
  }

  public let service: any DropZoneService
  public let thumbnails: ThumbnailCache
  public let quickLook: QuickLookController
  public let linkHealth: PublicLinkHealthStore?
  /// Opens Settings ▸ Backends on the given backend slug.
  public var onOpenBackendSettings: ((String) -> Void)?
  /// Set Up Backend…: the main window's first-run flow.
  public var onSetUpBackend: (() -> Void)?
  /// The header's Gallery button: the main window.
  public var onOpenGallery: (() -> Void)?
  /// The header's Settings button: Settings ▸ Drop Zone.
  public var onOpenDropZoneSettings: (() -> Void)?
  /// Without a backend the panel takes no drop and says so; the shell pushes
  /// it in.
  @Published public var hasBackend = true
  /// Shown beside the project when there is more than one library.
  @Published public var libraryName: String?
  @Published public private(set) var cards: [UploadCard] = [] {
    didSet {
      refreshUploadProgress()
      menuBarStateChanged.send()
    }
  }
  /// The main window's status bar line while uploads run, nil when
  /// none is pending. The shell forwards every change to the gallery.
  public private(set) var uploadProgress: String? {
    didSet {
      if uploadProgress != oldValue { onUploadProgressChange?(uploadProgress) }
    }
  }
  public var onUploadProgressChange: ((String?) -> Void)?
  /// How far the pending batch is, as numbers (the menu bar panel's
  /// "Uploading 2 of 5"); nil when nothing is pending. Set with
  /// `uploadProgress`, which `cards` already republishes.
  public private(set) var uploadCounts: UploadCounts?
  /// The same progress, pushed to the menu bar icon's ring.
  public var onUploadCountsChange: ((UploadCounts?) -> Void)?
  /// A card failed.
  public var onUploadFailed: (() -> Void)?
  /// The drop zone window has just gone from hidden to shown: its failures
  /// are seen. Not called again while it stays visible.
  public var onWindowDidShow: (() -> Void)?
  /// Cards enqueued since nothing was last pending: the "of N" in the line.
  private var uploadBatchSize = 0
  /// A card of that same batch settled to done: only then does the batch's
  /// end copy URLs, so a batch of failures never re-copies older cards.
  private var batchHasSuccess = false
  @Published public private(set) var isDragActive = false
  /// The live drag's images, as `DragMonitor` already read them: the
  /// drag-over state's count and photo stack. Never a second read
  /// of the drag pasteboard.
  @Published public private(set) var draggedImages = DraggedImages()
  public var draggedFileURLs: [URL] { draggedImages.fileURLs }
  /// ⇧ is down in the live drag: dropping now holds the images for review.
  @Published public private(set) var dragHoldsShift = false
  /// The cards held for review, dropped or still preparing, until Upload or
  /// Cancel. Several ⇧ drops make one batch.
  @Published public private(set) var reviewBatch: Set<UUID> = []
  private var uploadsUnderWay = 0
  /// Cards Upload already sent on while they were still preparing: each
  /// goes the moment it is ready.
  private var sendsWhenPrepared: Set<UUID> = []
  private var reviewUploadBatch: ActiveReviewUploadBatch?
  /// The zone and the results list are one surface: the window shows
  /// while a qualifying drag is live, and from a drop (or Show Drop Zone)
  /// until the countdown, × or `disable()` ends the presentation.
  @Published public private(set) var isWindowVisible = false {
    didSet {
      if oldValue != isWindowVisible { menuBarStateChanged.send() }
    }
  }
  private let menuBarStateChanged = ChangeEvent()

  func observeMenuBarState(_ handler: @escaping @MainActor () -> Void) -> AnyCancellable {
    menuBarStateChanged.observe(handler)
  }
  /// The cards are on screen because of a drop or the menu bar's Show Drop
  /// Zone — the cause the countdown ends. The cards themselves
  /// outlive it: this run's uploads come back on the next Show Drop Zone.
  @Published public private(set) var isPresenting = false
  /// While pinned the countdown never runs. This run only; never
  /// stored.
  @Published public private(set) var isPinned = false
  /// The pointer is over the panel (its tracking area reports this): the
  /// countdown is paused, and restarts from the top when the pointer leaves.
  public private(set) var isPointerInside = false
  /// Set by Window → Show Drop Zone (⌘⇧D): the panel stays up as a standing
  /// drop target until dismissed. Without this the panel would only ever be
  /// visible during a drag, and the command could not show anything.
  @Published public private(set) var isShownOnDemand = false
  @Published public private(set) var projects: [Project] = []
  /// The panel's project picker: the app's current project. The model stores
  /// nothing; the shell mirrors this both ways with
  /// `PreferencesStore.currentProjectSlug`. nil = no project.
  @Published public var selectedProjectSlug: String? {
    didSet {
      guard oldValue != selectedProjectSlug else { return }
      // A preview's picker is for show: only its seed moves it.
      if isPreview {
        if !isSeedingPreview {
          isSeedingPreview = true
          selectedProjectSlug = oldValue
          isSeedingPreview = false
        }
        return
      }
      onSelectedProjectChange?(selectedProjectSlug)
    }
  }
  public var onSelectedProjectChange: ((String?) -> Void)?
  /// Fires as the panel goes from hidden to shown, before anything is
  /// dropped on it: the app starts the appearance at Upload into's target.
  public var onWindowWillShow: (() -> Void)?
  /// Fires when a batch's last pending card settles. The app shell refreshes
  /// the gallery here so uploads appear without a manual reload.
  public var onUploadsSettled: (() -> Void)?

  // MARK: - Behaviour inputs (pushed by the shell from PreferencesStore)

  /// When non-nil, a qualifying drag surfaces the zone only while this
  /// modifier is held (Clop's `onlyShowDropZoneOnOption`). nil = ungated.
  public var dragVisibilityModifier: DropZoneModifier?
  /// "Auto hide after": seconds from the last upload ending (done
  /// or failed) until the presentation ends. 0 = never. The countdown ends
  /// the presentation only: an on-demand revealed zone (⌘⇧D) stays, and the
  /// cards stay for the next Show Drop Zone.
  public var autoHidesResultsAfter: TimeInterval = 0
  /// When a batch settles, every successful card's URL goes to the
  /// clipboard, newline-joined — the batch shown on the panel is the batch
  /// copied.
  public var copiesURLsAutomatically = true
  /// Settings ▸ Drop Zone ▸ Review before uploading: every drop is held
  /// for review, as if ⇧ were down.
  public var alwaysReviews = false
  /// Settings ▸ Drop Zone ▸ Default compression preference: a card that
  /// enters review starts on its smaller copy (Compress all) or on its
  /// original (Keep originals), whatever its project would send.
  public var reviewCompresses = true
  /// The copier seam: production gets the real clipboard; tests get a spy so
  /// no test ever writes the user's pasteboard.
  public var urlCopier: ((String) -> Void)?
  /// Settings ▸ General's default copy format, for Copy All Links; nil
  /// copies bare URLs.
  public var copyFormat: CopyFormat?
  /// Show in Library: the shell brings the main window forward and selects
  /// the asset there.
  public var onShowInLibrary: ((LibraryTarget) -> Void)?
  /// Show Original in Finder's seam: production reveals in Finder; tests
  /// hand in a spy.
  public var fileRevealer: ([URL]) -> Void = DropZoneModel.revealInFinder

  /// The countdown's clock seam: schedules `action` after the delay and
  /// returns its cancel. Production sleeps a task; tests hand in a fake
  /// clock so no test waits out a real countdown.
  public var autoHideScheduler:
    @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void =
      DropZoneModel.sleepingScheduler

  private var cancelCountdown: (@MainActor () -> Void)?
  private var linkHealthWiring: AnyCancellable?

  /// A settings preview's model (`preview(...)`): everything that would
  /// upload, copy, move, open Quick Look or change the panel does nothing.
  /// The preview's own service and copier are the first line; this is the
  /// second.
  let isPreview: Bool
  /// Set while `seedPreview` writes the picker, the one write a preview
  /// takes.
  var isSeedingPreview = false

  public convenience init(
    service: any DropZoneService,
    thumbnails: ThumbnailCache,
    quickLook: QuickLookController? = nil,
    linkHealth: PublicLinkHealthStore? = nil
  ) {
    self.init(
      service: service, thumbnails: thumbnails, quickLook: quickLook,
      linkHealth: linkHealth, isPreview: false)
  }

  init(
    service: any DropZoneService,
    thumbnails: ThumbnailCache,
    quickLook: QuickLookController?,
    linkHealth: PublicLinkHealthStore? = nil,
    isPreview: Bool
  ) {
    self.isPreview = isPreview
    self.service = service
    self.thumbnails = thumbnails
    self.quickLook = quickLook ?? QuickLookController(thumbnails: thumbnails)
    self.linkHealth = linkHealth
    self.linkHealthWiring = linkHealth?.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
  }

  public func loadProjects() {
    let loaded = (try? service.projects()) ?? []
    applyLoadedProjects(loaded)
  }

  public func loadProjectsAsync() async {
    let service = self.service
    let loaded = (try? await Task.detached(priority: .userInitiated) {
      try service.projects()
    }.value) ?? []
    applyLoadedProjects(loaded)
  }

  private func applyLoadedProjects(_ loaded: [Project]) {
    projects = loaded
    // A project that is gone reads as no project (All Projects).
    if let slug = selectedProjectSlug, !projects.contains(where: { $0.slug == slug }) {
      selectedProjectSlug = nil
    }
  }

  // MARK: - Drag lifecycle

  public func dragDidChange(fileURLs: [URL], modifiers: NSEvent.ModifierFlags) {
    dragDidChange(DraggedImages(fileURLs: fileURLs), modifiers: modifiers)
  }

  public func dragDidChange(_ drag: DraggedImages, modifiers: NSEvent.ModifierFlags) {
    let filtered = drag.promisedImages > 0
      ? drag
      : DraggedImages(
        fileURLs: ImageDropReader.uploadableFiles(drag.fileURLs),
        promisedImages: drag.promisedImages,
        isFromPhotos: drag.isFromPhotos)
    let gateSatisfied = dragVisibilityModifier?.isSatisfied(by: modifiers) ?? true
    let active = !filtered.isEmpty && gateSatisfied
    let wasActive = isDragActive
    isDragActive = active
    let shift = modifiers.contains(.shift)
    if shift != dragHoldsShift { dragHoldsShift = shift }
    // Gate or no gate: a pinned or revealed panel is a target either way.
    if filtered != draggedImages { draggedImages = filtered }
    if active != wasActive {
      // A drag over the results is a new interaction: the countdown must not
      // fire mid-drag and yank the drop target away; it restarts afterwards.
      restartCountdown()
    }
    refreshVisibility()
  }

  /// The drag is over. Measured (real `DragMonitor` → model): when the
  /// mouse-up reaches the model before the drop, visibility reads
  /// true → false → true; drop first, it stays true. Either way the drop's
  /// presentation — not the drag — is what keeps the panel up afterwards.
  public func dragDidEnd() {
    isDragActive = false
    draggedImages = DraggedImages()
    dragHoldsShift = false
    restartCountdown()
    refreshVisibility()
  }

  /// The zone's reaction to being disabled: every visibility cause goes,
  /// including the on-demand reveal — a revealed panel carries a live
  /// `.dropDestination` that does not pass through the (stopped) drag
  /// monitor, so leaving it up would keep a working upload entrance behind a
  /// feature the user just turned off.
  public func disable() {
    isDragActive = false
    draggedImages = DraggedImages()
    isShownOnDemand = false
    endPresentation()
  }

  /// What a drop now would do: the drag-over title follows it.
  public var dropReviews: Bool { alwaysReviews || dragHoldsShift }

  /// Images arrive: they upload at once, or with ⇧ held (`modifiers` are
  /// the keys down at the drop) or Always review on, they join the review
  /// batch. A plain drop during a review uploads at once beside it.
  public func drop(fileURLs: [URL], modifiers: NSEvent.ModifierFlags = []) {
    let accepted = ImageDropReader.uploadableFiles(fileURLs)
    add(
      accepted.map { UploadCard(fileURL: $0, projectSlug: selectedProjectSlug) },
      modifiers: modifiers)
  }

  /// The same for images another app is handing over: each gets its card
  /// now and goes on once its file is here.
  public func drop(images: [PendingImage], modifiers: NSEvent.ModifierFlags = []) {
    add(
      images.map { UploadCard(image: $0, projectSlug: selectedProjectSlug) }, modifiers: modifiers)
  }

  private func add(_ newCards: [UploadCard], modifiers: NSEvent.ModifierFlags) {
    guard !isPreview else { return }
    isDragActive = false
    draggedImages = DraggedImages()
    dragHoldsShift = false
    let reviews = alwaysReviews || modifiers.contains(.shift)
    guard !newCards.isEmpty else {
      refreshVisibility()
      return
    }
    // Cards Show Drop Zone brought up from the catalog were a view of it, not
    // this run's uploads; a real drop replaces them.
    cards.removeAll { $0.catalogItem != nil }
    // Newest first: a drop over existing cards lands on top,
    // where the pointer that just dropped it is looking.
    if reviews {
      reviewBatch.formUnion(newCards.map(\.id))
    } else {
      uploadBatchSize += newCards.count
    }
    cards.insert(contentsOf: newCards, at: 0)
    isPresenting = true
    // New pending cards: no countdown until the last of them ends.
    restartCountdown()
    refreshVisibility()
    enqueueThumbnails(for: newCards.filter { $0.pending == nil })
    if reviews {
      enqueueReviews(for: newCards)
    } else {
      enqueueUploads(for: newCards)
    }
  }

  /// ×: hide now and unpin. The cards stay for Show Drop Zone.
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

  /// The panel's tracking area. Entering and leaving restart the idle
  /// countdown from the top.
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

  /// Whether this run has dropped anything (the cards Show Drop Zone brings
  /// back instead of the catalog's newest).
  public var hasSessionUploads: Bool {
    cards.contains { $0.catalogItem == nil }
  }

  /// Menu bar ▸ Show Drop Zone with this run's cards: present them again,
  /// counting down as after a drop.
  public func presentSession() {
    present()
  }

  /// Menu bar ▸ Show Drop Zone with no uploads this run: the catalog's
  /// newest rows as done cards. Thumbnails come from the cache only — no
  /// fetch for a card nobody dropped.
  public func presentRecent(_ items: [CatalogAssetItem], memberships: [Int64: Set<String>]) {
    let recent = items.map { item in
      UploadCard(
        catalogItem: item,
        projectSlug: item.asset.id.flatMap { memberships[$0]?.sorted().first })
    }
    cards = recent
    present()
    let thumbnails = self.thumbnails
    let requests = recent.compactMap { card -> (UUID, ThumbnailRequest)? in
      guard let item = card.catalogItem, let url = URL(string: item.url) else { return nil }
      return (card.id, ThumbnailRequest(sha256: item.asset.sha256, sourceURL: url))
    }
    Task { [weak self] in
      for (id, request) in requests {
        guard let image = await thumbnails.cachedImage(for: request) else { continue }
        self?.setThumbnail(image, for: id)
      }
    }
  }

  private func present() {
    isPresenting = true
    restartCountdown()
    refreshVisibility()
  }

  private func endPresentation() {
    isPresenting = false
    isPinned = false
    isPointerInside = false
    cancelAutoHide()
    refreshVisibility()
  }

  /// Reveals the panel as a standing drop target (no drag required). Used by
  /// the Show Drop Zone command; a later drag or drop supersedes nothing —
  /// all three visibility causes simply OR together.
  public func revealOnDemand() {
    isShownOnDemand = true
    // Hides after the configured delay like any shown panel.
    restartCountdown()
    refreshVisibility()
  }

  private func refreshVisibility() {
    let visible = isDragActive || isPresenting || isShownOnDemand
    let appearing = visible && !isWindowVisible
    if appearing { onWindowWillShow?() }
    isWindowVisible = visible
    if appearing { onWindowDidShow?() }
  }

  // MARK: - Review

  /// The review batch's cards, in card order.
  public var reviewCards: [UploadCard] { cards.filter { reviewBatch.contains($0.id) } }

  public var isReviewing: Bool { !reviewBatch.isEmpty }

  /// A card shown beside a review that is not part of it (already uploaded,
  /// already in the library): drawn dimmed so the batch stands out.
  public func isAsideFromReview(_ id: UUID) -> Bool {
    isReviewing && !reviewBatch.contains(id)
  }

  /// Its project menu works: an uploaded card moves its asset; a reviewed
  /// card that is ready is prepared again for the project it goes to.
  public func canChangeProject(_ card: UploadCard) -> Bool {
    if case .done = card.phase { return true }
    return reviewBatch.contains(card.id) && card.phase.isReview && card.reconversion == nil
  }

  /// Whether anything is on its way to a bucket or still being recorded. What
  /// is only prepared for review does not count.
  var isUploading: Bool {
    uploadsUnderWay > 0 || cards.contains { $0.phase.isPending && !reviewBatch.contains($0.id) }
  }

  /// One card's switch. A card with no copy to choose stays on its original.
  public func setCompresses(_ id: UUID, _ compresses: Bool) {
    guard !isPreview else { return }
    guard let index = cards.firstIndex(where: { $0.id == id }), cards[index].phase.isReview,
      cards[index].canCompress
    else { return }
    cards[index].phase = .review(useOriginal: !compresses)
  }

  /// Compress All / Use Originals: every card that is ready and has a copy.
  public func setAllCompress(_ compresses: Bool) {
    guard !isPreview else { return }
    for index in cards.indices
    where reviewBatch.contains(cards[index].id) && cards[index].phase.isReview
      && cards[index].canCompress
    {
      cards[index].phase = .review(useOriginal: !compresses)
    }
  }

  /// One card's convert pill: its format joins or leaves the set this card
  /// alone is compressed with, and its copy is made again.
  public func setConverts(_ id: UUID, _ converts: Bool) {
    guard !isPreview else { return }
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    let card = cards[index]
    guard DropZoneConvertChoice.isEnabled(card), let prepared = card.prepared,
      let choice = DropZoneConvertChoice(prepared: prepared),
      converts != (card.reconversion?.converts ?? choice.converts)
    else { return }
    // Back to what the card already holds.
    let isChanged = card.reviewSettings != prepared.settings
    guard converts != choice.converts || isChanged else {
      cards[index].reconversion = nil
      return
    }
    var formats = prepared.convertsToJPEG
    if converts { formats.insert(choice.format) } else { formats.remove(choice.format) }
    let reconversion = Reconversion(converts: converts, holdsUpload: isChanged, formats: formats)
    cards[index].reconversion = reconversion
    reprepare(
      id, fileURL: card.fileURL, projectSlug: card.projectSlug, formats: formats,
      overrides: card.overrides, reconversion: reconversion)
  }

  // MARK: Review settings

  /// A reviewed card's settings can be changed: it is prepared, its copy is
  /// the one to be sent, or a copy was only not worth sending.
  static func canAdjust(_ card: UploadCard) -> Bool {
    guard case .review(let useOriginal) = card.phase, let prepared = card.prepared else {
      return false
    }
    if card.canCompress { return !useOriginal }
    return prepared.originalReason == .notSmaller
      && DropZoneConvertChoice(prepared: prepared)?.keepsOriginal != true
  }

  /// The cards the summary's settings change; none while one of the batch is
  /// still being prepared for the first time.
  var adjustableReviewCards: [UploadCard] {
    let batch = reviewCards
    guard batch.allSatisfy(\.phase.isReview) else { return [] }
    return batch.filter(Self.canAdjust)
  }

  /// Changes a setting of these reviewed cards, for this review only, and
  /// makes their copies again.
  func setReviewSetting(_ change: ReviewOverrides.Change, for ids: Set<UUID>) {
    guard !isPreview else { return }
    var updated = cards
    var jobs: [RemakeJob] = []
    for index in updated.indices where ids.contains(updated[index].id) {
      var card = updated[index]
      guard reviewBatch.contains(card.id), Self.canAdjust(card), let prepared = card.prepared,
        let shown = card.reviewSettings
      else { continue }
      var overrides = card.overrides
      overrides.set(change)
      let wanted = overrides.applied(to: prepared.settings)
      guard wanted != shown else { continue }
      card.overrides = overrides
      let formats = card.reconversion?.formats ?? prepared.convertsToJPEG
      if wanted == prepared.settings, formats == prepared.convertsToJPEG,
        card.projectSlug == prepared.projectSlug
      {
        card.reconversion = nil
      } else {
        let reconversion = Reconversion(
          converts: card.reconversion?.converts
            ?? DropZoneConvertChoice(prepared: prepared)?.converts ?? false,
          holdsUpload: true, formats: formats)
        card.reconversion = reconversion
        jobs.append(
          RemakeJob(
            id: card.id, fileURL: card.fileURL, projectSlug: card.projectSlug, formats: formats,
            overrides: overrides, reconversion: reconversion))
      }
      updated[index] = card
    }
    cards = updated
    let work = jobs
    Task { [weak self] in
      await boundedForEach(work) { [weak self] job in await self?.remake(job) }
    }
  }

  /// A reviewed card's project menu: the card is prepared again for the
  /// new project, keeping its switch and its formats; Upload waits for it.
  private func retargetReviewed(at index: Int, to slug: String?) {
    let card = cards[index]
    guard card.projectSlug != slug, card.reconversion == nil, let prepared = card.prepared
    else { return }
    let reconversion = Reconversion(
      converts: DropZoneConvertChoice(prepared: prepared)?.converts ?? false,
      formats: prepared.convertsToJPEG)
    cards[index].projectSlug = slug
    cards[index].reconversion = reconversion
    reprepare(
      card.id, fileURL: card.fileURL, projectSlug: slug, formats: prepared.convertsToJPEG,
      overrides: card.overrides, reconversion: reconversion)
  }

  /// One copy to make again.
  private struct RemakeJob: Sendable {
    let id: UUID
    let fileURL: URL
    let projectSlug: String?
    let formats: Set<ConvertibleFormat>
    let overrides: ReviewOverrides
    let reconversion: Reconversion
  }

  private func reprepare(
    _ id: UUID, fileURL: URL, projectSlug: String?, formats: Set<ConvertibleFormat>,
    overrides: ReviewOverrides, reconversion: Reconversion
  ) {
    let job = RemakeJob(
      id: id, fileURL: fileURL, projectSlug: projectSlug, formats: formats, overrides: overrides,
      reconversion: reconversion)
    Task { [weak self] in await self?.remake(job) }
  }

  private func remake(_ job: RemakeJob) async {
    let id = job.id
    // A later change has already taken its place.
    guard cards.first(where: { $0.id == id })?.reconversion?.token == job.reconversion.token
    else { return }
    do {
      let prepared = try await service.prepareForReview(
        job.fileURL, projectSlug: job.projectSlug, convertsToJPEG: job.formats,
        overrides: job.overrides)
      holdReconverted(prepared, for: id, token: job.reconversion.token)
    } catch {
      guard let index = cards.firstIndex(where: { $0.id == id }),
        cards[index].reconversion?.token == job.reconversion.token
      else { return }
      cards[index].reconversion = nil
      recordPreparedReviewFailure(
        for: id, fileURL: job.fileURL, projectSlug: job.projectSlug, error: error)
      settle(.failed(Self.failureMessage(error)), for: id)
    }
  }

  private func holdReconverted(_ prepared: PreparedDrop, for id: UUID, token: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }),
      let reconversion = cards[index].reconversion, reconversion.token == token
    else { return }
    var card = cards[index]
    var keepsOriginal = reconversion.keepsOriginal
    if case .review(let useOriginal) = card.phase {
      keepsOriginal = card.canCompress && useOriginal
    }
    card.reconversion = nil
    card.prepared = prepared
    card.compression = prepared.compression
    // A card that had no copy had no switch: choosing to convert it turns
    // compression on.
    card.phase = .review(useOriginal: keepsOriginal || !card.canCompress)
    cards[index] = card
    if sendsWhenPrepared.remove(id) != nil { send([card]) }
  }

  /// Cancel: the batch goes, nothing sent. A card still preparing is
  /// dropped when it is ready.
  public func cancelReview() {
    guard !isPreview, !reviewBatch.isEmpty else { return }
    let batch = reviewBatch
    reviewBatch = []
    sendsWhenPrepared = []
    let succeeded = batchHasSuccess
    cards.removeAll { batch.contains($0.id) }
    restartCountdown()
    endBatchIfSettled(succeeded: succeeded)
  }

  /// Upload: every ready card goes as it is set; one still preparing goes
  /// once it is ready. Links are copied when the last of them lands.
  public func uploadReviewed() {
    guard !isPreview, !reviewBatch.isEmpty, !reviewSummary.isRecompressing else { return }
    let ids = reviewBatch
    reviewBatch = []
    // A card whose copy is being made again waits for it, as one still
    // preparing does.
    for index in cards.indices where ids.contains(cards[index].id) {
      guard case .review(let useOriginal) = cards[index].phase, cards[index].reconversion != nil
      else { continue }
      cards[index].reconversion?.keepsOriginal = cards[index].canCompress && useOriginal
      cards[index].phase = .compressing
    }
    let batch = cards.filter { ids.contains($0.id) }
    let compressing = batch.filter(\.phase.isPending)
    let ready = batch.filter(\.phase.isReview)
    sendsWhenPrepared.formUnion(compressing.map(\.id))
    let total = ready.count + compressing.count
    if total >= 2 {
      let projectSlug = (ready.first ?? compressing.first)?.projectSlug
      if let runID = service.beginUploadBatch(projectSlug: projectSlug, fileCount: total) {
        reviewUploadBatch = ActiveReviewUploadBatch(
          runID: runID, remaining: Set(ready.map(\.id) + compressing.map(\.id)))
      }
    }
    // A failed card leaves the batch and stays failed; its Retry uploads.
    send(ready)
  }

  /// The bottom bar's numbers.
  public var reviewSummary: ReviewSummary { ReviewSummary(cards: reviewCards) }

  // MARK: - Uploads

  /// A finished card's ×: an uploaded or failed card leaves the zone. The
  /// image stays in the library and the catalog; nothing is deleted. A card
  /// still uploading or in review stays (Cancel is for those).
  public func removeCard(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }),
      Self.canRemove(card), !reviewBatch.contains(id)
    else { return }
    cards.removeAll { $0.id == id }
  }

  /// Uploaded and failed cards are finished; every other phase is not.
  public static func canRemove(_ card: UploadCard) -> Bool {
    switch card.phase {
    case .done, .failed: true
    default: false
    }
  }

  /// The cards of permanently deleted images go; an
  /// upload still in flight keeps its card.
  public func removeCards(for sha256s: Set<String>) {
    cards.removeAll { card in
      guard case let .done(outcome) = card.phase else { return false }
      return sha256s.contains(outcome.sha256)
    }
  }

  public func retry(_ id: UUID) {
    guard !isPreview else { return }
    guard let index = cards.firstIndex(where: { $0.id == id }),
      case .failed = cards[index].phase, !cards[index].isNotReceived
    else { return }
    cards[index].compression = nil
    cards[index].prepared = nil
    cards[index].reconversion = nil
    cards[index].phase = .waiting
    restartCountdown()
    if reviewBatch.contains(id) {
      enqueueReviews(for: [cards[index]])
    } else {
      uploadBatchSize += 1
      enqueueUploads(for: [cards[index]])
    }
  }

  /// Drop-zone cards already point at the local source file, so this bypasses
  /// the original-image downloader and its cache entirely.
  public func quickLook(_ id: UUID) {
    guard !isPreview else { return }
    guard let card = cards.first(where: { $0.id == id }), card.pending == nil else { return }
    if let item = card.catalogItem {
      quickLook.toggleRemote([item], at: 0)
    } else {
      quickLook.toggleLocal(card.fileURL)
    }
  }

  /// Changes where a landed card's asset belongs. The old membership is
  /// released and the new one added; a refusal (e.g. the project vanished)
  /// reverts the picker and is shown on the card, never swallowed.
  public func changeProject(_ id: UUID, to slug: String?) {
    guard !isPreview else { return }
    if let index = cards.firstIndex(where: { $0.id == id }), reviewBatch.contains(id),
      cards[index].phase.isReview
    {
      retargetReviewed(at: index, to: slug)
      return
    }
    guard let index = cards.firstIndex(where: { $0.id == id }),
      case .done(let outcome) = cards[index].phase,
      cards[index].projectSlug != slug
    else { return }
    let oldSlug = cards[index].projectSlug
    cards[index].projectSlug = slug
    cards[index].moveError = nil
    let sha256 = outcome.sha256
    let service = self.service
    Task { [weak self] in
      do {
        // The zone never confirms an unlink: a move away from a project the
        // site still references is refused by the core guard, and the card
        // shows that reason instead of silently breaking the project.
        try await service.moveAsset(
          sha256: sha256, fromProject: oldSlug, toProject: slug, confirmed: false)
      } catch {
        let message = Self.failureMessage(error)
        await MainActor.run {
          guard let self, let index = self.cards.firstIndex(where: { $0.id == id }) else { return }
          self.cards[index].projectSlug = oldSlug
          self.cards[index].moveError = message
        }
      }
    }
  }

  /// An image from another app is here: its card takes the file's name and
  /// thumbnail.
  private func didReceive(_ file: URL, for id: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    var card = cards[index]
    card.fileURL = file
    card.filename = file.lastPathComponent
    card.pending = nil
    cards[index] = card
    enqueueThumbnails(for: [card])
  }

  private func enqueueUploads(for targets: [UploadCard]) {
    let service = self.service
    let items = targets.map(PreparingItem.init)
    let batchRunID =
      items.count >= 2
      ? service.beginUploadBatch(projectSlug: items.first?.projectSlug, fileCount: items.count)
      : nil
    uploadsUnderWay += 1
    Task { [weak self] in
      defer { self?.uploadsUnderWay -= 1 }
      let counter = UploadBatchCounter()
      await boundedForEach(items) { item in
        var fileURL = item.fileURL
        let result: Result<UploadOutcome, Error>
        do {
          if let pending = item.pending {
            let file = try await pending.file()
            fileURL = file
            await MainActor.run { self?.didReceive(file, for: item.id) }
          }
          await MainActor.run { self?.setPhase(.compressing, for: item.id) }
          var prepared = try await service.prepare(fileURL, projectSlug: item.projectSlug)
          prepared.removesLocation = item.origin == .photos
          let compression = prepared.compression
          await MainActor.run { self?.beginUploading(compression, for: item.id) }
          result = .success(try await service.upload(prepared, useOriginal: false))
        } catch {
          result = .failure(error)
        }
        if let batchRunID {
          service.recordBatchUploadItem(runID: batchRunID, fileURL: fileURL, result: result)
          await counter.record(result)
        } else if items.count == 1 {
          service.recordSingleUpload(
            projectSlug: item.projectSlug, fileURL: fileURL, result: result)
        }
        let phase: UploadCard.Phase
        let resolvedBackend: DropZoneBackendInfo?
        switch result {
        case let .success(outcome):
          phase = .done(outcome)
          resolvedBackend = service.backendInfo(forProjectSlug: item.projectSlug)
        case let .failure(error):
          phase = .failed(Self.failureMessage(error))
          resolvedBackend = nil
        }
        await MainActor.run {
          self?.settle(phase, for: item.id, backendInfo: resolvedBackend)
        }
      }
      if let batchRunID {
        let counts = await counter.counts()
        service.finishUploadBatch(
          runID: batchRunID, uploaded: counts.uploaded, reused: counts.reused, failed: counts.failed)
      }
    }
  }

  /// Prepares each card and holds it in review, its switch as its project
  /// would have it. A card Upload already sent on goes straight up.
  private func enqueueReviews(for targets: [UploadCard]) {
    let service = self.service
    let items = targets.map(PreparingItem.init)
    Task { [weak self] in
      await boundedForEach(items) { item in
        var fileURL = item.fileURL
        do {
          if let pending = item.pending {
            let file = try await pending.file()
            fileURL = file
            await MainActor.run { self?.didReceive(file, for: item.id) }
          }
          await MainActor.run { self?.setPhase(.compressing, for: item.id) }
          let prepared = try await service.prepareForReview(
            fileURL, projectSlug: item.projectSlug)
          await MainActor.run { self?.holdForReview(prepared, for: item.id) }
        } catch {
          let phase = UploadCard.Phase.failed(Self.failureMessage(error))
          await MainActor.run { [fileURL] in
            self?.recordPreparedReviewFailure(
              for: item.id, fileURL: fileURL, projectSlug: item.projectSlug, error: error)
            self?.settle(phase, for: item.id)
          }
        }
      }
    }
  }

  private func holdForReview(_ prepared: PreparedDrop, for id: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    // Read before the phase changes: holding the last pending card ends a
    // running batch, which resets the flag.
    let succeeded = batchHasSuccess
    var card = cards[index]
    card.prepared = prepared
    card.compression = prepared.compression
    card.phase = .review(useOriginal: !(reviewCompresses && card.canCompress))
    cards[index] = card
    if sendsWhenPrepared.remove(id) != nil {
      send([card])
    } else {
      endBatchIfSettled(succeeded: succeeded)
    }
  }

  /// Sends reviewed cards as they are set: the copy, or the original.
  private func send(_ reviewed: [UploadCard]) {
    let service = self.service
    let items = reviewed.compactMap {
      card -> (id: UUID, fileURL: URL, projectSlug: String?, prepared: PreparedDrop, useOriginal: Bool)? in
      guard case .review(let useOriginal) = card.phase, var prepared = card.prepared else {
        return nil
      }
      prepared.removesLocation = card.origin == .photos
      return (card.id, card.fileURL, card.projectSlug, prepared, useOriginal)
    }
    guard !items.isEmpty else { return }
    uploadBatchSize += items.count
    for item in items {
      beginUploading(item.useOriginal ? nil : item.prepared.compression, for: item.id)
    }
    restartCountdown()
    uploadsUnderWay += 1
    Task { [weak self] in
      defer { self?.uploadsUnderWay -= 1 }
      await boundedForEach(items) { item in
        let result: Result<UploadOutcome, Error>
        do {
          result = .success(
            try await service.upload(item.prepared, useOriginal: item.useOriginal))
        } catch {
          result = .failure(error)
        }
        let phase: UploadCard.Phase
        let resolvedBackend: DropZoneBackendInfo?
        switch result {
        case let .success(outcome):
          phase = .done(outcome)
          resolvedBackend = service.backendInfo(forProjectSlug: item.projectSlug)
        case let .failure(error):
          phase = .failed(Self.failureMessage(error))
          resolvedBackend = nil
        }
        await MainActor.run {
          self?.recordReviewedSendResult(
            id: item.id, fileURL: item.fileURL, projectSlug: item.projectSlug, result: result)
          self?.settle(phase, for: item.id, backendInfo: resolvedBackend)
        }
      }
    }
  }

  private func recordPreparedReviewFailure(
    for id: UUID, fileURL: URL, projectSlug: String?, error: Error
  ) {
    guard sendsWhenPrepared.remove(id) != nil else { return }
    recordReviewedSendResult(
      id: id, fileURL: fileURL, projectSlug: projectSlug, result: .failure(error))
  }

  private func recordReviewedSendResult(
    id: UUID, fileURL: URL, projectSlug: String?, result: Result<UploadOutcome, Error>
  ) {
    if var batch = reviewUploadBatch, batch.remaining.remove(id) != nil {
      service.recordBatchUploadItem(runID: batch.runID, fileURL: fileURL, result: result)
      switch result {
      case let .success(outcome):
        if outcome.deduplicated { batch.reused += 1 } else { batch.uploaded += 1 }
      case .failure:
        batch.failed += 1
      }
      if batch.remaining.isEmpty {
        service.finishUploadBatch(
          runID: batch.runID, uploaded: batch.uploaded, reused: batch.reused, failed: batch.failed)
        reviewUploadBatch = nil
      } else {
        reviewUploadBatch = batch
      }
      return
    }
    service.recordSingleUpload(projectSlug: projectSlug, fileURL: fileURL, result: result)
  }

  /// Uploads only: a card being prepared for review is not on its way yet.
  private func refreshUploadProgress() {
    let pending = cards.filter { $0.phase.isPending && !reviewBatch.contains($0.id) }
    guard !pending.isEmpty else {
      uploadBatchSize = 0
      batchHasSuccess = false
      uploadProgress = nil
      uploadCounts = nil
      onUploadCountsChange?(nil)
      return
    }
    let total = max(uploadBatchSize, pending.count)
    let counts = UploadCounts(completed: total - pending.count, total: total)
    uploadCounts = counts
    onUploadCountsChange?(counts)
    uploadProgress =
      total == 1
      ? "Uploading \(pending[0].filename)…" : "Uploaded \(total - pending.count) of \(total)…"
  }

  private func setPhase(_ phase: UploadCard.Phase, for id: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    cards[index].phase = phase
  }

  /// The copy and the phase land together, so the uploading card never
  /// shows without its sizes.
  private func beginUploading(_ compression: CardCompression?, for id: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    var card = cards[index]
    card.compression = compression
    card.phase = .uploading
    cards[index] = card
  }

  private func settle(
    _ phase: UploadCard.Phase, for id: UUID, backendInfo: DropZoneBackendInfo? = nil
  ) {
    // Read before updating `cards`: the last card settling ends the batch,
    // which resets the flag.
    if case .done = phase { batchHasSuccess = true }
    let batchSucceeded = batchHasSuccess
    var resolvedBackend = backendInfo
    if let index = cards.firstIndex(where: { $0.id == id }) {
      var updated = cards[index]
      updated.phase = phase
      switch phase {
      case .done, .failed:
        updated.prepared = nil
        updated.reconversion = nil
      case .receiving, .waiting, .compressing, .uploading, .review:
        break
      }
      if case .done(let outcome) = phase {
        updated.compression = CardCompression(outcome: outcome)
        if resolvedBackend == nil {
          resolvedBackend = service.backendInfo(forProjectSlug: updated.projectSlug)
        }
        updated.backendSlug = resolvedBackend?.slug
        if !outcome.deduplicated {
          updated.landedAt = Date()
        }
      }
      if case .done(let outcome) = phase, outcome.deduplicated,
        let existingIndex = cards.firstIndex(where: { card in
          guard card.id != id, case .done(let earlier) = card.phase else { return false }
          return earlier.sha256 == outcome.sha256
        })
      {
        var updatedCards = cards
        updatedCards[index] = updated
        updatedCards = Self.mergingDuplicate(
          at: index, into: existingIndex, outcome: outcome, in: updatedCards)
        cards = updatedCards
      } else {
        cards[index] = updated
      }
    }
    if case .failed = phase { onUploadFailed?() }
    if case .done(let outcome) = phase,
      let linkHealth,
      let backend = resolvedBackend,
      let publicURL = URL(string: outcome.url)
    {
      Task {
        _ = await linkHealth.checkUploadedURL(
          publicURL,
          backendSlug: backend.slug,
          bucket: backend.bucket,
          urlPrefix: backend.urlPrefix,
          key: outcome.key
        )
      }
    }
    endBatchIfSettled(succeeded: batchSucceeded)
  }

  private static func mergingDuplicate(
    at index: Int, into existingIndex: Int, outcome: UploadOutcome, in cards: [UploadCard]
  ) -> [UploadCard] {
    var updatedCards = cards
    let dropped = updatedCards[index]
    var existing = updatedCards[existingIndex]
    existing.phase = .done(outcome)
    existing.compression = dropped.compression
    existing.projectSlug = dropped.projectSlug
    existing.backendSlug = dropped.backendSlug ?? existing.backendSlug
    existing.moveError = nil
    existing.landedAt = nil
    existing.thumbnail = existing.thumbnail ?? dropped.thumbnail
    updatedCards.remove(at: max(index, existingIndex))
    updatedCards.remove(at: min(index, existingIndex))
    updatedCards.insert(existing, at: 0)
    return updatedCards
  }

  /// The last pending card has settled: the batch's links are copied, the
  /// countdown may start, and the app hears of it.
  private func endBatchIfSettled(succeeded: Bool) {
    guard !cards.isEmpty, cards.allSatisfy({ !$0.phase.isPending }) else { return }
    if succeeded { copySettledURLs() }
    restartCountdown()
    onUploadsSettled?()
  }

  /// Copies what the panel shows: every currently-done card's URL, in card
  /// order, newline-joined (a single card gets a bare URL). Failures are
  /// skipped. Called only when the settled batch had a success: a batch with
  /// none copies nothing, neither emptiness nor earlier batches' URLs.
  private func copySettledURLs() {
    guard copiesURLsAutomatically, let urlCopier else { return }
    let urls = landedCards.map(\.outcome.url)
    guard !urls.isEmpty else { return }
    urlCopier(urls.joined(separator: "\n"))
  }

  /// Every done card with its outcome, in card order: what the batch's
  /// automatic copy and Copy All Links both carry.
  private var landedCards: [(card: UploadCard, outcome: UploadOutcome)] {
    cards.compactMap { card in
      guard case .done(let outcome) = card.phase else { return nil }
      return (card, outcome)
    }
  }

  /// (Re)starts the countdown from the top when it may run, and cancels it
  /// otherwise. It runs while the panel is shown, unpinned, with no drag
  /// live and no card still pending (it starts when the last upload ends,
  /// done or failed); each pointer interaction starts it over.
  private func restartCountdown() {
    cancelAutoHide()
    let delay = autoHidesResultsAfter
    guard delay > 0, isPresenting || isShownOnDemand, !isPinned, !isDragActive,
      !cards.contains(where: { $0.phase.isPending }), reviewBatch.isEmpty
    else { return }
    cancelCountdown = autoHideScheduler(delay) { [weak self] in
      self?.cancelCountdown = nil
      self?.autoHideFired()
    }
  }

  private func cancelAutoHide() {
    cancelCountdown?()
    cancelCountdown = nil
  }

  private func autoHideFired() {
    // Whatever showed the panel goes with it, a reveal on demand included.
    isShownOnDemand = false
    endPresentation()
  }

  /// Selects the files in Finder and brings it forward. The zones' panels
  /// do not activate the app, so selecting alone leaves Finder behind.
  public static func revealInFinder(_ urls: [URL]) {
    NSWorkspace.shared.activateFileViewerSelecting(urls)
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
      .first?.activate(options: [.activateAllWindows])
  }

  nonisolated public static func sleepingScheduler(
    _ delay: TimeInterval, _ action: @escaping @MainActor () -> Void
  ) -> @MainActor () -> Void {
    let task = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      guard !Task.isCancelled else { return }
      action()
    }
    return { task.cancel() }
  }

  /// Failures are converted without reflecting the error value: an unknown
  /// error can carry request details or credentials in associated values.
  nonisolated private static func failureMessage(_ error: Error) -> String {
    UserFacingErrorMessage.resolve(error)
  }

  // MARK: - Free thumbnails

  /// The dropped file's bytes are local, so its thumbnail is generated here
  /// and written straight into the cache — a newly uploaded image never costs
  /// a download, in the zone or later in the gallery grid.
  private func enqueueThumbnails(for targets: [UploadCard]) {
    let thumbnails = self.thumbnails
    let items = targets.map { (id: $0.id, fileURL: $0.fileURL) }
    Task { [weak self] in
      await boundedForEach(items, maxConcurrent: 2) { item in
        guard let sha256 = try? Hashing.sha256(ofFileAt: item.fileURL) else { return }
        let request = ThumbnailRequest(sha256: sha256, sourceURL: item.fileURL)
        guard let image = await thumbnails.store(fileAt: item.fileURL, for: request) else { return }
        await MainActor.run { self?.setThumbnail(image, for: item.id) }
      }
    }
  }

  private func setThumbnail(_ image: CGImage, for id: UUID) {
    guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
    cards[index].thumbnail = image
  }

  // MARK: - Copy payloads

  public func markdown(for card: UploadCard) -> String {
    guard case .done(let outcome) = card.phase else { return "" }
    return UploadOutput.markdown(for: CopyFields(upload: outcome))
  }

  /// The card's Copy URL / Copy Markdown buttons. Through the same copier
  /// seam as the automatic copy, so no test writes the user's pasteboard.
  public func copyURL(_ id: UUID) {
    guard !isPreview else { return }
    guard let card = cards.first(where: { $0.id == id }), case .done = card.phase else { return }
    copy(url(for: card))
  }

  public func copyMarkdown(_ id: UUID) {
    guard !isPreview else { return }
    guard let card = cards.first(where: { $0.id == id }), case .done = card.phase else { return }
    copy(markdown(for: card))
  }

  /// Copy All Links: every done card, in card order, one line each in the
  /// default copy format; nil when no card has landed.
  public var allLinksText: String? {
    let fields = landedCards.map { card, outcome in
      CopyFields(upload: outcome, projects: card.projectSlug.map { [$0] } ?? [])
    }
    guard !fields.isEmpty else { return nil }
    return (copyFormat ?? .url).render(lines: fields)
  }

  public var canCopyAllLinks: Bool { allLinksText != nil }

  public func copyAllLinks() {
    guard !isPreview, let text = allLinksText else { return }
    copy(text)
  }

  // MARK: - Library and Finder

  /// Where Show in Library finds a card's asset: the catalog row's id for a
  /// card brought up from the catalog, else the uploaded key.
  public enum LibraryTarget: Equatable, Sendable {
    case asset(Int64)
    case key(String)
  }

  /// nil until the card's asset is in the catalog: waiting, preparing,
  /// in review, uploading, failed and dry runs have none.
  public func libraryTarget(for card: UploadCard) -> LibraryTarget? {
    guard case .done(let outcome) = card.phase, !outcome.dryRun else { return nil }
    if let id = card.catalogItem?.asset.id { return .asset(id) }
    return .key(outcome.key)
  }

  public func showInLibrary(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }),
      let target = libraryTarget(for: card)
    else { return }
    onShowInLibrary?(target)
  }

  /// Show Original in Finder: a local file that still exists. A card from
  /// the catalog has no local original, and a pasted image's file is the
  /// app's own temporary copy, never revealed.
  public func canShowOriginalInFinder(_ card: UploadCard) -> Bool {
    let url = card.fileURL
    return card.catalogItem == nil && url.isFileURL && !PasteboardUploads.isPastedImageFile(url)
      && FileManager.default.fileExists(atPath: url.path)
  }

  public func showOriginalInFinder(_ id: UUID) {
    guard !isPreview, let card = cards.first(where: { $0.id == id }),
      canShowOriginalInFinder(card)
    else { return }
    fileRevealer([card.fileURL])
  }

  private func copy(_ string: String) {
    if let urlCopier {
      urlCopier(string)
    } else {
      PasteboardWriter.copy(string)
    }
  }

  public func url(for card: UploadCard) -> String {
    guard case .done(let outcome) = card.phase else { return "" }
    return outcome.url
  }

  // MARK: - Settings preview

  /// What the preview shows, written straight in: the cards, the drag's
  /// files, the projects and the picker. A preview's state changes only
  /// here.
  func seedPreview(
    cards: [UploadCard], draggedFileURLs: [URL], projects: [Project], selectedProjectSlug: String?
  ) {
    precondition(isPreview, "seedPreview is for a preview's model only")
    self.projects = projects
    self.cards = cards
    // The cards held for review are the batch: a seed with none ends it.
    self.reviewBatch = Set(cards.filter(\.phase.isReview).map(\.id))
    self.draggedImages = DraggedImages(fileURLs: draggedFileURLs)
    isSeedingPreview = true
    self.selectedProjectSlug = selectedProjectSlug
    isSeedingPreview = false
  }
}

/// What the review bar says and which of its buttons can act.
public struct ReviewSummary: Equatable {
  public let count: Int
  /// The originals' bytes, of the cards that are ready.
  public let sourceBytes: Int64
  /// What Upload would send, as each card is set.
  public let uploadBytes: Int64
  /// A ready card with a copy is set to its original (Compress All acts).
  public let canCompressAll: Bool
  /// A ready card is set to its copy (Use Originals acts).
  public let canUseOriginals: Bool
  /// A card's settings changed and its copy is not ready: Upload waits.
  public let isRecompressing: Bool

  init(cards: [DropZoneModel.UploadCard]) {
    count = cards.count
    isRecompressing = cards.contains(where: \.isRecompressing)
    var source: Int64 = 0
    var upload: Int64 = 0
    var anyOriginal = false
    var anyCopy = false
    for card in cards {
      guard case .review(let useOriginal) = card.phase, let prepared = card.prepared else {
        continue
      }
      let original = prepared.sourceByteSize ?? 0
      source += original
      if let copy = prepared.compression, !useOriginal {
        upload += copy.byteSize
        anyCopy = true
      } else {
        upload += original
        if prepared.compression != nil { anyOriginal = true }
      }
    }
    sourceBytes = source
    uploadBytes = upload
    canCompressAll = anyOriginal
    canUseOriginals = anyCopy
  }

  /// "4 images · 8.8 MB → 1.8 MB"; one size when nothing shrinks, none
  /// while every card is still preparing.
  public var text: String {
    let images = count == 1 ? "1 image" : "\(count) images"
    guard sourceBytes > 0 else { return images }
    let sizes =
      sourceBytes == uploadBytes
      ? PinaxFormat.fileSize(uploadBytes)
      : "\(PinaxFormat.fileSize(sourceBytes)) → \(PinaxFormat.fileSize(uploadBytes))"
    return "\(images) · \(sizes)"
  }

  /// "4 images", the bar's leading words.
  public var countText: String { count == 1 ? "1 image" : "\(count) images" }
}

/// What preparing a card needs, apart from the card.
private struct PreparingItem: Sendable {
  let id: UUID
  let fileURL: URL
  let projectSlug: String?
  let origin: ImageOrigin
  let pending: PendingImage?

  init(_ card: DropZoneModel.UploadCard) {
    id = card.id
    fileURL = card.fileURL
    projectSlug = card.projectSlug
    origin = card.origin
    pending = card.pending
  }
}

private struct ActiveReviewUploadBatch {
  let runID: Int64
  var remaining: Set<UUID>
  var uploaded = 0
  var reused = 0
  var failed = 0
}

private actor UploadBatchCounter {
  private var uploaded = 0
  private var reused = 0
  private var failed = 0

  func record(_ result: Result<UploadOutcome, Error>) {
    switch result {
    case let .success(outcome):
      if outcome.deduplicated { reused += 1 } else { uploaded += 1 }
    case .failure:
      failed += 1
    }
  }

  func counts() -> (uploaded: Int, reused: Int, failed: Int) {
    (uploaded, reused, failed)
  }
}
