import AppKit
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// Settings ▸ Devices ▸ iPhones: a row per phone, and Pair iPhone… under them.
/// Clicking a row opens its details under it, as Projects ▸ Sources does.
struct DevicesPhonesSection: View {
  @ObservedObject var model: DevicesModel
  let status: SyncStatus
  let pair: () -> Void

  var body: some View {
    SettingsSection("iPhones") {
      SettingsGroup {
        ForEach(model.devices) { device in
          let isSelected = device.id == model.selectedDeviceID
          DeviceRow(device: device, isSelected: isSelected) {
            model.selectedDeviceID = isSelected ? nil : device.id
          }
          SettingsRowDivider()
          if isSelected {
            DeviceDetails(device: device, model: model)
              .id(device.id)
            SettingsRowDivider()
          }
        }
        SettingsRow(
          model.devices.isEmpty ? "No iPhone paired" : "Pair another iPhone",
          subtitle: DevicesSummary.pairing(status)
        ) {
          Button("Pair iPhone…", action: pair)
            .disabled(status.snapshot == nil)
        }
      }
    }
    .alert(
      "Forget “\(model.forgetting?.name ?? "")”?",
      isPresented: Binding(
        get: { model.forgetting != nil }, set: { if !$0 { model.forgetting = nil } }),
      presenting: model.forgetting
    ) { device in
      Button("Forget", role: .destructive) { Task { await model.forget(device) } }
      Button("Cancel", role: .cancel) {}
    } message: { device in
      Text(DeviceWords.forgetting(device))
    }
  }
}

struct DeviceRow: View {
  let device: SyncDevice
  let isSelected: Bool
  let select: () -> Void

  var body: some View {
    HStack(spacing: Metrics.rowSpacing) {
      Image(systemName: "iphone")
        .resizable()
        .scaledToFit()
        .frame(width: Metrics.sourceFolderIconSize, height: Metrics.sourceFolderIconSize)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Metrics.rowSubtitleSpacing) {
        Text(device.name)
          .lineLimit(1)
        Text(DeviceWords.state(device))
          .pinaxSettingsRowSubtitle()
          .monospacedDigit()
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let badge = DeviceWords.badge(device) {
        SettingsStatusPill(badge.text, status: badge.status)
          .monospacedDigit()
      }
    }
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
    .background(isSelected ? PinaxPalette.Settings.listSelection : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture(perform: select)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    .accessibilityAction(.default, select)
  }
}

private struct DeviceDetails: View {
  let device: SyncDevice
  @ObservedObject var model: DevicesModel
  /// The name being typed; nil shows the one it has.
  @State private var draft: String?

  private static let tokensPage = URL(
    string: "https://dash.cloudflare.com/?to=/:account/r2/api-tokens")!

  private var name: String { draft ?? device.name }
  private var canRename: Bool { name != device.name && model.work == nil }

  var body: some View {
    SettingsRow("Name") {
      TextField(
        "Name", text: Binding(get: { name }, set: { draft = $0 }), prompt: Text(device.model ?? "iPhone")
      )
      .labelsHidden()
      .textFieldStyle(.roundedBorder)
      .frame(width: DesignMetrics.devices.nameFieldWidth)
      .onSubmit(rename)
      Button("Set", action: rename)
        .disabled(!canRename)
    }
    SettingsRowDivider()
    if let model = device.model {
      SettingsRow("Model") { value(model) }
      SettingsRowDivider()
    }
    if let versions = DeviceWords.versions(device) {
      SettingsRow("Version") { value(versions) }
      SettingsRowDivider()
    }
    if let pairedAt = device.pairedAt {
      SettingsRow("Paired") { value(DeviceWords.moment(pairedAt)) }
      SettingsRowDivider()
    }
    SettingsRow(
      DeviceWords.hasTwoKeys(device) ? "Access keys" : "Access key",
      subtitle: "To cut it off, delete \(DeviceWords.hasTwoKeys(device) ? "them" : "it") in Cloudflare."
    ) {
      value(DeviceWords.keys(device))
      Button("Open Cloudflare") { NSWorkspace.shared.open(Self.tokensPage) }
    }
    SettingsRowDivider()
    if device.isSeen {
      SettingsRow(
        "Changes from this iPhone",
        subtitle: device.isPaused ? "They wait until you resume." : "Saved to the library at the next sync."
      ) {
        Button(device.isPaused ? "Resume Changes" : "Pause Changes") {
          Task { await model.setPaused(!device.isPaused, device) }
        }
        .disabled(model.work != nil)
      }
      SettingsRowDivider()
    }
    HStack {
      Spacer()
      Button("Forget This iPhone…") { model.forgetting = device }
        .disabled(model.work != nil)
    }
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
  }

  private func rename() {
    guard canRename else { return }
    Task {
      await model.rename(device, to: name)
      draft = nil
    }
  }

  private func value(_ text: String) -> some View {
    Text(text)
      .pinaxSettingsValue()
      .monospacedDigit()
      .lineLimit(1)
      .textSelection(.enabled)
  }
}

/// A phone in words.
enum DeviceWords {
  /// Nil when the tool cannot say.
  static func macToken(_ status: SyncStatus) -> String? {
    switch status.tokenState {
    case "missing": "Missing"
    case "refused": "Refused"
    default: status.keyHint.map { ending([$0]) }
    }
  }

  static func deleting(_ closed: [String], asked: Bool) -> String {
    asked
      ? "Still no access to \(closed.joined(separator: ", ")). Choose Always Allow."
      : "macOS asks for your password. Choose Always Allow."
  }

  static let stopping =
    "iPhones keep what they have and get nothing new. To sync again, set up and pair each one again. The bucket and tokens can be deleted in Cloudflare."

  static func moment(_ date: Date, now: Date = .now) -> String {
    let time = PinaxFormat.checkedTime(date, now: now)
    return time.prefix(1).uppercased() + time.dropFirst()
  }

  static func state(_ device: SyncDevice, now: Date = .now) -> String {
    switch device.kind {
    case .view:
      let paired = device.pairedAt.map { " · Paired \(PinaxFormat.checkedTime($0, now: now))" }
      return "View only" + (paired ?? "")
    case .edit:
      guard device.isSeen else { return "Paired, not seen yet" }
      let seen = device.lastSeenAt.map { " · Last seen \(PinaxFormat.checkedTime($0, now: now))" }
      return "Upload and edit" + (seen ?? "")
    }
  }

  static func badge(_ device: SyncDevice) -> (text: String, status: PinaxPalette.SettingsStatus)? {
    let waiting = device.waiting.flatMap { $0 > 0 ? "\($0.formatted()) waiting" : nil }
    if device.isPaused {
      return (["Paused", waiting].compactMap { $0 }.joined(separator: " · "), .warning)
    }
    return waiting.map { ($0, .info) }
  }

  static func versions(_ device: SyncDevice) -> String? {
    let parts = [device.system, device.app.map { "Pinax \($0)" }].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// One token for both buckets leaves the same hint twice.
  static func hasTwoKeys(_ device: SyncDevice) -> Bool {
    device.uploadKeyHint != nil && device.uploadKeyHint != device.keyHint
  }

  static func keys(_ device: SyncDevice) -> String {
    let hints = [device.keyHint, hasTwoKeys(device) ? device.uploadKeyHint : nil].compactMap { $0 }
    return hints.isEmpty ? "Unknown" : ending(hints)
  }

  static func ending(_ hints: [String]) -> String {
    "Ending \(hints.joined(separator: " and "))"
  }

  static func forgetting(_ device: SyncDevice) -> String {
    let token =
      !hasTwoKeys(device)
      ? "Its access key keeps working until you delete it in Cloudflare."
      : "Its access keys keep working until you delete them in Cloudflare."
    guard let waiting = device.waiting, waiting > 0 else { return token }
    let lost = waiting == 1 ? "1 change is" : "\(waiting.formatted()) changes are"
    return "\(lost) not saved yet and will be lost. \(token)"
  }
}
