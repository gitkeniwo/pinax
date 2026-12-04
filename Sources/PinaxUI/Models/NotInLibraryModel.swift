import AppKit
import CatalogCore
import Combine
import Foundation
import UniformTypeIdentifiers

/// One referencing location for an object in Bucket ▸ Not in Library.
public struct NotInLibraryUsageEntry: Equatable, Sendable {
  public let row: UsedInRow
  public let fileURL: URL?

  public init(row: UsedInRow, fileURL: URL?) {
    self.row = row
    self.fileURL = fileURL
  }
}

/// One bucket object listed in Bucket ▸ Not in Library.
public struct NotInLibraryObject: BucketObjectItem, Equatable, Sendable {
  public var id: String { key }
  public let key: String
  public let filename: String
  public let folderID: String
  public let folderLabel: String
  public let byteSize: Int64
  public let lastModifiedISO: String?
  public let lastModifiedDate: Date?
  public let modifiedDayText: String?
  public let url: String
  public let thumbnailCacheKey: String
  public let usedIn: [NotInLibraryUsageEntry]
  public let guessedMime: String

  public var usedInCount: Int { usedIn.count }

  public init(
    summary: S3ObjectSummary,
    backendSlug: String,
    urlPrefix: String,
    usages: [BucketObjectUsage],
    projectSources: [String: [ProjectSource]],
    locale: Locale = .current
  ) {
    self.key = summary.key
    let parts = BucketFolderGrouping.directoryParts(for: summary.key)
    self.folderID = parts.folderID
    self.folderLabel = parts.folderLabel
    self.filename = summary.key.split(separator: "/").last.map(String.init) ?? summary.key
    self.byteSize = summary.byteSize
    self.lastModifiedISO = summary.lastModified
    let parsedDate = PinaxFormat.parseTimestamp(summary.lastModified)
    self.lastModifiedDate = parsedDate
    if let parsedDate {
      self.modifiedDayText = parsedDate.formatted(
        .dateTime.locale(locale).day().month(.abbreviated).year())
    } else {
      self.modifiedDayText = summary.lastModified
    }
    let cleanPrefix = urlPrefix.hasSuffix("/") ? String(urlPrefix.dropLast()) : urlPrefix
    let cleanKey = summary.key.hasPrefix("/") ? String(summary.key.dropFirst()) : summary.key
    self.url = cleanPrefix.isEmpty ? cleanKey : "\(cleanPrefix)/\(cleanKey)"
    self.thumbnailCacheKey = Hashing.sha256(
      of: Data("bucket-preview:\(backendSlug)\u{0}\(summary.key)".utf8))

    let ext = (self.filename as NSString).pathExtension
    self.guessedMime = ext.isEmpty
      ? ""
      : (UTType(filenameExtension: ext)?.preferredMIMEType ?? "")

    self.usedIn = usages.map { usage in
      let (file, line) = UsageReferenceRow.split(usage.sourceReference)
      let displayPath = UsageSourceFile.displayPath(
        project: usage.projectSlug, path: file, sources: projectSources)
      let fileURL = UsageSourceFile.url(
        project: usage.projectSlug, path: file, sources: projectSources)
      return NotInLibraryUsageEntry(
        row: UsedInRow(project: usage.projectSlug, path: displayPath, line: line),
        fileURL: fileURL)
    }
  }
}

/// Multi-selection `Used In` aggregate row: filename + ref count across selected objects.
public struct NotInLibraryGroupedUsageRow: Identifiable, Equatable, Sendable {
  public var id: String { "\(row.project)\u{0}\(row.path)" }
  public let row: UsedInRow
  public let count: Int
  public let fileURL: URL?
}

/// Add to Library sheet presentation data (folder, selection, or single object).
public struct AddToLibrarySheetState: Identifiable, Equatable, Sendable {
  public let id = UUID()
  public let title: String
  public let targetKeys: [String]
  public let instantKeys: [String]
  public let downloadKeys: [String]
  public let downloadBytes: Int64
  public var isProbingMetadata: Bool

  public var instantCount: Int { instantKeys.count }
  public var downloadCount: Int { downloadKeys.count }
  public var totalCount: Int { targetKeys.count }

  /// `"26 add instantly"`.
  public var instantLine: String {
    "\(instantCount.formatted()) add instantly"
  }

  /// `"92 need one download each (about 320 MB) to read size and hash"`.
  public var downloadLine: String {
    if downloadCount == 0 {
      return "0 need download"
    }
    let sizeText = PinaxFormat.fileSize(downloadBytes)
    if downloadCount == 1 {
      return "1 needs one download (about \(sizeText)) to read size and hash"
    }
    return "\(downloadCount.formatted()) need one download each (about \(sizeText)) to read size and hash"
  }

  /// Non-nil only when BOTH instant and download objects exist so the user can
  /// add instant items alone first.
  public var instantButtonTitle: String? {
    guard instantCount > 0, downloadCount > 0 else { return nil }
    return "Add \(instantCount.formatted())"
  }

  public var allButtonTitle: String? {
    guard totalCount > 0 else { return nil }
    return totalCount == 1 ? "Add 1" : "Add All \(totalCount.formatted())"
  }

  public var canRunInstant: Bool { !isProbingMetadata && instantCount > 0 }
  public var canRunAll: Bool { !isProbingMetadata && totalCount > 0 }

  public static func make(
    targetLabel: String,
    items: [NotInLibraryObject],
    metadataByKey: [String: BucketObjectMetadata],
    isProbingMetadata: Bool = false
  ) -> AddToLibrarySheetState {
    var instantKeys: [String] = []
    var downloadKeys: [String] = []
    var downloadBytes: Int64 = 0
    for item in items {
      if metadataByKey[item.key]?.isInstant == true {
        instantKeys.append(item.key)
      } else {
        downloadKeys.append(item.key)
        downloadBytes += item.byteSize
      }
    }
    return AddToLibrarySheetState(
      title: "Add \(targetLabel) to the Library",
      targetKeys: items.map(\.key),
      instantKeys: instantKeys,
      downloadKeys: downloadKeys,
      downloadBytes: downloadBytes,
      isProbingMetadata: isProbingMetadata)
  }
}

/// Model backing Bucket ▸ Not in Library.
@MainActor
public final class NotInLibraryModel: ObservableObject {
  public struct Snapshot: Equatable, Sendable {
    public let backendSlug: String
    public let bucket: String
    public let urlPrefix: String
    public let objects: [NotInLibraryObject]
    public let itemsByKey: [String: NotInLibraryObject]
    public var tree: BucketFolderTree<NotInLibraryObject>
    public var totalBytes: Int64 { tree.totalBytes }
    public let checkedAt: Date
    public let unreferenced: UnreferencedObjects

    public static func make(
      listing: NotInLibraryListing,
      backendSlug: String,
      fallbackBucket: String = "",
      sort: BucketFolderSort,
      groupByPrefix: Bool,
      checkedAt: Date = Date()
    ) -> Snapshot {
      let effectiveBucket = listing.bucket.isEmpty ? fallbackBucket : listing.bucket
      let bucketName = effectiveBucket.isEmpty ? backendSlug : effectiveBucket
      let objects = listing.allObjects.map { summary in
        NotInLibraryObject(
          summary: summary,
          backendSlug: backendSlug,
          urlPrefix: listing.urlPrefix,
          usages: listing.usage.usageByKey[summary.key] ?? [],
          projectSources: listing.usage.projectSources)
      }
      let itemsByKey = Dictionary(objects.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
      let tree = BucketFolderGrouping.build(
        items: objects, bucketName: bucketName, sort: sort, groupByPrefix: groupByPrefix)
      return Snapshot(
        backendSlug: backendSlug,
        bucket: effectiveBucket,
        urlPrefix: listing.urlPrefix,
        objects: objects,
        itemsByKey: itemsByKey,
        tree: tree,
        checkedAt: checkedAt,
        unreferenced: listing.unreferenced)
    }

    mutating func rebuildTree(sort: BucketFolderSort, groupByPrefix: Bool) {
      let bucketName = bucket.isEmpty ? backendSlug : bucket
      tree = BucketFolderGrouping.build(
        items: objects, bucketName: bucketName, sort: sort, groupByPrefix: groupByPrefix)
    }
  }

  public enum Presentation: Equatable, Sendable {
    case idle
    case loading
    case loaded(Snapshot)
    case failed(String)

    public var snapshot: Snapshot? {
      if case let .loaded(snapshot) = self { return snapshot }
      return nil
    }
  }

  public let unreferenced: UnreferencedObjectsModel
  public let thumbnails: ThumbnailCache?
  public var onImportFinished: (() async -> Void)?

  @Published public private(set) var backends: [DomainBackend] = []
  @Published public var selectedBackendSlug: String?
  @Published public private(set) var presentation: Presentation = .idle
  @Published public var selectedFolderID: String?
  @Published public var folderSort: BucketFolderSort = .standard {
    didSet {
      guard oldValue != folderSort else { return }
      rebuildCurrentTree()
    }
  }
  @Published public var groupsByPrefix = true {
    didSet {
      guard oldValue != groupsByPrefix else { return }
      rebuildCurrentTree()
    }
  }
  @Published public var collapsedGroups: Set<String> = []
  @Published public var folderListWidth: CGFloat = DesignMetrics.bucket.folderListDefaultWidth

  @Published public var selectedKeys: Set<String> = [] {
    didSet {
      guard oldValue != selectedKeys else { return }
      probeSelectedMetadataIfNeeded()
    }
  }
  @Published public private(set) var selectionAnchor: String?
  @Published public private(set) var selectionCursor: String?

  @Published public private(set) var metadataByKey: [String: BucketObjectMetadata] = [:]
  @Published public var addSheet: AddToLibrarySheetState?
  @Published public private(set) var isImporting = false
  @Published public private(set) var importActivity: ExternalImportActivity?
  @Published public private(set) var importError: String?

  var now: () -> Date = Date.init
  var currentEvent: () -> NSEvent? = { NSApp.currentEvent }
  private var loadGeneration = 0
  private var probeGeneration = 0
  private var probeTask: Task<Void, Never>?
  private var sheetProbeTask: Task<Void, Never>?

  public init(
    importer: (any BucketImporting)? = nil,
    thumbnails: ThumbnailCache? = nil
  ) {
    self.unreferenced = UnreferencedObjectsModel(importer: importer)
    self.thumbnails = thumbnails
  }

  public var canImport: Bool { unreferenced.canImport }

  public var activeBackend: DomainBackend? {
    if let slug = selectedBackendSlug, let match = backends.first(where: { $0.slug == slug }) {
      return match
    }
    return backends.first
  }

  public var toolbarSubtitle: String {
    guard let backend = activeBackend else { return "No Backend" }
    return backend.bucket.isEmpty ? backend.slug : "\(backend.slug) · \(backend.bucket)"
  }

  public var infoSentence: String {
    let backendName = activeBackend?.slug ?? selectedBackendSlug ?? "bucket"
    return "Everything stored in \(backendName), compared with the library"
  }

  public var emptyMatchTitle: String {
    let backendName = activeBackend?.slug ?? selectedBackendSlug ?? "bucket"
    return "\(backendName) and the library match"
  }

  public var currentFolder: BucketFolder<NotInLibraryObject>? {
    guard let id = selectedFolderID else { return nil }
    return presentation.snapshot?.tree.folders.first(where: { $0.id == id })
  }

  /// Items shown in the right column for `selectedFolderID` (or all objects when `nil`).
  public var displayedObjects: [NotInLibraryObject] {
    guard let snapshot = presentation.snapshot else { return [] }
    if let id = selectedFolderID {
      return snapshot.tree.itemsByFolderID[id] ?? []
    }
    return snapshot.objects
  }

  public var folderHeaderTitle: String {
    currentFolder?.label ?? "All folders"
  }

  public var folderHeaderCount: Int {
    currentFolder?.items.count ?? presentation.snapshot?.tree.totalCount ?? 0
  }

  public var folderHeaderBytes: Int64 {
    currentFolder?.totalBytes ?? presentation.snapshot?.tree.totalBytes ?? 0
  }

  public var jumpBarFolderLabel: String? {
    guard let snapshot = presentation.snapshot, !snapshot.objects.isEmpty else { return nil }
    return currentFolder?.label
  }

  public var selectedItems: [NotInLibraryObject] {
    let items = displayedObjects
    let set = selectedKeys
    let ordered = items.filter { set.contains($0.key) }
    if ordered.count == set.count { return ordered }
    guard let snapshot = presentation.snapshot else { return ordered }
    var extras = ordered
    for key in set where !ordered.contains(where: { $0.key == key }) {
      if let item = snapshot.itemsByKey[key] { extras.append(item) }
    }
    return extras
  }

  public var singleSelectedItem: NotInLibraryObject? {
    let items = selectedItems
    return items.count == 1 ? items.first : nil
  }

  public var selectedSingleURL: String? {
    singleSelectedItem?.url
  }

  public var jumpBarSelectedName: String? {
    singleSelectedItem?.filename
  }

  public var selectedByteTotal: Int64 {
    selectedItems.reduce(0) { $0 + $1.byteSize }
  }

  public var selectionStatusText: String? {
    let items = selectedItems
    guard !items.isEmpty else { return nil }
    let bytes = items.reduce(0) { $0 + $1.byteSize }
    return "\(items.count.formatted()) selected · \(PinaxFormat.fileSize(bytes))"
  }

  public var multiSelectionHeaderSubtitle: String {
    let items = selectedItems
    let folderIDs = Set(items.map(\.folderID))
    let folderPart: String
    if folderIDs.count == 1, let only = items.first?.folderLabel {
      folderPart = only
    } else {
      folderPart = PinaxFormat.count(folderIDs.count, singular: "folder")
    }
    return "\(folderPart) · \(PinaxFormat.fileSize(selectedByteTotal))"
  }

  public var selectedNeedsDownloadCount: Int {
    selectedItems.count { metadataByKey[$0.key]?.isInstant != true }
  }

  public var groupedUsedInForSelection: [NotInLibraryGroupedUsageRow] {
    var counts: [String: (row: UsedInRow, count: Int, fileURL: URL?)] = [:]
    for item in selectedItems {
      for entry in item.usedIn {
        let key = "\(entry.row.project)\u{0}\(entry.row.path)"
        if let existing = counts[key] {
          counts[key] = (existing.row, existing.count + 1, existing.fileURL)
        } else {
          counts[key] = (entry.row, 1, entry.fileURL)
        }
      }
    }
    return counts.values.map {
      NotInLibraryGroupedUsageRow(row: $0.row, count: $0.count, fileURL: $0.fileURL)
    }.sorted { lhs, rhs in
      if lhs.count != rhs.count { return lhs.count > rhs.count }
      return lhs.row.title < rhs.row.title
    }
  }

  public func setBackends(_ backends: [DomainBackend]) {
    self.backends = backends
    if let slug = selectedBackendSlug, backends.contains(where: { $0.slug == slug }) {
      return
    }
    selectedBackendSlug = backends.first?.slug
  }

  public func selectBackend(_ slug: String) async {
    guard selectedBackendSlug != slug || presentation == .idle else { return }
    selectedBackendSlug = slug
    resetPerBackendState()
    await refresh()
  }

  public func loadIfNeeded(backends: [DomainBackend]) async {
    setBackends(backends)
    guard case .idle = presentation else { return }
    await refresh()
  }

  public func refresh() async {
    guard let slug = activeBackend?.slug ?? selectedBackendSlug else {
      presentation = .idle
      return
    }
    selectedBackendSlug = slug
    guard unreferenced.canImport else {
      presentation = .idle
      return
    }
    loadGeneration += 1
    let current = loadGeneration
    probeTask?.cancel()
    sheetProbeTask?.cancel()
    if presentation.snapshot == nil {
      presentation = .loading
    }
    do {
      guard let listing = try await unreferenced.loadNotInLibrary(backendSlug: slug) else {
        return
      }
      guard current == loadGeneration else { return }
      let snapshot = Snapshot.make(
        listing: listing,
        backendSlug: slug,
        fallbackBucket: activeBackend?.bucket ?? "",
        sort: folderSort,
        groupByPrefix: groupsByPrefix,
        checkedAt: now())
      presentation = .loaded(snapshot)
      reconcileSelectionAfterReload(snapshot: snapshot)
    } catch {
      guard current == loadGeneration else { return }
      presentation = .failed(UnreferencedObjectsModel.message(for: error))
    }
  }

  public func toggleGroup(_ id: String) {
    if collapsedGroups.contains(id) {
      collapsedGroups.remove(id)
    } else {
      collapsedGroups.insert(id)
    }
  }

  public func selectFolder(_ id: String?) {
    guard selectedFolderID != id else { return }
    selectedFolderID = id
    let visibleKeys = Set(displayedObjects.map(\.key))
    selectedKeys = selectedKeys.intersection(visibleKeys)
    selectionAnchor = selectedKeys.count == 1 ? selectedKeys.first : nil
    selectionCursor = selectionAnchor
  }

  public func moveFolderSelection(by step: Int) {
    guard let tree = presentation.snapshot?.tree else { return }
    let order: [String?] = [nil] + tree.folders.map(\.id)
    guard !order.isEmpty else { return }
    let currentIndex = order.firstIndex(of: selectedFolderID) ?? 0
    let nextIndex = min(max(0, currentIndex + step), order.count - 1)
    selectFolder(order[nextIndex])
  }

  // MARK: - Selection

  public func clickItem(_ item: NotInLibraryObject) {
    let event = currentEvent()
    let mouse: Set<NSEvent.EventType> = [
      .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
    ]
    let clickCount = event.flatMap { mouse.contains($0.type) ? $0.clickCount : nil } ?? 1
    let click = GalleryModel.cellClick(clickCount: clickCount, modifiers: event?.modifierFlags ?? [])
    select(item, mode: click.mode)
  }

  public func select(_ item: NotInLibraryObject, mode: GalleryModel.SelectionMode = .replace) {
    selectionCursor = item.key
    switch mode {
    case .replace:
      selectedKeys = [item.key]
      selectionAnchor = item.key
    case .toggle:
      if selectedKeys.contains(item.key) {
        selectedKeys.remove(item.key)
      } else {
        selectedKeys.insert(item.key)
      }
      selectionAnchor = item.key
    case .extend:
      let order = displayedObjects.map(\.key)
      guard let anchor = selectionAnchor,
        let from = order.firstIndex(of: anchor),
        let to = order.firstIndex(of: item.key)
      else {
        select(item, mode: .replace)
        return
      }
      selectedKeys.formUnion(order[min(from, to)...max(from, to)])
    }
  }

  public func selectAllInFolder() {
    let all = displayedObjects.map(\.key)
    selectedKeys = Set(all)
    selectionAnchor = all.first
    selectionCursor = all.last
  }

  public func clearSelection() {
    selectedKeys = []
    selectionAnchor = nil
    selectionCursor = nil
  }

  public func copySelectionURLs(to pasteboard: NSPasteboard = .general) {
    let urls = selectedItems.map(\.url)
    guard !urls.isEmpty else { return }
    PasteboardWriter.copy(urls.joined(separator: "\n"), to: pasteboard)
  }

  public func metadata(for key: String) -> BucketObjectMetadata {
    metadataByKey[key] ?? .unchecked
  }

  public func setMetadataForTesting(_ metadata: [String: BucketObjectMetadata]) {
    for (key, value) in metadata {
      metadataByKey[key] = value
    }
  }

  public func setSnapshotForTesting(_ listing: NotInLibraryListing, backendSlug: String) {
    selectedBackendSlug = backendSlug
    presentation = .loaded(
      Snapshot.make(
        listing: listing,
        backendSlug: backendSlug,
        sort: folderSort,
        groupByPrefix: groupsByPrefix,
        checkedAt: now()))
  }

  // MARK: - Add to Library Sheet & Import

  public func requestAddFolder() {
    let items = displayedObjects
    guard !items.isEmpty, !isImporting else { return }
    let label = currentFolder?.label ?? "All folders"
    presentAddSheet(targetLabel: label, items: items)
  }

  public func requestAddSelection() {
    let items = selectedItems
    guard !items.isEmpty, !isImporting else { return }
    let label = items.count == 1
      ? items[0].filename
      : PinaxFormat.count(items.count, singular: "Image")
    presentAddSheet(targetLabel: label, items: items)
  }

  public func requestAddItem(_ item: NotInLibraryObject) {
    guard !isImporting else { return }
    selectedKeys = [item.key]
    presentAddSheet(targetLabel: item.filename, items: [item])
  }

  public func dismissAddSheet() {
    sheetProbeTask?.cancel()
    sheetProbeTask = nil
    addSheet = nil
  }

  public func confirmAddInstantOnly() async {
    guard let sheet = addSheet, sheet.canRunInstant else { return }
    await runAdd(keys: Set(sheet.instantKeys), includeInstant: true, includeDownloads: false)
  }

  public func confirmAddAll() async {
    guard let sheet = addSheet, sheet.canRunAll else { return }
    await runAdd(
      keys: Set(sheet.targetKeys),
      includeInstant: true,
      includeDownloads: sheet.downloadCount > 0)
  }

  public func stopImport() {
    guard isImporting else { return }
    unreferenced.cancelImport()
    if let activity = importActivity {
      importActivity = ExternalImportActivity(
        text: activity.text, completed: activity.completed, total: activity.total,
        isStopping: true)
    }
  }

  // MARK: - Private helpers

  private func resetPerBackendState() {
    probeTask?.cancel()
    sheetProbeTask?.cancel()
    selectedFolderID = nil
    selectedKeys = []
    selectionAnchor = nil
    selectionCursor = nil
    metadataByKey = [:]
    addSheet = nil
    collapsedGroups = []
  }

  private func rebuildCurrentTree() {
    guard case var .loaded(snapshot) = presentation else { return }
    snapshot.rebuildTree(sort: folderSort, groupByPrefix: groupsByPrefix)
    presentation = .loaded(snapshot)
  }

  private func reconcileSelectionAfterReload(snapshot: Snapshot) {
    if let folderID = selectedFolderID, snapshot.tree.itemsByFolderID[folderID] == nil {
      selectedFolderID = nil
    }
    let remainingKeys = Set(snapshot.itemsByKey.keys)
    selectedKeys = selectedKeys.intersection(remainingKeys)
    metadataByKey = metadataByKey.filter { remainingKeys.contains($0.key) }
  }

  private func probeSelectedMetadataIfNeeded() {
    guard let slug = selectedBackendSlug, let snapshot = presentation.snapshot else { return }
    let missing = selectedKeys.filter { metadataByKey[$0] == nil }
    guard !missing.isEmpty else { return }
    let objects = missing.compactMap { key in
      snapshot.itemsByKey[key].map {
        S3ObjectSummary(key: $0.key, byteSize: $0.byteSize, lastModified: $0.lastModifiedISO)
      }
    }
    guard !objects.isEmpty else { return }
    probeGeneration += 1
    let current = probeGeneration
    probeTask?.cancel()
    probeTask = Task { [weak self] in
      guard let self else { return }
      let probed = await unreferenced.probeNotInLibraryMetadata(
        backendSlug: slug, objects: objects)
      guard !Task.isCancelled, current == self.probeGeneration else { return }
      for (key, value) in probed {
        self.metadataByKey[key] = value
      }
    }
  }

  private func presentAddSheet(targetLabel: String, items: [NotInLibraryObject]) {
    sheetProbeTask?.cancel()
    let unprobed = items.filter { metadataByKey[$0.key] == nil }
    let state = AddToLibrarySheetState.make(
      targetLabel: targetLabel,
      items: items,
      metadataByKey: metadataByKey,
      isProbingMetadata: !unprobed.isEmpty)
    addSheet = state

    guard !unprobed.isEmpty, let slug = selectedBackendSlug else { return }
    let summaries = unprobed.map {
      S3ObjectSummary(key: $0.key, byteSize: $0.byteSize, lastModified: $0.lastModifiedISO)
    }
    let sheetID = state.id
    sheetProbeTask = Task { [weak self] in
      guard let self else { return }
      let probed = await unreferenced.probeNotInLibraryMetadata(
        backendSlug: slug, objects: summaries)
      guard !Task.isCancelled else { return }
      for (key, value) in probed {
        self.metadataByKey[key] = value
      }
      if self.addSheet?.id == sheetID {
        self.addSheet = AddToLibrarySheetState.make(
          targetLabel: targetLabel,
          items: items,
          metadataByKey: self.metadataByKey,
          isProbingMetadata: false)
      }
    }
  }

  private func runAdd(
    keys: Set<String>, includeInstant: Bool, includeDownloads: Bool
  ) async {
    guard let slug = selectedBackendSlug,
      let snapshot = presentation.snapshot,
      !keys.isEmpty,
      !isImporting
    else { return }

    addSheet = nil
    sheetProbeTask?.cancel()
    isImporting = true
    importError = nil
    let label = ExternalImportLabel.host(slug)
    importActivity = .make(label: label, completed: 0, total: keys.count)

    var candidates: [String: ReindexCandidate] = [:]
    for key in keys {
      if let candidate = metadataByKey[key]?.instantCandidate {
        candidates[key] = candidate
      }
    }

    let progressPoll = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(80))
        guard let self else { return }
        if case let .importing(completed, total) = self.unreferenced.state {
          self.importActivity = .make(
            label: label, completed: completed, total: total,
            isStopping: self.importActivity?.isStopping ?? false)
        }
      }
    }

    defer {
      progressPoll.cancel()
      isImporting = false
      importActivity = nil
    }

    do {
      let result = try await unreferenced.importNotInLibrarySelection(
        keys: keys,
        instantCandidates: candidates,
        found: snapshot.unreferenced,
        backendSlug: slug,
        includeInstant: includeInstant,
        includeDownloads: includeDownloads)
      if let result, result.refused {
        importError = "The CDN changed the bytes of images Pinax uploaded, so nothing was added."
      }
      await refresh()
      await onImportFinished?()
    } catch {
      importError = UnreferencedObjectsModel.message(for: error)
    }
  }
}
