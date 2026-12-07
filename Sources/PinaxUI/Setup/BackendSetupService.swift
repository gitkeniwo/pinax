import CatalogCore
import Foundation
import GRDB

/// What the backend form reads and writes: the catalog, the Keychain and the
/// connection check, so a test can stand in for each.
public protocol BackendSetupServing: Sendable {
  func backendSlugs() async throws -> [String]
  func check(
    _ connection: BackendConnection, credentials: BackendCredentials,
    progress: @escaping @Sendable ([BackendCheckResult]) async -> Void
  ) async throws -> BackendCheckReport
  func addBackend(
    slug: String, connection: BackendConnection, credentials: BackendCredentials,
    meta: String
  ) async throws
}

public struct CatalogBackendSetupService: BackendSetupServing {
  private let database: DatabasePool
  private let keychain: any CredentialStorage
  private let connectionCheck: BackendConnectionCheck

  public init(
    database: DatabasePool, keychain: any CredentialStorage = CredentialStore(),
    connectionCheck: BackendConnectionCheck = BackendConnectionCheck()
  ) {
    self.database = database
    self.keychain = keychain
    self.connectionCheck = connectionCheck
  }

  public func backendSlugs() async throws -> [String] {
    let database = database
    return try await Task.detached {
      try CatalogConfiguration.backends(in: database).map(\.slug)
    }.value
  }

  public func check(
    _ connection: BackendConnection, credentials: BackendCredentials,
    progress: @escaping @Sendable ([BackendCheckResult]) async -> Void
  ) async throws -> BackendCheckReport {
    try await connectionCheck.run(connection, credentials: credentials, progress: progress)
  }

  public func addBackend(
    slug: String, connection: BackendConnection, credentials: BackendCredentials,
    meta: String
  ) async throws {
    let database = database
    let keychain = keychain
    try await Task.detached {
      _ = try CatalogConfiguration.addBackend(
        slug: slug, connection: connection, credentials: credentials,
        keychain: keychain, meta: meta, to: database)
    }.value
  }
}
