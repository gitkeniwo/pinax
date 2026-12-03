import CatalogCore
import Foundation

/// What keeps a library from being opened.
public enum LibraryProblem: Equatable, Sendable {
  case missing
  case newer
  case notLibrary
  case readOnlyFolder
  case readOnlyFile(name: String)
  /// In the system's words.
  case other(String)

  /// Why the inspected library cannot be opened; nil when it can, perhaps
  /// after asking.
  init?(_ condition: LibraryInspection.Condition) {
    switch condition {
    case .current, .older: return nil
    case .newer: self = .newer
    case .missing: self = .missing
    case .notLibrary: self = .notLibrary
    case .readOnlyFolder: self = .readOnlyFolder
    case let .readOnlyFile(name): self = .readOnlyFile(name: name)
    case let .unreadable(reason): self = .other(Self.sentence(reason))
    }
  }

  /// `unreadable` gives its reason as part of a sentence.
  private static func sentence(_ reason: String) -> String {
    let start = reason.prefix(1).uppercased() + reason.dropFirst()
    return start.last == "." ? start : start + "."
  }

  init(_ error: any Error) {
    switch error {
    case is NewerCatalogError: self = .newer
    case let error as CatalogFileError:
      switch error {
      case .missing: self = .missing
      case .notSetUp, .notSQLite, .notPinax: self = .notLibrary
      case let .readOnly(path):
        var isFolder: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
        self =
          isFolder.boolValue
          ? .readOnlyFolder : .readOnlyFile(name: URL(fileURLWithPath: path).lastPathComponent)
      case let .unreadable(_, reason): self = .other(Self.sentence(reason))
      }
    default: self = .other(error.localizedDescription)
    }
  }

  /// The alert when the user chose to open it.
  public func title(_ name: String) -> String {
    self == .missing ? "Can't Find “\(name)”" : "Can't Open “\(name)”"
  }

  public var message: String {
    switch self {
    case .missing: "If it's on an external drive, connect the drive and try again."
    case .newer: "It was made by a newer version of Pinax. Update Pinax to open it."
    case .notLibrary: "It isn't a Pinax library."
    case .readOnlyFolder: "Its folder is read-only."
    case let .readOnlyFile(name): "Its \(name) is read-only."
    case let .other(reason): reason
    }
  }
}

/// What the user must agree to before a library is opened. Once agreed it is
/// not asked again, unless the library is in another place or needs another
/// upgrade.
public enum LibraryConfirmation: Equatable, Sendable {
  case location(LibraryLocationHazard)
  /// Opening applies these migrations.
  case upgrade(pendingMigrations: [String])

  public func title(_ name: String) -> String {
    switch self {
    case let .location(hazard): "“\(name)” \(hazard.place)"
    case .upgrade: "Upgrade “\(name)”?"
    }
  }

  public var message: String {
    switch self {
    case .location(.synced(.iCloudDrive)): "Syncing can damage it, even with Keep Downloaded on."
    case .location(.synced): "Syncing can damage it."
    case .location(.networkVolume): "Using it there can damage it."
    case .upgrade: "Older versions of Pinax won't be able to open it."
    }
  }

  /// The button that goes on.
  public var acceptTitle: String {
    switch self {
    case .location: "Open Anyway"
    case .upgrade: "Upgrade and Open"
    }
  }
}

extension LibraryLocationHazard {
  /// "is in iCloud Drive"
  var place: String {
    switch self {
    case let .synced(service): "is in \(service?.name ?? "a synced folder")"
    case .networkVolume: "is on a network drive"
    }
  }

  fileprivate var storedName: String {
    switch self {
    case let .synced(service): "synced:\(service?.rawValue ?? "")"
    case .networkVolume: "network"
    }
  }
}

/// Why the library this process was started for is not open.
public enum LibraryOpenFailure: Equatable, Sendable {
  case problem(LibraryProblem)
  case declined(LibraryConfirmation)
  /// The process that was open before is still running.
  case previousStillClosing

  public var title: String {
    self == .problem(.missing) ? "Library Not Found" : "Could Not Open Library"
  }

  public func message(_ name: String) -> String {
    switch self {
    case .problem(.missing):
      "“\(name)” isn't where it was. If it's on an external drive, connect the drive."
    case .problem(.newer): "“\(name)” was made by a newer version of Pinax."
    case .problem(.notLibrary): "“\(name)” isn't a Pinax library."
    case .problem(.readOnlyFolder): "The folder of “\(name)” is read-only."
    case let .problem(.readOnlyFile(file)): "The \(file) of “\(name)” is read-only."
    case let .problem(.other(reason)): reason
    case .declined(.upgrade): "“\(name)” needs an upgrade."
    case let .declined(.location(hazard)): "“\(name)” \(hazard.place)."
    case .previousStillClosing: "Pinax is still closing the last library."
    }
  }
}

/// Where this process stands with its library.
public enum LibraryOpenState: Equatable, Sendable {
  case opening
  /// `confirmOpening` or `declineOpening` goes on.
  case confirming(LibraryConfirmation)
  case open
  case failed(LibraryOpenFailure)
}

// MARK: - Switching

/// Why the library stays as it is.
public enum LibrarySwitchRefusal: Equatable, Sendable {
  /// Pinax was started with `PINAX_DB`.
  case setByEnvironment
  case busy(LibraryTask)
  case problem(LibraryProblem)
  /// The process that was open before still has its library.
  case previousStillClosing
  /// Another switch is under way.
  case switching
  /// The list or the new process; in the system's words.
  case failed(String)

  public func title(_ name: String) -> String {
    switch self {
    case .setByEnvironment: "Library Set by PINAX_DB"
    case let .problem(problem): problem.title(name)
    case .failed: "Can't Open “\(name)”"
    case .busy, .previousStillClosing, .switching: "Can't Switch Libraries Now"
    }
  }

  public var message: String {
    switch self {
    case .setByEnvironment: "Start Pinax without it to switch."
    case let .busy(task): task.message
    case let .problem(problem): problem.message
    case .previousStillClosing: "Pinax is still closing the last library."
    case .switching: "Pinax is already switching."
    case let .failed(reason): reason
    }
  }
}

public enum LibrarySwitchOutcome: Equatable, Sendable {
  /// The new process has been started and this one is quitting.
  case relaunching
  /// It is this process's own library; nothing was switched.
  case alreadyCurrent
  /// Ask, then call again with this added to `confirmed`.
  case needsConfirmation(LibraryConfirmation)
  case refused(LibrarySwitchRefusal)
}

/// Why no library was created.
public enum LibraryCreationRefusal: Equatable, Sendable {
  case hazard(LibraryLocationHazard)
  /// There is something at that path.
  case alreadyExists
  case failed(String)

  public func title(_ name: String) -> String {
    switch self {
    case let .hazard(.synced(service)):
      "Can't Create a Library in \(service?.name ?? "a Synced Folder")"
    case .hazard(.networkVolume): "Can't Create a Library on a Network Drive"
    case .alreadyExists: "“\(name)” Already Exists"
    case .failed: "Can't Create “\(name)”"
    }
  }

  public var message: String {
    switch self {
    case .hazard(.synced): "Syncing can damage it. Choose a folder that stays on this Mac."
    case .hazard(.networkVolume): "Choose a folder on this Mac."
    case .alreadyExists: "Choose another name."
    case let .failed(reason): reason
    }
  }
}

public enum LibraryCreationOutcome: Equatable, Sendable {
  case relaunching
  case refused(LibraryCreationRefusal)
  /// Nothing was created.
  case cannotSwitch(LibrarySwitchRefusal)
  /// It was created, but this process keeps its own library.
  case createdOnly(LibrarySwitchRefusal)
}

public enum LibraryRelocationOutcome: Equatable, Sendable {
  case relocated
  case needsConfirmation(LibraryConfirmation)
  case refused(LibraryProblem)
}

// MARK: - Checks

/// How a library is looked at from outside. Tests pass their own places.
public struct LibraryChecks: Sendable {
  public let inspect: @Sendable (URL) -> LibraryInspection
  public let hazard: @Sendable (URL) -> LibraryLocationHazard?

  public init(
    inspect: @escaping @Sendable (URL) -> LibraryInspection = { CatalogLibrary.inspect($0) },
    hazard: @escaping @Sendable (URL) -> LibraryLocationHazard? = {
      DatabasePathSafety.hazard(at: $0)
    }
  ) {
    self.inspect = inspect
    self.hazard = hazard
  }
}

extension LibraryInspection {
  /// What to ask next, the place before the upgrade.
  func confirmation(
    confirmed: [LibraryConfirmation], preferences: LibraryDefaults?
  ) -> LibraryConfirmation? {
    var needed: [LibraryConfirmation] = []
    if let hazard { needed.append(.location(hazard)) }
    if case let .older(pending) = condition {
      needed.append(.upgrade(pendingMigrations: pending))
    }
    return needed.first {
      !confirmed.contains($0) && preferences?.hasAccepted($0, at: databaseURL) != true
    }
  }
}

extension LibraryDefaults {
  private func storedLocation(_ hazard: LibraryLocationHazard, _ url: URL) -> String {
    "\(hazard.storedName) \(DBLocation.pathHash(of: url.path))"
  }

  func hasAccepted(_ confirmation: LibraryConfirmation, at url: URL) -> Bool {
    switch confirmation {
    case let .location(hazard):
      string(forKey: Self.acceptedLocationKey) == storedLocation(hazard, url)
    case let .upgrade(pending):
      object(forKey: Self.acceptedUpgradeKey) as? [String] == pending
    }
  }

  func accept(_ confirmations: [LibraryConfirmation], at url: URL) {
    for confirmation in confirmations {
      switch confirmation {
      case let .location(hazard):
        set(storedLocation(hazard, url), forKey: Self.acceptedLocationKey)
      case let .upgrade(pending): set(pending, forKey: Self.acceptedUpgradeKey)
      }
    }
  }

  /// An upgrade is agreed to once; an older copy put back later asks again.
  func forgetAcceptedUpgrade() {
    if object(forKey: Self.acceptedUpgradeKey) != nil {
      set(nil, forKey: Self.acceptedUpgradeKey)
    }
  }
}

/// The catalog file this process has open. Looking at it from outside would
/// drop SQLite's locks on it, so it is recognized by any name.
struct OpenCatalogFile: Sendable {
  private let pathHash: String
  private let identity: FileIdentity?

  private struct FileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init?(path: String) {
      var info = stat()
      guard stat(path, &info) == 0 else { return nil }
      device = info.st_dev
      inode = info.st_ino
    }
  }

  init(path: String) {
    pathHash = DBLocation.pathHash(of: path)
    identity = FileIdentity(path: path)
  }

  /// Follows symbolic links, and the file itself if it was moved since.
  /// - Parameter url: a library's folder or its database.
  func isSame(as url: URL) -> Bool {
    let path = DBLocation.databaseURL(inLibrary: url).path
    if DBLocation.pathHash(of: path) == pathHash { return true }
    guard let identity else { return false }
    return FileIdentity(path: path) == identity
  }
}
