import CatalogCore
import Combine
import Foundation

/// Settings ▸ Devices: whether the library reaches the iPhone, the paired
/// phones, and the two forms that set syncing up and pair one.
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
    case changingDevice
    case installing
    /// The first sync after setting up, then the automatic switch.
    case settingUp(isSwitching: Bool)
    case allowingDeletes
    case stopping
  }

  struct Failure: Equatable {
    var work: Work
    var message: String
    var at = Date()
  }

  @Published private(set) var state = State.checking
  /// Kept while the bucket cannot be asked.
  @Published private(set) var devices: [SyncDevice] = []
  /// Its details are open.
  @Published var selectedDeviceID: SyncDevice.ID?
  /// The phone the user is asked about.
  @Published var forgetting: SyncDevice?
  /// The user is asked whether to stop syncing.
  @Published var isConfirmingStop = false
  /// macOS was asked for the image buckets; what is still closed stayed so.
  @Published private(set) var hasAskedToDelete = false
  /// An answer is on its way; what is shown is the one before.
  @Published private(set) var isChecking = false
  @Published private(set) var work: Work?
  /// Why the last sync or switch failed, until the next one.
  @Published private(set) var failure: Failure?
  /// The open form. Only one of the two is ever open, and what was typed or
  /// drawn in it stays until its own button, or the window's, closes it.
  @Published private(set) var setup: DeviceSetupModel?
  @Published private(set) var pairing: DevicePairingModel?

  /// Why the installed tool, older than the app's, could not be replaced.
  @Published private(set) var updateProblem: String?

  let client: SyncToolClient
  /// The update begun at launch; gives its problem.
  private var update: Task<String?, Never>?
  private static let refreshInterval = Duration.seconds(60)
  /// While someone is scanning a code.
  private static let pairingInterval = Duration.seconds(10)

  private var refreshTask: Task<Void, Never>?
  private var isShown = false
  private var pairingSteps: AnyCancellable?
  private var run: Task<Void, any Error>?
  /// What a first setup goes on to do.
  private(set) var followUp: Task<Void, Never>?
  private var generation = 0

  /// An installed tool older than the app's is replaced at once, quietly.
  init(tool: (any SyncToolRunning)?) {
    client = SyncToolClient(tool: tool)
    guard let tool else { return }
    update = Task.detached {
      do {
        try await tool.updateIfOlder()
        return nil
      } catch {
        return UserFacingErrorMessage.resolve(error)
      }
    }
  }

  /// Nothing is asked of the tool before the update is through.
  private func finishUpdate() async {
    guard let update else { return }
    let problem = await update.value
    // Another caller may have taken it already.
    if self.update != nil {
      self.update = nil
      updateProblem = problem
    }
  }

  var status: SyncStatus? {
    if case .ready(let status) = state { status } else { nil }
  }

  // MARK: - Status

  /// Asks while the page is on screen, now and then as often as the Mac
  /// syncs; `stopRefreshing` ends it.
  func startRefreshing() {
    isShown = true
    guard work == nil || state == .checking else { return }
    keepRefreshing(after: .zero)
  }

  private func keepRefreshing(after delay: Duration) {
    refreshTask?.cancel()
    refreshTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      while !Task.isCancelled, let self {
        await refresh()
        try? await Task.sleep(for: interval)
      }
    }
  }

  private var interval: Duration {
    pairing?.isCodeVisible == true ? Self.pairingInterval : Self.refreshInterval
  }

  private func refreshIfShown() {
    if isShown { startRefreshing() }
  }

  /// The page went away. A sync the user asked for goes on: stopping it
  /// halfway helps no one, and its result is there when the page is back. So
  /// is an open form, its code covered.
  func stopRefreshing() {
    isShown = false
    refreshTask?.cancel()
    refreshTask = nil
    pairing?.hideCode()
  }

  /// The settings window closed: its forms and their keys go.
  func close() {
    stopRefreshing()
    cancelSetup()
    endPairing()
  }

  func refresh() async {
    await finishUpdate()
    if updateProblem != nil {
      // Until the old tool is gone, by the button or by other hands.
      if client.isInstalled, client.canInstall {
        state = .outdatedTool
        return
      }
      updateProblem = nil
    }
    generation += 1
    let current = generation
    isChecking = true
    defer { if current == generation { isChecking = false } }
    let answer: State
    var list: SyncDeviceList?
    do {
      let status = try await client.status()
      do {
        list = try await client.devices()
      } catch SyncToolError.failed where status.tokenState != nil {
        // Without its token the tool cannot ask; the page must still offer a new one.
      }
      answer = .ready(status)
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
    guard current == generation else { return }
    // An open form outlasts an answer that did not come.
    if case .failed = answer, isFormOpen, status != nil { return }
    if let list, devices != list.devices { devices = list.devices }
    if list != nil { pairing?.lookForPhone(in: devices) }
    if answer == .notSetUp {
      endPairing()
      devices = []
      selectedDeviceID = nil
      hasAskedToDelete = false
    }
    if let failure, failure.work == .syncing, case .ready(let status) = answer,
      let last = status.lastRun, last.error == nil, last.startedAt > failure.at
    {
      self.failure = nil
    }
    state = answer
  }

  // MARK: - Syncing

  func syncNow() async {
    let run = sharedRun()
    await perform(.syncing) { _ in try await run.value }
  }

  /// One run of the tool at a time: whoever asks meanwhile gets the same.
  private func sharedRun() -> Task<Void, any Error> {
    if let run { return run }
    let task = Task {
      defer { run = nil }
      try await client.sync()
    }
    run = task
    return task
  }

  static let refreshLimit = Duration.seconds(15)

  /// View ▸ Refresh syncs first, where syncing is set up. After `limit` the run
  /// goes on by itself. False when it failed; the page says why.
  func syncForRefresh(atMost limit: Duration = DevicesModel.refreshLimit) async -> Bool {
    let run = sharedRun()
    // Otherwise the page's own work says how it went.
    let isAlone = work == nil
    if isAlone { work = .syncing }
    let finished = Task {
      var succeeded = true
      do {
        try await run.value
        if isAlone, failure?.work == .syncing { failure = nil }
      } catch SyncToolError.notInstalled, SyncToolError.notSetUp, SyncToolError.needsUpdate {
      } catch {
        succeeded = false
        if isAlone {
          failure = Failure(work: .syncing, message: UserFacingErrorMessage.resolve(error))
        }
      }
      if isAlone {
        work = nil
        if isShown { keepRefreshing(after: .zero) }
      }
      return succeeded
    }
    let (answers, answer) = AsyncStream<Bool>.makeStream()
    let timer = Task {
      try? await Task.sleep(for: limit)
      answer.yield(true)
    }
    defer { timer.cancel() }
    Task { answer.yield(await finished.value) }
    return await answers.first { _ in true } ?? true
  }

  // MARK: - iPhones

  /// Without the entry the tool makes for the code on screen, which would push
  /// the code down while it is scanned.
  var listedDevices: [SyncDevice] {
    guard let pairing else { return devices }
    return devices.filter { !pairing.isWaiting(for: $0) }
  }

  func rename(_ device: SyncDevice, to name: String) async {
    await perform(.changingDevice) { try await $0.rename(device.id, to: name) }
  }

  func setPaused(_ isPaused: Bool, _ device: SyncDevice) async {
    await perform(.changingDevice) { try await $0.setPaused(isPaused, device.id) }
  }

  /// `device` as the user was asked about it: only changes it named are dropped.
  func forget(_ device: SyncDevice) async {
    await perform(.changingDevice) {
      try await $0.forget(device.id, droppingChanges: (device.waiting ?? 0) > 0)
    }
  }

  // MARK: - Automatic syncing

  /// Turning it on also replaces an outdated agent.
  func setAutomatic(_ isOn: Bool) async {
    await perform(.switchingAutomatic(on: isOn)) {
      try await isOn ? $0.installAgent() : $0.uninstallAgent()
    }
  }

  /// The switch shows where it was put while the tool works on it.
  var isAutomatic: Bool {
    if case .switchingAutomatic(let isOn) = work { return isOn }
    if work == .settingUp(isSwitching: true) { return true }
    return status?.agent == .loaded || status?.agent == .outdated
  }

  // MARK: - The tool

  var canInstall: Bool { client.canInstall }
  var isBundled: Bool { client.isBundled }

  /// Installs or updates it, then asks again what there is.
  func install() async {
    await perform(.installing) { try await $0.install() }
    if state == .outdatedTool, failure == nil {
      failure = Failure(
        work: .installing,
        message: isBundled
          ? "The installed tool does not match this Pinax. Update Pinax."
          : "The tool built is still too old. Update pinax-ios first.")
    }
  }

  func allowDeletes() async {
    await perform(.allowingDeletes) { try await $0.allowDeletes() }
    hasAskedToDelete = true
  }

  func stopSyncing() async {
    await perform(.stopping) { try await $0.reset() }
  }

  /// A new setup publishes at once and keeps doing so, so that pairing is next.
  /// A failure leaves the setup, with Sync Now and the switch to try again.
  private func finishSetup() async {
    guard work == nil else { return refreshIfShown() }
    work = .settingUp(isSwitching: false)
    failure = nil
    refreshTask?.cancel()
    await refresh()
    var step = Work.syncing
    do {
      try await sharedRun().value
      step = .switchingAutomatic(on: true)
      work = .settingUp(isSwitching: true)
      try await client.installAgent()
    } catch {
      failure = Failure(work: step, message: UserFacingErrorMessage.resolve(error))
    }
    await refresh()
    work = nil
    if isShown { keepRefreshing(after: interval) }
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
    if isShown { keepRefreshing(after: interval) }
  }

  // MARK: - Forms

  /// Opening another form would drop the keys typed in this one.
  var isFormOpen: Bool { setup != nil || pairing != nil }

  /// `open` is the library open in the app. Once another one is synced, the
  /// form offers both and keeps the synced one until told otherwise.
  /// `backends` are the open library's, which tell the account for a new setup.
  func beginSetup(open: SyncLibrary, backends: [BackendListRow] = []) {
    var libraries = [open]
    if let status, !open.isSynced(by: status) {
      libraries.insert(SyncLibrary(name: status.libraryName, path: status.catalogPath), at: 0)
    }
    present(
      DeviceSetupModel(
        client: client, libraries: libraries, purpose: status == nil ? .first : .change,
        endpoint: status == nil
          ? DeviceSetupModel.suggestedEndpoint(backends) : status?.endpoint ?? "",
        bucket: status?.bucket ?? ""))
  }

  /// Only the Mac's token; library and bucket stay, so phones stay paired.
  func beginTokenChange() {
    guard let status, let endpoint = status.endpoint else { return }
    present(
      DeviceSetupModel(
        client: client,
        libraries: [SyncLibrary(name: status.libraryName, path: status.catalogPath)],
        purpose: .token, endpoint: endpoint, bucket: status.bucket))
  }

  private func present(_ model: DeviceSetupModel) {
    guard !isFormOpen else { return }
    model.onDone = { [weak self, purpose = model.purpose] in
      guard let self else { return }
      cancelSetup()
      failure = nil
      if purpose == .first {
        followUp = Task { await self.finishSetup() }
      } else {
        refreshIfShown()
      }
    }
    setup = model
  }

  func cancelSetup() {
    setup?.close()
    setup = nil
  }

  func beginPairing(backends: [BackendListRow]) {
    guard let status, !isFormOpen else { return }
    let model = DevicePairingModel(
      client: client, syncBucket: status.bucket, macKeyHint: status.keyHint, backends: backends)
    // The page around the form moves with its steps.
    pairingSteps = model.$step.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] step in
      guard let self else { return }
      objectWillChange.send()
      if step == .code, isShown, work == nil { keepRefreshing(after: Self.pairingInterval) }
    }
    pairing = model
  }

  /// The code is shown at once only to someone looking at the page.
  func submitPairing(isAppActive: @escaping @MainActor () -> Bool) {
    pairing?.submit(listed: devices) { [weak self] in isAppActive() && self?.isShown == true }
  }

  func endPairing() {
    pairingSteps = nil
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

/// The form that sets syncing up, or changes it.
@MainActor
final class DeviceSetupModel: ObservableObject, Identifiable {
  enum Purpose: Equatable {
    case first
    case change
    /// The Mac's token alone.
    case token
  }

  let libraries: [SyncLibrary]
  let purpose: Purpose
  @Published var library: SyncLibrary
  @Published var endpoint: String { didSet { edited(oldValue != endpoint) } }
  @Published var bucket: String { didSet { edited(oldValue != bucket) } }
  @Published var accessKeyID = "" { didSet { edited(oldValue != accessKeyID) } }
  @Published var secretAccessKey = "" { didSet { edited(oldValue != secretAccessKey) } }
  @Published private(set) var isWorking = false
  @Published private(set) var error: String?

  var onDone: (() -> Void)?
  private let client: SyncToolClient
  private var task: Task<Void, Never>?

  init(
    client: SyncToolClient, libraries: [SyncLibrary], purpose: Purpose = .first,
    endpoint: String = "", bucket: String = ""
  ) {
    self.client = client
    self.libraries = libraries
    self.purpose = purpose
    library = libraries[0]
    self.endpoint = endpoint
    self.bucket = bucket
  }

  /// The R2 endpoint the image buckets share, which is normally the account the
  /// sync bucket is in too. Nothing when there are none, or more than one.
  static func suggestedEndpoint(_ backends: [BackendListRow]) -> String {
    let endpoints = Set(
      backends.map(\.endpoint).filter {
        URL(string: $0)?.host()?.hasSuffix(".r2.cloudflarestorage.com") == true
      })
    return endpoints.count == 1 ? endpoints.first ?? "" : ""
  }

  private func edited(_ changed: Bool) {
    if changed { error = nil }
  }

  var keyProblem: KeyProblem {
    KeyProblem(accessKeyID: accessKeyID, secretAccessKey: secretAccessKey)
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

/// What is plainly wrong with a pair of keys, by R2's shapes: an Access Key ID
/// is 32 hex characters, a Secret Access Key 64. Anything else may be another
/// store's.
struct KeyProblem: Equatable {
  static let swapped = "The two keys are swapped."

  var accessKeyID: String?
  var secretAccessKey: String?

  init(accessKeyID: String, secretAccessKey: String) {
    func isHex(_ text: String, _ count: Int) -> Bool {
      let text = text.trimmed
      return text.count == count && text.allSatisfy(\.isHexDigit)
    }
    if isHex(accessKeyID, 64) {
      self.accessKeyID = Self.swapped
    } else if isHex(secretAccessKey, 32) {
      self.secretAccessKey = Self.swapped
    }
  }
}

/// Pair iPhone: the phone's keys, then the code that carries them.
@MainActor
final class DevicePairingModel: ObservableObject, Identifiable {
  /// How long the code stays on screen.
  static let visibleTime = Duration.seconds(120)

  /// What the two pairs of fields are for.
  enum KeyUse: Equatable {
    /// Also both uses, when one token serves them.
    case syncing
    case images
  }

  enum Step: Equatable {
    case form
    case code
    /// The phone with this name answered.
    case paired(String)
  }

  /// Where the tool's refusal is shown.
  enum Place: Equatable {
    case footer
    /// Under the Access Key ID field.
    case accessKeyID(KeyUse)
    /// Under the card with that token's fields.
    case card(KeyUse)
  }

  struct Refusal: Equatable {
    var message: String
    var place: Place
  }

  let syncBucket: String
  /// The end of the Mac's Access Key ID, when the tool tells.
  let macKeyHint: String?
  /// The image buckets the phone may upload to; empty when the synced library
  /// is not the open one.
  let backends: [BackendListRow]

  @Published var accessKeyID = "" { didSet { edited(oldValue != accessKeyID) } }
  @Published var secretAccessKey = "" { didSet { edited(oldValue != secretAccessKey) } }
  @Published var allowsUploads: Bool { didSet { edited(oldValue != allowsUploads) } }
  /// A token for each bucket, as buckets in different accounts need.
  @Published var usesSeparateTokens = false {
    didSet { edited(oldValue != usesSeparateTokens) }
  }
  @Published var backendSlug: String { didSet { edited(oldValue != backendSlug) } }
  @Published var uploadAccessKeyID = "" { didSet { edited(oldValue != uploadAccessKeyID) } }
  @Published var uploadSecretAccessKey = "" {
    didSet { edited(oldValue != uploadSecretAccessKey) }
  }
  @Published private(set) var isWorking = false
  @Published private(set) var refusal: Refusal?
  @Published private(set) var step = Step.form
  @Published private(set) var code: PairingCode?
  @Published private(set) var isCodeVisible = false

  private let client: SyncToolClient
  private let sleep: @Sendable (Duration) async throws -> Void
  private var task: Task<Void, Never>?
  private var hiding: Task<Void, Never>?
  /// The list before the code was asked for; nil while none is.
  private var known: [SyncDevice]?

  init(
    client: SyncToolClient, syncBucket: String, macKeyHint: String? = nil,
    backends: [BackendListRow],
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.client = client
    self.syncBucket = syncBucket
    self.macKeyHint = macKeyHint
    self.backends = backends
    self.sleep = sleep
    allowsUploads = !backends.isEmpty
    backendSlug = backends.first?.slug ?? ""
  }

  var imageBucket: String? { backends.first { $0.slug == backendSlug }?.bucket }

  var hasSeparateTokens: Bool { allowsUploads && usesSeparateTokens }

  var permission: String { allowsUploads ? "Object Read & Write" : "Object Read only" }

  /// The buckets the one token is for.
  var buckets: [String] {
    guard allowsUploads, let imageBucket, imageBucket != syncBucket else { return [syncBucket] }
    return [syncBucket, imageBucket]
  }

  var error: String? { refusal?.message }

  /// What to say under the Access Key ID field of `use`. The Mac's hint only
  /// advises: the tool decides.
  func accessKeyIDMessage(_ use: KeyUse) -> String? {
    if let refusal, refusal.place == .accessKeyID(use) { return refusal.message }
    if let swapped = keyProblem(use).accessKeyID { return swapped }
    return isMacKey(use == .syncing ? accessKeyID : uploadAccessKeyID)
      ? SyncToolClient.macToken : nil
  }

  func secretAccessKeyMessage(_ use: KeyUse) -> String? { keyProblem(use).secretAccessKey }

  func cardError(_ use: KeyUse) -> String? {
    refusal?.place == .card(use) ? refusal?.message : nil
  }

  var footerError: String? { refusal?.place == .footer ? refusal?.message : nil }

  private func keyProblem(_ use: KeyUse) -> KeyProblem {
    use == .syncing
      ? KeyProblem(accessKeyID: accessKeyID, secretAccessKey: secretAccessKey)
      : KeyProblem(accessKeyID: uploadAccessKeyID, secretAccessKey: uploadSecretAccessKey)
  }

  private func isMacKey(_ id: String) -> Bool {
    guard let macKeyHint, !macKeyHint.isEmpty else { return false }
    return id.trimmed.hasSuffix(macKeyHint)
  }

  private func place(of message: String) -> Place {
    if message == SyncToolClient.macToken {
      guard hasSeparateTokens else { return .accessKeyID(.syncing) }
      if isMacKey(accessKeyID) { return .accessKeyID(.syncing) }
      return isMacKey(uploadAccessKeyID) ? .accessKeyID(.images) : .footer
    }
    if message == SyncToolClient.cannotRead(syncBucket)
      || message == SyncToolClient.cannotWrite(syncBucket)
    {
      return .card(.syncing)
    }
    if let imageBucket, message == SyncToolClient.cannotRead(imageBucket) {
      return .card(hasSeparateTokens ? .images : .syncing)
    }
    return .footer
  }

  private func edited(_ changed: Bool) {
    if changed { refusal = nil }
  }

  var canSubmit: Bool {
    let keys = [accessKeyID, secretAccessKey]
      + (hasSeparateTokens ? [uploadAccessKeyID, uploadSecretAccessKey] : [])
    return !isWorking && keys.allSatisfy { !$0.trimmed.isEmpty }
  }

  /// `listed` are the phones there are before this one.
  func submit(listed: [SyncDevice] = [], isWatched: @escaping @MainActor () -> Bool) {
    guard canSubmit else { return }
    task = Task { await makeCode(listed: listed, isWatched: isWatched) }
  }

  /// `isWatched` is asked when the code arrives, which may be after the user
  /// went to another app or page.
  func makeCode(listed: [SyncDevice] = [], isWatched: @MainActor () -> Bool) async {
    isWorking = true
    refusal = nil
    known = listed
    defer {
      isWorking = false
      if code == nil { known = nil }
    }
    do {
      let upload = hasSeparateTokens
        ? (uploadAccessKeyID, uploadSecretAccessKey) : (accessKeyID, secretAccessKey)
      let text = try await client.pair(
        SyncPairingRequest(
          accessKeyID: accessKeyID.trimmed, secretAccessKey: secretAccessKey.trimmed,
          upload: allowsUploads
            ? .init(
              backend: backendSlug, accessKeyID: upload.0.trimmed,
              secretAccessKey: upload.1.trimmed)
            : nil))
      try Task.checkCancellation()
      guard let code = PairingCode(text) else {
        refusal = Refusal(message: "The code could not be drawn.", place: .footer)
        return
      }
      clearKeys()
      self.code = code
      step = .code
      if isWatched() { showCode() }
    } catch is CancellationError {
    } catch {
      let message = UserFacingErrorMessage.resolve(error)
      refusal = Refusal(message: message, place: place(of: message))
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

  // MARK: - The phone

  /// The tool lists a code as a phone not seen yet.
  func isWaiting(for device: SyncDevice) -> Bool {
    guard let known, !device.isSeen else { return false }
    return !known.contains { $0.id == device.id }
  }

  /// A phone that answers is new in the list, or was paired before and is
  /// again. One that only views never answers.
  func lookForPhone(in devices: [SyncDevice]) {
    guard step == .code, let known else { return }
    let phone = devices.first { device in
      guard device.isSeen else { return false }
      guard let before = known.first(where: { $0.id == device.id }) else { return true }
      guard let old = before.pairedAt, let new = device.pairedAt else { return false }
      return new > old
    }
    guard let phone else { return }
    hideCode()
    code = nil
    step = .paired(phone.name)
  }

  func close() {
    task?.cancel()
    task = nil
    hideCode()
    code = nil
    known = nil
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
