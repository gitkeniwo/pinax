import Darwin
import Foundation

public enum CredentialFileError: Error, LocalizedError, CustomStringConvertible {
  case unreadable(path: String, underlying: any Error)
  case unwritable(path: String, underlying: any Error)

  public var description: String {
    switch self {
    case let .unreadable(path, underlying):
      return "The credentials file '\(path)' could not be read: \(underlying.localizedDescription)"
    case let .unwritable(path, underlying):
      return "The credentials file '\(path)' could not be written: \(underlying.localizedDescription)"
    }
  }

  public var errorDescription: String? { description }
}

/// Backend credentials in one JSON file only its owner can read (`0600`).
/// Every write replaces the file atomically. Callers that change it while
/// other processes may too go through `CredentialStore`, which locks.
public struct CredentialFile: CredentialStorage {
  public static let name = "credentials.json"

  private struct Contents: Codable {
    var version = 1
    var credentials: [String: BackendCredentials] = [:]
  }

  public let url: URL

  public init(url: URL) {
    self.url = url
  }

  public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

  public func contains(_ reference: String) throws -> Bool {
    try read().credentials[reference] != nil
  }

  public func load(for reference: String) throws -> BackendCredentials? {
    try read().credentials[reference]
  }

  public func store(_ credentials: BackendCredentials, for reference: String) throws {
    var contents = try read()
    contents.credentials[reference] = credentials
    try write(contents)
  }

  public func delete(for reference: String) throws {
    var contents = try read()
    guard contents.credentials.removeValue(forKey: reference) != nil else { return }
    try write(contents)
  }

  /// Everything in the file; nothing when there is no file.
  func all() throws -> [String: BackendCredentials] {
    try read().credentials
  }

  /// Writes the file with exactly these entries.
  func replaceAll(_ credentials: [String: BackendCredentials]) throws {
    try write(Contents(credentials: credentials))
  }

  func remove() throws {
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      throw CredentialFileError.unwritable(path: url.path, underlying: error)
    }
  }

  private func read() throws -> Contents {
    do {
      return try JSONDecoder().decode(Contents.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return Contents()
    } catch {
      throw CredentialFileError.unreadable(path: url.path, underlying: error)
    }
  }

  /// A new `0600` file beside the old one, renamed over it: the secrets are
  /// never in a file others can read, and a failed write leaves the old one.
  private func write(_ contents: Contents) throws {
    let temporary = url.deletingLastPathComponent()
      .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(contents)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
      guard descriptor >= 0 else { throw Self.posixError() }
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      // The umask may have taken bits off the mode `open` was given.
      guard fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else { throw Self.posixError() }
      try handle.write(contentsOf: data)
      try handle.synchronize()
      try handle.close()
      guard rename(temporary.path, url.path) == 0 else { throw Self.posixError() }
    } catch {
      unlink(temporary.path)
      throw CredentialFileError.unwritable(path: url.path, underlying: error)
    }
  }

  private static func posixError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
