import Foundation
import GRDB

extension CatalogConfiguration {
  public static let noBackendsMessage =
    "No backends are configured. Add one with: pinax backend add --slug SLUG "
    + "--endpoint URL --bucket NAME --url-prefix URL"

  /// The Keychain entry of a backend's credentials.
  public static func keychainReference(forBackend slug: String) -> String {
    "backend.\(slug)"
  }

  /// A slug for a new backend on `bucket` that no backend in the catalog has.
  public static func suggestedBackendSlug(
    forBucket bucket: String, in database: DatabasePool
  ) throws -> String {
    BackendValidation.suggestedSlug(
      forBucket: bucket, existing: try backends(in: database).map(\.slug))
  }

  /// Adds a backend together with its credentials: both are saved, or
  /// neither is and the Keychain is as it was.
  ///
  /// - Parameter replacingExisting: whether the user agreed to replace an
  ///   entry the Keychain already has. Without it such an entry throws
  ///   `CredentialStorageError.alreadyExists` and nothing is changed, so a
  ///   caller can ask and call again.
  public static func addBackend(
    slug: String,
    connection: BackendConnection,
    credentials: BackendCredentials,
    replacingExisting: Bool = false,
    keychain: any CredentialStorage,
    meta: String = "{}",
    to database: DatabasePool,
    now: Date = Date()
  ) throws -> Backend {
    try BackendValidation.slug(slug)
    let connection = try connection.normalized()
    guard try !backends(in: database).contains(where: { $0.slug == slug }) else {
      throw CatalogConfigurationError.backendAlreadyExists(slug)
    }
    let reference = keychainReference(forBackend: slug)
    return try keychain.storing(
      credentials, for: reference, replacingExisting: replacingExisting
    ) {
      try addBackend(
        slug: slug,
        endpoint: connection.endpoint,
        bucket: connection.bucket,
        region: connection.region,
        urlPrefix: connection.urlPrefix,
        keychainReference: reference,
        meta: meta,
        to: database,
        now: now)
    }
  }

  /// Stores the credentials of a backend that is already in the catalog. Its
  /// own entry is replaced without `replacingExisting`: that is what changing
  /// a backend's credentials means. One it does not refer to yet is not.
  @discardableResult
  public static func setBackendCredentials(
    slug: String,
    credentials: BackendCredentials,
    replacingExisting: Bool = false,
    keychain: any CredentialStorage,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> Backend {
    let backend = try backend(slug: slug, in: database)
    guard backend.keychainRef.isEmpty else {
      try keychain.store(credentials, for: backend.keychainRef)
      return backend
    }
    let reference = keychainReference(forBackend: slug)
    return try keychain.storing(
      credentials, for: reference, replacingExisting: replacingExisting
    ) {
      try attachKeychainReference(slug: slug, reference: reference, in: database, now: now)
    }
  }
}
