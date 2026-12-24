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
  /// The app carries the tool, so installing copies it.
  var isBundled: Bool { get }
  /// There is something to install: a carried tool that is not older than the
  /// installed one, or the script that builds and installs it.
  var canInstall: Bool { get }
  /// Copies the carried tool; without one runs the script, which takes minutes.
  func install() async throws -> SyncToolOutput
  /// Replaces an installed tool that is older than the carried one. It installs
  /// nothing where there is none.
  func updateIfOlder() async throws
  /// Throws `SyncToolError.timedOut`, or `CancellationError` when the calling
  /// task was cancelled; the tool has been told to stop in either case.
  func run(_ arguments: [String], input: Data?, timeout: TimeInterval) async throws -> SyncToolOutput
}

extension SyncToolRunning {
  public var isBundled: Bool { false }
  public func updateIfOlder() async throws {}
}

/// `pinax-sync` in `~/.local/bin`, installed from the copy the app carries, or
/// by the script in a build without one.
public struct SyncToolProcess: SyncToolRunning {
  /// Builds the tool and puts it where `init` looks for it.
  static let updateCommand = "~/ws/pinax-ios/Scripts/install-sync.sh"

  let executable: URL
  let installer: URL
  /// The tool inside the app, which may not be there.
  let bundled: URL?
  /// A first build fetches and compiles everything.
  private static let installTimeout: TimeInterval = 30 * 60
  /// How long the tool has to end after SIGTERM before SIGKILL.
  static let killDelay: TimeInterval = 2

  public init() {
    self.init(
      executable: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".local/bin/pinax-sync"),
      installer: URL(filePath: (Self.updateCommand as NSString).expandingTildeInPath),
      bundled: Bundle.main.bundleURL.appending(path: "Contents/Helpers/pinax-sync"))
  }

  init(executable: URL, installer: URL = URL(filePath: "/nonexistent"), bundled: URL? = nil) {
    self.executable = executable
    self.installer = installer
    self.bundled = bundled
  }

  public var isInstalled: Bool {
    FileManager.default.isExecutableFile(atPath: executable.path)
  }

  public var isBundled: Bool { carried != nil }

  public var canInstall: Bool {
    guard let carried else { return FileManager.default.fileExists(atPath: installer.path) }
    return !isInstalled || Self.isOlder(executable, than: carried)
  }

  public func install() async throws -> SyncToolOutput {
    if let carried {
      try await copy(carried) { !isInstalled || Self.isOlder(executable, than: carried) }
      return SyncToolOutput(status: 0, output: "")
    }
    return try await run(
      URL(filePath: "/bin/bash"), [installer.path], input: nil, timeout: Self.installTimeout)
  }

  public func updateIfOlder() async throws {
    guard let carried else { return }
    try await copy(carried) { isInstalled && Self.isOlder(executable, than: carried) }
  }

  public func run(_ arguments: [String], input: Data?, timeout: TimeInterval) async throws
    -> SyncToolOutput
  {
    try await run(executable, arguments, input: input, timeout: timeout)
  }

  // MARK: - The carried tool

  private var carried: URL? {
    bundled.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
  }

  /// The build number linked into a tool, read without running it.
  enum Version: Equatable {
    /// A tool from before the numbers, which the script installed.
    case none
    case build(Int)
    case unreadable
  }

  static func version(of tool: URL) -> Version {
    let info = CFBundleCopyInfoDictionaryForURL(tool as CFURL) as? [String: Any]
    guard let value = info?["CFBundleVersion"] else { return .none }
    return (value as? String).flatMap { Int($0) }.map(Version.build) ?? .unreadable
  }

  /// Whether the carried tool may replace the installed one: never when it is
  /// not newer, or when the two cannot be compared.
  static func isOlder(_ installed: URL, than carried: URL) -> Bool {
    guard case .build(let new) = version(of: carried) else { return false }
    switch version(of: installed) {
    case .none: return true
    case .build(let old): return old < new
    case .unreadable: return false
    }
  }

  /// One copy at a time: the launch and the page may both ask.
  private static let copying = NSLock()

  /// Puts `carried` in place if `isWanted` still says so. The file is copied as
  /// it is, since its signature is what the Keychain knows it by, and renamed
  /// over the old one, which may be running.
  private func copy(_ carried: URL, if isWanted: @escaping @Sendable () -> Bool) async throws {
    let target = executable
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(
          with: Result {
            try Self.copying.withLock {
              guard isWanted() else { return }
              try Self.replace(target, with: carried)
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
