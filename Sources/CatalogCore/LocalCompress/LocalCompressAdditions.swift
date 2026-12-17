import Foundation

/// Files whose compressed copies are added to Photos instead of being
/// written to a folder. Each is a temporary copy of a photo that stays in
/// Photos, so there is no original to back up.
public struct LocalCompressAdditions: Sendable {
  public let files: Set<URL>
  /// Whether Photos lets Pinax add to it now.
  public let isAllowed: @Sendable () -> Bool
  /// Adds the copy at the URL as a new photo. The date is when the original
  /// was taken, for a copy that does not say so itself.
  public let add: @Sendable (URL, Date?) async throws -> Void
  /// Moves the file to the folder it is compressed in when it cannot be
  /// added, and returns where it is now.
  public let saveInstead: @Sendable (URL) throws -> URL
  /// The file is no longer needed: its copy was added, or it was skipped.
  public let discard: @Sendable (URL) -> Void

  public init(
    files: Set<URL>, isAllowed: @escaping @Sendable () -> Bool,
    add: @escaping @Sendable (URL, Date?) async throws -> Void,
    saveInstead: @escaping @Sendable (URL) throws -> URL,
    discard: @escaping @Sendable (URL) -> Void
  ) {
    self.files = files
    self.isAllowed = isAllowed
    self.add = add
    self.saveInstead = saveInstead
    self.discard = discard
  }
}
