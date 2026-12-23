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
    let output = FakeSyncTool.status(fields)
    let model = DevicesModel(tool: FakeSyncTool { _ in output })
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
          ? FakeSyncTool.status() : SyncToolOutput(status: 0, output: "Done.")
    }
    let model = DevicesModel(tool: tool)
    await model.syncNow()
    await model.setAutomatic(true)
    #expect(
      tool.calls.map(\.arguments) == [["run"], ["status", "--json"], ["install"], ["status", "--json"]])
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
