import CatalogCore
import Foundation

/// Settings ▸ Devices: whether the library reaches the iPhone, and the two
/// sheets that set syncing up and pair a phone.
@MainActor
public final class DevicesModel: ObservableObject {
  enum State: Equatable {
    /// Before the first answer.
    case checking
    case missingTool
    case outdatedTool
    case notSetUp
    case ready(SyncStatus)
    case failed(String)
  }

  enum Work: Equatable {
    case syncing
    case switchingAutomatic(on: Bool)
  }

  struct Failure: Equatable {
    var work: Work
    var message: String
  }

  @Published private(set) var state = State.checking
  /// An answer is on its way; what is shown is the one before.
  @Published private(set) var isChecking = false
  @Published private(set) var work: Work?
  /// Why the last sync or switch failed, until the next one.
  @Published private(set) var failure: Failure?
  @Published private(set) var setup: DeviceSetupModel?
  @Published private(set) var pairing: DevicePairingModel?

  let client: SyncToolClient
  private var refreshTask: Task<Void, Never>?
  private var generation = 0

  init(tool: (any SyncToolRunning)?) {
    client = SyncToolClient(tool: tool)
  }

  var status: SyncStatus? {
    if case .ready(let status) = state { status } else { nil }
  }

  // MARK: - Status

  /// Asks while the page is on screen; `stopRefreshing` ends it.
  func startRefreshing() {
    guard work == nil else { return }
    refreshTask?.cancel()
    refreshTask = Task { await refresh() }
  }

  /// The page went away. A sync the user asked for goes on: stopping it
  /// halfway helps no one, and its result is there when the page is back.
  func stopRefreshing() {
    refreshTask?.cancel()
    refreshTask = nil
    cancelSetup()
    endPairing()
  }

  func refresh() async {
    generation += 1
    let current = generation
    isChecking = true
    defer { if current == generation { isChecking = false } }
    let answer: State
    do {
      answer = .ready(try await client.status())
    } catch is CancellationError {
      return
    } catch SyncToolError.notInstalled {
      answer = .missingTool
    } catch SyncToolError.needsUpdate {
      answer = .outdatedTool
    } catch SyncToolError.notSetUp {
      answer = .notSetUp
    } catch {
      answer = .failed(UserFacingErrorMessage.resolve(error))
    }
    if current == generation { state = answer }
  }

  // MARK: - Syncing

  func syncNow() async {
    await perform(.syncing) { try await $0.sync() }
  }

  /// Turning it on also replaces an outdated agent.
  func setAutomatic(_ isOn: Bool) async {
    await perform(.switchingAutomatic(on: isOn)) {
      try await isOn ? $0.installAgent() : $0.uninstallAgent()
    }
  }

  /// The switch shows where it was put while the tool works on it.
  var isAutomatic: Bool {
    if case .switchingAutomatic(let isOn) = work { return isOn }
    return status?.agent == .loaded || status?.agent == .outdated
  }

  private func perform(
    _ kind: Work, _ body: @Sendable (SyncToolClient) async throws -> Void
  ) async {
    guard work == nil else { return }
    work = kind
    failure = nil
    refreshTask?.cancel()
    do {
      try await body(client)
    } catch {
      failure = Failure(work: kind, message: UserFacingErrorMessage.resolve(error))
    }
    await refresh()
    work = nil
  }

  // MARK: - Sheets

  /// `open` is the library open in the app. Once another one is synced, the
  /// sheet offers both and keeps the synced one until told otherwise.
  func beginSetup(open: SyncLibrary) {
    var libraries = [open]
    if let status, !open.isSynced(by: status) {
      libraries.insert(SyncLibrary(name: status.libraryName, path: status.catalogPath), at: 0)
    }
    let model = DeviceSetupModel(
      client: client, libraries: libraries, bucket: status?.bucket, isChange: status != nil)
    model.onDone = { [weak self] in
      guard let self else { return }
      cancelSetup()
      failure = nil
      startRefreshing()
    }
    setup = model
  }

  func cancelSetup() {
    setup?.close()
    setup = nil
  }

  func beginPairing(backends: [BackendListRow]) {
    guard let status else { return }
    pairing = DevicePairingModel(client: client, syncBucket: status.bucket, backends: backends)
  }

  func endPairing() {
    pairing?.close()
    pairing = nil
  }
}

struct SyncLibrary: Hashable, Sendable {
  var name: String
  /// Its catalog.
  var path: String

  func isSynced(by status: SyncStatus) -> Bool {
    func real(_ path: String) -> String { URL(filePath: path).resolvingSymlinksInPath().path }
    return real(path) == real(status.catalogPath)
  }
}

/// The Set Up sheet's form.
@MainActor
final class DeviceSetupModel: ObservableObject, Identifiable {
  let libraries: [SyncLibrary]
  /// Syncing was set up before.
  let isChange: Bool
  @Published var library: SyncLibrary
  @Published var endpoint = ""
  @Published var bucket: String
  @Published var accessKeyID = ""
  @Published var secretAccessKey = ""
  @Published private(set) var isWorking = false
  @Published private(set) var error: String?

  var onDone: (() -> Void)?
  private let client: SyncToolClient
  private var task: Task<Void, Never>?

  init(
    client: SyncToolClient, libraries: [SyncLibrary], bucket: String? = nil, isChange: Bool = false
  ) {
    self.client = client
    self.libraries = libraries
    self.isChange = isChange
    library = libraries[0]
    self.bucket = bucket ?? ""
  }

  var canSubmit: Bool {
    !isWorking && [endpoint, bucket, accessKeyID, secretAccessKey].allSatisfy { !$0.trimmed.isEmpty }
  }

  /// R2 shows a bucket's address with the bucket at its end.
  func splitEndpoint() {
    guard let parts = BackendValidation.splitR2Address(endpoint) else { return }
    endpoint = parts.endpoint
    bucket = parts.bucket
  }

  func submit() {
    guard canSubmit else { return }
    task = Task { await setUp() }
  }

  func setUp() async {
    splitEndpoint()
    isWorking = true
    error = nil
    defer { isWorking = false }
    do {
      try await client.setUp(
        SyncSetupRequest(
          library: library.path, endpoint: endpoint.trimmed, bucket: bucket.trimmed,
          accessKeyID: accessKeyID.trimmed, secretAccessKey: secretAccessKey.trimmed))
      clearKeys()
      onDone?()
    } catch is CancellationError {
    } catch {
      self.error = UserFacingErrorMessage.resolve(error)
    }
  }

  func close() {
    // Closing from `onDone` is not a cancellation: the tool has finished.
    task?.cancel()
    task = nil
    clearKeys()
  }

  private func clearKeys() {
    accessKeyID = ""
    secretAccessKey = ""
  }
}

/// The Pair iPhone sheet: the phone's keys, then the code that carries them.
@MainActor
final class DevicePairingModel: ObservableObject, Identifiable {
  /// How long the code stays on screen.
  static let visibleTime = Duration.seconds(120)

  let syncBucket: String
  /// The image buckets the phone may upload to; empty when the synced library
  /// is not the open one.
  let backends: [BackendListRow]

  @Published var accessKeyID = ""
  @Published var secretAccessKey = ""
  @Published var allowsUploads = false
  @Published var backendSlug: String
  @Published var uploadAccessKeyID = ""
  @Published var uploadSecretAccessKey = ""
  @Published private(set) var isWorking = false
  @Published private(set) var error: String?
  @Published private(set) var code: PairingCode?
  @Published private(set) var isCodeVisible = false

  private let client: SyncToolClient
  private let sleep: @Sendable (Duration) async throws -> Void
  private var task: Task<Void, Never>?
  private var hiding: Task<Void, Never>?

  init(
    client: SyncToolClient, syncBucket: String, backends: [BackendListRow],
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.client = client
    self.syncBucket = syncBucket
    self.backends = backends
    self.sleep = sleep
    backendSlug = backends.first?.slug ?? ""
  }

  var imageBucket: String? { backends.first { $0.slug == backendSlug }?.bucket }

  var canSubmit: Bool {
    let keys = [accessKeyID, secretAccessKey]
      + (allowsUploads ? [uploadAccessKeyID, uploadSecretAccessKey] : [])
    return !isWorking && keys.allSatisfy { !$0.trimmed.isEmpty }
  }

  func submit(isAppActive: @escaping @MainActor () -> Bool) {
    guard canSubmit else { return }
    task = Task { await makeCode(isAppActive: isAppActive) }
  }

  /// `isAppActive` is asked when the code arrives, which may be after the
  /// user went to another app.
  func makeCode(isAppActive: @MainActor () -> Bool) async {
    isWorking = true
    error = nil
    defer { isWorking = false }
    do {
      let text = try await client.pair(
        SyncPairingRequest(
          accessKeyID: accessKeyID.trimmed, secretAccessKey: secretAccessKey.trimmed,
          upload: allowsUploads
            ? .init(
              backend: backendSlug, accessKeyID: uploadAccessKeyID.trimmed,
              secretAccessKey: uploadSecretAccessKey.trimmed)
            : nil))
      try Task.checkCancellation()
      guard let code = PairingCode(text) else {
        error = "The code could not be drawn."
        return
      }
      clearKeys()
      self.code = code
      if isAppActive() { showCode() }
    } catch is CancellationError {
    } catch {
      self.error = UserFacingErrorMessage.resolve(error)
    }
  }

  func showCode() {
    guard code != nil else { return }
    isCodeVisible = true
    hiding?.cancel()
    hiding = Task { [weak self, sleep] in
      guard (try? await sleep(Self.visibleTime)) != nil, !Task.isCancelled else { return }
      self?.hideCode()
    }
  }

  func hideCode() {
    hiding?.cancel()
    hiding = nil
    isCodeVisible = false
  }

  func close() {
    task?.cancel()
    task = nil
    hideCode()
    code = nil
    clearKeys()
  }

  private func clearKeys() {
    accessKeyID = ""
    secretAccessKey = ""
    uploadAccessKeyID = ""
    uploadSecretAccessKey = ""
  }
}

extension String {
  fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
