import AppKit
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// The form that sets syncing up, or changes it, as the numbered steps it
/// takes. Before syncing is set up it is the page, in two titled groups;
/// after that it is open under the row it changes.
struct DeviceSetupForm: View {
  enum Placement {
    case page
    case row
  }

  @ObservedObject var model: DeviceSetupModel
  let placement: Placement
  let cancel: () -> Void

  @FocusState private var isEndpointFocused: Bool

  var body: some View {
    Group {
      switch placement {
      case .page:
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
          SettingsSection("Private bucket") {
            SettingsGroup { bucket }
          }
          SettingsSection("Token for this Mac") {
            SettingsGroup {
              token(from: 2)
              SettingsRowDivider()
              footer
            }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      case .row:
        VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
          if model.purpose == .token {
            token(from: 1)
          } else {
            bucket
            SettingsRowDivider()
            token(from: 2)
          }
          SettingsRowDivider()
          footer
        }
      }
    }
    .onSubmit(model.submit)
    .onChange(of: isEndpointFocused) { _, isFocused in
      if !isFocused { model.splitEndpoint() }
    }
  }

  private var footer: some View {
    DeviceFormFooter(
      action: model.purpose == .first ? "Set Up" : "Save", isWorking: model.isWorking,
      error: model.error, canSubmit: model.canSubmit, cancel: cancel, submit: model.submit)
  }

  private var bucket: some View {
    DeviceStep(1, "Create a bucket", subtitle: "Private, and not your image bucket.") {
      DeviceCloudflareButton()
    } details: {
      SetupFieldRow {
        Text("Library")
      } field: {
        library
      }
      SettingsRowDivider()
      DeviceFieldRow("Bucket name", text: $model.bucket)
      SettingsRowDivider()
      DeviceFieldRow("Endpoint", text: $model.endpoint, prompt: "https://")
        .focused($isEndpointFocused)
    }
    .disabled(model.isWorking)
  }

  private func token(from step: Int) -> some View {
    Group {
      DeviceStep(step, "Create an API token", subtitle: DeviceWords.tokenPath) {
        DeviceCloudflareButton()
      } details: {
        DeviceValueRow("Permission", ["Object Read & Write"])
        SettingsRowDivider()
        DeviceValueRow("Bucket", [model.bucket.isEmpty ? "Your private bucket" : model.bucket])
      }
      SettingsRowDivider()
      DeviceStep(step + 1, "Paste its keys", subtitle: DeviceWords.keysOnce) {
        DeviceKeyRows(
          accessKeyID: $model.accessKeyID, secretAccessKey: $model.secretAccessKey,
          accessKeyIDMessage: model.keyProblem.accessKeyID,
          secretAccessKeyMessage: model.keyProblem.secretAccessKey)
      }
    }
    .disabled(model.isWorking)
  }

  @ViewBuilder private var library: some View {
    if model.libraries.count > 1 {
      Picker("Library", selection: $model.library) {
        ForEach(model.libraries, id: \.self) { Text($0.name).tag($0) }
      }
    } else {
      Text(model.library.name)
        .pinaxSettingsValue()
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
  }
}

/// Pair iPhone, open under its row: the phone's keys.
struct DevicePairingForm: View {
  @ObservedObject var model: DevicePairingModel
  let cancel: () -> Void
  let submit: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
        DeviceTokenFieldsView(
          entry: $model.entry,
          accessKeyIDMessage: model.accessKeyIDMessage,
          secretAccessKeyMessage: model.secretAccessKeyMessage,
          cardError: model.cardError)
        if model.showsRememberToggle {
          SettingsRowDivider()
          SettingsRow(
            "Remember for other iPhones",
            subtitle: "Kept in this Mac’s Keychain."
          ) {
            SettingsRowSwitch("Remember for other iPhones", isOn: $model.remember)
          }
          .padding(.leading, DesignMetrics.devices.detailIndent)
        }
      }
      .disabled(model.isWorking)
      SettingsRowDivider()
      DeviceFormFooter(
        action: "Show Code", isWorking: model.isWorking, error: model.footerError,
        canSubmit: model.canSubmit, cancel: cancel, submit: submit)
    }
    .onSubmit(submit)
  }
}

/// Inline form under the saved iPhone token row to add or replace it.
struct DevicePhoneTokenForm: View {
  @ObservedObject var model: DevicePhoneTokenModel
  let cancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      DeviceTokenFieldsView(
        entry: $model.entry,
        accessKeyIDMessage: model.accessKeyIDMessage,
        secretAccessKeyMessage: model.secretAccessKeyMessage,
        cardError: model.cardError
      )
      .disabled(model.isWorking)
      SettingsRowDivider()
      DeviceFormFooter(
        action: "Save", isWorking: model.isWorking, error: model.footerError,
        canSubmit: model.canSubmit, cancel: cancel, submit: model.submit)
    }
    .onSubmit(model.submit)
  }
}

/// Shared fields for entering an iPhone token (used for pairing and saving).
private struct DeviceTokenFieldsView: View {
  @Binding var entry: PhoneTokenEntry
  let accessKeyIDMessage: (PhoneTokenEntry.KeyUse) -> String?
  let secretAccessKeyMessage: (PhoneTokenEntry.KeyUse) -> String?
  let cardError: (PhoneTokenEntry.KeyUse) -> String?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      uploads
        .padding(.leading, DesignMetrics.devices.detailIndent)
      SettingsRowDivider()
      tokens
      SettingsRowDivider()
      if entry.hasSeparateTokens {
        keys(2, .syncing, "Paste the keys for syncing", subtitle: entry.syncBucket)
        SettingsRowDivider()
        keys(3, .images, "Paste the keys for images", subtitle: entry.imageBucket ?? "")
      } else {
        keys(2, .syncing, "Paste its keys", subtitle: DeviceWords.keysOnce)
      }
    }
  }

  private func animated(_ binding: Binding<Bool>) -> Binding<Bool> {
    binding.animation(DeviceMotion.expand(reducesMotion: reduceMotion))
  }

  @ViewBuilder private var uploads: some View {
    SettingsRow(
      "Allow uploads and edits",
      subtitle: entry.backends.isEmpty ? "Open the synced library in Pinax to allow this." : nil
    ) {
      SettingsRowSwitch("Allow uploads and edits", isOn: animated($entry.allowsUploads))
        .disabled(entry.backends.isEmpty)
    }
    if entry.allowsUploads, entry.backends.count > 1 {
      SettingsRowDivider()
      SetupFieldRow {
        Text("Backend")
      } field: {
        Picker("Backend", selection: $entry.backendSlug) {
          ForEach(entry.backends) { Text($0.slug).tag($0.slug) }
        }
      }
    }
  }

  private var tokens: some View {
    DeviceStep(
      1, entry.hasSeparateTokens ? "Create two API tokens" : "Create an API token",
      subtitle: DeviceWords.tokenPath
    ) {
      DeviceCloudflareButton()
    } details: {
      DeviceValueRow("Permission", [entry.permission])
      SettingsRowDivider()
      if entry.hasSeparateTokens {
        DeviceValueRow("Bucket for syncing", [entry.syncBucket])
        SettingsRowDivider()
        DeviceValueRow("Bucket for images", [entry.imageBucket ?? ""])
      } else {
        DeviceValueRow(entry.buckets.count > 1 ? "Buckets" : "Bucket", entry.buckets)
      }
      if entry.allowsUploads {
        SettingsRowDivider()
        SettingsRow("Separate token for each bucket") {
          SettingsRowSwitch(
            "Separate token for each bucket", isOn: animated($entry.usesSeparateTokens))
        }
      }
    }
  }

  /// A token's fields, with what the tool said about it under them.
  private func keys(
    _ step: Int, _ use: PhoneTokenEntry.KeyUse, _ title: String, subtitle: String
  ) -> some View {
    DeviceStep(step, title, subtitle: subtitle) {
      DeviceKeyRows(
        accessKeyID: use == .syncing ? $entry.accessKeyID : $entry.uploadAccessKeyID,
        secretAccessKey: use == .syncing ? $entry.secretAccessKey : $entry.uploadSecretAccessKey,
        accessKeyIDMessage: accessKeyIDMessage(use),
        secretAccessKeyMessage: secretAccessKeyMessage(use) ?? cardError(use))
    }
  }
}

/// What the form gives way to: the code and what to do with it.
struct DeviceCodePage: View {
  @ObservedObject var model: DevicePairingModel
  let code: PairingCode
  @ObservedObject var pasteboard: PairingCodePasteboard
  let close: () -> Void

  var body: some View {
    VStack(spacing: DesignMetrics.spacing.xl) {
      ZStack {
        if model.isCodeVisible {
          PairingCodeView(code: code)
        } else {
          hidden
        }
      }
      VStack(spacing: DesignMetrics.spacing.l) {
        Text("Scan with Pinax on your iPhone")
          .pinaxTitle()
          .accessibilityAddTraits(.isHeader)
        VStack(alignment: .leading, spacing: DesignMetrics.spacing.m) {
          step(1, "Open Pinax on your iPhone")
          step(2, "Tap Scan Code")
          step(3, "Point it at this code")
        }
      }
      VStack(spacing: DesignMetrics.spacing.m) {
        Text(
          model.isCopiedCodeArmed
            ? "Paste it in Pinax on your iPhone. The clipboard is cleared in a minute."
            : "The code holds the iPhone’s keys. Show it to no one else."
        )
        .pinaxSecondary()
        .multilineTextAlignment(.center)
        HStack(spacing: DesignMetrics.spacing.s) {
          Button(action: model.copyCode) {
            ZStack {
              Text("Copy Code")
                .opacity(pasteboard.showsCopied ? 0 : 1)
                .accessibilityHidden(pasteboard.showsCopied)
              Label("Copied", systemImage: "checkmark")
                .labelStyle(.titleAndIcon)
                .opacity(pasteboard.showsCopied ? 1 : 0)
                .accessibilityHidden(!pasteboard.showsCopied)
            }
          }
          .accessibilityLabel(pasteboard.showsCopied ? "Copied" : "Copy Code")
          DeviceProminentButton("Done", action: close)
        }
        if model.issuedFromSavedToken {
          savedTokenFooter
            .padding(.top, DesignMetrics.spacing.xs)
        }
      }
    }
    .padding(DesignMetrics.devices.pagePadding)
    .frame(maxWidth: .infinity)
  }

  private var savedTokenFooter: some View {
    HStack(spacing: DesignMetrics.spacing.xs) {
      Text(
        DeviceWords.phoneTokenUsedLine(
          keyHint: model.savedPhoneToken?.keyHint,
          uploadKeyHint: model.savedPhoneToken?.uploadKeyHint)
      )
      .foregroundStyle(.secondary)
      Button("Use Another Token…") { model.useAnotherToken() }
        .buttonStyle(.link)
    }
    .font(.subheadline)
  }

  private func step(_ number: Int, _ text: String) -> some View {
    HStack(spacing: DesignMetrics.settings.rowSpacing) {
      DeviceStepNumber(number)
      Text(text)
    }
    .accessibilityElement(children: .combine)
  }

  /// As large as the code, so that nothing moves.
  private var hidden: some View {
    VStack(spacing: DesignMetrics.spacing.m) {
      Image(systemName: "eye.slash")
        .font(.system(size: DesignMetrics.devices.hiddenSymbolSize))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text("The code is hidden")
        .foregroundStyle(.secondary)
      Button("Show Again") { model.showCode() }
    }
    .frame(width: DesignMetrics.devices.codeCardSize, height: DesignMetrics.devices.codeCardSize)
    .background(
      PinaxPalette.band,
      in: RoundedRectangle(cornerRadius: DesignMetrics.devices.codeCardRadius, style: .continuous))
  }
}

/// Reason-based failure card shown in place of the QR code when pairing with the
/// saved token fails.
struct DevicePairingFailurePage: View {
  @ObservedObject var model: DevicePairingModel
  let failure: DevicePairingModel.SavedFailure
  let retry: () -> Void
  let changeToken: () -> Void
  let close: () -> Void

  var body: some View {
    VStack(spacing: DesignMetrics.spacing.l) {
      card
      Button("Cancel", action: close)
      Button("Use Another Token…") { model.useAnotherToken() }
        .buttonStyle(.link)
        .font(.subheadline)
        .disabled(model.isWorking)
    }
    .padding(DesignMetrics.devices.pagePadding)
    .frame(maxWidth: .infinity)
  }

  private var card: some View {
    VStack(spacing: DesignMetrics.spacing.m) {
      Image(systemName: symbol)
        .font(.system(size: DesignMetrics.devices.hiddenSymbolSize))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      VStack(spacing: DesignMetrics.spacing.xs) {
        Text(title)
          .pinaxRowTitle()
          .multilineTextAlignment(.center)
        Text(subtitle)
          .pinaxSecondary()
          .multilineTextAlignment(.center)
      }
      .padding(.horizontal, DesignMetrics.devices.pagePadding)
      action
    }
    .frame(width: DesignMetrics.devices.codeCardSize, height: DesignMetrics.devices.codeCardSize)
    .background(
      PinaxPalette.band,
      in: RoundedRectangle(cornerRadius: DesignMetrics.devices.codeCardRadius, style: .continuous))
  }

  private var symbol: String {
    switch failure.kind {
    case .refused: "key.fill"
    case .locked: "lock.fill"
    case .offline: "wifi.slash"
    case .other: "exclamationmark.triangle.fill"
    }
  }

  private var title: String {
    switch failure.kind {
    case .refused: "Cloudflare refused the saved token"
    case .locked: "The saved token is locked"
    case .offline: "No Connection"
    case .other: "Could not show the code"
    }
  }

  private var subtitle: String {
    switch failure.kind {
    case .refused:
      DeviceWords.phoneTokenRefusedSubtitle(
        keyHint: failure.keyHint, uploadKeyHint: failure.uploadKeyHint)
    case .locked:
      "Use Touch ID or your password to show the code."
    case .offline:
      "Check your internet connection and try again."
    case .other:
      failure.message
    }
  }

  @ViewBuilder private var action: some View {
    switch failure.kind {
    case .refused:
      DeviceProminentButton("Change Token…", action: changeToken)
    case .locked, .offline, .other:
      SpinningButton("Try Again", busy: "Checking", isBusy: model.isWorking, action: retry)
        .disabled(model.isWorking)
    }
  }
}

struct DevicePairedPage: View {
  let name: String
  let close: () -> Void

  var body: some View {
    VStack(spacing: DesignMetrics.spacing.l) {
      SettingsIcon(kind: .devices, size: DesignMetrics.devices.pairedTileSize)
        .overlay(alignment: .bottomTrailing) {
          DoctorStatusSymbol(status: .pass, size: Metrics.listRowIconSize)
            .offset(x: DesignMetrics.spacing.s, y: DesignMetrics.spacing.s)
            .accessibilityHidden(true)
        }
      Text("\(name) is paired")
        .pinaxTitle()
        .multilineTextAlignment(.center)
        .accessibilityAddTraits(.isHeader)
      DeviceProminentButton("Done", action: close)
    }
    .padding(DesignMetrics.devices.pagePadding)
    .frame(maxWidth: .infinity)
  }
}

// MARK: - Parts

/// Opening and closing parts of the page.
enum DeviceMotion {
  static func expand(reducesMotion: Bool) -> Animation? {
    reducesMotion ? nil : .easeInOut(duration: 0.2)
  }
}

/// Uncovers what opens under a row, in its place, and nothing outside it.
struct DeviceDisclosure<Content: View>: View {
  let isOpen: Bool
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      if isOpen {
        content
          .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .clipped()
  }
}

struct DeviceProminentButton: View {
  let title: String
  let action: () -> Void

  init(_ title: String, action: @escaping () -> Void) {
    self.title = title
    self.action = action
  }

  var body: some View {
    Button(title, action: action)
      .buttonStyle(.borderedProminent)
      .tint(PinaxPalette.accentFill)
  }
}

struct DeviceStepNumber: View {
  let number: Int

  init(_ number: Int) { self.number = number }

  var body: some View {
    Text(verbatim: "\(number)")
      .font(.callout.weight(.semibold))
      .foregroundStyle(.white)
      .frame(
        width: DesignMetrics.devices.stepNumberSize, height: DesignMetrics.devices.stepNumberSize)
      .background(PinaxPalette.accentFill, in: Circle())
  }
}

/// Something to do, numbered, and what it needs in rows under its title.
private struct DeviceStep<Trailing: View, Details: View>: View {
  let number: Int
  let title: String
  let subtitle: String
  let trailing: Trailing
  let details: Details

  init(
    _ number: Int, _ title: String, subtitle: String,
    @ViewBuilder trailing: () -> Trailing = { EmptyView() },
    @ViewBuilder details: () -> Details
  ) {
    self.number = number
    self.title = title
    self.subtitle = subtitle
    self.trailing = trailing()
    self.details = details()
  }

  var body: some View {
    HStack(spacing: Metrics.rowSpacing) {
      DeviceStepNumber(number)
        .frame(width: DesignMetrics.devices.tileSize)
      SettingsRowLabel(title: title, subtitle: subtitle)
        // A bucket named here can be copied.
        .textSelection(.enabled)
      trailing
    }
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      SettingsRowDivider()
      details
    }
    .padding(.leading, DesignMetrics.devices.detailIndent)
  }
}

private struct DeviceFieldRow: View {
  let title: String
  @Binding var text: String
  let prompt: String
  let error: String?

  init(_ title: String, text: Binding<String>, prompt: String = "", error: String? = nil) {
    self.title = title
    self._text = text
    self.prompt = prompt
    self.error = error
  }

  var body: some View {
    SetupFieldRow(error: error) {
      Text(title)
    } field: {
      // Without a prompt a field would repeat its label as one.
      TextField(title, text: $text, prompt: Text(prompt))
        .autocorrectionDisabled()
        .truncationMode(.middle)
    }
  }
}

/// Where buckets and tokens are made.
struct DeviceCloudflareButton: View {
  private static let page = URL(string: "https://dash.cloudflare.com/?to=/:account/r2/overview")!
  private static let tokens = URL(string: "https://dash.cloudflare.com/?to=/:account/r2/api-tokens")!

  var showsTokens = false

  var body: some View {
    Button("Open Cloudflare") {
      NSWorkspace.shared.open(showsTokens ? Self.tokens : Self.page)
    }
  }
}

/// What to choose in Cloudflare.
private struct DeviceValueRow: View {
  let title: String
  let values: [String]

  init(_ title: String, _ values: [String]) {
    self.title = title
    self.values = values
  }

  var body: some View {
    SettingsRow(title, alignment: .firstTextBaseline) {
      VStack(alignment: .trailing, spacing: Metrics.rowSubtitleSpacing) {
        ForEach(values, id: \.self) { value in
          Text(value)
            .pinaxSettingsValue()
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
        }
      }
    }
  }
}

/// A token's two halves, by Cloudflare's names.
private struct DeviceKeyRows: View {
  @Binding var accessKeyID: String
  @Binding var secretAccessKey: String
  var accessKeyIDMessage: String?
  var secretAccessKeyMessage: String?

  var body: some View {
    DeviceFieldRow("Access Key ID", text: $accessKeyID, error: accessKeyIDMessage)
    SettingsRowDivider()
    SetupFieldRow(error: secretAccessKeyMessage) {
      Text("Secret Access Key")
    } field: {
      SecureField("Secret Access Key", text: $secretAccessKey, prompt: Text(""))
    }
  }
}

/// No Escape for Cancel: it would throw typed keys away.
private struct DeviceFormFooter: View {
  let action: String
  let isWorking: Bool
  let error: String?
  let canSubmit: Bool
  let cancel: () -> Void
  let submit: () -> Void

  var body: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text(error ?? "")
        .pinaxError()
        .pinaxSecondary()
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(error == nil)
      if isWorking { ProgressView().controlSize(.small) }
      Button("Cancel", action: cancel)
      DeviceProminentButton(action, action: submit)
        .disabled(!canSubmit)
    }
    .padding(.leading, DesignMetrics.devices.detailIndent)
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
  }
}
