import Darwin
import Foundation

/// How a run of the sync tool ended.
public struct SyncToolOutput: Equatable, Sendable {
  public var status: Int32
  public var output: String
  public var errorOutput: String

  public init(status: Int32, output: String, errorOutput: String = "") {
    self.status = status
    self.output = output
    self.errorOutput = errorOutput
  }
}

/// Runs the sync tool once. `input` goes to its standard input: secrets
/// travel nowhere else.
public protocol SyncToolRunning: Sendable {
  var isInstalled: Bool { get }
  /// This build of the app has a tool to install, carried or to download.
  var hasSource: Bool { get }
  /// Installing downloads it; otherwise it only copies.
  var isDownload: Bool { get }
  /// The size of that download, where it is known.
  var downloadSize: Int64? { get }
  /// The macOS version the tool needs, where this Mac's is older.
  var requiredSystem: String? { get }
  /// There is something to install: a tool newer than the installed one, which
  /// Homebrew does not manage.
  var canInstall: Bool { get }
  /// Homebrew installed the tool, so only Homebrew replaces it.
  var isHomebrewManaged: Bool { get }
  /// The installed tool is older than the one that belongs to this app.
  var isOlderThanSource: Bool { get }
  /// Copies the carried tool, or downloads, checks and copies one.
  func install() async throws
  /// Replaces an installed tool that is older than the app's. It installs, and
  /// downloads, nothing where there is none.
  func updateIfOlder() async throws
  /// Throws `SyncToolError.timedOut`, or `CancellationError` when the calling
  /// task was cancelled; the tool has been told to stop in either case.
  func run(_ arguments: [String], input: Data?, timeout: TimeInterval) async throws -> SyncToolOutput
}

extension SyncToolRunning {
  public var hasSource: Bool { canInstall }
  public var isDownload: Bool { false }
  public var downloadSize: Int64? { nil }
  public var requiredSystem: String? { nil }
  public var isHomebrewManaged: Bool { false }
  public var isOlderThanSource: Bool { false }
  public func updateIfOlder() async throws {}
}

/// `pinax-sync` in `~/.local/bin`, installed from the copy the app carries or
/// from the release's download, or the one Homebrew installed.
public struct SyncToolProcess: SyncToolRunning {
  static let homebrewCommand = "brew upgrade gitkeniwo/pinax/pinax-sync"

  /// Where the app installs it.
  let target: URL
  /// Other places it may be in, after `target`.
  let others: [URL]
  /// The tool inside the app, which may not be there.
  let bundled: URL?
  let download: SyncToolDownload?
  private let fetch: SyncToolDownload.Fetch
  /// How long the tool has to end after SIGTERM before SIGKILL.
  static let killDelay: TimeInterval = 2

  public init() {
    self.init(
      executable: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".local/bin/pinax-sync"),
      others: ["/opt/homebrew/bin/pinax-sync", "/usr/local/bin/pinax-sync"].map { URL(filePath: $0) },
      bundled: Bundle.main.bundleURL.appending(path: "Contents/Helpers/pinax-sync"),
      download: SyncToolDownload(info: Bundle.main.infoDictionary ?? [:]))
  }

  init(
    executable: URL, others: [URL] = [], bundled: URL? = nil, download: SyncToolDownload? = nil,
    fetch: @escaping SyncToolDownload.Fetch = SyncToolDownload.fetch
  ) {
    target = executable
    self.others = others
    self.bundled = bundled
    self.download = download
    self.fetch = fetch
  }

  /// The first one there is, or where it would be installed.
  var executable: URL { ([target] + others).first(where: Self.isExecutable) ?? target }

  private static func isExecutable(_ file: URL) -> Bool {
    FileManager.default.isExecutableFile(atPath: file.path)
  }

  public var isInstalled: Bool { Self.isExecutable(executable) }

  public var isHomebrewManaged: Bool {
    isInstalled && executable.resolvingSymlinksInPath().pathComponents.contains("Cellar")
  }

  public var hasSource: Bool { source != nil }
  public var isDownload: Bool { if case .download = source { true } else { false } }
  public var downloadSize: Int64? { isDownload ? download?.byteSize : nil }

  public var requiredSystem: String? {
    guard source == nil, let system = download?.minimumSystem else { return nil }
    return system.minorVersion == 0
      ? "\(system.majorVersion)" : "\(system.majorVersion).\(system.minorVersion)"
  }

  public var canInstall: Bool {
    hasSource && !isHomebrewManaged && (!isInstalled || isOlderThanSource)
  }

  public var isOlderThanSource: Bool {
    guard isInstalled, let build = sourceBuild else { return false }
    return Self.isOlder(executable, than: build)
  }

  public func install() async throws {
    try await install { canInstall }
  }

  public func updateIfOlder() async throws {
    // Only a tool the app may have put there, never one in another place.
    let isWanted: @Sendable () -> Bool = { Self.isExecutable(target) && canInstall }
    do {
      try await install(if: isWanted)
    } catch let error as SyncToolError where error == SyncToolDownload.unreachable {
      // The installed one goes on working; the next launch tries again.
    }
  }

  public func run(_ arguments: [String], input: Data?, timeout: TimeInterval) async throws
    -> SyncToolOutput
  {
    try await run(executable, arguments, input: input, timeout: timeout)
  }

  // MARK: - The app's tool

  private enum Source {
    case carried(URL)
    case download(SyncToolDownload)
  }

  private var source: Source? {
    if let bundled, Self.isExecutable(bundled) { return .carried(bundled) }
    return download.flatMap { $0.runsHere ? .download($0) : nil }
  }

  /// Nil when it cannot be compared.
  private var sourceBuild: Int? {
    switch source {
    case .carried(let tool): if case .build(let build) = Self.version(of: tool) { build } else { nil }
    case .download(let download): download.build
    case nil: nil
    }
  }

  private func install(if isWanted: @escaping @Sendable () -> Bool) async throws {
    guard isWanted() else { return }
    switch source {
    case .carried(let tool): try await copy(tool, if: isWanted)
    case .download(let download): try await install(download, if: isWanted)
    case nil: return
    }
  }

  /// Nothing outside a temporary folder changes before every check has passed.
  private func install(_ download: SyncToolDownload, if isWanted: @escaping @Sendable () -> Bool)
    async throws
  {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "pinax-sync-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = folder.appending(path: "pinax-sync.zip")
    do {
      try await fetch(download.url, archive)
    } catch {
      try Task.checkCancellation()
      throw SyncToolDownload.unreachable
    }
    try Task.checkCancellation()
    guard try SyncToolDownload.sha256(of: archive) == download.sha256 else {
      throw SyncToolDownload.damaged
    }
    let unpacked = folder.appending(path: "tool")
    let result = try await run(
      URL(filePath: "/usr/bin/ditto"), ["-x", "-k", archive.path, unpacked.path], input: nil,
      timeout: 60)
    let tool = unpacked.appending(path: "pinax-sync")
    let kind = try? FileManager.default.attributesOfItem(atPath: tool.path)[.type] as? FileAttributeType
    guard result.status == 0, kind == .typeRegular, SyncToolDownload.isSigned(tool),
      Self.version(of: tool) == .build(download.build)
    else { throw SyncToolDownload.damaged }
    try Task.checkCancellation()
    try await copy(tool, if: isWanted)
  }

  /// The build number linked into a tool, read without running it.
  enum Version: Equatable {
    /// A tool from before the numbers.
    case none
    case build(Int)
    case unreadable
  }

  static func version(of tool: URL) -> Version {
    let info = CFBundleCopyInfoDictionaryForURL(tool as CFURL) as? [String: Any]
    guard let value = info?["CFBundleVersion"] else { return .none }
    return (value as? String).flatMap { Int($0) }.map(Version.build) ?? .unreadable
  }

  /// Whether a tool with the number `build` may replace the installed one: never
  /// when it is not newer, or when the two cannot be compared.
  static func isOlder(_ installed: URL, than build: Int) -> Bool {
    switch version(of: installed) {
    case .none: true
    case .build(let old): old < build
    case .unreadable: false
    }
  }

  /// One copy at a time: the launch and the page may both ask.
  private static let copying = NSLock()

  /// Puts `tool` in place if `isWanted` still says so. The file is copied as
  /// it is, since its signature is what the Keychain knows it by, and renamed
  /// over the old one, which may be running.
  private func copy(_ tool: URL, if isWanted: @escaping @Sendable () -> Bool) async throws {
    let target = target
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(
          with: Result {
            try Self.copying.withLock {
              guard isWanted() else { return }
              try Self.replace(target, with: tool)
            }
          })
      }
    }
  }

  private static func replace(_ target: URL, with source: URL) throws {
    let folder = target.deletingLastPathComponent()
    let new = folder.appending(path: ".\(target.lastPathComponent).\(UUID().uuidString)")
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: new) }
      try FileManager.default.copyItem(at: source, to: new)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: new.path)
      guard rename(new.path, target.path) == 0 else { throw POSIXError(.EIO) }
    } catch {
      let shown = (folder.path as NSString).abbreviatingWithTildeInPath
      throw SyncToolError.failed("Pinax could not write to \(shown). Check its permissions.")
    }
  }

  // MARK: - Running

  private func run(
    _ executable: URL, _ arguments: [String], input: Data?, timeout: TimeInterval
  ) async throws -> SyncToolOutput {
    let child = SyncToolChild()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(
            with: Result {
              try child.run(executable, arguments: arguments, input: input, timeout: timeout)
            })
        }
      }
    } onCancel: {
      child.stop(because: CancellationError())
    }
  }
}

/// One child process, which another thread may stop before or while it runs.
private final class SyncToolChild: @unchecked Sendable {
  private let lock = NSLock()
  private let process = Process()
  private var isRunning = false
  private var stopReason: (any Error)?

  func run(_ executable: URL, arguments: [String], input: Data?, timeout: TimeInterval) throws
    -> SyncToolOutput
  {
    let output = Pipe()
    let errors = Pipe()
    let source = Pipe()
    process.executableURL = executable
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = errors
    process.standardInput = input == nil ? FileHandle.nullDevice : source

    try lock.withLock {
      if let stopReason { throw stopReason }
      do { try process.run() } catch { throw SyncToolError.notInstalled }
      isRunning = true
    }
    let deadline = DispatchWorkItem { [self] in stop(because: SyncToolError.timedOut) }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
    defer { deadline.cancel() }

    if let input {
      // A tool that does not read its input must not end the app with SIGPIPE.
      let writer = source.fileHandleForWriting
      _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
      try? writer.write(contentsOf: input)
      try? writer.close()
    }
    var errorData = Data()
    let errorsRead = DispatchGroup()
    DispatchQueue.global().async(group: errorsRead) {
      errorData = (try? errors.fileHandleForReading.readToEnd()) ?? Data()
    }
    let outputData = (try? output.fileHandleForReading.readToEnd()) ?? Data()
    errorsRead.wait()
    process.waitUntilExit()
    try lock.withLock {
      isRunning = false
      if let stopReason { throw stopReason }
    }
    return SyncToolOutput(
      status: process.terminationStatus, output: String(decoding: outputData, as: UTF8.self),
      errorOutput: String(decoding: errorData, as: UTF8.self))
  }

  func stop(because reason: any Error) {
    lock.withLock {
      guard stopReason == nil else { return }
      stopReason = reason
      guard isRunning else { return }
      process.terminate()
      DispatchQueue.global().asyncAfter(deadline: .now() + SyncToolProcess.killDelay) { [self] in
        lock.withLock {
          if isRunning, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
      }
    }
  }
}
