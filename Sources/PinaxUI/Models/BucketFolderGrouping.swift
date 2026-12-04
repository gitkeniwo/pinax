import Foundation

/// Any bucket object or catalog record rendered inside the shared two-column Bucket page.
public protocol BucketObjectItem: Identifiable, Sendable {
  var key: String { get }
  var byteSize: Int64 { get }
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
