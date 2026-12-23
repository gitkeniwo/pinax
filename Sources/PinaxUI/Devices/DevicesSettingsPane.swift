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
/// paired phones and what is synced.
struct DevicesSettingsContent: View {
  @ObservedObject var model: DevicesModel
  let openLibrary: SyncLibrary
  var isLibraryOpen = true
  let backends: [BackendListRow]
  /// Also while another library is the synced one.
  private var openBackends: [BackendListRow] { isLibraryOpen ? backends : [] }

  var body: some View {
    Group {
      if model.state == .checking {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        SettingsPage {
          TimelineView(.periodic(from: .now, by: 60)) { context in
            card(DevicesSummary(model, now: context.date))
          }
          if let status = model.status {
            DevicesPhonesSection(model: model, status: status) {
              model.beginPairing(backends: openLibrary.isSynced(by: status) ? backends : [])
            }
            syncing(status)
          } else if model.state == .missingTool || model.state == .outdatedTool,
            !model.canInstall || model.failure?.work == .installing
          {
            terminal
          }
        }
      }
    }
    .onAppear { model.startRefreshing() }
    .onDisappear { model.stopRefreshing() }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in
      model.startRefreshing()
    }
    .sheet(
      item: Binding(get: { model.setup }, set: { if $0 == nil { model.cancelSetup() } })
    ) { setup in
      DeviceSetupSheet(model: setup) { model.cancelSetup() }
    }
    .sheet(
      item: Binding(get: { model.pairing }, set: { if $0 == nil { model.endPairing() } })
    ) { pairing in
      DevicePairingSheet(model: pairing) { model.endPairing() }
    }
    .alert("Stop syncing?", isPresented: $model.isConfirmingStop) {
      Button("Stop Syncing", role: .destructive) { Task { await model.stopSyncing() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(DeviceWords.stopping)
    }
  }

  // MARK: - Card

  private func card(_ summary: DevicesSummary) -> some View {
    SettingsHeaderCard(summary.title, subtitle: summary.subtitle) {
      if let symbol = summary.symbol {
        DoctorStatusSymbol(status: symbol, size: Metrics.statusCardSymbolSize)
      } else {
        SettingsIcon(kind: .devices, size: Metrics.statusCardSymbolSize)
      }
    } trailing: {
      switch model.state {
      case .notSetUp:
        Button("Set Up…") { model.beginSetup(open: openLibrary, backends: openBackends) }
          .disabled(!isLibraryOpen)
      case .ready:
        SpinningButton("Sync Now", busy: "Syncing", isBusy: isSyncing) {
          Task { await model.syncNow() }
        }
        .disabled(model.work != nil)
      case .missingTool where model.canInstall, .outdatedTool where model.canInstall:
        SpinningButton(
          model.state == .missingTool ? "Install" : "Update", busy: "Installing",
          isBusy: model.work == .installing
        ) {
          Task { await model.install() }
        }
        .disabled(model.work != nil)
      default:
        Button("Check Again") { model.startRefreshing() }
          .disabled(model.isChecking)
      }
    }
  }

  private var isSyncing: Bool {
    switch model.work {
    case .syncing, .settingUp: true
    default: false
    }
  }

  // MARK: - Sections

  private func syncing(_ status: SyncStatus) -> some View {
    SettingsSection("Syncing") {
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
        SettingsRow("Next sync") { value(DevicesSummary.nextSync(status, work: model.work)) }
        SettingsRowDivider()
        SettingsRow("Last published") { value(DevicesSummary.published(status)) }
        SettingsRowDivider()
        SettingsRow("Private bucket") {
          value(status.bucket)
          Button("Change…") { model.beginSetup(open: openLibrary) }
            .disabled(model.work != nil)
        }
        SettingsRowDivider()
        if status.endpoint != nil {
          SettingsRow("This Mac’s token", subtitle: "Used only by this Mac to sync.") {
            if let token = DeviceWords.macToken(status) { value(token) }
            Button("Change…") { model.beginTokenChange() }
              .disabled(model.work != nil)
          }
          SettingsRowDivider()
        }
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
        deletes(status)
        files(status)
      }
      // Tools that can tell the endpoint can also stop.
      if status.endpoint != nil {
        HStack {
          Spacer()
          SpinningButton("Stop Syncing…", busy: "Stopping", isBusy: model.work == .stopping) {
            model.isConfirmingStop = true
          }
          .disabled(model.work != nil)
        }
      }
    }
  }

  @ViewBuilder private func deletes(_ status: SyncStatus) -> some View {
    if let closed = status.noDeleteAccess, closed.isEmpty || status.endpoint != nil {
      SettingsRowDivider()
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
    }
  }

  @ViewBuilder private func files(_ status: SyncStatus) -> some View {
    if let log = status.logPath, let backups = status.backupsPath {
      SettingsRowDivider()
      SettingsRow("Files") {
        reveal("Show Log", log)
        reveal("Show Backups", backups)
      }
    }
  }

  private func reveal(_ title: String, _ path: String) -> some View {
    Button(title) {
      NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }
    .disabled(!FileManager.default.fileExists(atPath: path))
  }

  /// For when the app cannot install the tool itself.
  private var terminal: some View {
    SettingsSection(model.state == .missingTool ? "Install" : "Update") {
      SettingsGroup {
        SettingsRow("Run in Terminal") {
          SettingsCodeChip(SyncToolProcess.updateCommand)
            .fixedSize()
            .textSelection(.enabled)
          Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(SyncToolProcess.updateCommand, forType: .string)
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
private struct SpinningButton: View {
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
          subtitle: "Building the sync tool takes a few minutes.")
      } else if let failure = model.failure, failure.work == .installing {
        self.init(
          symbol: .failure, title: Self.title(failure.work), subtitle: failure.message)
      } else if isMissing {
        self.init(
          title: "Sync with your iPhone", subtitle: "First, install the sync tool on this Mac.")
      } else {
        self.init(
          symbol: .warning, title: "Update the sync tool",
          subtitle: "The installed tool is older than this page.")
      }
    case .notSetUp:
      self.init(
        title: "Sync with your iPhone",
        subtitle: "Publishes this library to your own private bucket.")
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
    }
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

  static func nextSync(
    _ status: SyncStatus, work: DevicesModel.Work?, now: Date = .now
  ) -> String {
    if work == .syncing { return "Now" }
    guard status.agent == .loaded else { return "When you ask" }
    if let last = status.lastRun?.startedAt, let interval = status.interval {
      let next = last.addingTimeInterval(TimeInterval(interval))
      if next.timeIntervalSince(now) > 60 { return DeviceWords.moment(next, now: now) }
    }
    return "Within a minute"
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
