import Foundation
import GRDB

/// An object that is already in a backend's bucket, with what the catalog
/// records about it: the columns `UploadPipeline` writes for an upload.
public struct UploadedObject: Codable, Equatable, Sendable {
  public var sha256: String
  public var key: String
  public var byteSize: Int64
  public var width: Int?
  public var height: Int?
  public var mime: String
  public var originalFilename: String
  /// ISO-8601, stored as given.
  public var uploadedAt: String
  /// A JSON object, such as the compression facts of a recompressed copy.
  public var meta: String
  /// The hash of the original file when the object is a recompressed copy.
  public var sourceSHA256: String?

  public init(
    sha256: String,
    key: String,
    byteSize: Int64,
    width: Int? = nil,
    height: Int? = nil,
    mime: String,
    originalFilename: String,
    uploadedAt: String,
    meta: String = "{}",
    sourceSHA256: String? = nil
  ) {
    self.sha256 = sha256
    self.key = key
    self.byteSize = byteSize
    self.width = width
    self.height = height
    self.mime = mime
    self.originalFilename = originalFilename
    self.uploadedAt = uploadedAt
    self.meta = meta
    self.sourceSHA256 = sourceSHA256
  }

  /// The object an existing row describes. A row without a filename takes
  /// its key.
  public init(asset: Asset) {
    self.init(
      sha256: asset.sha256,
      key: asset.key,
      byteSize: asset.byteSize,
      width: asset.width,
      height: asset.height,
      mime: asset.mime,
      originalFilename: asset.originalFilename ?? asset.key,
      uploadedAt: asset.uploadedAt,
      meta: asset.meta,
      sourceSHA256: asset.sourceSHA256)
  }
}

public enum RegisteredUpload: Equatable, Sendable {
  case inserted(assetID: Int64)
  /// The backend already had an asset with this content.
  case existing(assetID: Int64)
}

public enum RegisterUploadError: Error, Equatable, CustomStringConvertible {
  case invalidSHA256(String)
  case emptyKey
  case invalidByteSize(Int64)
  case notAnImage(mime: String)
  case metaNotObject

  public var description: String {
    switch self {
    case let .invalidSHA256(value):
      return "'\(value)' is not a SHA-256 hash of 64 lowercase hex characters."
    case .emptyKey:
      return "The object key is empty."
    case let .invalidByteSize(size):
      return "The object size must be positive; got \(size)."
    case let .notAnImage(mime):
      return "'\(mime)' is not an image content type."
    case .metaNotObject:
      return "The asset metadata is not a JSON object."
    }
  }
}

extension CatalogAssets {
  /// Records an object that something else already uploaded to the backend
  /// `slug`, and links it to `project`. Content the backend already has is
  /// only linked; its row is left as it is. Nothing is requested from the
  /// bucket and no activity is logged.
  ///
  /// Throws `CatalogConfigurationError` for an unknown backend or project,
  /// `ReindexError.keyConflict` when the key holds other content,
  /// `UploadPipelineError.keyTaken` when the key is still waiting to be
  /// deleted, and `RegisterUploadError` for invalid input.
  public static func registerUploaded(
    _ upload: UploadedObject,
    backend slug: String,
    project: String?,
    in database: DatabasePool,
    now: Date = Date()
  ) async throws -> RegisteredUpload {
    try validate(upload)
    let timestamp = ThreadLocalFormatters.internetISO8601String(from: now)
    return try await database.write { db in
      guard let backendID = try Backend.filter(Column("slug") == slug).fetchOne(db)?.id else {
        throw CatalogConfigurationError.backendNotFound(slug)
      }
      var projectID: Int64?
      if let project {
        guard let id = try Project.filter(Column("slug") == project).fetchOne(db)?.id else {
          throw CatalogConfigurationError.projectNotFound(project)
        }
        projectID = id
      }

      let result: RegisteredUpload
      let assetID: Int64
      if let existing =
        try Asset
        .filter(Column("backend_id") == backendID && Column("sha256") == upload.sha256)
        .fetchOne(db)
      {
        assetID = existing.id!
        result = .existing(assetID: assetID)
      } else {
        // Any row at this key now holds other content.
        if try Asset.filter(Column("backend_id") == backendID && Column("key") == upload.key)
          .fetchCount(db) > 0
        {
          throw ReindexError.keyConflict(upload.key)
        }
        if try Bool.fetchOne(
          db,
          sql: "SELECT EXISTS (SELECT 1 FROM pending_deletion WHERE backend_id = ? AND key = ?)",
          arguments: [backendID, upload.key]) == true
        {
          throw UploadPipelineError.keyTaken(upload.key)
        }
        let asset = try Asset(
          sha256: upload.sha256,
          backendID: backendID,
          key: upload.key,
          byteSize: upload.byteSize,
          width: upload.width,
          height: upload.height,
          mime: upload.mime,
          originalFilename: upload.originalFilename,
          meta: upload.meta,
          uploadedAt: upload.uploadedAt,
          createdAt: timestamp,
          updatedAt: timestamp,
          sourceSHA256: upload.sourceSHA256
        ).insertAndFetch(db)
        assetID = asset.id!
        result = .inserted(assetID: assetID)
      }
      if let projectID {
        try db.execute(
          sql:
            "INSERT OR IGNORE INTO asset_project (asset_id, project_id, added_at) VALUES (?, ?, ?)",
          arguments: [assetID, projectID, timestamp])
      }
      return result
    }
  }

  private static func validate(_ upload: UploadedObject) throws {
    let hex = Set("0123456789abcdef".utf8)
    guard upload.sha256.utf8.count == 64, upload.sha256.utf8.allSatisfy(hex.contains) else {
      throw RegisterUploadError.invalidSHA256(upload.sha256)
    }
    guard !upload.key.isEmpty else { throw RegisterUploadError.emptyKey }
    guard upload.byteSize > 0 else {
      throw RegisterUploadError.invalidByteSize(upload.byteSize)
    }
    guard upload.mime.hasPrefix("image/") else {
      throw RegisterUploadError.notAnImage(mime: upload.mime)
    }
    guard
      (try? JSONSerialization.jsonObject(with: Data(upload.meta.utf8))) is [String: Any]
    else {
      throw RegisterUploadError.metaNotObject
    }
  }
}
