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

/// Whether the library reaches the iPhone, on a card of its own, then what is
/// synced and the phone's pairing.
struct DevicesSettingsContent: View {
  @ObservedObject var model: DevicesModel
  let openLibrary: SyncLibrary
  var isLibraryOpen = true
  let backends: [BackendListRow]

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
            syncing(status)
            phone(status)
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
        Button("Set Up…") { model.beginSetup(open: openLibrary) }
          .disabled(!isLibraryOpen)
      case .ready:
        // The label keeps the button's width under the spinner.
        Button {
          Task { await model.syncNow() }
        } label: {
          Text("Sync Now")
            .opacity(model.work == .syncing ? 0 : 1)
            .overlay {
              if model.work == .syncing { ProgressView().controlSize(.mini) }
            }
        }
        .disabled(model.work != nil)
        .accessibilityLabel(model.work == .syncing ? "Syncing" : "Sync Now")
      default:
        Button("Check Again") { model.startRefreshing() }
          .disabled(model.isChecking)
      }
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
        SettingsRow("Last published") { value(DevicesSummary.published(status)) }
        SettingsRowDivider()
        SettingsRow("Changes from iPhone") { value(DevicesSummary.waiting(status)) }
        SettingsRowDivider()
        SettingsRow("Private bucket") {
          value(status.bucket)
          Button("Change…") { model.beginSetup(open: openLibrary) }
            .disabled(model.work != nil)
        }
        SettingsRowDivider()
        SettingsRow("Sync automatically", subtitle: "Every five minutes, also while Pinax is closed.") {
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
    }
  }

  private func phone(_ status: SyncStatus) -> some View {
    SettingsSection("iPhone") {
      SettingsGroup {
        SettingsRow(
          "Pair an iPhone",
          subtitle: DevicesSummary.pairing(status)
        ) {
          Button("Pair iPhone…") {
            model.beginPairing(backends: openLibrary.isSynced(by: status) ? backends : [])
          }
          .disabled(status.snapshot == nil)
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

/// The page's card and values, in words.
struct DevicesSummary: Equatable {
  /// The Mac looks every five minutes; an hour without it is a fault, unless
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
    case .missingTool:
      self.init(
        symbol: .warning, title: "Sync tool not found",
        subtitle: "Syncing needs pinax-sync, which is not installed.")
    case .outdatedTool:
      self.init(
        symbol: .warning, title: "The sync tool needs an update",
        subtitle: "The installed pinax-sync is older than this page.")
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
    let lastSync = status.checkedAt.map { "Last sync \(PinaxFormat.checkedTime($0, now: now))" }
    if let failure {
      self.init(
        symbol: .failure,
        title: failure.work == .syncing ? "Syncing failed" : "Automatic syncing did not change",
        subtitle: failure.message)
    } else if work == .syncing {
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
    } else if status.agent != .loaded {
      self.init(symbol: .info, title: "Syncs when you ask", subtitle: lastSync ?? "")
    } else if let checkedAt = status.checkedAt, now.timeIntervalSince(checkedAt) > Self.staleAfter {
      self.init(symbol: .warning, title: "Not synced for a while", subtitle: lastSync ?? "")
    } else {
      self.init(symbol: .pass, title: "Syncing works", subtitle: lastSync ?? "")
    }
  }

  static func published(_ status: SyncStatus, now: Date = .now) -> String {
    guard let snapshot = status.snapshot else { return status.problem == nil ? "Never" : "Unknown" }
    let time = PinaxFormat.checkedTime(snapshot.createdAt, now: now)
    return "\(time.prefix(1).uppercased())\(time.dropFirst()) · \(PinaxFormat.fileSize(snapshot.byteSize))"
  }

  static func pairing(_ status: SyncStatus) -> String {
    if status.snapshot != nil { return "Scan a code with Pinax on the iPhone." }
    return status.problem == nil ? "Sync once first." : "Possible once syncing works."
  }

  static func waiting(_ status: SyncStatus) -> String {
    switch status.waiting {
    case nil: "Unknown"
    case 0: "None waiting"
    case let count?: "\(count.formatted()) waiting"
    }
  }
}
