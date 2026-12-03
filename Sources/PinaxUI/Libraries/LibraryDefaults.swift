import Foundation

/// The preferences that belong to one library rather than to this Mac: what
/// they name — projects, scans, backends — means something else in another
/// library. They stay in `UserDefaults`, under keys of their own.
public struct LibraryDefaults: @unchecked Sendable {
  /// `UserDefaults` is safe to read from any thread.
  private let defaults: UserDefaults
  private let prefix: String

  /// - Parameter scope: names the library; nil means the plain keys that
  ///   versions with a single library used.
  public init(_ defaults: UserDefaults, scope: String? = nil) {
    self.defaults = defaults
    prefix = scope.map { "pinax.library.\($0)." } ?? ""
  }

  var isScoped: Bool { !prefix.isEmpty }

  func object(forKey key: String) -> Any? { defaults.object(forKey: prefix + key) }
  func string(forKey key: String) -> String? { defaults.string(forKey: prefix + key) }
  func data(forKey key: String) -> Data? { defaults.data(forKey: prefix + key) }
  func dictionary(forKey key: String) -> [String: Any]? {
    defaults.dictionary(forKey: prefix + key)
  }
  func set(_ value: Any?, forKey key: String) { defaults.set(value, forKey: prefix + key) }

  // MARK: - The keys

  static let currentProjectKey = "pinax.currentProject"
  static let dropZoneUploadIntoKey = "pinax.dropZone.uploadInto"
  static let optimizeOriginalsBookmarkKey = "pinax.optimize.originalsBookmark"
  /// Followed by a backend's slug.
  static let optimizePrefixKeyPrefix = "pinax.optimize.prefix."
  /// The current project's key in much older versions.
  static let formerProjectKey = "pinax.dropZone.projectSlug"

  /// What the user agreed to when opening this library; see `LibraryConfirmation`.
  static let acceptedLocationKey = "pinax.open.acceptedLocation"
  static let acceptedUpgradeKey = "pinax.open.acceptedUpgrade"

  /// Copies what the plain keys hold into this scope. The plain keys stay,
  /// for a version that only knows them.
  func copyPlainValues() {
    guard isScoped else { return }
    let keys =
      [
        Self.currentProjectKey, Self.dropZoneUploadIntoKey, Self.optimizeOriginalsBookmarkKey,
        AutomaticScanMarks.defaultsKey, CommandApprovalStore.defaultsKey,
      ]
      + defaults.dictionaryRepresentation().keys.filter {
        $0.hasPrefix(Self.optimizePrefixKeyPrefix)
      }
    for key in keys {
      if let value = defaults.object(forKey: key) { set(value, forKey: key) }
    }
    if object(forKey: Self.currentProjectKey) == nil,
      let former = defaults.string(forKey: Self.formerProjectKey)
    {
      set(former, forKey: Self.currentProjectKey)
    }
  }

  /// Forgets everything kept for this library.
  func removeAll() {
    guard isScoped else { return }
    for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
      defaults.removeObject(forKey: key)
    }
  }
}
