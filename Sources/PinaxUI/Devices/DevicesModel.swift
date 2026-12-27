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
    case removingPhoneToken
    case pairingSaved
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
  /// The user is asked whether to remove the saved iPhone token.
  @Published var isConfirmingRemovePhoneToken = false
  /// macOS was asked for the image buckets; what is still closed stayed so.
  @Published private(set) var hasAskedToDelete = false
  /// An answer is on its way; what is shown is the one before.
  @Published private(set) var isChecking = false
  @Published private(set) var work: Work?
  /// Why the last sync or switch failed, until the next one.
  @Published private(set) var failure: Failure?
  /// The open form. Only one is ever open, and what was typed or drawn in it
  /// stays until its own button, or the window's, closes it.
  @Published private(set) var setup: DeviceSetupModel?
  @Published private(set) var phoneToken: DevicePhoneTokenModel?
  @Published private(set) var pairing: DevicePairingModel?

  /// Why the installed tool, older than the app's, could not be replaced.
  @Published private(set) var updateProblem: String?
  /// Updates a tool Homebrew manages, while it is too old.
  @Published private(set) var homebrewCommand: String?

  let client: SyncToolClient
  let pasteboard: PairingCodePasteboard
  /// The update begun at launch; gives its problem.
  private var update: Task<String?, Never>?
  /// The install the user asked for.
  private var installation: Task<Void, any Error>?
  private static let refreshInterval = Duration.seconds(60)
  /// While someone is scanning a code.
  private static let pairingInterval = Duration.seconds(10)

  private var refreshTask: Task<Void, Never>?
  private var isShown = false
  private var pairingSteps: AnyCancellable?
  private var pairSavedTask: Task<Void, Never>?
  private var run: Task<Void, any Error>?
  /// What a first setup goes on to do.
  private(set) var followUp: Task<Void, Never>?
  private var generation = 0

  /// An installed tool older than the app's is replaced at once, quietly.
  init(tool: (any SyncToolRunning)?, pasteboard: PairingCodePasteboard? = nil) {
    client = SyncToolClient(tool: tool)
    self.pasteboard = pasteboard ?? PairingCodePasteboard()
    guard let tool else { return }
    update = Task.detached {
      do {
        try await tool.updateIfOlder()
        return nil
      } catch is CancellationError {
        return nil
      } catch {
        return UserFacingErrorMessage.resolve(error)
      }
    }
    guard tool.isDownload else { return }
    Task { [weak self] in
      await self?.finishUpdate()
      self?.refreshIfShown()
    }
  }

  /// Nothing is asked of the tool before a copy is through. A download takes
  /// longer, and the installed tool answers meanwhile.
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
    pairSavedTask?.cancel()
    pairSavedTask = nil
    if work == .pairingSaved { work = nil }
    cancelSetup()
    cancelPhoneToken()
    endPairing()
  }

  func refresh() async {
    if !client.isDownload { await finishUpdate() }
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
      } catch SyncToolError.failed where status.tokenState != nil,
        SyncToolError.refusal where status.tokenState != nil {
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
    // Without a tool of its own to compare with, the app goes by the answer.
    let isTooOld = client.isOlderThanSource || (answer == .outdatedTool && !client.hasSource)
    homebrewCommand =
      client.isHomebrewManaged && isTooOld ? SyncToolProcess.homebrewCommand : nil
    // An open form outlasts an answer that did not come.
    if case .failed = answer, isFormOpen, status != nil { return }
    if let list, devices != list.devices { devices = list.devices }
    if list != nil { pairing?.lookForPhone(in: devices) }
    if answer == .notSetUp {
      cancelPhoneToken()
      endPairing()
      devices = []
      selectedDeviceID = nil
      hasAskedToDelete = false
      isConfirmingRemovePhoneToken = false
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
  var hasSource: Bool { client.hasSource }
  var downloadSize: Int64? { client.downloadSize }
  var requiredSystem: String? { client.requiredSystem }
  /// A download can be stopped; a copy is over at once.
  var canCancelInstall: Bool { work == .installing && client.isDownload }

  /// Installs or updates it, then asks again what there is.
  func install() async {
    guard work == nil else { return }
    let pending = update
    let task = Task { [client] in
      // The update from the launch may be doing just this.
      if let pending {
        _ = await pending.value
        try Task.checkCancellation()
        if client.isInstalled, !client.canInstall { return }
      }
      try await client.install()
    }
    installation = task
    await perform(.installing) { _ in try await task.value }
    installation = nil
    if state == .outdatedTool, failure == nil, !canInstall, homebrewCommand == nil {
      failure = Failure(work: .installing, message: DeviceWords.mismatchedTool)
    }
  }

  func cancelInstall() {
    update?.cancel()
    installation?.cancel()
  }

  func allowDeletes() async {
    await perform(.allowingDeletes) { try await $0.allowDeletes() }
    hasAskedToDelete = true
  }

  func stopSyncing() async {
    await perform(.stopping) { try await $0.reset() }
  }

  func removePhoneToken() async {
    await perform(.removingPhoneToken) { try await $0.removePhoneToken() }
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
    } catch is CancellationError where kind == .installing {
    } catch {
      failure = Failure(work: kind, message: UserFacingErrorMessage.resolve(error))
    }
    await refresh()
    work = nil
    if isShown { keepRefreshing(after: interval) }
  }

  // MARK: - Forms

  /// Opening another form would drop the keys typed in this one.
  var isFormOpen: Bool { setup != nil || pairing != nil || phoneToken != nil }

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

  func beginPhoneToken(
    backends: [BackendListRow], returnsToPairing: Bool = false,
    isAppActive: @escaping @MainActor () -> Bool = { true }
  ) {
    guard let status, status.phoneToken != nil, !isFormOpen else { return }
    let model = DevicePhoneTokenModel(
      client: client, syncBucket: status.bucket, macKeyHint: status.keyHint,
      backends: backends,
      isChangingExisting: status.phoneToken?.state != SyncStatus.PhoneToken.State.none)
    model.onDone = { [weak self] in
      guard let self else { return }
      cancelPhoneToken()
      failure = nil
      if returnsToPairing {
        followUp = Task {
          await self.refresh()
          await self.pairWithSavedToken(
            backends: backends,
            isWatched: { [weak self] in isAppActive() && self?.isShown == true })
        }
      } else {
        refreshIfShown()
      }
    }
    phoneToken = model
  }

  func cancelPhoneToken() {
    phoneToken?.close()
    phoneToken = nil
  }

  func changeRefusedPhoneToken(
    backends: [BackendListRow], isAppActive: @escaping @MainActor () -> Bool = { true }
  ) {
    endPairing()
    beginPhoneToken(backends: backends, returnsToPairing: true, isAppActive: isAppActive)
  }

  func beginPairing(
    backends: [BackendListRow], isAppActive: @escaping @MainActor () -> Bool = { true }
  ) {
    guard let status, !isFormOpen else { return }
    if let saved = status.phoneToken, saved.state != .none {
      guard work == nil else { return }
      pairSavedTask = Task {
        await pairWithSavedToken(
          backends: backends,
          isWatched: { [weak self] in isAppActive() && self?.isShown == true })
      }
      return
    }
    openPairingForm(
      backends: backends, showsRememberOption: status.phoneToken != nil,
      isAppActive: isAppActive)
  }

  func pairWithSavedToken(
    backends: [BackendListRow], isWatched: @escaping @MainActor () -> Bool
  ) async {
    guard let status, !isFormOpen, work == nil else { return }
    work = .pairingSaved
    refreshTask?.cancel()
    let known = devices
    defer {
      if work == .pairingSaved { work = nil }
      pairSavedTask = nil
      if isShown { keepRefreshing(after: interval) }
    }
    do {
      let text = try await client.pairSaved()
      try Task.checkCancellation()
      let model = DevicePairingModel(
        client: client, syncBucket: status.bucket, macKeyHint: status.keyHint,
        backends: backends, showsRememberOption: false, savedPhoneToken: status.phoneToken,
        pasteboard: pasteboard)
      attachPairing(model, backends: backends, isAppActive: isWatched)
      model.presentSavedCode(text, listed: known, isWatched: isWatched)
    } catch is CancellationError {
    } catch let error as SyncToolError where error.reason == .noToken {
      work = nil
      await refresh()
      openPairingForm(
        backends: backends, showsRememberOption: self.status?.phoneToken != nil,
        isAppActive: isWatched)
    } catch {
      let model = DevicePairingModel(
        client: client, syncBucket: status.bucket, macKeyHint: status.keyHint,
        backends: backends, showsRememberOption: false, savedPhoneToken: status.phoneToken,
        pasteboard: pasteboard)
      attachPairing(model, backends: backends, isAppActive: isWatched)
      model.presentSavedFailure(error, known: known)
    }
  }

  private func openPairingForm(
    backends: [BackendListRow], showsRememberOption: Bool,
    isAppActive: @escaping @MainActor () -> Bool
  ) {
    guard let status, !isFormOpen else { return }
    let model = DevicePairingModel(
      client: client, syncBucket: status.bucket, macKeyHint: status.keyHint,
      backends: backends, showsRememberOption: showsRememberOption,
      savedPhoneToken: status.phoneToken, pasteboard: pasteboard)
    attachPairing(model, backends: backends, isAppActive: isAppActive)
  }

  private func attachPairing(
    _ model: DevicePairingModel, backends: [BackendListRow],
    isAppActive: @escaping @MainActor () -> Bool
  ) {
    model.onEnd = { [weak self] in self?.endPairing() }
    model.onSavedToken = { [weak self] in
      guard let self else { return }
      Task { await self.refresh() }
    }
    model.onNoSavedToken = { [weak self] in
      guard let self else { return }
      endPairing()
      Task {
        await self.refresh()
        self.openPairingForm(
          backends: backends, showsRememberOption: self.status?.phoneToken != nil,
          isAppActive: isAppActive)
      }
    }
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
    let isWatched: @MainActor () -> Bool = { [weak self] in isAppActive() && self?.isShown == true }
    if case .failed = pairing?.step {
      pairing?.retrySaved(listed: devices, isWatched: isWatched)
    } else {
      pairing?.submit(listed: devices, isWatched: isWatched)
    }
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

/// Shared entry fields and validation for saving or pairing with an iPhone token.
struct PhoneTokenEntry: Equatable, Sendable {
  /// What the two pairs of fields are for.
  enum KeyUse: Equatable, Sendable {
    /// Also both uses, when one token serves them.
    case syncing
    case images
  }

  /// Where the tool's refusal is shown.
  enum Place: Equatable, Sendable {
    case footer
    /// Under the Access Key ID field.
    case accessKeyID(KeyUse)
    /// Under the card with that token's fields.
    case card(KeyUse)
  }

  struct Refusal: Equatable, Sendable {
    var message: String
    var place: Place
  }

  let syncBucket: String
  /// The end of the Mac's Access Key ID, when the tool tells.
  let macKeyHint: String?
  /// The image buckets the phone may upload to; empty when the synced library
  /// is not the open one.
  let backends: [BackendListRow]

  var accessKeyID = ""
  var secretAccessKey = ""
  var allowsUploads: Bool
  /// A token for each bucket, as buckets in different accounts need.
  var usesSeparateTokens = false
  var backendSlug: String
  var uploadAccessKeyID = ""
  var uploadSecretAccessKey = ""

  init(syncBucket: String, macKeyHint: String? = nil, backends: [BackendListRow]) {
    self.syncBucket = syncBucket
    self.macKeyHint = macKeyHint
    self.backends = backends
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

  var canSubmit: Bool {
    let keys = [accessKeyID, secretAccessKey]
      + (hasSeparateTokens ? [uploadAccessKeyID, uploadSecretAccessKey] : [])
    return keys.allSatisfy { !$0.trimmed.isEmpty }
  }

  func accessKeyIDMessage(_ use: KeyUse, refusal: Refusal?) -> String? {
    if let refusal, refusal.place == .accessKeyID(use) { return refusal.message }
    if let swapped = keyProblem(use).accessKeyID { return swapped }
    return isMacKey(use == .syncing ? accessKeyID : uploadAccessKeyID)
      ? SyncToolClient.macToken : nil
  }

  func secretAccessKeyMessage(_ use: KeyUse) -> String? { keyProblem(use).secretAccessKey }

  private func keyProblem(_ use: KeyUse) -> KeyProblem {
    use == .syncing
      ? KeyProblem(accessKeyID: accessKeyID, secretAccessKey: secretAccessKey)
      : KeyProblem(accessKeyID: uploadAccessKeyID, secretAccessKey: uploadSecretAccessKey)
  }

  private func isMacKey(_ id: String) -> Bool {
    guard let macKeyHint, !macKeyHint.isEmpty else { return false }
    return id.trimmed.hasSuffix(macKeyHint)
  }

  func place(of message: String) -> Place {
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

  func refusal(for error: Error) -> Refusal {
    let message = UserFacingErrorMessage.resolve(error)
    return Refusal(message: message, place: place(of: message))
  }

  func request(remember: Bool?) -> SyncPairingRequest {
    let upload = hasSeparateTokens
      ? (uploadAccessKeyID, uploadSecretAccessKey) : (accessKeyID, secretAccessKey)
    return SyncPairingRequest(
      accessKeyID: accessKeyID.trimmed, secretAccessKey: secretAccessKey.trimmed,
      upload: allowsUploads
        ? .init(
          backend: backendSlug, accessKeyID: upload.0.trimmed,
          secretAccessKey: upload.1.trimmed)
        : nil,
      remember: remember)
  }

  mutating func clearKeys() {
    accessKeyID = ""
    secretAccessKey = ""
    uploadAccessKeyID = ""
    uploadSecretAccessKey = ""
  }
}

/// Inline form to add or replace the saved iPhone token.
@MainActor
final class DevicePhoneTokenModel: ObservableObject, Identifiable {
  let isChangingExisting: Bool
  @Published var entry: PhoneTokenEntry {
    didSet { if oldValue != entry { refusal = nil } }
  }
  @Published private(set) var isWorking = false
  @Published private(set) var refusal: PhoneTokenEntry.Refusal?

  var onDone: (() -> Void)?
  private let client: SyncToolClient
  private var task: Task<Void, Never>?

  init(
    client: SyncToolClient, syncBucket: String, macKeyHint: String? = nil,
    backends: [BackendListRow], isChangingExisting: Bool
  ) {
    self.client = client
    self.isChangingExisting = isChangingExisting
    entry = PhoneTokenEntry(syncBucket: syncBucket, macKeyHint: macKeyHint, backends: backends)
  }

  var canSubmit: Bool { !isWorking && entry.canSubmit }
  var footerError: String? { refusal?.place == .footer ? refusal?.message : nil }

  func accessKeyIDMessage(_ use: PhoneTokenEntry.KeyUse) -> String? {
    entry.accessKeyIDMessage(use, refusal: refusal)
  }

  func secretAccessKeyMessage(_ use: PhoneTokenEntry.KeyUse) -> String? {
    entry.secretAccessKeyMessage(use)
  }

  func cardError(_ use: PhoneTokenEntry.KeyUse) -> String? {
    refusal?.place == .card(use) ? refusal?.message : nil
  }

  func submit() {
    guard canSubmit else { return }
    task = Task { await save() }
  }

  func save() async {
    isWorking = true
    refusal = nil
    defer { isWorking = false }
    do {
      _ = try await client.setPhoneToken(entry.request(remember: nil))
      try Task.checkCancellation()
      entry.clearKeys()
      onDone?()
    } catch is CancellationError {
    } catch {
      refusal = entry.refusal(for: error)
    }
  }

  func close() {
    task?.cancel()
    task = nil
    entry.clearKeys()
  }
}

/// Pair iPhone: the phone's keys, then the code that carries them.
@MainActor
final class DevicePairingModel: ObservableObject, Identifiable {
  /// How long the code stays on screen.
  static let visibleTime = Duration.seconds(120)

  typealias KeyUse = PhoneTokenEntry.KeyUse
  typealias Place = PhoneTokenEntry.Place
  typealias Refusal = PhoneTokenEntry.Refusal

  enum SavedFailureKind: Equatable {
    case refused
    case locked
    case offline
    case other
  }

  struct SavedFailure: Equatable {
    var kind: SavedFailureKind
    var keyHint: String?
    var uploadKeyHint: String?
    var message: String

    init(error: Error, phoneToken: SyncStatus.PhoneToken?) {
      let reason = (error as? SyncToolError)?.reason
      switch reason {
      case .refused: kind = .refused
      case .locked, .cancelled: kind = .locked
      case .offline: kind = .offline
      case .noToken, nil: kind = .other
      }
      keyHint = phoneToken?.keyHint
      uploadKeyHint = phoneToken?.uploadKeyHint
      message = UserFacingErrorMessage.resolve(error)
    }
  }

  enum Step: Equatable {
    case form
    case code
    case failed(SavedFailure)
    /// The phone with this name answered.
    case paired(String)
  }

  @Published var entry: PhoneTokenEntry {
    didSet { if oldValue != entry { refusal = nil } }
  }
  @Published var remember = true
  @Published private(set) var isWorking = false
  @Published private(set) var refusal: Refusal?
  @Published private(set) var step = Step.form
  @Published private(set) var code: PairingCode?
  @Published private(set) var codeText: String?
  @Published private(set) var isCodeVisible = false
  @Published private(set) var issuedFromSavedToken = false
  @Published private(set) var isOneOffToken = false

  let showsRememberOption: Bool
  let savedPhoneToken: SyncStatus.PhoneToken?
  let pasteboard: PairingCodePasteboard

  var onEnd: (() -> Void)?
  var onSavedToken: (() -> Void)?
  var onNoSavedToken: (() -> Void)?

  private let client: SyncToolClient
  private let sleep: @Sendable (Duration) async throws -> Void
  private var task: Task<Void, Never>?
  private var hiding: Task<Void, Never>?
  /// The list before the code was asked for; nil while none is.
  private var known: [SyncDevice]?
  private var previousStep: Step?

  init(
    client: SyncToolClient, syncBucket: String, macKeyHint: String? = nil,
    backends: [BackendListRow],
    showsRememberOption: Bool = false,
    savedPhoneToken: SyncStatus.PhoneToken? = nil,
    pasteboard: PairingCodePasteboard? = nil,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.client = client
    self.showsRememberOption = showsRememberOption
    self.savedPhoneToken = savedPhoneToken
    self.pasteboard = pasteboard ?? PairingCodePasteboard()
    self.sleep = sleep
    entry = PhoneTokenEntry(syncBucket: syncBucket, macKeyHint: macKeyHint, backends: backends)
  }

  var syncBucket: String { entry.syncBucket }
  var macKeyHint: String? { entry.macKeyHint }
  var backends: [BackendListRow] { entry.backends }

  var accessKeyID: String {
    get { entry.accessKeyID }
    set { entry.accessKeyID = newValue }
  }
  var secretAccessKey: String {
    get { entry.secretAccessKey }
    set { entry.secretAccessKey = newValue }
  }
  var allowsUploads: Bool {
    get { entry.allowsUploads }
    set { entry.allowsUploads = newValue }
  }
  var usesSeparateTokens: Bool {
    get { entry.usesSeparateTokens }
    set { entry.usesSeparateTokens = newValue }
  }
  var backendSlug: String {
    get { entry.backendSlug }
    set { entry.backendSlug = newValue }
  }
  var uploadAccessKeyID: String {
    get { entry.uploadAccessKeyID }
    set { entry.uploadAccessKeyID = newValue }
  }
  var uploadSecretAccessKey: String {
    get { entry.uploadSecretAccessKey }
    set { entry.uploadSecretAccessKey = newValue }
  }

  var imageBucket: String? { entry.imageBucket }
  var hasSeparateTokens: Bool { entry.hasSeparateTokens }
  var permission: String { entry.permission }
  var buckets: [String] { entry.buckets }
  var error: String? { refusal?.message }
  var showsRememberToggle: Bool { showsRememberOption && !isOneOffToken }
  var isCopiedCodeArmed: Bool { codeText.map { pasteboard.isArmed(for: $0) } ?? false }

  func accessKeyIDMessage(_ use: KeyUse) -> String? {
    entry.accessKeyIDMessage(use, refusal: refusal)
  }

  func secretAccessKeyMessage(_ use: KeyUse) -> String? {
    entry.secretAccessKeyMessage(use)
  }

  func cardError(_ use: KeyUse) -> String? {
    refusal?.place == .card(use) ? refusal?.message : nil
  }

  var footerError: String? { refusal?.place == .footer ? refusal?.message : nil }

  var canSubmit: Bool { !isWorking && entry.canSubmit }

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
      let rememberChoice: Bool? = showsRememberToggle ? remember : nil
      let text = try await client.pair(entry.request(remember: rememberChoice))
      try Task.checkCancellation()
      guard let code = PairingCode(text) else {
        refusal = Refusal(message: "The code could not be drawn.", place: .footer)
        return
      }
      entry.clearKeys()
      self.code = code
      codeText = text
      issuedFromSavedToken = false
      isOneOffToken = false
      previousStep = nil
      step = .code
      if isWatched() { showCode() }
      if rememberChoice == true { onSavedToken?() }
    } catch is CancellationError {
    } catch {
      refusal = entry.refusal(for: error)
    }
  }

  func presentSavedCode(_ text: String, listed: [SyncDevice], isWatched: @MainActor () -> Bool) {
    known = listed
    guard let code = PairingCode(text) else {
      presentSavedFailure(SyncToolError.failed("The code could not be drawn."), known: listed)
      return
    }
    self.code = code
    codeText = text
    issuedFromSavedToken = true
    isOneOffToken = false
    previousStep = nil
    step = .code
    if isWatched() { showCode() }
  }

  func presentSavedFailure(_ error: Error, known: [SyncDevice]) {
    self.known = known
    hideCode()
    code = nil
    codeText = nil
    step = .failed(SavedFailure(error: error, phoneToken: savedPhoneToken))
  }

  func retrySaved(listed: [SyncDevice]? = nil, isWatched: @escaping @MainActor () -> Bool) {
    guard !isWorking else { return }
    task = Task { await runRetrySaved(listed: listed, isWatched: isWatched) }
  }

  func runRetrySaved(listed: [SyncDevice]? = nil, isWatched: @MainActor () -> Bool) async {
    isWorking = true
    defer { isWorking = false }
    let snapshotDevices = listed ?? known ?? []
    do {
      let text = try await client.pairSaved()
      try Task.checkCancellation()
      presentSavedCode(text, listed: snapshotDevices, isWatched: isWatched)
    } catch is CancellationError {
    } catch let error as SyncToolError where error.reason == .noToken {
      onNoSavedToken?()
    } catch {
      presentSavedFailure(error, known: snapshotDevices)
    }
  }

  func copyCode() {
    guard let codeText else { return }
    pasteboard.copy(codeText)
  }

  func useAnotherToken() {
    guard !isWorking else { return }
    switch step {
    case .code, .failed:
      previousStep = step
    case .form, .paired:
      break
    }
    hideCode()
    entry.clearKeys()
    refusal = nil
    isOneOffToken = true
    step = .form
  }

  func cancel() {
    if let previous = previousStep {
      task?.cancel()
      task = nil
      entry.clearKeys()
      refusal = nil
      isOneOffToken = false
      previousStep = nil
      step = previous
      if previous == .code { showCode() }
    } else {
      onEnd?()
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
    codeText = nil
    step = .paired(phone.name)
  }

  func close() {
    task?.cancel()
    task = nil
    hideCode()
    code = nil
    codeText = nil
    known = nil
    previousStep = nil
    entry.clearKeys()
  }
}

extension String {
  fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
