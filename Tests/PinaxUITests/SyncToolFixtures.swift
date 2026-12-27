import Foundation
@testable import PinaxUI

/// A sync tool that answers from a script and keeps what it was asked. It
/// starts no process.
final class FakeSyncTool: SyncToolRunning, @unchecked Sendable {
  struct Call: Equatable {
    var arguments: [String]
    var input: String?
  }

  typealias Answer = @Sendable (Call) async throws -> SyncToolOutput

  let canInstall: Bool
  var isInstalled: Bool { lock.withLock { installed } }
  private var installed: Bool
  private let lock = NSLock()
  private var made: [Call] = []
  private let answer: Answer

  init(isInstalled: Bool = true, canInstall: Bool = false, answer: @escaping Answer) {
    installed = isInstalled
    self.canInstall = canInstall
    self.answer = answer
  }

  /// Kept as a call of its own; one that succeeds leaves the tool installed.
  func install() async throws {
    let call = Call(arguments: ["install-tool"])
    lock.withLock { made.append(call) }
    let output = try await answer(call)
    guard output.status == 0 else { throw SyncToolError.failed(output.errorOutput) }
    lock.withLock { installed = true }
  }

  var calls: [Call] { lock.withLock { made } }

  func run(_ arguments: [String], input: Data?, timeout: TimeInterval) async throws
    -> SyncToolOutput
  {
    let call = Call(arguments: arguments, input: input.map { String(decoding: $0, as: UTF8.self) })
    lock.withLock { made.append(call) }
    return try await answer(call)
  }

  /// `status --json` of a library that syncs; `fields` replaces or adds.
  static func status(_ fields: [String: Any?] = [:]) -> SyncToolOutput {
    var status: [String: Any] = [
      "libraryName": "Pinax", "catalogPath": "/tmp/library/catalog.sqlite", "bucket": "pinax-sync",
      "agent": "loaded", "checkedAt": "2026-08-01T10:05:00Z", "waiting": 0,
      "snapshot": ["seq": 7, "byteSize": 12_400_000, "createdAt": "2026-08-01T10:00:00Z"],
    ]
    for (key, value) in fields { status[key] = value }
    let data = try! JSONSerialization.data(withJSONObject: status)
    return SyncToolOutput(status: 0, output: String(decoding: data, as: UTF8.self))
  }

  /// `devices --json`. An iPhone that uploads and edits; `phones` replaces or adds.
  static func devices(_ phones: [[String: Any?]] = [], problem: String? = nil) -> SyncToolOutput {
    let devices = phones.map { fields in
      var device: [String: Any] = [
        "id": "phone", "name": "iPhone 17 Pro", "kind": "edit", "isSeen": true,
        "model": "iPhone 17 Pro", "system": "iOS 26.3", "app": "1.0 (12)",
        "pairedAt": "2026-07-20T09:12:00Z", "lastSeenAt": "2026-08-01T09:32:00Z", "waiting": 0,
        "isPaused": false, "keyHint": "4F2A",
      ]
      for (key, value) in fields { device[key] = value }
      return device
    }
    var answer: [String: Any] = ["devices": devices]
    answer["problem"] = problem
    let data = try! JSONSerialization.data(withJSONObject: answer)
    return SyncToolOutput(status: 0, output: String(decoding: data, as: UTF8.self))
  }

  /// `run --json`.
  static func run(_ fields: [String: Any] = [:]) -> SyncToolOutput {
    var run: [String: Any] = [
      "startedAt": "2026-08-01T10:05:00Z", "duration": 1.2, "applied": 0, "refused": 0, "left": 0,
      "published": false,
    ]
    for (key, value) in fields { run[key] = value }
    let data = try! JSONSerialization.data(withJSONObject: run)
    return SyncToolOutput(status: fields["error"] == nil ? 0 : 1, output: String(decoding: data, as: UTF8.self))
  }

  /// A tool that is set up: each command has its answer.
  static func answering(
    status: SyncToolOutput = status(), devices: SyncToolOutput = devices(),
    run: SyncToolOutput = run()
  ) -> FakeSyncTool {
    FakeSyncTool { call in
      switch call.arguments.first {
      case "status": status
      case "devices" where call.arguments == ["devices", "--json"]: devices
      case "devices": SyncToolOutput(status: 0, output: #"{"id":"phone"}"#)
      case "run": run
      default: SyncToolOutput(status: 0, output: "Done.")
      }
    }
  }

  /// What the argument parser of a tool from before `devices` says.
  static let unknownCommand = SyncToolOutput(
    status: 64, output: "", errorOutput: "Error: 2 unexpected arguments: 'devices', '--json'")

  static func refusal(_ message: String, reason: String? = nil) -> SyncToolOutput {
    var object: [String: Any] = ["error": message]
    if let reason { object["reason"] = reason }
    let data = try! JSONSerialization.data(withJSONObject: object)
    return SyncToolOutput(status: 1, output: String(decoding: data, as: UTF8.self))
  }
}

/// Small programs in the sync tool's place, with a build number linked in as the
/// real one has.
enum SyncToolFixture {
  struct Failed: Error { var command: String }

  static func build(_ url: URL, version: String?) throws {
    let folder = url.deletingLastPathComponent()
    let source = folder.appending(path: "tool.c")
    try "int main(void) { return 0; }".write(to: source, atomically: true, encoding: .utf8)
    var arguments = ["clang", source.path, "-o", url.path]
    if let version {
      let plist = folder.appending(path: "info.plist")
      try PropertyListSerialization.data(
        fromPropertyList: ["CFBundleVersion": version], format: .xml, options: 0
      ).write(to: plist)
      arguments += ["-Wl,-sectcreate,__TEXT,__info_plist,\(plist.path)"]
    }
    try run("/usr/bin/xcrun", arguments)
  }

  static func sign(_ url: URL, identifier: String) throws {
    try run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", identifier, url.path])
  }

  static func zip(_ file: URL, to archive: URL) throws {
    try run("/usr/bin/ditto", ["-c", "-k", "--norsrc", file.path, archive.path])
  }

  private static func run(_ command: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(filePath: command)
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failed(command: command) }
  }
}
