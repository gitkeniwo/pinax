import CatalogCore
import Foundation

/// What the inspector says about a Library selection of two or more: the
/// header's count and facts, the thumbnails, the size and format pills, and
/// the Folders list.
public struct LibrarySelectionSummary: Equatable, Sendable {
  /// One storage folder: a backend and the keys' directory in it.
  public struct Folder: Identifiable, Equatable, Sendable {
    public let backend: String
    /// The keys' directory, "" at the bucket's root.
    public let path: String
    public let count: Int

    public var id: String { backend + "\u{0}" + path }

    /// "r2 › 202511"; the backend alone at the root.
    public var title: String {
      ([backend] + path.split(separator: "/").map(String.init)).joined(separator: " › ")
    }
  }

  /// One file kind and how many selected images have it.
  public struct Format: Equatable, Sendable {
    public let name: String
    public let count: Int
  }

  /// The selected rows' ids, in display order.
  public let ids: [Int64]
  public let totalBytes: Int64
  /// By title.
  public let folders: [Folder]
  /// Most first.
  public let formats: [Format]
  /// The JPEGs Optimize can measure; nil when there are none.
  public let optimize: OptimizeScope?

  /// The thumbnail grid's cells: three columns, two rows.
  public static let thumbnailSlots = 6

  public init(rows: [GalleryModel.Row]) {
    ids = rows.map(\.id)
    totalBytes = rows.reduce(0) { $0 + $1.item.asset.byteSize }

    var folderCounts: [String: (backend: String, path: String, count: Int)] = [:]
    for row in rows {
      let backend = row.item.backend.slug
      let path = Self.directory(of: row.item.asset.key)
      folderCounts[backend + "\u{0}" + path, default: (backend, path, 0)].count += 1
    }
    folders = folderCounts.values
      .map { Folder(backend: $0.backend, path: $0.path, count: $0.count) }
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

    var formatCounts: [String: Int] = [:]
    for row in rows { formatCounts[row.formatText, default: 0] += 1 }
    formats = formatCounts
      .map { Format(name: $0.key, count: $0.value) }
      .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }

    optimize = OptimizeScope(rows: rows)
  }

  public var count: Int { ids.count }

  /// "15 Images".
  public var title: String { PinaxFormat.count(count, singular: "Image") }

  /// "3 folders · 8,2 MB".
  public var facts: String {
    "\(PinaxFormat.count(folders.count, singular: "folder")) · \(PinaxFormat.fileSize(totalBytes))"
  }

  /// "11 JPEG · 4 PNG".
  public var formatsText: String {
    formats.map { "\($0.count.formatted()) \($0.name)" }.joined(separator: " · ")
  }

  /// How many thumbnails the grid draws and the "+N" after them: every
  /// image while they fit, else one cell fewer and the rest counted.
  public static func thumbnailLayout(count: Int) -> (shown: Int, more: Int) {
    guard count > thumbnailSlots else { return (count, 0) }
    return (thumbnailSlots - 1, count - (thumbnailSlots - 1))
  }

  /// A key's directory: everything before its last "/", "" at the root.
  static func directory(of key: String) -> String {
    guard let slash = key.lastIndex(of: "/") else { return "" }
    return String(key[..<slash])
  }
}

/// The JPEGs of a selection that Optimize can measure, on one backend.
public struct OptimizeScope: Equatable, Sendable {
  public let backendSlug: String
  /// In display order.
  public let assetIDs: [Int64]

  public var count: Int { assetIDs.count }

  public init(backendSlug: String, assetIDs: [Int64]) {
    self.backendSlug = backendSlug
    self.assetIDs = assetIDs
  }

  /// An image Optimize can work on: a JPEG in the Library (not archived)
  /// stored on an S3-compatible backend.
  public static func isEligible(_ item: CatalogAssetItem) -> Bool {
    item.asset.mime == "image/jpeg" && item.asset.state == AssetState.active.rawValue
      && item.backend.kind == "s3"
  }

  /// One image, when Optimize can work on it.
  public init?(item: CatalogAssetItem) {
    guard Self.isEligible(item), let id = item.asset.id else { return nil }
    self.init(backendSlug: item.backend.slug, assetIDs: [id])
  }

  /// The eligible JPEGs among `rows`. A run covers one backend, so a
  /// selection spread over several takes the one holding the most (the
  /// first seen on a tie). Nil when there is none.
  public init?(rows: [GalleryModel.Row]) {
    var order: [String] = []
    var ids: [String: [Int64]] = [:]
    for row in rows where Self.isEligible(row.item) {
      let slug = row.item.backend.slug
      if ids[slug] == nil { order.append(slug) }
      ids[slug, default: []].append(row.id)
    }
    guard let best = order.max(by: { (ids[$0]?.count ?? 0) < (ids[$1]?.count ?? 0) })
    else { return nil }
    // `max` keeps the last of equals; prefer the first seen.
    let top = ids[best]?.count ?? 0
    let slug = order.first { ids[$0]?.count == top } ?? best
    backendSlug = slug
    assetIDs = ids[slug] ?? []
  }
}

/// The inspector's Used In for a selection: each file that references any
/// of the images, then how many images nothing references.
public struct SelectionUsedIn: Equatable, Sendable {
  public struct File: Identifiable, Equatable, Sendable {
    public let project: String
    /// The source label taken off, as Used In shows it.
    public let path: String
    /// The file's first line referencing a selected image.
    public let line: Int?
    /// Where Open File goes, when Pinax can open it.
    public let url: URL?

    public var id: String { project + "\u{0}" + path }
    public var fileName: String { (path as NSString).lastPathComponent }
  }

  public let files: [File]
  /// Selected images no scanned project references.
  public let unusedCount: Int
  /// No project has finished a scan: nothing is known.
  public let isUnknown: Bool

  /// The card lists at most this many files.
  public static let rowLimit = 8

  public init(usage: LiveUsageSet, selected ids: [Int64]) {
    isUnknown = usage.scannedProjects.isEmpty
    let rows = usage.references.map(UsageReferenceRow.init).sorted(by: UsageReferenceRow.precedes)
    var seen = Set<String>()
    var files: [File] = []
    for row in rows {
      let project = row.reference.projectSlug
      let key = project + "\u{0}" + row.file
      guard seen.insert(key).inserted else { continue }
      files.append(
        File(
          project: project,
          path: UsageSourceFile.displayPath(
            project: project, path: row.file, sources: usage.projectSources),
          line: row.line,
          url: UsageSourceFile.url(
            project: project, path: row.file, sources: usage.projectSources)))
    }
    self.files = files
    let used = Set(usage.references.map(\.assetID))
    unusedCount = ids.filter { !used.contains($0) }.count
  }

  /// The card's last line: "9 images not used in any project".
  public var unusedText: String? {
    guard !isUnknown, unusedCount > 0 else { return nil }
    return "\(PinaxFormat.count(unusedCount, singular: "image")) not used in any project"
  }

  /// "and 3 more" under the listed files.
  public var moreText: String? {
    files.count > Self.rowLimit ? "and \((files.count - Self.rowLimit).formatted()) more" : nil
  }
}

extension GalleryModel {
  /// The anchor the inspector's own Add Tag popover uses: no row has it.
  public static let inspectorEditorAnchor: Row.ID = .min

  /// Two or more Library rows selected on a surface that lists assets.
  public var librarySelectionSummary: LibrarySelectionSummary? {
    guard selectedIDs.count > 1, showsAssetSelection, shownSelection != .externals else {
      return nil
    }
    let rows = selectableRows.filter { selectedIDs.contains($0.id) }
    guard rows.count > 1 else { return nil }
    return LibrarySelectionSummary(rows: rows)
  }

  /// The selected rows themselves, in display order.
  public var selectedRowsInOrder: [Row] {
    selectableRows.filter { selectedIDs.contains($0.id) }
  }

  /// The eligible JPEGs among `ids`, if any.
  func optimizeScope(ids: [Int64]) -> OptimizeScope? {
    let wanted = Set(ids)
    return OptimizeScope(rows: selectableRows.filter { wanted.contains($0.id) })
  }

  /// The menu's Optimize N Images…: a selection only, and only while it
  /// holds a JPEG Optimize can measure.
  func optimizeMenuItems(for target: ContextMenuTarget) -> [ContextMenuItem] {
    guard optimize != nil, case let .selection(ids) = target,
      let scope = optimizeScope(ids: ids), scope.count > 0
    else { return [] }
    return [.optimize(target, count: scope.count)]
  }

  /// The one selected image, when the inspector offers to optimize it:
  /// an active JPEG on an S3-compatible backend, and an Optimize model.
  public var singleOptimizeScope: OptimizeScope? {
    guard optimize != nil, selectedIDs.count <= 1, showsAssetSelection,
      shownSelection != .externals, let details = selectedDetails,
      details.item.asset.id == selectedID
    else { return nil }
    return OptimizeScope(item: details.item)
  }

  /// Optimize replaced an object: the cached copies of the old bytes go,
  /// and when a loaded row or the inspector shows the image, the page
  /// reloads so the new size is shown.
  public func optimizeCommitted(sha256: String) async {
    await forgetCachedImage(sha256: sha256)
    let shown =
      rows.contains { $0.item.asset.sha256 == sha256 }
      || selectedDetails?.item.asset.sha256 == sha256
    if shown { await reload() }
  }

  /// The popover's key for `scope` at the current quality.
  public func optimizeSelectionKey(_ scope: OptimizeScope) -> OptimizeSelectionKey? {
    guard let optimize else { return nil }
    return OptimizeSelectionKey(
      backendSlug: scope.backendSlug, assetIDs: scope.assetIDs, quality: optimize.quality)
  }

  /// Open in Reports and the menu's Optimize N Images…: Reports ▸
  /// Optimize with the selection's JPEGs as its scope.
  public func openInOptimize(_ scope: OptimizeScope) {
    guard let key = optimizeSelectionKey(scope) else { return }
    optimize?.openForSelection(key)
    select(.optimize, in: .reports)
  }

  /// The menu's item: the target's JPEGs, as the item counted them.
  public func openInOptimize(_ target: ContextMenuTarget) {
    guard case let .selection(ids) = target, let scope = optimizeScope(ids: ids) else { return }
    openInOptimize(scope)
  }

  /// Fills `selectionUsedIn` for a selection of two or more; clears it
  /// otherwise. `isCurrent` drops an answer a newer selection replaced.
  func loadSelectionUsedIn(isCurrent: () -> Bool) async {
    guard selectedIDs.count > 1, showsAssetSelection else {
      selectionUsedIn = nil
      return
    }
    let ids = orderedSelection
    guard let usage = try? await catalog.liveUsage(assetIDs: ids), isCurrent() else { return }
    selectionUsedIn = SelectionUsedIn(usage: usage, selected: ids)
  }
}
