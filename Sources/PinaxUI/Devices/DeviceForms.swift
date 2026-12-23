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

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
        uploads
          .padding(.leading, DesignMetrics.devices.detailIndent)
        SettingsRowDivider()
        tokens
        SettingsRowDivider()
        if model.hasSeparateTokens {
          keys(2, .syncing, "Paste the keys for syncing", subtitle: model.syncBucket)
          SettingsRowDivider()
          keys(3, .images, "Paste the keys for images", subtitle: model.imageBucket ?? "")
        } else {
          keys(2, .syncing, "Paste its keys", subtitle: DeviceWords.keysOnce)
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

  private func animated(_ binding: Binding<Bool>) -> Binding<Bool> {
    binding.animation(DeviceMotion.expand(reducesMotion: reduceMotion))
  }

  @ViewBuilder private var uploads: some View {
    SettingsRow(
      "Allow uploads and edits",
      subtitle: model.backends.isEmpty ? "Open the synced library in Pinax to allow this." : nil
    ) {
      SettingsRowSwitch("Allow uploads and edits", isOn: animated($model.allowsUploads))
        .disabled(model.backends.isEmpty)
    }
    if model.allowsUploads, model.backends.count > 1 {
      SettingsRowDivider()
      SetupFieldRow {
        Text("Backend")
      } field: {
        Picker("Backend", selection: $model.backendSlug) {
          ForEach(model.backends) { Text($0.slug).tag($0.slug) }
        }
      }
    }
  }

  private var tokens: some View {
    DeviceStep(
      1, model.hasSeparateTokens ? "Create two API tokens" : "Create an API token",
      subtitle: DeviceWords.tokenPath
    ) {
      DeviceCloudflareButton()
    } details: {
      DeviceValueRow("Permission", [model.permission])
      SettingsRowDivider()
      if model.hasSeparateTokens {
        DeviceValueRow("Bucket for syncing", [model.syncBucket])
        SettingsRowDivider()
        DeviceValueRow("Bucket for images", [model.imageBucket ?? ""])
      } else {
        DeviceValueRow(model.buckets.count > 1 ? "Buckets" : "Bucket", model.buckets)
      }
      if model.allowsUploads {
        SettingsRowDivider()
        SettingsRow("Separate token for each bucket") {
          SettingsRowSwitch(
            "Separate token for each bucket", isOn: animated($model.usesSeparateTokens))
        }
      }
    }
  }

  /// A token's fields, with what the tool said about it under them.
  private func keys(
    _ step: Int, _ use: DevicePairingModel.KeyUse, _ title: String, subtitle: String
  ) -> some View {
    DeviceStep(step, title, subtitle: subtitle) {
      DeviceKeyRows(
        accessKeyID: use == .syncing ? $model.accessKeyID : $model.uploadAccessKeyID,
        secretAccessKey: use == .syncing
          ? $model.secretAccessKey : $model.uploadSecretAccessKey,
        accessKeyIDMessage: model.accessKeyIDMessage(use),
        secretAccessKeyMessage: model.secretAccessKeyMessage(use) ?? model.cardError(use))
    }
  }
}

/// What the form gives way to: the code and what to do with it.
struct DeviceCodePage: View {
  @ObservedObject var model: DevicePairingModel
  let code: PairingCode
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
        Text("The code holds the iPhone’s keys. Show it to no one else.")
          .pinaxSecondary()
        DeviceProminentButton("Done", action: close)
      }
    }
    .padding(DesignMetrics.devices.pagePadding)
    .frame(maxWidth: .infinity)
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
