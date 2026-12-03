import Foundation

/// Which scan of each project an automatic scan last made, so the Projects
/// page can say so while it is still the latest one. Kept in this machine's
/// preferences for the open library: the catalog does not record who asked for a scan.
public struct AutomaticScanMarks: Sendable {
  /// Project slug → the scan's id.
  static let defaultsKey = "automaticScanIDs"

  private let defaults: LibraryDefaults

  /// - Parameter defaults: the open library's.
  public init(_ defaults: LibraryDefaults) {
    self.defaults = defaults
  }

  public init(defaults: UserDefaults) {
    self.init(LibraryDefaults(defaults))
  }

  public func record(project: String, scanID: Int64) {
    var all = stored
    all[project] = Int(scanID)
    defaults.set(all, forKey: Self.defaultsKey)
  }

  public func scanID(project: String) -> Int64? {
    stored[project].map(Int64.init)
  }

  private var stored: [String: Int] {
    defaults.dictionary(forKey: Self.defaultsKey) as? [String: Int] ?? [:]
  }
}
