import Foundation
import GRDB

public enum DatabaseLocationError: Error, Equatable, LocalizedError {
  case unsafePath(String)

  public var errorDescription: String? {
    switch self {
    case .unsafePath(let problem):
      return "FATAL: \(problem). Pinax refuses to open this database."
    }
  }
}

public enum DBLocation {
  public static func locate(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    if let configuredPath = environment["PINAX_DB"], !configuredPath.isEmpty {
      let expandedPath = (configuredPath as NSString).expandingTildeInPath
      return URL(fileURLWithPath: expandedPath).standardizedFileURL
    }
    return
      homeDirectory
      .appendingPathComponent(
        "Library/Application Support/tech.gitkeniwo.pinax", isDirectory: true
      )
      .appendingPathComponent("catalog.sqlite", isDirectory: false)
  }

  /// The absolute path of an open catalog.
  public static func path(of database: DatabasePool) -> String {
    URL(fileURLWithPath: database.path).standardizedFileURL.path
  }

  /// Names a library in folders that all libraries share: the SHA-256 of its
  /// database's path, the same however symbolic links lead there and whether
  /// or not the database exists yet.
  public static func pathHash(of databasePath: String) -> String {
    Hashing.sha256(of: Data(realPath(of: databasePath).utf8))
  }

  private static func realPath(of path: String) -> String {
    if let real = realpath(path, nil) {
      defer { free(real) }
      return String(cString: real)
    }
    let url = URL(fileURLWithPath: path).standardizedFileURL
    guard url.path != "/" else { return "/" }
    let parent = realPath(of: url.deletingLastPathComponent().path)
    return (parent as NSString).appendingPathComponent(url.lastPathComponent)
  }

  public static func resolve(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    fileManager: FileManager = .default
  ) throws -> URL {
    let databaseURL = locate(environment: environment, homeDirectory: homeDirectory)
    try DatabasePathSafety.refuseNewDatabase(
      at: databaseURL,
      homeDirectory: homeDirectory,
      fileManager: fileManager
    )
    try fileManager.createDirectory(
      at: databaseURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    return databaseURL
  }
}
