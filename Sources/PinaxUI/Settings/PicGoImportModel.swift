import AppKit
import CatalogCore
import Foundation
import GRDB

public protocol PicGoGalleryImporting: Sendable {
  func run(
    source: URL,
    backendSlug: String,
    dryRun: Bool,
    recordRun: Bool,
    onProgress: (@Sendable (PicGoImportProgress) -> Void)?
  ) async throws -> PicGoImportResult
}

extension PicGoGalleryImporting {
  public func run(
    source: URL,
    backendSlug: String,
    dryRun: Bool
  ) async throws -> PicGoImportResult {
    try await run(
      source: source, backendSlug: backendSlug, dryRun: dryRun, recordRun: true, onProgress: nil)
  }
}

public struct CatalogPicGoGalleryImporter: PicGoGalleryImporting {
  private let database: DatabasePool
  private let fetcher: any PublicObjectFetching

  public init(
    database: DatabasePool,
    fetcher: any PublicObjectFetching = URLSessionPublicObjectFetcher()
  ) {
    self.database = database
    self.fetcher = fetcher
  }

  public func run(
    source: URL,
    backendSlug: String,
    dryRun: Bool,
    recordRun: Bool = true,
    onProgress: (@Sendable (PicGoImportProgress) -> Void)? = nil
  ) async throws -> PicGoImportResult {
    let database = database
    let (records, backend) = try await Task.detached {
      (
        try PicGoGallery.records(contentsOf: source),
        try CatalogConfiguration.backend(slug: backendSlug, in: database)
      )
    }.value
    return try await PicGoGalleryImporter.importGallery(
      records: records,
      backend: backend,
      in: database,
      fetcher: fetcher,
      dryRun: dryRun,
      recordRun: recordRun,
      onProgress: onProgress)
  }
}

public enum PicGoGalleryOpenPanel {
  public static let defaultSource = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/picgo/picgo.db")

  @MainActor
  public static func choose(currentSource: URL) -> URL? {
    let panel = NSOpenPanel()
    panel.title = "Choose PicGo Gallery"
    panel.message = "Choose PicGo's gallery database."
    panel.prompt = "Choose"
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = currentSource.deletingLastPathComponent()
    panel.nameFieldStringValue = currentSource.lastPathComponent
    return panel.runModal() == .OK ? panel.url : nil
  }
}
