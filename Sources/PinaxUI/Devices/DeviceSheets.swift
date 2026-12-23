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
      SetupTitle(
        title: model.isChange ? "Change Syncing" : "Set Up Syncing",
        subtitle: "The bucket must be private and separate from your images.")
      Group {
        SetupCard {
          SetupFieldRow {
            Text("Library")
          } field: {
            library
          }
          SettingsRowDivider()
          DeviceFieldRow("Endpoint", text: $model.endpoint, prompt: "https://")
            .focused($isEndpointFocused)
          SettingsRowDivider()
          DeviceFieldRow("Private bucket", text: $model.bucket)
        }
        SetupCard {
          DeviceKeyRows(accessKeyID: $model.accessKeyID, secretAccessKey: $model.secretAccessKey)
        }
      }
      .disabled(model.isWorking)
      Text("The Mac’s token needs Object Read & Write, for this bucket only.")
        .pinaxSecondary()
        .padding(.leading, Metrics.noteInset)
      DeviceSheetFooter(
        action: model.isChange ? "Save" : "Set Up", isWorking: model.isWorking, error: model.error,
        canSubmit: model.canSubmit, cancel: cancel, submit: model.submit)
    }
    .deviceSheet()
    .onChange(of: isEndpointFocused) { _, isFocused in
      if !isFocused { model.splitEndpoint() }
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
      title: "Pair iPhone", subtitle: "Give the iPhone tokens of its own. You can revoke them later.")
    Group {
      SetupCard {
        DeviceKeyRows(
          accessKeyID: $model.accessKeyID, secretAccessKey: $model.secretAccessKey,
          note: """
            \(model.allowsUploads ? "Object Read & Write" : "Object Read only"), \
            for \(model.syncBucket) only.
            """)
      }
      SetupCard {
        SettingsRow(
          "Allow uploads and edits",
          subtitle: model.backends.isEmpty
            ? "Open the synced library in Pinax to allow this."
            : "Needs a second token, for the image bucket."
        ) {
          SettingsRowSwitch("Allow uploads and edits", isOn: $model.allowsUploads)
            .disabled(model.backends.isEmpty)
        }
        if model.allowsUploads {
          if model.backends.count > 1 {
            SettingsRowDivider()
            SetupFieldRow {
              Text("Backend")
            } field: {
              Picker("Backend", selection: $model.backendSlug) {
                ForEach(model.backends) { Text($0.slug).tag($0.slug) }
              }
            }
          }
          SettingsRowDivider()
          DeviceKeyRows(
            accessKeyID: $model.uploadAccessKeyID, secretAccessKey: $model.uploadSecretAccessKey,
            note: model.imageBucket.map { "Object Read & Write, for \($0) only." })
        }
      }
    }
    .disabled(model.isWorking)
    DeviceSheetFooter(
      action: "Show Code", isWorking: model.isWorking, error: model.error,
      canSubmit: model.canSubmit, cancel: close, submit: { model.submit { NSApp.isActive } })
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

  init(_ title: String, text: Binding<String>, prompt: String = "") {
    self.title = title
    self._text = text
    self.prompt = prompt
  }

  var body: some View {
    SetupFieldRow {
      Text(title)
    } field: {
      // Without a prompt a field would repeat its label as one.
      TextField(title, text: $text, prompt: Text(prompt))
        .autocorrectionDisabled()
        .truncationMode(.middle)
    }
  }
}

/// A token's two halves; `note` says what the token may do.
private struct DeviceKeyRows: View {
  @Binding var accessKeyID: String
  @Binding var secretAccessKey: String
  var note: String?

  var body: some View {
    DeviceFieldRow("Access key ID", text: $accessKeyID)
    SettingsRowDivider()
    SetupFieldRow(hint: note) {
      Text("Secret access key")
    } field: {
      SecureField("Secret access key", text: $secretAccessKey, prompt: Text(""))
    }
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
      Text(error)
        .pinaxBody()
        .pinaxError()
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Metrics.noteInset)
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
