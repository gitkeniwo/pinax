import AppKit
import Foundation

/// A process by more than its number, which the system reuses.
struct ProcessIdentity: Equatable, Sendable {
  let pid: pid_t
  let startSeconds: Int
  let startMicroseconds: Int

  init(pid: pid_t, startSeconds: Int, startMicroseconds: Int) {
    self.pid = pid
    self.startSeconds = startSeconds
    self.startMicroseconds = startMicroseconds
  }

  /// nil when no such process runs.
  init?(running pid: pid_t) {
    guard pid > 0 else { return nil }
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0,
      info.kp_proc.p_pid == pid, Int32(info.kp_proc.p_stat) != SZOMB
    else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    self.init(
      pid: pid, startSeconds: start.tv_sec, startMicroseconds: Int(start.tv_usec))
  }

  init?(argument: String) {
    let parts = argument.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, let pid = pid_t(parts[0]), pid > 0,
      let seconds = Int(parts[1]), let microseconds = Int(parts[2])
    else { return nil }
    self.init(pid: pid, startSeconds: seconds, startMicroseconds: microseconds)
  }

  var argument: String { "\(pid).\(startSeconds).\(startMicroseconds)" }

  var isRunning: Bool { ProcessIdentity(running: pid) == self }
}

/// The process this one replaces. Nothing is opened before it is gone.
public struct PreviousInstance: Sendable {
  static let argumentName = "-PinaxReplacesProcess"

  let isRunning: @Sendable () -> Bool
  var timeout: Duration = .seconds(15)
  var interval: Duration = .milliseconds(50)

  init(
    timeout: Duration = .seconds(15), interval: Duration = .milliseconds(50),
    isRunning: @escaping @Sendable () -> Bool
  ) {
    self.timeout = timeout
    self.interval = interval
    self.isRunning = isRunning
  }

  /// nil for every launch but one that `AppRelauncher` made.
  public init?(arguments: [String] = CommandLine.arguments) {
    guard let index = arguments.firstIndex(of: Self.argumentName),
      arguments.indices.contains(index + 1),
      let process = ProcessIdentity(argument: arguments[index + 1]),
      process.pid != getpid()
    else { return nil }
    self.init(isRunning: { process.isRunning })
  }

  /// false when it still runs after `timeout`.
  func waitForExit() async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while isRunning() {
      guard ContinuousClock.now < deadline else { return false }
      try? await Task.sleep(for: interval)
    }
    return true
  }
}

/// Starts Pinax again for another library.
@MainActor
public protocol AppRelaunching {
  /// Starts a process that waits for this one to exit.
  func launch() async throws
  func terminate()
}

public struct AppRelauncher: AppRelaunching {
  struct NotAnApp: LocalizedError {
    var errorDescription: String? { "Pinax can't start itself again." }
  }

  nonisolated public init() {}

  public func launch() async throws {
    let bundle = Bundle.main.bundleURL
    guard bundle.pathExtension == "app", let process = ProcessIdentity(running: getpid()) else {
      throw NotAnApp()
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.allowsRunningApplicationSubstitution = false
    configuration.addsToRecentItems = false
    configuration.arguments = [PreviousInstance.argumentName, process.argument]
    _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
  }

  public func terminate() {
    // A sheet would otherwise keep the app from quitting.
    for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
    NSApp.terminate(nil)
  }
}
