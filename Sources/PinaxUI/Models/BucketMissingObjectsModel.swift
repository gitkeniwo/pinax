import AppKit
import CatalogCore
import Combine
import Foundation

/// One active library record whose object is gone (`HEAD` 404) from the bucket,
/// rendered in Bucket ▸ Missing Objects.
public struct MissingObjectItem: BucketObjectItem, Equatable, Sendable {
  public var id: Int64 { assetID }
  public let assetID: Int64
  public let key: String
  public let sha256: String
  public let filename: String
  public let folderID: String
  public let folderLabel: String
  public let byteSize: Int64
  public let width: Int?
  public let height: Int?
  public let mime: String
  public let uploadedAtISO: String
  public let uploadedDayText: String
  public let lastSeenAtISO: String?
  public let lastSeenDayText: String?
  public let url: String
  public let usedIn: [BucketUsageEntry]

  public var usedInCount: Int { usedIn.count }
  public var dimensionsText: String? { PinaxFormat.dimensions(width: width, height: height) }

  public init(
    record: MissingAssetRecord,
    projectSources: [String: [ProjectSource]],
    locale: Locale = .current
  ) {
    self.assetID = record.assetID
    self.key = record.key
    self.sha256 = record.sha256
    let parts = BucketFolderGrouping.directoryParts(for: record.key)
    self.folderID = parts.folderID
    self.folderLabel = parts.folderLabel
    let fallbackName = record.key.split(separator: "/").last.map(String.init) ?? record.key
    let nonEmptyOriginal = record.originalFilename.flatMap { $0.isEmpty ? nil : $0 }
    self.filename = nonEmptyOriginal ?? fallbackName
    self.byteSize = record.byteSize
    self.width = record.width
    self.height = record.height
    self.mime = record.mime
    self.uploadedAtISO = record.uploadedAt
    self.uploadedDayText = PinaxFormat.date(record.uploadedAt, style: .day, locale: locale)
    self.lastSeenAtISO = record.lastSeenAt
    self.lastSeenDayText = record.lastSeenAt.map {
      PinaxFormat.date($0, style: .day, locale: locale)
    }
    self.url = record.url
    self.usedIn = record.references.map { ref in
      BucketUsageEntry.make(
        projectSlug: ref.projectSlug,
        sourceReference: ref.sourceReference,
        projectSources: projectSources)
    }
  }
}

/// Confirmation state for archiving missing library records (local catalog only).
public struct MissingArchiveConfirmation: Identifiable, Equatable, Sendable {
  public let id = UUID()
  public let title: String
  public let message: String
  public let confirmLabel: String
  public let assetIDs: [Int64]

  public var count: Int { assetIDs.count }

  public static func make(items: [MissingObjectItem]) -> MissingArchiveConfirmation {
    let count = items.count
    let hasLiveReferences = items.contains { !$0.usedIn.isEmpty }
    let title: String
    let confirmLabel: String
    let message: String
    if count == 1, let only = items.first {
      title = "Archive “\(only.filename)”?"
      confirmLabel = "Archive"
      message = hasLiveReferences
        ? "This record moves to Archived in the library while existing links in your documents remain unchanged. No bucket object is touched."
        : "This record moves to Archived in the library only. No bucket object is touched."
    } else {
      title = "Archive \(count.formatted()) missing records?"
      confirmLabel = "Archive \(count.formatted()) Records"
      message = hasLiveReferences
        ? "These records move to Archived in the library while existing links in your documents remain unchanged. No bucket objects are touched."
        : "These records move to Archived in the library only. No bucket objects are touched."
    }
    return MissingArchiveConfirmation(
      title: title,
      message: message,
      confirmLabel: confirmLabel,
      assetIDs: items.map(\.assetID))
  }
}

/// Model backing Bucket ▸ Missing Objects.
@MainActor
public final class BucketMissingObjectsModel: ObservableObject {
  public struct Snapshot: Equatable, Sendable {
    public let backendSlug: String
    public let bucket: String
    public let urlPrefix: String
    public let checkedCount: Int
    public let unverifiedCount: Int
    public let records: [MissingObjectItem]
    public let itemsByID: [Int64: MissingObjectItem]
    public var tree: BucketFolderTree<MissingObjectItem>
    public var totalBytes: Int64 { tree.totalBytes }
    public let checkedAt: Date

    public static func make(
      listing: MissingObjectsListing,
      backendSlug: String,
      fallbackBucket: String = "",
      sort: BucketFolderSort,
      groupByPrefix: Bool,
      checkedAt: Date = Date(),
      locale: Locale = .current
    ) -> Snapshot {
      let effectiveBucket = listing.bucket.isEmpty ? fallbackBucket : listing.bucket
      let bucketName = effectiveBucket.isEmpty ? backendSlug : effectiveBucket
      let items = listing.records.map { record in
        MissingObjectItem(
          record: record,
          projectSources: listing.projectSources,
          locale: locale)
      }
      let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      let tree = BucketFolderGrouping.build(
        items: items, bucketName: bucketName, sort: sort, groupByPrefix: groupByPrefix)
      return Snapshot(
        backendSlug: backendSlug,
        bucket: effectiveBucket,
        urlPrefix: listing.urlPrefix,
        checkedCount: listing.checkedCount,
        unverifiedCount: listing.unverified.count,
        records: items,
        itemsByID: itemsByID,
        tree: tree,
        checkedAt: checkedAt)
    }

    mutating func rebuildTree(sort: BucketFolderSort, groupByPrefix: Bool) {
      let bucketName = bucket.isEmpty ? backendSlug : bucket
      tree = BucketFolderGrouping.build(
        items: records, bucketName: bucketName, sort: sort, groupByPrefix: groupByPrefix)
    }

    func removing(
      assetIDs: Set<Int64>,
      sort: BucketFolderSort,
      groupByPrefix: Bool
    ) -> Snapshot {
      let remaining = records.filter { !assetIDs.contains($0.assetID) }
      let remainingByID = Dictionary(
        remaining.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      let bucketName = bucket.isEmpty ? backendSlug : bucket
      let rebuiltTree = BucketFolderGrouping.build(
        items: remaining, bucketName: bucketName, sort: sort, groupByPrefix: groupByPrefix)
      return Snapshot(
        backendSlug: backendSlug,
        bucket: bucket,
        urlPrefix: urlPrefix,
        checkedCount: checkedCount,
        unverifiedCount: unverifiedCount,
        records: remaining,
        itemsByID: remainingByID,
        tree: rebuiltTree,
        checkedAt: checkedAt)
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

  public let checker: (any MissingObjectsChecking)?
  public let editor: EditableCatalog?
  public let thumbnails: ThumbnailCache?
  public var onArchiveFinished: (() async -> Void)?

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

  @Published public var selectedIDs: Set<Int64> = []
  @Published public private(set) var selectionAnchor: Int64?
  @Published public private(set) var selectionCursor: Int64?

  @Published public private(set) var isRefreshing = false
  @Published public private(set) var checkProgress: MissingObjectsProgress?
  @Published public private(set) var isArchiving = false
  @Published public private(set) var archiveError: String?
  @Published public var pendingArchive: MissingArchiveConfirmation?

  var now: () -> Date = Date.init
  var currentEvent: () -> NSEvent? = { NSApp.currentEvent }
  private var loadGeneration = 0

  public init(
    checker: (any MissingObjectsChecking)? = nil,
    editor: EditableCatalog? = nil,
    thumbnails: ThumbnailCache? = nil
  ) {
    self.checker = checker
    self.editor = editor
    self.thumbnails = thumbnails
  }

  public var canCheck: Bool { checker != nil }
  public var canArchive: Bool { editor != nil }

  public var activeBackend: DomainBackend? {
    if let slug = selectedBackendSlug, let match = backends.first(where: { $0.slug == slug }) {
      return match
    }
    return backends.first
  }

  public var backendDisplayName: String {
    activeBackend?.slug ?? selectedBackendSlug ?? "bucket"
  }

  public var toolbarSubtitle: String {
    BucketBrowserHelpers.toolbarSubtitle(for: activeBackend)
  }

  public var infoText: String {
    "Library records whose file is gone from \(backendDisplayName). Archive them to clear the list."
  }

  public var emptyMatchTitle: String {
    "Every record has its object in \(backendDisplayName)"
  }

  public var lastSeenRowTitle: String {
    "Last seen in \(backendDisplayName)"
  }

  public func inspectorSubtitle(for item: MissingObjectItem) -> String {
    item.uploadedDayText.isEmpty
      ? "Gone from \(backendDisplayName)"
      : "\(item.uploadedDayText) · gone from \(backendDisplayName)"
  }

  public var currentFolder: BucketFolder<MissingObjectItem>? {
    guard let id = selectedFolderID else { return nil }
    return presentation.snapshot?.tree.folders.first(where: { $0.id == id })
  }

  /// Items shown in the right column for `selectedFolderID` (or all records when `nil`).
  public var displayedObjects: [MissingObjectItem] {
    BucketBrowserHelpers.displayedItems(
      in: presentation.snapshot?.tree,
      allItems: presentation.snapshot?.records ?? [],
      selectedFolderID: selectedFolderID)
  }

  public var selectedItems: [MissingObjectItem] {
    BucketBrowserHelpers.resolvedSelection(
      selectedIDs: selectedIDs,
      displayed: displayedObjects,
      byID: presentation.snapshot?.itemsByID ?? [:])
  }

  public var singleSelectedItem: MissingObjectItem? {
    let items = selectedItems
    return items.count == 1 ? items.first : nil
  }

  public var selectedSingleURL: String? {
    singleSelectedItem?.url
  }

  public var jumpBarFolderLabel: String? {
    guard let snapshot = presentation.snapshot, !snapshot.records.isEmpty else { return nil }
    return currentFolder?.label
  }

  public var jumpBarSelectedName: String? {
    singleSelectedItem?.filename
  }

  public var selectedByteTotal: Int64 {
    selectedItems.reduce(0) { $0 + $1.byteSize }
  }

  public var selectionStatusText: String? {
    BucketBrowserHelpers.selectionStatusText(for: selectedItems)
  }

  public var multiSelectionHeaderSubtitle: String {
    BucketBrowserHelpers.multiSelectionHeaderSubtitle(for: selectedItems)
  }

  public var groupedUsedInForSelection: [BucketGroupedUsageRow] {
    BucketBrowserHelpers.groupedUsedIn(for: selectedItems, usages: \.usedIn)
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
    guard let slug = activeBackend?.slug ?? selectedBackendSlug else {
      presentation = .idle
      return
    }
    let needsLoad: Bool = switch presentation {
    case .idle: true
    case let .loaded(snapshot): snapshot.backendSlug != slug
    case .loading, .failed: false
    }
    if needsLoad {
      await refresh()
    }
  }

  public func refresh() async {
    guard let slug = activeBackend?.slug ?? selectedBackendSlug else {
      presentation = .idle
      return
    }
    selectedBackendSlug = slug
    guard let checker else {
      presentation = .idle
      return
    }
    loadGeneration += 1
    let current = loadGeneration
    isRefreshing = true
    checkProgress = nil
    archiveError = nil
    if presentation.snapshot == nil {
      presentation = .loading
    }
    defer {
      if current == loadGeneration {
        isRefreshing = false
        checkProgress = nil
      }
    }
    do {
      let listing = try await checker.loadMissingListing(backendSlug: slug) { [weak self] progress in
        Task { @MainActor in
          guard let self, current == self.loadGeneration else { return }
          self.checkProgress = progress
        }
      }
      guard current == loadGeneration else { return }
      if listing.cancelled || Task.isCancelled {
        if presentation == .loading { presentation = .idle }
        return
      }
      if listing.records.isEmpty, let firstFailure = listing.unverified.first {
        let bucketName = listing.bucket.isEmpty ? slug : listing.bucket
        let noun = PinaxFormat.count(listing.unverified.count, singular: "record")
        presentation = .failed(
          "Could not verify \(noun) in \(bucketName): \(firstFailure.errorSummary)")
        return
      }
      let snapshot = Snapshot.make(
        listing: listing,
        backendSlug: slug,
        fallbackBucket: activeBackend?.bucket ?? "",
        sort: folderSort,
        groupByPrefix: groupsByPrefix,
        checkedAt: now())
      presentation = .loaded(snapshot)
      reconcileSelectionAfterReload(snapshot: snapshot)
    } catch is CancellationError {
      guard current == loadGeneration else { return }
      if presentation == .loading { presentation = .idle }
    } catch {
      guard current == loadGeneration else { return }
      presentation = .failed(MissingObjectsModel.message(for: error))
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
    let visibleIDs = Set(displayedObjects.map(\.id))
    selectedIDs = selectedIDs.intersection(visibleIDs)
    selectionAnchor = selectedIDs.count == 1 ? selectedIDs.first : nil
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

  public func clickItem(_ item: MissingObjectItem) {
    select(item, mode: BucketBrowserHelpers.clickMode(from: currentEvent()))
  }

  public func select(_ item: MissingObjectItem, mode: GalleryModel.SelectionMode = .replace) {
    BucketBrowserHelpers.applySelection(
      item.id,
      mode: mode,
      order: displayedObjects.map(\.id),
      selectedIDs: &selectedIDs,
      anchor: &selectionAnchor,
      cursor: &selectionCursor)
  }

  public func selectAllInFolder() {
    let all = displayedObjects.map(\.id)
    selectedIDs = Set(all)
    selectionAnchor = all.first
    selectionCursor = all.last
  }

  public func clearSelection() {
    selectedIDs = []
    selectionAnchor = nil
    selectionCursor = nil
  }

  public func copySelectionURLs(to pasteboard: NSPasteboard = .general) {
    let urls = selectedItems.map(\.url)
    guard !urls.isEmpty else { return }
    PasteboardWriter.copy(urls.joined(separator: "\n"), to: pasteboard)
  }

  // MARK: - Archive (Library Only)

  public func requestArchiveDisplayed() {
    let items = displayedObjects
    guard !items.isEmpty, !isArchiving, canArchive else { return }
    pendingArchive = MissingArchiveConfirmation.make(items: items)
  }

  public func requestArchiveSelection() {
    let items = selectedItems
    guard !items.isEmpty, !isArchiving, canArchive else { return }
    pendingArchive = MissingArchiveConfirmation.make(items: items)
  }

  public func requestArchiveItem(_ item: MissingObjectItem) {
    guard !isArchiving, canArchive else { return }
    if selectedIDs.contains(item.id), selectedItems.count > 1 {
      requestArchiveSelection()
    } else {
      selectedIDs = [item.id]
      selectionAnchor = item.id
      selectionCursor = item.id
      pendingArchive = MissingArchiveConfirmation.make(items: [item])
    }
  }

  public func cancelArchive() {
    pendingArchive = nil
  }

  public func confirmArchive(_ confirmation: MissingArchiveConfirmation) async {
    pendingArchive = nil
    guard let editor, !confirmation.assetIDs.isEmpty, !isArchiving else { return }
    isArchiving = true
    archiveError = nil
    defer { isArchiving = false }
    do {
      try await editor.setState(.archived, forAssetIDs: confirmation.assetIDs)
      if case let .loaded(snapshot) = presentation {
        let updated = snapshot.removing(
          assetIDs: Set(confirmation.assetIDs),
          sort: folderSort,
          groupByPrefix: groupsByPrefix)
        presentation = .loaded(updated)
        reconcileSelectionAfterReload(snapshot: updated)
      }
      await onArchiveFinished?()
    } catch {
      archiveError = MissingObjectsModel.message(for: error)
    }
  }

  public func setSnapshotForTesting(
    _ listing: MissingObjectsListing,
    backendSlug: String,
    checkedAt: Date? = nil,
    locale: Locale = .current
  ) {
    selectedBackendSlug = backendSlug
    presentation = .loaded(
      Snapshot.make(
        listing: listing,
        backendSlug: backendSlug,
        fallbackBucket: activeBackend?.bucket ?? listing.bucket,
        sort: folderSort,
        groupByPrefix: groupsByPrefix,
        checkedAt: checkedAt ?? now(),
        locale: locale))
  }

  // MARK: - Private helpers

  private func resetPerBackendState() {
    selectedFolderID = nil
    selectedIDs = []
    selectionAnchor = nil
    selectionCursor = nil
    pendingArchive = nil
    archiveError = nil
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
    let remainingIDs = Set(snapshot.itemsByID.keys)
    selectedIDs = selectedIDs.intersection(remainingIDs)
    if let anchor = selectionAnchor, !remainingIDs.contains(anchor) {
      selectionAnchor = selectedIDs.count == 1 ? selectedIDs.first : nil
    }
    if let cursor = selectionCursor, !remainingIDs.contains(cursor) {
      selectionCursor = selectionAnchor
    }
  }
}
