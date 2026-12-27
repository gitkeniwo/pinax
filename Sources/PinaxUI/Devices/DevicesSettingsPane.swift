import AppKit
import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

struct DevicesSettingsPane: View {
  @ObservedObject var app: PinaxAppModel
  let model: DevicesModel

  var body: some View {
    DevicesSettingsContent(
      model: model,
      openLibrary: SyncLibrary(name: app.libraryName, path: app.catalogURL.path),
      isLibraryOpen: app.openState == .open, backends: app.backends?.rows ?? [])
  }
}

/// Whether the library reaches the iPhone, on a card of its own, then the
/// paired phones and what is synced. Its forms open in the page.
struct DevicesSettingsContent: View {
  /// Where the page scrolls to for a form that sets syncing up or changes it.
  private static let setupID = "setup"
  private static let phoneTokenID = "phoneToken"

  @ObservedObject var model: DevicesModel
  let openLibrary: SyncLibrary
  var isLibraryOpen = true
  let backends: [BackendListRow]

  @State private var scrollTarget: AnyHashable?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Also while another library is the synced one.
  private var openBackends: [BackendListRow] { isLibraryOpen ? backends : [] }

  /// What opens and closes in the page.
  private struct Openings: Equatable {
    var device: SyncDevice.ID?
    var setup: ObjectIdentifier?
    var phoneToken: ObjectIdentifier?
    var pairing: ObjectIdentifier?
    var step: DevicePairingModel.Step?
    var isPairingSaved: Bool
  }

  private var openings: Openings {
    Openings(
      device: model.selectedDeviceID, setup: model.setup.map(ObjectIdentifier.init),
      phoneToken: model.phoneToken.map(ObjectIdentifier.init),
      pairing: model.pairing.map(ObjectIdentifier.init), step: model.pairing?.step,
      isPairingSaved: model.work == .pairingSaved)
  }

  var body: some View {
    let motion = DeviceMotion.expand(reducesMotion: reduceMotion)
    Group {
      if model.state == .checking {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        SettingsPage(
          scrollTarget: scrollTarget, scrollAnimation: motion, onScrolled: { scrollTarget = nil }
        ) {
          head
          if let command = model.homebrewCommand { terminal(command) }
          if let status = model.status {
            DevicesPhonesSection(
              model: model,
              status: status,
              pair: {
                model.beginPairing(
                  backends: openLibrary.isSynced(by: status) ? backends : [],
                  isAppActive: { NSApp.isActive })
              },
              changeToken: {
                model.changeRefusedPhoneToken(
                  backends: openLibrary.isSynced(by: status) ? backends : [],
                  isAppActive: { NSApp.isActive })
              })
            syncing(status)
          }
        }
        .animation(motion, value: openings)
      }
    }
    .onAppear {
      model.startRefreshing()
      showForm()
    }
    .onDisappear { model.stopRefreshing() }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in
      model.startRefreshing()
    }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
    ) { _ in
      model.pairing?.hideCode()
    }
    .onChange(of: openings) { old, new in
      if old.setup != new.setup || old.phoneToken != new.phoneToken
        || old.pairing != new.pairing || old.step != new.step
        || (!old.isPairingSaved && new.isPairingSaved)
      {
        showForm()
      }
    }
    .alert("Stop syncing?", isPresented: $model.isConfirmingStop) {
      Button("Stop Syncing", role: .destructive) { Task { await model.stopSyncing() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(DeviceWords.stopping)
    }
    .alert("Remove the saved iPhone token?", isPresented: $model.isConfirmingRemovePhoneToken) {
      Button("Remove", role: .destructive) { Task { await model.removePhoneToken() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Paired iPhones keep their own keys until you delete them in Cloudflare.")
    }
  }

  private func showForm() {
    if model.pairing != nil || model.work == .pairingSaved {
      // The heading too, while there is no phone between it and the form.
      scrollTarget =
        model.listedDevices.isEmpty
        ? DevicesPhonesSection.sectionID : DevicesPhonesSection.pairingID
    } else if model.phoneToken != nil {
      scrollTarget = Self.phoneTokenID
    } else if model.setup != nil {
      scrollTarget = Self.setupID
    }
  }

  // MARK: - Head

  /// The way in while there is nothing to sync with; then how syncing goes.
  @ViewBuilder private var head: some View {
    if isWelcome {
      DeviceWelcome(summary: DevicesSummary(model)) { welcomeAction }
    } else {
      TimelineView(.periodic(from: .now, by: 60)) { context in
        card(DevicesSummary(model, now: context.date))
      }
    }
    // Also a change to a setup that is gone meanwhile.
    if let setup = model.setup, setup.purpose == .first || model.status == nil {
      DeviceSetupForm(model: setup, placement: .page, cancel: model.cancelSetup)
        .id(Self.setupID)
        .transition(.opacity)
    }
  }

  private var isWelcome: Bool {
    switch model.state {
    case .missingTool: true
    // A first setup goes straight on to its first sync.
    case .notSetUp: !isSyncing
    default: false
    }
  }

  @ViewBuilder private var welcomeAction: some View {
    if model.state == .notSetUp {
      if model.setup == nil {
        DeviceProminentButton("Set Up…") {
          model.beginSetup(open: openLibrary, backends: openBackends)
        }
        .disabled(!isLibraryOpen)
      }
    } else if model.canInstall {
      HStack(spacing: DesignMetrics.spacing.s) {
        installButton
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
        cancelInstallButton
      }
    } else {
      checkAgain
    }
  }

  private var installButton: some View {
    SpinningButton(
      model.state == .missingTool ? "Install" : "Update", busy: "Installing",
      isBusy: model.work == .installing
    ) {
      Task { await model.install() }
    }
    .disabled(model.work != nil)
  }

  @ViewBuilder private var cancelInstallButton: some View {
    if model.canCancelInstall {
      Button("Cancel") { model.cancelInstall() }
    }
  }

  private var checkAgain: some View {
    Button("Check Again") { model.startRefreshing() }
      .disabled(model.isChecking)
  }

  private func card(_ summary: DevicesSummary) -> some View {
    SettingsHeaderCard(summary.title, subtitle: summary.subtitle) {
      if let symbol = summary.symbol {
        DoctorStatusSymbol(status: symbol, size: Metrics.statusCardSymbolSize)
      } else {
        SettingsIcon(kind: .devices, size: Metrics.statusCardSymbolSize)
      }
    } trailing: {
      switch model.state {
      case .ready, .notSetUp:
        SpinningButton("Sync Now", busy: "Syncing", isBusy: isSyncing) {
          Task { await model.syncNow() }
        }
        .disabled(model.work != nil)
      case .outdatedTool where model.canInstall:
        cancelInstallButton
        installButton
      default:
        checkAgain
      }
    }
  }

  private var isSyncing: Bool {
    switch model.work {
    case .syncing, .settingUp: true
    default: false
    }
  }

  // MARK: - Syncing

  private func syncing(_ status: SyncStatus) -> some View {
    SettingsSection("Syncing") {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.m) {
        SettingsGroup {
          SettingsRow(
            "Library",
            subtitle: openLibrary.isSynced(by: status) ? nil : "Not the library open in Pinax."
          ) {
            value(status.libraryName)
          }
          SettingsRowDivider()
          SettingsRow("Last sync", subtitle: DevicesSummary.result(status)) {
            value(DevicesSummary.lastSync(status))
          }
          SettingsRowDivider()
          SettingsRow("Last published") { value(DevicesSummary.published(status)) }
        }
        SettingsGroup {
          SettingsRow("Private bucket") {
            value(status.bucket)
            changeButton(.change) { model.beginSetup(open: openLibrary) }
          }
          form(.change)
          SettingsRowDivider()
          if status.endpoint != nil {
            SettingsRow("This Mac’s token", subtitle: "Used only by this Mac to sync.") {
              if let token = DeviceWords.macToken(status) { value(token) }
              changeButton(.token) { model.beginTokenChange() }
            }
            form(.token)
            SettingsRowDivider()
          }
          if let phoneToken = status.phoneToken {
            phoneTokenRow(status, phoneToken)
            phoneTokenForm()
            SettingsRowDivider()
          }
          deletes(status)
          automatic(status)
          files(status)
        }
        // Tools that can tell the endpoint can also stop.
        if status.endpoint != nil {
          SpinningButton("Stop Syncing…", busy: "Stopping", isBusy: model.work == .stopping) {
            model.isConfirmingStop = true
          }
          .buttonStyle(.borderless)
          .disabled(model.work != nil || model.isFormOpen)
          .padding(.trailing, Metrics.rowHorizontalPadding)
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  /// Gone while its form is open; the form has the buttons then.
  @ViewBuilder private func changeButton(
    _ purpose: DeviceSetupModel.Purpose, _ change: @escaping () -> Void
  ) -> some View {
    if model.setup?.purpose != purpose {
      Button("Change…", action: change)
        .disabled(model.work != nil || model.isFormOpen)
    }
  }

  private func form(_ purpose: DeviceSetupModel.Purpose) -> some View {
    DeviceDisclosure(isOpen: model.setup?.purpose == purpose) {
      if let setup = model.setup {
        SettingsRowDivider()
        DeviceSetupForm(model: setup, placement: .row, cancel: model.cancelSetup)
          .id(Self.setupID)
      }
    }
  }

  private func phoneTokenRow(_ status: SyncStatus, _ phoneToken: SyncStatus.PhoneToken) -> some View {
    let isEditing = model.phoneToken != nil
    let lines = DeviceWords.phoneTokenValues(phoneToken)
    return SettingsRow(
      "iPhone token",
      subtitle: DeviceWords.phoneTokenSubtitle(phoneToken, isEditing: isEditing)
    ) {
      if !lines.isEmpty && (phoneToken.state != .none || !isEditing) {
        VStack(alignment: .trailing, spacing: Metrics.rowSubtitleSpacing) {
          ForEach(lines, id: \.self) { line in
            value(line)
          }
        }
      }
      if !isEditing {
        if phoneToken.state == .none {
          Button("Add…") {
            model.beginPhoneToken(
              backends: openLibrary.isSynced(by: status) ? backends : [],
              isAppActive: { NSApp.isActive })
          }
          .disabled(model.work != nil || model.isFormOpen)
        } else {
          Button("Change…") {
            model.beginPhoneToken(
              backends: openLibrary.isSynced(by: status) ? backends : [],
              isAppActive: { NSApp.isActive })
          }
          .disabled(model.work != nil || model.isFormOpen)
          Button("Remove…") {
            model.isConfirmingRemovePhoneToken = true
          }
          .disabled(model.work != nil || model.isFormOpen)
        }
      }
    }
    .id(Self.phoneTokenID)
  }

  private func phoneTokenForm() -> some View {
    DeviceDisclosure(isOpen: model.phoneToken != nil) {
      if let formModel = model.phoneToken {
        SettingsRowDivider()
        DevicePhoneTokenForm(model: formModel, cancel: model.cancelPhoneToken)
      }
    }
  }

  private func automatic(_ status: SyncStatus) -> some View {
    SettingsRow("Sync automatically", subtitle: "Every minute, also while Pinax is closed.") {
      if status.agent == .outdated {
        Button("Update") { Task { await model.setAutomatic(true) } }
          .disabled(model.work != nil)
      }
      SettingsRowSwitch(
        "Sync automatically",
        isOn: Binding(
          get: { model.isAutomatic },
          set: { isOn in Task { await model.setAutomatic(isOn) } })
      )
      .disabled(model.work != nil)
    }
  }

  @ViewBuilder private func deletes(_ status: SyncStatus) -> some View {
    if let closed = status.noDeleteAccess, closed.isEmpty || status.endpoint != nil {
      SettingsRow(
        "Delete images from iPhone",
        subtitle: closed.isEmpty ? nil : DeviceWords.deleting(closed, asked: model.hasAskedToDelete)
      ) {
        if closed.isEmpty {
          value("Allowed")
        } else {
          SpinningButton(
            "Allow…", busy: "Waiting for macOS", isBusy: model.work == .allowingDeletes
          ) {
            Task { await model.allowDeletes() }
          }
          .disabled(model.work != nil)
        }
      }
      SettingsRowDivider()
    }
  }

  @ViewBuilder private func files(_ status: SyncStatus) -> some View {
    if let log = status.logPath, let backups = status.backupsPath {
      SettingsRowDivider()
      SettingsRow("Files") {
        reveal("Log", log)
        reveal("Backups", backups)
      }
    }
  }

  private func reveal(_ title: String, _ path: String) -> some View {
    Button(title) {
      NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }
    .help("Show in Finder")
    .disabled(!FileManager.default.fileExists(atPath: path))
  }

  /// For a tool the app must not replace.
  private func terminal(_ command: String) -> some View {
    SettingsSection("Sync tool") {
      SettingsGroup {
        SettingsRow("Update in Terminal") {
          SettingsCodeChip(command)
            .fixedSize()
            .textSelection(.enabled)
          Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
          }
        }
      }
    }
  }

  private func value(_ text: String) -> some View {
    Text(text)
      .pinaxSettingsValue()
      .monospacedDigit()
      .lineLimit(1)
      .truncationMode(.middle)
  }
}

/// The label keeps the button's width under the spinner.
struct SpinningButton: View {
  let title: String
  let busy: String
  let isBusy: Bool
  let action: () -> Void

  init(_ title: String, busy: String, isBusy: Bool, action: @escaping () -> Void) {
    self.title = title
    self.busy = busy
    self.isBusy = isBusy
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Text(title)
        .opacity(isBusy ? 0 : 1)
        .overlay {
          if isBusy { ProgressView().controlSize(.mini) }
        }
    }
    .accessibilityLabel(isBusy ? busy : title)
  }
}

/// The page's card and values, in words.
struct DevicesSummary: Equatable {
  /// The Mac looks every minute; an hour without it is a fault, unless
  /// the Mac slept.
  private static let staleAfter: TimeInterval = 60 * 60

  /// Nil draws the page's own icon.
  var symbol: DoctorStatus?
  var title: String
  var subtitle: String

  @MainActor
  init(_ model: DevicesModel, now: Date = .now) {
    switch model.state {
    case .checking:
      self.init(title: "Checking…", subtitle: "")
    case .missingTool, .outdatedTool:
      let isMissing = model.state == .missingTool
      if model.work == .installing {
        self.init(
          symbol: .info, title: isMissing ? "Installing…" : "Updating…",
          subtitle: "")
      } else if let failure = model.failure, failure.work == .installing {
        self.init(
          symbol: .failure,
          title: isMissing ? Self.title(failure.work) : "Update the sync tool",
          subtitle: failure.message)
      } else if let problem = model.updateProblem {
        self.init(symbol: .warning, title: "Update the sync tool", subtitle: problem)
      } else if isMissing {
        self.init(title: "Sync with your iPhone", subtitle: Self.installing(model))
      } else {
        self.init(
          symbol: .warning, title: "Update the sync tool",
          subtitle: model.canInstall || model.homebrewCommand != nil
            ? "The installed tool is older than this page."
            : model.hasSource ? DeviceWords.mismatchedTool : DeviceWords.noTool(model.requiredSystem))
      }
    case .notSetUp:
      if case .settingUp = model.work {
        self.init(symbol: .info, title: "Syncing…", subtitle: "The first time takes longest.")
      } else {
        self.init(
          title: "Sync with your iPhone",
          subtitle: "Publishes this library to your own private bucket.")
      }
    case .failed(let message):
      self.init(symbol: .failure, title: "Syncing cannot be checked", subtitle: message)
    case .ready(let status):
      self.init(status, work: model.work, failure: model.failure, now: now)
    }
  }

  init(symbol: DoctorStatus? = nil, title: String, subtitle: String) {
    self.symbol = symbol
    self.title = title
    self.subtitle = subtitle
  }

  init(
    _ status: SyncStatus, work: DevicesModel.Work?, failure: DevicesModel.Failure?, now: Date
  ) {
    let lastSyncedAt = [status.checkedAt, status.lastRun?.error == nil ? status.lastRun?.startedAt : nil]
      .compactMap { $0 }.max()
    let lastSync = lastSyncedAt.map { "Last sync \(PinaxFormat.checkedTime($0, now: now))" }
    if let failure {
      self.init(
        symbol: .failure,
        title: Self.title(failure.work),
        subtitle: failure.message)
    } else if work == .syncing || work == .settingUp(isSwitching: false)
      || work == .settingUp(isSwitching: true)
    {
      self.init(symbol: .info, title: "Syncing…", subtitle: lastSync ?? "The first time takes longest.")
    } else if let problem = status.problem {
      self.init(
        symbol: .warning, title: "Syncing has a problem", subtitle: SyncToolClient.plain(problem))
    } else if status.snapshot == nil {
      self.init(
        symbol: .info, title: "Nothing published yet",
        subtitle: "Sync once to put the library in the bucket.")
    } else if status.agent == .outdated {
      self.init(
        symbol: .warning, title: "Automatic syncing needs an update",
        subtitle: "Changes from your iPhone are not applied.")
    } else if let error = status.lastRun?.error {
      self.init(
        symbol: .warning, title: "The last sync had a problem", subtitle: SyncToolClient.plain(error))
    } else if status.agent != .loaded {
      self.init(symbol: .info, title: "Syncs when you ask", subtitle: lastSync ?? "")
    } else if let lastSyncedAt, now.timeIntervalSince(lastSyncedAt) > Self.staleAfter {
      self.init(symbol: .warning, title: "Not synced for a while", subtitle: lastSync ?? "")
    } else {
      self.init(symbol: .pass, title: "Syncing works", subtitle: lastSync ?? "")
    }
  }

  private static func title(_ failed: DevicesModel.Work) -> String {
    switch failed {
    case .syncing: "Syncing failed"
    case .switchingAutomatic: "Automatic syncing did not change"
    case .changingDevice: "The iPhone was not changed"
    case .installing: "The sync tool was not installed"
    case .settingUp: "Syncing failed"
    case .allowingDeletes: "Deleting was not allowed"
    case .stopping: "Syncing did not stop"
    case .removingPhoneToken: "The saved iPhone token was not removed"
    case .pairingSaved: "Could not pair iPhone"
    }
  }

  @MainActor
  private static func installing(_ model: DevicesModel) -> String {
    guard model.canInstall else { return DeviceWords.noTool(model.requiredSystem) }
    let size = model.downloadSize.map { " (\(PinaxFormat.fileSize($0)))" } ?? ""
    return "First, install the sync tool on this Mac\(size)."
  }

  static func lastSync(_ status: SyncStatus, now: Date = .now) -> String {
    status.lastRun.map { DeviceWords.moment($0.startedAt, now: now) } ?? "Unknown"
  }

  /// What the last run did.
  static func result(_ status: SyncStatus) -> String {
    guard let run = status.lastRun else { return "Not since the sync tool was updated." }
    if let error = run.error { return SyncToolClient.plain(error) }
    func changes(_ count: Int) -> String {
      count == 1 ? "1 change" : "\(count.formatted()) changes"
    }
    if run.refused > 0 {
      return run.applied > 0
        ? "Saved \(changes(run.applied)) from iPhone, \(run.refused.formatted()) could not be saved."
        : "\(changes(run.refused)) from iPhone could not be saved."
    }
    if run.applied > 0 { return "Saved \(changes(run.applied)) from iPhone." }
    return run.published ? "Published the library." : "Nothing had changed."
  }

  static func published(_ status: SyncStatus, now: Date = .now) -> String {
    guard let snapshot = status.snapshot else { return status.problem == nil ? "Never" : "Unknown" }
    return "\(DeviceWords.moment(snapshot.createdAt, now: now)) · \(PinaxFormat.fileSize(snapshot.byteSize))"
  }

  static func pairing(_ status: SyncStatus) -> String {
    if status.snapshot != nil { return "Scan a code with Pinax on the iPhone." }
    return status.problem == nil ? "Sync once first." : "Possible once syncing works."
  }
}
