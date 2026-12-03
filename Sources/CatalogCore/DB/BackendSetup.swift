import Foundation
import GRDB

extension CatalogConfiguration {
  public static let noBackendsMessage =
    "No backends are configured. Add one with: pinax backend add --slug SLUG "
    + "--endpoint URL --bucket NAME --url-prefix URL"

  /// The Keychain entry for a backend's new credentials. Libraries share the
  /// Keychain, so the name is unique rather than made from the slug alone.
  public static func newKeychainReference(forBackend slug: String) -> String {
    let random = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    return "backend.\(slug).\(random)"
  }

  /// The entry older versions used: every library with this slug shares it.
  public static func legacyKeychainReference(forBackend slug: String) -> String {
    "backend.\(slug)"
  }

  /// Whether another library may use the same entry, judged by its name
  /// alone: true for anything `newKeychainReference` did not make. A copied
  /// library shares unique names too; only the caller can know that.
  public static func isLegacyKeychainReference(_ reference: String) -> Bool {
    guard !reference.isEmpty else { return false }
    return reference.range(
      of: #"^backend\..+\.[0-9a-f]{32}$"#, options: .regularExpression) == nil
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
  /// - Parameters:
  ///   - replacingExisting: whether an entry the Keychain already has under
  ///     the new reference may be replaced. Without it such an entry throws
  ///     `CredentialStorageError.alreadyExists` and nothing is changed.
  ///   - newReference: names the entry, from the slug.
  public static func addBackend(
    slug: String,
    connection: BackendConnection,
    credentials: BackendCredentials,
    replacingExisting: Bool = false,
    keychain: any CredentialStorage,
    meta: String = "{}",
    newReference: (String) -> String = newKeychainReference(forBackend:),
    to database: DatabasePool,
    now: Date = Date()
  ) throws -> Backend {
    try BackendValidation.slug(slug)
    let connection = try connection.normalized()
    guard try !backends(in: database).contains(where: { $0.slug == slug }) else {
      throw CatalogConfigurationError.backendAlreadyExists(slug)
    }
    let reference = newReference(slug)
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

  /// Stores the credentials of a backend that is already in the catalog. An
  /// entry that only this backend uses is replaced in place. Otherwise, or
  /// when it has none, a new entry is written and the backend moved to it;
  /// the old one stays for the other libraries. If the catalog cannot be
  /// changed, the new entry is removed again.
  ///
  /// - Parameter isShared: whether another library uses a reference. One with
  ///   an old-format name always counts as shared.
  @discardableResult
  public static func setBackendCredentials(
    slug: String,
    credentials: BackendCredentials,
    isShared: (String) -> Bool = { _ in false },
    keychain: any CredentialStorage,
    newReference: (String) -> String = newKeychainReference(forBackend:),
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> Backend {
    let backend = try backend(slug: slug, in: database)
    let current = backend.keychainRef
    if !current.isEmpty, !isLegacyKeychainReference(current), !isShared(current) {
      try keychain.store(credentials, for: current)
      return backend
    }
    let reference = newReference(slug)
    return try keychain.storing(credentials, for: reference, replacingExisting: false) {
      try replaceKeychainReference(
        slug: slug, from: current, to: reference, in: database, now: now)
    }
  }
}
