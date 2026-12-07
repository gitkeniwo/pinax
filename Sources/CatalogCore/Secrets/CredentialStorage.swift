import Foundation

/// Where backend credentials are kept: the Keychain, a file, or a stand-in in
/// tests.
public protocol CredentialStorage: Sendable {
  /// Whether there is an entry, without reading its secret.
  func contains(_ reference: String) throws -> Bool
  func load(for reference: String) throws -> BackendCredentials?
  func store(_ credentials: BackendCredentials, for reference: String) throws
  func delete(for reference: String) throws
}

extension Keychain: CredentialStorage {}

public enum CredentialStorageError: Error, LocalizedError, CustomStringConvertible {
  /// Every library on this Mac shares the stored credentials, so the entry can belong
  /// to another one. Nothing was changed.
  case alreadyExists(reference: String)
  /// The entry could not be put back if needed, so it was not replaced.
  case existingUnreadable(reference: String, underlying: any Error)
  /// The catalog could not be changed, and neither could the credentials be put
  /// back as it was.
  case rollbackFailed(reference: String, cause: any Error, underlying: any Error)

  public var description: String {
    switch self {
    case let .alreadyExists(reference):
      return "There are already stored credentials for '\(reference)', "
        + "possibly used by another Pinax library."
    case let .existingUnreadable(reference, underlying):
      return "The stored credentials '\(reference)' exist but could not be read, "
        + "so nothing was changed: \(underlying)"
    case let .rollbackFailed(reference, cause, underlying):
      return "\(cause)\nThe stored credentials '\(reference)' were changed and could not be "
        + "put back: \(underlying)"
    }
  }

  public var errorDescription: String? { description }
}

extension CredentialStorage {
  /// Stores `credentials`, then runs `body`; if it throws, the entry is as it
  /// was before.
  func storing<T>(
    _ credentials: BackendCredentials, for reference: String, replacingExisting: Bool,
    then body: () throws -> T
  ) throws -> T {
    var previous: BackendCredentials?
    if try contains(reference) {
      guard replacingExisting else {
        throw CredentialStorageError.alreadyExists(reference: reference)
      }
      do {
        previous = try load(for: reference)
      } catch {
        throw CredentialStorageError.existingUnreadable(reference: reference, underlying: error)
      }
    }
    try store(credentials, for: reference)
    do {
      return try body()
    } catch {
      do {
        if let previous {
          try store(previous, for: reference)
        } else {
          try delete(for: reference)
        }
      } catch let rollback {
        throw CredentialStorageError.rollbackFailed(
          reference: reference, cause: error, underlying: rollback)
      }
      throw error
    }
  }
}
