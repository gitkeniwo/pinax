import Foundation

public struct UploadRequest: Sendable {
  public let data: Data
  public let sha256: String
  public let key: String
  public let mime: String
  public let metadata: [String: String]
  public let cacheControl: String?
  /// When true, the PUT sends no `Cache-Control` header instead of falling back
  /// to `S3Uploader.immutableCacheControl`.
  public let omitCacheControl: Bool
  /// Create the object only if the key is free (`If-None-Match: *`); an
  /// occupied key throws `UploaderError.objectAlreadyExists`.
  public let createOnly: Bool
  /// Replace an existing object only if its ETag still matches (`If-Match`); a
  /// mismatch throws `UploaderError.preconditionFailed`. Only `CatalogOptimize`
  /// may pass a non-nil value.
  public let ifMatch: String?

  public init(
    data: Data,
    sha256: String,
    key: String,
    mime: String,
    metadata: [String: String],
    cacheControl: String? = nil,
    omitCacheControl: Bool = false,
    createOnly: Bool = false,
    ifMatch: String? = nil
  ) {
    self.data = data
    self.sha256 = sha256
    self.key = key
    self.mime = mime
    self.metadata = metadata
    self.cacheControl = cacheControl
    self.omitCacheControl = omitCacheControl
    self.createOnly = createOnly
    self.ifMatch = ifMatch
  }
}

public struct UploadResult: Equatable, Sendable {
  public let key: String
  public let etag: String?

  public init(key: String, etag: String?) {
    self.key = key
    self.etag = etag
  }
}

public enum UploaderError: Error, Equatable, CustomStringConvertible {
  /// A create-only upload found an object already at the key (HTTP 412).
  case objectAlreadyExists(key: String)
  /// A conditional overwrite found a different ETag at the key (HTTP 412).
  case preconditionFailed(key: String)
  /// Both `createOnly` and `ifMatch` were set on the same upload request.
  case conflictingPreconditions(key: String)

  public var description: String {
    switch self {
    case let .objectAlreadyExists(key):
      return "An object already exists at \"\(key)\"."
    case let .preconditionFailed(key):
      return "The object at \"\(key)\" changed before it could be replaced."
    case let .conflictingPreconditions(key):
      return "Upload request for \"\(key)\" cannot set both createOnly and ifMatch."
    }
  }
}

public protocol Uploader: Sendable {
  func upload(_ request: UploadRequest) async throws -> UploadResult
  // Normal dedupe trusts the catalog. Phase 9 reindex uses HEAD to inspect remote objects.
  func exists(key: String) async throws -> Bool
  /// What is at `key`, with its `x-amz-meta-sha256`. Asked only after a
  /// create-only upload was refused, to tell a lost response from a clash.
  func head(key: String) async throws -> ObjectPresence
}

extension Uploader {
  /// An uploader that cannot read metadata reports an object of unknown
  /// content, so a refused create-only upload stays a key clash.
  public func head(key: String) async throws -> ObjectPresence {
    try await exists(key: key) ? .present(sha256: nil) : .absent
  }
}
