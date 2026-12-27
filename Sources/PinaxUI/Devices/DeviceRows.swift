import AppKit
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// Settings ▸ Devices ▸ iPhones: a row per phone that opens its details under
/// it, and Pair iPhone…, which opens its form, then the code, in the same way.
struct DevicesPhonesSection: View {
  /// Where the page scrolls to for the form.
  static let sectionID = "iPhones"
  static let pairingID = "pairing"

  @ObservedObject var model: DevicesModel
  let status: SyncStatus
  let pair: () -> Void
  var changeToken: () -> Void = {}

  var body: some View {
    let devices = model.listedDevices
    SettingsSection("iPhones") {
      SettingsGroup {
        ForEach(devices) { device in
          let isExpanded = device.id == model.selectedDeviceID
          DeviceRow(
            device: device, isExpanded: isExpanded, isFirst: device.id == devices.first?.id
          ) {
            model.selectedDeviceID = isExpanded ? nil : device.id
          }
          DeviceDisclosure(isOpen: isExpanded) {
            DeviceDetails(device: device, model: model)
              .padding(.leading, DesignMetrics.devices.detailIndent)
              .id(device.id)
          }
          SettingsRowDivider()
        }
        pairing
          .id(Self.pairingID)
      }
    }
    // The page offers its own height; the rows keep theirs.
    .fixedSize(horizontal: false, vertical: true)
    .id(Self.sectionID)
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

  /// Each step fades into the next in the same place, from the same top.
  private var pairing: some View {
    ZStack(alignment: .top) {
      switch model.pairing?.step {
      case nil, .form:
        VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
          pairRow
          DeviceDisclosure(isOpen: model.pairing != nil) {
            if let pairing = model.pairing {
              SettingsRowDivider()
              DevicePairingForm(
                model: pairing, cancel: pairing.cancel,
                submit: { model.submitPairing { NSApp.isActive } })
            }
          }
        }
        .transition(.opacity)
      case .code:
        if let pairing = model.pairing, let code = pairing.code {
          DeviceCodePage(
            model: pairing, code: code, pasteboard: model.pasteboard, close: model.endPairing
          )
          .transition(.opacity)
        }
      case .failed(let failure):
        if let pairing = model.pairing {
          DevicePairingFailurePage(
            model: pairing, failure: failure,
            retry: { model.submitPairing { NSApp.isActive } },
            changeToken: changeToken,
            close: model.endPairing
          )
          .transition(.opacity)
        }
      case .paired(let name):
        DevicePairedPage(name: name, close: model.endPairing)
          .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, alignment: .top)
    .clipped()
  }

  private var pairRow: some View {
    HStack(spacing: Metrics.rowSpacing) {
      DevicePlusTile()
      SettingsRowLabel(
        title: model.devices.isEmpty ? "Pair your iPhone" : "Pair another iPhone",
        subtitle: pairSubtitle)
      if model.pairing == nil {
        let isBusy = model.work == .pairingSaved
        Group {
          if model.devices.isEmpty {
            SpinningButton("Pair iPhone…", busy: "Checking", isBusy: isBusy, action: pair)
              .buttonStyle(.borderedProminent)
              .tint(PinaxPalette.accentFill)
          } else {
            SpinningButton("Pair iPhone…", busy: "Checking", isBusy: isBusy, action: pair)
          }
        }
        .disabled(status.snapshot == nil || model.isFormOpen || model.work != nil)
      }
    }
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
  }

  private var pairSubtitle: String {
    guard let pairing = model.pairing else {
      return DevicesSummary.pairing(status)
    }
    if pairing.isOneOffToken {
      return "This token is for one iPhone and is not saved."
    }
    if pairing.showsRememberToggle {
      return "iPhones get a token separate from this Mac’s."
    }
    return "It gets a token of its own."
  }
}

/// A phone's tile without a phone.
private struct DevicePlusTile: View {
  var body: some View {
    let size = DesignMetrics.devices.tileSize
    RoundedRectangle(cornerRadius: size * Metrics.iconCornerRatio, style: .continuous)
      .fill(PinaxPalette.Settings.chip)
      .overlay {
        Image(systemName: "plus")
          .fontWeight(.semibold)
          .foregroundStyle(.secondary)
      }
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

struct DeviceRow: View {
  let device: SyncDevice
  let isExpanded: Bool
  /// It fills the group's top corners.
  var isFirst = false
  let toggle: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: Metrics.rowSpacing) {
        SettingsIcon(kind: .devices, size: DesignMetrics.devices.tileSize)
        VStack(alignment: .leading, spacing: Metrics.rowSubtitleSpacing) {
          Text(device.name)
          Text(DeviceWords.state(device))
            .pinaxSettingsRowSubtitle()
            .monospacedDigit()
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        if let badge = DeviceWords.badge(device) {
          SettingsStatusPill(badge.text, status: badge.status)
            .monospacedDigit()
        }
        Image(systemName: "chevron.right")
          .pinaxSettingsPopUpChevron()
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(isExpanded ? 90 : 0))
          .frame(width: DesignMetrics.devices.chevronWidth)
      }
      .padding(.vertical, Metrics.rowVerticalPadding)
      .padding(.horizontal, Metrics.rowHorizontalPadding)
      .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
      // A shape of its own: a plain colour takes the group's rounded corners
      // on all four sides.
      .background {
        UnevenRoundedRectangle(
          topLeadingRadius: isFirst ? Metrics.groupRadius : 0,
          topTrailingRadius: isFirst ? Metrics.groupRadius : 0, style: .continuous
        )
        .fill(isHovered ? PinaxPalette.Devices.rowHover : .clear)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .accessibilityElement(children: .combine)
    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
  }
}

private struct DeviceDetails: View {
  let device: SyncDevice
  @ObservedObject var model: DevicesModel

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      SettingsRowDivider()
      SettingsRow("Name") {
        DeviceNameField(device: device, model: model)
      }
      SettingsRowDivider()
      if device.model != nil || device.pairedAt != nil {
        if let phone = device.model {
          SettingsRow("Model", subtitle: DeviceWords.paired(device)) {
            values([phone, DeviceWords.versions(device)].compactMap { $0 })
          }
        } else if let pairedAt = device.pairedAt {
          SettingsRow("Paired") { values([DeviceWords.moment(pairedAt)]) }
        }
        SettingsRowDivider()
      }
      SettingsRow(
        DeviceWords.hasTwoKeys(device) ? "Access keys" : "Access key",
        subtitle: DeviceWords.sharedWith(device, among: model.devices)
      ) {
        values(DeviceWords.keys(device))
        DeviceCloudflareButton(showsTokens: true)
          .help("Delete the key there to cut this iPhone off.")
      }
      SettingsRowDivider()
      HStack(spacing: DesignMetrics.spacing.s) {
        if device.isSeen {
          Button(device.isPaused ? "Resume Changes" : "Pause Changes") {
            Task { await model.setPaused(!device.isPaused, device) }
          }
          .help(
            device.isPaused
              ? "Its changes wait until you resume." : "Its changes are saved at the next sync.")
        }
        Button("Forget…") { model.forgetting = device }
      }
      .disabled(model.work != nil)
      .padding(.vertical, Metrics.rowVerticalPadding)
      .padding(.horizontal, Metrics.rowHorizontalPadding)
      .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
    }
  }

  private func values(_ lines: [String]) -> some View {
    VStack(alignment: .trailing, spacing: Metrics.rowSubtitleSpacing) {
      ForEach(lines, id: \.self) { line in
        Text(line)
          .pinaxSettingsValue()
          .monospacedDigit()
          .lineLimit(1)
          .textSelection(.enabled)
      }
    }
  }
}

/// The phone's name, changed where it stands: Return or leaving the field
/// keeps it, Escape does not.
private struct DeviceNameField: View {
  let device: SyncDevice
  @ObservedObject var model: DevicesModel
  /// What was typed; nil shows the name it has.
  @State private var draft: String?
  @FocusState private var isFocused: Bool

  var body: some View {
    TextField(
      "Name", text: Binding(get: { draft ?? device.name }, set: { draft = $0 }),
      prompt: Text(device.model ?? "iPhone")
    )
    .labelsHidden()
    .textFieldStyle(.roundedBorder)
    .frame(width: DesignMetrics.devices.nameFieldWidth)
    .focused($isFocused)
    .onSubmit(rename)
    .onExitCommand {
      draft = nil
      isFocused = false
    }
    .onChange(of: isFocused) { if !isFocused { rename() } }
    // One typed while something else was running.
    .onChange(of: model.work) { if !isFocused { rename() } }
    .onDisappear(perform: rename)
  }

  private func rename() {
    guard let name = draft, model.work == nil else { return }
    guard name != device.name, model.devices.contains(where: { $0.id == device.id }) else {
      draft = nil
      return
    }
    Task {
      await model.rename(device, to: name)
      draft = nil
    }
  }
}

/// A phone in words.
enum DeviceWords {
  static let mismatchedTool = "The installed tool does not match this Pinax. Update Pinax."

  /// `system`: the macOS version that would do.
  static func noTool(_ system: String?) -> String {
    system.map { "The sync tool needs macOS \($0) or later." }
      ?? "This build of Pinax can’t install the sync tool."
  }

  /// Nil when the tool cannot say.
  static func macToken(_ status: SyncStatus) -> String? {
    switch status.tokenState {
    case "missing": "Missing"
    case "refused": "Refused"
    default: status.keyHint.map(ending)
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
      return ["View only", paired(device, now: now)].compactMap { $0 }.joined(separator: " · ")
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

  static func paired(_ device: SyncDevice, now: Date = .now) -> String? {
    device.pairedAt.map { "Paired \(PinaxFormat.checkedTime($0, now: now))" }
  }

  static func versions(_ device: SyncDevice) -> String? {
    let parts = [device.system, device.app.map { "Pinax \($0)" }].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// One token for both buckets leaves the same hint twice.
  static func hasTwoKeys(_ device: SyncDevice) -> Bool {
    device.uploadKeyHint != nil && device.uploadKeyHint != device.keyHint
  }

  /// A line for each, by what it is for when there are two.
  static func keys(_ device: SyncDevice) -> [String] {
    guard hasTwoKeys(device), let images = device.uploadKeyHint else {
      return [device.keyHint.map(ending) ?? "Unknown"]
    }
    return [device.keyHint.map { "Syncing · ending \($0)" }, "Images · ending \(images)"]
      .compactMap { $0 }
  }

  static func ending(_ hint: String) -> String { "Ending \(hint)" }

  static func sharedWith(_ device: SyncDevice, among devices: [SyncDevice]) -> String? {
    guard device.isSeen, let keyHint = device.keyHint, !keyHint.isEmpty else { return nil }
    let others = devices.filter {
      $0.id != device.id && $0.isSeen && $0.keyHint == keyHint
        && $0.uploadKeyHint == device.uploadKeyHint
    }
    guard !others.isEmpty else { return nil }
    return "Shared with \(others.map(\.name).joined(separator: ", "))."
  }

  static func phoneTokenHasTwoKeys(_ token: SyncStatus.PhoneToken) -> Bool {
    token.keyHint != nil && token.uploadKeyHint != nil && token.uploadKeyHint != token.keyHint
  }

  static func phoneTokenSubtitle(
    _ token: SyncStatus.PhoneToken, isEditing: Bool = false
  ) -> String {
    if isEditing {
      return token.state == .none
        ? "Saved when you pair an iPhone."
        : "Paired iPhones keep their own keys until you delete them in Cloudflare."
    }
    switch token.state {
    case .none:
      return "Saved when you pair an iPhone."
    case .saved, .locked:
      if phoneTokenHasTwoKeys(token) {
        return "Used to pair iPhones."
      }
      switch token.canEdit {
      case true: return "Used to pair iPhones. Upload and edit."
      case false: return "Used to pair iPhones. View only."
      case nil: return "Used to pair iPhones."
      }
    }
  }

  static func phoneTokenValues(_ token: SyncStatus.PhoneToken) -> [String] {
    switch token.state {
    case .none:
      return ["None"]
    case .locked:
      return ["Locked"]
    case .saved:
      guard let keyHint = token.keyHint else { return [] }
      if phoneTokenHasTwoKeys(token), let upload = token.uploadKeyHint {
        return ["Syncing · ending \(keyHint)", "Images · ending \(upload)"]
      }
      return [ending(keyHint)]
    }
  }

  static func phoneTokenUsedLine(keyHint: String?, uploadKeyHint: String?) -> String {
    guard let keyHint, !keyHint.isEmpty else { return "Uses the saved token." }
    if let uploadKeyHint, uploadKeyHint != keyHint {
      return "Uses the saved tokens, ending \(keyHint) and \(uploadKeyHint)."
    }
    return "Uses the saved token, ending \(keyHint)."
  }

  static func phoneTokenRefusedSubtitle(keyHint: String?, uploadKeyHint: String?) -> String {
    guard let keyHint, !keyHint.isEmpty else { return "It may have been deleted there." }
    if let uploadKeyHint, uploadKeyHint != keyHint {
      return "They end in \(keyHint) and \(uploadKeyHint). One may have been deleted there."
    }
    return "It ends in \(keyHint). It may have been deleted there."
  }

  static let tokenPath = "R2 ▸ API Tokens ▸ Manage"
  static let keysOnce = "Cloudflare shows them only once."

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
