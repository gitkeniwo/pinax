import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.setup

/// The backend form, then its check: the same two pages in the main window
/// and in the New Backend sheet.
struct BackendSetupView: View {
  @ObservedObject var setup: BackendSetupModel
  let title: String
  /// Back in the main window, Cancel in the sheet.
  let cancelTitle: String
  let cancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.spacing) {
      switch setup.step {
      case .form:
        BackendSetupForm(setup: setup, title: title, cancelTitle: cancelTitle, cancel: cancel)
      case .check:
        BackendSetupCheck(setup: setup)
      }
    }
    .frame(maxWidth: Metrics.columnWidth)
    .alert(
      SetupCopy.replaceTitle,
      isPresented: Binding(
        get: { setup.conflictingName != nil },
        set: { if !$0 { setup.cancelReplacing() } }),
      presenting: setup.conflictingName
    ) { name in
      Button("Use Another Name") { Task { await setup.useAnotherName(insteadOf: name) } }
        .keyboardShortcut(.defaultAction)
      Button("Replace Keys", role: .destructive) { Task { await setup.replaceKeys() } }
      Button("Cancel", role: .cancel) { setup.cancelReplacing() }
    } message: { name in
      Text(SetupCopy.replaceMessage(name))
    }
  }
}

/// A page's title with the line under it.
struct SetupTitle: View {
  let title: String
  var subtitle: String?

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.titleSpacing) {
      Text(title)
        .pinaxTitle()
        .accessibilityAddTraits(.isHeader)
      if let subtitle {
        Text(subtitle)
          .pinaxSecondary()
          .lineLimit(1)
          .truncationMode(.middle)
          .help(subtitle)
      }
    }
  }
}

/// A form row: the label, the field, and a hint or an error under the field.
struct SetupFieldRow<Label: View, Field: View>: View {
  var hint: String?
  var error: String?
  @ViewBuilder let label: Label
  @ViewBuilder let field: Field

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: DesignMetrics.spacing.none) {
      label
        .fixedSize()
      Spacer(minLength: DesignMetrics.settings.rowSpacing)
      VStack(alignment: .leading, spacing: Metrics.fieldNoteSpacing) {
        field
          .labelsHidden()
          .textFieldStyle(.roundedBorder)
        if let note = error ?? hint {
          // The innermost style wins, so the error's comes first.
          (error == nil ? AnyView(Text(note)) : AnyView(Text(note).pinaxError()))
            .pinaxSecondary()
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(minWidth: Metrics.fieldMinWidth, maxWidth: Metrics.fieldWidth, alignment: .leading)
      .layoutPriority(1)
    }
    .padding(.vertical, DesignMetrics.settings.rowVerticalPadding)
    .padding(.horizontal, DesignMetrics.settings.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: DesignMetrics.settings.rowMinHeight)
  }
}

private struct BackendSetupForm: View {
  @ObservedObject var setup: BackendSetupModel
  let title: String
  let cancelTitle: String
  let cancel: () -> Void
  @FocusState private var focus: BackendSetupModel.Field?

  var body: some View {
    SetupTitle(title: title, subtitle: setup.isFromPicGo ? SetupCopy.fromPicGo : nil)
    Picker(
      "Provider", selection: Binding(get: { setup.provider }, set: { setup.choose($0) })
    ) {
      Text(SetupCopy.r2).tag(BackendSetupModel.Provider.r2)
      Text(SetupCopy.otherS3).tag(BackendSetupModel.Provider.otherS3)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    SettingsGroup {
      row("Endpoint", .endpoint)
      SettingsRowDivider()
      row("Bucket", .bucket, hint: setup.isBucketFromEndpoint ? SetupCopy.bucketFilledIn : nil)
      if setup.provider == .otherS3 {
        SettingsRowDivider()
        row("Region", .region)
      }
      SettingsRowDivider()
      row("Public URL", .publicURL, prompt: "https://img.example.com")
    }
    SettingsGroup {
      row("Access key ID", .accessKeyID)
      SettingsRowDivider()
      SetupFieldRow {
        Text("Secret access key")
      } field: {
        SecureField("Secret access key", text: text(.secretAccessKey), prompt: Text(""))
          .focused($focus, equals: .secretAccessKey)
      }
    }
    if setup.showsName { name }
    HStack {
      Spacer()
      Button(cancelTitle, action: cancel)
        .keyboardShortcut(.cancelAction)
      Button("Check Connection") { setup.startCheck() }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!setup.canCheck)
    }
    .onChange(of: focus) { old, _ in
      if let old { setup.endEditing(old) }
    }
    .task(id: setup.focusRequest) {
      guard let field = setup.focusRequest else { return }
      focus = field
      setup.focusRequest = nil
    }
  }

  /// The backend's slug, a small line until it is opened.
  @ViewBuilder
  private var name: some View {
    if setup.isNameExpanded {
      SettingsGroup {
        SetupFieldRow(error: setup.errors[.name]) {
          Button {
            setup.isNameExpanded = false
          } label: {
            HStack(spacing: DesignMetrics.spacing.s) {
              Image(systemName: "chevron.down")
                .imageScale(.small)
                .foregroundStyle(.secondary)
              Text("Name")
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Hide name")
        } field: {
          TextField("Name", text: text(.name), prompt: Text(""))
            .autocorrectionDisabled()
            .focused($focus, equals: .name)
        }
      }
    } else {
      Button {
        setup.isNameExpanded = true
        setup.focusRequest = .name
      } label: {
        HStack(spacing: DesignMetrics.spacing.s) {
          Image(systemName: "chevron.right")
            .imageScale(.small)
          Text("Name")
          Text(setup[.name])
            .fontWeight(.medium)
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .pinaxSecondary()
        .padding(.leading, DesignMetrics.spacing.xs)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Edit name, \(setup[.name])")
    }
  }

  private func row(
    _ title: String, _ field: BackendSetupModel.Field, prompt: String = "", hint: String? = nil
  ) -> some View {
    // Without a prompt a field would repeat its label as one.
    SetupFieldRow(hint: hint, error: setup.errors[field]) {
      Text(title)
    } field: {
      TextField(title, text: text(field), prompt: Text(prompt))
        .autocorrectionDisabled()
        .truncationMode(.middle)
        .focused($focus, equals: field)
        .help(setup[field])
    }
  }

  private func text(_ field: BackendSetupModel.Field) -> Binding<String> {
    Binding(get: { setup[field] }, set: { setup.edit(field, $0) })
  }
}

private struct BackendSetupCheck: View {
  @ObservedObject var setup: BackendSetupModel

  var body: some View {
    SetupTitle(title: setup.checkTitle, subtitle: setup.checkSubtitle)
    SettingsGroup {
      ForEach(setup.checkRows) { row in
        if row.item != BackendCheckItem.allCases.first { SettingsRowDivider() }
        BackendCheckRowView(row: row)
      }
    }
    if let saveError = setup.saveError {
      Text(saveError)
        .pinaxBody()
        .pinaxError()
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
    Text(SetupCopy.readOnly)
      .pinaxSecondary()
      .padding(.leading, Metrics.noteInset)
    HStack {
      Button("Back") { setup.back() }
        .keyboardShortcut(.cancelAction)
      Spacer()
      if setup.report?.hasFailures == true {
        Button("Add Anyway") { Task { await setup.add() } }
        Button("Try Again") { setup.tryAgain() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
      } else {
        Button("Add Backend") { Task { await setup.add() } }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(setup.report == nil)
      }
    }
    .disabled(setup.isSaving)
  }
}

private struct BackendCheckRowView: View {
  let row: BackendCheckRow

  var body: some View {
    HStack(spacing: DesignMetrics.settings.rowSpacing) {
      mark
        .frame(width: Metrics.markSize, height: Metrics.markSize)
        .accessibilityHidden(true)
      SettingsRowLabel(title: row.title, subtitle: row.note)
      Text(row.word)
        .foregroundStyle(row.mark == .failed ? .primary : .secondary)
    }
    .padding(.vertical, DesignMetrics.settings.rowVerticalPadding)
    .padding(.horizontal, DesignMetrics.settings.rowHorizontalPadding)
    .frame(
      maxWidth: .infinity, minHeight: DesignMetrics.settings.rowMinHeight, alignment: .leading)
    .contentShape(Rectangle())
    .help(row.help ?? "")
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private var mark: some View {
    switch row.mark {
    case .passed: SetupMark.passed
    case .failed:
      Image(systemName: "xmark.circle.fill")
        .foregroundStyle(PinaxPalette.Status.failure)
    case .checking:
      ProgressView()
        .controlSize(.small)
    case .waiting:
      Image(systemName: "circle")
        .foregroundStyle(.tertiary)
    case .notChecked:
      Image(systemName: "minus.circle")
        .foregroundStyle(.tertiary)
    }
  }
}

enum SetupMark {
  static var passed: some View {
    Image(systemName: "checkmark.circle.fill")
      .foregroundStyle(PinaxPalette.Status.pass)
  }
}

/// Settings ▸ Backends ▸ New Backend.
struct NewBackendSheet: View {
  @ObservedObject var setup: BackendSetupModel
  let cancel: () -> Void

  var body: some View {
    BackendSetupView(
      setup: setup, title: SetupCopy.newBackendTitle, cancelTitle: "Cancel", cancel: cancel
    )
    .padding(Metrics.sheetPadding)
    .frame(width: Metrics.sheetWidth)
    // The settings page's ground, or the white cards would not show.
    .background(PinaxPalette.Settings.window)
    .interactiveDismissDisabled(setup.isSaving)
  }
}
