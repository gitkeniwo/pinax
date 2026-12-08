import CatalogCore
import Foundation

/// A library this Mac knows. The database itself says nothing about it, so a
/// copy at another path is another library.
public struct Library: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public internal(set) var name: String
  /// The catalog file, not its folder.
  public internal(set) var path: String
  var bookmark: Data?
  public internal(set) var lastOpened: Date?

  public var catalogURL: URL { URL(fileURLWithPath: path) }
}

public enum LibraryLocation: Equatable, Sendable {
  /// Where the list says.
  case found(URL)
  /// Not there, but the bookmark leads here. Nothing uses the new place
  /// until `relocate` is called, after asking.
  case moved(URL)
  case missing
}

public enum LibraryListError: Error, Equatable, LocalizedError {
  /// The stored list is not one this version understands; it is left alone.
  case unreadable
  case notListed
  case emptyName
  /// Another library in the list is at that path.
  case pathInUse(name: String)
  case isCurrent
  /// Libraries are listed, but none was ever opened or chosen.
  case noCurrent

  public var errorDescription: String? {
    switch self {
    case .unreadable: "The list of libraries can't be read."
    case .notListed: "The library is no longer in the list."
    case .emptyName: "A library needs a name."
    case let .pathInUse(name): "“\(name)” is already at that place."
    case .isCurrent: "The current library can't be removed from the list."
    case .noCurrent: "No library has been chosen yet."
    }
  }
}

/// Makes and follows bookmarks to catalog files.
public struct LibraryBookmarks: Sendable {
  public let create: @Sendable (URL) throws -> Data
  public let resolve: @Sendable (Data) throws -> URL

  public init(
    create: @escaping @Sendable (URL) throws -> Data = { try $0.bookmarkData() },
    resolve: @escaping @Sendable (Data) throws -> URL = {
      var isStale = false
      // Looking for a library must not mount a disk or ask for a password.
      return try URL(
        resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting],
        bookmarkDataIsStale: &isStale)
    }
  ) {
    self.create = create
    self.resolve = resolve
  }
}

/// The library this process works on and where its preferences are.
public struct LibrarySession: Sendable {
  enum Origin: Equatable, Sendable {
    case environment
    /// On the list, or the default one after everything was removed from it.
    case listed
    /// The default library, and nothing was ever listed: a first launch, or
    /// the first one with a list. Only now may a missing one be created.
    case firstLaunch
    /// The list does not say what to open, so nothing is opened.
    case unknown(LibraryListError)
  }

  public let list: LibraryList
  public let catalogURL: URL
  /// nil when `PINAX_DB` named the library: it is neither listed nor current.
  public let libraryID: UUID?
  public let preferences: LibraryDefaults
  let origin: Origin

  public var isSetByEnvironment: Bool { libraryID == nil }

  /// The list did not say what to open.
  var isUnknown: Bool {
    if case .unknown = origin { true } else { false }
  }
}

/// The libraries this Mac knows and which one is current, kept in the app's
/// preferences. It never opens a catalog.
public struct LibraryList: @unchecked Sendable {
  static let librariesKey = "pinax.libraries"
  static let currentKey = "pinax.libraries.current"
  static let newLibraryFolderKey = "pinax.libraries.newLibraryFolder"
  /// The default library's ID, written once the plain preferences have been
  /// copied to it. It outlives the list entry, so they are not copied again.
  static let defaultIDKey = "pinax.libraries.defaultID"

  private final class Cache: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var libraries: [Library]?
    private(set) var decodeCount = 0

    func get(matching rawData: Data) -> [Library]? {
      lock.withLock {
        guard data == rawData else { return nil }
        return libraries
      }
    }

    func set(_ libraries: [Library], for rawData: Data) {
      lock.withLock {
        self.data = rawData
        self.libraries = libraries
      }
    }

    func recordDecode() {
      lock.withLock { decodeCount += 1 }
    }

    func clear() {
      lock.withLock {
        data = nil
        libraries = nil
      }
    }

    var currentDecodeCount: Int { lock.withLock { decodeCount } }
  }

  /// `UserDefaults` is safe to read from any thread.
  private let defaults: UserDefaults
  /// Where the library is that needs no `PINAX_DB`.
  public let defaultCatalogURL: URL
  private let bookmarks: LibraryBookmarks
  private let cache = Cache()

  var decodeCount: Int { cache.currentDecodeCount }

  public init(
    defaults: UserDefaults = .standard,
    defaultCatalogURL: URL = DBLocation.locate(environment: [:]),
    bookmarks: LibraryBookmarks = LibraryBookmarks()
  ) {
    self.defaults = defaults
    self.defaultCatalogURL = defaultCatalogURL
    self.bookmarks = bookmarks
  }

  // MARK: - Reading

  /// Default first, the rest by name.
  public func libraries() throws -> [Library] {
    guard let stored = defaults.object(forKey: Self.librariesKey) else {
      cache.clear()
      return []
    }
    guard let data = stored as? Data else { throw LibraryListError.unreadable }
    if let cached = cache.get(matching: data) {
      return cached
    }
    guard let decoded = try? PropertyListDecoder().decode([Library].self, from: data) else {
      throw LibraryListError.unreadable
    }
    cache.recordDecode()
    let sorted = sortLibraries(decoded)
    cache.set(sorted, for: data)
    return sorted
  }

  private func sortLibraries(_ libraries: [Library]) -> [Library] {
    libraries.sorted { a, b in
      let (aIsDefault, bIsDefault) = (isDefault(a), isDefault(b))
      guard aIsDefault == bIsDefault else { return aIsDefault }
      let order = a.name.localizedStandardCompare(b.name)
      return order == .orderedSame ? a.path < b.path : order == .orderedAscending
    }
  }

  public var current: Library? {
    let id = currentID
    return (try? libraries())?.first { $0.id.uuidString == id }
  }

  /// As stored, whether or not it is listed.
  var currentID: String? { defaults.string(forKey: Self.currentKey) }

  public func isDefault(_ library: Library) -> Bool {
    Self.isSamePath(library.path, defaultCatalogURL.path)
  }

  public func location(of library: Library) -> LibraryLocation {
    if Self.isFile(library.path) { return .found(library.catalogURL) }
    guard let bookmark = library.bookmark,
      let url = try? bookmarks.resolve(bookmark).standardizedFileURL,
      Self.isFile(url.path),
      !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }),
      let libraries = try? libraries(),
      !libraries.contains(where: { $0.id != library.id && Self.isSamePath($0.path, url.path) })
    else { return .missing }
    return .moved(url)
  }

  // MARK: - Changing

  /// Adds the library at `catalogURL`, or returns it if it is listed already.
  /// The name is its folder's unless given.
  @discardableResult
  public func register(_ catalogURL: URL, name: String? = nil) throws -> Library {
    var libraries = try libraries()
    let url = catalogURL.standardizedFileURL
    if let listed = libraries.first(where: { Self.isSamePath($0.path, url.path) }) { return listed }
    let isDefault = Self.isSamePath(url.path, defaultCatalogURL.path)
    let library = Library(
      id: isDefault ? defaultLibraryID() : UUID(),
      name: name ?? (isDefault ? "Default" : url.deletingLastPathComponent().lastPathComponent),
      path: url.path, bookmark: try? bookmarks.create(url))
    libraries.append(library)
    try store(libraries)
    return library
  }

  /// Changes only the name shown.
  public func rename(_ id: UUID, to name: String) throws {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw LibraryListError.emptyName }
    try update(id) { $0.name = name }
  }

  /// Records where a library is now, which the user must have confirmed. It
  /// stays the same library, with its preferences.
  public func relocate(_ id: UUID, to catalogURL: URL) throws {
    let url = catalogURL.standardizedFileURL
    if let other = try libraries().first(where: {
      $0.id != id && Self.isSamePath($0.path, url.path)
    }) {
      throw LibraryListError.pathInUse(name: other.name)
    }
    try update(id) {
      $0.path = url.path
      $0.bookmark = try? bookmarks.create(url)
    }
  }

  /// Forgets a library and its preferences; its files stay. Listed again, it
  /// starts with no command source allowed.
  /// - Parameter includingCurrent: for a process that `PINAX_DB` gave another
  ///   library: no listed one is in use then.
  public func remove(_ id: UUID, includingCurrent: Bool = false) throws {
    var libraries = try libraries()
    guard libraries.contains(where: { $0.id == id }) else { throw LibraryListError.notListed }
    let isCurrent = currentID == id.uuidString
    guard !isCurrent || includingCurrent else { throw LibraryListError.isCurrent }
    libraries.removeAll { $0.id == id }
    try store(libraries)
    if isCurrent { restoreCurrent(nil) }
    preferences(of: id).removeAll()
  }

  /// Chooses which library is current; it does not open it.
  public func setCurrent(_ id: UUID) throws {
    guard try libraries().contains(where: { $0.id == id }) else {
      throw LibraryListError.notListed
    }
    defaults.set(id.uuidString, forKey: Self.currentKey)
  }

  /// Takes back a `setCurrent`.
  func restoreCurrent(_ id: String?) {
    defaults.set(id, forKey: Self.currentKey)
  }

  /// Where the last library was created; its parent folder.
  var newLibraryFolder: URL? {
    get { defaults.string(forKey: Self.newLibraryFolderKey).map { URL(fileURLWithPath: $0) } }
    nonmutating set { defaults.set(newValue?.path, forKey: Self.newLibraryFolderKey) }
  }

  /// Hands over what was written, for a process about to read it.
  func synchronize() { defaults.synchronize() }

  // MARK: - Sessions

  /// What to open at launch: the library `PINAX_DB` names, else the current
  /// one. Without one it is the last one opened, and the default library only
  /// when nothing is listed. Nothing is listed until `noteOpened`.
  public func startupSession(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> LibrarySession {
    guard environment["PINAX_DB"]?.isEmpty == false else { return currentSession() }
    let url = DBLocation.locate(environment: environment)
    let scope = "path-\(DBLocation.pathHash(of: url.path))"
    return LibrarySession(
      list: self, catalogURL: url, libraryID: nil,
      preferences: LibraryDefaults(defaults, scope: scope), origin: .environment)
  }

  private func currentSession() -> LibrarySession {
    func defaultSession(_ origin: LibrarySession.Origin) -> LibrarySession {
      session(id: defaultLibraryID(), catalogURL: defaultCatalogURL, origin: origin)
    }
    let libraries: [Library]
    do {
      libraries = try self.libraries()
    } catch {
      return defaultSession(.unknown(.unreadable))
    }
    if let current { return session(for: current) }
    if let last = libraries.filter({ $0.lastOpened != nil })
      .max(by: { $0.lastOpened! < $1.lastOpened! })
    {
      return session(for: last)
    }
    if !libraries.isEmpty { return defaultSession(.unknown(.noCurrent)) }
    // An empty list is stored once its last library was removed.
    return defaultSession(
      defaults.object(forKey: Self.librariesKey) == nil ? .firstLaunch : .listed)
  }

  public func session(for library: Library) -> LibrarySession {
    session(id: library.id, catalogURL: library.catalogURL, origin: .listed)
  }

  private func session(
    id: UUID, catalogURL: URL, origin: LibrarySession.Origin
  ) -> LibrarySession {
    LibrarySession(
      list: self, catalogURL: catalogURL, libraryID: id, preferences: preferences(of: id),
      origin: origin)
  }

  /// The session's catalog has opened: lists it if it is not, and makes it
  /// current. A library set by `PINAX_DB` changes nothing.
  public func noteOpened(_ session: LibrarySession, at date: Date = Date()) throws {
    guard !session.isSetByEnvironment else { return }
    let library = try register(session.catalogURL)
    try update(library.id) {
      $0.lastOpened = date
      $0.bookmark = (try? bookmarks.create(session.catalogURL)) ?? $0.bookmark
    }
    try setCurrent(library.id)
  }

  private func preferences(of id: UUID) -> LibraryDefaults {
    LibraryDefaults(defaults, scope: id.uuidString)
  }

  /// The listed default library's ID, or the one it will be listed under. The
  /// first call copies the plain preferences to it.
  private func defaultLibraryID() -> UUID {
    let libraries = (try? libraries()) ?? []
    if let listed = libraries.first(where: isDefault) { return listed.id }
    let stored = defaults.string(forKey: Self.defaultIDKey)
    if let id = stored.flatMap(UUID.init(uuidString:)),
      // Taken when the former default library has been moved elsewhere.
      !libraries.contains(where: { $0.id == id })
    {
      return id
    }
    let id = UUID()
    if stored == nil { preferences(of: id).copyPlainValues() }
    defaults.set(id.uuidString, forKey: Self.defaultIDKey)
    return id
  }

  // MARK: - Shared Keychain entries

  /// Whether a library other than the open one may use a Keychain entry. The
  /// listed libraries and the default one are read without changing them or
  /// their -wal and -shm; one that cannot be read counts as using it.
  public func mayShare(
    _ reference: String, with session: LibrarySession, openAt openPath: String
  ) -> Bool {
    // A library outside the list is proof that the list is not complete, and
    // old entries are shared by name alone.
    if session.isSetByEnvironment, CatalogConfiguration.isLegacyKeychainReference(reference) {
      return true
    }
    guard let libraries = try? libraries() else { return true }
    var paths = libraries.map(\.path)
    if !libraries.contains(where: isDefault), Self.isFile(defaultCatalogURL.path) {
      paths.append(defaultCatalogURL.path)
    }
    return paths.contains { path in
      // Reading the open file here would also drop SQLite's locks on it.
      if Self.isSamePath(path, openPath) || Self.isSameFile(path, openPath) { return false }
      guard
        let used = try? CatalogFile.keychainReferences(at: URL(fileURLWithPath: path))
      else { return true }
      return used.contains(reference)
    }
  }

  // MARK: - Helpers

  private func update(_ id: UUID, _ change: (inout Library) -> Void) throws {
    var libraries = try libraries()
    guard let index = libraries.firstIndex(where: { $0.id == id }) else {
      throw LibraryListError.notListed
    }
    change(&libraries[index])
    try store(libraries)
  }

  private func store(_ libraries: [Library]) throws {
    let data = try PropertyListEncoder().encode(libraries)
    defaults.set(data, forKey: Self.librariesKey)
    cache.set(sortLibraries(libraries), for: data)
  }

  private static func isSamePath(_ a: String, _ b: String) -> Bool {
    a == b || DBLocation.pathHash(of: a) == DBLocation.pathHash(of: b)
  }

  private static func isSameFile(_ a: String, _ b: String) -> Bool {
    var (aInfo, bInfo) = (stat(), stat())
    return stat(a, &aInfo) == 0 && stat(b, &bInfo) == 0
      && aInfo.st_dev == bInfo.st_dev && aInfo.st_ino == bInfo.st_ino
  }

  static func isFile(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }
}
