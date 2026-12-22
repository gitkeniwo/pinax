import Foundation

extension FileManager {
  /// The current user's home folder; on iOS, the app's own container, because
  /// `homeDirectoryForCurrentUser` is unavailable there.
  public var userHomeDirectory: URL {
    #if os(macOS)
      return homeDirectoryForCurrentUser
    #else
      return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    #endif
  }
}
