import AppKit
import SwiftUI

private typealias Metrics = DesignMetrics.setup

/// Settings ▸ Devices ▸ Set Up, and Change once it is set up.
struct DeviceSetupSheet: View {
  @ObservedObject var model: DeviceSetupModel
  let cancel: () -> Void

  @FocusState private var isEndpointFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.spacing) {
      SetupTitle(title: title, subtitle: subtitle)
      DeviceScrollingForm {
        VStack(alignment: .leading, spacing: Metrics.spacing) {
          if model.purpose == .token {
            token
          } else {
            DeviceGroup("Private bucket") { bucket }
            DeviceGroup("Token for this Mac") { token }
          }
        }
        .disabled(model.isWorking)
      }
      DeviceSheetFooter(
        action: model.purpose == .first ? "Set Up" : "Save", isWorking: model.isWorking,
        error: model.error, canSubmit: model.canSubmit, cancel: cancel, submit: model.submit)
    }
    .deviceSheet()
    .onChange(of: isEndpointFocused) { _, isFocused in
      if !isFocused { model.splitEndpoint() }
    }
  }

  private var title: String {
    switch model.purpose {
    case .first: "Set Up Syncing"
    case .change: "Change Syncing"
    case .token: "Change This Mac’s Token"
    }
  }

  private var subtitle: String {
    model.purpose == .token
      ? "Used only by this Mac to sync."
      : "One private bucket serves the whole library, all projects."
  }

  private var bucket: some View {
    SetupCard {
      DeviceCloudflareRow(
        "Create a bucket in Cloudflare R2", subtitle: "Private, and not your image bucket.")
      SettingsRowDivider()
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
  }

  @ViewBuilder private var token: some View {
    SetupCard {
      DeviceCreateTokenRow()
      SettingsRowDivider()
      DeviceValueRow("Permission", ["Object Read & Write"])
      SettingsRowDivider()
      DeviceValueRow("Bucket", [model.bucket.isEmpty ? "Your private bucket" : model.bucket])
    }
    SetupCard {
      DeviceKeyRows(
        accessKeyID: $model.accessKeyID, secretAccessKey: $model.secretAccessKey,
        accessKeyIDMessage: model.keyProblem.accessKeyID,
        secretAccessKeyMessage: model.keyProblem.secretAccessKey)
    }
  }

  @ViewBuilder private var library: some View {
    if model.libraries.count > 1 {
      Picker("Library", selection: $model.library) {
        ForEach(model.libraries, id: \.self) { Text($0.name).tag($0) }
      }
    } else {
      Text(model.library.name)
        .lineLimit(1)
        .truncationMode(.middle)
        .foregroundStyle(.secondary)
    }
  }
}

/// Settings ▸ Devices ▸ Pair iPhone: the phone's keys, then the code.
struct DevicePairingSheet: View {
  @ObservedObject var model: DevicePairingModel
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.spacing) {
      if let code = model.code {
        DeviceCodePage(model: model, code: code, close: close)
      } else {
        form
      }
    }
    .deviceSheet()
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
    ) { _ in
      model.hideCode()
    }
  }

  @ViewBuilder private var form: some View {
    SetupTitle(
      title: "Pair iPhone",
      subtitle: model.hasSeparateTokens
        ? "Make two new API tokens in Cloudflare R2, just for this iPhone."
        : "Make one new API token in Cloudflare R2, just for this iPhone.")
    DeviceScrollingForm {
      VStack(alignment: .leading, spacing: Metrics.spacing) {
        uploadCard
        SetupCard {
          DeviceCreateTokenRow()
          SettingsRowDivider()
          DeviceValueRow("Permission", [model.permission])
          if !model.hasSeparateTokens {
            SettingsRowDivider()
            DeviceValueRow(model.buckets.count > 1 ? "Buckets" : "Bucket", model.buckets)
          }
        }
        if model.hasSeparateTokens {
          DeviceGroup("For syncing · \(model.syncBucket)") { keys(.syncing) }
          DeviceGroup("For images · \(model.imageBucket ?? "")") { keys(.images) }
        } else {
          keys(.syncing)
        }
        if model.allowsUploads {
          HStack(spacing: DesignMetrics.settings.rowSpacing) {
            Text("Use separate tokens for each bucket")
              .pinaxSecondary()
              .frame(maxWidth: .infinity, alignment: .leading)
              .accessibilityHidden(true)
            SettingsRowSwitch(
              "Use separate tokens for each bucket", isOn: $model.usesSeparateTokens)
          }
          .padding(.horizontal, DesignMetrics.settings.rowHorizontalPadding)
        }
      }
      .disabled(model.isWorking)
    }
    DeviceSheetFooter(
      action: "Show Code", isWorking: model.isWorking, error: model.footerError,
      canSubmit: model.canSubmit, cancel: close, submit: { model.submit { NSApp.isActive } })
  }

  private var uploadCard: some View {
    SetupCard {
      SettingsRow(
        "Allow uploads and edits",
        subtitle: model.backends.isEmpty
          ? "Open the synced library in Pinax to allow this." : nil
      ) {
        SettingsRowSwitch("Allow uploads and edits", isOn: $model.allowsUploads)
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
  }

  /// A token's fields, with what the tool said about it under them.
  @ViewBuilder private func keys(_ use: DevicePairingModel.KeyUse) -> some View {
    SetupCard {
      DeviceKeyRows(
        accessKeyID: use == .syncing ? $model.accessKeyID : $model.uploadAccessKeyID,
        secretAccessKey: use == .syncing
          ? $model.secretAccessKey : $model.uploadSecretAccessKey,
        accessKeyIDMessage: model.accessKeyIDMessage(use),
        secretAccessKeyMessage: model.secretAccessKeyMessage(use))
    }
    if let error = model.cardError(use) {
      DeviceErrorText(error)
    }
  }
}

private struct DeviceCodePage: View {
  @ObservedObject var model: DevicePairingModel
  let code: PairingCode
  let close: () -> Void

  var body: some View {
    SetupTitle(
      title: "Scan with Pinax on your iPhone",
      subtitle: "The code holds the iPhone’s keys. Show it to no one else.")
    ZStack {
      if model.isCodeVisible {
        PairingCodeView(code: code)
      } else {
        hidden
      }
    }
    .frame(maxWidth: .infinity)
    HStack {
      Spacer()
      Button("Done", action: close)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .keyboardShortcut(.defaultAction)
    }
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

// MARK: - Parts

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

/// Parts of the form under a heading of their own.
private struct DeviceGroup<Content: View>: View {
  let title: String
  let content: Content

  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    SettingsSection(title) {
      VStack(alignment: .leading, spacing: Metrics.spacing) { content }
    }
    // So the bucket in the heading can be copied.
    .textSelection(.enabled)
  }
}

/// Where the token is made, in Cloudflare's words.
private struct DeviceCreateTokenRow: View {
  var body: some View {
    DeviceCloudflareRow("Create an API token", subtitle: "R2 ▸ API Tokens ▸ Manage")
  }
}

/// Something to do in Cloudflare, with the way there.
private struct DeviceCloudflareRow: View {
  private static let page = URL(string: "https://dash.cloudflare.com/?to=/:account/r2/overview")!

  let title: String
  let subtitle: String

  init(_ title: String, subtitle: String) {
    self.title = title
    self.subtitle = subtitle
  }

  var body: some View {
    SettingsRow(title, subtitle: subtitle) {
      Button("Open Cloudflare…") { NSWorkspace.shared.open(Self.page) }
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
      VStack(alignment: .trailing, spacing: DesignMetrics.settings.rowSubtitleSpacing) {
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
    SetupFieldRow(
      hint: "Cloudflare shows both only once.", error: secretAccessKeyMessage
    ) {
      Text("Secret Access Key")
    } field: {
      SecureField("Secret Access Key", text: $secretAccessKey, prompt: Text(""))
    }
  }
}

private struct DeviceErrorText: View {
  let message: String

  init(_ message: String) { self.message = message }

  var body: some View {
    Text(message)
      .pinaxBody()
      .pinaxError()
      .fixedSize(horizontal: false, vertical: true)
      .padding(.leading, Metrics.noteInset)
  }
}

/// As tall as its content, up to what a small screen leaves beside the title
/// and the buttons; then it scrolls.
private struct DeviceScrollingForm<Content: View>: View {
  let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    HeightCap(maxHeight: DesignMetrics.devices.sheetFormMaxHeight) {
      ScrollView {
        content
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }
}

private struct HeightCap: Layout {
  let maxHeight: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, maxHeight))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

private struct DeviceSheetFooter: View {
  let action: String
  let isWorking: Bool
  let error: String?
  let canSubmit: Bool
  let cancel: () -> Void
  let submit: () -> Void

  var body: some View {
    if let error {
      DeviceErrorText(error)
    }
    HStack {
      Spacer()
      if isWorking { ProgressView().controlSize(.small) }
      Button("Cancel", action: cancel)
        .keyboardShortcut(.cancelAction)
      Button(action, action: submit)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .keyboardShortcut(.defaultAction)
        .disabled(!canSubmit)
    }
  }
}

extension View {
  fileprivate func deviceSheet() -> some View {
    frame(maxWidth: Metrics.columnWidth)
      .padding(Metrics.sheetPadding)
      .frame(width: Metrics.sheetWidth)
  }
}
