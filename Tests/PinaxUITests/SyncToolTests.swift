import Foundation
@testable import PinaxUI
import Testing

/// What the app asks of the sync tool, and how it reads the answers.
@Suite struct SyncToolTests {
  private static let request = SyncPairingRequest(
    accessKeyID: "phone-key-id", secretAccessKey: "phone-secret",
    upload: .init(backend: "r2", accessKeyID: "upload-id", secretAccessKey: "upload-secret"))

  private func client(_ answer: SyncToolOutput) -> (SyncToolClient, FakeSyncTool) {
    let tool = FakeSyncTool { _ in answer }
    return (SyncToolClient(tool: tool), tool)
  }

  private func error(_ body: () async throws -> Void) async -> SyncToolError? {
    do {
      try await body()
      return nil
    } catch {
      return error as? SyncToolError
    }
  }

  @Test("Status decodes, with and without a snapshot")
  func status() async throws {
    let (full, tool) = client(FakeSyncTool.status())
    let status = try await full.status()
    #expect(tool.calls == [.init(arguments: ["status", "--json"], input: nil)])
    #expect(status.agent == .loaded && status.snapshot?.seq == 7 && status.waiting == 0)
    #expect(status.checkedAt == ISO8601DateFormatter().date(from: "2026-08-01T10:05:00Z"))
    // A tool from before the hint does not send one.
    #expect(status.keyHint == nil)
    let (hinting, _) = client(FakeSyncTool.status(["keyHint": "7f51"]))
    #expect(try await hinting.status().keyHint == "7f51")
    // Nor what the page's newer rows need, which stay hidden.
    #expect(status.endpoint == nil && status.noDeleteAccess == nil && status.logPath == nil)

    let (empty, _) = client(
      SyncToolOutput(
        status: 0,
        output: #"{"libraryName":"A","catalogPath":"/a","bucket":"b","agent":"notInstalled"}"#))
    #expect(try await empty.status().snapshot == nil)
    #expect(try await empty.status().phoneToken == nil)
  }

  @Test("Status decodes saved iPhone token states, and ignores it when absent")
  func statusPhoneToken() async throws {
    let (noneClient, _) = client(FakeSyncTool.status(["phoneToken": ["state": "none"]]))
    let noneToken = try #require(try await noneClient.status().phoneToken)
    #expect(noneToken == .init(state: .none))

    let savedDate = ISO8601DateFormatter().date(from: "2026-12-24T09:15:00Z")
    let (singleClient, _) = client(
      FakeSyncTool.status([
        "phoneToken": [
          "state": "saved", "keyHint": "3f8a", "uploadKeyHint": "3f8a",
          "backend": "images", "canEdit": true, "savedAt": "2026-12-24T09:15:00Z",
        ]
      ]))
    let single = try #require(try await singleClient.status().phoneToken)
    #expect(
      single
        == .init(
          state: .saved, keyHint: "3f8a", uploadKeyHint: "3f8a", backend: "images", canEdit: true,
          savedAt: savedDate))

    let (splitClient, _) = client(
      FakeSyncTool.status([
        "phoneToken": [
          "state": "saved", "keyHint": "3f8a", "uploadKeyHint": "9c21",
          "backend": "images", "canEdit": true,
        ]
      ]))
    let split = try #require(try await splitClient.status().phoneToken)
    #expect(split.keyHint == "3f8a" && split.uploadKeyHint == "9c21")

    let (lockedClient, _) = client(
      FakeSyncTool.status(["phoneToken": ["state": "locked", "canEdit": false]]))
    let locked = try #require(try await lockedClient.status().phoneToken)
    #expect(locked == .init(state: .locked, canEdit: false))
  }

  @Test("Keys go to standard input only, never into the arguments")
  func secretsOnStandardInput() async throws {
    let (client, tool) = client(SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:x"}"#))
    #expect(try await client.pair(Self.request) == "pinax-pair:1:x")
    let call = try #require(tool.calls.first)
    #expect(call.arguments == ["pair", "--json"])
    let input = try #require(call.input)
    for key in ["phone-key-id", "phone-secret", "upload-id", "upload-secret"] {
      #expect(input.contains(key))
    }
  }

  @Test("Pair encodes remember, saved-token pairing, and token set/remove commands")
  func phoneTokenCommands() async throws {
    for remember in [true, false] {
      var request = Self.request
      request.remember = remember
      let (client, tool) = client(SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:x"}"#))
      #expect(try await client.pair(request) == "pinax-pair:1:x")
      let input = try #require(tool.calls.first?.input)
      let sent = try #require(
        JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
      #expect(sent["remember"] as? Bool == remember)
    }

    let (savedClient, savedTool) = client(
      SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:saved"}"#))
    #expect(try await savedClient.pairSaved() == "pinax-pair:1:saved")
    let savedCall = try #require(savedTool.calls.first)
    #expect(savedCall.arguments == ["pair", "--json"])
    let savedInput = try #require(savedCall.input)
    let savedJSON = try #require(
      JSONSerialization.jsonObject(with: Data(savedInput.utf8)) as? [String: Any])
    #expect(savedJSON["saved"] as? Bool == true)

    let (setClient, setTool) = client(
      SyncToolOutput(status: 0, output: #"{"keyHint":"3f8a","uploadKeyHint":"9c21"}"#))
    var reqWithRemember = Self.request
    reqWithRemember.remember = true
    let hints = try await setClient.setPhoneToken(reqWithRemember)
    #expect(hints == SyncPhoneTokenHints(keyHint: "3f8a", uploadKeyHint: "9c21"))
    let setCall = try #require(setTool.calls.first)
    #expect(setCall.arguments == ["token", "set", "--json"])
    let setJSON = try #require(
      JSONSerialization.jsonObject(with: Data((setCall.input ?? "").utf8)) as? [String: Any])
    #expect(setJSON["remember"] == nil && setJSON["accessKeyID"] as? String == "phone-key-id")

    let (redactedClient, _) = client(
      FakeSyncTool.refusal("Wrong phone-secret for phone-key-id", reason: "refused"))
    let setFailure = await error { _ = try await redactedClient.setPhoneToken(Self.request) }
    #expect(setFailure == .refusal("Wrong … for …", reason: .refused))

    let (removeClient, removeTool) = client(
      SyncToolOutput(status: 0, output: #"{"removed":true}"#))
    try await removeClient.removePhoneToken()
    #expect(removeTool.calls == [.init(arguments: ["token", "remove", "--json"], input: nil)])
  }

  @Test("Error responses decode optional reasons and ignore unknown reasons")
  func errorReasons() async {
    let cases: [(String, SyncToolFailureReason)] = [
      ("refused", .refused),
      ("offline", .offline),
      ("locked", .locked),
      ("cancelled", .cancelled),
      ("noToken", .noToken),
    ]
    for (raw, expected) in cases {
      let (client, _) = client(FakeSyncTool.refusal("Denied.", reason: raw))
      let failure = await error { _ = try await client.pairSaved() }
      #expect(failure == .refusal("Denied.", reason: expected))
      #expect(failure?.reason == expected)
    }

    let (futureClient, _) = client(FakeSyncTool.refusal("Something new.", reason: "futureReason"))
    let futureFailure = await error { _ = try await futureClient.pairSaved() }
    #expect(futureFailure == .failed("Something new.") && futureFailure?.reason == nil)

    let (legacyClient, _) = client(FakeSyncTool.refusal("Plain failure."))
    let legacyFailure = await error { _ = try await legacyClient.pairSaved() }
    #expect(legacyFailure == .failed("Plain failure.") && legacyFailure?.reason == nil)
  }

  @Test("A key a refusal repeats is not shown")
  func refusalsCarryNoKeys() async {
    let (client, _) = client(FakeSyncTool.refusal("The key phone-secret of phone-key-id is wrong."))
    let failure = await error { _ = try await client.pair(Self.request) }
    #expect(failure == .failed("The key … of … is wrong."))
  }

  @Test("No configuration, an older tool and no tool are told apart")
  func toolStates() async {
    let (unset, _) = client(FakeSyncTool.refusal("Not set up yet. Run: pinax-sync setup"))
    #expect(await error { _ = try await unset.status() } == .notSetUp)

    let (older, _) = client(
      SyncToolOutput(
        status: 64, output: "", errorOutput: "Error: Unknown option '--json'\nUsage: pinax-sync"))
    #expect(await error { _ = try await older.status() } == .needsUpdate)

    let (crashed, _) = client(SyncToolOutput(status: 9, output: ""))
    #expect(
      await error { _ = try await crashed.status() }
        == .failed("The sync tool stopped unexpectedly."))

    let absent = SyncToolClient(tool: FakeSyncTool(isInstalled: false) { _ in .init(status: 0, output: "") })
    #expect(await error { _ = try await absent.status() } == .notInstalled)
  }

  @Test("A failed run gives its error, a failed uninstall its last line without the time, a failed install its error line")
  func plainFailures() async {
    let (offline, tool) = client(FakeSyncTool.run(["published": true, "error": "Offline."]))
    #expect(await error { try await offline.sync() } == .failed("No connection to the bucket."))
    #expect(tool.calls == [.init(arguments: ["run", "--json"], input: nil)])

    let (stamped, _) = client(
      SyncToolOutput(status: 1, output: "2026-08-01T10:00:00Z Started.\n2026-08-01T10:00:01Z Offline.\n"))
    #expect(
      await error { try await stamped.uninstallAgent() } == .failed("No connection to the bucket."))

    let (install, _) = client(
      SyncToolOutput(
        status: 64, output: "", errorOutput: "Error: launchctl could not load it.\nUsage: x"))
    #expect(
      await error { try await install.installAgent() } == .failed("launchctl could not load it."))
  }

  // MARK: - Process

  /// `/bin/sh` standing in for the tool.
  private let shell = SyncToolProcess(executable: URL(filePath: "/bin/sh"))

  @Test("The process gets its input and gives its output, errors and exit code")
  func processRoundTrip() async throws {
    let result = try await shell.run(
      ["-c", "cat; echo oops >&2; exit 3"], input: Data("hello".utf8), timeout: 20)
    #expect(result == SyncToolOutput(status: 3, output: "hello", errorOutput: "oops\n"))
  }

  @Test("A process that ignores its input does not end the app")
  func processIgnoresInput() async throws {
    let input = Data(repeating: 0x20, count: 200_000)
    let result = try await shell.run(["-c", "exec <&-; echo done"], input: input, timeout: 20)
    #expect(result.output == "done\n")
  }

  @Test("A process that takes too long, or whose caller is cancelled, is stopped")
  func processStops() async throws {
    let start = ContinuousClock.now
    let failure = await error {
      _ = try await shell.run(["-c", "exec sleep 60"], input: nil, timeout: 0.2)
    }
    #expect(failure == .timedOut)

    let task = Task { try await shell.run(["-c", "exec sleep 60"], input: nil, timeout: 60) }
    try await Task.sleep(for: .milliseconds(200))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(ContinuousClock.now - start < .seconds(20))
  }
}
