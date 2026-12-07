import AppKit
import CatalogCore
import SwiftUI

struct BackendsSettingsPane: View {
  @ObservedObject var app: PinaxAppModel

  var body: some View {
    if let model = app.backends {
      BackendsSettingsContent(model: model)
    } else {
      Text("The library is not open yet.")
        .pinaxSecondary()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

private typealias Metrics = DesignMetrics.settings

/// Settings ▸ Backends: the backends in the list
/// column — each with its kind, + and − at the foot — and the selected one's page
/// beside it: who it is with its credentials' state, Connection, Domains,
/// Credentials, Tools.
struct BackendsSettingsContent: View {
  @ObservedObject var model: BackendsModel

  var body: some View {
    Group {
      if let rows = model.rows {
        HStack(spacing: DesignMetrics.spacing.none) {
          SettingsListColumn(
            icon: .backends,
            rows: rows.map { .init(id: $0.slug, name: $0.slug, subtitle: Self.kindName($0.kind)) },
            selection: selection,
            addLabel: "Add backend", removeLabel: "Remove backend",
            onAdd: { model.beginAddition() },
            onRemove: model.canDeleteBackend
              ? {
                if let slug = model.selectedSlug {
                  Task { await model.requestDeletion(slug: slug) }
                }
              }
              : nil)
          if rows.isEmpty {
            ContentUnavailableView(.noBackends) {
              Button("Add Backend…") { model.beginAddition() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            detail
          }
        }
      } else if let loadError = model.loadError {
        Text(loadError)
          .pinaxBody()
          .pinaxError()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task { await model.load() }
    .sheet(
      item: Binding(
        get: { model.addition },
        set: { if $0 == nil { model.cancelAddition() } })
    ) { addition in
      NewBackendSheet(setup: addition) { model.cancelAddition() }
    }
    .sheet(
      isPresented: Binding(
        get: { model.connectionDraft != nil },
        set: { presented in if !presented { model.cancelConnectionEdit() } })
    ) {
      EditBackendConnectionSheet(model: model)
    }
    .alert(
      "Remove “\(model.pendingDeletion?.slug ?? "")”?",
      isPresented: Binding(
        get: { model.pendingDeletion != nil },
        set: { if !$0 { model.cancelDeletion() } }),
      presenting: model.pendingDeletion
    ) { summary in
      Button("Remove Backend", role: .destructive) {
        Task { await model.confirmDeletion(summary) }
      }
      Button("Cancel", role: .cancel) { model.cancelDeletion() }
    } message: { summary in
      Text(Self.deletionMessage(summary))
    }
    .alert(
      "Cannot Remove Backend",
      isPresented: Binding(
        get: { model.deletionError != nil },
        set: { if !$0 { model.dismissDeletionError() } })
    ) {
      Button("OK") { model.dismissDeletionError() }
    } message: {
      Text(model.deletionError ?? "")
    }
  }

  static func deletionMessage(_ summary: BackendDeletionSummary) -> String {
    let domains = PinaxFormat.count(summary.domainCount, singular: "domain")
    let credentialNote: String
    if summary.keychainReference.isEmpty {
      credentialNote = ""
    } else if summary.credentialsMayBeShared {
      credentialNote =
        " Its stored credentials (\(summary.keychainReference)) are kept: another library may use them."
    } else {
      credentialNote =
        " Its stored credentials (\(summary.keychainReference)) will also be removed."
    }
    return "Remote bucket ‘\(summary.bucket)’ and any objects in it stay untouched. Removing this backend deletes its library configuration and \(domains).\(credentialNote)"
  }

  /// A backend's kind in words (`S3-compatible`).
  static func kindName(_ kind: String) -> String {
    kind == "s3" ? "S3-compatible" : kind
  }

  /// The header's pill: the credentials' state.
  static func credentialsStatus(_ details: BackendDetails)
    -> (text: String, status: PinaxPalette.SettingsStatus)
  {
    details.credentialsConfigured ? ("Credentials OK", .pass) : ("No credentials", .warning)
  }

  private var selection: Binding<String?> {
    Binding(
      get: { model.selectedSlug },
      set: { slug in
        guard let slug else { return }
        Task { await model.select(slug) }
      })
  }

  @ViewBuilder
  private var detail: some View {
    if let details = model.details {
      let pill = Self.credentialsStatus(details)
      SettingsPage(
        leadingInset: Metrics.islandDetailGap,
        scrollTarget: model.selectedSlug == details.slug
          ? model.requestedSection.map(AnyHashable.init) : nil,
        onScrolled: { model.requestedSection = nil }
      ) {
        SettingsHeaderCard(
          details.slug, subtitle: "\(Self.kindName(details.kind)) · bucket \(details.bucket)"
        ) {
          SettingsStatusPill(pill.text, status: pill.status)
        }
        BackendConnectionSection(
          details: details,
          onEdit: model.canEditConnection ? { model.beginConnectionEdit() } : nil)
        BackendDomainsSection(details: details, model: model)
        BackendCredentialsControls(details: details, model: model)
        SettingsSection("Tools") {
          SettingsGroup {
            BackendPicGoImportControls(model: model)
            SettingsRowDivider()
            BackendReindexControls(details: details, model: model)
            SettingsRowDivider()
            BackendNotInLibraryControls(details: details, model: model)
            SettingsRowDivider()
            BackendMissingObjectsLinkControls(details: details, model: model)
          }
        }
        .id(AnyHashable(BackendsModel.Section.tools))
        if let operationMessage = model.operationMessage {
          Text(operationMessage)
            .pinaxSettingsRowSubtitle()
        }
        if model.canMoveCredentials {
          BackendCredentialStorageSection(model: model)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    } else if let loadError = model.loadError {
      Text(loadError)
        .pinaxBody()
        .pinaxError()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

extension View {
  /// A hand-built row's insets and height, as `SettingsRow` sets them.
  fileprivate func settingsRowInsets() -> some View {
    padding(.vertical, Metrics.rowVerticalPadding)
      .padding(.horizontal, Metrics.rowHorizontalPadding)
      .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
  }
}

/// Connection (`New-Backends`): Endpoint cut in the middle with a copy
/// button, Bucket, Region; each value selectable.
struct BackendConnectionSection: View {
  let details: BackendDetails
  var onEdit: (() -> Void)? = nil

  var body: some View {
    SettingsSection(
      "Connection",
      headerTrailing: {
        if let onEdit {
          Button("Edit…", action: onEdit)
        }
      }
    ) {
      SettingsGroup {
        SettingsRow("Endpoint") {
          // The host only, cut in the middle: a full account URL reads as
          // noise. The tooltip and the copy carry all of it.
          value(Self.shortEndpoint(details.endpoint))
            .truncationMode(.middle)
            .frame(maxWidth: Metrics.endpointValueMaxWidth, alignment: .trailing)
            .help(details.endpoint)
          Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(details.endpoint, forType: .string)
          } label: {
            Image(systemName: "doc.on.doc")
              .resizable()
              .scaledToFit()
              .frame(width: Metrics.copyIconSize, height: Metrics.copyIconSize)
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("Copy endpoint")
          .help("Copy endpoint")
        }
        SettingsRowDivider()
        SettingsRow("Bucket") { value(details.bucket) }
        SettingsRowDivider()
        SettingsRow("Region") { value(details.region) }
      }
    }
  }

  /// "https://3bd8….r2.cloudflarestorage.com/" → its host; the text as
  /// given when it has none.
  static func shortEndpoint(_ endpoint: String) -> String {
    URL(string: endpoint)?.host() ?? endpoint
  }

  private func value(_ text: String) -> some View {
    Text(text)
      .pinaxSettingsValue()
      .lineLimit(1)
      .textSelection(.enabled)
  }
}

private struct BackendCredentialsControls: View {
  let details: BackendDetails
  @ObservedObject var model: BackendsModel

  var body: some View {
    SettingsSection("Credentials") {
      SettingsGroup {
        HStack(spacing: Metrics.rowSpacing) {
          VStack(alignment: .leading, spacing: Metrics.rowSubtitleSpacing) {
            Text("Access key")
            Text(BackendCredentialsControls.storageLine(details, location: model.credentialLocation))
              .pinaxSettingsRowSubtitle()
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
            SettingsCodeChip(BackendCredentialsControls.command(details.slug))
              .textSelection(.enabled)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Button(details.credentialsConfigured ? "Replace…" : "Set…") {
            model.beginCredentialsEntry()
          }
          .disabled(details.keychainReference.isEmpty || model.isSavingCredentials)
        }
        .settingsRowInsets()

        if model.isCredentialsFormPresented {
          SettingsRowDivider()
          SettingsRow("Access key ID") {
            TextField("Access key ID", text: accessKeyID)
              .labelsHidden()
              .textFieldStyle(.roundedBorder)
              .autocorrectionDisabled()
          }
          SettingsRowDivider()
          SettingsRow("Secret access key") {
            SecureField("Secret access key", text: secretAccessKey)
              .labelsHidden()
              .textFieldStyle(.roundedBorder)
          }
          SettingsRowDivider()
          HStack {
            Spacer()
            Button("Cancel") { model.cancelCredentialsEntry() }
            Button("Save Credentials") {
              Task { await model.submitCredentials() }
            }
            .disabled(!model.canSubmitCredentials)
          }
          .settingsRowInsets()
        }

        if model.isSavingCredentials || model.credentialsSaveError != nil {
          SettingsRowDivider()
          HStack {
            if model.isSavingCredentials {
              ProgressView()
                .controlSize(.small)
            }
            if let error = model.credentialsSaveError {
              Text(error)
                .pinaxBody()
                .pinaxError()
            }
          }
          .settingsRowInsets()
        }
      }
    }
  }

  /// "Stored in Keychain: backend.r2"; the Terminal command is the chip
  /// under it.
  static func storageLine(
    _ details: BackendDetails, location: CredentialLocation = .keychain
  ) -> String {
    guard details.credentialsConfigured else { return "No stored credentials" }
    let store = location == .file ? "file" : "Keychain"
    return "Stored in \(store): \(details.keychainReference)"
  }

  static func command(_ slug: String) -> String {
    "pinax backend set-credentials --slug \(slug)"
  }

  private var accessKeyID: Binding<String> {
    Binding(
      get: { model.credentialAccessKeyID },
      set: { model.updateCredentialAccessKeyID($0) })
  }

  private var secretAccessKey: Binding<String> {
    Binding(
      get: { model.credentialSecretAccessKey },
      set: { model.updateCredentialSecretAccessKey($0) })
  }
}

/// All Backends: where the keys of every backend are kept, so it stands
/// apart from the selected backend's sections.
struct BackendCredentialStorageSection: View {
  @ObservedObject var model: BackendsModel

  static let title = "All Backends"
  static let fileTitle = "Keep all keys in a file"
  static let fileSubtitle =
    "No Keychain prompt after updates, but other apps running as you can read it."

  var body: some View {
    SettingsSection(Self.title) {
      SettingsGroup {
        SettingsRow(Self.fileTitle, subtitle: Self.fileSubtitle) {
          if model.isMovingCredentials {
            ProgressView()
              .controlSize(.small)
          }
          SettingsRowSwitch(Self.fileTitle, isOn: inFile)
            .disabled(model.isMovingCredentials || model.isSavingCredentials)
        }
        if let error = model.credentialMoveError {
          Text(error)
            .pinaxBody()
            .pinaxError()
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .settingsRowInsets()
        }
      }
    }
  }

  private var inFile: Binding<Bool> {
    Binding(
      get: { model.credentialLocation == .file },
      set: { inFile in Task { await model.setCredentialsInFile(inFile) } })
  }
}

/// Tools ▸ Import PicGo gallery: Choose File… and a dry run on the row;
/// the dry run's result brings Import under it.
struct BackendPicGoImportControls: View {
  @ObservedObject var model: BackendsModel

  static let title = "Import PicGo gallery"

  var body: some View {
    let file = (model.picGoSourceURL.path as NSString).abbreviatingWithTildeInPath
    SettingsRow(Self.title, subtitle: file) {
      Button("Choose File…") { model.choosePicGoGallery() }
        .disabled(model.isImportingPicGo)
      Button("Dry Run…") { Task { await model.runPicGoDryRun() } }
        .disabled(!model.canRunPicGoImport)
    }
    .help(model.picGoSourceURL.path)

    if model.isImportingPicGo || model.picGoDryRunResult != nil
      || model.picGoAppliedResult != nil || model.picGoImportError != nil
    {
      VStack(alignment: .leading, spacing: Metrics.toolResultSpacing) {
        if model.isImportingPicGo {
          Text("Importing…")
            .pinaxSettingsRowSubtitle()
        }
        if let result = model.picGoDryRunResult {
          PicGoImportResultView(title: "Dry-run result", result: result)
          HStack {
            Spacer()
            Button("Import", role: .destructive) {
              Task { await model.applyPicGoImport() }
            }
            .disabled(!model.canApplyPicGoImport)
          }
        }
        if let result = model.picGoAppliedResult {
          PicGoImportResultView(title: "Import result", result: result)
        }
        if let error = model.picGoImportError {
          Text(error)
            .pinaxBody()
            .pinaxError()
            .textSelection(.enabled)
        }
      }
      .settingsRowInsets()
    }
  }
}

private struct PicGoImportResultView: View {
  let title: String
  let result: PicGoImportResult

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
      Text(title)
        .pinaxSectionTitle()
      Text("Schema: \(result.schema)")
      Text("Dry run: \(result.dryRun ? "Yes" : "No")")
      Text("Records read: \(result.recordsRead)")
      Text("Distinct keys: \(result.distinctKeys)")
      Text("Imported: \(result.imported)")
      Text("Already present: \(result.alreadyPresent)")
      Text("Duplicate source records: \(result.duplicateSourceRecords)")
      Text("Imported via retired prefix: \(result.importedViaRetiredPrefix)")
      Text("Skipped: \(result.skipped.count)")
      ForEach(Array(result.skipped.enumerated()), id: \.offset) { _, item in
        VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs / 2) {
          Text("\(item.reason): \(item.url)")
          if let detail = item.detail {
            Text(detail)
          }
        }
        .pinaxCaption()
      }
    }
    .pinaxBody()
    .monospacedDigit()
    .textSelection(.enabled)
  }
}

/// Tools ▸ Not in Library: compact jump link opening Bucket ▸ Not in Library
/// in the main window for this backend.
struct BackendNotInLibraryControls: View {
  let details: BackendDetails
  @ObservedObject var model: BackendsModel

  static let title = "Not in Library"
  static let buttonTitle = "Open…"

  static func subtitle(bucket: String) -> String {
    "Objects in \(bucket) not in this library."
  }

  var body: some View {
    BackendToolJumpLinkRow(
      title: Self.title,
      subtitle: Self.subtitle(bucket: details.bucket),
      buttonTitle: Self.buttonTitle,
      helpText: "Open Bucket ▸ Not in Library for \(details.slug)"
    ) {
      model.openNotInLibrary(backendSlug: details.slug)
    }
  }
}

/// Tools ▸ Missing Objects: compact jump link opening Bucket ▸ Missing Objects
/// in the main window for this backend.
struct BackendMissingObjectsLinkControls: View {
  let details: BackendDetails
  @ObservedObject var model: BackendsModel

  static let title = "Missing Objects"
  static let buttonTitle = "Open…"

  static func subtitle(bucket: String) -> String {
    "Library records whose object is gone from \(bucket)."
  }

  var body: some View {
    BackendToolJumpLinkRow(
      title: Self.title,
      subtitle: Self.subtitle(bucket: details.bucket),
      buttonTitle: Self.buttonTitle,
      helpText: "Open Bucket ▸ Missing Objects for \(details.slug)"
    ) {
      model.openMissingObjects(backendSlug: details.slug)
    }
  }
}

private struct BackendToolJumpLinkRow: View {
  let title: String
  let subtitle: String
  let buttonTitle: String
  let helpText: String
  let action: () -> Void
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    SettingsRow(title, subtitle: subtitle) {
      Button(buttonTitle) {
        openWindow(id: "gallery")
        action()
      }
      .help(helpText)
    }
  }
}

/// Tools ▸ Reindex bucket: a dry run on the row; its result brings Apply
/// Reindex under it.
struct BackendReindexControls: View {
  static let title = "Reindex bucket"
  static let description = "Rebuilds the library from the bucket."
  static let missingCredentialsText = "Set credentials first."

  let details: BackendDetails
  @ObservedObject var model: BackendsModel
  @State private var report: ReindexReport?

  var body: some View {
    SettingsRow(
      Self.title,
      subtitle: details.credentialsConfigured ? Self.description : Self.missingCredentialsText
    ) {
      Button("Dry Run…") { Task { await model.runReindexDryRun() } }
        .disabled(!model.canRunReindex)
    }
    .sheet(item: $report) { report in
      ChangesDiffSheet(title: report.title, text: report.text) { self.report = nil }
    }

    if model.isReindexing || model.reindexDryRunResult != nil
      || model.reindexAppliedResult != nil || model.reindexError != nil
    {
      VStack(alignment: .leading, spacing: Metrics.toolResultSpacing) {
        if model.isReindexing {
          Text("Reindexing…")
            .pinaxSettingsRowSubtitle()
        }
        if let result = model.reindexDryRunResult {
          ReindexResultView(title: "Dry-run result", result: result)
          HStack {
            Button(ReindexResult.viewReportTitle) {
              report = ReindexReport(title: "Dry-run report", text: result.reportText)
            }
            Spacer()
            Button("Apply Reindex", role: .destructive) {
              Task { await model.applyReindex() }
            }
            .disabled(!model.canApplyReindex)
          }
        }
        if let result = model.reindexAppliedResult {
          ReindexResultView(title: "Applied result", result: result)
          Button(ReindexResult.viewReportTitle) {
            report = ReindexReport(title: "Reindex report", text: result.reportText)
          }
        }
        if let reindexError = model.reindexError {
          Text(reindexError)
            .pinaxBody()
            .pinaxError()
            .textSelection(.enabled)
        }
      }
      .settingsRowInsets()
    }
  }
}

private struct ReindexReport: Identifiable {
  let id = UUID()
  let title: String
  let text: String
}

extension ReindexResult {
  static let viewReportTitle = "View Report…"

  /// The full log for the report sheet: the counts, then one line per key.
  var reportText: String {
    var lines = [
      "Schema: \(schema)",
      "Dry run: \(dryRun ? "Yes" : "No")",
      "Scanned: \(scanned)",
      "Reconstructed: \(reconstructed)",
      "Existing: \(existing)",
      "Missing metadata: \(missingMetadata.count)",
    ]
    if let skippedPendingDeletion {
      lines.append("Skipped, pending deletion: \(skippedPendingDeletion)")
    }
    if !missingMetadata.isEmpty { lines.append("") }
    lines += missingMetadata.map { "\($0.key): \($0.missing.joined(separator: ", "))" }
    return lines.joined(separator: "\n")
  }
}

private struct ReindexResultView: View {
  let title: String
  let result: ReindexResult

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
      Text(title)
        .pinaxSectionTitle()
      Text("Scanned: \(result.scanned)")
      Text("Reconstructed: \(result.reconstructed)")
      Text("Existing: \(result.existing)")
      Text("Missing metadata: \(result.missingMetadata.count)")
    }
    .pinaxBody()
    .monospacedDigit()
    .textSelection(.enabled)
  }
}

/// The Domains card in place of
/// Public URL — the Current first, each Old domain under it with its links
/// or Unused, ⋯ menus and Add Domain at the foot (inline). An Old row's
/// menu can make it the Current, after an alert. The two Move buttons only
/// hand over to the main window.
struct BackendDomainsSection: View {
  let details: BackendDetails
  @ObservedObject var model: BackendsModel
  @Environment(\.openWindow) private var openWindow
  @State private var removing: BackendDomainRow?

  static let title = "Domains"
  static let addTitle = "Add Domain"
  static let addNote = "Only to recognize links. Files stay as they are."
  static let makeCurrentNote = "New links will use it. Existing links stay as they are."

  static func makeCurrentTitle(_ host: String) -> String { "Make \(host) current?" }

  /// A row's ⋯ menu, top to bottom.
  enum MenuItem: Hashable {
    case copyURL
    case makeCurrent
    /// `asks`: a domain with links is removed only after a confirmation.
    case remove(asks: Bool)

    var title: String {
      switch self {
      case .copyURL: return "Copy URL"
      case .makeCurrent: return "Make Current"
      case let .remove(asks): return asks ? "Remove…" : "Remove"
      }
    }
  }

  static func menuItems(for row: BackendDomainRow) -> [MenuItem] {
    row.isCurrent ? [.copyURL] : [.makeCurrent, .remove(asks: !row.isUnused)]
  }

  var body: some View {
    SettingsSection(Self.title) {
      SettingsGroup {
        ForEach(model.domainRows) { row in
          if !row.isCurrent { SettingsRowDivider() }
          domainRow(row)
        }
        SettingsRowDivider()
        footer
      }
    }
    .confirmationDialog(
      "Remove \(removing?.host ?? "")?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible
    ) {
      Button("Remove", role: .destructive) {
        if let prefix = removing?.prefix { Task { await model.removeOldDomain(prefix) } }
        removing = nil
      }
      Button("Cancel", role: .cancel) { removing = nil }
    } message: {
      Text("Links on it will no longer count as your images.")
    }
    .alert(
      Self.makeCurrentTitle(model.pendingMakeCurrent?.host ?? ""),
      isPresented: Binding(
        get: { model.pendingMakeCurrent != nil },
        set: { if !$0 { model.cancelMakeCurrent() } }),
      presenting: model.pendingMakeCurrent
    ) { row in
      Button(MenuItem.makeCurrent.title) { Task { await model.confirmMakeCurrent(row) } }
        .keyboardShortcut(.defaultAction)
      Button("Cancel", role: .cancel) { model.cancelMakeCurrent() }
    } message: { _ in
      Text(Self.makeCurrentNote)
    }
  }

  static func showsPublicLinkCheck(for row: BackendDomainRow) -> Bool {
    row.isCurrent
  }

  @ViewBuilder
  private func domainRow(_ row: BackendDomainRow) -> some View {
    if Self.showsPublicLinkCheck(for: row) {
      VStack(alignment: .leading, spacing: 9) {
        domainRowHeader(row)
        if let linkHealth = model.linkHealth {
          ObservedBackendCurrentLinkCheckRow(
            details: details,
            host: row.host,
            linkHealth: linkHealth
          ) {
            Task { await model.checkCurrentPublicLink() }
          }
        } else {
          BackendCurrentLinkCheckRow(
            details: details,
            host: row.host,
            state: .unchecked,
            canCheck: false
          ) {}
        }
      }
      .padding(.top, 10)
      .padding(.bottom, 12)
      .padding(.horizontal, Metrics.rowHorizontalPadding)
      .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
    } else {
      domainRowHeader(row)
        .settingsRowInsets()
    }
  }

  private func domainRowHeader(_ row: BackendDomainRow) -> some View {
    HStack(spacing: Metrics.rowSpacing) {
      HStack(spacing: DesignMetrics.spacing.s) {
        Text(row.host)
          .lineLimit(1)
          .truncationMode(.middle)
          .help(row.prefix)
        if row.isCurrent {
          Text("Current")
            .font(.caption.weight(.semibold))
            .foregroundStyle(PinaxPalette.accent)
            .fixedSize()
        }
        if let links = row.linksText {
          Text(links)
            .pinaxSettingsRowSubtitle()
            .monospacedDigit()
            .fixedSize()
            .help(row.isUnused ? DomainCopy.unusedHelp : "")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if row.isCurrent {
        Button("Move to New Domain…") { move { model.moveToNewDomain() } }
          .disabled(!model.canMove)
          .help(model.moveHelp ?? "")
      } else if let title = row.moveTitle {
        Button(title) { move { model.moveToCurrent(row.prefix) } }
          .disabled(!model.canMove)
          .help(model.moveHelp ?? "")
      }
      menu(row)
    }
  }

  /// A Move opens the main window, where the sheet is.
  private func move(_ action: () -> Void) {
    openWindow(id: "gallery")
    action()
  }

  private func menu(_ row: BackendDomainRow) -> some View {
    Menu {
      ForEach(Self.menuItems(for: row), id: \.self) { item in
        menuButton(item, row)
        if item == .makeCurrent { Divider() }
      }
    } label: {
      Image(systemName: "ellipsis")
    }
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("More for \(row.host)")
    .help("More")
  }

  @ViewBuilder
  private func menuButton(_ item: MenuItem, _ row: BackendDomainRow) -> some View {
    let cannotEdit = model.isMigrationBusy || !model.canEditOldDomains
    switch item {
    case .copyURL:
      Button(item.title) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(row.prefix, forType: .string)
      }
    case .makeCurrent:
      Button(item.title) { model.requestMakeCurrent(row) }
        .disabled(cannotEdit)
        .help(model.isMigrationBusy ? MigrationLock.busyHelp : "")
    case let .remove(asks):
      Button(item.title) {
        if asks {
          removing = row
        } else {
          Task { await model.removeOldDomain(row.prefix) }
        }
      }
      .disabled(cannotEdit)
    }
  }

  @ViewBuilder
  private var footer: some View {
    if let draft = model.oldDomainDraft {
      HStack(alignment: .firstTextBaseline, spacing: Metrics.rowSpacing) {
        VStack(alignment: .leading, spacing: Metrics.rowSubtitleSpacing) {
          TextField(
            "Old domain",
            text: Binding(get: { draft }, set: { model.updateOldDomainDraft($0) }),
            prompt: Text("https://old.example.com"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .onSubmit { Task { await model.submitOldDomain() } }
          if let error = model.oldDomainError {
            Text(error)
              .pinaxSettingsRowSubtitle()
              .pinaxError()
          } else {
            Text(Self.addNote)
              .pinaxSettingsRowSubtitle()
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Button("Cancel") { model.cancelOldDomainAddition() }
        Button("Add") { Task { await model.submitOldDomain() } }
          .disabled(!model.canSubmitOldDomain)
      }
      .settingsRowInsets()
    } else {
      HStack {
        Button(Self.addTitle) { model.beginOldDomainAddition() }
          .disabled(!model.canEditOldDomains || model.isMigrationBusy)
          .help(model.isMigrationBusy ? MigrationLock.busyHelp : "")
        Spacer()
      }
      .settingsRowInsets()
    }
  }
}

/// Presentation model for the Current domain's Public link check row
/// (states A–E in Settings ▸ Backends › Domains).
@MainActor
struct BackendLinkCheckPresentation: Equatable {
  enum Kind: Equatable {
    case unchecked
    case checking
    case reachable(hasSampleKey: Bool)
    case unreachable(PublicLinkFailureKind)
  }

  let kind: Kind
  let title: String
  let detailPrefix: String?
  let subtitle: String?
  let buttonTitle: String
  let isButtonDisabled: Bool

  init(
    state: PublicLinkHealthStore.CheckState,
    host: String,
    bucket: String,
    backendSlug: String,
    canCheck: Bool,
    now: Date = Date()
  ) {
    switch state {
    case .unchecked:
      kind = .unchecked
      title = "Public link not checked yet."
      detailPrefix = nil
      subtitle = nil
      buttonTitle = "Check"
      isButtonDisabled = !canCheck
    case .checking:
      kind = .checking
      title = "Checking \(host)…"
      detailPrefix = nil
      subtitle = nil
      buttonTitle = "Check"
      isButtonDisabled = true
    case let .checked(.reachable(latencyMs, testedKey), checkedAt):
      let relativeTime = PublicLinkHealthStore.relativeCheckedText(from: checkedAt, now: now)
      if let key = testedKey, !key.isEmpty {
        kind = .reachable(hasSampleKey: true)
        title = "Public link opens"
        detailPrefix = " · \(latencyMs) ms · \(relativeTime)"
        subtitle = "Tested with \(key)"
      } else {
        kind = .reachable(hasSampleKey: false)
        title = "Domain responds"
        detailPrefix = " · \(latencyMs) ms · \(relativeTime)"
        subtitle = "No images yet, so only the domain was checked."
      }
      buttonTitle = "Check"
      isButtonDisabled = !canCheck
    case let .checked(.unreachable(failure, _), checkedAt):
      let relativeTime = PublicLinkHealthStore.relativeCheckedText(from: checkedAt, now: now)
      kind = .unreachable(failure)
      title = failure.settingsTitle(host: host)
      detailPrefix = nil
      subtitle =
        "\(failure.settingsNextStep(host: host, bucket: bucket, backendSlug: backendSlug)) Checked \(relativeTime)."
      buttonTitle = "Check Again"
      isButtonDisabled = !canCheck
    }
  }
}

struct ObservedBackendCurrentLinkCheckRow: View {
  let details: BackendDetails
  let host: String
  @ObservedObject var linkHealth: PublicLinkHealthStore
  let onCheck: () -> Void

  var currentState: PublicLinkHealthStore.CheckState {
    linkHealth.entry(forBackendSlug: details.slug)?.state ?? .unchecked
  }

  func makeRow(now: Date = Date()) -> BackendCurrentLinkCheckRow {
    BackendCurrentLinkCheckRow(
      details: details,
      host: host,
      state: currentState,
      canCheck: true,
      now: now,
      onCheck: onCheck
    )
  }

  var body: some View {
    let state = currentState
    if case .checked = state {
      TimelineView(.periodic(from: .now, by: 30)) { context in
        makeRow(now: context.date)
      }
    } else {
      makeRow()
    }
  }
}

struct BackendCurrentLinkCheckRow: View {
  let details: BackendDetails
  let host: String
  let state: PublicLinkHealthStore.CheckState
  let canCheck: Bool
  var now: Date = Date()
  let onCheck: () -> Void

  var presentation: BackendLinkCheckPresentation {
    BackendLinkCheckPresentation(
      state: state,
      host: host,
      bucket: details.bucket,
      backendSlug: details.slug,
      canCheck: canCheck,
      now: now
    )
  }

  var body: some View {
    switch presentation.kind {
    case .unchecked:
      HStack(alignment: .center, spacing: 8) {
        Image(systemName: "circle.dashed")
          .font(.system(size: 14))
          .foregroundStyle(PinaxPalette.LinkHealth.uncheckedIcon)
          .frame(width: 14, height: 14)
        Text(presentation.title)
          .font(.system(size: 12))
          .foregroundStyle(PinaxPalette.LinkHealth.secondaryText)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button(presentation.buttonTitle, action: onCheck)
          .disabled(presentation.isButtonDisabled)
      }
    case .checking:
      HStack(alignment: .center, spacing: 8) {
        ProgressView()
          .controlSize(.small)
          .scaleEffect(14.0 / 16.0)
          .frame(width: 14, height: 14)
        Text(presentation.title)
          .font(.system(size: 12))
          .foregroundStyle(PinaxPalette.LinkHealth.secondaryText)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button(presentation.buttonTitle, action: onCheck)
          .disabled(presentation.isButtonDisabled)
      }
    case .reachable(let hasSampleKey):
      HStack(alignment: .center, spacing: 8) {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 14))
          .foregroundStyle(PinaxPalette.LinkHealth.successIcon)
          .frame(width: 14, height: 14)
        VStack(alignment: .leading, spacing: 2) {
          (Text(presentation.title)
            .foregroundStyle(.primary)
            + Text(presentation.detailPrefix ?? "")
              .foregroundStyle(PinaxPalette.LinkHealth.secondaryText))
            .font(.system(size: 12))
            .lineLimit(1)
          if let subtitle = presentation.subtitle {
            Group {
              if hasSampleKey {
                Text(subtitle)
                  .lineLimit(1)
                  .truncationMode(.tail)
              } else {
                Text(subtitle)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.tertiary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Button(presentation.buttonTitle, action: onCheck)
          .disabled(presentation.isButtonDisabled)
      }
    case .unreachable:
      let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
      HStack(alignment: .center, spacing: 8) {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 14))
            .symbolRenderingMode(.palette)
            .foregroundStyle(
              PinaxPalette.LinkHealth.warningGlyph, PinaxPalette.LinkHealth.warningIcon)
            .frame(width: 14, height: 14)
            .padding(.top, 1)
          VStack(alignment: .leading, spacing: 2) {
            Text(presentation.title)
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(PinaxPalette.LinkHealth.warningText)
              .fixedSize(horizontal: false, vertical: true)
            if let subtitle = presentation.subtitle {
              Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(PinaxPalette.LinkHealth.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        Button(presentation.buttonTitle, action: onCheck)
          .disabled(presentation.isButtonDisabled)
      }
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .background(PinaxPalette.LinkHealth.warningFill, in: shape)
      .overlay(shape.strokeBorder(PinaxPalette.LinkHealth.warningStroke, lineWidth: 1))
    }
  }
}

private struct EditBackendConnectionSheet: View {
  @ObservedObject var model: BackendsModel

  static let note = "Changing connection settings does not change public URLs or move objects."

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Edit Connection")
        .pinaxTitle()
      Form {
        TextField("Endpoint", text: draftBinding(\.endpoint))
        TextField("Bucket", text: draftBinding(\.bucket))
        TextField("Region", text: draftBinding(\.region))
      }
      Text(Self.note)
        .pinaxSecondary()
        .fixedSize(horizontal: false, vertical: true)
      if let connectionError = model.connectionError {
        Text(connectionError)
          .pinaxBody()
          .pinaxError()
      }
      HStack {
        Spacer()
        Button("Cancel") { model.cancelConnectionEdit() }
          .keyboardShortcut(.cancelAction)
        Button("Save") { Task { await model.submitConnectionEdit() } }
          .keyboardShortcut(.defaultAction)
          .disabled(!model.canSubmitConnectionEdit || model.isSavingConnection)
      }
    }
    .padding(20)
    .frame(width: 420)
    .disabled(model.isSavingConnection)
    .alert(
      "Change Bucket?",
      isPresented: Binding(
        get: { model.pendingBucketConfirmation != nil },
        set: { if !$0 { model.cancelBucketConfirmation() } }),
      presenting: model.pendingBucketConfirmation
    ) { _ in
      Button("Change Bucket", role: .destructive) {
        Task { await model.confirmBucketChange() }
      }
      Button("Cancel", role: .cancel) { model.cancelBucketConfirmation() }
    } message: { confirmation in
      Text(confirmation.message)
    }
  }

  private func draftBinding(
    _ keyPath: WritableKeyPath<BackendConnectionDraft, String>
  ) -> Binding<String> {
    Binding(
      get: { model.connectionDraft?[keyPath: keyPath] ?? "" },
      set: { value in model.updateConnectionDraft { $0[keyPath: keyPath] = value } })
  }
}
