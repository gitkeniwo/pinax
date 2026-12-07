import Darwin
import Foundation

public enum CredentialLocation: Sendable, Equatable {
  case keychain, file
}

/// What switching the store does after the credentials have arrived.
public struct CredentialMove: Sendable, Equatable {
  /// Keychain items that were copied to the file but could not be removed.
  public let leftInKeychain: [String]

  public init(leftInKeychain: [String] = []) {
    self.leftInKeychain = leftInKeychain
  }
}

public protocol CredentialLocationSwitching: Sendable {
  var location: CredentialLocation { get }
  @discardableResult
  func move(to location: CredentialLocation) throws -> CredentialMove
}

/// The credentials of the app and the CLI. They are in `credentials.json` in
/// Pinax's Application Support folder when that file exists, and in the
/// Keychain otherwise. The file's presence is the whole setting, so every
/// process agrees without being told; it is looked at on each call, so a
/// running one follows a switch.
public struct CredentialStore: CredentialStorage, CredentialLocationSwitching {
  private let keychain: Keychain
  private let file: CredentialFile

  /// The folder of the default library, whichever library is open: the
  /// Keychain too is shared by all of them.
  public static var defaultDirectory: URL {
    DBLocation.locate(environment: [:]).deletingLastPathComponent()
  }

  public init(
    keychain: Keychain = Keychain(), directory: URL = CredentialStore.defaultDirectory
  ) {
    self.keychain = keychain
    self.file = CredentialFile(
      url: directory.appendingPathComponent(CredentialFile.name, isDirectory: false))
  }

  public var location: CredentialLocation { file.exists ? .file : .keychain }

  public func contains(_ reference: String) throws -> Bool {
    try reading({ try $0.contains(reference) }, isMissing: { !$0 })
  }

  public func load(for reference: String) throws -> BackendCredentials? {
    try reading({ try $0.load(for: reference) }, isMissing: { $0 == nil })
  }

  public func store(_ credentials: BackendCredentials, for reference: String) throws {
    try locked { try storage(location).store(credentials, for: reference) }
  }

  public func delete(for reference: String) throws {
    try locked { try storage(location).delete(for: reference) }
  }

  /// Copies every credential to `destination`, then removes it from where it
  /// was. A failure before the copy is complete leaves things as they were.
  @discardableResult
  public func move(to destination: CredentialLocation) throws -> CredentialMove {
    try locked {
      guard destination != location else { return CredentialMove() }
      switch destination {
      case .file: return try moveToFile()
      case .keychain: return try moveToKeychain()
      }
    }
  }

  private func moveToFile() throws -> CredentialMove {
    var credentials: [String: BackendCredentials] = [:]
    for reference in try keychain.references() {
      credentials[reference] = try keychain.load(for: reference)
    }
    try file.replaceAll(credentials)
    // The file now holds everything and is what is read.
    let left = credentials.keys.sorted().filter {
      (try? keychain.delete(for: $0)) == nil
    }
    return CredentialMove(leftInKeychain: left)
  }

  private func moveToKeychain() throws -> CredentialMove {
    var added: [String] = []
    do {
      for (reference, credentials) in try file.all() {
        let isNew = try !keychain.contains(reference)
        try keychain.store(credentials, for: reference)
        if isNew { added.append(reference) }
      }
      try file.remove()
    } catch {
      // The file stays in use: take back the copies made so far.
      for reference in added { try? keychain.delete(for: reference) }
      throw error
    }
    return CredentialMove()
  }

  private func storage(_ location: CredentialLocation) -> any CredentialStorage {
    switch location {
    case .keychain: return keychain
    case .file: return file
    }
  }

  /// Reads without the lock, which a Keychain prompt could hold for long. A
  /// switch under way can leave the old store empty, so a miss is looked up
  /// again when the store changed meanwhile.
  private func reading<T>(
    _ read: (any CredentialStorage) throws -> T, isMissing: (T) -> Bool
  ) throws -> T {
    let before = location
    let result = try read(storage(before))
    guard isMissing(result), location != before else { return result }
    return try read(storage(location))
  }

  /// One writer at a time, across processes.
  private func locked<T>(_ body: () throws -> T) throws -> T {
    let directory = file.url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appendingPathComponent("credentials.lock").path
    let descriptor = open(path, O_RDWR | O_CREAT, S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else {
      throw CredentialFileError.unwritable(
        path: path, underlying: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
    }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX) == 0 else {
      throw CredentialFileError.unwritable(
        path: path, underlying: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
    }
    return try body()
  }
}
