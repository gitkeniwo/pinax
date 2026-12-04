import AppKit
import CatalogCore
import Foundation

extension GalleryModel {
  /// Model-level context menu actions for Storage tree rows (backends and key prefixes).
  public enum StorageContextMenuItem: Identifiable, Equatable, Sendable {
    case optimizeImages(backend: String, prefix: String)
    case checkPublicLink(backend: String)
    case copyFolderURL(backend: String, prefix: String)
    case copyBaseURL(backend: String)
    case selectAllInFolder(backend: String, prefix: String)
    case selectAllInBackend(backend: String)
    case backendSettings(backend: String)

    public var id: String {
      switch self {
      case .optimizeImages: return "optimizeImages"
      case .checkPublicLink: return "checkPublicLink"
      case .copyFolderURL: return "copyFolderURL"
      case .copyBaseURL: return "copyBaseURL"
      case .selectAllInFolder: return "selectAllInFolder"
      case .selectAllInBackend: return "selectAllInBackend"
      case .backendSettings: return "backendSettings"
      }
    }

    public var title: String {
      switch self {
      case .optimizeImages: return "Optimize Images…"
      case .checkPublicLink: return "Check Public Link"
      case .copyFolderURL: return "Copy Folder URL"
      case .copyBaseURL: return "Copy Base URL"
      case .selectAllInFolder: return "Select All in Folder"
      case .selectAllInBackend: return "Select All in Backend"
      case .backendSettings: return "Backend Settings…"
      }
    }
  }

  /// Context menu items for a sidebar Storage row; empty for non-Storage rows.
  public func storageContextMenuItems(for selection: SidebarSelection) -> [StorageContextMenuItem] {
    switch selection {
    case let .keyPrefix(prefix, backend):
      return [
        .optimizeImages(backend: backend, prefix: prefix),
        .copyFolderURL(backend: backend, prefix: prefix),
        .selectAllInFolder(backend: backend, prefix: prefix),
      ]
    case let .backend(slug):
      var items: [StorageContextMenuItem] = [
        .optimizeImages(backend: slug, prefix: ""),
      ]
      if linkHealth != nil {
        items.append(.checkPublicLink(backend: slug))
      }
      items.append(contentsOf: [
        .copyBaseURL(backend: slug),
        .selectAllInBackend(backend: slug),
        .backendSettings(backend: slug),
      ])
      return items
    default:
      return []
    }
  }

  public func baseURL(forBackend slug: String) -> String? {
    guard let backend = domainBackends.first(where: { $0.slug == slug }) else { return nil }
    let value = URLResolver.baseURL(urlPrefix: backend.current)
    return value.isEmpty ? nil : value
  }

  public func folderURL(prefix: String, backend slug: String) -> String? {
    guard let backend = domainBackends.first(where: { $0.slug == slug }) else { return nil }
    let value = URLResolver.folderURL(prefix: prefix, urlPrefix: backend.current)
    return value.isEmpty ? nil : value
  }

  public func optimizeFromStorage(backend slug: String, prefix: String) {
    optimize?.openFromStorage(backendSlug: slug, prefix: prefix)
    select(.optimize, in: .reports)
  }

  public func copyBaseURL(backend slug: String, to pasteboard: NSPasteboard = .general) {
    guard let url = baseURL(forBackend: slug) else { return }
    PasteboardWriter.copy(url, to: pasteboard)
  }

  public func copyFolderURL(prefix: String, backend slug: String, to pasteboard: NSPasteboard = .general) {
    guard let url = folderURL(prefix: prefix, backend: slug) else { return }
    PasteboardWriter.copy(url, to: pasteboard)
  }

  public func checkPublicLink(backend slug: String) async {
    guard let linkHealth else { return }
    if domainBackends.isEmpty {
      await refreshDomainBackends()
    }
    guard let backend = domainBackends.first(where: { $0.slug == slug }) else { return }
    await linkHealth.checkBackend(
      slug: backend.slug,
      bucket: backend.bucket,
      urlPrefix: backend.current)
  }

  public func selectAllInFolder(prefix: String, backend: String) async {
    await selectAllLoadedRows(in: .keyPrefix(prefix, backend: backend))
  }

  public func selectAllInBackend(_ slug: String) async {
    await selectAllLoadedRows(in: .backend(slug))
  }

  private func selectAllLoadedRows(in target: SidebarSelection) async {
    pendingSelectAllSelection = target
    if navigator != .library || sidebarSelection != target {
      select(target, in: .library)
    }
    await reload()
    if shownSelection == target, pendingSelectAllSelection == target {
      pendingSelectAllSelection = nil
      selectAllLoaded()
    }
  }
}
