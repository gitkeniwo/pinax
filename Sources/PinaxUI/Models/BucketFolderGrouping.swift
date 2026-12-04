import AppKit
import CatalogCore
import Foundation

/// Any bucket object or catalog record rendered inside the shared two-column Bucket page.
public protocol BucketObjectItem: Identifiable, Sendable {
  var key: String { get }
  var byteSize: Int64 { get }
  var folderID: String { get }
  var folderLabel: String { get }
  var url: String { get }
}

/// One referencing location for an item displayed on a Bucket report page.
public struct BucketUsageEntry: Equatable, Sendable {
  public let row: UsedInRow
  public let fileURL: URL?

  public init(row: UsedInRow, fileURL: URL?) {
    self.row = row
    self.fileURL = fileURL
  }

  public static func make(
    projectSlug: String,
    sourceReference: String,
    projectSources: [String: [ProjectSource]]
  ) -> BucketUsageEntry {
    let (file, line) = UsageReferenceRow.split(sourceReference)
    let displayPath = UsageSourceFile.displayPath(
      project: projectSlug, path: file, sources: projectSources)
    let fileURL = UsageSourceFile.url(
      project: projectSlug, path: file, sources: projectSources)
    return BucketUsageEntry(
      row: UsedInRow(project: projectSlug, path: displayPath, line: line),
      fileURL: fileURL)
  }
}

/// Multi-selection `Used In` aggregate row: filename + ref count across selected objects.
public struct BucketGroupedUsageRow: Identifiable, Equatable, Sendable {
  public var id: String { "\(row.project)\u{0}\(row.path)" }
  public let row: UsedInRow
  public let count: Int
  public let fileURL: URL?

  public init(row: UsedInRow, count: Int, fileURL: URL?) {
    self.row = row
    self.count = count
    self.fileURL = fileURL
  }
}

/// A folder bucketed by path prefix (`202409/`, `09/`, or `/` for root keys).
public struct BucketFolder<Item: BucketObjectItem & Equatable>: Identifiable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let parentPath: String
  public let groupTitle: String
  public let items: [Item]
  public let totalBytes: Int64

  public init(
    id: String,
    label: String,
    parentPath: String,
    groupTitle: String,
    items: [Item],
    totalBytes: Int64
  ) {
    self.id = id
    self.label = label
    self.parentPath = parentPath
    self.groupTitle = groupTitle
    self.items = items
    self.totalBytes = totalBytes
  }
}

/// A parent-prefix group of folders in the left Bucket folder list (`image-hosting`, `legacy › 2024`).
public struct BucketFolderGroup<Item: BucketObjectItem & Equatable>: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: String
  public let folders: [BucketFolder<Item>]
  public let totalCount: Int
  public let totalBytes: Int64

  public init(id: String, title: String, folders: [BucketFolder<Item>]) {
    self.id = id
    self.title = title
    self.folders = folders
    self.totalCount = folders.reduce(0) { $0 + $1.items.count }
    self.totalBytes = folders.reduce(0) { $0 + $1.totalBytes }
  }
}

public enum BucketFolderSortField: String, CaseIterable, Identifiable, Sendable {
  case name
  case count
  case size

  public var id: String { rawValue }

  public var label: String {
    switch self {
    case .name: return "Name"
    case .count: return "Objects"
    case .size: return "Size"
    }
  }

  public var startsAscending: Bool { self == .name }

  public var directionLabels: (ascending: String, descending: String) {
    switch self {
    case .name: return ("A to Z", "Z to A")
    case .count: return ("Fewest First", "Most First")
    case .size: return ("Smallest First", "Largest First")
    }
  }
}

public struct BucketFolderSort: Equatable, Sendable {
  public var field: BucketFolderSortField
  public var ascending: Bool

  public init(field: BucketFolderSortField, ascending: Bool) {
    self.field = field
    self.ascending = ascending
  }

  public static let standard = BucketFolderSort(field: .name, ascending: true)

  public static func picking(_ field: BucketFolderSortField) -> BucketFolderSort {
    BucketFolderSort(field: field, ascending: field.startsAscending)
  }
}

public struct BucketFolderTree<Item: BucketObjectItem & Equatable>: Equatable, Sendable {
  public let totalCount: Int
  public let totalBytes: Int64
  public let folders: [BucketFolder<Item>]
  public let groups: [BucketFolderGroup<Item>]
  public let itemsByFolderID: [String: [Item]]
}

public enum BucketFolderGrouping {
  public static func directoryParts(for key: String) -> (
    folderID: String, folderLabel: String, parentPath: String
  ) {
    let segments = key.split(separator: "/").map(String.init)
    guard segments.count > 1 else {
      return ("", "/", "")
    }
    let dir = Array(segments.dropLast())
    let folderID = dir.joined(separator: "/")
    let folderLabel = "\(dir.last ?? "")/"
    let parentPath = dir.dropLast().joined(separator: "/")
    return (folderID, folderLabel, parentPath)
  }

  public static func groupTitle(for parentPath: String, bucketName: String) -> String {
    guard !parentPath.isEmpty else {
      return bucketName.isEmpty ? "Bucket" : bucketName
    }
    return parentPath.split(separator: "/").joined(separator: " › ")
  }

  public static func build<Item: BucketObjectItem & Equatable>(
    items: [Item],
    bucketName: String,
    sort: BucketFolderSort = .standard,
    groupByPrefix: Bool = true
  ) -> BucketFolderTree<Item> {
    let sortedItems = items.sorted { lhs, rhs in
      let order = lhs.key.localizedStandardCompare(rhs.key)
      return order == .orderedSame ? lhs.key < rhs.key : order == .orderedAscending
    }

    var groupedItems: [String: [Item]] = [:]
    var folderBytes: [String: Int64] = [:]
    var folderMeta: [String: (label: String, parentPath: String)] = [:]
    var totalBytes: Int64 = 0

    for item in sortedItems {
      let parts = directoryParts(for: item.key)
      groupedItems[parts.folderID, default: []].append(item)
      folderBytes[parts.folderID, default: 0] += item.byteSize
      totalBytes += item.byteSize
      if folderMeta[parts.folderID] == nil {
        folderMeta[parts.folderID] = (parts.folderLabel, parts.parentPath)
      }
    }

    let folders = groupedItems.map { folderID, items in
      let meta = folderMeta[folderID] ?? ("/", "")
      return BucketFolder(
        id: folderID,
        label: meta.label,
        parentPath: meta.parentPath,
        groupTitle: groupTitle(for: meta.parentPath, bucketName: bucketName),
        items: items,
        totalBytes: folderBytes[folderID] ?? 0)
    }.sorted { lhs, rhs in
      precedes(lhs, rhs, sort: sort)
    }

    let groups: [BucketFolderGroup<Item>]
    if groupByPrefix {
      let byParent = Dictionary(grouping: folders, by: \.parentPath)
      groups = byParent.keys.sorted { lhs, rhs in
        if lhs.isEmpty != rhs.isEmpty { return lhs.isEmpty }
        let order = lhs.localizedStandardCompare(rhs)
        return order == .orderedSame ? lhs < rhs : order == .orderedAscending
      }.compactMap { parentPath in
        guard let foldersInGroup = byParent[parentPath] else { return nil }
        let title = groupTitle(for: parentPath, bucketName: bucketName)
        return BucketFolderGroup(id: parentPath, title: title, folders: foldersInGroup)
      }
    } else {
      let title = bucketName.isEmpty ? "Folders" : bucketName
      groups = folders.isEmpty
        ? []
        : [BucketFolderGroup(id: "__all__", title: title, folders: folders)]
    }

    return BucketFolderTree(
      totalCount: sortedItems.count,
      totalBytes: totalBytes,
      folders: folders,
      groups: groups,
      itemsByFolderID: groupedItems)
  }

  private static func precedes<Item: BucketObjectItem & Equatable>(
    _ lhs: BucketFolder<Item>,
    _ rhs: BucketFolder<Item>,
    sort: BucketFolderSort
  ) -> Bool {
    func byName() -> Bool {
      let order = lhs.label.localizedStandardCompare(rhs.label)
      if order != .orderedSame { return order == .orderedAscending }
      return lhs.id < rhs.id
    }
    switch sort.field {
    case .name:
      return sort.ascending ? byName() : !byName()
    case .count:
      if lhs.items.count != rhs.items.count {
        return sort.ascending
          ? lhs.items.count < rhs.items.count : lhs.items.count > rhs.items.count
      }
      return byName()
    case .size:
      if lhs.totalBytes != rhs.totalBytes {
        return sort.ascending ? lhs.totalBytes < rhs.totalBytes : lhs.totalBytes > rhs.totalBytes
      }
      return byName()
    }
  }
}

/// Shared selection, usage-grouping, and formatting helpers for Bucket report models.
public enum BucketBrowserHelpers {
  public static func toolbarSubtitle(for backend: DomainBackend?) -> String {
    guard let backend else { return "No Backend" }
    return backend.bucket.isEmpty ? backend.slug : "\(backend.slug) · \(backend.bucket)"
  }

  public static func displayedItems<Item: BucketObjectItem & Equatable>(
    in tree: BucketFolderTree<Item>?,
    allItems: [Item],
    selectedFolderID: String?
  ) -> [Item] {
    guard let tree else { return [] }
    if let id = selectedFolderID {
      return tree.itemsByFolderID[id] ?? []
    }
    return allItems
  }

  public static func resolvedSelection<Item: BucketObjectItem>(
    selectedIDs: Set<Item.ID>,
    displayed: [Item],
    byID: [Item.ID: Item]
  ) -> [Item] {
    let ordered = displayed.filter { selectedIDs.contains($0.id) }
    if ordered.count == selectedIDs.count { return ordered }
    var extras = ordered
    for id in selectedIDs where !ordered.contains(where: { $0.id == id }) {
      if let item = byID[id] { extras.append(item) }
    }
    return extras
  }

  public static func selectionStatusText<Item: BucketObjectItem>(for items: [Item]) -> String? {
    guard !items.isEmpty else { return nil }
    let bytes = items.reduce(0) { $0 + $1.byteSize }
    return "\(items.count.formatted()) selected · \(PinaxFormat.fileSize(bytes))"
  }

  public static func multiSelectionHeaderSubtitle<Item: BucketObjectItem>(for items: [Item]) -> String {
    let folderIDs = Set(items.map(\.folderID))
    let totalBytes = items.reduce(0) { $0 + $1.byteSize }
    let folderPart: String
    if folderIDs.count == 1, let only = items.first?.folderLabel {
      folderPart = only
    } else {
      folderPart = PinaxFormat.count(folderIDs.count, singular: "folder")
    }
    return "\(folderPart) · \(PinaxFormat.fileSize(totalBytes))"
  }

  public static func groupedUsedIn<Item>(
    for items: [Item],
    usages: (Item) -> [BucketUsageEntry]
  ) -> [BucketGroupedUsageRow] {
    var counts: [String: (row: UsedInRow, count: Int, fileURL: URL?)] = [:]
    for item in items {
      for entry in usages(item) {
        let key = "\(entry.row.project)\u{0}\(entry.row.path)"
        if let existing = counts[key] {
          counts[key] = (existing.row, existing.count + 1, existing.fileURL)
        } else {
          counts[key] = (entry.row, 1, entry.fileURL)
        }
      }
    }
    return counts.values.map {
      BucketGroupedUsageRow(row: $0.row, count: $0.count, fileURL: $0.fileURL)
    }.sorted { lhs, rhs in
      if lhs.count != rhs.count { return lhs.count > rhs.count }
      return lhs.row.title < rhs.row.title
    }
  }

  @MainActor
  public static func clickMode(from event: NSEvent?) -> GalleryModel.SelectionMode {
    let mouse: Set<NSEvent.EventType> = [
      .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
    ]
    let clickCount = event.flatMap { mouse.contains($0.type) ? $0.clickCount : nil } ?? 1
    return GalleryModel.cellClick(clickCount: clickCount, modifiers: event?.modifierFlags ?? []).mode
  }

  public static func applySelection<ID: Hashable>(
    _ targetID: ID,
    mode: GalleryModel.SelectionMode,
    order: [ID],
    selectedIDs: inout Set<ID>,
    anchor: inout ID?,
    cursor: inout ID?
  ) {
    cursor = targetID
    switch mode {
    case .replace:
      selectedIDs = [targetID]
      anchor = targetID
    case .toggle:
      if selectedIDs.contains(targetID) {
        selectedIDs.remove(targetID)
      } else {
        selectedIDs.insert(targetID)
      }
      anchor = targetID
    case .extend:
      guard let anchorID = anchor,
        let from = order.firstIndex(of: anchorID),
        let to = order.firstIndex(of: targetID)
      else {
        selectedIDs = [targetID]
        anchor = targetID
        return
      }
      selectedIDs.formUnion(order[min(from, to)...max(from, to)])
    }
  }
}
