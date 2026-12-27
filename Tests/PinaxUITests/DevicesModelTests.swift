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
    #expect(setup.library.name == "Other" && setup.libraries.last == library && setup.purpose == .change)
    #expect(setup.bucket == "pinax-sync")
  }

  // MARK: - Setting up from nothing

  /// A Mac with nothing on it: each command changes what the next is told.
  private final class BareMac: @unchecked Sendable {
    private let lock = NSLock()
    private var isSetUp = false
    private var isPublished = false
    private var isAutomatic = false
    let failsFirstSync: Bool

    init(failsFirstSync: Bool = false) { self.failsFirstSync = failsFirstSync }

    func answer(_ call: FakeSyncTool.Call) -> SyncToolOutput {
      lock.withLock {
        switch call.arguments.first {
        case "setup":
          isSetUp = true
          return SyncToolOutput(status: 0, output: #"{"libraryName":"Pinax","catalogPath":"/a"}"#)
        case "status":
          guard isSetUp else { return FakeSyncTool.refusal("Not set up yet.") }
          var fields: [String: Any?] = ["agent": isAutomatic ? "loaded" : "notInstalled"]
          if !isPublished {
            fields["snapshot"] = String?.none
            fields["checkedAt"] = String?.none
          }
          return FakeSyncTool.status(fields)
        case "devices": return FakeSyncTool.devices()
        case "run":
          if failsFirstSync { return FakeSyncTool.run(["error": "Offline."]) }
          isPublished = true
          return FakeSyncTool.run(["published": true])
        case "install":
          isAutomatic = true
          return SyncToolOutput(status: 0, output: "Installed.")
        case "reset":
          isSetUp = false
          return SyncToolOutput(status: 0, output: #"{"reset":true}"#)
        default: return SyncToolOutput(status: 0, output: "")
        }
      }
    }
  }

  private func setUpFromScratch(_ model: DevicesModel) async throws {
    model.beginSetup(open: library, backends: backends)
    let setup = try #require(model.setup)
    setup.endpoint = "https://account.r2.cloudflarestorage.com"
    setup.bucket = "pinax-sync"
    setup.accessKeyID = "mac-id"
    setup.secretAccessKey = "mac-secret"
    await setup.setUp()
    await model.followUp?.value
  }

  private func commands(_ tool: FakeSyncTool) -> [String] {
    tool.calls.compactMap(\.arguments.first).filter { $0 != "status" && $0 != "devices" }
  }

  @Test("From no tool to ready: install, set up, then the first sync and the agent by themselves")
  func firstSetup() async throws {
    let mac = BareMac()
    let tool = FakeSyncTool(isInstalled: false, canInstall: true) { mac.answer($0) }
    let model = DevicesModel(tool: tool)
    await model.refresh()
    #expect(model.state == .missingTool && model.canInstall)
    #expect(DevicesSummary(model).title == "Sync with your iPhone")
    #expect(DevicesSummary(model).symbol == nil)
    await model.install()
    #expect(model.state == .notSetUp)
    try await setUpFromScratch(model)
    #expect(commands(tool) == ["install-tool", "setup", "run", "install"])
    #expect(model.status?.snapshot != nil && model.status?.agent == .loaded)
    #expect(model.failure == nil && model.work == nil)

    await model.stopSyncing()
    #expect(commands(tool).last == "reset")
    #expect(model.state == .notSetUp && model.devices.isEmpty && model.failure == nil)
    model.stopRefreshing()
  }

  @Test("A first sync that fails leaves syncing set up, with Sync Now to try again")
  func firstSyncFails() async throws {
    let mac = BareMac(failsFirstSync: true)
    let tool = FakeSyncTool { mac.answer($0) }
    let model = DevicesModel(tool: tool)
    await model.refresh()
    try await setUpFromScratch(model)
    #expect(commands(tool) == ["setup", "run"])
    #expect(model.status != nil && model.work == nil && !model.isAutomatic)
    #expect(model.failure?.work == .syncing)
    #expect(DevicesSummary(model).title == "Syncing failed")
    model.stopRefreshing()
  }

  @Test("An install that fails says so and can be tried again")
  func installFails() async {
    let tool = FakeSyncTool(isInstalled: false, canInstall: true) { _ in
      SyncToolOutput(status: 1, output: "", errorOutput: "No connection.")
    }
    let model = DevicesModel(tool: tool)
    await model.refresh()
    await model.install()
    #expect(model.state == .missingTool && model.failure?.work == .installing)
    #expect(DevicesSummary(model).title == "The sync tool was not installed")
    #expect(DevicesSummary(model).subtitle == "No connection." && model.canInstall)
  }

  // MARK: - The Mac's token and the rest

  @Test("Changing the Mac's token keeps the library, the endpoint and the bucket")
  func tokenChange() async throws {
    let tool = FakeSyncTool { call in
      switch call.arguments.first {
      case "setup":
        SyncToolOutput(status: 0, output: #"{"libraryName":"Pinax","catalogPath":"/a"}"#)
      case "status":
        FakeSyncTool.status([
          "endpoint": "https://account.r2.cloudflarestorage.com", "tokenState": "missing",
        ])
      default: FakeSyncTool.refusal("No token in the Keychain. Run: pinax-sync setup")
      }
    }
    let model = DevicesModel(tool: tool)
    await model.refresh()
    // Without its token the phones cannot be asked for, and the page still opens.
    let status = try #require(model.status)
    #expect(DeviceWords.macToken(status) == "Missing")
    model.beginTokenChange()
    let setup = try #require(model.setup)
    setup.accessKeyID = "new-id"
    setup.secretAccessKey = "new-secret"
    await setup.setUp()
    let input = try #require(tool.calls.last { $0.arguments.first == "setup" }?.input)
    let sent = try #require(
      JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: String])
    #expect(
      sent == [
        "library": status.catalogPath, "endpoint": "https://account.r2.cloudflarestorage.com",
        "bucket": "pinax-sync", "accessKeyID": "new-id", "secretAccessKey": "new-secret",
      ])
    #expect(model.followUp == nil)
    model.stopRefreshing()
  }

  @Test("A new setup takes the one R2 endpoint the image buckets use, and nothing else")
  func suggestedEndpoint() {
    func row(_ slug: String, _ endpoint: String) -> BackendListRow {
      BackendListRow(slug: slug, kind: "s3", bucket: "b", urlPrefix: "", endpoint: endpoint)
    }
    let one = "https://one.r2.cloudflarestorage.com"
    let two = "https://two.r2.cloudflarestorage.com"
    let other = "https://s3.example.com"
    #expect(DeviceSetupModel.suggestedEndpoint([row("a", one), row("b", one), row("c", other)]) == one)
    #expect(DeviceSetupModel.suggestedEndpoint([row("a", one), row("b", two)]) == "")
    #expect(DeviceSetupModel.suggestedEndpoint([row("c", other)]) == "")
  }

  @Test("Allowing deletions runs the tool's own question, then asks what is still closed")
  func allowDeletes() async throws {
    let tool = FakeSyncTool { call in
      switch call.arguments.first {
      case "status": FakeSyncTool.status(["noDeleteAccess": ["images"]])
      case "devices": FakeSyncTool.devices()
      default: SyncToolOutput(status: 0, output: #"{"noDeleteAccess":["images"]}"#)
      }
    }
    let model = DevicesModel(tool: tool)
    await model.refresh()
    await model.allowDeletes()
    #expect(tool.calls.contains { $0.arguments == ["allow-deletes", "--json"] })
    #expect(model.hasAskedToDelete && model.failure == nil)
    #expect(
      DeviceWords.deleting(["images"], asked: true)
        == "Still no access to images. Choose Always Allow.")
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
    #expect(DeviceWords.keys(phones[4]) == ["Syncing · ending 4F2A", "Images · ending 91C0"])
    var one = phones[4]
    one.uploadKeyHint = one.keyHint
    #expect(DeviceWords.keys(one) == ["Ending 4F2A"] && !DeviceWords.hasTwoKeys(one))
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
    answer: SyncToolOutput = SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:abc"}"#),
    macKeyHint: String? = nil
  ) -> (DevicePairingModel, FakeSyncTool) {
    let tool = FakeSyncTool { _ in answer }
    let model = DevicePairingModel(
      client: SyncToolClient(tool: tool), syncBucket: "pinax-sync", macKeyHint: macKeyHint,
      backends: backends, sleep: sleep)
    model.accessKeyID = "phone-id"
    model.secretAccessKey = "phone-secret"
    return (model, tool)
  }

  private func sent(_ tool: FakeSyncTool) throws -> [String: Any] {
    let input = try #require(tool.calls.last?.input)
    return try #require(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
  }

  @Test("One token serves both buckets unless a token for each is asked for")
  func uploads() async throws {
    let (model, tool) = pairing()
    #expect(model.allowsUploads && !model.usesSeparateTokens && model.canSubmit)
    #expect(model.permission == "Object Read & Write" && model.buckets == ["pinax-sync", "images"])
    await model.makeCode { true }
    let upload = try #require(try sent(tool)["upload"] as? [String: String])
    #expect(
      upload == ["backend": "r2", "accessKeyID": "phone-id", "secretAccessKey": "phone-secret"])

    let (viewing, viewTool) = pairing()
    viewing.allowsUploads = false
    #expect(viewing.permission == "Object Read only" && viewing.buckets == ["pinax-sync"])
    await viewing.makeCode { true }
    #expect(try sent(viewTool)["upload"] == nil)

    let (two, twoTool) = pairing()
    two.usesSeparateTokens = true
    #expect(!two.canSubmit)
    two.uploadAccessKeyID = "upload-id"
    two.uploadSecretAccessKey = "upload-secret"
    #expect(two.canSubmit)
    await two.makeCode { true }
    #expect((try sent(twoTool)["upload"] as? [String: String])?["accessKeyID"] == "upload-id")

    // Without an image bucket there is nothing to upload to.
    let none = DevicePairingModel(
      client: SyncToolClient(tool: nil), syncBucket: "pinax-sync", backends: [])
    #expect(!none.allowsUploads && none.buckets == ["pinax-sync"])
  }

  @Test("Keys in each other's fields are named, other shapes are left alone")
  func swappedKeys() {
    let id = String(repeating: "a1", count: 16)
    let secret = String(repeating: "b2", count: 32)
    let right = KeyProblem(accessKeyID: " \(id)\n", secretAccessKey: secret)
    #expect(right.accessKeyID == nil && right.secretAccessKey == nil)
    #expect(KeyProblem(accessKeyID: secret, secretAccessKey: id).accessKeyID == KeyProblem.swapped)
    #expect(KeyProblem(accessKeyID: "", secretAccessKey: id).secretAccessKey == KeyProblem.swapped)
    let other = KeyProblem(accessKeyID: "AKIAEXAMPLE", secretAccessKey: "not/hex+at+all")
    #expect(other.accessKeyID == nil && other.secretAccessKey == nil)
  }

  @Test("The end of the Mac's key is pointed out, and the tool still decides")
  func macKeyAdvice() {
    let (model, _) = pairing(macKeyHint: "7f51")
    #expect(model.accessKeyIDMessage(.syncing) == nil)
    model.accessKeyID = "0000007f51 "
    #expect(model.accessKeyIDMessage(.syncing) == SyncToolClient.macToken && model.canSubmit)
    #expect(model.accessKeyIDMessage(.images) == nil)
  }

  @Test("A refusal is shown by what it is about, and goes once that is being changed")
  func refusalPlaces() async {
    func refused(
      _ message: String, separate: Bool = false, hint: String? = nil
    ) async -> DevicePairingModel {
      let (model, _) = pairing(answer: FakeSyncTool.refusal(message), macKeyHint: hint)
      model.usesSeparateTokens = separate
      model.uploadAccessKeyID = "upload-7f51"
      model.uploadSecretAccessKey = "upload-secret"
      await model.makeCode { true }
      return model
    }
    let mac = "That is the Mac's token. Make a separate one for the phone."
    let single = await refused(mac)
    #expect(single.accessKeyIDMessage(.syncing) == SyncToolClient.macToken)
    #expect(single.footerError == nil)
    let second = await refused(mac, separate: true, hint: "7f51")
    #expect(second.refusal?.place == .accessKeyID(.images))

    let sync = await refused("The phone's sync token cannot read the bucket pinax-sync.")
    #expect(sync.cardError(.syncing) == SyncToolClient.cannotRead("pinax-sync"))
    let write = await refused(
      "The phone's sync token needs Object Read & Write on the bucket pinax-sync.", separate: true)
    #expect(write.cardError(.syncing) == SyncToolClient.cannotWrite("pinax-sync"))
    let images = "The upload token cannot read the image bucket images."
    #expect(await refused(images).cardError(.syncing) == SyncToolClient.cannotRead("images"))
    let apart = await refused(images, separate: true)
    #expect(apart.cardError(.images) == SyncToolClient.cannotRead("images"))

    apart.uploadAccessKeyID = "upload-7f52"
    #expect(apart.error == nil)
    single.usesSeparateTokens = true
    #expect(single.error == nil)
  }

  @Test("The code hides after its time, is shown again on request, and is gone once closed")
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

  // MARK: - Forms stay

  private static let phone: [String: Any?] = [:]
  private static let pending: [String: Any?] = [
    "id": "code", "name": "iPhone", "isSeen": false, "model": nil, "lastSeenAt": nil,
  ]

  /// A tool whose list of phones changes, and that makes codes.
  private final class Phones: @unchecked Sendable {
    private let lock = NSLock()
    private var output = FakeSyncTool.devices()
    private var fails = false

    func set(_ phones: [[String: Any?]]) {
      lock.withLock { output = FakeSyncTool.devices(phones) }
    }
    func fail() { lock.withLock { fails = true } }

    func answer(_ call: FakeSyncTool.Call) -> SyncToolOutput {
      lock.withLock {
        switch call.arguments.first {
        case "status":
          fails
            ? FakeSyncTool.refusal("Something odd.")
            : FakeSyncTool.status(["endpoint": "https://account.r2.cloudflarestorage.com"])
        case "devices": output
        case "pair": SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:abc"}"#)
        default: SyncToolOutput(status: 0, output: "Done.")
        }
      }
    }
  }

  private func showingCode(
    _ phones: Phones = Phones()
  ) async throws -> (DevicesModel, DevicePairingModel) {
    let model = DevicesModel(tool: FakeSyncTool { phones.answer($0) })
    await model.refresh()
    model.beginPairing(backends: backends)
    let pairing = try #require(model.pairing)
    pairing.accessKeyID = "phone-id"
    pairing.secretAccessKey = "phone-secret"
    await pairing.makeCode(listed: model.devices) { true }
    #expect(pairing.step == .code && pairing.isCodeVisible)
    return (model, pairing)
  }

  @Test("Leaving the page keeps typed keys and the code, covered; closing the window drops both")
  func formsOutliveThePage() async throws {
    let (model, pairing) = try await showingCode()
    model.stopRefreshing()
    #expect(model.pairing === pairing && pairing.code != nil && !pairing.isCodeVisible)
    model.startRefreshing()
    #expect(pairing.code != nil && !pairing.isCodeVisible)
    model.close()
    #expect(model.pairing == nil && pairing.code == nil)

    model.beginTokenChange()
    let setup = try #require(model.setup)
    setup.secretAccessKey = "typed"
    model.stopRefreshing()
    #expect(model.setup === setup && setup.secretAccessKey == "typed")
    model.close()
    #expect(model.setup == nil && setup.secretAccessKey.isEmpty)
  }

  @Test("One form at a time: opening another changes nothing")
  func oneForm() async throws {
    let model = DevicesModel(tool: FakeSyncTool { [phones = Phones()] in phones.answer($0) })
    await model.refresh()
    #expect(!model.isFormOpen)
    model.beginPairing(backends: backends)
    let pairing = try #require(model.pairing)
    pairing.secretAccessKey = "typed"
    model.beginSetup(open: library)
    model.beginTokenChange()
    model.beginPairing(backends: [])
    #expect(model.setup == nil && model.pairing === pairing && pairing.secretAccessKey == "typed")
    model.endPairing()
    model.beginSetup(open: library)
    let setup = try #require(model.setup)
    model.beginTokenChange()
    model.beginPairing(backends: backends)
    #expect(model.setup === setup && model.pairing == nil && model.isFormOpen)
    model.cancelSetup()
    #expect(!model.isFormOpen)
  }

  @Test("Opening a phone and an answer that fails leave the form alone")
  func formSurvivesTheRest() async throws {
    let phones = Phones()
    phones.set([Self.phone])
    let (model, pairing) = try await showingCode(phones)
    model.selectedDeviceID = "phone"
    model.selectedDeviceID = nil
    phones.fail()
    await model.refresh()
    #expect(model.status != nil && model.pairing === pairing && pairing.isCodeVisible)
  }

  @Test("The code's own entry waits out of the list; the phone that answers ends the pairing")
  func phoneAnswers() async throws {
    let phones = Phones()
    let old = Self.phone.merging(["id": "old", "name": "Old"]) { $1 }
    phones.set([old])
    let (model, pairing) = try await showingCode(phones)
    phones.set([old, Self.pending])
    await model.refresh()
    #expect(model.devices.count == 2 && model.listedDevices.map(\.id) == ["old"])
    #expect(pairing.step == .code && pairing.isCodeVisible)
    phones.set([old, Self.phone])
    await model.refresh()
    #expect(pairing.step == .paired("iPhone 17 Pro") && pairing.code == nil)
    #expect(model.listedDevices.count == 2)
    model.endPairing()
    #expect(!model.isFormOpen)
  }

  @Test("A phone paired again is noticed by its new date")
  func phonePairedAgain() async throws {
    let phones = Phones()
    phones.set([Self.phone])
    let (model, pairing) = try await showingCode(phones)
    await model.refresh()
    #expect(pairing.step == .code)
    phones.set([["pairedAt": "2026-08-01T10:06:00Z"]])
    await model.refresh()
    #expect(pairing.step == .paired("iPhone 17 Pro"))
  }

  @Test("A code that arrives while another page is open is covered")
  func codeArrivesOnAnotherPage() async throws {
    let model = DevicesModel(tool: FakeSyncTool { [phones = Phones()] in phones.answer($0) })
    await model.refresh()
    model.beginPairing(backends: backends)
    let pairing = try #require(model.pairing)
    pairing.accessKeyID = "phone-id"
    pairing.secretAccessKey = "phone-secret"
    model.submitPairing { true }
    for _ in 0..<200 where pairing.code == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(pairing.code != nil && !pairing.isCodeVisible)
  }

  // MARK: - Saved iPhone token & shared keys

  @Test("Shared with matches both keyHint and uploadKeyHint on seen devices only")
  func sharedWithDevices() async throws {
    let list = FakeSyncTool.devices([
      ["id": "a", "name": "iPhone 17 Pro", "keyHint": "3f8a", "uploadKeyHint": "3f8a"],
      ["id": "b", "name": "iPhone 16e", "keyHint": "3f8a", "uploadKeyHint": "3f8a"],
      ["id": "c", "name": "iPhone Split", "keyHint": "3f8a", "uploadKeyHint": "9c21"],
      ["id": "d", "name": "iPhone View", "kind": "view", "keyHint": "3f8a", "uploadKeyHint": nil],
      ["id": "e", "name": "Pending", "isSeen": false, "keyHint": "3f8a", "uploadKeyHint": "3f8a"],
      ["id": "f", "name": "Legacy A", "keyHint": nil, "uploadKeyHint": nil],
      ["id": "g", "name": "Legacy B", "keyHint": nil, "uploadKeyHint": nil],
      ["id": "h", "name": "iPhone Mini", "keyHint": "3f8a", "uploadKeyHint": "3f8a"],
    ])
    let model = DevicesModel(tool: FakeSyncTool.answering(devices: list))
    await model.refresh()
    let byID = Dictionary(uniqueKeysWithValues: model.devices.map { ($0.id, $0) })

    #expect(
      DeviceWords.sharedWith(try #require(byID["a"]), among: model.devices)
        == "Shared with iPhone 16e, iPhone Mini.")
    #expect(
      DeviceWords.sharedWith(try #require(byID["b"]), among: model.devices)
        == "Shared with iPhone 17 Pro, iPhone Mini.")
    #expect(DeviceWords.sharedWith(try #require(byID["c"]), among: model.devices) == nil)
    #expect(DeviceWords.sharedWith(try #require(byID["d"]), among: model.devices) == nil)
    #expect(DeviceWords.sharedWith(try #require(byID["e"]), among: model.devices) == nil)
    #expect(DeviceWords.sharedWith(try #require(byID["f"]), among: model.devices) == nil)
  }

  @Test("iPhone token words cover none, single, split, locked, and editing states")
  func phoneTokenWords() {
    let none = SyncStatus.PhoneToken(state: .none)
    #expect(DeviceWords.phoneTokenSubtitle(none) == "Saved when you pair an iPhone.")
    #expect(DeviceWords.phoneTokenValues(none) == ["None"])

    let singleEdit = SyncStatus.PhoneToken(
      state: .saved, keyHint: "3f8a", uploadKeyHint: "3f8a", canEdit: true)
    #expect(
      DeviceWords.phoneTokenSubtitle(singleEdit) == "Used to pair iPhones. Upload and edit.")
    #expect(DeviceWords.phoneTokenValues(singleEdit) == ["Ending 3f8a"])
    #expect(
      DeviceWords.phoneTokenSubtitle(singleEdit, isEditing: true)
        == "Paired iPhones keep their own keys until you delete them in Cloudflare.")

    let viewOnly = SyncStatus.PhoneToken(state: .saved, keyHint: "3f8a", canEdit: false)
    #expect(DeviceWords.phoneTokenSubtitle(viewOnly) == "Used to pair iPhones. View only.")

    let split = SyncStatus.PhoneToken(
      state: .saved, keyHint: "3f8a", uploadKeyHint: "9c21", canEdit: true)
    #expect(DeviceWords.phoneTokenSubtitle(split) == "Used to pair iPhones.")
    #expect(
      DeviceWords.phoneTokenValues(split)
        == ["Syncing · ending 3f8a", "Images · ending 9c21"])

    let locked = SyncStatus.PhoneToken(state: .locked, canEdit: true)
    #expect(DeviceWords.phoneTokenValues(locked) == ["Locked"])
  }

  private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ value: Value) { storage = value }
    var value: Value {
      get { lock.withLock { storage } }
      set { lock.withLock { storage = newValue } }
    }
  }

  @Test("First-time pairing with phoneToken none sends remember and refreshes status")
  func pairingWithRemember() async throws {
    let saved = Box(false)
    let tool = FakeSyncTool { call in
      switch call.arguments.first {
      case "status":
        return FakeSyncTool.status([
          "phoneToken": saved.value
            ? ["state": "saved", "keyHint": "3f8a", "uploadKeyHint": "3f8a", "canEdit": true]
            : ["state": "none"]
        ])
      case "devices":
        return FakeSyncTool.devices()
      case "pair":
        saved.value = true
        return SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:new"}"#)
      default:
        return SyncToolOutput(status: 0, output: "Done.")
      }
    }
    let model = DevicesModel(tool: tool)
    model.startRefreshing()
    for _ in 0..<200 where model.status == nil { try await Task.sleep(for: .milliseconds(5)) }

    model.beginPairing(backends: backends)
    let pairing = try #require(model.pairing)
    #expect(pairing.showsRememberToggle && pairing.remember)
    pairing.accessKeyID = "phone-id"
    pairing.secretAccessKey = "phone-secret"
    await pairing.makeCode(listed: model.devices) { true }
    #expect(pairing.step == .code && !pairing.issuedFromSavedToken)
    let sentPair = try sent(tool)
    #expect(sentPair["remember"] as? Bool == true)

    for _ in 0..<200 where model.status?.phoneToken?.state != .saved {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(model.status?.phoneToken?.keyHint == "3f8a")
    model.close()
  }

  @Test("Saved-token pairing issues code directly, and handles refused, locked, cancelled, offline, and Use Another Token")
  func savedTokenPairingAndReasons() async throws {
    enum Mode { case ok, refused, locked, cancelled, offline }
    let mode = Box(Mode.refused)
    let tokenHint = Box("3f8a")

    let tool = FakeSyncTool { call in
      switch call.arguments.first {
      case "status":
        return FakeSyncTool.status([
          "phoneToken": [
            "state": "saved", "keyHint": tokenHint.value, "uploadKeyHint": tokenHint.value,
            "canEdit": true,
          ]
        ])
      case "devices":
        return FakeSyncTool.devices()
      case "token" where call.arguments.dropFirst().first == "set":
        tokenHint.value = "9b12"
        return SyncToolOutput(
          status: 0, output: #"{"keyHint":"9b12","uploadKeyHint":"9b12"}"#)
      case "token" where call.arguments.dropFirst().first == "remove":
        return SyncToolOutput(status: 0, output: #"{"removed":true}"#)
      case "pair":
        let input = call.input ?? ""
        if input.contains(#""saved":true"#) {
          switch mode.value {
          case .ok:
            return SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:saved"}"#)
          case .refused:
            // Intentionally put misleading words in the message to verify selection is by reason.
            return FakeSyncTool.refusal("Offline.", reason: "refused")
          case .locked:
            return FakeSyncTool.refusal("Refused.", reason: "locked")
          case .cancelled:
            return FakeSyncTool.refusal("Cancelled.", reason: "cancelled")
          case .offline:
            return FakeSyncTool.refusal("Cloudflare refused.", reason: "offline")
          }
        }
        return SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:oneoff"}"#)
      default:
        return SyncToolOutput(status: 0, output: "Done.")
      }
    }

    let model = DevicesModel(tool: tool)
    await model.refresh()

    // 1. Offline -> failure(.offline) -> Try Again -> ok
    mode.value = .offline
    await model.pairWithSavedToken(backends: backends) { true }
    var pairing = try #require(model.pairing)
    guard case .failed(let offlineFailure) = pairing.step else {
      Issue.record("Expected offline failure step")
      return
    }
    #expect(offlineFailure.kind == .offline)

    // Use Another Token -> Cancel returns to the previous failure view.
    pairing.useAnotherToken()
    #expect(pairing.step == .form && pairing.isOneOffToken && !pairing.showsRememberToggle)
    pairing.cancel()
    #expect(pairing.step == .failed(offlineFailure))

    mode.value = .ok
    await pairing.runRetrySaved { true }
    #expect(pairing.step == .code && pairing.issuedFromSavedToken && pairing.isCodeVisible)

    // Use Another Token from .code -> Cancel returns to .code.
    pairing.useAnotherToken()
    #expect(pairing.step == .form && !pairing.isCodeVisible)
    pairing.cancel()
    #expect(pairing.step == .code && pairing.isCodeVisible)

    // Submitting Use Another Token omits remember and clears issuedFromSavedToken.
    pairing.useAnotherToken()
    pairing.accessKeyID = "one-off-id"
    pairing.secretAccessKey = "one-off-secret"
    await pairing.makeCode(listed: model.devices) { true }
    #expect(pairing.step == .code && !pairing.issuedFromSavedToken)
    #expect(try sent(tool)["remember"] == nil)
    model.endPairing()

    // 2. Locked & Cancelled -> failure(.locked) -> Try Again -> ok
    for failureMode in [Mode.locked, Mode.cancelled] {
      mode.value = failureMode
      await model.pairWithSavedToken(backends: backends) { true }
      pairing = try #require(model.pairing)
      guard case .failed(let lockedFailure) = pairing.step else {
        Issue.record("Expected locked failure step")
        return
      }
      #expect(lockedFailure.kind == .locked)
      model.endPairing()
    }

    // 3. Refused -> Change Token… -> Save -> automatically re-pairs and shows QR code
    mode.value = .refused
    await model.pairWithSavedToken(backends: backends) { true }
    pairing = try #require(model.pairing)
    guard case .failed(let refusedFailure) = pairing.step else {
      Issue.record("Expected refused failure step")
      return
    }
    #expect(refusedFailure.kind == .refused && refusedFailure.keyHint == "3f8a")

    model.changeRefusedPhoneToken(backends: backends)
    #expect(model.pairing == nil)
    let phoneTokenForm = try #require(model.phoneToken)
    #expect(phoneTokenForm.isChangingExisting && model.isFormOpen)
    phoneTokenForm.entry.accessKeyID = "new-id"
    phoneTokenForm.entry.secretAccessKey = "new-secret"
    mode.value = .ok
    await phoneTokenForm.save()
    await model.followUp?.value

    #expect(model.phoneToken == nil)
    #expect(model.status?.phoneToken?.keyHint == "9b12")
    let rePaired = try #require(model.pairing)
    #expect(rePaired.step == .code && rePaired.issuedFromSavedToken)
    #expect(rePaired.savedPhoneToken?.keyHint == "9b12")
    model.endPairing()

    // 4. Remove saved token
    await model.removePhoneToken()
    #expect(tool.calls.contains { $0.arguments == ["token", "remove", "--json"] })
    model.close()
  }

  @Test("noToken reason during saved-token pairing refreshes and opens pairing form")
  func noTokenReasonFallsBackToForm() async throws {
    let hasToken = Box(true)
    let tool = FakeSyncTool { call in
      switch call.arguments.first {
      case "status":
        return FakeSyncTool.status([
          "phoneToken": hasToken.value ? ["state": "saved", "keyHint": "3f8a"] : ["state": "none"]
        ])
      case "devices":
        return FakeSyncTool.devices()
      case "pair":
        hasToken.value = false
        return FakeSyncTool.refusal("No saved iPhone token.", reason: "noToken")
      default:
        return SyncToolOutput(status: 0, output: "Done.")
      }
    }
    let model = DevicesModel(tool: tool)
    await model.refresh()
    await model.pairWithSavedToken(backends: backends) { true }
    let pairing = try #require(model.pairing)
    #expect(pairing.step == .form && pairing.showsRememberToggle)
    #expect(model.status?.phoneToken?.state == SyncStatus.PhoneToken.State.none)
    model.close()
  }
}
