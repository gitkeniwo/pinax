import Foundation
@testable import PinaxUI
import Testing

/// Settings ▸ Devices, through a sync tool that is not there.
@MainActor
@Suite struct DevicesModelTests {
  private let library = SyncLibrary(name: "Pinax", path: "/tmp/library/catalog.sqlite")
  private let backends = [
    BackendListRow(slug: "r2", kind: "s3", bucket: "images", urlPrefix: "https://img.example.com")
  ]

  private func ready(_ fields: [String: Any?] = [:]) async -> DevicesModel {
    let model = DevicesModel(tool: FakeSyncTool.answering(status: FakeSyncTool.status(fields)))
    await model.refresh()
    return model
  }

  @Test("Each answer to status has its state")
  func states() async {
    #expect(await ready().status?.libraryName == "Pinax")
    let none = DevicesModel(tool: nil)
    await none.refresh()
    #expect(none.state == .missingTool)
    let unset = DevicesModel(tool: FakeSyncTool { _ in FakeSyncTool.refusal("Not set up yet.") })
    await unset.refresh()
    #expect(unset.state == .notSetUp && !unset.isChecking)
    let old = DevicesModel(tool: FakeSyncTool.answering(devices: FakeSyncTool.unknownCommand))
    await old.refresh()
    #expect(old.state == .outdatedTool)
  }

  @Test("The card says the worst that is true")
  func summaries() async {
    let now = ISO8601DateFormatter().date(from: "2026-08-01T10:10:00Z")!
    func title(_ fields: [String: Any?]) async -> String {
      DevicesSummary(await ready(fields), now: now).title
    }
    #expect(await title([:]) == "Syncing works")
    #expect(await title(["agent": "notInstalled"]) == "Syncs when you ask")
    #expect(await title(["agent": "outdated"]) == "Automatic syncing needs an update")
    #expect(await title(["snapshot": nil, "checkedAt": nil]) == "Nothing published yet")
    let failed: [String: Any] = [
      "startedAt": "2026-08-01T10:09:00Z", "duration": 1, "applied": 0, "refused": 0, "left": 0,
      "published": false, "error": "Catalog: busy",
    ]
    #expect(await title(["lastRun": failed]) == "The last sync had a problem")
    #expect(await title(["checkedAt": "2026-08-01T07:00:00Z"]) == "Not synced for a while")
    let offline = DevicesSummary(await ready(["problem": "Offline."]), now: now)
    #expect(offline.title == "Syncing has a problem")
    #expect(offline.subtitle == "No connection to the bucket.")
  }

  @Test("Sync Now and the switch run their commands, then ask for the status again")
  func commands() async {
    let tool = FakeSyncTool { call in
      call.arguments == ["uninstall"]
        ? SyncToolOutput(status: 1, output: "", errorOutput: "Error: No.")
        : call.arguments == ["status", "--json"]
          ? FakeSyncTool.status()
          : call.arguments == ["devices", "--json"]
            ? FakeSyncTool.devices()
            : call.arguments == ["run", "--json"]
              ? FakeSyncTool.run() : SyncToolOutput(status: 0, output: "Done.")
    }
    let model = DevicesModel(tool: tool)
    await model.syncNow()
    await model.setAutomatic(true)
    let commands = tool.calls.map { $0.arguments.joined(separator: " ") }
    #expect(
      commands == [
        "run --json", "status --json", "devices --json", "install", "status --json", "devices --json",
      ])
    #expect(model.isAutomatic && model.failure == nil && model.work == nil)
    // A switch that failed goes back.
    await model.setAutomatic(false)
    #expect(model.isAutomatic && model.failure?.message == "No.")
  }

  @Test("Setting up sends the open library, takes the bucket off a pasted address and forgets the keys")
  func setUp() async throws {
    let tool = FakeSyncTool { call in
      call.arguments.first == "setup"
        ? SyncToolOutput(status: 0, output: #"{"libraryName":"Pinax","catalogPath":"/a"}"#)
        : FakeSyncTool.refusal("Not set up yet.")
    }
    let model = DevicesModel(tool: tool)
    await model.refresh()
    model.beginSetup(open: library)
    let setup = try #require(model.setup)
    #expect(!setup.canSubmit)
    setup.endpoint = "https://account.r2.cloudflarestorage.com/pinax-sync"
    setup.accessKeyID = " mac-id "
    setup.secretAccessKey = "mac-secret"
    setup.splitEndpoint()
    #expect(setup.bucket == "pinax-sync" && setup.canSubmit)
    await setup.setUp()
    let input = try #require(tool.calls.last { $0.arguments.first == "setup" }?.input)
    let sent = try #require(
      JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: String])
    #expect(
      sent == [
        "library": library.path, "endpoint": "https://account.r2.cloudflarestorage.com",
        "bucket": "pinax-sync", "accessKeyID": "mac-id", "secretAccessKey": "mac-secret",
      ])
    #expect(model.setup == nil)
    #expect(setup.secretAccessKey.isEmpty && setup.accessKeyID.isEmpty)
    model.stopRefreshing()
  }

  @Test("A change offers the synced library before the open one")
  func changeKeepsLibrary() async throws {
    let model = await ready(["catalogPath": "/tmp/other/catalog.sqlite", "libraryName": "Other"])
    model.beginSetup(open: library)
    let setup = try #require(model.setup)
    #expect(setup.library.name == "Other" && setup.libraries.last == library && setup.isChange)
    #expect(setup.bucket == "pinax-sync")
  }

  // MARK: - iPhones

  @Test("A phone's rename, pause and forget run their commands; only changes the user was told of are dropped")
  func deviceCommands() async throws {
    let tool = FakeSyncTool.answering(
      devices: FakeSyncTool.devices([["waiting": 3], ["id": "other", "waiting": 0]]))
    let model = DevicesModel(tool: tool)
    await model.refresh()
    #expect(model.devices.map(\.id) == ["phone", "other"])
    await model.rename(model.devices[0], to: "-Travel")
    await model.setPaused(true, model.devices[0])
    await model.setPaused(false, model.devices[0])
    await model.forget(model.devices[0])
    await model.forget(model.devices[1])
    let changes = tool.calls.map(\.arguments).filter { $0.first == "devices" && $0.count > 2 }
    #expect(
      changes == [
        ["devices", "rename", "--json", "--", "phone", "-Travel"],
        ["devices", "pause", "--json", "--", "phone"],
        ["devices", "resume", "--json", "--", "phone"],
        ["devices", "forget", "--force", "--json", "--", "phone"],
        ["devices", "forget", "--json", "--", "other"],
      ])
    #expect(model.failure == nil && model.work == nil)
  }

  @Test("A phone in words")
  func deviceWords() async throws {
    let now = ISO8601DateFormatter().date(from: "2026-08-01T10:10:00Z")!
    let list = FakeSyncTool.devices([
      [:], ["isPaused": true, "waiting": 2], ["waiting": 1], ["isSeen": false, "lastSeenAt": nil],
      ["kind": "view", "isSeen": false, "uploadKeyHint": "91C0"],
    ])
    let model = DevicesModel(tool: FakeSyncTool.answering(devices: list))
    await model.refresh()
    let phones = model.devices
    #expect(DeviceWords.state(phones[0], now: now).hasPrefix("Upload and edit · Last seen today at "))
    #expect(DeviceWords.badge(phones[0]) == nil)
    #expect(DeviceWords.badge(phones[1])?.text == "Paused · 2 waiting")
    #expect(DeviceWords.badge(phones[2])?.text == "1 waiting")
    #expect(DeviceWords.state(phones[3], now: now) == "Paired, not seen yet")
    #expect(DeviceWords.state(phones[4], now: now).hasPrefix("View only · Paired "))
    #expect(DeviceWords.keys(phones[4]) == "Ending 4F2A and 91C0")
    #expect(DeviceWords.versions(phones[0]) == "iOS 26.3 · Pinax 1.0 (12)")
    #expect(DeviceWords.forgetting(phones[1]).hasPrefix("2 changes are not saved yet and will be lost."))
  }

  // MARK: - Refresh

  @Test("Refresh syncs once with a sync already running, and says when it failed")
  func syncForRefresh() async {
    let tool = FakeSyncTool.answering(run: FakeSyncTool.run(["error": "Offline."]))
    let model = DevicesModel(tool: tool)
    async let first = model.syncForRefresh()
    async let second = model.syncForRefresh()
    #expect(await [first, second] == [false, false])
    #expect(tool.calls.map(\.arguments) == [["run", "--json"]])
    #expect(model.failure?.message == "No connection to the bucket." && model.work == nil)
  }

  @Test("Refresh stays local without a tool, a setup or a tool that can")
  func refreshWithoutSyncing() async {
    let answers = [FakeSyncTool.refusal("Not set up yet."), FakeSyncTool.unknownCommand]
    let tools: [FakeSyncTool?] = [nil] + answers.map { answer in FakeSyncTool { _ in answer } }
    for tool in tools {
      let model = DevicesModel(tool: tool)
      #expect(await model.syncForRefresh())
      #expect(model.failure == nil && model.work == nil)
    }
  }

  @Test("Refresh waits for a slow sync only so long; the sync goes on")
  func slowSync() async throws {
    let (stream, end) = AsyncStream<Void>.makeStream()
    let model = DevicesModel(
      tool: FakeSyncTool { _ in
        for await _ in stream { break }
        return FakeSyncTool.run(["error": "Offline."])
      })
    #expect(await model.syncForRefresh(atMost: .milliseconds(50)))
    #expect(model.work == .syncing)
    end.yield()
    for _ in 0..<200 where model.work != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.work == nil && model.failure?.work == .syncing)
  }

  // MARK: - Pairing

  private func pairing(
    _ sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    answer: SyncToolOutput = SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:abc"}"#)
  ) -> (DevicePairingModel, FakeSyncTool) {
    let tool = FakeSyncTool { _ in answer }
    let model = DevicePairingModel(
      client: SyncToolClient(tool: tool), syncBucket: "pinax-sync", backends: backends, sleep: sleep)
    model.accessKeyID = "phone-id"
    model.secretAccessKey = "phone-secret"
    return (model, tool)
  }

  @Test("The second token is asked for and sent only with uploads allowed")
  func uploads() async throws {
    let (model, tool) = pairing()
    #expect(model.canSubmit)
    await model.makeCode { true }
    #expect(try #require(tool.calls.first?.input).contains("upload") == false)

    let (uploading, uploadTool) = pairing()
    uploading.allowsUploads = true
    #expect(!uploading.canSubmit)
    uploading.uploadAccessKeyID = "upload-id"
    uploading.uploadSecretAccessKey = "upload-secret"
    #expect(uploading.canSubmit)
    await uploading.makeCode { true }
    #expect(try #require(uploadTool.calls.first?.input).contains(#""backend":"r2""#))
  }

  @Test("The code hides after its time, is shown again on request, and is gone with the sheet")
  func codeHides() async throws {
    let (stream, elapse) = AsyncStream<Void>.makeStream()
    let (model, _) = pairing { _ in for await _ in stream { return } }
    await model.makeCode { true }
    #expect(model.isCodeVisible && model.secretAccessKey.isEmpty)
    elapse.yield()
    for _ in 0..<200 where model.isCodeVisible { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!model.isCodeVisible && model.code != nil)
    model.showCode()
    #expect(model.isCodeVisible)
    model.close()
    #expect(!model.isCodeVisible && model.code == nil)
  }

  @Test("A code that arrives while another app is in front stays hidden")
  func codeArrivesInBackground() async {
    let (model, _) = pairing()
    await model.makeCode { false }
    #expect(model.code != nil && !model.isCodeVisible)
  }

  @Test("A refusal keeps the form as it was")
  func refusal() async {
    let (model, _) = pairing(answer: FakeSyncTool.refusal("The token cannot read the bucket."))
    await model.makeCode { true }
    #expect(model.error == "The token cannot read the bucket." && model.code == nil)
    #expect(model.accessKeyID == "phone-id" && model.canSubmit)
  }
}
